import AppKit
import MarkdownCore
import Testing
@testable import AppCore
@testable import PreviewCore
@testable import SourceEditing

@MainActor @Suite(.serialized) struct TableBarTests {
    private static let text = "# Trip\n\nSome words.\n\nMore words here.\n\n| Day | Place |\n| --- | ----- |\n| Mon | Oslo  |\n| Tue | Rome  |\n\nLast words.\n"

    init() {
        useOwnSettings()
        SourceTextView.showsTableBar = true
        SourceTextView.showsTableButtons = true
        SourceTextView.showsBar = true
    }

    private func open(_ text: String = text) async throws -> (Harness, SourceTextView) {
        let h = try await Harness(text)
        h.controller.window!.makeFirstResponder(h.editor.textView)
        return (h, h.editor.textView)
    }
    private func range(_ s: String, _ h: Harness) -> NSRange { (h.editor.text as NSString).range(of: s) }
    private func put(_ s: String, _ h: Harness) { h.select(range(s, h).location + 1); h.editor.textView.updateTableBar() }
    private func rect(_ s: String, _ h: Harness) -> NSRect { h.editor.textRect(ofLine: h.editor.index.line(at: range(s, h).location)) }
    private func press(_ command: TableCommand, _ view: SourceTextView) {
        let (control, segment) = view.tableBar!.button(command)
        #expect(control.isEnabled(forSegment: segment))
        view.applyFromTableBar(command, keepsPlace: false)
    }

    @Test func itAppearsWhileTheCaretIsInATable() async throws {
        let (h, view) = try await open()
        defer { h.close() }
        #expect(!view.isTableBarVisible && !view.isTableBarDue)
        h.select(range("Oslo", h).location)
        #expect(!view.isTableBarVisible && view.isTableBarDue) // after a pause
        try await h.until("the bar") { view.isTableBarVisible }
        let bar = view.tableBar!
        #expect(bar.frame.maxY <= rect("Day", h).minY && view.visibleRect.contains(bar.frame))
        #expect(h.controller.window!.firstResponder === view)
        #expect(view.accessibilityChildren()?.contains { $0 as? NSView === bar } == true)
        let place = bar.frame
        h.type("x")
        put("Rome", h)
        #expect(view.isTableBarVisible && bar.frame == place) // it stays put within the table
        h.select(range("Some", h).location)
        try await h.until("no bar") { !view.isTableBarVisible }
        #expect(!view.isTableBarDue)
        h.type("a | b") // a bar alone is no table
        try await h.until("a look") { !view.isTableBarDue }
        #expect(!view.isTableBarVisible)
    }

    @Test func itsButtonsWork() async throws {
        let (h, view) = try await open()
        defer { h.close() }
        func isOn(_ c: TableCommand) -> Bool { let (control, i) = view.tableBar!.button(c); return control.isSelected(forSegment: i) }
        put("Oslo", h)
        #expect(isOn(.alignLeft) && isOn(.headerRow)) // without marks, text starts at the left
        press(.alignRight, view)
        #expect(isOn(.alignRight) && !isOn(.alignLeft) && h.editor.text.contains("| --- | ----: |"))
        press(.alignRight, view)
        #expect(!isOn(.alignRight) && isOn(.alignLeft))
        press(.alignLeft, view)
        #expect(isOn(.alignLeft) && h.editor.text.contains("| --- | :---- |"))
        press(.alignLeft, view)
        #expect(isOn(.alignLeft) && h.editor.text == Self.text)
        // In any row, and the caret stays where it is, so another click takes it back.
        for word in ["Oslo", "Place"] {
            put(word, h)
            func atCaret() -> Substring { (h.editor.text as NSString).substring(from: view.selectedRange().location).prefix(4) }
            let before = atCaret()
            press(.headerRow, view)
            #expect(h.editor.text.contains("|     |       |\n| --- | ----- |\n| Day | Place |"))
            #expect(!isOn(.headerRow) && atCaret() == before)
            press(.headerRow, view)
            #expect(h.editor.text == Self.text && isOn(.headerRow))
        }
        for command in [TableCommand.alignLeft, .alignCenter, .alignRight, .headerRow] {
            let (control, segment) = view.tableBar!.button(command)
            #expect(view.tableBar!.command(control, segment) == command && control.toolTip(forSegment: segment) == command.title)
            #expect(view.tableBar!.bounds.contains(control.frame))
        }
        try await h.settle()
        #expect(try await h.pageMatchesText())
    }

    @Test func aSelectionGetsTheFormattingBar() async throws {
        let (h, view) = try await open()
        defer { h.close() }
        put("Oslo", h)
        let oslo = range("Oslo", h)
        h.select(oslo.location, oslo.length)
        view.selectionMade()
        try await h.until("the formatting bar") { view.isBarVisible }
        #expect(!view.isTableBarVisible)
    }

    @Test func escapeKeepsItAwayUntilTheCaretHasLeft() async throws {
        let (h, view) = try await open()
        defer { h.close() }
        put("Oslo", h)
        view.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(!view.isTableBarVisible)
        put("Rome", h)
        #expect(!view.isTableBarVisible)
        put("Some", h); put("Rome", h)
        #expect(view.isTableBarVisible)
        h.controller.window!.makeFirstResponder(nil)
        #expect(!view.isTableBarVisible)
    }

    @Test func atTheTopItGoesBelow() async throws {
        let (h, view) = try await open("| a | b |\n|---|---|\n| c | d |\n\nWords.\n")
        defer { h.close() }
        put("c |", h)
        let bar = view.tableBar!
        #expect(view.isTableBarVisible && bar.frame.minY >= rect("c |", h).maxY + TableButton.side)
        let r = rect("c |", h)
        view.updateTableButtons(at: NSPoint(x: r.midX, y: r.midY))
        #expect(view.tableButtons.allSatisfy { !$0.isHidden && $0.frame.width == $0.frame.height && !$0.frame.intersects(bar.frame) })
    }

    @Test func itStaysInViewWhileScrollingAndOffTheCaret() async throws {
        let rows = (0..<200).map { "| row\($0)x | b |\n" }.joined()
        let (h, view) = try await open("Words.\n\n| a | b |\n|---|---|\n\(rows)\n" + String(repeating: "Words.\n\n", count: 80))
        defer { h.close() }
        for row in [5, 60, 120, 199] {
            put("row\(row)x", h)
            view.scrollRangeToVisible(view.selectedRange())
            #expect(view.isTableBarVisible && view.visibleRect.contains(view.tableBar!.frame), "row \(row)")
            #expect(!view.tableBar!.frame.intersects(rect("row\(row)x", h)), "row \(row)")
        }
        h.editor.contentView.scroll(to: NSPoint(x: 0, y: view.frame.height - h.editor.contentView.bounds.height))
        #expect(!view.isTableBarVisible)
        h.editor.contentView.scroll(to: NSPoint(x: 0, y: 1_000))
        #expect(view.isTableBarVisible && view.visibleRect.contains(view.tableBar!.frame))
    }

    @Test func itFitsANarrowPane() async throws {
        let (h, view) = try await open()
        defer { h.close() }
        put("Oslo", h)
        h.controller.window!.setContentSize(NSSize(width: 520, height: 500))
        view.updateTableBar()
        #expect(view.visibleRect.contains(view.tableBar!.frame))
        #expect(view.tableBar!.subviews.allSatisfy { $0.isHidden || view.tableBar!.bounds.contains($0.frame) })
    }

    @Test func itStaysUnderThePointerForMoreClicks() async throws {
        let (h, view) = try await open("| a | b |\n|---|---|\n| c | d |\n\nWords.\n")
        defer { h.close() }
        put("a |", h)
        let place = view.tableBar!.frame
        for _ in 0..<3 { view.applyFromTableBar(.headerRow, keepsPlace: true); #expect(view.tableBar!.frame == place) }
        view.releaseTableBar()
        #expect(view.tableBar!.frame.minY > place.minY)
    }

    @Test func aHugeTableIsLeftAlone() async throws {
        let (h, view) = try await open("Words.\n\n| a | b |\n|---|---|\n" + String(repeating: "| some | words |\n", count: 1_900) + "\n\n| e | f |\n|---|---|\n" + String(repeating: "| more | words |\n", count: 20_000))
        defer { h.close() }
        h.select(range("some", h).location)
        var time = ContinuousClock().measure { view.updateTableBar() }
        print("table bar, 1,900 rows: \(time)")
        #expect(view.isTableBarVisible && time < .seconds(1))
        h.select(range("more", h).location)
        time = ContinuousClock().measure { view.updateTableBar() }
        print("table bar, 20,000 rows: \(time)")
        #expect(!view.isTableBarVisible && time < .milliseconds(200))
    }

    @Test(arguments: [
        ("|  |  |\n|---|---|\n| a | b |", false), ("| x |  |\n|---|---|\n| a | b |", true), ("| ![](x.png) |\n|---|\n| a |", true),
        ("|  |  |\n|---|---|\n|  |  |", true), ("|  |  |\n|---|---|", true), // just inserted, and nothing typed yet
        ("<table><thead><tr><td>a</td></tr></thead><tbody><tr><td>b</td></tr></tbody></table>", true),
        ("<table><thead><tr><th width=\"90\"></th></tr></thead><tbody><tr><td>b</td></tr></tbody></table>", true),
    ]) func anEmptyHeaderIsNotDrawn(text: String, isDrawn: Bool) async throws {
        let (h, _) = try await open(text)
        defer { h.close() }
        #expect(try await h.js("return document.querySelector('thead').getClientRects().length > 0") as? Bool == isDrawn)
    }

    @Test func aLongTableWithoutAHeaderPrintsItsColumns() async throws {
        let text = "|  |  |\n|---|---|\n" + String(repeating: "| some words | here |\n", count: 200)
        let page = try await PrintPage.load(TextSnapshot(copying: text as NSString), as: GFMDialect(), folder: nil, allowsRemoteImages: false, paper: NSSize(width: 595, height: 842))
        let widths = try await page.call("return [...document.querySelectorAll('table.rows tbody tr:first-child td')].map(c => c.getBoundingClientRect().width)") as? [Double]
        #expect(widths?.count == 2 && widths?.allSatisfy { $0 > 40 } == true, "\(widths ?? [])")
        #expect(try await page.call("return document.querySelector('thead').getClientRects().length") as? Int == 0)
    }

    // MARK: Found in review

    private static let two = "| Day | Place |\n| --- | ----- |\n| Mon | Oslo  |\n\nBetween.\n\n| Cat | Food  |\n| --- | ----- |\n| Tom | Fish  |\n\nEnd.\n"

    @Test func leavingTheTableHidesItAtOnce() async throws {
        let (h, view) = try await open(Self.two)
        defer { h.close() }
        put("Oslo", h)
        h.select(range("Between", h).location)
        #expect(!view.isTableBarVisible)
        // Also after its table was scrolled away.
        h.editor.update(to: h.editor.text + String(repeating: "\nWords.\n", count: 100))
        put("Oslo", h)
        h.editor.contentView.scroll(to: NSPoint(x: 0, y: 1_500))
        #expect(!view.isTableBarVisible)
        h.select(h.editor.utf16Count - 2)
        h.editor.contentView.scroll(to: .zero)
        #expect(!view.isTableBarVisible)
    }

    @Test func tabAndReturnKeepItInPlace() async throws {
        let (h, view) = try await open("Words.\n\nWords.\n\nWords.\n\n| a | b |\n|---|---|\n| long | d |\n\nWords.\n")
        defer { h.close() }
        put("long", h)
        for key in [#selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)), #selector(NSResponder.insertNewline(_:))] {
            view.doCommand(by: key)
            #expect(view.isTableBarVisible)
        }
        view.undoManager?.undo()
        #expect(view.isTableBarVisible)
    }

    @Test func escapeIsForOneTable() async throws {
        let (h, view) = try await open(Self.two)
        defer { h.close() }
        put("Oslo", h)
        view.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        put("Fish", h)
        #expect(view.isTableBarVisible)
        // Before it has appeared
        h.select(range("Between", h).location)
        h.select(range("Oslo", h).location)
        #expect(view.isTableBarDue && !view.isTableBarVisible)
        view.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        try await Task.sleep(for: .milliseconds(300))
        #expect(!view.isTableBarVisible)
    }

    @Test func itReturnsWithTheKeyboardButNotOnOpening() async throws {
        let (h, view) = try await open(Self.two)
        defer { h.close() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!view.isTableBarVisible)
        put("Oslo", h)
        h.controller.window!.makeFirstResponder(nil)
        #expect(!view.isTableBarVisible)
        h.controller.window!.makeFirstResponder(view)
        try await h.until("the bar again") { view.isTableBarVisible }
    }

    @Test func itReturnsAfterAnOutsideEdit() async throws {
        let (h, view) = try await open(Self.two + String(repeating: "\nWords.\n", count: 100))
        defer { h.close() }
        put("Oslo", h)
        h.editor.contentView.scroll(to: NSPoint(x: 0, y: 1_500))
        h.editor.update(to: h.editor.text + "More.\n")
        try await h.until("a look") { !view.isTableBarDue }
        #expect(!view.isTableBarVisible)
        h.editor.contentView.scroll(to: .zero)
        #expect(view.isTableBarVisible)
    }

    @Test func theSettingCountsInEveryWindow() async throws {
        let (a, first) = try await open(), (b, second) = try await open()
        defer { a.close(); b.close(); SourceTextView.showsTableBar = true }
        put("Oslo", a); put("Oslo", b)
        #expect(first.isTableBarVisible && second.isTableBarVisible)
        SourceTextView.showsTableBar = false
        #expect(!first.isTableBarVisible && !second.isTableBarVisible)
        SourceTextView.showsTableBar = true
        #expect(first.isTableBarVisible && second.isTableBarVisible)
    }

    @Test func itDoesNotCoverTheCaretInATallRow() async throws {
        let (h, view) = try await open("| a | b |\n|---|---|\n| c | " + String(repeating: "many words ", count: 400) + "|\n" + String(repeating: "| e | f |\n", count: 60))
        defer { h.close() }
        let start = range("many", h).location
        for offset in [0, 1_000, 2_000, 3_000, 4_000] {
            h.select(start + offset)
            view.scrollRangeToVisible(view.selectedRange())
            view.updateTableBar()
            let caret = view.convert(view.window!.convertFromScreen(view.firstRect(forCharacterRange: NSRange(location: start + offset, length: 1), actualRange: nil)), from: nil)
            #expect(view.isTableBarVisible && !view.tableBar!.frame.intersects(caret), "\(offset)")
        }
    }
}
