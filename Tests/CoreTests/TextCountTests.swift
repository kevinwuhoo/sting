import Foundation
import TestCorpus
import Testing
@testable import MarkdownCore

private func count(_ s: String, isFromTop: Bool = true) -> TextCount { TextSnapshot(copying: s as NSString).withUTF8 { GFMDialect().count($0, isFromTop: isFromTop) } }

@Suite struct TextCountTests {
    /// The second text is what a reader sees of the first, each block on a line of its own.
    @Test(arguments: [
        ("", "", 0), ("  \n\n", "", 0),
        ("Two words", "Two words", 2), ("One\ntwo  \nthree\\\nfour", "One two\nthree\nfour", 4),
        ("don't well-known 3.14 and/or 1,000", "don't well-known 3.14 and/or 1,000", 5),
        ("a - b — c—d … !", "a - b — c—d … !", 4),
        ("**S**ting is *very* ~~slow~~ `fast()`", "Sting is very slow fast()", 5),
        ("# A title #\n\nSetext\n===\n\n---\n\n***", "A title\nSetext", 3),
        ("&copy; Fish &amp; chips \\*", "© Fish & chips *", 2),
        ("[a link](https://example.com/some/page \"the title\"), [ref][r]\n\n[r]: https://example.com 'x y'", "a link, ref", 3),
        ("https://example.com/some/page and <a@b.co>", "https://example.com/some/page and a@b.co", 3),
        ("before ![an image](a.png \"title\") after", "before  after", 2),
        ("- one\n- two three\n  1. four\n\n     five", "one\ntwo three\nfour\nfive", 5),
        ("- [ ] open\n- [x] done\n\n> - [x] quoted", "open\ndone\nquoted", 3),
        ("| a b | c |\n|:--|--:|\n| **d** | `e` |\n| | f |", "a b\nc\nd\ne\nf", 6),
        ("> quoted\ntext\n\n> [!NOTE]\n> Mind this\n\n> [!tip]", "quoted text\nMind this", 4),
        ("text\n\n```swift\nlet a = 1\n```\n\n    more code\n\n```mermaid\ngraph TD\n```\n\nend", "text\nend", 2),
        ("so $a + b$ is\n\n$$\nc d\n$$\n\n$5 or $6", "so  is\n$5 or $6", 5),
        ("---\ntitle: Not this\n---\n\nText", "Text", 1),
        ("A note[^1].\n\n[^1]: The *text* of it.\n[^2]: Never used, never shown", "A note.\nThe text of it.", 6),
        ("a <b>bold</b><br>word <!-- not this --> x<sup>2</sup>", "a bold\nword  x2", 4),
        ("<div align=\"center\">\n  <b>S</b>ting &amp;\n  more\n</div>\n\n<!-- no\n\nno -->\n\n<style>\np { no: no }\n</style>", "Sting & more", 2),
        ("<table><tr><td>a</td><td>b c</td></tr></table>\n\n<details>\n<summary>Open me</summary>\n\nInside\n\n</details>", "a\nb c\nOpen me\nInside", 6),
        ("<pre>\nnot this\n</pre>", "", 0),
        ("Party 👩‍👩‍👧 🎉🇩🇪 time 👍🏽", "Party 👩‍👩‍👧 🎉🇩🇪 time 👍🏽", 2),
        ("Ça va\u{A0}bien, Zoe\u{308} — naïve", "Ça va bien, Zoë — naïve", 5),
        ("Привет, мир. 안녕하세요 세계. مرحبا بالعالم", "Привет, мир. 안녕하세요 세계. مرحبا بالعالم", 6),
        ("我喜欢**咖啡**。", "我喜欢咖啡。", 3), ("東京に行きます", "東京に行きます", 4),
        ("ฉันชอบกาแฟ", "ฉันชอบกาแฟ", 3), ("使用Sting编辑器 v2.0", "使用Sting编辑器 v2.0", 4),
    ])
    func countsWhatAReaderReads(source: String, seen: String, words: Int) {
        #expect(count(source) == TextCount(words: words, characters: seen.count { $0 != "\n" }), "\(source)")
    }

    @Test func onlyTheTopHasFrontmatter() {
        let text = "---\ntitle: One two\n---\n\nText"
        #expect(count(text).words == 1 && count(text, isFromTop: false).words == 4)
    }

    /// Whatever is around it, a document counts as much as its parts.
    @Test func partsAddUp() {
        let text = Corpus.mixed(bytes: 60_000, unicode: true).replacingOccurrences(of: "[^", with: "[")
        let whole = count(text), twice = count(text + "\n\n" + text.drop { $0 != "\n" }.dropFirst().split(separator: "---\n\n", maxSplits: 1)[1])
        #expect(whole.words > 5_000 && twice == TextCount(words: 2 * whole.words, characters: 2 * whole.characters))
    }

    @Test func oddTextIsCounted() {
        #expect(count("a \u{0} b").words == 2)
        #expect(count(String(repeating: "<div>", count: 500) + "x\n\nend").words == 1) // too deep to read
        let long = String(repeating: "汉字", count: 50_000)
        #expect(count(long).characters == 100_000)
    }

    @Test(arguments: [(0, 0), (239, 0), (240, 1), (359, 1), (360, 2), (2400, 10)])
    func minutesAreRounded(words: Int, minutes: Int) { #expect(TextCount(words: words).minutes == minutes) }
}
