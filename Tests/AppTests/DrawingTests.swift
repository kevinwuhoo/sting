import AppKit
import Network
import Synchronization
import Testing
import WebKit
@testable import AppCore
@testable import PreviewCore

@MainActor @Suite(.serialized) struct DrawingTests {
    private static let diagram = "```mermaid\nflowchart LR\n  A[Start] --> B[End]\n```"

    @Test func aDocumentWithoutAnyLoadsNothing() async throws {
        let h = try await Harness("# Text\n\nCosts $5 and $10.\n\n```swift\nlet a = \"$x$\"\n```\n")
        defer { h.close() }
        try await h.preview.finishDrawings()
        #expect(Drawings.shared.view == nil)
        #expect(try await h.js("return document.querySelectorAll('.drawing').length") as? Int == 0)
    }

    @Test func diagramsAreImagesAndFormulasAreMathML() async throws {
        let h = try await Harness("Inline $x_1$ and\n\n$$\na \\\\ b\n$$\n\n```math\n\\frac{1}{2}\n```\n\n\(Self.diagram)\n\n- in a list\n\n  ```mermaid\n  pie title Pets\n    \"Dogs\" : 3\n  ```\n")
        defer { h.close() }
        try await h.preview.finishDrawings()
        #expect(try await h.js("return [...document.querySelectorAll('.drawing')].map(e => e.className)") as? [String]
            == ["drawing inline drawn", "drawing display drawn", "drawing display drawn", "drawing diagram drawn", "drawing diagram drawn"])
        #expect(try await h.js("return [...document.querySelectorAll('math')].map(e => e.namespaceURI === 'http://www.w3.org/1998/Math/MathML' && e.getBoundingClientRect().width > 5)") as? [Bool] == [true, true, true])
        #expect(try await h.js("return document.querySelectorAll('mfrac').length") as? Int == 1)
        #expect(try await h.js("return [...document.images].every(i => i.complete && i.naturalWidth > 50 && i.getBoundingClientRect().height > 20)") as? Bool == true)
        #expect((try await h.js("return document.images[0].alt") as? String) == "Diagram (flowchart): Start, End")
        #expect(try await h.pageMatchesText())
        try await h.pageHeightIsExact(after: "drawing")
    }

    @Test func invalidOnesShowTheirSourceAndWhy() async throws {
        let h = try await Harness("A $\\nope$ b\n\n```mermaid\nflowchart TD\n A -->\n```\n\n```mermaid\nwhat\n```\n")
        defer { h.close() }
        try await h.preview.finishDrawings()
        let texts = try #require(await h.js("return [...document.querySelectorAll('.drawing')].map(e => [e.firstChild.textContent, e.querySelector('small').textContent.trim()])") as? [[String]])
        #expect(texts[0] == ["\\nope", "Unsupported function name: \\nope"])
        #expect(texts[1][0] == "flowchart TD\n A -->\n" && texts[1][1].contains("line 2") && !texts[1][1].contains("\n"))
        #expect(texts[2] == ["what\n", "Unknown kind of diagram"])
        #expect(try await h.js("return document.images.length") as? Int == 0)
    }

    @Test func theAuthorCanDescribeADiagram() async throws {
        let h = try await Harness("```mermaid\nflowchart LR\n  accTitle: How we publish\n  accDescr: From draft to publication\n  A --> B\n```\n")
        defer { h.close() }
        try await h.preview.finishDrawings()
        #expect(try await h.js("return document.images[0].alt") as? String == "How we publish. From draft to publication")
    }

    /// From the first key to the new drawing there must always be something drawn, and never two versions.
    @Test func typingInAFormulaKeepsTheLastDrawingUntilTheNextIsReady() async throws {
        let h = try await Harness("Before $a+b$ and $c$ after")
        defer { h.close() }
        try await h.preview.finishDrawings()
        _ = try await h.js("""
            globalThis.seen = [];
            new MutationObserver(() => seen.push([...document.querySelectorAll('.drawing')].map(e => e.textContent).join())).observe(document.querySelector('main'), { subtree: true, childList: true });
            """)
        h.select(11)
        for c in "+xyz" {
            h.type(String(c))
            try await h.until("shown") { h.pipeline.shownGeneration == h.pipeline.generation }
            #expect(try await h.js("return document.querySelector('.drawing').textContent") as? String == "a+b")
        }
        try await h.until("drawn") { try await h.js("return document.querySelector('.drawing').textContent") as? String == "a+b+xyz" }
        #expect(Set(try #require(await h.js("return seen") as? [String])) == ["a+b,c", "a+b+xyz,c"])
        #expect(try await h.pageMatchesText())
    }

    @Test func typingBesideADiagramKeepsItsImage() async throws {
        let h = try await Harness("- item\n\n  ```mermaid\n  graph LR; A-->B\n  ```\n\n- $x$ last")
        defer { h.close() }
        try await h.preview.finishDrawings()
        _ = try await h.js("globalThis.image = document.images[0]; globalThis.formula = document.querySelector('math')")
        h.select(6)
        for c in " more" { h.type(String(c)); try await h.until("shown") { h.pipeline.shownGeneration == h.pipeline.generation } }
        try await h.settle()
        #expect(try await h.js("return document.images[0] === image && document.querySelector('math') === formula && image.isConnected && image.complete") as? Bool == true)
        #expect(try await h.js("return document.querySelector('li').textContent.trim()") as? String == "item more")
    }

    @Test func aDiagramFollowsItsSource() async throws {
        let h = try await Harness("Text\n\n\(Self.diagram)\n\nEnd")
        defer { h.close() }
        try await h.preview.finishDrawings()
        h.select((h.editor.text as NSString).range(of: "End]").location)
        h.type("The ")
        try await h.until("redrawn") { (try await h.js("return document.images[0].alt") as? String)?.hasSuffix("The End") == true }
        // An invalid step shows the source, and a valid one the drawing again.
        h.select((h.editor.text as NSString).range(of: "]\n```").location)
        h.type("[")
        try await h.until("explained") { try await h.js("return !!document.querySelector('.diagram > pre + small')") as? Bool == true }
        h.editor.textView.deleteBackward(nil)
        try await h.until("redrawn") { try await h.js("return document.querySelectorAll('.diagram.drawn > img').length") as? Int == 1 }
        #expect(try await h.pageMatchesText())
    }

    @Test func diagramsMatchTheAppearance() async throws {
        let h = try await Harness(Self.diagram)
        defer { h.close() }
        h.preview.appearance = NSAppearance(named: .aqua)
        try await h.preview.finishDrawings()
        let light = try #require(await h.js("return document.images[0].src") as? String)
        h.preview.appearance = NSAppearance(named: .darkAqua)
        try await h.until("dark") { try await h.js("return document.images[0].src") as? String != light }
        h.preview.appearance = NSAppearance(named: .aqua)
        try await h.until("light") { try await h.js("return document.images[0].src") as? String == light }
    }

    @Test func drawingsAboveDoNotMoveTheTextInView() async throws {
        let text = String(repeating: "Some words here.\n\n", count: 150)
        let h = try await Harness(text + "TARGET\n\n" + text)
        defer { h.close() }
        try await h.until("measured") { try await h.js("await new Promise(r => setTimeout(r, 400)); return true") as? Bool == true }
        _ = try await h.js("globalThis.target = [...document.querySelectorAll('p')].find(p => p.textContent === 'TARGET'); target.scrollIntoView(); dispatchEvent(new WheelEvent('wheel'))")
        try await Task.sleep(for: .milliseconds(200))
        let before = try #require(await h.js("return target.getBoundingClientRect().top") as? Double)
        _ = try await h.js("""
            const at = 140, html = '<pre lang="mermaid"><code>flowchart TD\\n A--&gt;B--&gt;C--&gt;D\\n</code></pre>';
            const n = preview.html().length;
            preview.splice(n, at, 1, [html], null);
            await preview.allDrawn();
            """)
        try await Task.sleep(for: .milliseconds(500))
        #expect(try await h.js("return document.images[0].getBoundingClientRect().height > 200") as? Bool == true)
        #expect(abs(try #require(await h.js("return target.getBoundingClientRect().top") as? Double) - before) < 60) // the splice itself may shift it a little
        try await h.pageHeightIsExact(after: "a diagram")
    }

    @Test func manyInOneBlockStayQuick() async throws {
        let h = try await Harness("Text $x$ " + String(repeating: "$x$ $y$ ", count: 1_000))
        defer { h.close() }
        try await h.preview.finishDrawings()
        h.select(2)
        let start = ContinuousClock.now
        for c in "abc" { h.type(String(c)); try await h.until("shown") { h.pipeline.shownGeneration == h.pipeline.generation } }
        #expect(ContinuousClock.now - start < .seconds(3))
        #expect(try await h.js("return document.querySelectorAll('.drawn').length") as? Int == 2_001)
    }

    // MARK: Hostile documents

    @Test func hostileSourcesDoNothing() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        let connections = Mutex(0)
        listener.newConnectionHandler = { connection in connections.withLock { $0 += 1 }; connection.cancel() }
        let port: UInt16 = await withCheckedContinuation { c in
            listener.stateUpdateHandler = { if case .ready = $0 { c.resume(returning: listener.port!.rawValue) } }
            listener.start(queue: .global())
        }
        defer { listener.cancel() }
        let web = "http://127.0.0.1:\(port)/x", run = "document.documentElement.dataset.pwned=1"
        let diagrams = [
            "flowchart TD\n A[\"<img src='\(web)' onerror='\(run)'>\"] --> B[\"<script>\(run)</script>\"]\n click A \"javascript:\(run)\"\n click B call alert()",
            "%%{init: {\"securityLevel\": \"loose\", \"htmlLabels\": true, \"imageLabels\": true, \"flowchart\": {\"htmlLabels\": true}, \"themeCSS\": \"@import url(\(web)); * { background: url(\(web)) }\"}}%%\nflowchart TD\n A[\"<img src='\(web)'>\"] --> B[\"<iframe src='\(web)'></iframe><link rel=preconnect href='\(web)'>\"]",
            "%%{init: {\"themeVariables\": {\"primaryColor\": \"url(\(web))\", \"fontFamily\": \"x;} @import '\(web)'; body{display:none\"}}}%%\nflowchart TD\n A --> B\n style A fill:url(\(web)),background:url(\(web))\n classDef c fill:url(\(web))\n class B c",
            "---\nconfig:\n  __proto__: { polluted: 1 }\n  constructor: { prototype: { polluted: 1 } }\n---\nflowchart TD\n A@{ img: \"\(web)\", label: \"x\" }\n B@{ icon: \"fa:user\" }",
            "sequenceDiagram\n participant A as <b onclick='\(run)'>x</b>\n A->>A: </text></svg><script>\(run)</script>\n link A: L @ javascript:\(run)",
        ]
        let formulas = [
            "\\href{javascript:\(run)}{x}", "\\url{\(web)}", "\\includegraphics{\(web)}", "\\style{position:fixed;top:0}{x}", "\\class{notice}{x}", "\\id{a}{x}",
            "\\text{<img src=\(web) onerror=\(run)>}", "\\text{</math><script>\(run)</script>}", "\\color{red;background:url(\(web))}x", "\\textcolor{url(\(web))}{x}", "\\data{a=b}{x}",
            "\\mathrlap{\\rule{900em}{900em}}\\kern{-900em}y", "\\raisebox{500em}{far}",
        ]
        let h = try await Harness("Text\n\n" + diagrams.map { "```mermaid\n\($0)\n```\n\n" }.joined() + formulas.map { "```math\n\($0)\n```\n\nInline $\($0)$ here\n\n" }.joined())
        defer { h.close() }
        let style = "return [getComputedStyle(document.body), getComputedStyle(document.querySelector('p'))].map(s => s.color + s.font + s.display + s.background).join()"
        let before = try await h.js(style) as? String
        try await h.preview.finishDrawings()
        try await Task.sleep(for: .milliseconds(400))
        #expect(try await h.js(style) as? String == before)
        #expect(try await h.js("return document.documentElement.dataset.pwned ?? 'safe'") as? String == "safe")
        #expect(try await h.js("return document.querySelectorAll('.drawing :is(a, script, iframe, style, link, svg, foreignObject, [href], [onclick], [onerror], [id])').length") as? Int == 0)
        #expect(try await h.js("return [...document.images].every(i => i.src.startsWith('data:image/svg+xml,'))") as? Bool == true)
        // All that is drawn stays inside its box.
        #expect(try await h.js("return [...document.querySelectorAll('.drawn:not(.diagram)')].every(e => getComputedStyle(e).contain === 'paint')") as? Bool == true)
        #expect(try await h.js("return document.querySelector('.notice') === null && document.documentElement.scrollWidth <= innerWidth + 1200") as? Bool == true)
        #expect(connections.withLock { $0 } == 0)
        #expect(try await h.pageMatchesText())
    }

    @Test func hugeOnesAreRefused() async throws {
        let edges = (0..<600).map { "A\($0)-->B\($0)" }.joined(separator: "\n")
        let deep = String(repeating: "\\sqrt{", count: 400) + "x" + String(repeating: "}", count: 400)
        let h = try await Harness("""
            ```mermaid
            graph LR
            \(edges)
            ```

            $$\(deep)$$

            $$\(String(repeating: "x+", count: 12_000))x$$

            $$\\def\\a{\\a\\a}\\a$$

            $$\\def\\a#1{#1#1#1#1}\\a{\\a{\\a{\\a{\\a{\\a{\\a{\\a{\\a{\\a{x}}}}}}}}}}$$

            fine $x$
            """)
        defer { h.close() }
        let start = ContinuousClock.now
        try await h.preview.finishDrawings()
        #expect(ContinuousClock.now - start < .seconds(15))
        #expect(try await h.js("return [...document.querySelectorAll('.drawing')].map(e => !!e.querySelector('small'))") as? [Bool] == [true, true, true, true, true, false])
    }

    /// A view that hangs is dropped, together with its process, and the next one draws again.
    @Test func aDrawingThatHangsIsGivenUp() async throws {
        let h = try await Harness("$x$")
        defer { h.close() }
        try await h.preview.finishDrawings()
        weak var stuck = Drawings.shared.view
        let process = try #require(stuck?.value(forKey: "_webProcessIdentifier") as? pid_t)
        _ = try await stuck!.callAsyncJavaScript("workers.temml = new Worker(URL.createObjectURL(new Blob(['for (;;);'])))", arguments: [:], in: nil, contentWorld: .world(name: "drawings"))
        Drawings.shared.timeLimit = .milliseconds(800)
        defer { Drawings.shared.timeLimit = .seconds(3) }
        let start = ContinuousClock.now
        h.type("$p$ and $q$ and ")
        try await h.settle()
        try await h.preview.finishDrawings()
        #expect(ContinuousClock.now - start < .seconds(5))
        #expect(try await h.js("return [...document.querySelectorAll('.drawing.drawn')].map(e => e.textContent)") as? [String] == ["p", "q", "x"])
        #expect(stuck == nil)
        try await h.until("its process ends", .seconds(8)) { kill(process, 0) != 0 }
    }

    @Test func aPageFullOfThemLosesItsTurn() async throws {
        let patience = Drawings.Patience(), drawings = Drawings()
        drawings.timeLimit = .zero
        let requests = (0..<50).map { Drawings.Request(kind: .inline, source: "x_{\($0)}") }
        let start = ContinuousClock.now
        #expect(await drawings.draw(requests, patience: patience).allSatisfy { $0 == Drawings.tooSlow })
        #expect(patience.isLost && ContinuousClock.now - start < .seconds(10))
        // Another page is not affected, and nothing was remembered about those never tried.
        drawings.timeLimit = .seconds(3)
        #expect(await drawings.draw([requests[40]], patience: Drawings.Patience())[0]["math"] != nil)
    }

    @Test func theViewGoesAwayWhenUnused() async throws {
        let drawings = Drawings()
        drawings.idleTime = .milliseconds(50)
        #expect(await drawings.draw([.init(kind: .display, source: "x")], patience: Drawings.Patience())[0]["math"] != nil)
        try await Task.sleep(for: .milliseconds(300))
        #expect(drawings.view == nil)
    }

    @Test func theLibrariesAreTheOnesListed() throws {
        let list = try String(contentsOf: #require(Drawings.file("VERSIONS.txt")), encoding: .utf8)
        for name in ["mermaid", "temml"] {
            let hash = Process(), pipe = Pipe()
            hash.executableURL = URL(filePath: "/usr/bin/shasum")
            hash.arguments = ["-a", "256", try #require(Drawings.file("\(name).min.js")).path()]
            hash.standardOutput = pipe
            try hash.run()
            let sum = String(decoding: try #require(try pipe.fileHandleForReading.readToEnd()), as: UTF8.self).prefix(64)
            #expect(list.contains(sum))
        }
    }
}
