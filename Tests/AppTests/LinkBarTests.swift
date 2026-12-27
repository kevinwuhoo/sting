import AppKit
import MarkdownCore
import Testing
@testable import AppCore

@MainActor @Suite(.serialized) struct LinkBarTests {
    private func shown(_ h: Harness) -> String? { h.controller.previewPane.linkBar.flatMap { $0.isHidden ? nil : $0.text } }

    private func point(_ h: Harness, at selector: String, _ index: Int = 0) async throws {
        var p = [0.0, 0]
        try await h.until("laid out") {
            p = try #require(try await h.js("const r = document.querySelectorAll('\(selector)')[\(index)].getBoundingClientRect(); return [r.x + Math.min(r.width / 2, 20), r.y + r.height / 2]") as? [Double])
            return p[0] > 0
        }
        try await h.movePointer(to: NSPoint(x: p[0], y: p[1]))
    }

    /// Goes through WebKit, which changes addresses before anyone sees them.
    @Test func showsWhereLinksGo() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "a.md"), long = String(repeating: "a", count: 60)
        let links = [
            ("https://example.com/a?b=c&d#e", "https://example.com/a?b=c&d#e"),
            ("//example.com/x", "https://example.com/x"),
            ("mailto:me@example.com", "mailto:me@example.com"),
            ("#what-s-ñew", "#what-s-ñew"),
            ("sub/my%20notes.md#part", "sub/my notes.md#part"),
            ("./b.md", "b.md"),
            ("/etc/hosts", "/etc/hosts"),
            ("https://xn--pple-43d.com/", "https://xn--pple-43d.com/"),
            ("https://аpple.com/", "https://xn--pple-43d.com/"),
            ("https://bank.com@example.com/", "https://example.com/"),
            ("https://de.wikipedia.org/wiki/Käse/日本", "https://de.wikipedia.org/wiki/Käse/日本"),
            ("https://example.com/a%2Fb%20c%E2%80%AEd%0A", "https://example.com/a%2Fb%20c%E2%80%AEd%0A"),
            ("safe%E2%80%AEdm.exe%0A.md", "safedm.exe.md"),
            ("https://bank.com.\(long).example.com/x", "https://…" + "bank.com.\(long).example.com".suffix(50) + "/x"),
        ]
        try Data(links.map { "[link](<\($0.0)>)\n\n" }.joined().utf8).write(to: file)
        let h = try await Harness(contentsOf: file)
        defer { h.close() }
        for (i, link) in links.enumerated() {
            try await point(h, at: "a", i)
            try await h.until("\(link.0) shows \(link.1), not \(shown(h) ?? "nothing")") { shown(h) == link.1 }
        }
    }

    @Test func goesAway() async throws {
        let h = try await Harness("[link](https://example.com) and text\n\n" + String(repeating: "text\n\n", count: 100))
        defer { h.close() }
        #expect(h.controller.previewPane.linkBar == nil)
        func show() async throws {
            try await point(h, at: "p", 1)
            try await h.until("hidden") { shown(h) == nil }
            try await point(h, at: "a")
            try await h.until("shown") { shown(h) == "https://example.com/" }
        }
        try await show()
        try await show()
        try await h.movePointer(to: NSPoint(x: -20, y: 100), .mouseExited)
        try await h.until("hidden after leaving") { shown(h) == nil }
        try await show()
        _ = try await h.js("scrollTo(0, 300)")
        try await h.until("hidden after scrolling") { shown(h) == nil }
        _ = try await h.js("scrollTo(0, 0)")
        try await show()
        h.select(0, 27)
        h.type("no link")
        try await h.settle()
        try await h.until("hidden after an edit") { shown(h) == nil }
    }

    @Test func staysInItsCornerAndTakesNoClicks() async throws {
        let h = try await Harness("[link](https://example.com/\(String(repeating: "long/", count: 60)))\n\n<svg width=\"50\" height=\"20\"><a xlink:href=\"b.md\"><rect width=\"50\" height=\"20\"/></a></svg>\n\n<a id=\"none\">no link</a>\n")
        defer { h.close() }
        let pane = h.controller.previewPane
        try await point(h, at: "a")
        try await h.until("shown") { shown(h) != nil }
        let bar = try #require(pane.linkBar)
        #expect(bar.frame.origin == .zero && bar.frame.maxX <= pane.bounds.width && bar.frame.height < 30)
        let middle = pane.superview!.convert(NSPoint(x: bar.frame.midX, y: bar.frame.midY), from: pane)
        #expect(pane.hitTest(middle)?.isDescendant(of: h.preview) == true)
        try await point(h, at: "svg rect")
        try await h.until("a link in a drawing") { shown(h) == "b.md" }
        try await point(h, at: "#none")
        try await h.until("hidden") { shown(h) == nil }
        #expect(try await h.pageMatchesText())
    }

    /// Whose site it is stays in view, however little room there is and however the address was made to be shortened.
    @Test func neverCutsOutTheEndOfTheSitesName() {
        let path = String(repeating: "/long", count: 60), bar = LinkBar()
        for width in [180.0, 300, 600] {
            for address in ["https://www.bank.com.account-login.example.com" + path, "http://bank.com.example.com?" + path, "https://example.com/" + path] {
                bar.show(address, in: width)
                let seen = bar.text
                #expect(seen.count < address.count && seen.contains(width < 200 ? "mple.com" : "example.com") && seen.hasPrefix("http") && seen.hasSuffix("ng"), "\(seen) in \(width)")
                #expect(bar.frame.width <= width - 20 && bar.subviews[0].frame.width >= (bar.subviews[0] as! NSTextField).intrinsicContentSize.width, "or the label would cut it")
            }
            bar.show("https://example.com/", in: width)
            #expect(bar.text == "https://example.com/")
        }
    }
}
