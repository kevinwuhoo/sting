import Foundation
import Testing
@testable import MarkdownCore

private func outline(_ s: String) -> [OutlineHeading] { TextSnapshot(copying: s as NSString).withUTF8(GFMDialect().render).outline }

@Suite struct OutlineTests {
    @Test(arguments: [
        ("# One **bold** `code` *it* ~~x~~ [link](u)", "One bold code it x link"),
        ("## Fish &amp; chips &copy; \\*", "Fish & chips © *"),
        ("# 🎉", "🎉"), ("# Party 👩‍👩‍👧 日本語 ##", "Party 👩‍👩‍👧 日本語"),
        ("# ![Logo](a.png) Name", "Logo Name"),
        ("# <a name=\"x\"></a>A<br>B <!-- c -->", "A B"),
        ("Two\nlines\n===", "Two lines"),
    ])
    func titlesArePlainText(source: String, title: String) { #expect(outline(source).map(\.title) == [title]) }

    @Test func findsOnlyHeadings() {
        let text = "---\ntitle: x\n# no\n---\n\n# A\n\nB\n---\n\n```\n# no\n```\n\n    # no\n\n#no\n\n#\n\n<details>\n\n### C\n\n</details>\n\n> # quoted\n\nend[^1]\n\n[^1]: note\n\n    # no\n\n###### D"
        #expect(outline(text) == [.init(level: 1, title: "A", line: 5, anchor: "a"), .init(level: 2, title: "B", line: 7, anchor: "b"), .init(level: 3, title: "C", line: 22, anchor: "c"), .init(level: 6, title: "D", line: 34, anchor: "d")])
    }

    @Test func anchorsAreThoseOfThePreview() {
        let text = "# What's new?\n\n## Setup\n\n## Setup\n\n## Setup 1\n\n# 🎉\n\n# Café ![Logo](a.png)\n\n# Setup"
        let document = TextSnapshot(copying: text as NSString).withUTF8(GFMDialect().render), html = document.blocks.map(\.html).joined()
        #expect(document.outline.map(\.anchor) == ["whats-new", "setup", "setup-1", "setup-1-1", nil, "café-", "setup-2"])
        for anchor in document.outline.compactMap(\.anchor) { #expect(html.contains(" id=\"\(anchor)\"")) }
    }

    @Test func changesAreFoundRegardlessOfLines() {
        func list(_ s: String, from line: Int = 0) -> [OutlineHeading] { s.enumerated().map { OutlineHeading(level: 1, title: String($1), line: line + $0) } }
        for (old, new, a, b) in [("abc", "abc", 3..<3, 3..<3), ("abc", "axc", 1..<2, 1..<2), ("abc", "ac", 1..<2, 1..<1), ("", "ab", 0..<0, 0..<2), ("aa", "aaa", 2..<2, 2..<3)] {
            let change = OutlineChange(from: list(old), to: list(new, from: 9))
            #expect(change.old == a && change.new == b, "\(old) to \(new)")
        }
        #expect([-1, 0, 1, 2, 9].map { list("ab").count(above: $0) } == [0, 0, 1, 2, 2])
    }
}
