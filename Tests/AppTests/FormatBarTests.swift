import AppKit
import MarkdownCore
import TestCorpus
import Testing
@testable import AppCore
@testable import SourceEditing

@MainActor @Suite(.serialized) struct FormatBarTests {
    /// Mostly prose, a list, and code at the end.
    private static let text = "one two three\n\n" + String(repeating: "Some words to read.\n\n", count: 80) + "- item\n\n```\ncode here\n```\n"

    private func key(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags, _ h: Harness) {
        h.editor.textView.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: h.controller.window!.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
    }
    private func extendSelection(_ h: Harness) { key(124, "\u{F703}", [.shift, .function, .numericPad], h) }

    private func escape(_ h: Harness) { key(53, "\u{1B}", [], h) }
    /// Selects the way the mouse does. A real click would run its own event loop here.
    private func drag(_ location: Int, _ length: Int, _ h: Harness) { h.select(location, length); h.editor.textView.selectionMade() }
    private func pause() async throws { try await Task.sleep(for: .seconds(SourceTextView.barDelay * 2)) }

    init() {
        useOwnSettings()
        SourceTextView.showsBar = true
    }

    @Test func canBeTurnedOff() {
        SourceTextView.defaults.removeObject(forKey: "hidesFormatBar")
        defer { SourceTextView.showsBar = true }
        let view = EditorView().textView
        #expect(SourceTextView.showsBar)
        view.string = "one"
        view.setSelectedRange(NSRange(location: 0, length: 3))
        view.selectionMade()
        #expect(view.isBarDue)
        view.hideBar()
        SourceTextView.showsBar = false
        view.selectionMade()
        #expect(!view.isBarDue)
    }

    @Test func appearsAfterAPauseAndNeverTakesTheKeyboard() async throws {
        let h = try await Harness(Self.text), view = h.editor.textView, window = h.controller.window!
        defer { h.close() }
        #expect(window.firstResponder === view)
        drag(0, 3, h)
        #expect(!view.isBarVisible)
        try await h.until("bar") { view.isBarVisible }
        #expect(window.firstResponder === view)
        #expect(window.childWindows?.isEmpty ?? true)

        escape(h)
        #expect(!view.isBarVisible)
        #expect(view.selectedRange().length == 3)
        drag(0, 3, h)
        escape(h) // during the pause
        #expect(!view.isBarDue)
        try await pause()
        #expect(!view.isBarVisible)

        for hide in [{ h.type("y") }, { window.resignKey() }, { view.selectAll(nil) }] {
            h.select(0, 3)
            view.showBar()
            #expect(view.isBarVisible)
            hide()
            #expect(!view.isBarVisible)
        }
    }

    @Test func keysNeverBringItUp() async throws {
        let h = try await Harness("one two three\n\n- a\n- b\n"), view = h.editor.textView
        defer { h.close() }
        for _ in 0..<3 { // slower than the pause, which is when it used to flicker
            extendSelection(h)
            #expect(!view.isBarDue)
            try await pause()
            #expect(!view.isBarVisible)
        }
        #expect(view.selectedRange() == NSRange(location: 0, length: 3))
        view.showBar()
        extendSelection(h)
        #expect(!view.isBarVisible && !view.isBarDue)
        key(0, "(", [], h) // both of these keep a selection
        #expect(h.editor.text.hasPrefix("(one) two"))
        h.select(19, 4)
        key(48, "\t", [], h)
        try await pause()
        #expect(view.formatBar != nil && !view.isBarVisible)
    }

    /// TextKit corrects its height estimates while scrolling, which must not pull the bar along.
    @Test(arguments: [200, 3_000]) func leavesWithItsSelection(paragraphs: Int) async throws {
        let h = try await Harness(String(repeating: "Some words to read that are long enough to wrap in the pane, and then a good many more, so that they take several rows.\n\n", count: paragraphs))
        let view = h.editor.textView
        defer { h.close() }
        h.select(5, 4)
        view.showBar()
        #expect(view.isBarVisible)
        for step in 1...30 {
            h.editor.contentView.scroll(to: NSPoint(x: 0, y: step * 700))
            h.controller.window!.displayIfNeeded()
            view.setFrameSize(NSSize(width: view.frame.width, height: view.frame.height + 1))
            try await Task.sleep(for: .milliseconds(5))
            #expect(!view.isBarVisible)
        }
        // Without scrolling, when text that another program adds pushes the selection away.
        h.editor.contentView.scroll(to: .zero)
        h.select(5, 4)
        view.showBar()
        h.editor.update(to: String(repeating: "new\n\n", count: 100) + h.editor.text)
        try await h.until("bar gone") { !view.isBarVisible }
    }

    @Test func fitsAPaneThatGetsNarrower() async throws {
        let h = try await Harness("> 1. Leave the campsite as you found it\n"), view = h.editor.textView
        defer { h.close() }
        h.select(5, 5)
        view.showBar()
        let before = view.formatBar!.frame.width
        func split(_ v: NSView) -> NSSplitView? { v as? NSSplitView ?? v.subviews.lazy.compactMap(split).first }
        split(h.controller.window!.contentView!)!.setPosition(260, ofDividerAt: 0)
        try await h.until("narrower bar") { view.formatBar!.frame.width < before }
        #expect(view.isBarVisible && view.visibleRect.contains(view.formatBar!.frame))
    }

    @Test func clicksOnTheBarDoNotReachTheText() async throws {
        let h = try await Harness(Self.text), view = h.editor.textView, window = h.controller.window!
        defer { h.close() }
        h.select(0, 3)
        view.showBar()
        let bar = view.formatBar!, edge = bar.convert(NSPoint(x: 2, y: 16), to: window.contentView!.superview)
        #expect(window.contentView!.superview!.hitTest(edge) === bar)
        #expect(view.accessibilityChildren()?.contains { $0 as? FormatBar === bar } == true)
        #expect(bar.accessibilityChildren()?.count == 4)
        #expect(!bar.acceptsFirstResponder && bar.subviews.allSatisfy { !$0.acceptsFirstResponder })
    }

    @Test func staysAwayWhereItIsNoUse() async throws {
        let h = try await Harness(Self.text), view = h.editor.textView
        defer { h.close() }
        let code = (Self.text as NSString).range(of: "code")
        view.scrollRangeToVisible(code)
        h.select(code.location, 4) // only to take the fences away
        view.showBar()
        #expect(view.isBarVisible)
        let buttons = view.formatBar!.subviews.compactMap { $0 as? NSSegmentedControl }
        #expect(buttons.flatMap { b in (0..<b.segmentCount).map(b.isEnabled(forSegment:)) }.count { $0 } == 1 && buttons[2].isEnabled(forSegment: 1) && buttons[2].isSelected(forSegment: 1))
        h.select(14, 1) // an empty line
        view.showBar()
        #expect(!view.isBarVisible)
        h.select(0, 3)
        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        view.showBar()
        #expect(!view.isBarVisible)
        view.unmarkText()
    }

    @Test func staysInViewAndMovesWithTheText() async throws {
        let h = try await Harness(Self.text), view = h.editor.textView
        defer { h.close() }
        func bar(_ location: Int, _ length: Int) -> NSRect { h.select(location, length); view.showBar(); return view.formatBar!.frame }
        func row(_ location: Int) -> NSRect { // in the text view
            view.convert(view.window!.convertFromScreen(view.firstRect(forCharacterRange: NSRange(location: location, length: 1), actualRange: nil)), from: nil)
        }
        #expect(bar(4, 3).minY >= row(4).maxY) // no room above the first line
        let middle = 15 + 21 * 8
        #expect(bar(middle, 4).maxY <= row(middle).minY)
        let origin = view.formatBar!.convert(NSPoint.zero, to: nil)
        h.editor.contentView.scroll(to: NSPoint(x: 0, y: 40))
        #expect(view.isBarVisible)
        #expect(view.formatBar!.convert(NSPoint.zero, to: nil).y == origin.y + 40)
        #expect(view.visibleRect.contains(bar(0, 15 + 21 * 70))) // both ends out of view
        h.controller.window!.setContentSize(NSSize(width: 520, height: 400))
        #expect(view.visibleRect.contains(bar(middle + 15, 4))) // at the right edge of a narrow pane
    }

    @Test func buttonsFormatInOneStepAndTheBarStays() async throws {
        let h = try await Harness("one two\n"), view = h.editor.textView, undo = h.document.undoManager!
        defer { h.close() }
        h.select(4, 3)
        view.showBar()
        let bar = view.formatBar!
        let inline = bar.subviews.compactMap { $0 as? NSSegmentedControl }.first!, blocks = bar.subviews.compactMap { $0 as? NSPopUpButton }.first!
        let lists = bar.subviews.compactMap { $0 as? NSSegmentedControl }[1], others = bar.subviews.compactMap { $0 as? NSSegmentedControl }[2]
        func press(_ segment: Int, _ inline: NSSegmentedControl) { inline.selectedSegment = segment; inline.sendAction(inline.action, to: inline.target) }
        func turn(_ title: String) { blocks.menu!.performActionForItem(at: blocks.indexOfItem(withTitle: title)) }
        func nextEvent() async throws { try await h.until("undo group") { undo.groupingLevel == 0 } }

        press(0, inline)
        #expect(h.editor.text == "one **two**\n")
        #expect(view.isBarVisible && inline.isSelected(forSegment: 0) && !inline.isSelected(forSegment: 1))
        #expect(blocks.title == "Text")
        try await nextEvent()
        turn("Heading 2")
        #expect(h.editor.text == "## one **two**\n")
        #expect(blocks.title == "H2")
        try await nextEvent()
        press(2, lists)
        #expect(h.editor.text == "- [ ] one **two**\n")
        #expect(blocks.title == "Text" && lists.isSelected(forSegment: 2) && view.isBarVisible)
        #expect(h.controller.window!.firstResponder === view)
        for want in ["## one **two**\n", "one **two**\n", "one two\n"] {
            try await nextEvent()
            undo.undo()
            #expect(h.editor.text == want)
        }
        #expect(!undo.canUndo && !view.isBarVisible)

        // Pressing a lit button takes the format off again.
        h.select(4, 3)
        view.showBar()
        for (control, segment, want) in [(lists, 0, "- one two\n"), (others, 0, "> one two\n"), (others, 1, "```\none two\n```\n")] {
            press(segment, control)
            #expect(h.editor.text == want && control.isSelected(forSegment: segment) && view.isBarVisible)
            press(segment, control)
            #expect(h.editor.text == "one two\n" && !control.isSelected(forSegment: segment) && view.isBarVisible)
        }
        for name in ["Tip", "Caution"] { bar.callouts.performActionForItem(at: bar.callouts.indexOfItem(withTitle: name)) }
        #expect(h.editor.text == "> [!CAUTION]\n> one two\n" && others.isSelected(forSegment: 2) && !others.isSelected(forSegment: 0))
        press(0, others)
        #expect(h.editor.text == "> one two\n")
        press(0, others)
        turn("Heading 6")
        #expect(h.editor.text == "###### one two\n" && blocks.title == "H6")
        turn("Text")

        h.select(4, 3)
        view.showBar()
        press(4, inline) // a link leaves the caret where the address goes
        #expect(h.editor.text == "one [two]()\n" && !view.isBarVisible)
    }

    @Test(arguments: [
        ("a", Format.heading1, "# a"), ("# a", .heading1, "# a"), ("# a", .heading3, "### a"), ("## a", .body, "a"), ("#### a", .body, "a"),
        ("# a", .bulleted, "- a"), ("- [x] a", .heading2, "## a"), ("1. a\n2. b", .body, "a\n\nb"), ("- a", .task, "- [ ] a"), ("- a", .numbered, "1. a"),
        ("> - a", .heading1, "> # a"), ("> # a", .task, "> - [ ] a"), ("> a", .body, "> a"), ("# a", .quote, "> # a"), ("> a", .quote, "a"),
        ("# a\n- b\nc", .bulleted, "- a\n- b\n- c"), ("# a\n- b", .heading1, "# a\n# b"), ("- # a", .heading1, "# a"),
        ("# 1. a", .numbered, "1. a"), ("- a\n  more", .heading1, "# a\nmore"), ("> - a\n> - b", .body, "> a\n>\n> b"),
    ]) func turnsOneKindOfBlockIntoAnother(from: String, to: Format, want: String) {
        let e = EditorView()
        e.load(from)
        e.textView.setSelectedRange(NSRange(location: 0, length: from.utf16.count))
        e.textView.turn(into: to)
        #expect(e.text == want)
    }

    @Test(arguments: [
        ("- ‹a›\n    - b", Format.heading1, "# a\n- b"), ("- ‹a›\n    - b", .body, "a\n- b"), ("- a\n  - ‹b›\n    - c", .heading2, "- a\n  ## b\n  - c"),
        ("‹- a\n    - b\n        - c›", .heading1, "# a\n# b\n# c"), ("- ‹a›\n\n      code", .body, "a\n\n    code"),
        ("- a\n- ‹b›\n- c", .body, "- a\n\nb\n- c"), ("1. a\n2. ‹b›\n3. c", .body, "1. a\n\nb\n\n3. c"), ("# ‹a›\nb", .body, "a\n\nb"),
        ("# ‹a›\nb", .bulleted, "- a\n\nb"), ("# ‹a›\n---", .body, "a\n\n---"), ("a\n‹b›\nc", .heading1, "a\n# b\nc"),
        // Tables, HTML and underlined headings stay as they are.
        ("| a | b |\n|---|---|\n| ‹c› | d |", .heading1, nil), ("| ‹a› | b |\n|---|---|\n", .bulleted, nil), ("<div>\n‹hello›\n</div>", .heading1, nil),
        ("‹Title›\n===", .heading2, nil), ("‹Two›\nlines\n---", .quote, nil), ("Two\n‹---\n\na›", .quote, nil),
        ("| a |\n|---|\n\n‹b›", .heading1, "| a |\n|---|\n\n# b"), ("‹a›\n\n---", .heading1, "# a\n\n---"), ("Title\n===\n‹a›", .heading2, "Title\n===\n## a"),
        ("# ‹a›\nTwo\n===", .heading2, "## a\nTwo\n==="),
        ("a\n‹b›\nc", .quote, "a\n> b\n\nc"), ("a\n‹> b›", .quote, "a\n\nb"),
        // Code blocks in quotes and list items.
        ("‹> a\n> ```\n> b\n> ```\n> c›", .heading1, "> # a\n> ```\n> b\n> ```\n> # c"),
        ("‹- a\n  ```\n  - b\n  ```\n- c›", .numbered, "1. a\n   ```\n   - b\n   ```\n2. c"),
        // A table right below, which would become part of the text.
        ("‹a›\n| b | c |\n|---|---|", .bulleted, "- a\n\n| b | c |\n|---|---|"),
        ("‹a›\n| b | c |\n|---|---|", .quote, "> a\n\n| b | c |\n|---|---|"),
        ("‹a›\n| b | c |\n|---|---|", .heading1, "# a\n| b | c |\n|---|---|"),
        ("> ‹a›\n> | b | c |\n> |---|---|", .task, "> - [ ] a\n>\n> | b | c |\n> |---|---|"),
        ("‹a›\n| b | c |\n|---|", .bulleted, "- a\n| b | c |\n|---|"), // not a table ("- ‹a›\n- b\n---", .heading1, "# a\n- b\n---"),
    ] as [(String, Format, String?)]) func turningLeavesTheRestAlone(marked: String, to: Format, want: String?) {
        let e = EditorView(), text = load(marked, e)
        e.textView.turn(into: to)
        #expect(e.text == want ?? text)
    }

    /// The menu's commands and the bar's buttons, on selections that reach into code.
    @Test(arguments: [
        ("‹> a\n> ```\n> b\n> ```\n> c›", Format.bold, "> **a**\n> ```\n> b\n> ```\n> **c**"),
        ("‹a\n\n    b\n\nc›", .italic, "*a*\n\n    b\n\n*c*"),
        ("> ```\n> ‹b›\n> ```", .bold, nil), ("> ```\n> ‹b›\n> ```", .heading1, nil), ("> ```\n> ‹b›\n> ```", .quote, nil),
        ("‹a\n```\nb›\nc\n```\nd", .quote, "> a\n> ```\n> b\n> c\n> ```\nd"),
        ("‹a›\n| b | c |\n|:--|--:|", .numbered, "1. a\n\n| b | c |\n|:--|--:|"), ("- ‹a›\n\n  | b |\n  |---|", .task, "- [ ] a\n\n  | b |\n  |---|"),
        // Every table cell gets its own marks.
        ("‹| a b | c |›\n|---|---|\n| d | e |", .bold, "| **a b** | **c** |\n|---|---|\n| d | e |"),
        ("‹| a | b |\n|---|---|\n| c |  |›\n\nd", .italic, "| *a* | *b* |\n|---|---|\n| *c* |  |\n\nd"),
        ("| a | b |\n|---|---|\n| ‹**c** | **d**› |", .bold, "| a | b |\n|---|---|\n| c | d |"),
        ("a | b\n--- | ---\nc‹c | d›d", .code, "a | b\n--- | ---\nc`c` | `d`d"),
        ("‹| a |›\n|---|", .heading1, nil), ("--‹›-", .bold, nil), ("> ‹›```\n> a\n> ```", .italic, nil), ("> ```\n> a‹›\n> ```", .link, nil), ("> ‹a\n> ```›\n> b\n> ```\nc", .quote, "a\n```\nb\n```\nc"), ("‹| a |\n|---|›", .bulleted, nil),
        // Lines that are not text.
        ("‹a\n\n---\n\nb›", .bold, "**a**\n\n---\n\n**b**"), ("‹a\n\n---\n\nb›", .heading2, "## a\n\n---\n\n## b"), ("‹a\n\n* * *\n\nb›", .bulleted, "- a\n\n* * *\n\n- b"),
        ("‹a\n===\n\nb›", .bold, "**a**\n===\n\n**b**"), ("‹a\n-\nb›", .italic, "*a*\n-\n*b*"),
        ("‹[a].\n\n[a]: https://b.c \"d\"›", .bold, "**[a].**\n\n[a]: https://b.c \"d\""), ("‹[a].\n\n[a]: https://b.c›", .bulleted, "- [a].\n\n[a]: https://b.c"),
        ("‹[a]: some more text›", .bold, "**[a]: some more text**"), ("[^1]: ‹note›", .bold, "[^1]: **note**"),
        ("<div>\n‹a›\n</div>", .bold, nil), ("‹<b>a</b> b›", .italic, "*<b>a</b> b*"), ("<!-- a -->\n‹b›", .bold, "<!-- a -->\n**b**"),
        // Code below a new item stays code.
        ("‹a›\n\n    b\n\n      c\nd", .bulleted, "- a\n\n      b\n\n        c\nd"), ("‹a\n\n    b›", .numbered, "1. a\n\n       b"),
        // Quotes take whole items, and only what was selected of a paragraph.
        ("- ‹a›\n    - b\n- c", .quote, "> - a\n>     - b\n- c"), ("> - ‹a›\n>     - b\n- c", .quote, "- a\n    - b\n- c"),
    ] as [(String, Format, String?)]) func commandsLeaveCodeAndTablesAlone(marked: String, format: Format, want: String?) {
        let e = EditorView(), text = load(marked, e)
        e.textView.apply(format)
        #expect(e.text == want ?? text)
    }

    @Test(arguments: [
        ("‹a›", "```\na\n```"), ("x\n‹a\n\nb›\ny", "x\n```\na\n\nb\n```\ny"), ("‹\na\n›\n", "\n```\na\n```\n\n"), ("a‹›", "```\na\n```"), ("‹›", "```\n\n```"),
        ("> ‹a›\n> b", "> ```\n> a\n> ```\n> b"), ("‹> a\nb›", "```\n> a\nb\n```"), (">‹a›", ">```\n>a\n>```"),
        ("- a\n\n  ‹b›\n- c", "- a\n\n  ```\n  b\n  ```\n- c"), ("- a\n  - ‹b›\n- c", "- a\n  ```\n  - b\n  ```\n- c"), ("- a\n- ‹b›\n- c", "- a\n```\n- b\n```\n- c"),
        ("1. a\n\n        ‹b›", "1. a\n\n   ```\n        b\n   ```"), ("    ‹a›", "```\n    a\n```"),
        ("‹| a |›\n|---|\n| b |\n\nc", "```\n| a |\n|---|\n| b |\n```\n\nc"), ("| a |\n|---|\n| ‹b› |", "```\n| a |\n|---|\n| b |\n```"),
        ("‹Two›\nlines\n===\nb", "```\nTwo\nlines\n===\n```\nb"), ("<div>\n‹a›\n</div>\n\nb", "```\n<div>\na\n</div>\n```\n\nb"),
        ("‹a\n```\nb›\nc\n```\nd", "````\na\n```\nb\nc\n```\n````\nd"), ("‹a ```` b›", "`````\na ```` b\n`````"),
    ]) func codeBlocksGoAroundWholeLinesAndComeOffAgain(marked: String, want: String) {
        for isTurn in [false, true] where !isTurn || !marked.contains("‹›") {
            let e = EditorView(), text = load(marked, e)
            func press() { if isTurn { e.textView.turn(into: .codeBlock) } else { e.textView.apply(.codeBlock) } }
            press()
            #expect(e.text == want)
            press()
            #expect(e.text == text)
        }
    }

    @Test(arguments: [
        ("~~~swift\n‹a›\n~~~\nb", "a\nb"), ("```\n‹a›", "a"), ("‹```\na\n```›", "a"), ("- ```\n  ‹a›\n    b\n  ```\n- c", "- a\n    b\n- c"),
        ("> - ```\n>   ‹a›\n>   ```", "> - a"), ("```\n‹a›\n```\n---", "a\n\n---"), ("```\n‹a›\n```\n> ---", "a\n> ---"),
        ("```\n---\n‹x: 1›\n---\n```", "\n---\nx: 1\n---"), ("```\n---\n\n‹x›\n---\n```", "---\n\nx\n---"), ("---\nt: ‹x›\n---\na", nil),
        ("```\n‹a›\n```\n\n```\nb\n```", "a\n\n```\nb\n```"),
    ] as [(String, String?)]) func fencesOfAnyKindComeOff(marked: String, want: String?) {
        let e = EditorView(), text = load(marked, e)
        e.textView.apply(.codeBlock)
        #expect(e.text == want ?? text)
    }

    @Test(arguments: [
        ("‹a›", Format.note, "> [!NOTE]\n> a"), ("‹a\n\n- b›", .tip, "> [!TIP]\n> a\n>\n> - b"), ("> ‹a›\n> b", .warning, "> [!WARNING]\n> a\n> b"),
        ("> [!NOTE]\n> ‹a›\n> b", .caution, "> [!CAUTION]\n> a\n> b"), ("> [!NOTE]\n> ‹a›\n> b", .note, "a\nb"), ("> [!note]  \n>\n> ‹a›\n\nb", .note, "a\n\nb"),
        ("> [!NOTE]\n> ‹a›", .quote, "> a"), ("> [!NOTE]\n> ‹a›", .heading1, "> [!NOTE]\n> # a"), ("‹> [!NOTE]\n> a\n> b›", .bulleted, "> [!NOTE]\n> - a\n> - b"),
        ("‹> [!NOTE]\n> a›", .bold, "> [!NOTE]\n> **a**"), ("‹a›\nb", .note, "> [!NOTE]\n> a\n\nb"), ("a\n‹b›", .note, "a\n> [!NOTE]\n> b"),
        ("> a\n\n‹b›\n\n> c", .note, "> a\n\n> [!NOTE]\n> b\n\n> c"), ("‹a›\n> b", .note, "> [!NOTE]\n> a\n\n> b"), ("> # x\n‹a›", .note, "> # x\n\n> [!NOTE]\n> a"),
        ("‹2. a›", .note, "> [!NOTE]\n>\n> 2. a"), ("- ‹a›\n  - b\n- c", .tip, "> [!TIP]\n> - a\n>   - b\n- c"), ("> a\n> > ‹b›", .note, "> [!NOTE]\n> a\n> > b"),
        // Deep items come out of their list.
        ("- a\n  - b\n    - ‹c›\n      - d", .note, "- a\n  - b\n> [!NOTE]\n> - c\n>   - d"), ("- a\n    - ‹b›", .quote, "- a\n> - b"), ("- a\n  - b\n\n    ‹c›", .tip, "- a\n  - b\n\n> [!TIP]\n> c"),
        ("- a\n  > ‹b›", .note, "- a\n  > b"), ("- a\n  > [!NOTE]\n  > ‹b›", .quote, "- a\n  > [!NOTE]\n\n  b"),
        ("‹> [!NOTE]\n›> a", .tip, "> [!TIP]\n> a"), ("‹> [!NOTE]›\n> a", .note, "a"), ("‹> [!NOTE]\n> a\n\n> b›", .quote, "> a\n\n> b"),
        ("- # ‹a›\n- b", .bulleted, "# a\n- b"), ("- [ ] ‹a›", .task, "a"),
        ("| ‹a› |\n|---|", .note, "| a |\n|---|"), ("‹Title›\n===", .note, "Title\n==="),
    ]) func callouts(marked: String, format: Format, want: String) {
        let e = EditorView()
        _ = load(marked, e)
        if format == .bold { e.textView.apply(format) } else { e.textView.turn(into: format) }
        #expect(e.text == want)
    }

    @Test(arguments: [
        ("‹a›", "all"), ("```\n‹a\n```\n\nb›", "inline lists code"), ("‹---\nt: x\n---\n\na›", "inline lists"), ("| ‹a› |\n|---|", "inline code"), ("- a\n  > ‹b›", "inline lists quote code"),
        ("```\n‹a›\n```", "code"), ("‹> [!NOTE]›\n> a", "quote code callouts"),
    ]) func offersOnlyWhatWorks(marked: String, want: String) {
        let e = EditorView(), text = load(marked, e)
        let available = Draft(text as NSString, e.index, selections: [e.textView.selectedRange()]).activeFormats()!.available
        let groups: [(String, Format)] = [("inline", .bold), ("lists", .bulleted), ("quote", .quote), ("code", .codeBlock), ("callouts", .note)]
        #expect(groups.filter { available.contains($0.1) }.map(\.0).joined(separator: " ") == (want == "all" ? "inline lists quote code callouts" : want))
    }

    @Test func fencesOfLongQuotedBlocksComeOff() {
        let e = EditorView(), quoted = "> a\n" + String(repeating: "> b\n", count: 1_200) + "> c"
        e.load(quoted + "\n\n# After")
        e.textView.setSelectedRange(NSRange(location: 0, length: quoted.utf16.count))
        e.textView.turn(into: .codeBlock)
        e.textView.setSelectedRange(NSRange(location: 8, length: 1))
        e.textView.turn(into: .codeBlock)
        #expect(e.text == quoted + "\n\n# After")
    }

    /// Against the preview: code shows exactly what was selected, callouts look like callouts, and nothing else changes.
    @Test func codeBlocksAndCalloutsInRandomDocuments() async {
        let parts = ["W one\nW two", "- W\n  - W\n- W", "1. W\n2. W", "7. W", "> W\n> W", "> - W\n>   - W", "> [!NOTE]\n> W", "- [ ] W", "# W", "W\n===", "---", "```\nW\n```", "[^1]: W",
                     "    W", "- W\n\n  ```\n  W\n  ```", "> ```\n> W\n> ```", "| W | W |\n|---|:-:|\n| W | W |", "<div>\nW\n</div>", "- W\n\n  W", "1. W\n\n       W", "- "]
        var r = Corpus.Random(seed: UInt64(ProcessInfo.processInfo.environment["SEED"] ?? "") ?? 21), changed = 0, called = 0
        func html(_ text: String) -> String { TextSnapshot(copying: text as NSString).withUTF8(GFMDialect().render).blocks.map(\.html).joined().replacing(#/ id="[^"]*"/#, with: "") }
        func inCode(_ html: String) -> Set<String> { Set(html.matches(of: #/(?s)<pre.*?</pre>/#).flatMap { $0.output.matches(of: #/w\d+x/#).map { String($0.output) } }) }
        func words(_ s: String) -> [String] { s.matches(of: #/w\d+x/#).map { String($0.output) } }
        for _ in 0..<3_000 {
            await Task.yield()
            var n = 0
            var text = (0..<Int.random(in: 1...4, using: &r)).map { _ in parts.randomElement(using: &r)! }.joined(separator: "\n\n")
            if !text.contains("<div>"), Int.random(in: 0..<3, using: &r) == 0 { text = text.replacing("\n\n", with: "\n") }
            while let at = text.range(of: "W") { n += 1; text.replaceSubrange(at, with: "w\(n)x") }
            let length = text.utf16.count, a = Int.random(in: 0..<length, using: &r), b = Int.random(in: 0..<length, using: &r)
            guard a != b else { continue }
            let e = EditorView()
            e.load(text)
            e.textView.setSelectedRange(NSRange(location: min(a, b), length: abs(a - b)))
            let selection = e.textView.selectedRange(), selected = Set(words((text as NSString).substring(with: (text as NSString).lineRange(for: selection))))
            let old = html(text), wasCode = inCode(old)
            func note(_ what: String, _ now: String) -> Comment { "\(what) \(selection):\n\(text)\n->\n\(now)" }

            e.textView.apply(.codeBlock)
            let coded = e.text
            if coded != text, coded.utf16.count > length {
                changed += 1
                let new = html(coded), code = inCode(new)
                #expect(selected.isSubset(of: code), note("not all code", coded))
                #expect(wasCode.subtracting(code).isEmpty, note("code lost", coded))
                #expect(words(new).sorted() == words(old).sorted() || text.contains("[^1]"), note("words lost", coded))
                e.textView.apply(.codeBlock)
                #expect(e.text == text, note("not undone, \(coded)", e.text))
            }

            e.load(text)
            e.textView.setSelectedRange(selection)
            guard !text.contains("[!NOTE]") else { continue }
            e.textView.turn(into: .warning)
            guard e.text != text else { continue }
            called += 1
            let new = html(e.text), callouts = new.components(separatedBy: "class=\"alert warning\"").count - 1
            let kept = words(new).sorted() == words(old).sorted() || text.contains("[^1]")
            // Known: text indented by 4 that only continues a paragraph or footnote becomes code, as with Quote.
            let sameCode = text.contains(#/\n +w/#) ? inCode(new).isSuperset(of: wasCode) : inCode(new) == wasCode
            #expect(callouts >= 1 && !new.contains("[!") && kept && sameCode, note("callout", e.text))
        }
        #expect(changed > 1_000 && called > 500)
    }

    /// What the user did not select keeps its kind, and marks never show up as text.
    @Test func formattingRandomDocumentsBreaksNothing() async {
        let parts = ["W one W two", "W one\nW two", "- W\n  - W\n- W", "1. W\n2. W", "> W\n> W", "> - W\n>   - W", "- [ ] W\n- [x] W", "# W", "W\n===", "---", "```\nC\n```",
                     "    C", "- W\n\n  ```\n  C\n  ```", "> ```\n> C\n> ```", "| W | W |\n|---|:-:|\n| W | W |", "W\n| W | W |\n|---|---|\n| W |", "<div>\nW\n</div>", "[W]: https://a.b"]
        var r = Corpus.Random(seed: 5), changed = 0
        /// Each word with the tags around it that a command must not change where it is not selected.
        func kinds(_ text: String) -> [String: String] {
            let html = TextSnapshot(copying: text as NSString).withUTF8(GFMDialect().render).blocks.map(\.html).joined().replacing(#/<\/?(strong|em|del|code)( [^>]*)?>/#, with: "")
            var open: [String] = [], found: [String: String] = [:]
            for m in html.matches(of: #/<(/?)(\w+)[^>]*>|([wc]\d+x)|(\*\*|~~|`|&gt;)/#) {
                if let tag = m.output.2.map(String.init) {
                    if ["br", "hr", "input", "img"].contains(tag) { if tag == "hr" { found["rules", default: ""] += "|" } }
                    else if m.output.1 == "/" { if let i = open.lastIndex(of: tag) { open.removeSubrange(i...) } }
                    else { open.append(tag) }
                } else if let word = m.output.3 {
                    found[String(word)] = open.filter { ["h1", "h2", "td", "th", "pre"].contains($0) }.joined(separator: " ")
                } else { found["shown marks", default: ""] += String(m.output.0) }
            }
            return found
        }
        for _ in 0..<4_000 {
            await Task.yield()
            var n = 0
            var text = (0..<Int.random(in: 1...4, using: &r)).map { _ in parts.randomElement(using: &r)! }.joined(separator: "\n\n")
            for c in ["W", "C"] { while let at = text.range(of: c) { n += 1; text.replaceSubrange(at, with: "\(c.lowercased())\(n)x") } }
            let length = text.utf16.count, a = Int.random(in: 0..<length, using: &r), b = Int.random(in: 0..<length, using: &r)
            let format = Format.allCases.filter { $0 != .link && $0.rawValue < Format.codeBlock.rawValue }.randomElement(using: &r)!, isTurn = format.rawValue > Format.link.rawValue
            guard a != b else { continue } // an empty pair to type in does show
            let e = EditorView()
            e.load(text)
            e.textView.setSelectedRange(NSRange(location: min(a, b), length: abs(a - b)))
            let selected = (text as NSString).substring(with: (text as NSString).lineRange(for: e.textView.selectedRange()))
            if isTurn { e.textView.turn(into: format) } else { e.textView.apply(format) }
            guard e.text != text else { continue }
            changed += 1
            let old = kinds(text), new = kinds(e.text)
            let lost = old.filter { word, kind in
                if word == "shown marks" || word == "rules" { return new[word] != kind }
                if word.hasPrefix("c") { return kind.contains("pre") && new[word]?.contains("pre") != true }
                if kind.contains("td") || kind.contains("th") { return new[word]?.hasSuffix(kind.suffix(2)) != true }
                return new[word] == nil || (!isTurn && new[word] != kind) || (!selected.contains(word) && kind.hasPrefix("h") && new[word]?.contains(kind) != true)
            }
            #expect(lost.isEmpty && new["shown marks"] == old["shown marks"], "\(format) on \(e.textView.selectedRange()) of \(selected.debugDescription):\n\(text)\n->\n\(e.text)\n\(lost) \(new)")
        }
        #expect(changed > 1_500)
    }

    /// Formatting that goes on over line breaks, and what the same command makes of it when it is used again.
    @Test(arguments: [
        ("**one\n‹two›**", Format.bold, "**one**\n‹two›", "**one**\n**‹two›**"), ("**‹one\ntwo›**", .bold, "‹one\ntwo›", "**‹one**\n**two›**"),
        ("**one\nt‹w›o\nthree**", .bold, "**one\nt**‹w›**o\nthree**", "**one\ntwo\nthree**"), ("**a b‹\nc› d**", .bold, "**a b**‹\nc› **d**", "**a b**‹\n**c› d**"),
        ("**a|\nb**", .bold, "a|\n**b**", "**a**|\n**b**"), ("~~a\n|b\nc~~", .strikethrough, "~~a~~\n|b\n~~c~~", "~~a~~\n~~|b~~\n~~c~~"), ("*a\nb|* c", .italic, "*a\nb*| c", nil),
        // Plain text gets marks on each line.
        ("‹one\ntwo›", .bold, "**‹one**\n**two›**", "‹one\ntwo›"), ("‹one  \ntwo\\\nthree›", .italic, "*‹one*  \n*two*\\\n*three›*", "‹one  \ntwo\\\nthree›"),
        // More of the same, and other formatting that is in the way.
        ("**a\nb** ‹c›", .bold, "**a\nb ‹c›**", nil), ("‹a **b\nc** d›", .bold, "**‹a b\nc d›**", "‹a b\nc d›"), ("‹a *b\nc* d›", .bold, "**‹a *b\nc* d›**", "‹a *b\nc* d›"),
        ("*a\n‹b* c›", .bold, "**‹*a\nb* c›**", "‹*a\nb* c›"), ("*a\n‹b›\nc*", .bold, "*a\n**‹b›**\nc*", "*a\n‹b›\nc*"), ("***a\n‹b›***", .italic, "‹**a\nb**›", nil),
        // Quotes, list items, and text that goes on without their marks.
        ("> **a\n> ‹b›**", .bold, "> **a**\n> ‹b›", "> **a**\n> **‹b›**"), ("- **a\n  ‹b›**\n- c", .bold, "- **a**\n  ‹b›\n- c", nil), ("> **a\n‹b›**", .bold, "> **a**\n‹b›", nil),
        ("1. x\n\n   *a\n   ‹b›*", .italic, "1. x\n\n   *a*\n   ‹b›", nil), ("- > **a\n  > ‹b›**", .bold, "- > **a**\n  > ‹b›", nil), ("- [ ] **a\n‹b›**", .bold, "- [ ] **a**\n‹b›", nil),
        ("a\n**b\n2. ‹c›**", .bold, "a\n**b\n2.** ‹c›", nil), ("**a\nb ‹c›**\n===", .bold, "**a\nb** ‹c›\n===", nil),
        ("- ‹a\n  ===\n  c›", .bold, "- **‹a**\n  ===\n  **c›**", "- ‹a\n  ===\n  c›"), ("> - ‹a\n>   --›", .italic, "> - *‹a*\n>   --›", "> - ‹a\n>   --›"),
        // Never from one paragraph, item, heading or cell to the next.
        ("**a\n\n‹b›**", .bold, "**a\n\n**‹b›****", nil), ("- **a\n- ‹b›** c", .italic, "- **a\n- *‹b›*** c", nil), ("‹a\nb\n\n# c\nd›", .bold, "**‹a**\n**b**\n\n# **c**\n**d›**", "‹a\nb\n\n# c\nd›"),
        ("| **a | ‹b›** |\n|---|---|", .italic, "| **a | *‹b›*** |\n|---|---|", nil),
        ("‹**a\nb**\n\n- **c\n  d**›", .bold, "‹a\nb\n\n- c\n  d›", nil),
        // Code, links and tags
        ("`a\nb ‹c›`", .code, "`a\nb` ‹c›", nil), ("`a\n‹b›`", .bold, "**‹`a\nb`›**", "‹`a\nb`›"), ("‹a\nb›", .code, "`‹a`\n`b›`", "‹a\nb›"), ("a\n`\n‹b›\n`", .code, "a\n‹b›", nil), ("- `\n  ‹b›`", .code, "- `\n  ‹b›`", nil),
        ("[a\n‹b›](u)", .link, "‹a\nb›", nil), ("[‹a›](u\n\"t\") b", .link, "‹a›\n b", nil), ("[a\n‹b›](u)", .bold, "[a\n**‹b›**](u)", "[a\n‹b›](u)"), ("‹[a\nb](u)›", .bold, "**‹[a\nb](u)›**", "‹[a\nb](u)›"),
        ("‹a\nb›", .link, "[‹a]()\n[b›]()", nil), ("a\n\\![‹b›](u)", .link, "a\n\\!‹b›", nil), ("a\n<b title=\"*\">‹b* c›", .italic, "a\n<b title=\"*\">_‹b* c›_", nil), ("a[^1]\n‹b›[^1]", .bold, "a[^1]\n**‹b›**[^1]", "a[^1]\n‹b›[^1]"),
        // Not where a line would become something else
        ("`a\n``\nb` ‹c›", .code, "`a\n``\nb` ‹c›", nil), ("a\n`‹---›`", .code, "a\n`‹---›`", nil), ("a\n**‹===›**", .bold, "a\n**‹===›**", nil),
    ] as [(String, Format, String, String?)]) func formattingGoesOnOverLineBreaks(marked: String, format: Format, want: String, again: String?) {
        func check(_ e: EditorView, _ want: String) {
            let isCaret = e.textView.selectedRange().length == 0, bare = want.replacing(isCaret ? #/[|]/# : #/[‹›]/#, with: "")
            #expect(e.text == bare)
            let shown = NSMutableString(string: e.text), s = e.textView.selectedRange()
            if isCaret { shown.insert("|", at: s.location) } else { shown.insert("›", at: s.upperBound); shown.insert("‹", at: s.location) }
            #expect(!want.contains(isCaret ? "|" : "‹") || shown as String == want, "\(shown)")
        }
        let e = EditorView()
        if marked.contains("‹") { _ = load(marked, e) } else {
            e.load(marked.replacing("|", with: ""))
            e.textView.setSelectedRange(NSRange(location: (marked as NSString).range(of: "|").location, length: 0))
        }
        e.textView.apply(format)
        check(e, want)
        guard let again else { return }
        e.textView.apply(format)
        check(e, again)
    }

    /// Nobody can tell which marks belong together without the rest of the paragraph.
    @Test func paragraphsTooLongToReadStayAsTheyAre() {
        for (lines, isRead) in [(Draft.paragraphLimit - 5, true), (Draft.paragraphLimit * 3, false)] {
            let text = "**one\n" + String(repeating: "two three\n", count: lines) + "four** five\n\nsix", e = EditorView()
            e.load(text)
            for place in [text.utf16.count - 15, 5 + lines / 2 * 10 + 1] {
                e.textView.setSelectedRange(NSRange(location: place, length: 3))
                let now = Draft(text as NSString, e.index, selections: [e.textView.selectedRange()]).activeFormats()!
                #expect(now.available.contains(.bold) == isRead && now.formats.contains(.bold) == isRead && now.available.contains(.heading1))
                e.textView.apply(.bold)
                #expect((e.text != text) == isRead)
                e.load(text)
            }
            e.textView.setSelectedRange(NSRange(location: text.utf16.count - 3, length: 3)) // the next paragraph
            e.textView.apply(.bold)
            #expect(e.text == text.replacing("six", with: "**six**"))
        }
        let list = String(repeating: "- one\n  two\n", count: 3_000), e = EditorView()
        e.load(list)
        e.textView.setSelectedRange(NSRange(location: 6 * 5_000 + 2, length: 3))
        #expect(Draft(list as NSString, e.index, selections: [e.textView.selectedRange()]).activeFormats()!.available.contains(.bold))
    }

    @Test func severalSelectionsInOneParagraph() {
        let e = EditorView(), text = "**one two\nthree four\nfive six** seven", all = ["two", "four", "five"].map { NSValue(range: (text as NSString).range(of: $0)) }
        e.load(text)
        e.textView.setSelectedRanges(all, affinity: .downstream, stillSelecting: false)
        e.textView.apply(.bold)
        #expect(e.text == "**one** two\n**three** four\nfive **six** seven")
        #expect(e.textView.selectedRanges.map { (e.text as NSString).substring(with: $0.rangeValue) } == ["two", "four", "five"])
        e.textView.apply(.bold)
        #expect(e.text == "**one two**\n**three four**\n**five six** seven")
    }

    /// Formatting that goes on over line breaks, in every kind of block, against the preview: only what is selected changes, and
    /// the same command again takes the change back.
    @Test func formattingAcrossLinesChangesOnlyWhatIsSelected() async {
        /// What comes before the first line of a paragraph and before its other lines.
        let blocks = [("", ""), ("", ""), ("", "   "), ("> ", "> "), ("> ", ""), (">", "> "), ("- ", "  "), ("- ", ""), ("1. ", "   "), ("- [ ] ", "  "), ("> - ", ">   "), ("> - ", "> "), ("- - ", "    "),
                      ("- > ", "  > "), ("- > ", ""), ("> > ", "> "), ("- a\n\n  ", "  "), ("1. a\n   - b\n\n     ", "     "), ("> [!NOTE]\n> ", "> "), ("[^1]\n\n[^1]: ", "    "), ("a\n===\n", ""), ("# a\n", ""), ("a | b\n--- | ---\n\n", "")]
        let marks = [["**"], ["*", "_"], ["~~"], ["`", "``"], ["["]], kinds = [(Format.bold, "strong"), (.italic, "em"), (.strikethrough, "del"), (.code, "code"), (.link, "a")]
        var r = Corpus.Random(seed: UInt64(ProcessInfo.processInfo.environment["SEED"] ?? "") ?? 8), changed = 0, crossing = 0, refused = 0
        func pick<T>(_ all: [T]) -> T { all.randomElement(using: &r)! }
        /// Words with formatting nested in formatting, and a blank or line break between them.
        func inline(_ words: Range<Int>, _ depth: Int) -> String {
            if words.count > 1, depth < 4 {
                let at = Int.random(in: words.lowerBound + 1..<words.upperBound, using: &r)
                if Bool.random(using: &r) { return inline(words.lowerBound..<at, depth + 1) + pick([" ", " ", "\n", "\n", "\n", "  \n", "\\\n"]) + inline(at..<words.upperBound, depth + 1) }
            }
            let text = words.count == 1 ? pick(["", "", "", "(", "\\*"]) + "w\(words.lowerBound)x" + pick(["", "", "", ".", ")", "\\_", "", "", " *", "<br title=\"_\">", " <https://x.y/_a>"]) : words.map { "w\($0)x" }.joined(separator: pick([" ", "\n", "\n"]))
            let inside = words.count > 1 && depth < 4 ? inline(words, depth + 1) : text
            guard Int.random(in: 0..<5, using: &r) > 1 else { return inside }
            let mark = pick(pick(marks))
            return mark == "[" ? "[\(inside)](u\(pick(["", "", " \"t\"", "\n\"t\""])))" : mark + inside + mark
        }
        /// Each character that the preview shows, and the tags that it is in. A line break counts as one.
        func looks(_ text: String) -> [(text: Character, tags: [String])] {
            let html = TextSnapshot(copying: text as NSString).withUTF8(GFMDialect().render).blocks.map(\.html).joined()
            var open: [String] = [], found: [(Character, [String])] = []
            for m in html.matches(of: #/<(/?)(\w+)[^>]*>|([^<\s])/#) {
                if let c = m.output.3 { found.append((c.first!, open)); continue }
                let tag = String(m.output.2!)
                if tag == "br" || tag == "hr" { found.append(("⏎", open)) } else if ["input", "img"].contains(tag) { continue }
                else if m.output.1 == "/" { open.remove(at: open.lastIndex(of: tag)!) } else { open.append(tag) }
            }
            return found
        }
        /// The tags of each word, which every letter of it must have.
        func words(_ looks: [(text: Character, tags: [String])]) -> [String: [Set<String>]] {
            let text = String(looks.map(\.text))
            return Dictionary(text.matches(of: #/w\d+x/#).map { m in
                let at = text.distance(from: text.startIndex, to: m.range.lowerBound)
                return (String(m.output), looks[at..<at + m.output.count].map { Set($0.tags) })
            }) { a, _ in a }
        }
        func names(_ text: String) -> Set<String> { Set(text.matches(of: #/w\d+x/#).map { String($0.output) }) }
        for _ in 0..<2_000 {
            await Task.yield()
            var next = 1
            let text = (0..<pick([1, 1, 2, 3])).map { _ in
                let count = Int.random(in: 2...7, using: &r), block = pick(blocks)
                defer { next += count }
                if Int.random(in: 0..<12, using: &r) == 0 { // no line breaks in table cells
                    let cells = (0..<4).map { inline(next + $0 * 2..<next + $0 * 2 + 2, 0).replacing(#/\\?\n/#, with: " ") }
                    next += 8 - count
                    return "| \(cells[0]) | \(cells[1]) |\n|---|---|\n| \(cells[2]) | \(cells[3]) |"
                }
                return block.0.replacing("^1", with: "^\(next)") + inline(next..<next + count, 0).replacing("\n", with: "\n" + block.1)
            }.joined(separator: pick(["\n\n", "\n\n", "\n"]))
            let old = looks(text), length = text.utf16.count, a = Int.random(in: 0...length, using: &r), b = Int.random(in: 0...length, using: &r), (format, tag) = pick(kinds)
            guard a != b, !text.contains("~~~"), !text.contains("```"), // code blocks
                  format != .code || !text.contains("[^") else { continue } // a footnote is gone when its number is code
            let e = EditorView()
            e.load(text)
            e.textView.setSelectedRange(NSRange(location: min(a, b), length: abs(a - b)))
            let first = e.textView.selectedRange()
            /// Applies the format and compares. Returns whether the selected words have it now. Nil when nothing changed or no whole word is selected.
            /// Without code, its text can turn out to have formatting of its own.
            func apply() -> Bool? {
                let before = e.text, was = looks(before), wasWords = words(was)
                e.textView.apply(format)
                guard e.text != before else { return nil }
                let now = looks(e.text), nowWords = words(now), selection = e.textView.selectedRange()
                let selected = names((e.text as NSString).substring(with: selection)), rest = names((e.text as NSString).replacingCharacters(in: selection, with: " "))
                func without(_ tags: [String]) -> [String] { tags.filter { $0 != tag } }
                let isSame = format == .code || (now.map(\.text) == was.map(\.text) && zip(now, was).allSatisfy { Set(without($0.tags)) == Set(without($1.tags)) })
                let restIsSame = rest.allSatisfy { word in format == .link ? wasWords[word]?.map { $0.subtracting([tag]) } == nowWords[word]?.map { $0.subtracting([tag]) } : wasWords[word] == nowWords[word] }
                let isOn = Set(selected.flatMap { nowWords[$0] ?? [[]] }.map { $0.contains(tag) })
                #expect(isSame && restIsSame && wasWords.count == nowWords.count, "\(format) on \(first) of\n\(text)\nfrom\n\(before)\nto\n\(e.text)\n\(isSame) \(restIsSame) \(isOn)")
                let isPartly = isOn.count == 2 || isOn.first == selected.allSatisfy { wasWords[$0]?.allSatisfy { $0.contains(tag) } == true }
                if isPartly, format != .code, format != .link { refused += 1 }
                return isPartly ? nil : isOn.first
            }
            guard let isOn = apply() else { if e.text == text, (text as NSString).substring(with: first).contains(#/w\d/#) { refused += 1 }; continue }
            changed += 1
            if e.text.contains(#/(\*\*|~~|`)[^*~`]*\n[^*~`]*(\*\*|~~|`)/#) { crossing += 1 }
            let once = e.text
            guard let isOnAgain = apply(), format != .code else { continue }
            #expect(isOnAgain != isOn && (isOn || format == .link || words(looks(e.text)) == words(old)), "\(format) twice on \(first) of\n\(text)\n->\n\(once)\n->\n\(e.text)")
        }
        // Where stars meet in ways that GFM cannot tell apart, the text has to stay as it is.
        #expect(changed > 1_000 && crossing > 800 && refused < changed / 20, "\(changed) \(crossing) \(refused)")
    }

    /// Clicks on the bar come in the middle of reading.
    @Test func formattingDoesNotMoveTheView() async throws {
        let h = try await Harness(String(repeating: "Some words to read.\n\n", count: 1_500)), view = h.editor.textView
        defer { h.close() }
        h.select(21 * 100, 21 * 100)
        for line in [230.0, 330] {
            for format in [Format.bold, .bulleted, .heading1] {
                h.editor.contentView.scroll(to: NSPoint(x: 0, y: h.editor.y(ofLine: line)))
                func shown() -> String {
                    let i = view.characterIndexForInsertion(at: NSPoint(x: 100, y: view.visibleRect.minY + 200))
                    return String((h.editor.text as NSString).substring(to: i).count { $0 == "\n" })
                }
                let before = shown()
                view.apply(format)
                try await Task.sleep(for: .milliseconds(50))
                #expect(shown() == before, "\(format) at \(line)")
                view.apply(format)
            }
        }
        h.select(0, 4) // out of view
        view.apply(.bold)
        #expect(view.visibleRect.minY < 100)
    }

    @Test func staysAwayWhenTheWindowGoesToTheBackFirst() async throws {
        let h = try await Harness(Self.text), view = h.editor.textView
        defer { h.close() }
        drag(0, 3, h)
        h.controller.window!.resignKey()
        try await pause()
        #expect(!view.isBarVisible)
    }

    @Test func menuStaysUsableInTheNarrowestPane() {
        let bar = FormatBar(for: EditorView().textView)
        bar.update([.numbered], available: Set(Format.allCases))
        bar.place(first: NSRect(x: 10, y: 50, width: 20, height: 16), last: NSRect(x: 10, y: 50, width: 20, height: 16), in: NSRect(x: 0, y: 0, width: 180, height: 300))
        #expect(bar.subviews.compactMap { $0 as? NSPopUpButton }.first!.frame.width >= 40)
        #expect(bar.frame.maxX <= 180)
    }

    private func load(_ marked: String, _ e: EditorView) -> String {
        let start = (marked as NSString).range(of: "‹").location, end = (marked as NSString).range(of: "›").location
        let text = marked.replacing("‹", with: "").replacing("›", with: "")
        e.load(text)
        e.textView.setSelectedRange(NSRange(location: start, length: end - 1 - start))
        return text
    }

    /// Turns random items of random lists into everything else. No text may join its neighbours, become code or show marks.
    @Test func turningKeepsTextApart() async {
        var r = Corpus.Random(seed: 11)
        /// Each piece of text in the preview, after the tag that it is in.
        func pieces(_ text: String) -> [String] {
            let html = TextSnapshot(copying: text as NSString).withUTF8(GFMDialect().render).blocks.map(\.html).joined()
            return html.matches(of: #/<(\w+)[^>]*>([^<]*\w[^<]*)/#).map { "\($0.output.1): \($0.output.2.trimmingCharacters(in: .whitespacesAndNewlines))" }
        }
        var turned = 0
        for _ in 0..<400 {
            await Task.yield()
            var lines: [String] = [], indents = [0], words: [String] = []
            let step = Int.random(in: 0...1, using: &r) * 2, isNumbered = Bool.random(using: &r), quote = Int.random(in: 0..<4, using: &r) == 0 ? "> " : ""
            for i in 0..<Int.random(in: 2...6, using: &r) {
                if i > 0 { indents = Array(indents.prefix(Int.random(in: 1...indents.count, using: &r))) }
                let width = isNumbered ? 3 : 2
                words.append("w\(i)")
                lines.append(quote + String(repeating: " ", count: indents.last!) + (isNumbered ? "1. " : "- ") + words[i])
                indents.append(indents.last! + (isNumbered ? 3 + step / 2 : width + step))
            }
            if Bool.random(using: &r) { lines.append(quote + "# last"); words.append("last"); lines.append(quote + "after"); words.append("after") }
            let text = lines.joined(separator: "\n"), old = pieces(text)
            guard old.map({ $0.components(separatedBy: ": ")[1] }) == words else { Issue.record("bad sample \(text)"); continue }
            let word = words.filter { $0 != "after" }.randomElement(using: &r)!, at = words.firstIndex(of: word)!
            for (format, tag) in [(Format.heading2, "h2"), (.body, "p"), (.bulleted, "li"), (.numbered, "li")] {
                let e = EditorView()
                e.load(text)
                e.textView.setSelectedRange((text as NSString).range(of: word))
                e.textView.turn(into: format)
                guard e.text != text else { continue }
                turned += 1
                let new = pieces(e.text)
                #expect(new.map { $0.components(separatedBy: ": ")[1] } == words && !new.contains { $0.hasPrefix("code") || $0.hasPrefix("pre") }
                    && (new[at].hasPrefix(tag + ":") || (tag == "li" && new[at].hasPrefix("p:"))), "\(format) on \(word):\n\(text)\n->\n\(e.text)\n\(new)")
            }
        }
        #expect(turned > 1_000)
    }

    @Test(arguments: [
        ("‹a›", [Format.body]), ("**‹a›**", [.bold, .body]), ("‹**a** b›", [.body]), ("***‹a›***", [.bold, .italic, .body]),
        ("# ‹`a`›", [.code, .heading1]), ("- [ ] ~~‹a›~~", [.strikethrough, .task]), ("> 1. [‹a›](u)", [.link, .numbered, .quote]),
        ("‹# a\nb›", []), ("> [!tip]\n> ‹a›", [.tip, .body]), ("> a\n> [!TIP]\n> ‹b›", [.quote, .body]), ("‹**a**\n\n**b**›", [.bold, .body]), ("‹- a\n  more›", [.bulleted]), ("#### ‹a›", [.heading4]), ("```\n‹a›\n```", [.codeBlock]), ("> ~~~\n> ‹a›", [.codeBlock]), ("**‹a›**\n===", [.bold]),
    ]) func showsWhatTheSelectionHas(marked: String, want: [Format]) {
        let e = EditorView(), text = load(marked, e)
        #expect(Draft(text as NSString, e.index, selections: [e.textView.selectedRange()]).activeFormats()?.formats == Set(want))
    }
}
