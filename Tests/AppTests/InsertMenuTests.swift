import AppKit
import MarkdownCore
import SourceHighlighting
import Testing
@testable import AppCore
@testable import SourceEditing

@MainActor @Suite(.serialized) struct InsertMenuTests {
    init() {
        useOwnSettings()
        SourceTextView.showsInsertMenu = true
    }

    /// `|` is the caret, right after the slash. `‹›` in the result is the selection.
    private func editor(_ marked: String) -> EditorView {
        let e = EditorView(), caret = (marked as NSString).range(of: "|").location
        e.load(marked.replacing("|", with: "", maxReplacements: 1))
        e.textView.setSelectedRange(NSRange(location: caret, length: 0))
        return e
    }
    private func draft(_ e: EditorView) -> Draft { Draft(e.text as NSString, e.index, selections: [e.textView.selectedRange()]) }
    private func insert(_ kind: Insertion.Kind, _ e: EditorView) { let start = draft(e).selections[0].start.offset - 1; e.textView.edit { $0.inserting(kind, from: start) } }
    private func marked(_ e: EditorView) -> String {
        let s = NSMutableString(string: e.text), r = e.textView.selectedRange()
        if r.length == 0 { s.insert("|", at: r.location) } else { s.insert("›", at: r.upperBound); s.insert("‹", at: r.location) }
        return s as String
    }
    private func html(_ text: String) -> String {
        TextSnapshot(copying: text as NSString).withUTF8(GFMDialect().render).blocks.map(\.html).joined().replacing(#/ (data-[a-z]+|id|dir)="[^"]*"/#, with: "").replacing("\n", with: "")
    }

    @Test(arguments: [
        ("/|", true), ("a\n\n/|\n\nb", true), ("a\n/|", true), ("- /|", true), ("- [ ] /|", true), ("> /|", true), ("- a\n  /|", true), ("- a\n    - b\n\n      /|", true), ("  /|", true),
        ("a /|", false), ("//|", false), ("and/|", false), ("/|b", false), ("# /|", false), ("```\n/|\n```", false), ("a\n\n    /|", false), ("- ```\n  /|\n  ```", false),
        ("---\nt: 1\n/|\n---\n", false), ("-/|", false), ("a|", false), ("- a\n\n        /|", false), ("<div>\n- /|", false), ("<details>\n\n/|\n\n</details>", true),
    ]) func opensOnlyWhereALineOrItemStarts(marked: String, opens: Bool) {
        #expect(draft(editor(marked)).insertions().isEmpty != opens)
    }

    @Test func offersCalloutsOnlyWhereGitHubKnowsThem() {
        for (marked, want) in [("/|", true), ("> /|", false), ("- /|", false), ("- a\n\n  /|", false), ("- a\n\n/|", true)] {
            #expect(draft(editor(marked)).insertions().contains { $0.kind == .format(.tip) } == want)
        }
    }

    @Test(arguments: [
        ("/|", Insertion.Kind.format(.heading2), "## |"), ("- [ ] /|", .format(.heading1), "- # |"), ("a\n/|", .format(.heading1), "a\n\n# |"),
        ("/|", .format(.bulleted), "- |"), ("/|", .format(.numbered), "1. |"), ("/|", .format(.task), "- [ ] |"), ("- /|", .format(.task), "- [ ] |"), ("- /|", .format(.bulleted), "- |"),
        ("- a\n/|", .format(.bulleted), "- a\n- |"), ("a\n/|", .format(.bulleted), "a\n\n- |"), ("> a\n> /|", .format(.task), "> a\n>\n> - [ ] |"), ("/|\nb", .format(.bulleted), "- |\n\nb"),
        ("/|\n- b", .format(.bulleted), "- |\n- b"),
        ("/|", .format(.quote), "> |"), ("- /|", .format(.quote), "- > |"), ("/|\nb", .format(.quote), "> |\n\nb"), ("/|\n> b", .format(.quote), "> |\n\n> b"),
        ("/|", .format(.tip), "> [!TIP]\n> |"), ("a\n/|\nb", .format(.note), "a\n\n> [!NOTE]\n> |\n\nb"),
        ("/|\nb", .format(.codeBlock), "```\n|\n```\nb"), ("- /|", .format(.codeBlock), "- ```\n  |\n  ```"), ("> 1. /|", .format(.codeBlock), "> 1. ```\n>    |\n>    ```"),
        ("/|", .table, "| ‹Column 1› | Column 2 |\n| -------- | -------- |\n|          |          |\n|          |          |"), ("-   /|", .table, "-   | ‹Column 1› | Column 2 |\n    | -------- | -------- |\n    |          |          |\n    |          |          |"),
        ("> [!NOTE]\n> /|\n> b", .table, "> [!NOTE]\n>\n> | ‹Column 1› | Column 2 |\n> | -------- | -------- |\n> |          |          |\n> |          |          |\n>\n> b"),
        ("a\n/|", .divider, "a\n\n---\n|"), ("/|", .divider, "***\n|"), ("a\n\n- /|", .divider, "a\n\n- ***\n  |"),
        ("a\n/|\nb", .image, "a\n\n![](|)\n\nb"), ("/|\n---\nb", .image, "![](|)\n\n---\nb"), ("- [x] /|", .image, "- [x] ![](|)"), ("- > a\n  > /|", .divider, "- > a\n  >\n  > ---\n  > |"), ("* /|", .divider, "* ---\n  |"),
        ("- a\n  - b\n    > c\n    /|", .image, "- a\n  - b\n    > c\n\n    ![](|)"), ("> # a\n/|", .format(.note), "> # a\n\n> [!NOTE]\n> |"), ("> ---\n/|", .format(.quote), "> ---\n\n> |"),
        ("/|\n    code", .format(.bulleted), "- |\n\n      code"),
        ("---\nNote: a\n\n/|", .divider, "---\nNote: a\n\n***\n|"),
        ("/|\nb\n\n    code", .format(.bulleted), "- |\n\nb\n\n    code"), ("- /|\nb\n\n    code", .format(.numbered), "1. |\n\nb\n\n    code"), ("- /|\n  b", .format(.numbered), "1. |\n   b"), ("/|\n\n    code", .format(.numbered), "1. |\n\n       code"), // the code would be text otherwise
        ("> /|", .details, "> <details>\n> <summary>‹Title›</summary>\n>\n>\n>\n> </details>"), ("/|\n- b", .details, "<details>\n<summary>‹Title›</summary>\n\n\n\n</details>\n\n- b"),
    ]) func putsItInPlaceOfTheSlash(from: String, kind: Insertion.Kind, want: String) {
        let e = editor(from)
        insert(kind, e)
        #expect(marked(e) == want)
    }

    private nonisolated static let above = ["", "above\n", "above\n\n", "# above\n", "- above\n", "- above\n\n", "1. x\n2. above\n", "> above\n", "> [!NOTE]\n> above\n", "| above |\n|---|\n",
        "| x |\n|---|\n| above |\n", "```\nabove\n```\n", "above\n===\n"]

    /// Whatever is around it: typing right away goes into the new block, and the text around it is still what it was.
    /// Works on plain text, without a view, because there are thousands of cases.
    @Test(arguments: above) func fitsInEverywhere(above a: String) {
        let lines = ["/", "- /", "3. /", "- [ ] /", "> /", "> - /", " /"]
        let below = ["", "\n", "\nbelow", "\n\nbelow", "\n- below", "\n> below", "\n# below", "\n| below |\n|---|", "\n```\nbelow\n```", "\n2. below", "\n---\nbelow", "\n\n    below", "\nx\n\n    below"]
        func regex(_ s: String) -> Regex<AnyRegexOutput> { try! Regex(s) }
        let tags = ["above", "below"].map { ($0, regex("<([a-z0-9]+)[^>]*>(<input[^>]*> ?)?\($0)")) }, mixed = regex("zzz\\s*(above|below)|(above|below)\\s*zzz")
        let wanted = Insertion.all.map { insertion in
            let want: String = switch insertion.kind {
            case .format(let f) where f.headingLevel > 0: "<h\(f.headingLevel)[^>]*>zzz"
            case .format(.bulleted), .format(.numbered): "<li[^>]*>(<p>)?zzz"
            case .format(.task): "<li[^>]*>(<p>)?<input[^>]*>(<p>)? ?zzz"
            case .format(.codeBlock): "<pre[^>]*><code[^>]*>zzz"
            case .format(.quote): "<blockquote>(<p>)?zzz"
            case .format: "<blockquote class=\"alert [a-z]*\"><p class=\"alert-title\">[A-Za-z]*</p>(<p>)?zzz"
            case .table: "<th>zzz"
            case .divider: "<hr ?/?>"
            case .image: "<img src=\"[^\"]*zzz"
            case .details: "<summary>zzz</summary>"
            }
            return regex(want)
        }
        var count = 0, wrong: [String] = []
        for l in lines { for b in below {
            let text = a + l + b as NSString, caret = (a + l).utf16.count
            var index = LineIndex()
            index.rebuild(length: text.length) { text.getCharacters($2, range: NSRange(location: $0, length: $1)) }
            let draft = Draft(text, index, selections: [NSRange(location: caret, length: 0)]), offered = draft.insertions().map(\.title)
            // The text around it without the new line. Paragraphs in lists come and go with the empty lines.
            let gone = html(a + (l.hasPrefix(">") ? ">" : "") + "\n" + b)
            // Whether indented text is code depends on the list above it, even when all of this is typed by hand.
            let isAmbiguous = b.contains("    ") && (l != "/" || a.hasPrefix("- ") || a.hasPrefix("1."))
            func tag(_ html: String, _ word: Regex<AnyRegexOutput>) -> String? {
                html.firstMatch(of: word).map { let tag = String($0.output[1].substring ?? ""); return ["p", "li"].contains(tag) ? "text" : tag }
            }
            for (insertion, want) in zip(Insertion.all, wanted) where offered.contains(insertion.title) {
                if insertion.kind == .format(.task), l.hasPrefix(">") { continue } // cmark-gfm knows no task boxes in quotes
                let change = draft.inserting(insertion.kind, from: draft.selections[0].start.offset - 1)!, new = NSMutableString(string: text)
                for edit in change.edits.reversed() { new.replaceCharacters(in: edit.range, with: edit.text) }
                new.replaceCharacters(in: change.selections[0], with: "zzz")
                let page = html(new as String)
                count += 1
                var problems = page.firstMatch(of: want) == nil ? ["not there"] : []
                problems += tags.filter { gone.contains($0.0) && !($0.0 == "below" && isAmbiguous) && tag(page, $0.1) != tag(gone, $0.1) }.map { "\($0.0) changed" }
                if page.firstMatch(of: mixed) != nil { problems.append("mixed up") }
                if !problems.isEmpty { wrong.append("\(insertion.title), \(problems): \((text as String).debugDescription) → \((new as String).debugDescription) → \(page)") }
            }
        } }
        #expect(count > 900)
        #expect(wrong.isEmpty, "\(wrong.count) of \(count):\n\(wrong.prefix(ProcessInfo.processInfo.environment["ALL"] == nil ? 5 : 9_999).joined(separator: "\n"))")
    }

    @Test func findsByAnyWord() {
        func titles(_ q: String) -> [String] { Insertion.matching(q, in: Insertion.all).map(\.title) }
        #expect(titles("").count == 13 && !titles("").contains("Heading 4"))
        #expect(titles("h4") == ["Heading 4"] && titles("head").count == 6 && titles("Heading 2") == ["Heading 2"])
        #expect(titles("ta") == ["Task List", "Table"] && titles("todo") == ["Task List"] && titles("hr") == ["Divider"])
        #expect(titles("call").count == 5 && titles("list").count == 3 && titles("co") == ["Code Block", "Collapsible Section"])
        #expect(titles("usr/bin").isEmpty && titles(" ").isEmpty)
        for i in Insertion.all { #expect(NSImage(systemSymbolName: i.symbol, accessibilityDescription: nil) != nil) }
    }

    // MARK: The menu

    private func key(_ code: UInt16, _ characters: String, _ h: Harness) {
        h.editor.textView.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: h.controller.window!.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
    }
    private func enter(_ h: Harness) { key(36, "\r", h) }
    private func down(_ h: Harness) { key(125, "\u{F701}", h) }
    private func up(_ h: Harness) { key(126, "\u{F700}", h) }
    private func escape(_ h: Harness) { key(53, "\u{1B}", h) }

    @Test func filtersMovesAndInsertsWithTheKeyboard() async throws {
        let h = try await Harness("one\n\n"), view = h.editor.textView, window = h.controller.window!, undo = h.document.undoManager!
        defer { h.close() }
        h.select(5)
        key(44, "/", h)
        let menu = try #require(view.insertMenu)
        #expect(view.isInsertMenuVisible && window.firstResponder === view && menu.items.count == 13 && menu.selected == 0)
        #expect(view.visibleRect.contains(menu.frame) && view.accessibilityChildren()?.contains { $0 as? InsertMenu === menu } == true)
        down(h); down(h)
        #expect(menu.selected == 2 && view.selectedRange().location == 6)
        up(h); up(h); up(h)
        #expect(menu.selected == 12)
        for c in "tab" { h.type(String(c)) }
        #expect(menu.items.map(\.title) == ["Table"] && menu.selected == 0)
        h.type("x")
        #expect(!view.isInsertMenuVisible)
        view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        #expect(view.isInsertMenuVisible)
        try await h.until("undo group") { undo.groupingLevel == 0 }
        enter(h)
        #expect(h.editor.text.hasPrefix("one\n\n| Column 1 |") && !view.isInsertMenuVisible && view.slash == nil)
        #expect(view.selectedRange() == NSRange(location: 7, length: 8))
        try await h.until("undo group") { undo.groupingLevel == 0 }
        undo.undo()
        #expect(h.editor.text == "one\n\n/tab" && !view.isInsertMenuVisible)
        try await h.settle()
    }

    @Test func goesAwayAndLeavesTheTextAlone() async throws {
        let h = try await Harness("one\n\n"), view = h.editor.textView, window = h.controller.window!
        defer { h.close() }
        for leave in [{ self.escape(h) }, { h.select(0) }, { view.moveLeft(nil) }, { window.resignKey() }, { h.editor.update(to: "zero\n\n" + h.editor.text) }, { view.deleteBackward(nil) }, { view.selectAll(nil) }] {
            h.editor.update(to: "one\n\n")
            h.select(5)
            h.type("/")
            #expect(view.isInsertMenuVisible)
            leave()
            #expect(!view.isInsertMenuVisible && view.slash == nil)
        }
        h.editor.update(to: "one\n\n")
        h.select(5)
        h.type("/")
        escape(h)
        for c in "usr" { h.type(String(c)) }
        enter(h)
        #expect(h.editor.text == "one\n\n/usr\n" && !view.isInsertMenuVisible)
        h.type("/")
        for c in "opt/x" { h.type(String(c)) }
        enter(h) // nothing matches, so this is an ordinary Return
        #expect(h.editor.text == "one\n\n/usr\n/opt/x\n" && view.slash == nil)
    }

    @Test func fitsInTheView() async throws {
        let h = try await Harness(String(repeating: "Some words to read.\n\n", count: 60)), view = h.editor.textView, window = h.controller.window!
        defer { h.close() }
        h.select(h.editor.utf16Count)
        view.scrollRangeToVisible(view.selectedRange())
        h.type("/")
        let menu = view.insertMenu!
        #expect(menu.rows == 13 && view.visibleRect.contains(menu.frame)) // above the last line
        let bottom = menu.frame.maxY
        h.type("t")
        #expect(menu.frame.maxY == bottom && menu.items.count < 13)
        view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        window.setContentSize(NSSize(width: 520, height: 260))
        try await h.until("shorter menu") { !view.isInsertMenuVisible || (menu.rows < 13 && view.visibleRect.contains(menu.frame)) }
        escape(h)
        view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        view.scrollRangeToVisible(view.selectedRange())
        h.type("/")
        #expect(menu.rows < 13 && view.visibleRect.contains(menu.frame))
        for _ in 0..<12 { down(h); #expect((menu.top..<menu.top + menu.rows).contains(menu.selected)) }
        down(h)
        #expect(menu.selected == 0 && menu.top == 0)
    }

    @Test func aClickInserts() async throws {
        let h = try await Harness(""), view = h.editor.textView, window = h.controller.window!
        defer { h.close() }
        h.type("/")
        let menu = view.insertMenu!, point = menu.convert(NSPoint(x: 60, y: 5 + 28 * 3.5), to: nil)
        func mouse(_ type: NSEvent.EventType) -> NSEvent { NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
        #expect(window.contentView!.superview!.hitTest(point) === menu)
        menu.mouseDown(with: mouse(.leftMouseDown)) // sent through the window, it would only bring that to the front
        #expect(view.isInsertMenuVisible)
        menu.mouseUp(with: mouse(.leftMouseUp))
        #expect(h.editor.text == "- ")
        #expect(!view.isInsertMenuVisible && window.firstResponder === view)
    }

    @Test func waitsForTheInputMethod() async throws {
        let h = try await Harness(""), view = h.editor.textView
        defer { h.close() }
        h.type("/")
        view.setMarkedText("ta", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!view.isInsertMenuVisible && !view.insertMenuHandles(#selector(NSResponder.insertNewline(_:))))
        view.unmarkText()
        #expect(view.isInsertMenuVisible && view.insertMenu!.items.first?.title == "Task List")
    }

    @Test func followsAPaneThatOnlyGetsShorter() async throws {
        let h = try await Harness("\n" + String(repeating: "Some words to read.\n\n", count: 60)), view = h.editor.textView, window = h.controller.window!
        defer { h.close() }
        h.select(0)
        h.type("/")
        window.setContentSize(NSSize(width: window.contentLayoutRect.width, height: 260))
        try await h.until("shorter menu") { view.insertMenu!.rows < 13 && view.visibleRect.contains(view.insertMenu!.frame) }
    }

    @Test func leavesWithItsLine() async throws {
        let h = try await Harness("\n" + String(repeating: "Some words to read.\n\n", count: 60)), view = h.editor.textView
        defer { h.close() }
        h.select(0)
        h.type("/")
        h.editor.contentView.scroll(to: NSPoint(x: 0, y: 20))
        #expect(view.isInsertMenuVisible)
        h.editor.contentView.scroll(to: NSPoint(x: 0, y: 160))
        #expect(!view.isInsertMenuVisible && view.slash == nil)
    }

    @Test func canBeTurnedOff() {
        defer { SourceTextView.showsInsertMenu = true }
        let e = editor("|"), item = NSMenuItem(title: "", action: #selector(SourceTextView.toggleInsertMenu(_:)), keyEquivalent: "")
        e.textView.toggleInsertMenu(nil)
        #expect(e.textView.validateMenuItem(item) && item.state == .off)
        e.textView.insertText("/", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(e.textView.slash == nil && e.text == "/")
    }
}
