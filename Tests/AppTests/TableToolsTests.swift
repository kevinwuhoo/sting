import AppKit
import Testing
@testable import AppCore
@testable import SourceEditing

@MainActor @Suite(.serialized) struct TableToolsTests {
    private static let text = "# Trip\n\nSome words.\n\n| Day | Place |\n| --- | ----- |\n| Mon | Oslo  |\n| Tue | Rome  |\n\nMore words.\n"

    init() {
        useOwnSettings()
        SourceTextView.showsTableButtons = true
    }

    private func location(_ s: String, _ h: Harness) -> Int { (h.editor.text as NSString).range(of: s).location }
    /// The middle of the first match, in the text view.
    private func point(_ s: String, _ h: Harness) -> NSPoint {
        let view = h.editor.textView, r = (h.editor.text as NSString).range(of: s)
        let rect = view.convert(view.window!.convertFromScreen(view.firstRect(forCharacterRange: r, actualRange: nil)), from: nil)
        return NSPoint(x: rect.midX, y: rect.midY)
    }
    private func menu(at s: String, _ h: Harness) -> NSMenu {
        let view = h.editor.textView
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: view.convert(point(s, h), to: nil), modifierFlags: [], timestamp: 0, windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        return view.menu(for: event)!
    }
    private func choose(_ title: String, _ menu: NSMenu, _ h: Harness) {
        let item = menu.items.first { $0.title == title }!
        #expect(h.editor.textView.validateMenuItem(item))
        h.editor.textView.applyTableCommand(item)
    }
    private func shown(_ h: Harness) -> [Bool] { h.editor.textView.tableButtons.map { !$0.isHidden } }

    @Test func tabAndReturnAreOneUndoStep() async throws {
        let h = try await Harness("| a | b |\n|---|---|\n| long | d |\n"), view = h.editor.textView, undo = h.document.undoManager!
        defer { h.close() }
        h.select(3)
        view.doCommand(by: #selector(NSResponder.insertTab(_:)))
        let lined = "| a    | b   |\n| ---- | --- |\n| long | d   |\n"
        #expect(h.editor.text == lined && view.selectedRange() == NSRange(location: 9, length: 1))
        view.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
        #expect(view.selectedRange() == NSRange(location: 2, length: 1))
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect((h.editor.text as NSString).substring(with: view.selectedRange()) == "long" && h.editor.text == lined)
        try await h.until("undo group") { undo.groupingLevel == 0 }
        undo.undo()
        #expect(h.editor.text == "| a | b |\n|---|---|\n| long | d |\n")
        try await h.settle()
        #expect(try await h.pageMatchesText())
    }

    @Test func headerRowIsFirstInTheMenuWithATick() async throws {
        let h = try await Harness(Self.text), view = h.editor.textView
        defer { h.close() }
        func item() -> NSMenuItem { let item = menu(at: "Rome", h).items[0]; #expect(item.title == "Header Row" && view.validateMenuItem(item)); return item }
        #expect(item().state == .on)
        choose("Header Row", menu(at: "Rome", h), h)
        #expect(h.editor.text.contains("|     |       |\n| --- | ----- |\n| Day | Place |\n| Mon | Oslo  |\n| Tue | Rome  |\n\nMore"))
        #expect(item().state == .off)
        try await h.settle()
        #expect(try await h.pageMatchesText())
        let rows = try await h.js("return [...document.querySelectorAll('tbody tr')].map(r => [...r.cells].map(c => c.textContent).join(' ')).join()") as? String
        #expect(rows == "Day Place,Mon Oslo,Tue Rome")
        let isHeaderDrawn = "return document.querySelector('thead').getClientRects().length > 0"
        #expect(try await h.js(isHeaderDrawn) as? Bool == false)
        choose("Header Row", menu(at: "Rome", h), h)
        #expect(h.editor.text == Self.text)
        // With only an empty head there is nothing to make a header of.
        h.editor.textView.selectAll(nil); h.type("|  |\n|---|"); h.select(2)
        #expect(!view.validateMenuItem(TableCommand.menuItems()[0]))
    }

    @Test func rightClickOffersTheCommandsForTheCell() async throws {
        let h = try await Harness(Self.text), view = h.editor.textView
        defer { h.close() }
        h.select(0)
        #expect(!menu(at: "Some", h).items.contains { $0.title == "Insert Row Above" })
        for _ in 0..<2 { #expect(menu(at: "Rome", h).items.filter { $0.title == "Insert Row Above" }.count == 1) }
        #expect(menu(at: "Rome", h).items.count > TableCommand.allCases.count + 4) // the usual items are still there
        #expect(!menu(at: "words", h).items.contains { $0.title == "Insert Row Above" })
        choose("Insert Row Above", menu(at: "Rome", h), h)
        #expect(h.editor.text.contains("| Mon | Oslo  |\n|     |       |\n| Tue | Rome  |"))
        #expect(view.selectedRange() == NSRange(location: location("| Tue", h) - 8, length: 0))
        choose("Delete Column", menu(at: "Oslo", h), h)
        #expect(h.editor.text.contains("| Day |\n| --- |\n| Mon |\n|     |\n| Tue |\n\nMore"))
        // A selection that is clicked stays, and the menu counts its rows.
        h.select(location("Mon", h), location("Tue", h) + 3 - location("Mon", h))
        let several = menu(at: "Mon", h), item = several.items.first { $0.tag == TableCommand.deleteRow.rawValue && $0.action == #selector(SourceTextView.applyTableCommand(_:)) }!
        #expect(view.validateMenuItem(item) && item.title == "Delete 3 Rows")
        view.applyTableCommand(item)
        #expect(h.editor.text.contains("words.\n\n| Day |\n| --- |\n\nMore"))
        choose("Align Center", menu(at: "Day", h), h)
        #expect(h.editor.text.contains("| :-: |"))
        let aligned = menu(at: "Day", h).items.first { $0.title == "Align Center" }!
        #expect(view.validateMenuItem(aligned) && aligned.state == .on)
        #expect(!menu(at: "Day", h).items.contains { $0.title == "Delete Table" })
        try await h.settle()
        #expect(try await h.pageMatchesText())
    }

    @Test func buttonsAppearOverATableAndAddToItsEnd() async throws {
        let h = try await Harness(Self.text), view = h.editor.textView, window = h.controller.window!
        defer { h.close() }
        view.updateTableButtons(at: point("Some", h))
        #expect(!shown(h).contains(true))
        view.updateTableButtons(at: point("Mon", h))
        #expect(shown(h) == [true, true])
        let row = view.tableButtons[0], column = view.tableButtons[1]
        #expect(row.frame.minY >= point("Rome", h).y + 5 && row.frame.maxY < point("More", h).y && column.frame.minX > point("Place", h).x + 20)
        #expect(view.accessibilityChildren()?.count { $0 is TableButton } == 2)
        for button in [row, column] { // on the way to a button, both stay
            view.updateTableButtons(at: NSPoint(x: button.frame.midX, y: button.frame.minY - 1))
            #expect(shown(h) == [true, true])
            #expect(window.contentView!.superview!.hitTest(button.convert(NSPoint(x: 8, y: 8), to: nil)) === button)
        }
        #expect(row.accessibilityPerformPress())
        #expect(h.editor.text.contains("| Tue | Rome  |\n|     |       |\n\nMore") && shown(h) == [false, false] && window.firstResponder === view)
        h.type("W")
        #expect(h.editor.text.contains("\n| W    |"))
        view.updateTableButtons(at: point("Mon", h))
        #expect(column.accessibilityPerformPress())
        #expect(h.editor.text.contains("| Day | Place |     |\n| --- | ----- | --- |") && h.editor.text.contains("| W   |       |     |\n"))
        #expect(view.selectedRange() == NSRange(location: location("| Day", h) + 16, length: 0))
        try await h.settle()
        #expect(try await h.pageMatchesText())
    }

    @Test func buttonsGoAwayAgain() async throws {
        let h = try await Harness(Self.text + String(repeating: "\nwords\n", count: 60)), view = h.editor.textView
        defer { h.close(); SourceTextView.showsTableButtons = true }
        let mon = point("Mon", h)
        let leave: [() -> Void] = [{ h.type("x") }, { view.updateTableButtons(at: self.point("Some", h)) }, { h.editor.contentView.scroll(to: NSPoint(x: 0, y: 5)); h.editor.contentView.scroll(to: .zero) },
                                   { h.editor.update(to: "new " + h.editor.text) }, { SourceTextView.showsTableButtons = false }]
        for action in leave {
            h.select(0)
            view.updateTableButtons(at: mon)
            #expect(shown(h) == [true, true])
            action()
            #expect(!shown(h).contains(true))
        }
        view.updateTableButtons(at: mon) // switched off
        #expect(!shown(h).contains(true))
    }

    @Test func buttonsStayInANarrowPane() async throws {
        let h = try await Harness("| a | b |\n|---|---|\n| c | " + String(repeating: "many words ", count: 20) + "|\n"), view = h.editor.textView
        defer { h.close() }
        h.controller.window!.setContentSize(NSSize(width: 520, height: 400))
        view.updateTableButtons(at: point("many", h))
        #expect(shown(h) == [true, true] && view.tableButtons.allSatisfy { view.visibleRect.contains($0.frame) })
    }

    // MARK: Found in review

    private static let trip = "# T\n\n| Day | Place |\n| --- | ----- |\n| Mon | Oslo  |\n|     | Rome  |\n| Wed | Paris |\n| Thu | Bonn  |\n"
    private func rect(_ s: String, _ h: Harness) -> NSRect {
        let view = h.editor.textView, r = (h.editor.text as NSString).range(of: s)
        return view.convert(view.window!.convertFromScreen(view.firstRect(forCharacterRange: r, actualRange: nil)), from: nil)
    }
    private func mid(_ r: NSRect) -> NSPoint { NSPoint(x: r.midX, y: r.midY) }
    private func hit(_ p: NSPoint, _ h: Harness) -> NSView? {
        h.controller.window!.contentView!.superview!.hitTest(h.editor.textView.convert(p, to: nil))
    }
    private func event(_ t: NSEvent.EventType, _ p: NSPoint, _ h: Harness) -> NSEvent {
        let v = h.editor.textView
        return NSEvent.mouseEvent(with: t, location: v.convert(p, to: nil), modifierFlags: [], timestamp: 0, windowNumber: v.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    private func sub(_ h: Harness, _ s: String) -> NSRange { (h.editor.text as NSString).range(of: s) }

    @Test(arguments: ["- the next list item follows and is long", "## Heading that follows the table", "> quote right below the table", "```\ncode\n```", "- x", ""]) func theRowButtonLeavesTheNextLineFree(next: String) async throws {
        let h = try await Harness(Self.trip + next + "\n"), view = h.editor.textView
        defer { h.close() }
        let bonn = rect("Bonn", h), p = NSPoint(x: rect("Day", h).minX + 60, y: bonn.midY + 19)
        for (name, q) in [("on table", mid(bonn)), ("on next line", p)] {
            view.updateTableButtons(at: q)
            let b = view.tableButtons[0], r = next.isEmpty ? .zero : rect(next.components(separatedBy: "\n")[0], h)
            #expect(b.isHidden || !b.frame.intersects(r))
            #expect(!next.isEmpty || !b.isHidden)
        }
    }

    @Test func buttonsMakeRoomForTheFormattingBar() async throws {
        let h = try await Harness(Self.trip + "\nmore\n"), view = h.editor.textView
        defer { h.close() }
        h.controller.window!.makeFirstResponder(view)
        h.select(0, 3); view.showBar(); view.hideBar() // used once
        let r = sub(h, "Bonn"); h.select(r.location, r.length)
        view.isBarDue = true // as after a double-click; the setting itself belongs to another suite
        view.updateTableButtons(at: mid(rect("Bonn", h)))
        view.showBar()
        #expect(view.isBarVisible)
        let bar = view.formatBar!
        for b in view.tableButtons where !b.isHidden && b.frame.intersects(bar.frame) {
            #expect(!b.frame.intersects(bar.frame))
        }
        #expect(!view.tableButtons.contains { !$0.isHidden })
    }

    @Test(arguments: [true, false]) func severalClicksAddSeveral(isRow: Bool) async throws {
        let h = try await Harness(Self.trip + "\nmore\n"), view = h.editor.textView
        defer { h.close() }
        view.updateTableButtons(at: mid(rect("Bonn", h)))
        let p = mid(view.tableButtons[isRow ? 0 : 1].frame)
        for i in 1...3 {
            let v = hit(p, h)!
            #expect(v is TableButton)
            guard v is TableButton else { return }
            v.mouseDown(with: event(.leftMouseDown, p, h)); v.mouseUp(with: event(.leftMouseUp, p, h))
            view.layoutManager!.ensureLayout(for: view.textContainer!)
            try await Task.sleep(for: .milliseconds(50))
        }
        // moving off the button puts it at the new end
        view.updateTableButtons(at: mid(rect("Mon", h)))
        #expect(!view.tableButtons[0].isHidden && view.tableButtons[0].frame.minY > rect("Thu", h).maxY + (isRow ? 50 : 0))
        h.type("x")
        #expect(!view.tableButtons.contains { !$0.isHidden })
    }

    @Test func buttonsLeaveWhenThePaneGetsAnotherWidth() async throws {
        let h = try await Harness("| a | b |\n|---|---|\n| c | " + String(repeating: "word ", count: 14) + "|\n\nafter the table\n"), view = h.editor.textView
        defer { h.close() }
        for tag in [DocumentWindowController.Layout.editor, .split] {
            view.updateTableButtons(at: mid(rect("c |", h)))
            let before = view.tableButtons.map { ($0.isHidden, $0.frame) }
            let item = NSMenuItem(); item.tag = tag.rawValue
            h.controller.changeLayout(item)
            try await Task.sleep(for: .milliseconds(500))
            #expect(!view.tableButtons.contains { !$0.isHidden })
        }
    }

    @Test func movedAndAlignedCellsStaySelected() async throws {
        let h = try await Harness(Self.trip), view = h.editor.textView
        defer { h.close() }
        let a = sub(h, "Mon"), b = sub(h, "Rome")
        h.select(a.location, b.upperBound - a.location)
        for _ in 0..<2 { view.edit { $0.applying(.moveRowDown) } }
        #expect(h.editor.text.contains("| Wed | Paris |\n| Thu | Bonn  |\n| Mon | Oslo  |\n|     | Rome  |"))
        view.edit { $0.applying(.moveRowUp) }
        #expect(h.editor.text.contains("| Wed | Paris |\n| Mon | Oslo  |\n|     | Rome  |\n| Thu | Bonn  |"))
        view.edit { $0.applying(.moveRowUp) }
        let c = sub(h, "Day"), d = sub(h, "Place")
        h.select(c.location, d.upperBound - c.location)
        view.edit { $0.applying(.alignCenter) }; view.edit { $0.applying(.alignRight) }
        #expect(h.editor.text.contains("| --: | ----: |"))
    }

    @Test(arguments: [TableCommand.alignCenter, .moveRowDown, .moveColumnLeft]) func theCaretStaysInItsText(command: TableCommand) async throws {
        let h = try await Harness(Self.trip), view = h.editor.textView
        defer { h.close() }
        h.select(sub(h, "Oslo").location + 2)
        view.edit { $0.applying(command) }
        h.type("X")
        #expect(h.editor.text.contains("OsXlo"), "\(h.editor.text)")
        try await h.settle()
        #expect(try await h.pageMatchesText())
    }

    @Test func rightClickOnABarMeansOneCell() async throws {
        for text in [Self.trip, "| Day | Place | Z |\n|---|---|---|\n| Mon | Oslo  | z |\n"] {
            let h = try await Harness(text), view = h.editor.textView
            defer { h.close() }
            h.select(0)
            let l = sub(h, "Mon |").location + 4
            let bar = view.convert(view.window!.convertFromScreen(view.firstRect(forCharacterRange: NSRange(location: l, length: 1), actualRange: nil)), from: nil)
            let menu = view.menu(for: event(.rightMouseDown, mid(bar), h))!
            let item = menu.items.first { $0.tag == TableCommand.deleteColumn.rawValue && $0.action == #selector(SourceTextView.applyTableCommand(_:)) }!
            let on = view.validateMenuItem(item)
            #expect(item.title == "Delete Column" && on)
            // the user's own selection still counts
            let a = sub(h, "Mon"), b = sub(h, "Oslo"); h.select(a.location, b.upperBound - a.location)
            let again = view.menu(for: event(.rightMouseDown, mid(bar), h))!.items.first { $0.tag == TableCommand.deleteColumn.rawValue && $0.action == #selector(SourceTextView.applyTableCommand(_:)) }!
            _ = view.validateMenuItem(again)
            #expect(again.title == "Delete 2 Columns")
        }
    }

    /// Generous limits; the point is that nothing grows with the square of the size.
    @Test func largeTablesStayQuick() async throws {
        for rows in [1_500, 20_000] {
            let h = try await Harness("| a | b | c |\n|---|---|---|\n" + String(repeating: "| some | words | here |\n", count: rows)), view = h.editor.textView
            defer { h.close() }
            h.select(h.editor.utf16Count - 3)
            func time(_ name: String, _ body: () -> Void) {
                let t = ContinuousClock().measure(body)
                #expect(t < .seconds(2), "\(name), \(rows) rows")
            }
            time("first tab") { view.doCommand(by: #selector(NSResponder.insertTab(_:))) }
            time("second tab") { view.doCommand(by: #selector(NSResponder.insertTab(_:))) }
            time("menu") { for i in TableCommand.menuItems() { _ = view.validateMenuItem(i) } }
            let p = NSPoint(x: view.visibleRect.midX / 4, y: view.visibleRect.midY)
            time("hover") { view.updateTableButtons(at: p) }
            time("hover again") { view.updateTableButtons(at: p) }
            time("column") { view.edit { $0.applying(.insertColumnRight) } }
        }
    }
}
