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
    @Test(arguments: ["---\na: b\n---\nx", "---\n---\nx", "---\n\na\n---", "--- \na\n---\t\nx", "----\na\n---", "---", "---\na", "x\n---\na\n---", "---\na\n---",
                      "---\n" + String(repeating: "a\n", count: 498) + "---\nx", "---\n" + String(repeating: "a\n", count: 499) + "---\nx"])
    func frontmatterRuleMatchesTheParser(source: String) {
        let lines = index(source as NSString).frontmatterLineCount
        let all = source.components(separatedBy: "\n")
        func render(_ s: String) -> [String] { TextSnapshot(copying: s as NSString).withUTF8(GFMDialect().render).blocks.map(\.html) }
        // Text whose frontmatter is dropped up front must render the same as the original.
        #expect(render(source) == render((lines > 0 ? [""] : []) .joined() + all.dropFirst(lines).joined(separator: "\n")))
        if lines == 0, source.hasPrefix("---\n") { #expect(render(source).first?.contains("<hr") == true) }
    }
}

@Suite struct LineIndexTests {
    @Test func randomEditsMatchAFullRebuild() {
        var r = Corpus.Random(seed: 99)
        let pieces = ["\n", "\n\n", "```\n", "~~~", "---\n", "a", "```", "text **b**\n", " ", "````\nx\n````\n", "é😀"]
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
}
