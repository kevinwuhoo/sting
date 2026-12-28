import AppKit
import MarkdownCore
import TestCorpus
import Testing
@testable import AppCore

/// An editor without a window. In these tests `^` is the caret and `‹›` a selection.
@MainActor private final class Editor {
    let view = EditorView(), undo = UndoManager()

    init(_ marked: String) {
        view.documentUndoManager = undo
        let plain = marked.filter { !"^‹›".contains($0) }
        view.load(plain)
        if let caret = marked.firstIndex(of: "^") { select(NSRange(location: marked[..<caret].utf16.count, length: 0)) }
        if let from = marked.firstIndex(of: "‹"), let to = marked.firstIndex(of: "›") {
            select(NSRange(location: marked[..<from].utf16.count, length: marked[from..<to].utf16.count - 1))
        }
    }

    func select(_ range: NSRange) { view.textView.setSelectedRange(range) }

    var marked: String {
        let s = NSMutableString(string: view.text), r = view.textView.selectedRange()
        if r.length == 0 { s.insert("^", at: r.location) } else { s.insert("›", at: r.upperBound); s.insert("‹", at: r.location) }
        return s as String
    }

    /// `↑` and `↓` are the commands. False when the last one was not available.
    @discardableResult func press(_ keys: String) -> Bool {
        var worked = true
        for key in keys {
            let before = marked
            worked = view.textView.canMoveLines(down: key == "↓")
            if key == "↓" { view.textView.moveLineDown(nil) } else { view.textView.moveLineUp(nil) }
            #expect((marked != before) == worked)
        }
        return worked
    }

    func nextEvent() async throws { while undo.groupingLevel > 0 { try await Task.sleep(for: .milliseconds(1)) } }
}

@MainActor @Suite(.serialized) struct MoveLinesTests {
    init() { useOwnSettings() }

    @Test(arguments: [
        ("a\nb^\nc", "↑", "b^\na\nc"),
        ("a\n^b\nc", "↓", "a\nc\n^b"),
        ("a\nb^\n", "↑", "b^\na\n"),
        ("a\nb\n‹c\nd›\ne", "↑↑", "‹c\nd›\na\nb\ne"),
        ("‹a\nb\n›c", "↓", "c\n‹a\nb›"),
        ("‹a\nb\n›c\n", "↓", "c\n‹a\nb\n›"),
        ("a^\n\nb", "↓", "\na^\nb"),
        ("---\nt: x\n---\na\nb^", "↑", "---\nt: x\n---\nb^\na"),
        // Lists
        ("- a^\n  - x\n  more\n\n  para\n- b\n  - y\n- c", "↓", "- b\n  - y\n- a^\n  - x\n  more\n\n  para\n- c"),
        ("- a\n  - x\n- b^\n  - y", "↑", "- b^\n  - y\n- a\n  - x"),
        ("- a\n\n\n- b^\n", "↑", "- b^\n\n\n- a\n"),
        ("- a\n  - x\n  - y^\n- b", "↑", "- a\n  - y^\n  - x\n- b"),
        ("- a\n  ‹x\n- b›\n- c", "↓", "- c\n- a\n  ‹x\n- b›"),
        ("- a\n  one^\n  two", "↓", "- a\n  two\n  one^"),
        ("- [ ] a\n- [x] b^", "↑", "- [x] b^\n- [ ] a"),
        ("- a\n  ```\n  x\n  ```\n- b^", "↑", "- b^\n- a\n  ```\n  x\n  ```"),
        ("> - a\n> - b^", "↑", "> - b^\n> - a"),
        ("p\n\n‹- a\n- b›\n\nq", "↑↑", "‹- a\n- b›\n\np\n\n\nq"),
        ("x^\n- a\n- b\n\ny", "↓", "- a\n- b\n\nx^\ny"),
        ("x^\n- a", "↓", "- a\n\nx^"),
        // Numbers
        ("1. a\n2. b^\n3. c", "↓", "1. a\n2. c\n3. b^"),
        ("1. a\n2. b^\n3. c", "↑", "1. b^\n2. a\n3. c"),
        ("1. a^\n1. b\n1. c", "↓", "1. b\n1. a^\n1. c"),
        ("4) a\n5) ‹b\n6) c›\n7) d", "↓", "4) a\n5) d\n6) ‹b\n7) c›"),
        ("9. a^\n   more\n10. b\n    - x", "↓", "9. b\n   - x\n10. a^\n    more"),
        // Code
        ("```\na^\nb\n```", "↓", "```\nb\na^\n```"),
        ("x\n```^\na\n```\ny", "↑", "```^\na\n```\nx\ny"),
        ("x^\n```\na\n```\ny", "↓", "```\na\n```\nx^\ny"),
        ("x\n‹```\na›\nb\n```\ny", "↓", "x\ny\n‹```\na›\nb\n```"),
        ("```\n- a\n  - b\n- c^\n```", "↑↑", "```\n- c^\n- a\n  - b\n```"),
        ("t\n\n    a\n    b^", "↑", "t\n\n    b^\n    a"),
        ("t^\n\n    a\n    b\n", "↓", "\n    a\n    b\nt^\n"),
        // Tables, headings with a line below, quotes
        ("| a |\n|---|\n| b |\n| ^c |", "↑", "| a   |\n| --- |\n| ^c   |\n| b   |"),
        ("| a |\n|---|\n| b |\n^| c |", "↑", "| a   |\n| --- |\n| ^c   |\n| b   |"),
        ("x^\n| a |\n|---|\n| b |\n\ny", "↓", "| a |\n|---|\n| b |\n\nx^\ny"),
        ("x^\n| a |\n|---|\n| b |", "↓", "| a |\n|---|\n| b |\n\nx^"),
        ("x\n‹| a |\n|---|\n| b |\n›", "↑", "‹| a |\n|---|\n| b |\n›\nx\n"),
        ("x^\n\nTitle\n===\ny", "↓", "\nTitle\n===\nx^\ny"),
        ("x\n\nOne\nTitle^\n===\ny", "↑", "One\nTitle^\n===\nx\n\ny"),
        ("x^\n> a\n> b\n\ny", "↓", "> a\n> b\n\nx^\ny"),
        ("> a\n> b^\n\nc", "↑", "> b^\n> a\n\nc"),
        ("x\n‹> a\n> b›\n", "↑", "‹> a\n> b›\n\nx\n"),
    ])
    func moving(before: String, keys: String, after: String) {
        let e = Editor(before)
        #expect(e.press(keys))
        #expect(e.marked == after)
    }

    @Test(arguments: [
        ("a^\nb", "↑"), ("a\nb^", "↓"), ("a\nb^\n", "↓"), ("a\n^", "↑"), ("^", "↓"),
        ("---\nt: x\nu: y^\n---\na", "↑"), ("---\nt: x\n---\na^\nb", "↑"), ("---\nt: x\n---^\na\nb", "↓"), ("---\n‹t: x\n---\na›\nb", "↓"),
        ("a\n---\nt: x\n\n---^", "↑"),
        ("x\n- a^\n- b", "↑"), ("- a\n- b^\n\nx", "↓"), ("- a\n  - b^\n- c", "↓"), ("- a\n  - b^", "↑"), ("- a\n  b^\n- c", "↓"), ("- a\n  b^", "↑"),
        ("x\n```\na^\nb\n```", "↑"), ("```\na\nb^\n```\nx", "↓"), ("x\n```^\na", "↑"), ("x\n‹y\n```\na›", "↑"), ("```\na^\n", "↓"),
        ("| a^ |\n|---|\n| b |\n| c |", "↓"), ("| a |\n|---|\n| ^b |\n| c |", "↑"), ("| a |\n|---|\n| b |\n| ^c |\n\nx", "↓"),
        ("> a^\n> b\n\nx", "↑"), ("x\n\n> a\n> b^\n\nx", "↓"),
    ])
    func whereNothingCanMove(before: String, key: String) {
        let e = Editor(before)
        if before.hasPrefix("a\n---\nt") { // the lines would become frontmatter, now or one step later
            while e.press(key) {}
            #expect(e.view.index.frontmatterLineCount == 0)
            return
        }
        #expect(!e.press(key))
        #expect(e.marked == before)
        let item = NSMenuItem(title: "", action: key == "↑" ? #selector(SourceTextView.moveLineUp(_:)) : #selector(SourceTextView.moveLineDown(_:)), keyEquivalent: "")
        #expect(!e.view.textView.validateMenuItem(item))
    }

    @Test func eachPressIsOneUndoStep() async throws {
        let e = Editor("1. a^\n2. b\n3. c"), start = e.view.text
        e.press("↓")
        try await e.nextEvent()
        let once = e.view.text
        e.press("↓")
        try await e.nextEvent()
        #expect(e.view.text == "1. b\n2. c\n3. a")
        e.undo.undo()
        #expect(e.view.text == once)
        e.undo.undo()
        #expect(e.view.text == start && !e.undo.canUndo)
    }

    /// Whatever moves, every word stays in the same kind of block, and nothing is lost.
    @Test func movingNeverChangesWhatTextIs() async {
        var r = Corpus.Random(seed: 4), moved = 0, wrong: [String] = []
        let pieces: [(Int) -> String] = [
            { "w\($0)x" }, { "w\($0)x" }, { "w\($0)x\nw\($0)y" }, { _ in "" }, { _ in "" }, { "# w\($0)x" }, { "w\($0)x\n---" }, { "- w\($0)x" }, { "- w\($0)x\n- w\($0)y" },
            { "- w\($0)x\n  w\($0)y\n  - w\($0)z\n\n  w\($0)v" }, { "1. w\($0)x\n2. w\($0)y\n   - w\($0)z" }, { "```\nw\($0)x\n\n- w\($0)y\n```" }, { "- w\($0)x\n  ```\n  w\($0)y\n  ```\n- w\($0)z" },
            { "> w\($0)x\n> w\($0)y" }, { "> - w\($0)x\n> - w\($0)y\n>\n> w\($0)z" }, { "| w\($0)x |\n|---|\n| w\($0)y |\n| w\($0)z |" }, { "\n    w\($0)x\n    w\($0)y\n" },
        ]
        /// The tags around each word.
        func places(_ text: String) -> [String: String] {
            let html = TextSnapshot(copying: text as NSString).withUTF8(GFMDialect().render).blocks.map(\.html).joined()
            var open: [String] = [], places: [String: String] = [:]
            for match in html.matches(of: #/<(/?)(ul|ol|blockquote|pre|table|h[1-6])\b[^>]*>|w\d+[a-z]/#) {
                if let tag = match.output.2 { if match.output.1 == "/" { open.removeLast() } else { open.append(String(tag)) } } else { places[String(match.output.0)] = open.joined(separator: " ") }
            }
            return places
        }
        for _ in 0..<2_500 {
            await Task.yield()
            let text = (0..<Int.random(in: 2...6, using: &r)).map { pieces.randomElement(using: &r)!($0) }.joined(separator: "\n")
                .replacing(#/(?m)^((?: *(?:[->]|\d\.)| +w).*(?=\n[w|])|\|.*(?=\nw))\n/#) { "\($0.output.1)\n\n" } // or the text would be in the item, quote or table
            let e = Editor(text), n = text.utf16.count, at = Int.random(in: 0...n, using: &r)
            e.select(NSRange(location: at, length: Bool.random(using: &r) ? 0 : Int.random(in: 0...(n - at), using: &r)))
            let before = e.marked, key = Bool.random(using: &r) ? "↓" : "↑"
            guard e.press(key) else { continue }
            moved += 1
            if places(e.view.text) != places(text) { wrong.append("\(key) \(before)\n->\n\(e.marked)\n") }
        }
        #expect(moved > 1_000)
        #expect(wrong.isEmpty, "\(wrong.min { $0.count < $1.count } ?? "")")
    }

    /// Down and up again, each time from where the lines are, and with nothing but numbers and empty lines changed.
    @Test func theWayBackIsTheSame() {
        let text = "# H\n\nOne\ntwo\n\n1. a\n   - x\n2. b\n\n   more\n3. c\n\n```\ncode\n```\n\n> q\n> r\n\n| a |\n|---|\n| b |\n\nEnd\n"
        for line in ["# H", "One", "two", "a", "b", "c", "```", "code", "> q", "End"] {
            let e = Editor(text)
            e.select((text as NSString).range(of: line))
            var places = [e.marked]
            while e.press("↓") { places.append(e.marked) }
            for place in places.dropLast().reversed().map({ $0.filter { $0 != "\n" } }) {
                while e.marked.filter({ $0 != "\n" }) != place, e.press("↑") {}
                #expect(e.marked.filter { $0 != "\n" } == place)
            }
        }
    }

    @Test func staysFastInAHugeFile() {
        let e = Editor(Corpus.mixed(bytes: 5_000_000)), middle = e.view.utf16Count / 2
        for (what, range) in [("line", NSRange(location: middle, length: 0)), ("lines", NSRange(location: middle, length: 100_000))] {
            e.select(range)
            var worst = Duration.zero, moved = 0
            for key in "↓↓↓↓↑↑↑↑" { worst = max(worst, ContinuousClock().measure { if e.press(String(key)) { moved += 1 } }) }
            #expect(moved > 4 && worst < .seconds(1), "\(what): \(moved) \(worst)")
        }
        for (what, text) in [("fence", Corpus.fence(bytes: 1_000_000)), ("list", String(repeating: "- item\n", count: 100_000)), ("paragraph", String(repeating: "some text\n", count: 100_000)), ("numbers", (1...20_000).map { "\($0). x" }.joined(separator: "\n"))] {
            let e = Editor(text)
            e.select(NSRange(location: text.utf16.count / 2, length: 0))
            let took = ContinuousClock().measure { e.press("↓↓↑") }
            #expect(took < .seconds(3), "\(what): \(took)")
        }
    }

    @Test(arguments: [0, 60]) func theViewFollows(selected: Int) {
        let e = Editor((0..<400).map { "line \($0)" }.joined(separator: "\n"))
        e.select(NSRange(location: 20, length: selected))
        for (keys, line) in [(String(repeating: "↓", count: 80), 80), (String(repeating: "↑", count: 70), 12)] {
            e.press(keys)
            let caret = e.view.index.line(at: e.view.textView.selectedRange().location)
            #expect(abs(caret - line) < 3 && e.view.visibleLines().contains(caret), "\(caret) \(e.view.visibleLines())")
            #expect(!e.view.visibleLines().contains(line == 80 ? 2 : 80))
        }
    }
}
