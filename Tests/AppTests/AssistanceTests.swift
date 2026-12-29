import AppKit
import MarkdownCore
import TestCorpus
import Testing
@testable import AppCore
@testable import SourceEditing

/// An editor without a window. In these tests `|` is the caret and `‹›` a selection.
@MainActor private final class Editor {
    let view = EditorView(), undo = UndoManager()
    var text: NSTextView { view.textView }

    init(_ marked: String) {
        view.documentUndoManager = undo
        var plain = "", ranges: [NSRange] = [], start = 0
        for c in marked {
            switch c {
            case "|": ranges.append(NSRange(location: plain.utf16.count, length: 0))
            case "‹": start = plain.utf16.count
            case "›": ranges.append(NSRange(location: start, length: plain.utf16.count - start))
            default: plain.append(c)
            }
        }
        view.load(plain)
        if !ranges.isEmpty { text.selectedRanges = ranges.map { NSValue(range: $0) } }
    }

    var marked: String {
        let s = NSMutableString(string: view.text)
        for r in text.selectedRanges.map(\.rangeValue).reversed() {
            if r.length == 0 { s.insert("|", at: r.location) } else { s.insert("›", at: r.upperBound); s.insert("‹", at: r.location) }
        }
        return s as String
    }

    /// `⏎` is Return, `⇥` Tab, `⇤` Shift-Tab and `⌫` Backspace.
    func type(_ keys: String) {
        for c in keys {
            switch c {
            case "⏎": text.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            case "⇥": text.doCommand(by: #selector(NSResponder.insertTab(_:)))
            case "⇤": text.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
            case "⌫": text.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
            default: text.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0))
            }
        }
    }

    func apply(_ format: Format) { view.textView.apply(format) }

    /// Lets the undo manager close the current event's group, as happens between two key presses.
    func nextEvent() async throws { while undo.groupingLevel > 0 { try await Task.sleep(for: .milliseconds(1)) } }
}

/// The text of rendered Markdown.
private func shown(_ text: String) -> String {
    let html = TextSnapshot(copying: text as NSString).withUTF8(GFMDialect().render).blocks.map(\.html).joined()
    return html.replacing(#/<[^>]*>|\s/#, with: "")
}

/// The lists in rendered Markdown, such as `ul(a ol(b c))`.
private func outline(_ text: String) -> String {
    let html = TextSnapshot(copying: text as NSString).withUTF8(GFMDialect().render).blocks.map(\.html).joined()
    return html.replacing(#/<(ul|ol)[^>]*>/#) { "\($0.output.1)(" }.replacing(#/</(ul|ol)>/#, with: ")")
        .replacing(#/<input[^>]*checked[^>]*>/#, with: "[x]").replacing(#/<input[^>]*>/#, with: "[ ]")
        .replacing(#/<[^>]*>/#, with: " ").replacing(#/\s+/#, with: " ").replacing("( ", with: "(").replacing(" )", with: ")")
        .trimmingCharacters(in: .whitespaces)
}

@MainActor @Suite(.serialized) struct AssistanceTests {
    init() { useOwnSettings() }

    @Test(arguments: [
        ("- a|", "⏎", "- a\n- |"),
        ("* a| b", "⏎", "* a\n* |b"),
        ("+   a|", "⏎", "+   a\n+   |"),
        ("  9. a|", "⏎", "  9. a\n  10. |"),
        ("1) a|\n2) b", "⏎", "1) a\n2) |\n2) b"),
        ("- [x] a|", "⏎", "- [x] a\n- [ ] |"),
        ("3. [X] a|", "⏎", "3. [X] a\n4. [ ] |"),
        ("> a|", "⏎", "> a\n> |"),
        ("> > 1. a|", "⏎", "> > 1. a\n> > 2. |"),
        ("- a ‹b c› d", "⏎", "- a \n- |d"),
        ("- ‹a\n- b› c", "⏎", "- \n- |c"),
        ("-      code|", "⏎", "-      code\n- |"),
        ("999999999. a|", "⏎", "999999999. a\n999999999. |"),
        // Not a list, or not in its text
        ("|- a", "⏎", "\n|- a"),
        ("a|", "⏎", "a\n|"),
        ("-|", "⏎", "-\n|"),
        ("* * *|", "⏎", "* * *\n|"),
        ("1234567890. a|", "⏎", "1234567890. a\n|"),
        ("```\n- a|\n```", "⏎", "```\n- a\n|\n```"),
        ("---\nk:\n- a|\n---\n", "⏎", "---\nk:\n- a\n|\n---\n"),
        ("---\n- a|\n---\n", "⏎", "---\n- a\n- |\n---\n"), // two lines across the page
        // Empty items
        ("- a|", "⏎⏎b", "- a\n\nb|"),
        ("- a\n\n- |", "⏎", "- a\n\n|"),
        ("- |", "⏎", "|"),
        ("- a\n  - |", "⏎", "- a\n- |"),
        ("1. a\n   - [ ] |", "⏎", "1. a\n2. [ ] |"),
        ("> a|", "⏎⏎b", "> a\n\nb|"),
        ("> > a|", "⏎⏎b", "> > a\n>\n> b|"),
        ("> - a\n> - |", "⏎", "> - a\n>\n> |"),
    ])
    func returnKey(before: String, keys: String, after: String) {
        let e = Editor(before)
        e.type(keys)
        #expect(e.marked == after)
    }

    @Test(arguments: [
        ("- a\n- b|", "⇥", "- a\n  - b|", "ul(a ul(b))"),
        ("- a\n- b|", "⇥⇤", "- a\n- b|", "ul(a b)"),
        ("- a|", "⇥", "- a|", "ul(a)"),
        ("1. a\n2. b|\n3. c", "⇥", "1. a\n   1. b|\n3. c", "ol(a ol(b) c)"),
        ("10. a\n11. b|", "⇥", "10. a\n    1. b|", "ol(a ol(b))"),
        ("1. a\n   1. x\n2. b|", "⇥", "1. a\n   1. x\n   2. b|", "ol(a ol(x b))"),
        ("- a\n  * x\n    + y\n- b|", "⇥", "- a\n  * x\n    + y\n  * b|", "ul(a ul(x ul(y) b))"),
        ("- [ ] a\n- [x] b|", "⇥", "- [ ] a\n  - [x] b|", "ul([ ] a ul([x] b))"),
        ("- a\n\n  text\n\n- b|", "⇥", "- a\n\n  text\n\n  - b|", "ul(a text ul(b))"),
        ("- a\n\ntext\n\n- b|", "⇥", "- a\n\ntext\n\n- b|", "ul(a) text ul(b)"),
        ("- a\n# h\n- b|", "⇥", "- a\n# h\n- b|", "ul(a) h ul(b)"),
        ("- a\n- b|\n  - c\n\n    d\n- e", "⇥", "- a\n  - b|\n    - c\n\n      d\n- e", "ul(a ul(b ul(c d)) e)"),
        ("- a\n  ```\nx\n  ```\n- b|", "⇥", nil, nil),
        ("‹- a\n- b\n- c›", "⇥", "‹- a\n  - b\n  - c›", "ul(a ul(b c))"),
        ("- a\n‹1. b\n2. c\n›- d", "⇥", "- a\n‹  1. b\n  2. c\n›- d", "ul(a ol(b c) d)"),
        ("- a\n‹  - b\n  - c\n    - d›", "⇤", "- a\n‹- b\n- c\n  - d›", "ul(a b c ul(d))"),
        ("1. a\n   1. b|\n   2. c\n   3. d", "⇤", "1. a\n2. b|\n   1. c\n   3. d", "ol(a b ol(c d))"),
        ("1. a\n   - b\n     - c|", "⇤⇤", "1. a\n   - b\n2. c|", "ol(a ul(b) c)"),
        ("> - a\n> - b|", "⇥", "> - a\n>   - b|", "ul(a ul(b))"),
        ("- a\n\t- b\n- c|", "⇥", "- a\n\t- b\n    - c|", "ul(a ul(b c))"),
        ("x|", "⇥", "x\t|", "x"),
        ("```\n- a\n- b|\n```", "⇥", "```\n- a\n- b |\n```", nil),
    ] as [(String, String, String?, String?)])
    func tabKey(before: String, keys: String, after: String?, nesting: String?) {
        let e = Editor(before)
        e.type(keys)
        if let after { #expect(e.marked == after) }
        if let nesting { #expect(outline(e.view.text) == nesting) }
    }

    /// Tab must never replace several selected lines.
    @Test(arguments: [
        ("```\n‹a\nb›\n```", "⇥", "```\n‹    a\n    b›\n```"),
        ("```\nx\n‹a\n\nb\n›```", "⇥⇥", "```\nx\n‹        a\n\n        b\n›```"),
        ("```\nx ‹a› y\n```", "⇥", "```\n    x ‹a› y\n```"),
        ("```\n    ‹a\n  b\nc›\n```", "⇤", "```\n  ‹a\nb\nc›\n```"),
        ("‹```js\na\n```›", "⇥", "‹```js\n    a\n```›"),
        ("```\na\n‹```\n\n~~~\n›b\n~~~", "⇥", "```\na\n‹```\n\n~~~\n›b\n~~~"),
        // The block's own indentation
        ("```\nif\n  a\n‹b\nc›\n```", "⇥", "```\nif\n  a\n‹  b\n  c›\n```"),
        ("```\nif\n\ta\n‹\tb\n›c\n```", "⇥", "```\nif\n\ta\n‹\t\tb\n›c\n```"),
        ("```\nif\n\ta\n‹\t\tb\nc›\n```", "⇤", "```\nif\n\ta\n‹\tb\nc›\n```"),
        ("```\nif\n   a\n‹\tb›\n   c\n```", "⇤", "```\nif\n   a\n‹ b›\n   c\n```"),
        // In quotes and lists, and indented code
        ("> ```\n> ‹a\n> b›\n> ```", "⇥", "> ```\n> ‹    a\n>     b›\n> ```"),
        ("> ```\n‹>   a\n> b\n›> ```", "⇤", "> ```\n‹> a\n> b\n›> ```"),
        ("```\n‹> a\n> b›\n```", "⇥", "```\n‹    > a\n    > b›\n```"),
        ("- ```\n‹    a\n  b\n›  ```", "⇤", "- ```\n‹  a\n  b\n›  ```"),
        ("1. x\n   ```\n   ‹a\n   b›\n   ```", "⇥⇤⇤", "1. x\n   ```\n   ‹a\n   b›\n   ```"),
        ("t\n\n‹    a\n\n      b›\n\nt", "⇥", "t\n\n‹      a\n\n        b›\n\nt"),
        ("t\n\n‹    a\n     b›", "⇤", "t\n\n‹    a\n    b›"),
        ("t\n\n‹\ta\n\tb›", "⇥", "t\n\n‹\t\ta\n\t\tb›"),
        // Only a caret
        ("```\n|a\n```", "⇥⇥⇤", "```\n    |a\n```"),
        ("```\n  a|b\n```", "⇥", "```\n  a |b\n```"),
        ("```\nif\n  a\n|\n```", "⇥x", "```\nif\n  a\n  x|\n```"),
        ("```\n\ta\n|b\n```", "⇥", "```\n\ta\n\t|b\n```"),
        ("- ```\n|\n  ```", "⇥⇥", "- ```\n      |\n  ```"),
        ("> ```\n|> a\n> ```", "⇥", "> ```\n>     |a\n> ```"),
        ("```\na\n|```", "⇥", "```\na\n|```"),
        // Not code
        ("a ‹b\nc› d", "⇥⇤", "a ‹b\nc› d"),
        ("‹a\n›b", "⇥", "‹a\n›b"),
        ("‹a\n\n```\nb\n```›", "⇥", "‹a\n\n```\nb\n```›"),
        ("```\n‹b\n```\na›", "⇥", "```\n‹b\n```\na›"),
        ("---\n‹a: 1\nb: 2›\n---\n", "⇥", "---\n‹a: 1\nb: 2›\n---\n"),
        ("a ‹b› c", "⇥", "a \t| c"),
    ])
    func tabWithLinesSelected(before: String, keys: String, after: String) {
        let e = Editor(before)
        e.type(keys)
        #expect(e.marked == after)
    }

    @Test func tabInALongCodeBlockIsFastAndExact() async throws {
        let line = "if a {\n    b()\n}\n", text = "```\n" + String(repeating: line, count: 10_000) + "```\n"
        let e = Editor(text)
        e.text.setSelectedRange(NSRange(location: 4, length: text.utf16.count - 8))
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) // other suites run at the same time
        e.type("⇥")
        let took = Duration.nanoseconds(Int64(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start))
        #expect(e.view.text == "```\n" + String(repeating: "    if a {\n        b()\n    }\n", count: 10_000) + "```\n")
        #expect(took < .seconds(5), "\(took)")
        try await e.nextEvent()
        e.undo.undo()
        #expect(e.view.text == text && !e.undo.canUndo)
    }

    @Test func tabKeepsCodeCodeAndLosesNothing() async {
        var r = Corpus.Random(seed: 21), changed = 0
        let starts = ["", "", "  ", "    ", "\t", "- ", "- a\n\n      ", "> ", ">     "]
        for _ in 0..<1_500 {
            await Task.yield()
            let text = (0..<Int.random(in: 3...9, using: &r)).map { i in
                switch Int.random(in: 0..<6, using: &r) {
                case 0: ""
                case 1...2: ["", "- ", "> "].randomElement(using: &r)! + "```" // the line index knows no others
                default: starts.randomElement(using: &r)! + "w\(i)"
                }
            }.joined(separator: "\n")
            let e = Editor(text), n = text.utf16.count, at = Int.random(in: 0..<n, using: &r)
            let range = NSRange(location: at, length: Int.random(in: 0...(n - at), using: &r)), outward = Bool.random(using: &r)
            func blocks(_ text: String) -> [String] {
                let html = TextSnapshot(copying: text as NSString).withUTF8(GFMDialect().render).blocks.map(\.html).joined()
                return html.matches(of: #/(?s)<pre.*?</pre>/#).map { String($0.output.replacing(#/\s/#, with: "")) }
            }
            guard let change = Draft(text as NSString, e.view.index, selections: [range]).indentedCode(outward: outward) else { continue }
            e.text.setSelectedRange(range)
            e.view.textView.edit { _ in change }
            if e.view.text != text { changed += 1 }
            #expect(blocks(e.view.text) == blocks(text) && shown(e.view.text) == shown(text), "\(outward) \(range): \(text)\n->\n\(e.view.text)")
        }
        #expect(changed > 300, "\(changed)")
    }

    @Test func listsMadeByTypingNestAsShown() {
        let e = Editor("|")
        e.type("1. one⏎two⏎⇥inner⏎more⏎⇥deep⏎⏎back⏎⏎three⏎⏎Text")
        #expect(e.view.text == "1. one\n2. two\n   1. inner\n   2. more\n      1. deep\n   3. back\n3. three\n\nText")
        #expect(outline(e.view.text) == "ol(one two ol(inner more ol(deep) back) three) Text")
    }

    @Test(arguments: [
        // Wrapping
        ("a ‹b› c", "*", "a *‹b›* c"),
        ("a ‹b› c", "**", "a **‹b›** c"),
        ("‹a›", "`", "`‹a›`"),
        ("‹a› b ‹c›", "~~", "~~‹a›~~ b ~~‹c›~~"),
        ("‹a› b ‹c›", "(", "(‹a›) b (‹c›)"),
        ("a‹ b › c", "_", "a‹ _b_ › c"),
        ("a ‹b c› d", "[", "a [b c](|) d"),
        ("a ‹b› c", "[u) d", "a [b](u) d| c"),
        ("- [ ] ‹a›", "[", "- [ ] [a](|)"),
        ("‹![a](b)›", "[", "[![a](b)](|)"),
        ("‹`a`›", "[", "[`a`](|)"),
        ("a ‹b›: c", "[", "a [b](|): c"),
        ("‹a\nb›", "[", "[a\nb](|)"),
        ("‹a\n›b", "[", "[a](|)\nb"),
        ("[^1]: ‹a›", "[", "[^1]: [a](|)"),
        // Only brackets
        ("‹a›(u)", "[", "[‹a›](u)"),
        ("‹a›: u", "[", "[‹a›]: u"),
        ("`a ‹b›`", "[", "`a [‹b›]`"),
        ("[a ‹b›](u)", "[", "[a [‹b›]](u)"),
        ("‹a› ‹b›", "[", "[‹a›] [‹b›]"),
        ("‹a\n\nb›", "[", "[‹a\n\nb›]"),
        ("‹a] b›", "[", "[‹a] b›]"),
        ("‹- a\n- b›", "_", "‹- _a_\n- _b›_"),
        ("```\n‹a›\n```", "*", "```\n*|\n```"),
        // Pairs
        ("a |", "*b*", "a *b*|"),
        ("a |", "**b** c", "a **b** c|"),
        ("a |", "***b***", "a ***b***|"),
        ("a *|*b", "c", "a *c|*b"),
        ("a |", "~~b~~", "a ~~b~~|"),
        ("2 |", "* 3", "2 * 3|"),
        ("2|", "*3", "2*3|"),
        ("|", "* a", "* a|"),
        ("|", "***", "***|"),
        ("|", "___", "___|"),
        ("|", "```", "```|"),
        ("|", "`a`", "`a`|"),
        ("a |b", "*", "a *|b"),
        ("a |b", "(", "a (|b"),
        ("a|", "_b", "a_b|"),
        ("a |", "\\*b", "a \\*b|"),
        ("|", "- [ ] a", "- [ ] a|"),
        ("|", "[a](b)", "[a](b)|"),
        ("f|", "(x)", "f(x)|"),
        ("|", "say \"hi\"", "say \"hi\"|"),
        ("|", "it's 5\" big", "it's 5\" big|"),
        ("a |*b*", "*", "a *|*b*"),
        ("a `b |", "*", "a `b *|"),
        ("```\n|\n```", "(", "```\n(|\n```"),
        ("**a|", "**", "**a**|"),
        // Backspace
        ("a |", "(⌫", "a |"),
        ("a **|**", "⌫⌫", "a |"),
        // Return leaves nothing behind that the next line would start with
        ("a |", "(⏎b", "a (\nb|"),
        ("a |", "[\"⏎b", "a [\"\nb|"),
        ("- a |", "(⏎b", "- a (\n- b|"),
        ("- a |", "(b⏎c", "- a (b)\n- c|"),
        ("- **b|**", "⏎", "- **b**\n- |"),
        ("a |", "(b⏎c) d", "a (b\nc) d|"),
        ("a (|) b", "⏎", "a (\n|) b"),
        ("a **|**", "*", "a ***|**"),
        ("a **b|**", "**", "a **b**|"),
        // Code that only GFM recognises
        ("> ```\n> - a|", " (⇥⏎", "> ```\n> - a (   \n|"),
        ("- ```\n  - a|", " (⇥⏎", "- ```\n  - a (   \n|"),
        ("- ```|", "⏎", "- ```\n|"),
        ("> ```\n> |", "(\"", "> ```\n> (\"|"),
        ("a\n\n    |", "(b)", "a\n\n    (b)|"),
        ("a\n\n    - code|", " (⇥⏎", "a\n\n    - code (    \n|"),
        ("- a\n\n      - code|", "⇥", "- a\n\n      - code  |"),
        ("> ```\n> x\n> ```\n> - a|", "⏎(", "> ```\n> x\n> ```\n> - a\n> - (|)"),
        ("- ```\n  x\n- a|", "⏎(", "- ```\n  x\n- a\n- (|)"),
        ("- a\n  - b\n    - c|", "⏎(", "- a\n  - b\n    - c\n    - (|)"),
        ("a (b|)", "⌫⌫", "a |"),
        ("*a*|*b*", "⌫", "*a|*b*"),
        ("a **b*|*", "⌫", "a **b|*"),
        ("`|`", "⌫", "|"),
        ("(a)|", "⌫", "(a|"),
    ])
    func pairs(before: String, keys: String, after: String) {
        let e = Editor(before)
        e.type(keys)
        #expect(e.marked == after)
    }

    @Test(arguments: [
        "it takes ~5 minutes to run", "open ~/Documents/notes.md now", "files matching *.swift are built",
        "the _id field is unique", "call f with *args and **kwargs today", "- ~5 min", "- *.md files", "~~5",
        "grep -v \"*.o\" file", "$ mv *.sh ~/tmp", "2 * 3 * 4", "a sad face :( and more", "one of :-( and ;)",
        "def f(*args, **kwargs)", "foo __init__ bar", "**bold *mix* b** _i_ ~~s~~ `c*` [a](b_c)", "say \"hi\" (she [said]) it's 5\" big",
        "| a | *b* | `c` |", "0 * * * * run", "**/*.swift and *", "use ``a ` b`` now", "(\"a\")", "{\"a\": [1, \"b\"]}", "- [ ] a (b)",
    ])
    func proseComesOutAsTyped(text: String) {
        let e = Editor("|")
        e.type(text)
        #expect(e.marked == text + "|")
    }

    @Test(arguments: [
        ("a ‹b› c", .bold, "a **‹b›** c"),
        ("a‹ b › c", .bold, "a‹ **b** › c"),
        ("a w|ord", .italic, "a *w|ord*"),
        ("a word|", .bold, "a **word**|"),
        ("a |", .code, "a `|`"),
        ("‹a b›", .strikethrough, "~~‹a b›~~"),
        ("‹- a\n- b\n\nc›", .bold, "‹- **a**\n- **b**\n\n**c›**"),
        ("‹# a›", .italic, "‹# *a›*"),
        ("‹a` b›", .code, "``‹a` b›``"),
        ("*‹a›*", .bold, "***‹a›***"),
        ("a **b c** d ‹e›", .italic, "a **b c** d *‹e›*"),
        // Part of formatted text
        ("**a ‹b› c**", .bold, "**a** ‹b› **c**"),
        ("‹**a**›", .bold, "‹a›"),
        ("__‹a›__", .bold, "‹a›"),
        ("***‹a›***", .italic, "‹**a**›"),
        ("*a ‹b* c›", .bold, "**‹*a b* c›**"),
        ("`a ‹b› c`", .bold, "**‹`a b c`›**"),
        ("‹[a](u)›", .bold, "**‹[a](u)›**"),
        ("[‹a›](u)", .bold, "[**‹a›**](u)"),
        ("a(‹(b)›)c", .bold, "a(**‹(b)›**)c"),
        // Where GFM would not accept the delimiters
        ("a‹.›b", .bold, "**‹a.b›**"),
        ("x (three‹)›", .strikethrough, "x (~~‹three)›~~"),
        ("日本‹「強調」›です。次", .bold, "**‹日本「強調」です›**。次"),
        ("two‹, a› b", .italic, "*‹two, a›* b"),
        // Links
        ("‹a b› c", .link, "[a b](|) c"),
        ("wo|rd", .link, "[word](|)"),
        ("‹https://x.com/a_b›", .link, "[|](https://x.com/a_b)"),
        ("|", .link, "[|]()"),
        // Blocks
        ("a|", .heading2, "## a|"),
        ("- a|", .heading1, "- # a|"),
        ("‹a\n\nb›", .bulleted, "- ‹a\n\n- b›"),
        ("‹a\nb›", .numbered, "1. ‹a\n2. b›"),
        ("‹a\nb›", .task, "- [ ] ‹a\n- [ ] b›"),
        ("‹a\n\nb›", .quote, "> ‹a\n>\n> b›"),
        ("|", .bulleted, "- |"),
        ("|", .quote, "> |"),
        ("```\nx|\n```", .quote, "```\nx|\n```"),
        ("```\n‹x›\n```", .bold, "```\n‹x›\n```"),
        ("---\na: ‹x›\n---\n", .bold, "---\na: ‹x›\n---\n"),
    ] as [(String, Format, String)])
    func formatting(before: String, format: Format, after: String) {
        let e = Editor(before), text = e.view.text
        e.apply(format)
        #expect(e.marked == after)
        e.apply(format)
        if before != "__‹a›__" { #expect(e.view.text == text) } // comes back with stars
    }

    @Test(arguments: [
        ("# a|", .heading2, "## a|"),
        ("‹# a\n### b›", .body, "‹a\nb›"),
        ("**a** ‹b›", .bold, "**a ‹b›**"),
        ("## two‹, **a *b* ›c** *it*", .bold, "## **two, a *b* c** *it*"),
        ("**(a)‹b›**", .bold, "(a)b"),
        ("‹**a** b›", .bold, "**a b**"),
        ("**fo‹o** b›ar", .bold, "**foo b**ar"),
        ("**a|**", .bold, "**a**|"),
        ("[‹a›](u)", .link, "‹a›"),
        ("[a](u|)", .link, "‹a›"),
        ("- [x] a|", .bulleted, "- a|"),
        ("* a\nb|", .bulleted, "* a\n* b|"),
        ("1. a\nb|", .numbered, "1. a\n2. b|"),
        ("‹- a\n  - b\n    - c\n- d›", .numbered, "1. a\n   1. b\n      1. c\n2. d"),
        ("- a|\n  - b", .numbered, "1. a|\n   - b"),
        ("‹- a\n  more\n- b›", .numbered, "1. a\n   more\n2. b"),
        // GFM has no headings in task items
        ("- [ ] a|", .heading2, "- ## a|"),
        ("- [x] # a|", .heading2, "- ## a|"),
        ("- [ ] ## a|", .heading2, "- [ ] a|"),
        ("- [ ] ## a|", .body, "- [ ] a|"),
        ("‹1. [ ] a\nb›", .heading1, "1. # a\n# b"),
        ("## a|", .task, "- [ ] a|"),
        ("> - # a|\n>   - b", .task, "> - [ ] a|\n>   - b"),
        ("# a|", .bulleted, "- # a|"),
        // The caret among the marks
        ("**b*|* one", .italic, "***b*|** one"),
        ("*|*b** one", .italic, "***|b*** one"),
        ("two*|**x***", .italic, "two**|x**"),
        ("*|*b** one", .bold, "|b one"),
        ("`` a` `|` b", .bold, "**`` a`| ``** b"),
        ("*|*(b)** one", .italic, "***|(b)*** one"),
        ("a **|**", .italic, "a ***|***"),
        ("a ***|***", .italic, "a **|**"),
        ("a **|**", .bold, "a |"),
    ] as [(String, Format, String)])
    func converting(before: String, format: Format, after: String) {
        let e = Editor(before)
        e.apply(format)
        #expect(after.contains(where: "|‹".contains) ? e.marked == after : e.view.text == after, "\(e.marked)")
    }

    @Test func switchTurnsTypingHelpOff() {
        let wasOn = SourceTextView.completes
        defer { SourceTextView.completes = wasOn }
        let e = Editor("- a|")
        SourceTextView.completes = false
        e.type("⏎(")
        #expect(e.marked == "- a\n(|")
        SourceTextView.completes = true
        e.type("⌫- (")
        #expect(e.marked == "- a\n- (|)")
    }

    @Test func inputMethodsAndPasteAreLeftAlone() {
        let e = Editor("- a |")
        let nowhere = NSRange(location: NSNotFound, length: 0)
        e.text.setMarkedText("(", selectedRange: NSRange(location: 1, length: 0), replacementRange: nowhere)
        e.apply(.bold)
        #expect(e.text.hasMarkedText())
        e.text.insertText("(", replacementRange: nowhere)
        #expect(e.marked == "- a (|")
        let board = NSPasteboard.withUniqueName() // never the user's clipboard
        defer { board.releaseGlobally() }
        for s in ["(", "*", "\n"] {
            board.clearContents()
            board.setString(s, forType: .string)
            _ = e.text.readSelection(from: board, type: .string)
        }
        #expect(e.marked == "- a ((*\n|")
    }

    @Test(arguments: [
        ("a ‹b c› d", "https://x.com/a_b", "a [b c](https://x.com/a_b)| d"),
        ("a‹ b ›c", " http://x.com\n", "a [b](http://x.com)| c"),
        ("‹me›", "mailto:a@b.c", "[me](mailto:a@b.c)|"),
        ("‹a›", "https://x.com/A_(b)", "[a](https://x.com/A_(b))|"),
        ("‹a›", "https://x.com/A)b", "[a](https://x.com/A%29b)|"),
        ("‹a›", "https://x.com/?q=a|b", "[a](https://x.com/?q=a%7Cb)|"),
        ("**‹a›**", "https://x.com", "**[a](https://x.com)|**"),
        ("‹![a](b)›", "https://x.com", "[![a](b)](https://x.com)|"),
        ("‹a\n›b", "https://x.com", "[a](https://x.com)|\nb"),
        ("[^1]: ‹a 1›", "https://x.com", "[^1]: [a 1](https://x.com)|"),
        ("‹😀 é›", "https://x.com", "[😀 é](https://x.com)|"),
        ("‹me›", " a.b+c@mail.example.com\n", "[me](mailto:a.b+c@mail.example.com)|"), ("‹a@b.co›", "https://x.com", "[a@b.co](https://x.com)|"), ("‹a@b.co›", "mailto:a@b.co", "[a@b.co](mailto:a@b.co)|"),
        // An ordinary paste
        ("‹a@b.co›", "c@d.co", nil), ("‹a›", "icon@2x.png", nil), ("‹a›", "a@b", nil), ("‹a›", "@b.co", nil), ("‹a›", "a@b.co, c@d.co", nil), ("‹a›", "git@b.co:c/d.git", nil),
        ("‹a›", "a@-b.co", nil), ("‹a›", "swift@6.0.1", nil), ("`‹a›`", "a@b.co", nil), ("|", "a@b.co", nil),
        ("‹<https://y.com>›", "https://x.com", nil),
        ("a|", "https://x.com", nil), ("‹a›", "x.com", nil), ("‹a›", "https://x.com and more", nil), ("‹a›", "https://", nil),
        ("‹a›", "javascript:alert(1)", nil), ("‹a\nb›", "https://x.com", "[a\nb](https://x.com)|"), ("a ‹b  \nc› d", "https://x.com", "a [b  \nc](https://x.com)| d"), ("> ‹a\n> b›", "https://x.com", "> [a\n> b](https://x.com)|"), ("‹a\nb\n\n›c", "a@b.co", "[a\nb](mailto:a@b.co)|\n\nc"),
        ("‹a\n\nb›", "https://x.com", nil), ("- ‹a\n- b›", "https://x.com", nil), ("‹a\n```\nb\n```›", "https://x.com", nil), ("‹a\n[b](u)›", "https://x.com", nil), ("‹https://y.com›", "https://x.com", nil),
        ("[a](‹u›)", "https://x.com", nil), ("![a](‹u›)", "https://x.com", nil), ("[‹a›](u)", "https://x.com", nil),
        ("[a]: ‹u›", "https://x.com", nil), ("<a href=\"‹u›\">b</a>", "https://x.com", nil), ("`a ‹b›`", "https://x.com", nil), ("`a\n‹b›`", "https://x.com", nil), ("[a\n‹b›](u)", "https://x.com", nil), ("**a\n‹b›**", "https://x.com", "**a\n[b](https://x.com)|**"),
        ("```\n‹a›\n```", "https://x.com", nil), ("---\na: ‹b›\n---\n", "https://x.com", nil),
    ] as [(String, String, String?)])
    func pastingAnAddress(before: String, address: String, after: String?) {
        let e = Editor(before), board = NSPasteboard.withUniqueName() // never the user's clipboard
        defer { board.releaseGlobally() }
        board.setString(address, forType: .string)
        let isLink = e.view.textView.pasteLink(from: board)
        #expect(isLink == (after != nil))
        #expect(e.marked == after ?? before)
    }

    @Test func pastingAnAddressIsOneUndoStep() async throws {
        let e = Editor("a ‹b› c"), board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("https://x.com", forType: .string)
        #expect(e.view.textView.pasteLink(from: board))
        try await e.nextEvent()
        e.undo.undo()
        #expect(e.view.text == "a b c" && !e.undo.canUndo)
    }

    @Test func eachActionIsOneUndoStep() async throws {
        for (before, keys) in [("a |", "("), ("‹a›", "*"), ("- a|", "⏎"), ("- a\n- |", "⏎"), ("- a\n‹- b\n- c›", "⇥"), ("```\n‹a\nb›\n```", "⇥"), ("(|)", "⌫"), ("a (|)", "⏎"), ("‹a› b\n‹c›", "`")] {
            let e = Editor(before), text = e.view.text
            e.type(keys)
            let after = e.view.text
            #expect(after != text)
            try await e.nextEvent()
            e.type("x")
            try await e.nextEvent()
            e.undo.undo()
            #expect(e.view.text == after, "typing afterwards is its own step: \(before) \(keys)")
            e.undo.undo()
            #expect(e.view.text == text)
            #expect(!e.undo.canUndo)
            e.undo.redo()
            #expect(e.view.text == after)
        }
    }

    @Test(arguments: 0..<3) func randomActionsUndoExactly(seed: Int) async throws {
        var r = Corpus.Random(seed: UInt64(seed) + 1)
        let start = "---\nt: *x*\n---\n# Head\n\n- one **bold *mix* text** 😀\n  - `code` two\n    1. deep\n\t- tab\n- [ ] task\n\n> quote\n> - in quote\n\n```\n- code (\n```\n9. nine [link](u_r_l)\n10. ten\n    text\n\n日本語 é ~~x~~\n"
        let e = Editor(start)
        let keys = Array("⏎⏎⇥⇥⇤⌫*_`~[(\")] ab->1.")
        for _ in 0..<150 {
            let n = e.view.utf16Count
            func range() -> NSRange {
                let at = Int.random(in: 0...n, using: &r)
                let raw = NSRange(location: at, length: Bool.random(using: &r) ? 0 : min(n - at, Int.random(in: 0...25, using: &r)))
                return raw.length == 0 && at == n ? raw : (e.view.text as NSString).rangeOfComposedCharacterSequences(for: raw)
            }
            if Int.random(in: 0..<3, using: &r) > 0 { e.text.setSelectedRange(range()) }
            if Int.random(in: 0..<6, using: &r) == 0 {
                let ranges = [range(), range()].sorted { $0.location < $1.location }.filter { $0.length > 0 }
                if ranges.count == 2, ranges[0].upperBound < ranges[1].location { e.text.selectedRanges = ranges.map { NSValue(range: $0) } }
            }
            let before = e.view.text, selection = e.marked
            if Bool.random(using: &r) {
                let format = Format.allCases.randomElement(using: &r)!
                e.apply(format)
                try await e.nextEvent()
                let after = e.view.text
                if after != before {
                    e.undo.undo()
                    #expect(e.view.text == before, "\(format) on \(selection)")
                    e.undo.redo()
                    #expect(e.view.text == after, "\(format) on \(selection)")
                }
            } else {
                e.type(String(keys.randomElement(using: &r)!))
                try await e.nextEvent()
            }
        }
        while e.undo.canUndo { e.undo.undo() }
        #expect(e.view.text == start)
    }

    /// Text that is formatted from plain text must come back exactly.
    @Test func applyingTwiceRestoresPlainText() async {
        var r = Corpus.Random(seed: 9)
        let words = ["one", "two,", "(three)", "dé", "日本", "😀", "x_y", "a.b", "5", "  "]
        for _ in 0..<40 {
            let line = { (0..<Int.random(in: 1...6, using: &r)).map { _ in words.randomElement(using: &r)! }.joined(separator: " ") }
            let text = (0..<Int.random(in: 1...4, using: &r)).map { _ in ["", "- ", "> "].randomElement(using: &r)! + line() }.joined(separator: "\n")
            for format in Format.allCases where format != .body {
                await Task.yield()
                // Lists and quotes start from text without them.
                let text = format.rawValue > Format.link.rawValue ? text.replacing(#/(?m)^(- |> )/#, with: "") : text
                let e = Editor(text), n = text.utf16.count, at = Int.random(in: 0...n, using: &r)
                let raw = NSRange(location: at, length: Int.random(in: 0...(n - at), using: &r))
                e.text.setSelectedRange(at == n ? raw : (text as NSString).rangeOfComposedCharacterSequences(for: raw))
                let start = e.marked
                e.apply(format)
                let once = e.marked
                e.apply(format)
                #expect(e.view.text == text, "\(format): \(start) -> \(once) -> \(e.marked)")
            }
        }
    }

    /// Commands must see the same formatting as the preview does.
    @Test func inlineFormattingIsReadAsGFMReadsIt() async {
        var r = Corpus.Random(seed: 3)
        let pieces = ["*", "*", "**", "***", "_", "__", "~~", "~", "~", "`", "``", "a", "b", " ", "(", ".", "\\", "[a](", "[", "](u)", ")", "é", "\nx", "\nx", "<b t=\"*\">", "<c:_>", "<", " \"", "\"", ">", "'"]
        for _ in 0..<3_000 {
            await Task.yield() // other suites share the main thread
            let text = "x" + (0..<Int.random(in: 2...12, using: &r)).map { _ in pieces.randomElement(using: &r)! }.joined() + "x"
            let html = TextSnapshot(copying: text as NSString).withUTF8(GFMDialect().render).blocks.map(\.html).joined()
            let found = InlineSpan.find(in: Units(text.replacing("\n", with: " "))), bold = found.filter { $0.kind == .strong }
            if bold.contains(where: { b in bold.contains { $0.content.contains(b.all) } }) { continue } // cmark-gfm renders bold inside bold as one
            for (kind, tag) in [(InlineSpan.Kind.strong, "<strong>"), (.emphasis, "<em>"), (.strikethrough, "<del>"), (.code, "<code>"), (.link, "<a ")] {
                #expect(found.count { $0.kind == kind } == html.components(separatedBy: tag).count - 1, "\(kind) in \(text): \(html)")
            }
        }
    }

    /// Inline commands may change how text looks, but never leave marks that the preview shows as text.
    @Test func formattingNeverShowsUpAsText() async {
        var r = Corpus.Random(seed: 5)
        let pieces = ["one", "two", ",", ".", "(", ")", " ", " ", "**", "*", "~~", "`c`", "[x](u)", "日本", "「", "」", "😀", "é", "_", "\\*"]
        var changed = 0
        for _ in 0..<1_500 {
            await Task.yield()
            let text = "x" + (0..<Int.random(in: 2...12, using: &r)).map { _ in pieces.randomElement(using: &r)! }.joined()
            if text.contains("****") { continue }
            let e = Editor(text), n = text.utf16.count, at = Int.random(in: 0..<n, using: &r)
            e.text.setSelectedRange((text as NSString).rangeOfComposedCharacterSequences(for: NSRange(location: at, length: Int.random(in: 1...(n - at), using: &r))))
            for format in [Format.bold, .italic, .strikethrough].shuffled(using: &r) {
                let before = e.marked, look = shown(e.view.text)
                e.apply(format)
                if e.marked != before { changed += 1 }
                #expect(shown(e.view.text) == look, "\(format): \(before) -> \(e.marked)")
            }
        }
        #expect(changed > 2_500)
    }

    /// The same with only a caret, at every place in the text.
    @Test func caretsAmongMarksLeaveNoneBehind() async {
        for text in ["**b** one", "two ***x***", "(p)**a *b***i*~~s~~", "**(b)** ~~a *b*~~", "``a`` **`b`** c", "[**b**](u) ***日本***", "- __b__ *a **b***",
                     "a **b\nc** d", "> `a\n> b` *c\nd*", "- *a\n  **b***\\\n  ~~c~~", "[a\nb](u\n\"t\") **c**"] {
            for at in 0...text.utf16.count {
                for format in [Format.bold, .italic, .strikethrough] {
                    let e = Editor(text)
                    e.text.setSelectedRange(NSRange(location: at, length: 0))
                    let before = e.marked
                    e.apply(format)
                    let once = e.view.text
                    if once.utf16.count > text.utf16.count, shown(once) != shown(text) { e.type("x") } // in an empty pair
                    #expect(shown(e.view.text).replacing("x", with: "") == shown(text).replacing("x", with: ""), "\(format): \(before) -> \(e.marked)")
                    guard once == e.view.text, once.utf16.count > text.utf16.count else { continue }
                    e.apply(format)
                    #expect(e.view.text == text, "\(format) twice: \(before) -> \(once) -> \(e.marked)")
                }
            }
        }
    }

    /// Many edits are made as a few larger ones, which must not show.
    @Test func commandsOnManyLinesAreOneExactStep() async throws {
        let text = "- parent\n" + String(repeating: "  - child (one)\n", count: 3_000)
        for action in ["numbered", "bold", "tab"] {
            let e = Editor(text)
            e.text.setSelectedRange(action == "numbered" ? NSRange(location: 3, length: 0) : NSRange(location: action == "tab" ? 11 : 0, length: e.view.utf16Count - (action == "tab" ? 11 : 0)))
            switch action { case "numbered": e.apply(.numbered); case "bold": e.apply(.bold); default: e.type("⇤") }
            let line = e.view.text.split(separator: "\n").last
            #expect(line == (action == "numbered" ? "   - child (one)" : action == "bold" ? "  - **child (one)**" : "- child (one)"))
            try await e.nextEvent()
            e.undo.undo()
            #expect(e.view.text == text)
            #expect(!e.undo.canUndo)
        }
    }

    @Test func menuShortcutsDoNotClash() {
        _ = NSApplication.shared
        final class Recents: NSObject, NSMenuDelegate {}
        func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items + menu.items.compactMap(\.submenu).flatMap(items) }
        let all = items(MainMenu.make(recents: Recents())).filter { !$0.keyEquivalent.isEmpty }
        let keys = all.map { i in
            let isUpper = i.keyEquivalent != i.keyEquivalent.lowercased()
            return "\(i.keyEquivalent.lowercased()) \(i.keyEquivalentModifierMask.union(isUpper ? .shift : []).rawValue)"
        }
        #expect(Set(keys).count == keys.count)
        #expect(all.filter { $0.action == #selector(SourceTextView.applyFormat(_:)) }.count == Format.allCases.count - 3 - Format.callouts.count) // headings 4 to 6 have none either
    }

    /// Lines in code, as far as typing help is concerned, against what the preview shows as code.
    @Test func codeInsideQuotesAndListsIsRecognised() async {
        var r = Corpus.Random(seed: 11)
        let starts = ["", "", "- ", "  ", "  - ", "    ", "1. ", "      ", "> ", "> - ", ">   ", ">     "]
        var wrong = 0, code = 0, total = 0
        for _ in 0..<1_500 {
            await Task.yield()
            let lines = (0..<Int.random(in: 2...9, using: &r)).map { i in
                Int.random(in: 0..<5, using: &r) == 0 ? "" : starts.randomElement(using: &r)! + ["w\(i)w", "w\(i)w", "```", "~~~"].randomElement(using: &r)!
            }
            let text = lines.joined(separator: "\n"), e = Editor(text)
            let html = TextSnapshot(copying: text as NSString).withUTF8(GFMDialect().render).blocks.map(\.html).joined()
            let blocks = html.matches(of: #/(?s)<pre.*?</pre>/#).map { String($0.output) }
            let draft = Draft(text as NSString, e.view.index, selections: [])
            for i in lines.indices where lines[i].contains("w\(i)w") && e.view.index.isProse(i) {
                let isCode = blocks.contains { $0.contains("w\(i)w") }
                let found = draft.isInnerCode(i)
                total += 1; if isCode { code += 1 }
                if isCode != found { wrong += 1 }
            }
        }
        #expect(code > 400 && total > 2_000)
        #expect(wrong <= 3) // text that goes on without its quote mark, then again with it
    }
}
