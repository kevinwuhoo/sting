import Foundation
import WebKit

/// Draws Mermaid diagrams and TeX formulas for all previews, in one hidden web view that is made when a document first
/// needs it.
///
/// Diagrams and formulas come from untrusted documents, and drawing them takes large libraries. The hidden view keeps
/// both away from the app and the preview: it has no network, and if something hangs or crashes it, only the view is
/// lost. The libraries run in workers there, because WebKit ends those with the view. A script that hangs the page
/// itself would keep a processor busy until the app quits.
///
/// What it makes is still not trusted: the preview shows diagrams as images, and copies known MathML only.
@MainActor final class Drawings {
    static let shared = Drawings()

    struct Request: Hashable {
        enum Kind: String { case inline, display, diagram }
        var kind: Kind
        var source: String
        var dark = false

        var library: String { kind == .diagram ? "mermaid" : "temml" }
        var key: NSString { "\(kind) \(dark) \(source)" as NSString }
    }
    /// Strings for the page: `math` (MathML), or `svg`, `width`, `height` and `label`, or `error`.
    typealias Drawing = [String: String]

    /// Per page: a document full of drawings that hang must not keep the Mac busy.
    @MainActor final class Patience {
        private var failures: [ContinuousClock.Instant] = []
        func fail() { failures = failures.suffix(2) + [.now] }
        var isLost: Bool { failures.count == 3 && failures[0].duration(to: .now) < .seconds(60) }
    }

    var timeLimit = Duration.seconds(3)
    /// How long the view and its process stay around unused.
    var idleTime = Duration.seconds(120)
    static let tooSlow: Drawing = ["error": "Takes too long to draw"]
    static let unavailable: Drawing = ["error": "Can’t be drawn right now"]

    private static let world = WKContentWorld.world(name: "drawings")
    private(set) var view: WKWebView?
    private var libraries: Set<String> = []
    private var lastJob: Task<Void, Never>?
    private var idleTimer: Task<Void, any Error>?
    private let cache = NSCache<NSString, NSDictionary>()

    init() { cache.totalCostLimit = 16_000_000 }

    func draw(_ requests: [Request], patience: Patience) async -> [Drawing] {
        var drawings = Dictionary(requests.compactMap { r in cached(r).map { (r, $0) } }) { a, _ in a }
        var seen = Set(drawings.keys)
        let missing = requests.filter { seen.insert($0).inserted }
        if !missing.isEmpty {
            // One at a time, in the order they came.
            let previous = lastJob
            let job = Task {
                await previous?.value
                return await make(missing, patience)
            }
            lastJob = Task { _ = await job.value }
            drawings.merge(await job.value) { a, _ in a }
        }
        return requests.map { drawings[$0] ?? Self.unavailable }
    }

    private func cached(_ request: Request) -> Drawing? { cache.object(forKey: request.key) as? Drawing }

    private func make(_ requests: [Request], _ patience: Patience) async -> [Request: Drawing] {
        var made: [Request: Drawing] = [:]
        func keep(_ request: Request, _ drawing: Drawing) {
            made[request] = drawing
            let size = drawing.values.reduce(request.source.utf16.count) { $0 + $1.utf16.count }
            cache.setObject(drawing as NSDictionary, forKey: request.key, cost: size * 2)
        }
        idleTimer?.cancel()
        if patience.isLost {
            for r in requests { made[r] = Self.tooSlow }
        } else if await !prepare(for: requests) {
            close()
        } else if let drawings = await run(requests) {
            for (r, d) in zip(requests, drawings) { keep(r, d) }
        } else {
            close()
            // One of them hung or crashed the view. Find out which.
            for r in requests {
                if patience.isLost { made[r] = Self.tooSlow; continue }
                if requests.count > 1 {
                    guard await prepare(for: [r]) else { close(); continue }
                    if let d = await run([r])?.first { keep(r, d); continue }
                    close()
                }
                patience.fail()
                keep(r, Self.tooSlow)
            }
        }
        idleTimer = Task {
            try await Task.sleep(for: idleTime)
            close()
        }
        return made
    }

    private func run(_ requests: [Request]) async -> [Drawing]? {
        let items = requests.map { [$0.kind.rawValue, $0.source, $0.dark] as [Any] }
        let made = await call("return await draw(items)", ["items": items], within: timeLimit) as? [Drawing]
        return made?.count == requests.count ? made : nil
    }

    // MARK: The hidden view

    private func close() {
        view = nil
        libraries = []
    }

    private func prepare(for requests: [Request]) async -> Bool {
        if view == nil {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.defaultWebpagePreferences.allowsContentJavaScript = false // ours runs in its own world
            let new = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 700), configuration: configuration)
            new.navigationDelegate = navigation
            view = new
            let isLoaded = await reply(within: .seconds(20)) { finish in
                navigation.onEnd = finish
                new.loadHTMLString(Self.page, baseURL: nil)
            }
            guard isLoaded as? Bool == true, await call(Self.script, [:], within: .seconds(20)) as? Bool == true else { return false }
        }
        for library in Set(requests.map(\.library)).subtracting(libraries) {
            guard let file = Self.file("\(library).min.js"), let code = await Self.read(file),
                  await call("return await load(library, code)", ["library": library, "code": code], within: .seconds(20)) as? Bool == true else { return false }
            libraries.insert(library)
        }
        return true
    }

    /// Nil when it fails, or takes longer than `limit`.
    private func call(_ script: String, _ arguments: [String: Any], within limit: Duration) async -> Any? {
        guard let view else { return nil }
        return await reply(within: limit) { finish in
            view.callAsyncJavaScript(script, arguments: arguments, in: nil, in: Self.world) { finish(try? $0.get()) }
        }
    }

    private func reply(within limit: Duration, _ start: (@escaping (Any?) -> Void) -> Void) async -> Any? {
        let reply: Reply = await withCheckedContinuation { continuation in
            var waiting: CheckedContinuation<Reply, Never>? = continuation
            func finish(_ value: Any?) {
                waiting?.resume(returning: Reply(value: value))
                waiting = nil
            }
            let timer = Task {
                try await Task.sleep(for: limit)
                finish(nil)
            }
            start { value in
                timer.cancel()
                finish(value)
            }
        }
        return reply.value
    }
    private struct Reply: @unchecked Sendable { var value: Any? } // only ever on the main thread

    @concurrent private static func read(_ file: URL) async -> String? { try? String(contentsOf: file, encoding: .utf8) }

    /// In the app the files are among its resources. Tests and benchmarks have the bundle that SwiftPM makes beside them.
    static func file(_ name: String) -> URL? {
        let folders = [Bundle.main.resourceURL, Bundle.main.bundleURL, Bundle(for: Drawings.self).bundleURL.deletingLastPathComponent()]
        return folders.lazy.compactMap(\.self).flatMap { folder in
            ["Drawing", "Sting_PreviewCore.bundle/Drawing", "Sting_PreviewCore.bundle/Contents/Resources/Drawing"].map { folder.appending(path: "\($0)/\(name)") }
        }.first { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    }

    private let navigation = StayingPut()
    private final class StayingPut: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.request.url?.absoluteString == "about:blank" && action.targetFrame?.isMainFrame == true ? .allow : .cancel)
        }

        var onEnd: (Any?) -> Void = { _ in }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onEnd(true) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { onEnd(nil) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { onEnd(nil) }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onEnd(nil) }
    }

    private static let page = """
    <!DOCTYPE html><html><head><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; worker-src blob:">
    </head><body></body></html>
    """

    private static let script = WebFile.text(PackageResources.drawings_js)
}

/// Answers a preview page that asks for drawings.
final class DrawingMessages: NSObject, WKScriptMessageHandlerWithReply {
    static let name = "draw"
    private let patience = Drawings.Patience()

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        let requests = (message.body as? [[Any]] ?? []).compactMap { item -> Drawings.Request? in
            guard item.count == 3, let kind = (item[0] as? String).flatMap(Drawings.Request.Kind.init), let source = item[1] as? String else { return nil }
            return Drawings.Request(kind: kind, source: source, dark: kind == .diagram && item[2] as? Bool == true)
        }
        return (await Drawings.shared.draw(requests, patience: patience), nil)
    }
}
