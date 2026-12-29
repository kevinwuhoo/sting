import AppKit
import MarkdownCore
import Testing
@testable import AppCore
@testable import PreviewCore

@MainActor @Suite(.serialized) struct LinkTipTests {
    private func shown(_ h: Harness) -> String? { h.controller.previewPane.linkTip.flatMap { $0.isHidden ? nil : $0.text } }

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
        #expect(h.controller.previewPane.linkTip == nil)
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

    @Test func isAboveTheLinkAndTakesNoClicks() async throws {
        let links = (0..<40).map { "[link \($0)](https://example.com/\($0)/\(String(repeating: "long/", count: $0 * 4))) and text\n\n" }.joined()
        let h = try await Harness(links + "<p align=\"right\"><a href=\"https://example.com/a/longer/address\">x</a></p>\n\n<svg width=\"50\" height=\"20\"><a xlink:href=\"b.md\"><rect width=\"50\" height=\"20\"/></a></svg>\n\n<a id=\"none\">no link</a>\n")
        defer { h.close() }
        let pane = h.controller.previewPane
        for i in [0, 3, 8, 40] {
            _ = try await h.js("document.querySelectorAll('a')[\(i)].scrollIntoView({ block: 'center' })")
            try await Task.sleep(for: .milliseconds(100)) // scrolling hides it
            try await point(h, at: "a", i)
            try await h.until("shown \(i)") { shown(h)?.hasPrefix("https://example.com/\(i == 40 ? "a" : "\(i)")") == true }
            let tip = try #require(pane.linkTip)
            let r = try #require(try await h.js("const r = document.querySelectorAll('a')[\(i)].getClientRects()[0]; return [r.x, r.y, r.width, r.height]") as? [Double])
            let link = pane.convert(NSRect(x: r[0], y: r[1], width: r[2], height: r[3]), from: h.preview)
            #expect(pane.bounds.contains(tip.frame) && !tip.frame.intersects(link), "\(tip.frame) \(link)")
            #expect(tip.frame.minX <= link.maxX && tip.frame.maxX >= link.minX)
            if i == 0 { #expect(tip.frame.maxY < link.minY) } else { #expect(tip.frame.minY > link.maxY && tip.frame.minY < link.maxY + 12) }
            let middle = pane.superview!.convert(NSPoint(x: tip.frame.midX, y: tip.frame.midY), from: pane)
            #expect(pane.hitTest(middle)?.isDescendant(of: h.preview) == true)
        }
        _ = try await h.js("scrollTo(0, 1e6)")
        try await Task.sleep(for: .milliseconds(100))
        try await point(h, at: "svg rect")
        try await h.until("a link in a drawing") { shown(h) == "b.md" }
        try await point(h, at: "#none")
        try await h.until("hidden") { shown(h) == nil }
        #expect(try await h.pageMatchesText())
    }

    @Test func comesOnlyIfThePointerStays() async throws {
        let h = try await Harness("[link](https://example.com) and text\n\ntext\n")
        defer { h.close() }
        try await point(h, at: "a")
        try await h.until("asked for") { h.controller.previewPane.linkTip != nil }
        #expect(shown(h) == nil)
        try await point(h, at: "p", 1)
        try await Task.sleep(for: .milliseconds(500))
        #expect(shown(h) == nil)
    }

    /// Whose site it is stays in view, however little room there is and however the address was made to be shortened.
    @Test func shortensOnlyWhatDoesNotFit() {
        let path = String(repeating: "/long", count: 100), tip = LinkTip()
        for width in [180.0, 300, 600] {
            func seen(_ address: String) -> String {
                tip.place(address, at: NSRect(x: 50, y: 300, width: 20, height: 16), in: NSRect(x: 0, y: 0, width: width, height: 600))
                let label = tip.subviews[0] as! NSTextField
                #expect(tip.frame.minX >= 0 && tip.frame.maxX <= width && tip.frame.height < 65)
                #expect(label.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: label.frame.width, height: 10_000)).height <= label.frame.height, "or the label would cut it")
                return tip.text
            }
            for address in ["https://www.bank.com.account-login.example.com" + path, "http://bank.com.example.com?" + path, "https://example.com/" + path] {
                let text = seen(address)
                #expect(text.count < address.count && text.contains("example.com") && text.hasPrefix("http") && text.hasSuffix("ng"), "\(text) in \(width)")
            }
            for address in ["https://xn--xample-2of.com/", "https://en.wikipedia.org/wiki/Markdown", "sub/notes.md#part"] { #expect(seen(address) == address) }
        }
    }
}
