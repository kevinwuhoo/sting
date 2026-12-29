import AppKit
import MarkdownCore
import TestCorpus
import Testing
import WebKit
@testable import AppCore
@testable import PreviewCore

/// Settings of this process only. The suites run at the same time and would share the usual ones.
final class MemoryDefaults: UserDefaults {
    private var values: [String: Bool] = [:], numbers: [String: Double] = [:], objects: [String: Any] = [:]
    override func bool(forKey key: String) -> Bool { values[key] ?? false }
    override func set(_ value: Bool, forKey key: String) { values[key] = value }
    override func double(forKey key: String) -> Double { numbers[key] ?? 0 }
    override func set(_ value: Double, forKey key: String) { numbers[key] = value }
    override func dictionary(forKey key: String) -> [String: Any]? { objects[key] as? [String: Any] }
    override func string(forKey key: String) -> String? { objects[key] as? String }
    override func set(_ value: Any?, forKey key: String) { objects[key] = value }
    override func removeObject(forKey key: String) { values[key] = nil; numbers[key] = nil; objects[key] = nil }
}

/// Call before a test that depends on a setting of the typing help.
@MainActor func useOwnSettings() { _ = ownSettings }
@MainActor private let ownSettings: Void = {
    SourceTextView.defaults = MemoryDefaults()
    DefaultApps.system = DefaultApps(own: URL(filePath: "/Applications/Sting.app"), current: { _ in URL(filePath: "/System/Applications/TextEdit.app") }, set: { _, _ in }) // never this Mac's
}()

/// Drives the real document, window, editor and web view.
@MainActor final class Harness {
    let document: MarkdownDocument
    var controller: DocumentWindowController { document.windowController! }
    var editor: EditorView { controller.editor }
    var preview: PreviewView { controller.preview! }
    var pipeline: RenderPipeline { controller.pipeline! }

    /// The first document controller created becomes the shared one, as in the app.
    static func startApp() {
        useOwnSettings()
        _ = controllerOnce
    }
    private static let controllerOnce = (NSApplication.shared, DocumentController())

    /// `whileLoading` runs when the preview exists but its page has not loaded yet.
    init(_ text: String, whileLoading: (Harness) async throws -> Void = { _ in }) async throws {
        Self.startApp()
        document = MarkdownDocument()
        try document.read(from: Data(text.utf8), ofType: MarkdownDocument.typeName)
        try await open(whileLoading)
    }

    /// `beforePreview` runs when the window shows the text but there is no preview yet.
    init(contentsOf url: URL, whileLoading: (Harness) async throws -> Void = { _ in }, beforePreview: (Harness) -> Void = { _ in }) async throws {
        Self.startApp()
        document = try MarkdownDocument(contentsOf: url, ofType: MarkdownDocument.typeName)
        try await open(whileLoading, beforePreview)
    }

    private func open(_ whileLoading: (Harness) async throws -> Void, _ beforePreview: (Harness) -> Void = { _ in }) async throws {
        document.makeWindowControllers()
        controller.window!.setFrame(NSRect(x: 60, y: 60, width: 1000, height: 700), display: true)
        controller.showWindow(nil)
        controller.window!.orderFrontRegardless()
        beforePreview(self)
        try await until("preview attached") { self.controller.pipeline != nil }
        preview.keepRenderingWhenHidden()
        try await whileLoading(self)
        try await settle()
    }

    func until(_ what: String, _ timeout: Duration = .seconds(4), _ condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while try await !condition() {
            if ContinuousClock.now > deadline { throw Timeout(what: what) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
    struct Timeout: Error { var what: String }

    func settle() async throws { try await until("preview settled") { self.pipeline.confirmedGeneration == self.pipeline.generation } }

    func type(_ s: String) { editor.textView.insertText(s, replacementRange: NSRange(location: NSNotFound, length: 0)) }
    func select(_ location: Int, _ length: Int = 0) { editor.textView.setSelectedRange(NSRange(location: location, length: length)) }
    func js(_ s: String) async throws -> Any? { try await preview.call(s) }

    func fullRender() -> RenderedDocument { TextSnapshot(copying: editor.text as NSString).withUTF8(document.dialect.render) }

    /// The page must hold exactly what a from-scratch render of the current text would give, apart from the colours
    /// of code.
    func pageMatchesText() async throws -> Bool {
        let want = fullRender().blocks.map(\.html)
        return try await preview.call("""
            const want = html.map(preview.clean);
            const have = preview.html().map(h => h.replace(/<span class="code-\\w+">([^<]*)<\\/span>/g, '$1'));
            const sort = h => h.replace(/ checked=""( aria-label="[^"]*")/g, '$1 checked=""'); // a click adds it at the end
            return want.length === have.length && want.every((h, i) => sort(h) === sort(have[i]));
            """, ["html": want]) as? Bool ?? false
    }

    /// Both panes show the same line, and it is not the top.
    func panesAgree(within lines: Double = 2.5) async throws {
        try await until("panes agree") {
            let p = try #require(await self.preview.position())
            return self.editor.syncLine > 1 && abs(self.pipeline.shown.line(for: p) - self.editor.syncLine) < lines
        }
    }

    func scrollEditor(to fraction: Double) {
        editor.contentView.scroll(to: NSPoint(x: 0, y: editor.textView.frame.height * fraction))
    }

    /// Waits until the page is as high as it would be with every block laid out.
    func pageHeightIsExact(after step: String) async throws {
        try await until("exact height after \(step)") {
            try await Task.sleep(for: .milliseconds(100)) // the check itself disturbs the page
            return (try await self.js("""
                const root = document.querySelector('main'), height = root.offsetHeight;
                for (const g of root.children) g.style.contentVisibility = 'visible';
                const real = root.offsetHeight;
                for (const g of root.children) g.style.contentVisibility = '';
                return Math.abs(real - height);
                """) as! Double) <= 1
        }
    }

    func close() { document.updateChangeCount(.changeCleared); document.close() }
}

func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "sting-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.resolvingSymlinksInPath()
}
