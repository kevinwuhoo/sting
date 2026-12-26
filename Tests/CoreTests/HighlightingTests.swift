import Foundation
import MarkdownCore
import TestCorpus
import Testing
@testable import SourceHighlighting

private func index(_ s: NSString) -> LineIndex {
    var i = LineIndex()
    i.rebuild(length: s.length) { s.getCharacters($2, range: NSRange(location: $0, length: $1)) }
    return i
}

private func describe(_ source: String) -> [String] {
    let s = source as NSString
    let i = index(s)
    var tokens: [Token] = []
    i.tokens(in: 0..<i.count, read: { s.getCharacters($2, range: NSRange(location: $0, length: $1)) }, into: &tokens)
    return tokens.map { "\($0.kind):\(s.substring(with: NSRange(location: $0.location, length: $0.length)))" }
}

@Suite struct TokenTests {
    @Test(arguments: [
        ("## Title", ["heading:## Title"]),
        ("#hashtag", []),
        ("a **b c** d", ["strong:**b c**"]),
        ("a *b* _c_ snake_case_name", ["emphasis:*b*", "emphasis:_c_"]),
        ("2 * 3 * 4", []),
        ("~~x~~ `a*b*` \\*no*", ["strikethrough:~~x~~", "code:`a*b*`"]),
        ("``a`b``", ["code:``a`b``"]),
        ("- [x] do", ["marker:-", "marker:[x]"]),
        ("12. *a*", ["marker:12.", "emphasis:*a*"]),
        ("> # Quoted", ["quote:> ", "heading:# Quoted"]),
        ("[a](b) https://x.com/y", ["link:[a](b)", "link:https://x.com/y"]),
        ("```swift\n*a*\n```\n*b*", ["fence:```swift", "codeBlock:*a*", "fence:```", "emphasis:*b*"]),
        ("~~~\n```\n~~~", ["fence:~~~", "codeBlock:```", "fence:~~~"]),
        ("---\na: *b*\n---\n*c*", ["frontmatter:---", "frontmatter:a: *b*", "frontmatter:---", "emphasis:*c*"]),
        ("---\nnot closed *c*", ["emphasis:*c*"]),
    ])
    func tokens(source: String, expected: [String]) {
        #expect(describe(source) == expected)
    }

    @Test func hostileLinesStayFast() {
        let clock = ContinuousClock()
        for unit in ["*a ", "[", "[a](", "`` ` ", "_a", "~~a ", "\\"] {
            let line = String(repeating: unit, count: 200_000 / unit.utf16.count)
            #expect(clock.measure { _ = describe(line) } < .milliseconds(500), "\(unit)")
        }
    }

    /// The preview and the source pane must agree on what counts as frontmatter.
    @Test(arguments: [
        ("---\na: b\n---\nx", 3), ("---\na:\n---", 3), ("--- \na: b\n---\t\nx", 3), ("---\r\na: b\r\n---\r\nx", 3), ("---\n\"a b\": c\n---", 3), ("---\n名: x\n---", 3),
        ("---\n# x\n#y\na: b\n---\nx", 5), ("---\na: b\n...\nx\n---", 3), ("---\na: b\n\nany text\n---", 5), ("---\na: b\n ---\n----\n--- x\n---", 6),
        ("---\n---\nx", 0), ("---\n\n---", 0), ("---\n\na: b\n---", 0), ("---\n# x\n---", 0), ("---\n# x\n\na: b\n---", 0), ("---\ntext\n---", 0), ("---\n- a: b\n---", 0),
        ("----\na: b\n---", 0), ("---", 0), ("---\na: b", 0), ("x\n---\na: b\n---", 0), ("\n---\na: b\n---", 0), ("...\na: b\n...", 0),
        ("+++\na = 1\n+++", 0), ("\u{FEFF}---\na: b\n---", 0), ("", 0), ("\n", 0),
    ])
    func frontmatterRuleIsShared(source: String, lines: Int) { check(source, lines) }

    /// Limits must not depend on how the text is encoded.
    @Test func frontmatterLimitsAreShared() {
        func times(_ s: String, _ n: Int) -> String { String(repeating: s, count: n) }
        check("---\n\(times("名", 64)):\n---", 3)
        check("---\n\(times("名", 65)):\n---", 0)
        check("---\n\(times("😀", 32)):\n---", 3)
        check("---\n\(times("😀", 32))a:\n---", 0)
        check("---\na: \(times("é😀", 500))\n---", 3)
        check("---\(times(" ", 252))\na: b\n---", 3)
        check("---\(times(" ", 253))\na: b\n---", 0)
        check("---\n\(times("a: b\n", 498))---\nx", 500)
        check("---\n\(times("a: b\n", 499))---\nx", 0)
    }

    private func check(_ source: String, _ lines: Int) {
        #expect(index(source as NSString).frontmatterLineCount == lines)
        let doc = TextSnapshot(copying: source as NSString).withUTF8(GFMDialect().render)
        #expect(doc.blocks.first?.html.contains("class=\"frontmatter\"") ?? false == (lines > 0))
        #expect(doc.blocks.dropFirst(lines > 0 ? 1 : 0).allSatisfy { $0.startLine >= lines })
    }
}

@Suite struct LineIndexTests {
    @Test func randomEditsMatchAFullRebuild() {
        var r = Corpus.Random(seed: 99)
        let pieces = ["\n", "\n\n", "```\n", "~~~", "---\n", "\n---", "...\n", "a: b\n", "#", "a", "```", "text **b**\n", " ", "````\nx\n````\n", "é😀"]
        for round in 0..<60 {
            let text = NSMutableString(string: ["", "---\na: b\n---\nx\n```\ny\n```\n", "a\nb\nc", Corpus.mixed(bytes: 3_000)][round % 4])
            var current = index(text)
            for step in 0..<300 {
                let location = Int.random(in: 0...min(text.length, step % 3 == 0 ? 12 : .max), using: &r)
                let removed = Int.random(in: 0...min(text.length - location, step % 7 == 0 ? 400 : 5), using: &r)
                let insert = step % 4 == 0 ? "" : (0..<Int.random(in: 1...3, using: &r)).map { _ in pieces.randomElement(using: &r)! }.joined()
                let before = current
                text.replaceCharacters(in: NSRange(location: location, length: removed), with: insert)
                let n = (insert as NSString).length
                let change = current.edit(location: location, newLength: n, delta: n - removed) { text.getCharacters($2, range: NSRange(location: $0, length: $1)) }
                let full = index(text)
                #expect(current.starts == full.starts)
                #expect(current.states == full.states)
                #expect(current.length == full.length)
                #expect(current.frontmatterLineCount == full.frontmatterLineCount)
                #expect(current.count == before.count - change.replaced.count + change.insertedCount)
                // Any line outside `dirty` must have kept its state, or its colours would go stale.
                let shift = change.insertedCount - change.replaced.count
                for l in 0..<current.count where !change.dirty.contains(l) {
                    let old = l < change.replaced.lowerBound ? l : l - shift
                    if before.states[old] != current.states[l] { Issue.record("line \(l) changed state but was not marked dirty") }
                }
                if current.starts != full.starts || current.states != full.states { return }
            }
        }
    }

    /// The closing line can be swapped for another one at the same place, while the lines around it move.
    @Test(arguments: [("---\na: b\nc\n---\nx\n```", 10, 0, "\n---"), ("---\na: b\nc\n---\nx\n---\ny", 10, 6, "")])
    func frontmatterCanMoveWithoutChangingLength(source: String, location: Int, removed: Int, insert: String) {
        let text = NSMutableString(string: source)
        var current = index(text)
        text.replaceCharacters(in: NSRange(location: location, length: removed), with: insert)
        let n = (insert as NSString).length
        _ = current.edit(location: location, newLength: n, delta: n - removed) { text.getCharacters($2, range: NSRange(location: $0, length: $1)) }
        #expect(current.frontmatterLineCount == 4)
        #expect(current.states == index(text).states)
    }
}
