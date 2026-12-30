import CryptoKit
import Foundation
import SourceHighlighting
import TestCorpus
import Testing
@testable import MarkdownCore
@testable import SourceEditing

private func render(_ s: String) -> RenderedDocument { TextSnapshot(copying: s as NSString).withUTF8(GFMDialect().render) }
private func html(_ s: String) -> String { render(s).blocks.map(\.html).joined() }

@Suite struct EmojiTests {
    // MARK: Where names become emoji

    @Test(arguments: [
        (":tada:", "<p>🎉</p>\n"), (":+1: :-1: :100:", "<p>👍 👎 💯</p>\n"), (":white_check_mark:", "<p>✅</p>\n"), (":e-mail:", "<p>📧</p>\n"),
        // Inside a word, and next to punctuation and other names.
        ("a:tada:b", "<p>a🎉b</p>\n"), ("(:tada:).", "<p>(🎉).</p>\n"), ("::tada::", "<p>:🎉:</p>\n"), (":tada::+1:", "<p>🎉👍</p>\n"),
        (":tada:tada:", "<p>🎉tada:</p>\n"), (":nope:tada:", "<p>:nope🎉</p>\n"), ("Note: :tada:", "<p>Note: 🎉</p>\n"),
        // In other formatting.
        ("**:tada:** _:white_check_mark:_ ~~:tada:~~", "<p><strong>🎉</strong> <em>✅</em> <del>🎉</del></p>\n"),
        ("[:tada: x](y)", "<p><a href=\"y\">🎉 x</a></p>\n"), ("![a :tada:](y.png)", "<p><img src=\"y.png\" alt=\"a 🎉\" /></p>\n"),
        ("- :tada: a", "<ul>\n<li>🎉 a</li>\n</ul>\n"), ("<b>:tada:</b>", "<p><b>🎉</b></p>\n"), (":tada:\n:tada:", "<p>🎉\n🎉</p>\n"),
        // The names are looked for in the finished text, where a backslash is gone.
        ("\\:tada:", "<p>🎉</p>\n"), (":white\\_check\\_mark:", "<p>✅</p>\n"),
        // Skin tones are Slack's.
        (":+1::skin-tone-2:", "<p>👍:skin-tone-2:</p>\n"), (":+1:🏽", "<p>👍🏽</p>\n"),
    ])
    func shows(text: String, want: String) { #expect(html(text) == want, "\(text)") }

    @Test(arguments: [
        ":nope:", ":octocat:", ":shipit:", ":TADA:", ":Tada:", ": tada:", ":tada :", ":tada", "tada:", "::", ":", ":ta\nda:", ":*tada*:", ":ta**da**:",
        "`:tada:`", "``a :tada: b``", "```\n:tada:\n```", "    :tada:", "```:tada:\n```", "$:tada:$",
        "[x](:tada:)", "[x](y \":tada:\")", "[x][:tada:]\n\n[:tada:]: y", "<http://a.b/:tada:>", "http://a.b/:tada:", "http://a.b/:tada:/c", "<b title=\":tada:\">c</b>", "<!-- :tada: -->", "a <!-- :tada: --> b",
        "<code>:tada:</code>", "a <code>b :tada: <i>:tada:</i></code>", "<pre>\n:tada:\n</pre>", "a <tt>:tada:</tt>", "---\nicon: :tada:\n---", ":\(String(repeating: "a", count: 41)):",
        "a[^:tada:]\n\n[^:tada:]: b",
    ])
    func leavesAlone(text: String) {
        let html = html(text)
        #expect(!html.contains("🎉") && !html.contains("custom"), "\(html)")
        var plain = GFMDialect()
        plain.showsEmoji = false
        #expect(html == TextSnapshot(copying: text as NSString).withUTF8(plain.render).blocks.map(\.html).joined())
    }

    @Test func codeTagsEnd() {
        #expect(html("<code>:tada:</code> :tada: <tt>:tada:</tt> [:tada:](x) <CODE>:tada:</CODE> :tada:")
            == "<p><code>:tada:</code> 🎉 <tt>:tada:</tt> <a href=\"x\">🎉</a> <CODE>:tada:</CODE> 🎉</p>\n")
        #expect(html("`<code>` :tada:") == "<p><code>&lt;code&gt;</code> 🎉</p>\n")
        #expect(html("<codex>:tada:</codex>").contains("🎉"))
    }

    @Test func inBlocksOfHTML() {
        #expect(html("<h1 title=\":tada: >\">:tada: A &amp; B</h1>") == "<h1 title=\":tada: >\">🎉 A &amp; B</h1>\n")
        #expect(html("<div>\n<!-- :tada: --><code>:tada:</code> 1 < 2 :tada:\n</div>") == "<div>\n<!-- :tada: --><code>:tada:</code> 1 < 2 🎉\n</div>\n")
        #expect(html("- a\n\n  <p>:tada:</p>").contains("<p>🎉</p>"))
        #expect(html("> <p>:tada:</p>").contains("<p>🎉</p>"))
        #expect(html("<details>\n<summary>:tada:</summary>\n\n:+1:\n\n</details>").contains("🎉</summary>"))
        #expect(html("<div>\n:tada: <a title=\":tada:").hasSuffix("🎉 <a title=\":tada:\n")) // a tag that never ends
    }

    @Test func inTables() {
        let cells = html("| :tada: | b |\n|:--|--:|\n| a :+1: | `:tada:` |")
        #expect(cells.contains(">🎉</th>") && cells.contains(">a 👍</td>") && cells.contains("<code>:tada:</code>"))
    }

    /// Anchors keep the name, as in the many files that link to "#rocket-getting-started".
    @Test func headings() {
        let document = render("# :rocket: Getting Started\n\n## :white_check_mark:\n\n## ![:tada:](a.png) b `:tada:`")
        #expect(document.outline.map(\.title) == ["🚀 Getting Started", "✅", "🎉 b :tada:"])
        #expect(document.outline.map(\.anchor) == ["rocket-getting-started", "white_check_mark", "-b-tada"])
        #expect(document.blocks[0].html == "<h1 id=\"rocket-getting-started\">🚀 Getting Started</h1>\n")
    }

    @Test func editingABlockGivesTheSame() throws {
        let old = render("# a\n\nb :tad\n\nc"), text = "# a\n\nb :tada:\n\nc"
        let region = try #require(old.region(for: LineChange(old: 2..<3, newCount: 1)))
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)[region.sourceLines.clamped(to: 0..<5)].joined(separator: "\n")
        let patch = try #require(TextSnapshot(copying: lines as NSString).withUTF8 { GFMDialect().render($0, for: region, in: old) })
        var new = old
        new.apply(patch)
        #expect(new.blocks.map(\.html) == render(text).blocks.map(\.html) && new.blocks[1].html == "<p>b 🎉</p>\n")
    }

    /// GitHub has no way to escape a name, so pasted text must not end up full of backslashes for want of one.
    @Test func pastedNamesStayAsTheyAre() {
        #expect(PastedMarkdown(html: "<p><b>a</b> :tada: b</p>")?.text == "**a** :tada: b")
    }

    @Test func aDoubleClickFindsTheName() {
        let source = "a :tada: b :tada: c", shown = "a 🎉 b 🎉 c"
        #expect(SourcePlace.find(7..<9, in: shown, source: source) == 11)
        #expect(SourcePlace.find(10..<11, in: shown, source: source) == 18)
    }

    /// The parser must find what a look through the finished page would, however the text around the names reads.
    @Test func isTheSameAsReplacingThemInThePage() {
        let pieces = [":", ":", ":tada:", ":tada:", "tada", ":white_check_mark:", ":white\\_check\\_mark:", "\\:tada:", "\\", "_", "*", "**", "~~", "`", "``", "[", "](x)", "]", "[^", "$", " ", "\n", "\n\n", "a", "w", "www.", "+1", ":+1:",
                      "<code>", "</code>", "<b>", "</b>", "<b title=\":tada:\">", "<!-- ", " -->", "<", ">", "- ", "> ", "\n<div>\n", "</div>\n\n", "| a | b |\n|---|---|\n| ", " | "]
        var random = Corpus.Random(seed: 7), plain = GFMDialect(), changed = 0
        plain.showsEmoji = false
        for _ in 0..<6_000 {
            let text = (0..<Int.random(in: 1...14, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
            if text.contains("[^[") { continue } // cmark itself reads past the end of a constant here
            let html = render(text).blocks.map(\.html)
            if text.contains("www.") || text.contains("[^") || text.contains(/\w\\:/) { continue } // see `differsFromGitHub`
            if text.contains(/(?s)<code>.*?(\]\(x\)|\||\n\n)/) { continue } // a tag that may close in another link, cell or block
            let blocks = TextSnapshot(copying: text as NSString).withUTF8(plain.render).blocks.map(\.html)
            let want = blocks.map { html in var html = html; return html.withUTF8(EmojiNames.replacing) ?? html }
            #expect(html == want, "\(text.debugDescription)")
            if want != blocks { changed += 1 }
        }
        #expect(changed > 1_000)
    }

    /// Rare text in which GitHub, as far as its filter is known, shows an emoji and the parser does not get to see the name.
    @Test(arguments: [":tada\\:", "&#58;tada:", "[^:tada:]", "www.a.b/:tada:"]) func differsFromGitHub(text: String) { #expect(!html(text).contains("🎉")) }

    // MARK: Time

    @Test(arguments: [":", "a:", ":tada:", ":tada ", ":tad:", "::tada", "\\:tada:", "<code>:tada:", "[:tada:](x) ", "[:tada:", ":tada:_", "a_:tada:", ":\\_", ":thinking\\_face:", "<b>:tada:", "http://a.b:+1:"])
    func manyColonsTakeNoLonger(piece: String) {
        for text in [String(repeating: piece, count: 50_000), "<div>\n" + String(repeating: piece, count: 50_000)] {
            let text = TextSnapshot(copying: text as NSString), start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            _ = text.withUTF8(GFMDialect().render)
            let time = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9
            if ProcessInfo.processInfo.environment["STING_TIMES"] != nil { print("\(piece): \(time) s") }
            #expect(time < 5) // reading back to the start of the text for each would take minutes
        }
    }

    // MARK: The list

    @Test func theTableIsWhatTheScriptMade() {
        let table = EmojiTable.lines.withUTF8Buffer { String(decoding: $0, as: UTF8.self) }
        #expect(SHA256.hash(data: Data(table.utf8)).map { String(format: "%02x", $0) }.joined() == EmojiTable.sha256)
        let lines = table.split(separator: "\n", omittingEmptySubsequences: false).map { $0.split(separator: " ", omittingEmptySubsequences: false).map(String.init) }
        #expect(lines.count == EmojiTable.count && lines.allSatisfy { $0.count == 2 && $0[0].utf8.count <= EmojiNames.maxLength })
        #expect(zip(lines, lines.dropFirst()).allSatisfy { Array($0[0].utf8).lexicographicallyPrecedes(Array($1[0].utf8)) })
        // Each is found, and none of its neighbours in its place.
        func emoji(_ name: String) -> String? { Array(name.utf8).withUnsafeBufferPointer { EmojiNames.emoji(named: $0).map { String(decoding: $0, as: UTF8.self) } } }
        let names = Set(lines.map { $0[0] })
        for line in lines {
            #expect(emoji(line[0]) == line[1])
            #expect(html(":\(line[0]):") == "<p>\(line[1])</p>\n")
            for other in [line[0] + "a", String(line[0].dropLast()), line[0] + " "] where !names.contains(other) { #expect(emoji(other) == nil) }
        }
        #expect(emoji("") == nil && emoji("\n") == nil && emoji("zzzz") == nil && emoji("+") == nil)
    }

    @Test func suggestions() {
        #expect(EmojiNames.matching("tad").map(\.name) == ["tada"] && EmojiNames.matching("TADA").map(\.emoji) == ["🎉"])
        let checks = EmojiNames.matching("check").map(\.name)
        #expect(checks.first == "checkered_flag" && checks.contains("white_check_mark"))
        #expect(EmojiNames.matching("").isEmpty && EmojiNames.matching(" ").isEmpty && EmojiNames.matching("octocat").isEmpty)
    }

    /// The caret is at the ¦.
    @Test(arguments: [
        (":¦", true), ("a :¦", true), ("a (:¦) b", true), ("- :¦", true), ("# :¦", true), ("**:¦", true), ("a\n    :¦", true),
        ("Note:¦", false), ("10:¦30", false), ("https:¦", false), ("std::¦", false), ("`a :¦`", false), ("```\n:¦\n```", false), ("a\n\n    :¦", false),
        ("[x](:¦)", false), ("<div>\n:¦\n</div>", false), ("---\na: :¦\n---", false),
    ])
    func offersNames(text: String, want: Bool) {
        let caret = (text as NSString).range(of: "¦").location, text = text.replacing("¦", with: "") as NSString
        var index = LineIndex()
        index.rebuild(length: text.length) { text.getCharacters($2, range: NSRange(location: $0, length: $1)) }
        #expect(Draft(text, index, selections: [NSRange(location: caret, length: 0)]).opensEmojiName() == want)
    }
}
