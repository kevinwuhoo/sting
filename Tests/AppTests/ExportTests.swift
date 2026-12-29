import AppKit
import MarkdownCore
import Network
import Synchronization
import TestCorpus
import Testing
import WebKit
@testable import AppCore
@testable import PreviewCore

/// Opens exported files in a plain web view, which runs scripts and loads whatever a page asks for, as a browser does.
@MainActor private final class Browser: NSObject, WKNavigationDelegate, WKUIDelegate {
    let view: WKWebView
    private var loaded: CheckedContinuation<Void, Never>?
    /// Dialogs, new windows, and any page other than the file.
    var surprises: [String] = []

    init(dark: Bool = false) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        super.init()
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.navigationDelegate = self
        view.uiDelegate = self
    }

    func open(_ file: URL) async {
        await withCheckedContinuation { loaded = $0; view.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent()) }
    }
    func js(_ s: String) async throws -> Any? { try await view.callAsyncJavaScript(s, arguments: [:], in: nil, contentWorld: .page) }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded?.resume(); loaded = nil }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if loaded == nil, action.request.url?.fragment() == nil { surprises.append("\(action.request)"); return .cancel }
        return .allow
    }
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async { surprises.append(message) }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        surprises.append("window"); return nil
    }
}

/// Counts the connections that a page makes.
private final class Server: Sendable {
    let port: UInt16
    private let listener: NWListener
    private let count = Mutex(0)
    var connections: Int { count.withLock { $0 } }

    init() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        self.listener = listener
        port = await withCheckedContinuation { c in
            listener.stateUpdateHandler = { if case .ready = $0 { c.resume(returning: listener.port!.rawValue) } }
            listener.newConnectionHandler = { $0.cancel() }
            listener.start(queue: .global())
        }
        listener.newConnectionHandler = { [weak self] in self?.count.withLock { $0 += 1 }; $0.cancel() }
    }
    deinit { listener.cancel() }
}

extension Harness {
    /// The exported file as text.
    fileprivate func export(to file: URL) async throws -> String {
        try await document.exportHTML(to: file)
        return try String(contentsOf: file, encoding: .utf8)
    }
}

/// Exports `text` as an unsaved document.
@MainActor private func export(_ text: String, remote: Bool = false) async throws -> String {
    String(decoding: try await HTMLExport.page(for: TextSnapshot(copying: text as NSString), as: GFMDialect(), named: "Name", folder: nil, allowsRemoteImages: remote), as: UTF8.self)
}
/// Exports HTML as it is, without the Markdown parser, which makes text of some of it.
@MainActor private func export(blocks: [String]) async throws -> String {
    String(decoding: try await HTMLExport.page(of: blocks, named: "Name", folder: nil, allowsRemoteImages: false), as: UTF8.self)
}
private func title(_ page: String) -> Substring? { page.firstMatch(of: /<title>(.*?)<\/title>/)?.1 }
private func main(_ page: String) -> String { String(page[page.range(of: "<main>")!.upperBound...]) }

private func png(_ width: Int, _ height: Int) -> Data {
    NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!.representation(using: .png, properties: [:])!
}

@MainActor @Suite(.serialized) struct ExportTests {
    @Test(arguments: DocumentWindowController.Layout.allCases) func exportsUnsavedTextInEveryLayout(layout: DocumentWindowController.Layout) async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "My notes.md")
        try Data("# Title\n\ntext\n".utf8).write(to: file)
        let h = try await Harness(contentsOf: file)
        defer { h.close() }
        #expect(h.document.exportName == "My notes")
        let item = NSMenuItem()
        item.tag = layout.rawValue
        h.controller.changeLayout(item)
        var page = try await h.export(to: folder.appending(path: "a.html"))
        #expect(!h.document.isDocumentEdited)
        #expect(title(page) == "Title")
        h.select(0)
        h.type("Unsaved <words> 日本 & “🙂”\n\n")
        page = try await h.export(to: folder.appending(path: "a.html"))
        #expect(page.hasPrefix("<!DOCTYPE html>\n<html>\n<head>\n<meta charset=\"utf-8\">"))
        #expect(page.contains("日本 &amp; “🙂”"))
        #expect(h.document.isDocumentEdited)
        #expect(h.document.fileURL == file)
        #expect(h.editor.text.hasSuffix("# Title\n\ntext\n"))
        for machinery in ["content-visibility", "z-index", "pointer-events", "contain-intrinsic", "isolation", "<script", "mdpreview"] { #expect(!page.contains(machinery)) }
    }

    @Test func reportsWhatGoesWrong() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "a.md"), locked = folder.appending(path: "locked")
        try Data("text".utf8).write(to: file)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o500])
        let h = try await Harness(contentsOf: file)
        defer { h.close() }
        await #expect(throws: CocoaError.self) { try await h.document.exportHTML(to: locked.appending(path: "a.html")) }
        await #expect(throws: CocoaError.self) { try await h.document.exportHTML(to: file) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "text")
        HTMLExport.timeout = .zero
        defer { HTMLExport.timeout = .seconds(30) }
        await #expect(throws: HTMLExport.Failure.self) { try await h.document.exportHTML(to: folder.appending(path: "a.html")) }
        let item = NSMenuItem(title: "", action: #selector(MarkdownDocument.exportAsHTML), keyEquivalent: "")
        #expect(h.document.validateUserInterfaceItem(item))
    }

    @Test(arguments: [
        ("---\ntitle: From *front* & matter\n---\n# Heading", "From *front* &amp; matter"),
        ("---\ntitle: \"Say \\\"hi\\\"\" # note\nx: {a: b}\n---\n", "Say &quot;hi&quot;"),
        ("---\ntitle: 'It''s'\n---\n", "It's"),
        ("---\nx: |\n  title: no\ntitle: >\n  Two\n  lines\ny: 1\n---\n", "Two lines"),
        ("---\ntitle: [a, b]\n---\n# Heading", "Heading"),
        ("---\ntitle:\nsubtitle: x\n---\ntext\n\n## A *b* `c` </title><script>", "A b c </title><script>".replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")),
        ("text\n\n<h1 align=\"center\">\n  <img alt=\"Logo\" src=\"x.png\">\n</h1>\n\n# Later", "Logo"),
        ("no heading", "Name"),
        ("", "Name"),
        ("<table class=\"frontmatter\"><tr></tr></table>", "Name"),
    ]) func titles(text: String, expected: String) async throws {
        #expect(title(try await export(text)) ?? "" == expected)
    }

    /// Ordinary HTML that GitHub allows, and what other features of the app make.
    @Test func ordinaryHTMLSurvives() async throws {
        let kept = [
            #"<details open=""><summary>More</summary>text</details>"#, "<kbd>⌘</kbd>", "<sub>1</sub>", "<sup>2</sup>", "<br>",
            #"<table><tbody><tr><td align="right" colspan="2">x</td></tr></tbody></table>"#, #"<p align="center">x</p>"#,
            #"<img src="data:image/png;base64,AAAA" alt="a &amp; b" width="50%">"#, #"<img src="data:image/svg+xml,%3Csvg/%3E" alt="diagram">"#,
            #"<picture><source srcset="data:image/png;base64,AAAA 2x, data:image/gif;base64,BBBB" media="(prefers-color-scheme: dark)"><img src="data:image/png;base64,CCCC" alt="x"></picture>"#,
            #"<math display="block"><mfrac><mi mathvariant="normal">a</mi><msqrt><mn>2</mn></msqrt></mfrac></math>"#,
            #"<math><menclose notation="updiagonalstrike"><mi>x</mi></menclose></math>"#,
            #"<a href="mailto:a@b.c">x</a>"#, #"<a href="../other%20file.md#part">x</a>"#, #"<a name="here"></a>"#,
        ]
        let page = main(try await export(kept.map { "<div>" + $0 + "</div>" }.joined(separator: "\n\n")))
        for html in kept { #expect(page.contains("<div>" + html + "</div>")) }
        #expect(main(try await export("- [x] a\n- [ ] b\n\n<input type=CHECKBOX data-private=1 onclick=x> <input type=text>")).components(separatedBy: "<input type=\"checkbox\"").count == 4)
    }

    @Test func everyCheckboxIsDisabledAndUnknownAttributesAreGone() async throws {
        let page = main(try await export("- [x] a\n- [ ] b\n\n<input type=CHECKBOX data-private=1 onclick=x checked> <p data-x=1 style=\"color:red\" onclick=x>"))
        #expect(page.matches(of: /<input type="checkbox"[^>]* disabled>/).count == 3)
        #expect(page.matches(of: /<input/).count == 3)
        for bad in ["data-", "onclick", "style"] { #expect(!page.contains(bad)) }
    }

    /// As images, so that nothing in them can act.
    @Test func drawingsBecomeImages() async throws {
        let page = main(try await export("<svg width='9' aria-label='dot' onload=x><circle r=\"4\" fill=\"url(#g)\" stroke=\"url(http://x)\" onclick=x /><use href='#a'/><foreignObject><p>x</p></foreignObject></svg>"))
        let image = try #require(page.firstMatch(of: /<img src="data:image\/svg\+xml,([^"]*)" alt="dot" width="9" aria-label="dot">/))
        #expect(image.1.removingPercentEncoding == ##"<svg width="9" xmlns="http://www.w3.org/2000/svg" font-family="-apple-system, system-ui, sans-serif" font-size="15"><circle r="4" fill="url(#g)"></circle></svg>"##)
        #expect(!page.contains("<svg"))
    }

    @Test func codeKeepsItsTextAndGetsColours() async throws {
        let long = String(repeating: "let a = 1\n", count: 3000)
        let page = main(try await export("```swift\nlet s = \"<b>&\" // hi\n```\n\n```nope\nlet x\n```\n\n```js\n\(String(repeating: "let a;", count: 1000))\n```\n\n```swift\n\(long)```\n\n```swift\n\(String(repeating: long, count: 8))```"))
        #expect(page.contains(##"<pre lang="swift"><code><span class="code-keyword">let</span> s = <span class="code-string">&quot;&lt;b&gt;&amp;&quot;</span> <span class="code-comment">// hi</span>"##))
        #expect(page.contains(#"<pre lang="nope"><code>let x"#))
        let keywords = page.components(separatedBy: "\"code-keyword\"").count - 1
        #expect((3000 + 300...3000 + 350).contains(keywords), "\(keywords)") // the last is too long, and so is the line of JavaScript
    }

    // MARK: Images

    @Test func localImagesGoIntoTheFile() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let docs = folder.appending(path: "my docs")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try png(7, 5).write(to: docs.appending(path: "a b.png"))
        try png(9, 5).write(to: folder.appending(path: "up.png"))
        try Data("secret".utf8).write(to: folder.appending(path: "secret.txt"))
        try FileManager.default.createSymbolicLink(at: docs.appending(path: "link.png"), withDestinationURL: folder.appending(path: "secret.txt"))
        #expect(mkfifo(docs.appending(path: "pipe.png").path(percentEncoded: false), 0o600) == 0)
        #expect(FileManager.default.createFile(atPath: docs.appending(path: "huge.png").path(percentEncoded: false), contents: nil))
        try FileHandle(forWritingTo: docs.appending(path: "huge.png")).truncate(atOffset: UInt64(HTMLExport.maxImageSize) + 1)
        let file = docs.appending(path: "x.md")
        try Data("""
            ![one](a%20b.png) ![two](../up.png?raw=1) ![<not>](link.png) ![text](../secret.txt) ![gone](no.png) ![big](huge.png) ![pipe](pipe.png) ![web](https://example.com/a.png)

            <picture><source srcset="no.png, ../up.png 1x" media="(min-width: 1px)"><source srcset="no.png"><img src="no.png" alt="set"></picture>
            """.utf8).write(to: file)
        let h = try await Harness(contentsOf: file)
        defer { h.close() }
        let out = folder.appending(path: "elsewhere/x.html")
        try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        let page = try await h.export(to: out)
        #expect(page.contains("&lt;not&gt; text gone big pipe web</p>"))
        #expect(!page.contains("c2VjcmV0") && !page.contains("example.com") && !page.contains("my%20docs"))
        #expect(page.contains("img-src data:;"))
        #expect(page.components(separatedBy: "<source").count == 2)
        let browser = Browser()
        await browser.open(out)
        #expect(try await browser.js("return [...document.images].map(i => i.naturalWidth)") as? [Int] == [7, 9, 9])
    }

    @Test func webImagesStayOnTheWebAndNeedTheSetting() async throws {
        let text = "![a](https://example.com/a.png?x=1&y=2) ![b](http://example.com/b.png) ![c](//example.com/c.png)"
        #expect(!(try await export(text)).contains("example.com"))
        let page = try await export(text, remote: true)
        #expect(page.contains(#"<img src="https://example.com/a.png?x=1&amp;y=2" alt="a"> b c</p>"#))
        #expect(page.contains("img-src data: https:;"))
    }

    // MARK: Looks

    private static let sample = """
        ---
        title: Sample
        tags: [a, b]
        ---
        # Heading *one* 日本語

        Text with **bold**, `code`, <kbd>⌘K</kbd>, a [link](#two), a footnote[^1] and an [address](https://example.com/).

        - [x] done
        - [ ] open

        1. one

           more
        2. two

        > [!WARNING]
        > Careful

        > quote

        | a | b |
        |---|--:|
        | 1 | 2 |

        <img align="right" width="40" height="30" src="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='40' height='30'%3E%3Crect width='40' height='30' fill='red'/%3E%3C/svg%3E">

        Beside the picture.

        ```swift
        let x = "a" // b
        ```

        <details><summary>More</summary>

        Hidden

        </details>

        <pre>

        blank line above</pre>

        ---

        ## Two

        <svg viewBox="0 0 40 10" width="80" height="20"><g fill="green"><circle cx="5" cy="5" r="4"/></g><text x="12" y="8" font-size="8">hi</text></svg> after

        [^1]: The note.
        """

    @Test(arguments: [false, true]) func looksLikeThePreview(dark: Bool) async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let text = Self.sample + "\n\n" + Corpus.mixed(bytes: 20_000)
        let h = try await Harness(text)
        defer { h.close() }
        h.controller.window!.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let file = folder.appending(path: "a.html")
        _ = try await h.export(to: file)
        let browser = Browser(dark: dark)
        browser.view.frame.size = h.preview.frame.size
        await browser.open(file)
        // Every element with its text, its box and its style. Drawings are images and task
        // boxes are disabled in the file, and code far down may
        // not have its colours yet in the preview.
        let describe = """
            for (const g of document.querySelectorAll('body > main > div')) g.style.contentVisibility = 'visible';
            await new Promise(done => setTimeout(done, 300));
            return [...document.querySelectorAll('.block *')].filter(e => !e.closest('svg') && !['span', 'input'].includes(e.localName) && !(e.localName === 'img' && e.src.includes('circle'))).map(e => {
              const r = e.getBoundingClientRect(), s = getComputedStyle(e);
              return [e.localName, e.id, e.childElementCount && !['pre', 'code'].includes(e.localName) ? '' : e.textContent, Math.round(r.left), Math.round(r.top + scrollY), Math.round(r.width), Math.round(r.height),
                s.color, s.backgroundColor, s.font, s.margin, s.padding, s.border, s.display, s.listStyle, s.textAlign].join('|');
            });
            """
        let want = try #require(try await h.js(describe) as? [String]), have = try #require(try await browser.js(describe) as? [String])
        #expect(want.count > 300)
        #expect(want.count == have.count)
        let different = zip(want, have).filter { $0 != $1 }
        #expect(different.isEmpty, "\(different.count): \(different.prefix(3))")
        #expect(try await browser.js("return getComputedStyle(document.body).backgroundColor") as? String == (dark ? "rgb(30, 30, 30)" : "rgb(255, 255, 255)"))

        #expect(try await browser.js("return [...document.querySelectorAll('a[href^=\"#\"]')].filter(a => !document.getElementById(decodeURIComponent(a.hash.slice(1)))).length") as? Int == 0)
        _ = try await browser.js("document.querySelector('a[href=\"#two\"]').click()")
        try await h.until("jump") { try await browser.js("return Math.abs(document.getElementById('two').getBoundingClientRect().top) < 30") as? Bool == true }

        // To look at: STING_SNAPSHOTS=<folder>
        if let target = ProcessInfo.processInfo.environment["STING_SNAPSHOTS"] {
            _ = try await browser.js("scrollTo(0, 0)")
            for (name, view) in [("file", browser.view), ("preview", h.preview as WKWebView)] {
                let image = try await view.takeSnapshot(configuration: nil)
                try NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: URL(filePath: target).appending(path: "\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }

    /// Typing goes on while a long document is exported.
    @Test(arguments: [false, true]) func diagramsAndFormulasAreDrawn(dark: Bool) async throws {
        let h = try await Harness("# Energy $E_0$\n\n- [x] done\n\nText $\\underline{\\overline{x}}$ and $\\nope$\n\n```math\n\\begin{array}{|c|}\\hline a \\\\ b \\end{array} \\tag{1}\n```\n\n```mermaid\nflowchart LR\n  A[Start] --> B[End]\n```\n")
        defer { h.close() }
        h.preview.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        h.preview.frame.size.width = 800
        try await h.preview.finishDrawings()
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "a.html")
        let page = try await h.export(to: file)
        #expect(title(page) == "Energy E_0" && !page.contains(TaskBox.attribute) && page.contains("\\nope"))
        let browser = Browser(dark: dark)
        await browser.open(file)
        #expect(try await browser.js("return document.images[0].decode().then(() => document.images[0].currentSrc)") as? String == h.js("return document.images[0].src") as? String)
        #expect(try await browser.js("return document.images[0].alt") as? String == "Diagram (flowchart): Start, End")
        #expect(try await browser.js("return document.querySelector('input').checked && document.querySelector('input').disabled") as? Bool == true)
        // Each part of each formula, as the preview has it.
        let look = """
            return [...document.querySelectorAll('.drawn math, .drawn math *')].map(e => {
              const s = getComputedStyle(e), r = e.getBoundingClientRect();
              return [e.localName, Math.round(r.width), Math.round(r.height), s.color, s.borderWidth, s.borderStyle, s.padding, s.textAlign, s.transform, s.position].join(' ');
            });
            """
        let want = try #require(await h.js(look) as? [String])
        #expect(want.count > 15)
        let have = try #require(await browser.js(look) as? [String])
        #expect(have.count == want.count)
        let different = zip(want, have).filter { $0 != $1 }
        #expect(different.isEmpty, "\(different)")
    }

    @Test func aLongDocumentLeavesTheAppFree() async throws {
        let text = Corpus.mixed(bytes: 1_000_000)
        var longest = Duration.zero, last = ContinuousClock.now
        let ticks = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2))
                longest = max(longest, .now - last)
                last = .now
            }
        }
        let start = ContinuousClock.now
        let page = try await export(text)
        let time = ContinuousClock.now - start
        ticks.cancel()
        print("1 MB: \(time), main thread busy for at most \(longest)")
        #expect(page.utf8.count > 1_000_000)
        #expect(time < .seconds(10))
        #expect(longest < .milliseconds(500))
    }
}

@MainActor @Suite(.serialized) struct ExportSecurityTests {
    /// "PWN" stands for a script that leaves a trace (without "=", or the parser would make text of a tag), and "WEB" for the address of a server that counts connections.
    private static let hostile = [
        "<script>PWN</script>", "<SCRIPT SRC=//WEB/x.js></SCRIPT>", "<img src=x onerror=PWN>", "<img src=x onerror=PWN//", "<svg onload=PWN>", "<svg/onload=PWN>",
        "<svg><script>PWN</script></svg>", "<svg><script href='data:text/javascript,PWN'/></svg>", "<svg><g onload=PWN></g><animate onbegin=PWN attributeName=x dur=1s></svg>",
        "<svg><set attributeName=onmouseover to=PWN /></svg>", "<svg><a href='javascript:PWN'><text y=9>x</text></a></svg>",
        "<svg><a><animate attributeName=href values='javascript:PWN'/><text y=9>x</text></a></svg>",
        "<svg><image href='http://WEB/i.png'/><use href='http://WEB/i.svg#a'/></svg>", "<svg><foreignObject><iframe src='http://WEB/'></iframe><img src=x onerror=PWN></foreignObject></svg>",
        "<svg><style>@import 'http://WEB/s.css';</style><rect fill=\"url(http://WEB/f#a)\" width=9 height=9 /></svg>", "<svg><rect filter='url(http://WEB/f#a)' style='fill:url(http://WEB/g)' /></svg>",
        "<math><a xlink:href='javascript:PWN'>x</a><mtext href='javascript:PWN'>x</mtext></math>", "<math href='javascript:PWN'>x</math>", "<math><maction actiontype='statusline#http://WEB' xlink:href='javascript:PWN'>x</maction></math>",
        "<math><annotation-xml encoding='text/html'><img src=x onerror=PWN></annotation-xml></math>",
        "<a href='javascript:PWN'>x</a>", "<a href=' &#1;JaVa&#10;Script:PWN'>x</a>", "<a href='java&Tab;script&colon;PWN'>x</a>", "<a href='java&#1;script:PWN'>x</a>", "<a href='data:text/html,<script>PWN</script>'>x</a>",
        "<a href='vbscript:PWN'>x</a>", "<a href='blob:null/x'>x</a>", "<a href='file:///etc/passwd'>x</a>", "<a href='x' ping='http://WEB/ping'>x</a>", "[x](javascript:PWN)", "[x](<java\tscript:PWN>)", "<javascript:PWN>",
        "<iframe src='javascript:parent.PWN'></iframe>", "<iframe srcdoc='<script>parent.PWN</script>'></iframe>", "<iframe src=http://WEB/></iframe>", "<object data='http://WEB/'></object>", "<object data='javascript:PWN'></object>",
        "<embed src='http://WEB/'>", "<embed src='data:text/html,<script>parent.PWN</script>'>", "<applet code=x codebase='http://WEB/'></applet>", "<frameset onload=PWN><frame src='http://WEB/'></frameset>",
        "<base href='http://WEB/'>", "<base target=_blank>", "<meta http-equiv=refresh content='0;url=http://WEB/'>", "<meta http-equiv=refresh content='0;url=javascript:PWN'>", "<meta http-equiv=set-cookie content=a=b>",
        "<link rel=stylesheet href='http://WEB/s.css'>", "<link rel=preconnect href='http://WEB'>", "<link rel=preload as=image href='http://WEB/p'>", "<link rel=icon href='http://WEB/i'>", "<link rel=prefetch href='http://WEB/p'>",
        "<style>@import 'http://WEB/s.css'; body { background: url(http://WEB/b) }</style>", "<p style=\"background: url('http://WEB/b')\">x</p>", "<div style='position:fixed;inset:0;background:red'>x</div>",
        "<img src='http://WEB/i.png'>", "<img src='//WEB/i.png'>", "<img srcset='http://WEB/i.png 1x, http://WEB/j.png 2x'>", "<img srcset='data:image/png;base64,AA,http://WEB/i.png 2x'>", "<img src=x lowsrc='http://WEB/l' longdesc='http://WEB/d'>",
        "<img src='data:text/html,<script>PWN</script>'>", "<img src=\"data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' onload='PWN'><image href='http://WEB/i'/></svg>\">",
        "<picture><source srcset='http://WEB/s.png'><img src='http://WEB/i.png'></picture>", "<input type=image src='http://WEB/i' onerror=PWN>", "<input type=checkbox onfocus=PWN autofocus>",
        "<video src='http://WEB/v' poster='http://WEB/p' autoplay onerror=PWN></video>", "<audio src='http://WEB/a' autoplay></audio>", "<video><source src='http://WEB/v' onerror=PWN><track default src='http://WEB/t'></video>",
        "<table background='http://WEB/b'><tr><td background='http://WEB/b'>x</td></tr></table>", "<body onload=PWN background='http://WEB/b'>", "<html manifest='http://WEB/m' onclick=PWN>",
        "<form action='javascript:PWN'><button>x</button><input type=submit></form>", "<form action='http://WEB/'><button formaction='javascript:PWN'>x</button></form>", "<button form=f formaction='http://WEB/'>x</button><isindex action='javascript:PWN'>",
        "<p tabindex=0 autofocus onfocus=PWN>x</p>", "<details open ontoggle=PWN>x</details>", "<select autofocus onfocus=PWN></select>", "<marquee onstart=PWN>x</marquee>", "<div popover id=pop onbeforetoggle=PWN>x</div><button popovertarget=pop>x</button>",
        "<dialog open onclose=PWN>x</dialog>", "<p onanimationstart=PWN class=x>x</p>", "<template><script>PWN</script></template>", "<div><template shadowrootmode=open><script>PWN</script></template></div>",
        // Names that shadow the members a filter reads.
        "<form id=f onclick=PWN><input name=attributes><input name=childNodes><input name=firstChild><input name=nodeName><input name=getAttributeNames><img src=x onerror=PWN></form>",
        "<img name=createElement src=x onerror=PWN><form name=querySelector></form><img name=implementation>", "<x-y is=z onclick=PWN><custom-element src=http://WEB/>",
        // Markup that turns into something else when it is parsed again.
        "<noscript><p title=\"</noscript><img src=x onerror=PWN>\"></noscript>", "<svg></p><style><a id=\"</style><img src=x onerror=PWN>\"></svg>", "<math><mtext><table><mglyph><style><!--</style><img title=\"--&gt;&lt;img src=x onerror=PWN&gt;\">",
        "<math><mtext><table><mglyph><style><math><img src onerror=PWN></style></mglyph></table></mtext></math>", "<form><math><mtext></form><form><mglyph><style></math><img src onerror=PWN>",
        "<svg><![CDATA[><img src=x onerror=PWN>]]></svg>", "<svg><desc><![CDATA[</desc><script>PWN</script>]]></svg>", "<math><mi><![CDATA[<img src=x onerror=PWN>]]></mi></math>", "<svg><title><style><img src=\"</style><img src=x onerror=PWN>\"></title></svg>",
        "<!--><img src=x onerror=PWN>-->", "<!--x--!><img src=x onerror=PWN>", "<! foo=\"><img src=x onerror=PWN>\">", "<?xml ><img src=x onerror=PWN>?>", "<![if x]><img src=x onerror=PWN><![endif]>", "</p title=\"><img src=x onerror=PWN>\">",
        "<xmp><p title=\"</xmp><img src=x onerror=PWN>\"></xmp>", "<plaintext><img src=x onerror=PWN>", "<textarea><p title=\"</textarea><img src=x onerror=PWN>\">", "<title><p title=\"</title><img src=x onerror=PWN>\">",
        "<p title='\"><img src=x onerror=PWN>'>x</p>", "<p title=\"&quot;&gt;&lt;img src=x onerror=PWN&gt;\">x</p>", "<p id='`><img src=x onerror=PWN>`'>x</p>", "&lt;script&gt;PWN&lt;/script&gt;", "`<img src=x onerror=PWN>`",
        "```js\"><img/src=x/onerror=PWN>\n</code></pre><script>PWN</script>\n```", "```js\n// </span><script>PWN</script>\n```", "# x <img src=x onerror=PWN> {#\"><script>PWN</script>}", "[^1]\n\n[^1]: <img src=x onerror=PWN>",
        "![\"><img src=x onerror=PWN>](no.png)", "![x](no.png '\"><img src=x onerror=PWN>')", "<h1 \"='><script>PWN</script>'>x</h1>", "<a href=\"\\\\\\\\WEB\\\\x\">x</a> <a href='//WEB/x'>x</a> <a href='/&#1;/WEB/x'>x</a>",
        "```mermaid\nflowchart TD\n A[\"<img src='http://WEB/i' onerror='PWN'>\"] --> B[\"<script>PWN</script>\"]\n click A \"javascript:PWN\"\n style A fill:url(http://WEB/f)\n```",
        "$$\\href{javascript:PWN}{x} \\text{</style><script>PWN</script>} \\includegraphics{http://WEB/i}$$", "```math\n\\color{red;}</style><script>PWN</script>{x}\n```", "$\\textcolor{url(http://WEB/c)}{x}\\class{x\" onclick=\"PWN}{y}$",
        "<span class=math>\\text{</span><img src=x onerror=PWN>}</span>",
        "a\u{0}b<img src=x onerror\u{0}=PWN> <im\u{0}g src=x onerror=PWN>", "<svg><p><img src=x onerror=PWN></svg>", "<math><p><style><img src=x onerror=PWN></style></math>",
    ]

    /// Loads a page, then touches everything in it. Returns what was run or asked for.
    private func provoke(_ page: String, _ server: Server) async throws -> [String] {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "a.html")
        try Data(page.utf8).write(to: file)
        let browser = Browser(), before = server.connections
        await browser.open(file)
        _ = try? await browser.js("""
            for (const e of document.querySelectorAll('body *')) {
              for (const type of ['click', 'focus', 'mouseover', 'toggle', 'load', 'error', 'animationstart', 'submit']) {
                if (type === 'click' && e.closest('a[href]') && !/^(javascript|data|vbscript|blob):/i.test(e.closest('a[href]').href)) continue;
                e.dispatchEvent(new MouseEvent(type, { bubbles: true, cancelable: true }));
              }
              e.focus?.();
            }
            """)
        try await Task.sleep(for: .milliseconds(500))
        let traces = try? await browser.js("return Object.keys(window).filter(k => k.startsWith('pwned'))") as? [String]
        return browser.surprises + (traces ?? ["the page is gone"]) + (server.connections > before ? ["the network"] : [])
    }

    private func armed(_ server: Server) -> [String] {
        Self.hostile.enumerated().map { $1.replacingOccurrences(of: "PWN", with: "window.pwned\($0)++").replacingOccurrences(of: "WEB", with: "127.0.0.1:\(server.port)") }
    }

    /// Also without the content policy, which would hide a mistake.
    @Test(arguments: [true, false]) func hostileDocumentsDoNothing(hasPolicy: Bool) async throws {
        let server = try await Server(), hostile = armed(server)
        // All together, and one by one, since an open tag can swallow the next.
        var pages = [try await export(hostile.joined(separator: "\n\n")), try await export(hostile.joined()), try await export(blocks: hostile), try await export(blocks: [hostile.joined()])]
        if !hasPolicy {
            for text in hostile { pages[1] += main(try await export(text)) }
        }
        for page in pages {
            #expect(page.contains("Content-Security-Policy"))
            #expect(try await provoke(hasPolicy ? page : page.replacing(/<meta http-equiv.*>/, with: ""), server) == [])
        }
        #expect(server.connections == 0) // nor while exporting
    }

    /// The test above would notice.
    @Test func hostileInputsWorkWithoutTheFilter() async throws {
        let server = try await Server(), hostile = armed(server)
        let samples = ["<script>", "<img src=x onerror=PWN>", "<svg onload=PWN>", "<a href='java&Tab;", "<iframe src=http", "<meta http-equiv=refresh content='0;url=http", "<style>", "<img src='http",
                       "<form id=f", "<noscript>", "<!--x--!>"]
        for sample in samples {
            let i = try #require(Self.hostile.firstIndex { $0.hasPrefix(sample) })
            #expect(try await provoke("<!DOCTYPE html>" + hostile[i], server) != [], "\(sample)")
        }
    }

    /// Puts pieces of markup together at random, and checks what a browser makes of the result against lists of its own.
    @Test func onlyKnownElementsAndAttributesComeOut() async throws {
        var random = Corpus.Random(seed: 11)
        let pieces = Self.hostile + ["<svg>", "</svg>", "<math>", "</math>", "<mtext>", "<mi>", "<annotation-xml encoding=text/html>", "<foreignObject>", "<desc>", "<title>", "<style>", "</style>", "<table>", "<tr>", "<td>", "</table>", "<form>", "</form>",
                                     "<a href=x>", "</a>", "<b>", "</b>", "<p>", "</p>", "<li>", "<select>", "<option>", "<template>", "<noscript>", "</noscript>", "<!--", "-->", "\"", "'", ">", "<", "\n\n", "\n", " ", "`", "<br>", "<pre>\n", "<details>", "<ruby><rt>",
                                     "<![CDATA[", "]]>", "<mglyph>", "<malignmark>", "<object>", "<button>", "<h1>", "<caption>", "<col>", "<font color=red>", "<svg><desc>", "<img alt='<b>' src='data:image/png,\">'>"]
        let texts = (0..<300).map { _ in (0..<12).map { _ in pieces.randomElement(using: &random)! }.joined() }
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for part in 0..<10 {
            let some = Array(texts[part * 30..<part * 30 + 30])
            let page = part.isMultiple(of: 2) ? try await export(some.joined(separator: "\n\n"), remote: true) : try await export(blocks: some)
            let file = folder.appending(path: "a.html")
            try Data(page.utf8).write(to: file)
            let browser = Browser()
            await browser.open(file)
            let bad = try await browser.js("""
                const bad = [], tags = /^(a|abbr|address|article|aside|b|big|br|caption|center|cite|code|col|colgroup|dd|del|details|div|dl|dt|em|font|h[1-6]|hr|i|img|input|ins|kbd|li|main|mark|ol|p|picture|pre|rb|rp|rt|rtc|ruby|s|samp|section|small|source|span|strong|sub|summary|sup|table|tbody|td|tfoot|th|thead|tr|tt|u|ul|var|wbr|math|m(i|n|o|s|text|space|row|frac|sqrt|root|style|error|padded|phantom|sub|sup|subsup|under|over|underover|multiscripts|prescripts|table|tr|td)|semantics|annotation|none)$/;
                const names = /^(id|class|title|lang|dir|hidden|align|role|aria-[a-z]+|name|href|src|srcset|media|alt|width|height|type|checked|disabled|open|start|value|color|encoding|colspan|display)$/;
                for (const e of document.body.querySelectorAll('*')) {
                  if (!tags.test(e.localName)) bad.push(e.localName);
                  for (const { name, value } of e.attributes) {
                    if (!names.test(name)) bad.push(name);
                    if (name === 'href' && !/^(https?:|mailto:|#|[^:]*$)/.test(value) || name === 'href' && /^[/\\\\]{2}/.test(value)) bad.push(value);
                    if (name === 'src' && !/^(data:image\\/|https:)/.test(value)) bad.push(value);
                    if ((name === 'src' || name === 'srcset') && !['img', 'source'].includes(e.localName)) bad.push(e.outerHTML);
                  }
                }
                return bad;
                """) as? [String]
            #expect(bad == [])
        }
    }
}
