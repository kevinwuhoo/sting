import Foundation
import TestCorpus
import Testing
@testable import MarkdownCore

private func render(_ s: String) -> RenderedDocument {
    TextSnapshot(copying: s as NSString).withUTF8(GFMDialect().render)
}

@Suite struct TaskBoxTests {
    /// The boxes in the order of the HTML, as the page would find them.
    private func boxes(_ document: RenderedDocument) -> [(block: Int, note: String)] {
        document.blocks.enumerated().flatMap { i, block in
            block.html.components(separatedBy: TaskBox.attribute + "=\"").dropFirst().map { (i, String($0.prefix { $0 != "\"" })) }
        }
    }

    /// Clicks every box in turn. Each must change the mark that `*` stands on, and the HTML must then be what the new
    /// text renders to.
    @Test(arguments: [
        "- [*] a", "* [*] a\n+ [*] b\n- [*] c", "1. [*] a\n2) [*] b\n10. [*] c", "- [*] a\n  - [*] b\n    1. [*] c\n- [*] d", "- [*] a\n\n- [*] b\n\n\n  text\n- [*] c",
        "-\t[*]\ta\n\t- [*] b", "  -   [*]   a", "- [*] a [ ] b [x] c\n- [*] [ ] d\n- [*] [x]", "- [*] \n- [*] a", "- [*] [a]: b\n- [*] [a](c)", "- [*] # a\n- [*] - [ ] b",
        "```\n- [ ] a\n```\n\n- [*] b\n\n      - [ ] code\n- [*] c\n  ```\n  - [ ] d\n  ```\n- [*] e", "    - [ ] a\n\ntext\n- [*] b", "- [ ]a\n- [*] b\n- [] c\n- [-] d\n- \\[ ] e\n-  [*] f",
        "---\nt: 1\nlist:\n- [ ] no\n---\n- [*] a\n- [*] b", "a\n\n<details>\n<summary>S</summary>\n\n- [*] b\n\ntext\n\n- [*] c\n  - [*] d\n\n</details>\n\n- [*] e",
        "x[^1] y[^é]\n\n- [*] a\n\n[^1]: note\n    - [*] b\n    - [*] c\n[^é]: note\n\n    - [*] d",
        "[^1]: note\n    - [*] b\n\nx[^1]\n\n- [*] a\n\nend", "é 😀\n\n- a 😀\n  - [*] é [ ]\n- [*] b", "text\n| a |\n|---|\n- [*] a", "- [*] a\n---\n- [*] b\n***\n- [*] c",
        "> - [*] a\n> - [*] *b*\n>\n>   text\n>   - [*] c", "> [!NOTE]\n> - [*] a\n> 1. [*] b [ ]\n>    > * [*] c\n\n- [*] d", "- a\n  > - [*] b\n- [*] c\n\n> - [ ]a\n> - \\[ ] b\n> - a [ ] c", "[^1]: > - [*] a\n    > - [*] b\n\nx[^1]\n\n>- [*] c",
        "- <b>\n- [*] a\n\n</b>\n\n- [*] b", "- [*] a\nb\n[ ] c\n\n\n\n1. x\n   - [*] c",
        "- - [*] a", "1. - [*] a\n   - [*] b\n2. [*] c", "- - - [*] a\n    - [*] b\n  - [*] c\n- [*] d", "* 1) [*] a\n\n  2) [*] b\n\n     text", "- - a\n  - [*] b", "- > - + [*] a\n\n-\t-\t[*]\ta",
        "- - \\[ ] a\n- - [ ]a\n- - a [ ] b\n- - [*] c [ ]", "[^1]: - [*] a\n\nx[^1]",
    ])
    func everyBoxChangesItsOwnMark(pattern: String) {
        for marks in [" ", "x", "X"] {
            var document = render(pattern.replacing("*] ", with: marks + "] ").replacing("*]\t", with: marks + "]\t"))
            var text = pattern.replacing("*] ", with: marks + "] ").replacing("*]\t", with: marks + "]\t")
            let places = pattern.indices.filter { pattern[$0] == "*" && pattern[..<$0].last == "[" }.map { pattern[..<$0].utf16.count }
            let found = boxes(document)
            #expect(found.count == places.count, "\(pattern)")
            var changed: [Int] = []
            for (block, note) in found {
                guard let task = document.task(note, inBlock: block) else { Issue.record("no task \(note)"); continue }
                #expect(task.isTicked == (marks != " "))
                let lines = text.components(separatedBy: "\n")
                #expect(TaskBox.state(in: Array(lines[task.line].utf16), at: task.column) == task.isTicked)
                let at = lines[..<task.line].reduce(0) { $0 + $1.utf16.count + 1 } + task.column + 1
                changed.append(at)
                text = (text as NSString).replacingCharacters(in: NSRange(location: at, length: 1), with: task.isTicked ? " " : "x")
                document.toggle(task)
                #expect(document == render(text), "\(text)")
                #expect(document.task(note, inBlock: block)?.isTicked == !task.isTicked)
            }
            #expect(changed.sorted() == places, "\(pattern)")
        }
    }

    @Test func rawHTMLIsNoTask() {
        let raw = "<input type=\"checkbox\" /> "
        let document = render("- \(raw)a\n- [ ] b \(raw)\n\n<ul><li>\(raw)c</li></ul>\n\n- [x] d")
        #expect(boxes(document).count == 2)
        #expect(document.task("0.2", inBlock: 1) == nil && document.task("9.2", inBlock: 0) == nil && document.task("", inBlock: 0) == nil && document.task("0.2", inBlock: 7) == nil)
    }

    /// cmark makes the item above a task of its own because of the number, which is too long for a list.
    @Test func boxesWithoutAPlaceInTheSourceStayDisabled() {
        for text in ["- a\n\n  1234567890. [ ] b", "- a [ ] c\n\n  1x [ ] b"] {
            #expect(boxes(render(text)).isEmpty)
            #expect(render(text).blocks[0].html.contains("disabled"))
        }
    }

    @Test func movedBlocksKeepTheirHTML() {
        #expect(render("- [ ] a\n  - [ ] b").blocks[0].html == render("x\n\ny\n\n- [ ] a\n  - [ ] b").blocks[2].html)
    }

    @Test(arguments: [("- [ ] a", true), ("- [x] a", true), ("- [X]", true), ("- [-] a", false), ("- [ ]a", false), ("-[ ] a", false), ("a [ ] a", false), ("1. [ ] a", true), (". [ ] a", false), ("é - [ ] a", false)])
    func recognisesABoxInTheSource(line: String, isBox: Bool) {
        #expect((TaskBox.state(in: Array(line.utf8), at: line.utf8.firstIndex(of: 91).map { line.utf8.distance(from: line.startIndex, to: $0) }!) != nil) == isBox)
        #expect(TaskBox.state(in: Array(line.utf8), at: 99) == nil && TaskBox.state(in: Array(line.utf8), at: 0) == nil)
    }

    /// Footnotes render last. One defined further up is a changing number of lines away from there.
    @Test func editsKeepBoxesInFootnotesInPlace() {
        for text in ["[^1]: note\n    - [ ] b\n\nx[^1]\n\ny\n\nend\n\nz", "x[^1]\n\ny\n\nend\n\nz\n\n[^1]: note\n    - [ ] b"] {
            var document = render(text), local = 0
            let lines = text.components(separatedBy: "\n"), end = lines.firstIndex(of: "end")!
            for new in [["end", "", "more"], ["End"]] {
                let edited = Array(lines[..<end] + new + lines[(end + 1)...]), change = LineChange(old: end..<end + 1, newCount: new.count)
                guard let region = document.region(for: change) else { continue }
                let part = edited[region.sourceLines.clamped(to: 0..<edited.count)].joined(separator: "\n")
                guard let patch = TextSnapshot(copying: part as NSString).withUTF8({ GFMDialect().render($0, for: region, in: document) }) else { continue }
                let before = document
                document.apply(patch)
                #expect(document == render(edited.joined(separator: "\n")))
                document = before
                local += 1
            }
            #expect(local == (text.hasPrefix("x") ? 2 : 1)) // the full render has to move the boxes of the first
        }
    }
}
