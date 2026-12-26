import Foundation
import TestCorpus
import Testing
@testable import MarkdownCore

private func render(_ s: String) -> RenderedDocument {
    TextSnapshot(copying: s as NSString).withUTF8(GFMDialect().render)
}
private func html(_ s: String) -> String { render(s).blocks.map(\.html).joined() }

@Suite struct GFMTests {
    @Test(arguments: [
        ("~~old~~", "<del>old</del>"),
        ("- [x] done", "<input type=\"checkbox\" \(TaskBox.attribute)=\"0.2\" checked=\"\" /> done"),
        ("see www.example.com", "<a href=\"http://www.example.com\">"),
        ("|a|b|\n|:-:|--:|\n|1|2|", "<td align=\"right\">2</td>"),
        ("```swift\nlet a = 1 < 2\n```", "<pre lang=\"swift\"><code>let a = 1 &lt; 2"),
        ("<script>alert(1)</script>", "&lt;script>"),
        ("[a][r]\n\n[r]: https://example.com", "<a href=\"https://example.com\">a</a>"),
    ])
    func rendersGFM(source: String, expected: String) {
        #expect(html(source).contains(expected))
    }

    @Test func tableAfterParagraphKeepsLineOrder() {
        let doc = render("intro\n\ntext one\ntext two\n| a | b |\n|---|---|\n| 1 | 2 |\n\n\nend")
        #expect(doc.blocks.map(\.startLine) == [0, 2, 4, 9])
    }

    @Test func detailsStaysOneBlock() {
        let doc = render("a\n\n<details>\n<summary>S</summary>\n\nhidden **text**\n\n<div>\n\ninner\n\n</div>\n\n</details>\n\nb")
        #expect(doc.blocks.count == 3)
        #expect(doc.blocks[1].html.contains("<strong>text</strong>"))
        #expect(doc.blocks[1].html.hasSuffix("</details>\n"))
        #expect(doc.blocks[2].startLine == 15)
    }

    @Test func unclosedHTMLDoesNotSwallowTheDocument() {
        #expect(render("<div>\n\none\n\ntwo\n\nthree").blocks.count == 4)
        #expect(render("<!-- <div> -->\n\none\n\n</div>").blocks.count == 3)
        #expect(render("<img src=\"a>b\">\n\none\n\n<br/>").blocks.count == 3)
    }

    @Test func footnotesFormOneNumberedSectionAtTheEnd() {
        let doc = render("One[^a] two[^b].\n\n[^a]: First\n[^b]: Second\n\nlast")
        let notes = doc.blocks.last!.html
        #expect(notes.components(separatedBy: "<section").count == 2)
        #expect(notes.contains("First") && notes.contains("Second"))
        #expect(doc.blocks.last!.startLine == doc.lineCount)
        #expect(render("One[^a].\n\n[^a]: First").blocks.last!.startLine == 2)
    }

    @Test func frontmatterIsABlockOfItsOwn() {
        let doc = render("---\ntitle: x\n---\n\n# Hello\n\ntext[^1]\n\n[^1]: note")
        #expect(doc.blocks.map(\.startLine) == [0, 4, 6, 8])
        #expect(doc.blocks[0].html == "<table class=\"frontmatter\">\n<tr><th scope=\"row\">title</th><td>x</td></tr>\n</table>\n")
        #expect(doc.position(forLine: 2) == BlockPosition(block: 0, fraction: 0.5))
        #expect(render("---\ntitle: x\n---").blocks.count == 1)
    }

    @Test(arguments: [
        ("a: 1\n\nb: 'two words'\nc:\nd e: \"x\"", ["a", "1", "b", "two words", "c", "", "d e", "x"]),
        ("url: https://a.b/c?d#e\ntime: 10:30\nn: -5\r", ["url", "https://a.b/c?d#e", "time", "10:30", "n", "-5"]),
        ("tags: [a, 'b c']\nnone: []", ["tags", "<ul><li>a</li><li>b c</li></ul>", "none", "<ul></ul>"]),
        ("tags:\n- a\n- b\nmore:\n  - c", ["tags", "<ul><li>a</li><li>b</li></ul>", "more", "<ul><li>c</li></ul>"]),
        ("日本: <b>&\"", ["日本", "&lt;b>&amp;&quot;".replacingOccurrences(of: ">", with: "&gt;")]),
    ])
    func simpleFrontmatterIsATable(yaml: String, cells: [String]) {
        let rows = stride(from: 0, to: cells.count, by: 2).map { "<tr><th scope=\"row\">\(cells[$0])</th><td>\(cells[$0 + 1])</td></tr>\n" }
        #expect(html("---\n\(yaml)\n---") == "<table class=\"frontmatter\">\n" + rows.joined() + "</table>\n")
    }

    /// Whatever the table cannot show exactly is shown as it is, down to the last character.
    @Test(arguments: [
        "a: |\n  text", "a: >-\n  text", "a:\n  b: c", "a: &x 1", "a: *x", "a: !!str 1", "a: {b: c}", "a: [b, [c]]", "a: [b, ]", "a: [b", "a: b # note",
        "# note\na: b", "a: b\n  more", "a: b\n- c", "a:\n- b\n  - c", "a:\n- b: c", "a:\n- - b", "a:\n-", "a: \"b\\n\"", "a: 'it''s'", "a: \"b\" c", "a: b: c", "a: \"b",
        "a: b\nplain", "a: b\n\n<script>x</script> & \"\u{338}<\u{338}\"",
    ])
    func otherFrontmatterIsShownAsItIs(yaml: String) {
        let escaped = [("&", "&amp;"), ("<", "&lt;"), (">", "&gt;"), ("\"", "&quot;")].reduce(yaml) { $0.replacingOccurrences(of: $1.0, with: $1.1, options: .literal) }
        #expect(html("---\n\(yaml)\n---") == "<pre class=\"frontmatter\"><code>\(escaped)\n</code></pre>\n")
    }

    @Test(arguments: ["text", "\ntext\n", "# Title\n\ntext", "# Title", "- item: x", "**Note:** x", "https://a.b", "\na: b", "+++", "[a]: b", "1. a: b", "a:b"])
    func contentBetweenTwoLinesIsMarkdown(content: String) {
        #expect(html("---\n\(content)\n\n---\n\nend") == "<hr />\n" + html(content + "\n\n---\n\nend"))
    }

    @Test func hugeFrontmatterIsCutShort() {
        var dialect = GFMDialect()
        dialect.maxHTMLBytes = 200
        func blocks(_ n: Int) -> [Block] { TextSnapshot(copying: "---\na: \(String(repeating: "&", count: n))\n---\n\nx" as NSString).withUTF8(dialect.render).blocks }
        #expect(blocks(1).count == 2)
        #expect(blocks(100).count == 1 && blocks(100)[0].html.contains("notice"))
    }

    @Test func headingsGetGitHubAnchors() {
        let out = html("# Hello, World!\n\n## Hello World\n\n## `code` & *more*\n\n# 日本語")
        for id in ["hello-world", "hello-world-1", "code--more", "日本語"] { #expect(out.contains("id=\"\(id)\"")) }
    }

    @Test func alerts() {
        #expect(html("> [!WARNING]\n> Careful").contains("<blockquote class=\"alert warning\">\n<p class=\"alert-title\">Warning</p>\n<p>Careful"))
        #expect(html("> [!note]\n>\n> - item").contains("alert-title\">Note</p>\n<ul>"))
        #expect(html("> [!OTHER]\n> x").contains("<blockquote>\n<p>[!OTHER]"))
    }

    @Test func alertMarkerMayEndInAHardBreakButNotInATitle() {
        #expect(html("> [!NOTE]  \n> text").contains("Note</p>\n<p>text"))
        #expect(!html("> [!NOTE] title\n> text").contains("alert"))
    }

    @Test func elementsClosedInsideAParagraphStayWhole() {
        let doc = render("<details><summary>s</summary>\n\nhidden</details>\n\nafter")
        #expect(doc.blocks.count == 2)
        #expect(doc.blocks[0].html.contains("hidden</details>"))
        // The paragraph's own element must not pair with an unrelated opener.
        #expect(render("<div>\n\none <div>x</div>\n\ntwo").blocks.count == 3)
    }

    @Test func looseTaskListsKeepTheBoxBesideItsText() {
        let out = html("- [ ] a\n\n- [x] b\n")
        #expect(out.contains("<li>\n<p><input type=\"checkbox\" \(TaskBox.attribute)=\"0.2\" /> a</p>"))
        #expect(out.contains("<li>\n<p><input type=\"checkbox\" \(TaskBox.attribute)=\"2.2\" checked=\"\" /> b</p>"))
        #expect(html("x[^1]\n\n[^1]: n\n\n    - [ ] a\n\n    - b\n").contains("<li>\n<p><input type=\"checkbox\" \(TaskBox.attribute)=\"2.6\" /> a</p>"))
    }

    @Test func unusualHeadings() {
        #expect(html("# Project [![Build](b.svg)](https://x.y)").contains("id=\"project-\""))
        #expect(html("# \u{301}abc").hasPrefix("<h1 id="))
    }

    /// ASCII takes a shorter way; it must agree with the general rule.
    @Test func slugsKeepLettersDigitsAndMarks() {
        for u in (0...0x10FFFF).lazy.compactMap(Unicode.Scalar.init) where u.value < 0x3000 || u.value % 7 == 0 {
            let expected = String(String.UnicodeScalarView(String(u).lowercased().unicodeScalars.compactMap {
                $0 == " " ? "-" : $0 == "-" || $0 == "_" || CharacterSet.alphanumerics.contains($0) ? $0 : nil
            }))
            #expect(HeadingSlugs.slug(String(u)) == expected)
        }
    }

    @Test func oversizedOutputIsCutShortWithANotice() {
        var dialect = GFMDialect()
        dialect.maxHTMLBytes = 200
        let source = String(repeating: "some words here\n\n", count: 100)
        let doc = TextSnapshot(copying: source as NSString).withUTF8(dialect.render)
        #expect(doc.blocks.count < 20)
        #expect(doc.blocks.last!.html.contains("cut short"))
    }

    @Test func pathologicalInputFinishes() {
        for s in [String(repeating: "> ", count: 20_000), String(repeating: "[", count: 50_000), String(repeating: "*a_ ", count: 20_000),
                  String(repeating: "<div>\n\n", count: 20_000), ""] {
            _ = render(s)
        }
    }

    @Test(arguments: [false, true]) func startLinesAreOrderedAndPointAtContent(unicode: Bool) {
        let source = Corpus.mixed(bytes: 200_000, unicode: unicode)
        let doc = render(source)
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(doc.lineCount == lines.count)
        for (a, b) in zip(doc.blocks, doc.blocks.dropFirst()) { #expect(a.startLine <= b.startLine) }
        for b in doc.blocks.dropLast() { #expect(!lines[b.startLine].isEmpty) }
    }
}

@Suite struct SnapshotTests {
    private func bytes(_ s: NSString) -> [UInt8] { TextSnapshot(copying: s).withUTF8 { Array($0) } }

    @Test func matchesFoundationOnValidText() {
        for s in ["", "plain ascii that is longer than sixteen units", "é日本😀 mixed 👨‍👩‍👧 text ending in 😀", Corpus.mixed(bytes: 20_000, unicode: true)] {
            #expect(bytes(s as NSString) == Array(s.utf8))
        }
    }

    @Test func unpairedSurrogateDoesNotTruncate() {
        let units: [UInt16] = [97, 0xD83D, 98, 0xDE00, 99, 0xD83D]
        let s = NSString(characters: units, length: units.count)
        #expect(String(decoding: bytes(s), as: UTF8.self) == "a\u{FFFD}b\u{FFFD}c\u{FFFD}")
    }

    /// The parser is told not to check, so these must be the bytes of a valid string whatever the text holds.
    @Test func randomUnitsMatchTheStandardLibrary() {
        var r = Corpus.Random(seed: 5)
        for _ in 0..<5_000 {
            let units = (0..<Int.random(in: 0...40, using: &r)).map { _ -> UInt16 in
                switch Int.random(in: 0..<6, using: &r) {
                case 0: .random(in: 0xD800..<0xDC00, using: &r)
                case 1: .random(in: 0xDC00..<0xE000, using: &r)
                case 2: [0, 13, 0x301, 0x200D, 0xFE0F, 0xFEFF, 0xFFFE, 0xFFFF].randomElement(using: &r)!
                case 3: .random(in: .min ... .max, using: &r)
                default: .random(in: 32..<127, using: &r)
                }
            }
            let expected = String(decoding: units, as: UTF16.self).utf8.map { $0 == 13 ? 32 : $0 }
            #expect(bytes(NSString(characters: units, length: units.count)) == expected)
        }
    }

    @Test func strayCarriageReturnIsNotALineBreak() {
        #expect(bytes("a\rb\nc") == Array("a b\nc".utf8))
    }
}

@Suite struct SpliceTests {
    private func blocks(_ s: String) -> [Block] { s.enumerated().map { Block(html: String($0.element), startLine: $0.offset) } }

    @Test func isMinimal() {
        #expect(BlockSplice(from: blocks("abc"), to: blocks("abc")) == nil)
        let s = BlockSplice(from: blocks("abcd"), to: blocks("abXYd"))!
        #expect((s.start, s.removed, s.inserted) == (2, 1, ["X", "Y"]))
        let repeated = BlockSplice(from: blocks("aaa"), to: blocks("aaaa"))!
        #expect((repeated.start, repeated.removed, repeated.inserted.count) == (3, 0, 1))
    }

    @Test func seesAChangeOfUnicodeSpelling() {
        let composed = [Block(html: "\u{E9}", startLine: 0)], decomposed = [Block(html: "e\u{301}", startLine: 0)]
        #expect(BlockSplice(from: composed, to: decomposed) != nil)
    }

    @Test func randomSplicesReproduceTheTarget() {
        var r = Corpus.Random(seed: 7)
        for _ in 0..<2_000 {
            func random() -> String { String((0..<Int.random(in: 0...8, using: &r)).map { _ in "abc".randomElement(using: &r)! }) }
            let old = random(), new = random()
            var result = old.map(String.init)
            if let s = BlockSplice(from: blocks(old), to: blocks(new)) { result.replaceSubrange(s.start..<s.start + s.removed, with: s.inserted) }
            #expect(result.joined() == new)
        }
    }
}

@Suite struct LineMapTests {
    @Test func roundTripsAndIsMonotonic() {
        let doc = render(Corpus.mixed(bytes: 50_000))
        var last = -1.0
        for i in 0...(doc.lineCount * 2) {
            let line = Double(i) / 2
            let p = doc.position(forLine: line)!
            let key = Double(p.block) + p.fraction
            #expect(key >= last)
            last = key
            if line >= Double(doc.blocks[0].startLine) + 0.5 { #expect(abs(doc.line(for: p) - line) < 0.001) }
        }
        #expect(doc.position(forLine: Double(doc.lineCount))!.fraction == 1)
        #expect(doc.line(for: BlockPosition(block: 0, fraction: 0)) == 0)
        #expect(RenderedDocument.empty.position(forLine: 3) == nil)
    }
}
