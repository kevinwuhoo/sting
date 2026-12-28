import Foundation
import TestCorpus
import Testing
@testable import MarkdownCore

/// Text and its rendered form, edited the way the app does it.
private struct Edited {
    var lines: [String]
    var document: RenderedDocument

    init(_ text: String) {
        let lines = text.components(separatedBy: "\n")
        self.init(lines: lines, document: Self.render(lines))
    }

    init(lines: [String], document: RenderedDocument) {
        self.lines = lines
        self.document = document
    }

    static func render(_ lines: some Collection<String>) -> RenderedDocument {
        TextSnapshot(copying: lines.joined(separator: "\n") as NSString).withUTF8(GFMDialect().render)
    }

    /// Changes the text only.
    mutating func replace(_ range: Range<Int>, with new: [String]) -> LineChange {
        lines.replaceSubrange(range, with: new)
        return LineChange(old: range, newCount: new.count)
    }

    func patch(for change: LineChange) -> BlockPatch? {
        guard let region = document.region(for: change) else { return nil }
        let source = lines[region.sourceLines.clamped(to: 0..<lines.count)]
        // As in the editor, a line keeps its newline.
        let text = source.joined(separator: "\n") + (source.endIndex < lines.count ? "\n" : "")
        return TextSnapshot(copying: text as NSString).withUTF8 { GFMDialect().render($0, for: region, in: document) }
    }
}

/// Replaces `old` with `new` and checks the result against a full render. Returns whether a local one was possible.
private func edit(_ text: String, _ old: String, _ new: String, sourceLocation: SourceLocation = #_sourceLocation) -> Bool {
    var e = Edited(text)
    let range = text.range(of: old)!
    let first = text[..<range.lowerBound].filter { $0 == "\n" }.count
    let after = text.replacingCharacters(in: range, with: new).components(separatedBy: "\n")
    let last = first + old.filter { $0 == "\n" }.count
    let change = e.replace(first..<last + 1, with: Array(after[first...(last + after.count - e.lines.count)]))
    guard let patch = e.patch(for: change) else { return false }
    e.document.apply(patch)
    #expect(e.document == Edited.render(after), sourceLocation: sourceLocation)
    return true
}

@Suite struct LocalEditTests {
    @Test(arguments: [
        ("a\n\nb\n\nc", "b", "bold **x**"),
        ("a\n\nb c\n\nd", "b c", "b\nc"),
        ("a\n\nb c\n\nd", "b c", "b\n\nc"),
        ("a\n\nb\n\nc", "a\n\nb", "ab"),
        ("- a\n\nb\n\nc", "b", "  b"),
        ("    a\n\nb\n\nc", "b", "    b"),
        ("text\n| a | b |\n|---|---|\n| 1 | 2 |\n\nend", "|---|---|", "|---|--"),
        ("text\n| a | b |\n|---|--\n| 1 | 2 |\n\nend", "|---|--", "|---|---|"),
        ("text\n| a |\n|---|\n\nend", "text", "text\n"),
        ("text\n| a |\n|---|\n\nend", "text", "more text"),
        ("# One\n\ntext\n\n# Two", "One", "Uno"),
        ("# Same\n\ntext\n\n# Same\n\nmore", "text", "tex"),
        ("a\n\n<details>\n\nhidden\n\n</details>\n\nb", "hidden", "**seen**"),
        ("see [x](y)\n\na\n\n[r]: /url", "x", "xx"),
        ("one [x]\n\ntwo", "one", "on"),
        ("a[^1]\n\nx\n\nb\n\nc\n\n[^1]: note", "b", "b\n\nb"),
        ("---\nt: x\n---\n\n# A\n\nb", "# A", "# AB"),
        ("---\nt: x\n---\na\n\nb", "a", "---"), ("---\nt: x\n---\na", "a", ""),
        ("---\nt: x\n---\nb\n| a |\n|---|", "b", "c"),
        ("- a\n- b\n\nc", "- b", "- b\n- c"),
        ("a", "a", ""), ("a\n", "a", "a\n"), ("\n", "\n", "a\n"),
    ])
    func rendersAlone(text: String, old: String, new: String) { #expect(edit(text, old, new), "\([text, old, new])") }

    @Test(arguments: [
        ("a\n\nb\n\nc", "b", "```"), // opens a fence
        ("a\n\n```\nb\n```\n\nc", "b\n```", "b"),
        ("a\n\nb\n\nc", "b", "<!-- b"),
        ("a\n\nb\n\nc\n\n</div>", "b", "<div>"),
        ("<div>\n\nx\n\na\n\nb", "a", "a</div>"),
        ("<div>\n\nx\n\na\n\nb", "a", "</div>"),
        ("a\n\n</x>\n|---|", "a\n", "a"), // makes the next block a table
        ("text\n\n| a |\n|---|\n\nend", "text\n", "more"),
        ("- a\n\nb\n\n  c", "b", "- b"), // takes in what follows
        ("[a]\n\nb\n\n[a]: /url", "[a]", "x [a]"),
        ("[a]\n\nb\n\n[a]: /url", "/url", "/other"),
        ("[a]\n\nb\n\nc", "b", "[a]: /url"),
        ("a[^1]\n\nb[^2]\n\n[^1]: n\n[^2]: m", "a[^1]", "a"),
        ("a\n\nb[^2]\n\n[^1]: n\n[^2]: m", "a", "a[^1]"),
        ("a\n\nb[^1]\n\n[^1]: n", "a", "[^[^1]] [^1]"), ("[^[^1]] [^1]\n\nb[^1]\n\n[^1]: n", " [^1]", ""),
        ("# A\n\nb\n\n# A", "# A", "# B"), // renames the second
        ("# A\n\nb\n\n# C", "# C", "# A"),
        ("# A\n\n# A-1\n\nb\n\n# A", "A-1", "B"),
        ("# \u{E9}\n\nb", "\u{E9}", "e\u{301}"), // equal as strings, but not the same bytes
        ("---\nt: x\n---\n\nb", "t: x", "t: y"),
        ("---\nt: x\n\nb", "b", "---"), ("-- \nt: x\n---\n\nb", "-- ", "---"),
        ("---\nt x\n---\n\nb", "t x", "t: x"), ("---\nt: x\n---\n\nb", "t: x", "t x"), ("---\nt: x\n---\n\nb", "t: x", "t: x\n..."),
        ("> - [x] a\n\nc\n\nd\n\n[x]: /u", " a", " ab"),
        ("---\nt: x\n\nb", "b", "..."), ("---\n# t\n\n---", "# t\n", "# t\nk:"),
    ])
    func needsTheWholeDocument(text: String, old: String, new: String) { #expect(!edit(text, old, new), "\([text, old, new])") }

    /// Every small change to every document of up to three of these lines. A line can open one block by itself,
    /// another below a paragraph, and a third once the parser has seen the next line.
    @Test func everyEditOfTinyDocumentsMatchesAFullRender() {
        let shapes = ["", "x", "+", "2.", "- a", "<b>", "    c", "> q", "|-", "---", "k:"]
        var full: [[String]: RenderedDocument] = [:]
        func render(_ lines: [String]) -> RenderedDocument {
            if let known = full[lines] { return known }
            let document = Edited.render(lines)
            full[lines] = document
            return document
        }
        var documents: [[String]] = [[]], local = 0
        for _ in 0..<3 {
            documents = documents.flatMap { d in shapes.map { d + [$0] } }
            for lines in documents {
                for i in lines.indices {
                    let edits = shapes.flatMap { [(i..<i + 1, [$0]), (i..<i + 1, [lines[i], $0])] } + (lines.count > 1 ? [(i..<i + 1, [])] : [])
                    for (range, new) in edits {
                        var e = Edited(lines: lines, document: render(lines))
                        let change = e.replace(range, with: new)
                        guard let patch = e.patch(for: change) else { continue }
                        local += 1
                        e.document.apply(patch)
                        guard e.document == render(e.lines) else { Issue.record("\(lines) to \(e.lines)\n\(e.document.blocks)\n\(render(e.lines).blocks)"); return }
                    }
                }
            }
        }
        #expect(local > 10_000)
    }

    @Test func aDocumentCutShortIsNotPatched() {
        var dialect = GFMDialect()
        dialect.maxHTMLBytes = 50
        let doc = TextSnapshot(copying: String(repeating: "words\n\n", count: 50) as NSString).withUTF8(dialect.render)
        #expect(doc.region(for: LineChange(old: 0..<1, newCount: 1)) == nil)
    }

    @Test func changesCombine() {
        var r = Corpus.Random(seed: 9)
        for _ in 0..<2_000 {
            let before = Array(0..<12)
            var after = before, total: LineChange?
            for step in 0..<3 {
                let a = Int.random(in: 0...after.count, using: &r), b = Int.random(in: a...after.count, using: &r), n = Int.random(in: 0...4, using: &r)
                after.replaceSubrange(a..<b, with: repeatElement(100 + step, count: n))
                let change = LineChange(old: a..<b, newCount: n)
                total = total?.followed(by: change) ?? change
            }
            let t = total!, start = t.old.lowerBound
            #expect(before[..<start] + after[start..<start + t.newCount] + before[t.old.upperBound...] == after[...])
        }
    }

    /// Whatever is shown before the full render must already equal it, line numbers and all.
    @Test(arguments: 1...8) func randomEditsMatchAFullRender(seed: Int) {
        var r = Corpus.Random(seed: UInt64(seed) &* 7_919)
        let pieces = [
            "x", " ", "word **b**", "# h", "# h\n", "## quick", "- item", "  nested", "    code", "1. one", "> quote", "```", "~~~", "| a |\n|---|", "|", "---",
            "===", "<details>", "</details>", "<div>", "</div>", "a <b>x</b>", "</b>", "<!--", "-->", "<script>", "</script>", "[^1]", "[^1]: note", "[r]", "[r]: /url",
            "[a](b)", "![i](j)", "[", "]", "]:", "\\", "`", "\t", "\u{FEFF}", "é😀", "\0", "- [ ] task", "> - [x] task", "    - [ ] task", "- - [x] task", "> [!NOTE]", "<p align=center>", "www.a.com",
            "$", "$$", "$x_1$", "$$\na_b\n$$", "$`a*b`$", "a $5 b", "$[a]$", "```math\nx\n```",
        ]
        var tried = 0, local = 0
        let yaml = ["---", "...", "key: value", "tags: [a, b]", "list:", "- item", "# note", "<b>: &amp;", "[^1]: note", "", "x"]
        for round in 0..<(seed <= 4 ? 40 : 12) {
            // Half the documents are made of the pieces, which gives far stranger ones than the corpus.
            var text = Corpus.mixed(bytes: 3_000, unicode: true, seed: UInt64(seed * 100 + round + 1))
            if round % 2 == 0 { text = (0..<30).map { _ in pieces.randomElement(using: &r)! + ["\n", "\n\n"].randomElement(using: &r)! }.joined() }
            let hasYAML = round % 4 < 2
            if hasYAML { text = "---\n" + (0..<Int.random(in: 1...5, using: &r)).map { _ in yaml.randomElement(using: &r)! + "\n" }.joined() + "---\n" + text }
            var e = Edited(text), pending: LineChange?
            for _ in 0..<60 {
                let isAtTop = hasYAML && Int.random(in: 0..<3, using: &r) == 0
                let a = Int.random(in: 0..<(isAtTop ? min(8, e.lines.count) : e.lines.count), using: &r)
                let b = min(a + (Int.random(in: 0..<4, using: &r) == 0 ? Int.random(in: 1...4, using: &r) : 1), e.lines.count)
                var new = e.lines[a..<b].joined(separator: "\n")
                let at = new.index(new.startIndex, offsetBy: Int.random(in: 0...new.count, using: &r))
                switch Int.random(in: 0..<8, using: &r) {
                case 0: new = String(new[..<at]) // delete to the end
                case 1: new.insert("\n", at: at)
                case 2: new = (isAtTop ? yaml : pieces).randomElement(using: &r)!
                case 3: new = pieces.randomElement(using: &r)! + new
                case 4, 5: new.insert("x", at: at)
                default: new.insert(contentsOf: pieces.randomElement(using: &r)!, at: at)
                }
                let before = e.lines
                let change = e.replace(a..<b, with: new.components(separatedBy: "\n"))
                let all = pending?.followed(by: change) ?? change
                tried += 1
                if let patch = e.patch(for: all) {
                    local += 1
                    var blocks = e.document.blocks.map(\.html)
                    if let s = patch.splice { blocks.replaceSubrange(s.start..<s.start + s.removed, with: s.inserted) }
                    e.document.apply(patch)
                    let full = Edited.render(e.lines)
                    #expect(blocks == full.blocks.map(\.html))
                    guard e.document == full, zip(blocks, full.blocks).allSatisfy({ $0.utf8.elementsEqual($1.html.utf8) }) else {
                        Issue.record("Differs after \(change) in \(before)\nnow \(e.lines[a..<min(a + change.newCount, e.lines.count)])\n\(e.document.blocks)\n\(full.blocks)")
                        return
                    }
                    pending = nil
                } else if Bool.random(using: &r) {
                    pending = all // the next edit arrives before the full render
                } else {
                    e.document = Edited.render(e.lines)
                    pending = nil
                }
            }
        }
        #expect(local * 10 > tried, "only \(local) of \(tried) edits rendered alone")
    }
}
