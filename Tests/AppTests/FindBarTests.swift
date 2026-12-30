import AppKit
import Testing
@testable import AppCore
@testable import PreviewCore

/// What can go wrong around the find bar, in the source, and with more than one bar.
@MainActor @Suite(.serialized) struct FindBarTests {
    typealias Finder = FindCountTests.Finder

    init() {
        _ = ownFindPasteboard
        precondition(NSPasteboard(name: .find).name != .find)
        NSPasteboard(name: .find).clearContents()
    }

    private func item(_ action: NSTextFinder.Action) -> NSMenuItem {
        let item = NSMenuItem(title: "", action: #selector(NSTextView.performFindPanelAction(_:)), keyEquivalent: "")
        item.tag = action.rawValue
        return item
    }

    private func press(_ title: String, in find: Finder) throws {
        let button = try #require(find.bar?.subviews.compactMap { $0 as? NSButton }.first { $0.title == title })
        #expect(button.isEnabled && !button.isHidden)
        button.sendAction(button.action, to: button.target) // performClick would stop the test process's run loop
    }

    private func focus(_ field: NSTextField, in h: Harness) throws -> NSTextView {
        h.controller.window!.makeFirstResponder(field)
        return try #require(field.currentEditor() as? NSTextView)
    }

    // MARK: The source

    @Test func selectionsStayVisibleWithoutTheBar() async throws {
        let h = try await Harness("one needle two")
        defer { h.close() }
        let view = h.editor.textView
        #expect(view.selectedTextAttributes[.backgroundColor] != nil)
        FindRules(query: "needle").share()
        view.performFindPanelAction(item(.nextMatch))
        try await h.until("the match") { view.selectedRange() == NSRange(location: 4, length: 6) }
        #expect(h.editor.findBar == nil && view.selectedTextAttributes[.backgroundColor] != nil)
        let find = Finder(h, .source)
        try await find.shows("1 of 1")
        find.perform(.hideFindInterface)
        h.select(0, 3)
        #expect(view.selectedTextAttributes[.backgroundColor] as? NSColor == h.editor.usualSelection[.backgroundColor] as? NSColor)
        #expect(view.selectedTextAttributes[.backgroundColor] != nil)
    }

    /// Words are told apart by a tokenizer, which is slow. Most places do not need it.
    @Test func wholeWordsAreFoundQuickly() throws {
        let text = String(repeating: "these letters were never here, except seven eleven\n", count: 20_000) as NSString
        var rules = FindRules(query: "e")
        rules.match = .fullWord
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        #expect(SourceMatches.find(rules, in: text, range: NSRange(location: 0, length: text.length), most: .max).isEmpty)
        #expect(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start < 3_000_000_000, "320,000 places; a tokenizer for each takes 15 s")
    }

    @Test(arguments: ["needle needle", "x", "two\nlines", "a\r\nb"]) func replacingAllKeepsThePlace(new: String) async throws {
        let line = "needle and more words\n"
        let h = try await Harness(String(repeating: line, count: 3000))
        defer { h.close() }
        let find = Finder(h, .source), text = h.editor.text, view = h.editor.textView
        try find.type("needle")
        try await find.shows("1 of 1,000+")
        find.perform(.showReplaceInterface)
        let caret = 1500 * line.utf16.count + 12 // in "more"
        h.select(caret)
        view.scrollRangeToVisible(view.selectedRange())
        try await Task.sleep(for: .milliseconds(50))
        let top = h.editor.visibleLines().lowerBound
        func rest() -> String { let s = h.editor.text as NSString; return s.substring(with: NSRange(location: view.selectedRange().location, length: 10)) }
        let here = rest()
        #expect(here.hasPrefix("ore"))

        try #require(find.bar).replacement.stringValue = new
        try press("All", in: find)
        try await find.shows("3,000 replaced")
        let clean = new.replacingOccurrences(of: "\r\n", with: "\n"), factor = clean.contains("\n") ? 2 : 1
        #expect(h.editor.text == text.replacingOccurrences(of: "needle", with: clean))
        #expect(rest() == here && h.editor.index.line(at: view.selectedRange().location) == 1500 * factor + factor - 1)
        #expect(abs(h.editor.visibleLines().lowerBound - top * factor) <= 2)

        for _ in 0..<2 {
            h.document.undoManager!.undo()
            #expect(h.editor.text == text)
            #expect(view.selectedRange() == NSRange(location: caret, length: 0), "not everything selected")
            #expect(abs(h.editor.visibleLines().lowerBound - top) <= 2)
            h.document.undoManager!.redo()
            #expect(h.editor.text != text && rest() == here && view.selectedRange().length == 0)
        }
    }

    @Test func undoInTheBarBringsTheTextBack() async throws {
        let h = try await Harness("cat cat")
        defer { h.close() }
        let find = Finder(h, .source), bar = try #require(find.bar)
        find.perform(.showReplaceInterface)
        try find.type("cat")
        try await find.shows("1 of 2")
        let editor = try focus(bar.replacement, in: h)
        editor.insertText("dog", replacementRange: editor.selectedRange())
        try press("All", in: find)
        try await h.until("replaced") { h.editor.text == "dog dog" }
        try await h.until("undo is ready") { (h.controller.window!.firstResponder as? NSView)?.undoManager === h.document.undoManager }
        h.controller.window!.firstResponder!.undoManager!.undo()
        #expect(h.editor.text == "cat cat" && bar.replacement.stringValue == "dog")
        // Typing here again is undone here.
        editor.insertText("s", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(editor.undoManager !== h.document.undoManager && editor.undoManager?.canUndo == true)
        #expect(h.document.undoManager!.canRedo)
    }

    /// Closing the bar or typing in it used to stop the search, and only what it had found was replaced.
    @Test(arguments: [true, false]) func replacesAllOrNothing(closes: Bool) async throws {
        let count = 200_000, h = try await Harness(String(repeating: "a needle\n", count: count))
        defer { h.close() }
        let find = Finder(h, .source)
        find.perform(.showReplaceInterface)
        try find.type("needle")
        await find.bar!.finish()
        find.bar!.replacement.stringValue = "pin"
        try press("All", in: find)
        try await Task.sleep(for: .milliseconds(10))
        if closes { find.perform(.hideFindInterface) } else { try find.type("else") }
        try await h.until("all replaced", .seconds(10)) { h.editor.text.hasSuffix("a pin\n") }
        #expect(h.editor.text == String(repeating: "a pin\n", count: count))
    }

    @Test func undoInTheBarLeavesOtherEditsAlone() async throws {
        let h = try await Harness("some words")
        defer { h.close() }
        let find = Finder(h, .source), document = h.document.undoManager!
        find.perform(.showReplaceInterface)
        func undoesDocument() throws -> Bool { try find.editor().undoManager === document }
        for title in ["Replace", "All"] {
            try find.type("nothere")
            try press(title, in: find)
            await find.bar!.finish()
            #expect(try !undoesDocument(), "nothing was replaced")
        }
        func replace() async throws {
            try find.type("some")
            find.bar!.replacement.stringValue = "some"
            try press("All", in: find)
            try await h.until("replaced") { try undoesDocument() }
        }
        try await replace()
        find.perform(.hideFindInterface)
        find.perform(.showFindInterface)
        #expect(try !undoesDocument(), "the bar was closed")
        try await replace()
        h.controller.window!.makeFirstResponder(h.editor.textView)
        h.type("x")
        #expect(try !undoesDocument(), "the text was edited since")
    }

    @Test func replacingAllWaitsForTheInputMethod() async throws {
        let h = try await Harness("cat cat")
        defer { h.close() }
        let find = Finder(h, .source)
        find.perform(.showReplaceInterface)
        try find.type("cat")
        await find.bar!.finish()
        h.editor.textView.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 7, length: 0))
        h.document.undoManager!.removeAllActions()
        h.document.updateChangeCount(.changeCleared)
        find.bar!.replacement.stringValue = "dog"
        try press("All", in: find)
        await find.bar!.finish()
        #expect(h.editor.text == "cat catk" && !h.document.undoManager!.canUndo && !h.document.isDocumentEdited)
    }

    @Test func goesBackwardsThroughOverlappingMatches() async throws {
        let h = try await Harness(String(repeating: "a", count: 25_001))
        defer { h.close() }
        FindRules(query: "aa").share()
        var wanted = 24_998
        h.select(25_001)
        for _ in 0..<5 {
            h.editor.textView.performFindPanelAction(item(.previousMatch))
            try await h.until("match at \(wanted)") { h.editor.textView.selectedRange() == NSRange(location: wanted, length: 2) }
            wanted -= 2
        }
    }

    @Test func followsTextThatIsBeingComposed() async throws {
        let h = try await Harness("0123456789 needle a needle b needle")
        defer { h.close() }
        let find = Finder(h, .source), view = h.editor.textView
        try find.type("needle")
        try await find.shows("1 of 3")
        h.controller.window!.makeFirstResponder(view)
        view.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 0, length: 10))
        #expect(view.hasMarkedText())
        find.perform(.nextMatch)
        try await h.until("the first") { view.selectedRange() == NSRange(location: 2, length: 6) }
    }

    // MARK: Several bars

    @Test func aSecondWindowLeavesTheKeyboardOfTheFirst() async throws {
        let a = try await Harness("needle one"), b = try await Harness("needle two")
        defer { a.close(); b.close() }
        let first = Finder(a, .source)
        try first.type("needle")
        let editor = try first.editor()
        let second = Finder(b, .source)
        try second.type("two")
        #expect(a.controller.window!.firstResponder === editor && b.controller.window!.firstResponder !== editor)
        #expect(try first.field().currentEditor() === editor)
        // And from one pane to the other.
        let preview = Finder(a, .preview)
        try preview.type("one")
        try await preview.shows("1 of 1")
        #expect(try first.field().stringValue != "" && a.controller.window!.firstResponder === preview.editor())
    }

    @Test func optionsReachEveryBar() async throws {
        let a = try await Harness("needle Needle"), b = try await Harness("needle Needle")
        defer { a.close(); b.close() }
        let first = Finder(a, .source), second = Finder(b, .source), preview = Finder(b, .preview)
        for find in [first, second, preview] {
            try find.type("needle")
            try await find.shows("1 of 2")
        }
        try second.choose(ignoresCase: false, "Contains")
        for find in [first, second, preview] {
            try await find.shows("1 of 1")
            #expect(try find.field().searchMenuTemplate?.items[0].state == .off)
        }
        // Another app changes them.
        var rules = FindRules(query: "needle")
        rules.ignoresCase = true
        rules.share()
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        for find in [first, second, preview] {
            try await find.shows("1 of 2")
            #expect(try find.field().searchMenuTemplate?.items[0].state == .on)
        }
    }

    @Test func optionsKeepTheSharedText() async throws {
        let h = try await Harness("needle")
        defer { h.close() }
        let find = Finder(h, .source)
        try find.type("needle")
        try await find.shows("1 of 1")
        try find.type("")
        try find.choose(ignoresCase: false, "Contains")
        #expect(FindRules.sharedQuery == "needle" && !FindRules().ignoresCase)
    }

    @Test(arguments: FindCountTests.Pane.allCases) func clearingWorksWithTheKeyboardElsewhere(pane: FindCountTests.Pane) async throws {
        let h = try await Harness("needle needle")
        defer { h.close() }
        let find = Finder(h, pane)
        try find.type("needle")
        try await find.shows("1 of 2")
        h.controller.window!.makeFirstResponder(pane == .source ? h.editor.textView : h.preview)
        let field = try find.field(), button = try #require((field.cell as? NSSearchFieldCell)?.cancelButtonCell)
        NSApp.sendAction(try #require(button.action), to: button.target, from: field)
        try await find.shows("")
        #expect(field.stringValue.isEmpty)
        #expect(find.bar!.subviews.contains { $0 is NSSegmentedControl && !($0 as! NSSegmentedControl).isEnabled })
    }

    // MARK: The preview

    /// Drawing formulas makes the page forget what it has counted.
    @Test func countsWhileFormulasAreDrawn() async throws {
        let text = (0..<300).map { "needle $x_{\($0)}$\n\n" }.joined() + (0..<8000).map { "Paragraph \($0)\n\n" }.joined()
        let h = try await Harness(text)
        defer { h.close() }
        let find = Finder(h, .preview)
        try find.type("needle")
        // Forget in the middle of counting, as often as drawing would.
        try await h.until("a count", .seconds(8)) { find.label == "1 of 300" }
    }

    @Test func asksAgainWhenThereIsNoCount() async throws {
        final class Host: FindHost {
            var findBar: FindBar?, asked = 0
            let isFindBarVisible = true, canReplace = false, isLocked = false, drawsLineBelowFindBar = false, canFind = true, hasSelection = false
            var documentUndoManager: UndoManager? { nil }
            func showFindBar() {}
            func hideFindBar() {}
            func findBarHeightChanged() {}
            func searchChanged() {}
            func willFind() {}
            func refuseEdit() {}
            func selectFirst(_ rules: FindRules?) async {}
            func selectNext(_ rules: FindRules, backwards: Bool) async {}
            func shareSelection() {}
            func replaceSelected(_ rules: FindRules, with text: String) async -> Bool { false }
            func replaceAll(_ rules: FindRules, with text: String) async -> Int? { nil }
            func count(_ rules: FindRules) async -> FindCount? {
                asked += 1
                return asked < 3 ? nil : FindCount(index: 1, total: 5)
            }
        }
        FindRules(query: "needle").share()
        let host = Host(), bar = FindBar(host: host)
        bar.readShared()
        for _ in 0..<200 where bar.countLabel.stringValue != "1 of 5" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(bar.countLabel.stringValue == "1 of 5")
    }

    // MARK: Room

    @Test func fitsTheNarrowestPanes() async throws {
        let h = try await Harness("needle")
        defer { h.close() }
        let bar = try #require(Finder(h, .source).bar)
        for replaces in [false, true] {
            if replaces { h.editor.textView.performFindPanelAction(item(.showReplaceInterface)) }
            for width in stride(from: 180.0, through: 420, by: 10) {
                bar.setFrameSize(NSSize(width: width, height: bar.fullHeight))
                bar.layoutSubtreeIfNeeded()
                let seen = bar.subviews.filter { !$0.isHidden }
                for (i, one) in seen.enumerated() {
                    #expect(bar.bounds.contains(one.frame), "\(width) \(one)")
                    if let button = one as? NSButton, !button.title.isEmpty { #expect(button.frame.width >= button.intrinsicContentSize.width - 1, "\(width) \(button.title) \(button.frame.width) of \(button.intrinsicContentSize.width)") }
                    for other in seen[(i + 1)...] { #expect(!one.frame.intersects(other.frame), "\(width) \(one) \(other)") }
                }
                #expect(bar.field.frame.width >= 40 && (!replaces || bar.replacement.frame.width >= 40), "\(width)")
            }
        }
    }
}
