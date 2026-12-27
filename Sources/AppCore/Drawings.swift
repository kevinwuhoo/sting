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
            ["Drawing", "Sting_AppCore.bundle/Drawing", "Sting_AppCore.bundle/Contents/Resources/Drawing"].map { folder.appending(path: "\($0)/\(name)") }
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

    private static let script = """
    globalThis.workers = {};
    globalThis.load = (library, code) => {
      const own = `;(${library === 'mermaid' ? diagrams : formulas})();`;
      const url = URL.createObjectURL(new Blob([code, own], { type: 'text/javascript' }));
      workers[library] = new Worker(url);
      return ask(library).then(() => { URL.revokeObjectURL(url); return true; });
    };
    // One question at a time. Without one, it answers once the library is there.
    const ask = (library, ...question) => new Promise((done, fail) => {
      workers[library].onmessage = e => 'error' in e.data ? fail(e.data.error) : done(e.data);
      workers[library].onerror = () => fail('Can’t be drawn right now');
      workers[library].postMessage(question);
    });

    // These two run in the workers.
    function formulas() {
      onmessage = ({ data: [source, displayMode] }) => {
        try {
          postMessage({ math: source === undefined ? '' : temml.renderToString(source, { displayMode, throwOnError: true, xml: true, trust: false, maxSize: [50, 600], macros: {} }) });
        } catch (e) { postMessage({ error: String(e?.message ?? e) }); }
      };
    }
    function diagrams() {
      const config = {
        startOnLoad: false, securityLevel: 'strict', htmlLabels: false, imageLabels: false,
        secure: ['secure', 'securityLevel', 'startOnLoad', 'maxTextSize', 'maxEdges', 'htmlLabels', 'imageLabels', 'themeCSS'],
      };
      onmessage = async ({ data: [source, dark] }) => {
        try {
          if (source === undefined) return postMessage({});
          const { svg, width, height, diagramType } = await mermaid.render('diagram', source, { config: { ...config, theme: dark ? 'dark' : 'default' } });
          postMessage({ svg, width, height, diagramType });
        } catch (e) { postMessage({ error: String(e?.message ?? e) }); }
      };
    }

    globalThis.draw = async items => {
      const made = [];
      for (const [kind, source, dark] of items) {
        try { made.push(kind === 'diagram' ? await diagram(source, dark) : await formula(source, kind === 'display')); }
        catch (e) { made.push({ error: reason(e) }); }
      }
      return made;
    };

    // One short line. The source is shown beside it.
    function reason(e) {
      const text = String(e?.message ?? e).split('\\n')[0].replace(/\\p{M}/gu, '');
      if (text.startsWith('No diagram type detected')) return 'Unknown kind of diagram';
      const short = text.replace(/ at (position \\d+|end of input): .*/, '').trim();
      return short.length > 160 ? short.slice(0, 160) + '…' : short;
    }

    // What is slow to lay out or paint is tried here first, and what is too large never gets to the preview.
    async function formula(source, isDisplay) {
      if (source.length > 20000) throw 'This formula is too long';
      const { math } = await ask('temml', source.trim(), isDisplay);
      const trial = document.createElement('div');
      trial.innerHTML = math;
      if (trial.querySelectorAll('*').length > 10000 || trial.querySelector(':scope' + ' > *'.repeat(200))) throw 'This formula is too complex';
      document.body.append(trial);
      trial.offsetHeight;
      trial.remove();
      return { math };
    }

    async function diagram(source, dark) {
      const { svg, width, height, diagramType } = await ask('mermaid', source, dark);
      if (!(width > 0 && height > 0)) throw 'This diagram is empty';
      if (width > 30000 || height > 30000 || svg.length > 3e6) throw 'This diagram is too large';
      const root = new DOMParser().parseFromString(svg, 'image/svg+xml').documentElement;
      root.setAttribute('width', width);
      root.setAttribute('height', height);
      const drawing = new XMLSerializer().serializeToString(root);
      const image = new Image(width, height);
      image.src = 'data:image/svg+xml,' + encodeURIComponent(drawing);
      await image.decode();
      const canvas = document.createElement('canvas');
      canvas.width = Math.min(width, 2000);
      canvas.height = Math.min(height, 2000);
      const context = canvas.getContext('2d');
      context.drawImage(image, 0, 0, canvas.width, canvas.height);
      context.getImageData(0, 0, 1, 1); // waits for the drawing
      // Read aloud by VoiceOver: the author's description, or else the words in the diagram.
      const words = list => [...list].map(e => e.textContent.trim()).filter(Boolean);
      const own = words([...root.children].filter(e => e.localName === 'title' || e.localName === 'desc'));
      const label = own.length ? own.join('. ') : `Diagram (${root.getAttribute('aria-roledescription') || diagramType}): ` + words(root.querySelectorAll('text')).join(', ');
      return { svg: drawing, width: String(width), height: String(height), label: label.slice(0, 500) };
    }
    return true;
    """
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
