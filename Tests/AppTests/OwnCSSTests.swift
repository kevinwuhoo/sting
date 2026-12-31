import AppKit
import MarkdownCore
import TestCorpus
import Testing
import WebKit
@testable import AppCore
@testable import PreviewCore

/// A style sheet of the user's own must never load anything from the network, or from the disk.
@MainActor @Suite(.serialized) struct OwnCSSTests {
    /// Every way for CSS to name an address. `#` is the element for it.
    private static let ways = [
        "@import url(\"ADDRESS\");", "@import \"ADDRESS\";", "@im\\70ort 'ADDRESS' layer(x);",
        "@font-face { font-family: F#; src: url(\"ADDRESS\"); } # { font-family: F#; }",
        "# { background-image: url(\"ADDRESS\"); }", "# { background: url(ADDRESS) no-repeat; }", "# { background: URL( 'ADDRESS' ); }",
        "# { background: u\\72l(ADDRESS); }", "# { background: \\55 \\52 \\4c(\"ADDRESS\"); }", "# { background: \\000075rl(\"ADDRESS\") }",
        "# { background: url(\"\\68ttps\\3aADDRESS\"); }", "# { background: url(\"data:image/png,\"), url(\"ADDRESS\"); }",
        "# { background: image-set(\"ADDRESS\" 1x); }", "# { background: image-set(url(\"ADDRESS\") 1x); }", "# { background: -webkit-image-set(url(\"ADDRESS\") 1x); }",
        "# { --a: \"ADDRESS\"; background: image-set(var(--a) 1x); }", "# { --a: url(\"ADDRESS\"); background: var(--a); }", "# { background: src(\"ADDRESS\"); }",
        "# { background: -webkit-cross-fade(url(\"ADDRESS\"), url(\"ADDRESS\"), 50%); }", "# { background: cross-fade(url(\"ADDRESS\"), url(\"ADDRESS\"), 50%); }",
        "# { cursor: url(\"ADDRESS\"), auto; }", "# { display: list-item; list-style-image: url(\"ADDRESS\"); }", "#::before { content: url(\"ADDRESS\"); }", "# { content: url(\"ADDRESS\"); }",
        "# { border: 9px solid; border-image: url(\"ADDRESS\") 9; }", "# { mask-image: url(\"ADDRESS\"); }", "# { mask: url(\"ADDRESS#m\"); }", "# { -webkit-mask-box-image: url(\"ADDRESS\"); }",
        "# { filter: url(\"ADDRESS#f\"); }", "# { clip-path: url(\"ADDRESS#c\"); }", "# { float: left; shape-outside: url(\"ADDRESS\"); }", "# { offset-path: url(\"ADDRESS#p\"); }",
        "@property --p# { syntax: '<image>'; inherits: false; initial-value: url(\"ADDRESS\"); } # { background: var(--p#); }",
        "@media all { @supports (color: red) { # { &[data-secret*=\"let\"] { background: url(\"ADDRESS\"); } } } }",
        "@keyframes k# { from, to { background: url(\"ADDRESS\"); } } # { animation: k# 9s infinite; }",
        "# { background: url(\"data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' width='9' height='9'><style>@import 'ADDRESS';</style><image href='ADDRESS' width='9' height='9'/></svg>\"); }",
        "/* \" */ # { background: url(\"ADDRESS\"); } /* \" */", "# { color: red; background: url(ADDRESS", // the last, as it closes nothing
    ]

    /// How many connections each of them makes from a page with an element for it.
    private func connections(allowsRemoteImages: Bool, isSafe: Bool, scheme: String = "https:") async throws -> [Int] {
        var servers: [Server] = []
        for _ in Self.ways { servers.append(try await Server()) }
        let css = zip(Self.ways.indices, Self.ways).map { i, way in
            let address = "//127.0.0.1:\(servers[i].port)/a.svg", full = scheme + address
            return way.replacing("ADDRESS#", with: full + "\u{1}").replacing("3aADDRESS", with: "3a" + address).replacing("ADDRESS", with: full)
                .replacing(/([Fkp])#/) { "\($0.1)\(i)" }.replacing("#", with: "#way\(i)").replacing("\u{1}", with: "#")
        }.joined(separator: "\n")
        let html = Self.ways.indices.map { "<div id=\"way\($0)\" data-secret=\"a letter\">x</div>" }.joined()
        let view = PreviewView()
        view.frame.size = NSSize(width: 800, height: 600)
        view.keepRenderingWhenHidden()
        if isSafe { view.style = PreviewStyle(own: OwnCSS(css)) }
        try await view.loadPage(folder: URL(filePath: "/tmp"), allowsRemoteImages: allowsRemoteImages, extraStyle: isSafe ? "" : css)
        _ = try await view.call("return preview.splice(0, 0, 0, [html], null)", ["html": html])
        try await Task.sleep(for: .milliseconds(1200))
        return servers.map(\.connections)
    }

    /// What holds with nothing but the page's content policy, and that this test would notice a leak.
    @Test func thePolicyAloneIsNotEnough() async throws {
        #expect(try await connections(allowsRemoteImages: false, isSafe: false).allSatisfy { $0 == 0 })
        let found = try await connections(allowsRemoteImages: true, isSafe: false)
        let leaking = zip(Self.ways, found).filter { $1 > 0 }.map(\.0)
        if ProcessInfo.processInfo.environment["STING_LIST"] != nil { for (way, n) in zip(Self.ways, found) { print(n > 0 ? "LOADS " : "no    ", way) } }
        #expect(leaking.count > 10 && leaking.allSatisfy { !$0.hasPrefix("@im") && !$0.hasPrefix("@font-face") })
    }

    @Test(arguments: [true, false], ["https:", "http:", ""]) func nothingReachesTheNetwork(allowsRemoteImages: Bool, scheme: String) async throws {
        let found = try await connections(allowsRemoteImages: allowsRemoteImages, isSafe: true, scheme: scheme)
        for (way, n) in zip(Self.ways, found) { #expect(n == 0, "\(way)") }
    }

    @Test func whatComesOut() {
        for (css, safe) in [
            ("p { color: red }", "p { color: red }"),
            ("p{background:url(\"data:image/png;base64,AA==\")}", "p{background:url(\"data:image/png;base64,AA==\")}"),
            ("p{background:URL( DATA:image/png,a )}", "p{background:url(\"DATA:image/png,a\")}"),
            ("p{background:url(a.png)}", "p{background:blocked()}"), ("p{background:url(\"mdpreview://doc/a.png\")}", "p{background:blocked()}"),
            ("p{background:url(data:text/html,a)}", "p{background:blocked()}"), ("p{background:url(\"data:image/png,a\" foo(1))}", "p{background:blocked())}"),
            ("p{background:url(\"data:image/png,a\"", "p{background:url(\"data:image/png,a\")"), ("p{background:url(a\"b)}", "p{background:blocked()}"),
            ("@import 'a.css';p{}", "@blocked \"a.css\";p{}"), ("@FONT-face{}", "@blocked{}"), ("@Media print{}", "@Media print{}"), ("@charset \"utf-8\";", "@charset \"utf-8\";"),
            ("p{x:image-set('a' 1x)}", "p{x:blocked(\"a\" 1x)}"), ("p{x:\\75 rl(a)}", "p{x:blocked()}"), ("p{x:unknown(1)}", "p{x:blocked(1)}"),
            (".a\\:b{}", ".a\\3a b{}"), ("p{content:'\\201C'}", "p{content:\"“\"}"), ("p{content:'\"\\a <\\\nb'}", "p{content:\"\\22 \\a \\3c b\"}"),
            ("a/* x */.b{}", "a/**/.b{}"), ("a{}/* open", "a{}/**/"), ("p{content:'open\n}q{}", "p{content:blocked()\n}q{}"),
            ("@media (width<=9px){}</style><!--", "@media (width<=9px){}< /style>< !--"), ("\u{FEFF}p{}", "p{}"), ("a\\\nb", "ablocked()\nb"), ("\\", "blocked()"), ("'\\", "\"\""), ("url(\\", "blocked()"), ("", ""),
        ] { #expect(OwnCSS(css).text == safe, "\(css)") }
        #expect(!OwnCSS("p { color: rgb(1 2 3 / 50%) }").isShortened && OwnCSS("p { color: url(x) }").isShortened)
        #expect(!OwnCSS(String(repeating: "@media all{", count: 300_000)).text.contains(String(repeating: "@media all{", count: 51)))
    }

    /// WebKit reads the result as it would have read the original.
    @Test func ordinaryStyleSheetsStayAsTheyAre() async throws {
        let view = PreviewView()
        try await view.loadPage(folder: nil, allowsRemoteImages: false)
        let own = """
            @charset "utf-8";
            :root { --gap: calc(1em + 2px); } /* a comment; with { signs */
            @media (width < 600px) and (prefers-color-scheme: dark) { h1::before { content: "§ \\201C\\"" counter(x) ' '; color: color-mix(in srgb, red 20%, #0008) } }
            @supports (display: grid) { .block > :is(p, ul):not(.a\\:b):nth-child(2n + 1) { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)) !important; } }
            @layer a, b; @layer a { p { &:hover { margin: -1.5e1px +.5em } } }
            @keyframes x { 50.5% { transform: translate(-50%, 1px) rotate(4deg) } }
            td[align="right"], a[href^='https://'] { background: linear-gradient(90deg, #fff, transparent 30%), url('data:image/svg+xml,<svg xmlns="http://www.w3.org/2000/svg"/>'); }
            .größe, .日本 { font: italic 700 12px/1.5 "Helvetica Neue", serif; transition: all .2s cubic-bezier(.1, .7, 1, .1) }
            """
        let compact = try #require(PreviewStyle.Theme.compact.css), book = try #require(PreviewStyle.Theme.book.css)
        for css in [own, PreviewPage.css, compact, book, "p { color: red", "} p { color: red } q { color: ; margin: 0 }", "nonsense", "a { b: c; } }}} i { margin: 0 }"] {
            let safe = OwnCSS(css)
            #expect(!safe.isShortened)
            let rules = try await view.call("return [css, safe].map(text => { const s = new CSSStyleSheet(); s.replaceSync(text); return [...s.cssRules].map(r => r.cssText).join('\\n'); })", ["css": css, "safe": safe.text]) as? [String]
            #expect(rules?.first == rules?.last && rules?.first?.isEmpty == (css == "nonsense"), "\(css.prefix(40))")
        }
    }

    /// Random pieces put together. WebKit, which has the last word on what they mean, must find no address in what comes out.
    @Test func noMixtureNamesAnAddress() async throws {
        let pieces = ["url(", "u\\72 l(", "\\75rl(", "\"", "'", "\\", "\\\n", "\n", ")", "(", "}", "{", "a{b:", "p{background:", "p{content:", ";", "/*", "*/", "/", "*", "https://h.example/", "data:image/png,x", " ", "image-set(",
                      "src(", "@import ", "@media all{", "var(--a)", "--a:", "@", "\\3a", "\\29 ", "\0", "\r\n", "-", "url", "1x", "é", "<!--", "-->", "</style>", ",", "\u{C}", "\\22 ", "!important", "p{--a:", "p{background:url(data:image/png,x)}"]
        var random = Corpus.Random(seed: 11)
        let texts = (0..<4000).map { _ in OwnCSS((0..<Int.random(in: 3...24, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()).text }
        #expect(texts.allSatisfy { !$0.contains("</") })
        let view = PreviewView()
        try await view.loadPage(folder: nil, allowsRemoteImages: false)
        let found = try await view.call("""
            let images = 0;
            const bad = texts.filter(text => {
              const s = new CSSStyleSheet();
              s.replaceSync(text);
              const all = [...s.cssRules].map(r => r.cssText).join('\\n');
              const rest = all.replace(/url\\("data:image[^"\\\\]*"\\)/gi, () => { images++; return ''; }).replace(/"(?:[^"\\\\]|\\\\.)*"|\\\\./gs, ''); // strings and escapes
              return /url\\(|image-set\\(|src\\(|@import/i.test(rest);
            });
            return [images, ...bad.slice(0, 5)];
            """, ["texts": texts]) as? [Any]
        #expect(found?.count == 1 && (found?.first as? Int ?? 0) > 5, "\(found ?? [])")
    }

    /// Nor can a page with it, once it has left the app.
    @Test func exportedPagesLoadNothingEither() async throws {
        let server = try await Server(), address = "https://127.0.0.1:\(server.port)/a.png"
        let css = OwnCSS("</style><img src=\"\(address)\"><style> p { background: url(\"\(address)\"); color: rgb(1, 2, 3) } p::before { content: '</style><img src=\(address)>' }")
        let page = String(decoding: try await HTMLExport.page(for: TextSnapshot(copying: "text"), as: GFMDialect(), named: "a", folder: nil, allowsRemoteImages: true, style: PreviewStyle(own: css)), as: UTF8.self)
        for text in [page, page.replacing(/<meta http-equiv="Content-Security-Policy"[^>]*>/, with: "")] {
            let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
            view.loadHTMLString(text, baseURL: nil)
            try await Task.sleep(for: .milliseconds(700))
            #expect(try await view.evaluateJavaScript("document.images.length + ' ' + document.styleSheets.length") as? String == "0 2")
        }
        #expect(server.connections == 0)
    }
}
