import AppKit
import MarkdownCore
import WebKit

/// The rendered pane. Loads one page, then patches the blocks that changed.
package final class PreviewView: WKWebView, WKNavigationDelegate {
    struct OutOfStep: Error {}

    private static let world = WKContentWorld.world(name: "app")
    private let files = PreviewSchemeHandler()
    private var pageLoad: CheckedContinuation<Void, any Error>?
    /// The newest load. One that it replaced may still report back.
    private var navigation: WKNavigation?
    private var hasPage = false

    package var onScroll: (BlockPosition) -> Void = { _ in }
    package var onUserInput: () -> Void = {}
    /// The user or Find selected something, or nothing any more.
    package var onSelect: () -> Void = {}
    /// The user clicked a task box. Returns false if that changed nothing.
    package var onToggleTask: (_ note: String, _ block: Int, _ blockCount: Int) -> Bool = { _, _, _ in false }
    /// Where the button at a code block copies to. Tests use their own.
    var pasteboard = NSPasteboard.general
    /// The pointer is on a link with this address, or on none. The place is in the view.
    package var onPointAtLink: ((address: String, place: NSRect)?) -> Void = { _ in }
    package var onDoubleClick: (DoubleClick) -> Void = { _ in }
    /// The page has left out at least one image that it would show if remote images were allowed. Once per page.
    package var onBlockedImage: () -> Void = {}
    /// The first screen of a long document is drawn, and the rest is still to come.
    package var onFirstScreen: () -> Void = {}
    /// WebKit's process died, and the page with it.
    package var onCrash: () -> Void = {}
    /// Whether any text in the page is selected.
    package private(set) var hasSelection = false
    /// Whether a diagram is enlarged.
    package private(set) var isZoomed = false
    /// With the anchor of the heading to show, if the link has one.
    package var onOpenDocument: (URL, _ anchor: String?) -> Void = { _, _ in }

    package init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // Covers scripts in the document. Ours run in their own world and are unaffected.
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.setURLSchemeHandler(files, forURLScheme: PreviewSchemeHandler.scheme)
        configuration.userContentController.addUserScript(
            WKUserScript(source: PreviewPage.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Self.world))
        super.init(frame: .zero, configuration: configuration)
        for name in ["scrolled", "languages", LinkTip.messageName, DoubleClick.messageName, "blocked", DiagramZoom.messageName] {
            configuration.userContentController.add(Messages(self), contentWorld: Self.world, name: name)
        }
        configuration.userContentController.addScriptMessageHandler(TaskMessages(self), contentWorld: Self.world, name: "toggled")
        configuration.userContentController.addScriptMessageHandler(DrawingMessages(), contentWorld: Self.world, name: DrawingMessages.name)
        configuration.userContentController.addScriptMessageHandler(CopyButton.Messages(), contentWorld: Self.world, name: CopyButton.messageName)
        navigationDelegate = self
        underPageBackgroundColor = .textBackgroundColor
        setAccessibilityLabel("Preview")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Content

    /// Can change at any time. The page keeps its blocks, so to it this is like a resized window.
    package var style = PreviewStyle() {
        didSet {
            guard style != oldValue else { return }
            files.style = style
            underPageBackgroundColor = style == PreviewStyle() ? .textBackgroundColor : nil // nil takes the page's own
            updateStyle()
        }
    }

    /// Does nothing while a page is loading: it may have been served already, so `loadPage` calls this afterwards.
    private func updateStyle() {
        guard pageLoad == nil, let served = files.servedStyle, served != style else { return }
        files.servedStyle = style
        callAsyncJavaScript("preview.restyle(sheets)", arguments: ["sheets": style.sheets], in: nil, in: Self.world)
    }

    package func loadPage(folder: URL?, allowsRemoteImages: Bool, extraStyle: String = "") async throws {
        files.folder = folder
        files.allowsRemoteImages = allowsRemoteImages
        hasSelection = false
        onPointAtLink(nil)
        isZoomed = false
        files.extraStyle = extraStyle
        hasPage = true
        pageLoad?.resume(throwing: CancellationError())
        try await withCheckedThrowingContinuation { continuation in
            pageLoad = continuation
            navigation = load(URLRequest(url: files.pageURL))
        }
        updateStyle()
    }

    private func finishPageLoad(_ result: Result<Void, any Error>) {
        pageLoad?.resume(with: result)
        pageLoad = nil
    }

    /// Returns once the change is in the page and laid out. Throws if the page did not hold `count` blocks.
    package func apply(_ splice: BlockSplice, toBlockCount count: Int, revealing position: BlockPosition?, openingAt opening: BlockPosition? = nil) async throws {
        // Show the first screen of a long document before sending the rest. A page that holds text already changes
        // in one step, because it would lose its place if it were short for a moment.
        var sent = 0, removed = splice.removed, count = count
        repeat {
            // The rest goes in one piece, because the page lays itself out again after each.
            let end = count == 0 && opening == nil && splice.inserted.count > 200 ? 40 : splice.inserted.count
            let chunk = Array(splice.inserted[sent..<end])
            let isLast = sent + chunk.count == splice.inserted.count
            let reveal: Any = position.flatMap { isLast ? [$0.block, $0.fraction] as [Any] : nil } ?? NSNull()
            let applied = try await call("return preview.splice(count, start, removed, html, reveal)", [
                "count": count, "start": splice.start + sent, "removed": removed, "html": chunk, "reveal": reveal,
            ])
            guard applied as? Bool == true else { throw OutOfStep() }
            if !isLast, alphaValue == 0 {
                alphaValue = 1
                try await call("await preview.drawn()") // before the page is busy again
                onFirstScreen()
            }
            count += chunk.count - removed
            removed = 0
            sent += chunk.count
        } while sent < splice.inserted.count
        onPointAtLink(nil) // the link may be gone
        if let opening {
            _ = await scroll(to: opening, blockCount: count)
            try await call("await preview.drawn(); await preview.drawn()") // the second one starts after the first is on screen
        }
    }

    /// False when the page holds different blocks from the ones `position` refers to.
    /// A glide is still on its way when this returns.
    package func scroll(to position: BlockPosition, blockCount: Int, glides: Bool = false) async -> Bool {
        let done = try? await call("return preview.scrollToBlock(count, block, fraction, glides)",
                                   ["count": blockCount, "block": position.block, "fraction": position.fraction, "glides": glides])
        return done as? Bool ?? false
    }

    /// Returns when every diagram and formula in the page is drawn or shows why it can't be. Printing needs this: they
    /// are otherwise drawn a moment after the text. Returns at once if there are none.
    func finishDrawings() async throws { try await call("await preview.allDrawn()") }

    /// Puts an enlarged diagram away, before something behind it is shown.
    package func closeZoom() { callAsyncJavaScript("preview.closeZoom()", arguments: [:], in: nil, in: Self.world) }

    package func position() async -> BlockPosition? { Self.position(try? await call("return preview.position()")) }

    private static func position(_ value: Any?) -> BlockPosition? {
        guard let p = value as? [Double], p.count == 2 else { return nil }
        return BlockPosition(block: Int(p[0]), fraction: p[1])
    }

    /// Without a page there is nothing to ask, and WebKit would start a process to find that out.
    @discardableResult
    func call(_ script: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        guard hasPage else { throw OutOfStep() }
        return try await callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: Self.world)
    }

    package func selectFirstMatch(_ rules: FindRules?) async {
        guard !Task.isCancelled else { return }
        _ = try? await call("if (getSelection().rangeCount) getSelection().collapseToStart()")
        if let rules, !Task.isCancelled { await selectNextMatch(rules) }
    }

    /// Goes on at the other end.
    package func selectNextMatch(_ rules: FindRules, backwards: Bool = false) async {
        let configuration = WKFindConfiguration()
        configuration.caseSensitive = !rules.ignoresCase
        configuration.backwards = backwards
        _ = try? await find(rules.query, configuration: configuration)
    }

    /// Nil if the page changed meanwhile.
    package func countMatches(_ rules: FindRules) async -> FindCount? {
        let found = try? await call("return preview.countMatches(query, ignoresCase, most)",
                                    ["query": rules.query, "ignoresCase": rules.ignoresCase, "most": FindCount.most]) as? [Int]
        guard let found, found.count == 2 else { return nil }
        return FindCount(index: found[0] > 0 ? found[0] : nil, total: found[1])
    }

    package func selectedText() async -> String? {
        // The first is empty where the page is not laid out.
        try? await call("const s = getSelection(); return s.toString() || (s.rangeCount ? s.getRangeAt(0).toString() : '')") as? String
    }

    /// What `selectedPart` found: HTML that is the document's and still has to be filtered, and the blocks it is from.
    package struct Part {
        package var html: String
        package var blocks: Range<Int>
        package var blockCount: Int
        /// The blocks are selected from end to end.
        package var isWhole: Bool
    }

    /// Nil if nothing is selected.
    package func selectedPart() async throws -> Part? {
        guard let found = try await call(Self.selectionScript + "\nreturn selectedPart(preview.inside());") as? [Any], found.count == 5,
              let html = found[0] as? String, let first = found[1] as? Int, let length = found[2] as? Int, let count = found[3] as? Int, let isWhole = found[4] as? Bool else { return nil }
        return Part(html: html, blocks: first..<first + length, blockCount: count, isWhole: isWhole)
    }
    private static let selectionScript = WebFile.text(PackageResources.selection_js)

    /// The preview colours only the code near the screen.
    func colorAllCode() async throws {
        _ = try await evaluateJavaScript(CodeColors.script + "; null", in: nil, contentWorld: Self.world)
        try await call("preview.colorAll()")
    }

    // MARK: User input

    package override func scrollWheel(with event: NSEvent) { onUserInput(); super.scrollWheel(with: event) }
    package override func mouseDown(with event: NSEvent) { onUserInput(); super.mouseDown(with: event) }
    package override func keyDown(with event: NSEvent) { onUserInput(); super.keyDown(with: event) }

    /// The content controller retains its handlers, so it must not hold the view itself.
    private final class Messages: NSObject, WKScriptMessageHandler {
        weak var view: PreviewView?
        init(_ view: PreviewView) { self.view = view }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "languages" {
                guard (message.body as? [String])?.contains(where: { CodeTokenizer.language(named: $0) != nil }) == true else { return }
                view?.evaluateJavaScript(CodeColors.script, in: nil, in: PreviewView.world)
                return
            }
            if message.name == LinkTip.messageName {
                view.map { $0.onPointAtLink(LinkTip.read(message.body, zoom: $0.pageZoom, folder: $0.files.folder)) }
                return
            }
            if message.name == DoubleClick.messageName {
                if let click = DoubleClick(message.body) { view?.onDoubleClick(click) }
                return
            }
            if message.name == "blocked" {
                view?.onBlockedImage()
                return
            }
            if message.name == DiagramZoom.messageName {
                view?.isZoomed = message.body as? Bool == true
                return
            }
            if let isSelected = message.body as? Bool {
                view?.hasSelection = isSelected
                view?.onSelect()
                if isSelected { view?.onUserInput() }
            } else if let position = PreviewView.position(message.body) { view?.onScroll(position) }
        }
    }

    private final class TaskMessages: NSObject, WKScriptMessageHandlerWithReply {
        weak var view: PreviewView?
        init(_ view: PreviewView) { self.view = view }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
            guard let task = message.body as? [Any], task.count == 3, let note = task[0] as? String, let block = task[1] as? Int, let count = task[2] as? Int
            else { return replyHandler(false, nil) }
            replyHandler(view?.onToggleTask(note, block, count) ?? false, nil)
        }
    }

    // MARK: Navigation

    package func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        // Only ours: the document must not load the page again. WebKit may ask about a load that another has replaced.
        if pageLoad != nil, url == files.pageURL { return decisionHandler(.allow) }
        guard action.navigationType == .linkActivated else { return decisionHandler(.cancel) }
        if url.fragment != nil, url.absoluteString.prefix(while: { $0 != "#" }) == files.pageURL.absoluteString {
            return decisionHandler(.allow) // a heading in this document
        }
        decisionHandler(.cancel)
        open(url)
    }

    private func open(_ url: URL) {
        switch url.scheme?.lowercased() {
        case "http", "https", "mailto":
            NSWorkspace.shared.open(url)
        case PreviewSchemeHandler.scheme where url.host() != PreviewSchemeHandler.host:
            // "//example.com/page" takes on the page's scheme, which on the web would be https.
            var web = URLComponents(url: url, resolvingAgainstBaseURL: true)
            web?.scheme = "https"
            if let web = web?.url { NSWorkspace.shared.open(web) }
        case PreviewSchemeHandler.scheme where files.folder != nil:
            let file = URL(filePath: url.path(percentEncoded: false))
            guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return NSSound.beep() }
            if ["md", "markdown", "mdown", "mkd", "mdx", "txt"].contains(file.pathExtension.lowercased()) {
                onOpenDocument(file, url.fragment(percentEncoded: false))
            } else {
                // Show it rather than open it: a document must not be able to launch things.
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }
        default:
            NSSound.beep()
        }
    }

    package func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { if navigation === self.navigation { finishPageLoad(.success(())) } }
    package func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { if navigation === self.navigation { finishPageLoad(.failure(error)) } }
    package func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { if navigation === self.navigation { finishPageLoad(.failure(error)) } }
    package func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finishPageLoad(.failure(CancellationError()))
        onCrash()
    }
}
