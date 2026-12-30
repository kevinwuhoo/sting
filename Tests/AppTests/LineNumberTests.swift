import AppKit
import TestCorpus
import Testing
@testable import AppCore

@MainActor @Suite(.serialized) struct LineNumberTests {
    init() {
        useOwnSettings()
        DocumentWindowController.defaults = MemoryDefaults()
        TextSize.current = TextSize.actual
        Preference.lineNumbers.isOn = true
    }

    private static let long = String(repeating: "word ", count: 60)

    /// Goes through the rows on screen and counts the lines in the text, without the line index.
    private func expected(_ h: Harness) -> [(number: Int, row: NSRect)] {
        let view = h.editor.textView, layout = view.layoutManager!, text = view.string as NSString, origin = view.textContainerOrigin
        var numbers: [(Int, NSRect)] = []
        let glyphs = layout.glyphRange(forBoundingRect: view.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y), in: view.textContainer!)
        func number(at location: Int) -> Int { text.substring(to: location).utf16.count { $0 == 10 } + 1 }
        layout.enumerateLineFragments(forGlyphRange: glyphs) { row, _, _, range, _ in
            let start = layout.characterIndexForGlyph(at: range.location)
            if start == 0 || text.character(at: start - 1) == 10 { numbers.append((number(at: start), row.offsetBy(dx: 0, dy: origin.y))) }
        }
        let extra = layout.extraLineFragmentRect.offsetBy(dx: 0, dy: origin.y)
        if text.length == 0 || text.character(at: text.length - 1) == 10, extra.height > 0, extra.intersects(view.visibleRect) { numbers.append((number(at: text.length), extra)) }
        return numbers
    }

    private func check(_ h: Harness, _ step: String) {
        h.controller.window!.displayIfNeeded()
        let expected = expected(h), shown = h.editor.textView.lineNumbers.numbers(in: h.editor.textView.visibleRect)
        #expect(!shown.isEmpty && shown.map(\.number) == expected.map(\.number), "\(step)")
        for (number, row) in zip(shown, expected) {
            #expect(number.baseline > row.row.minY + row.row.height / 2 && number.baseline < row.row.maxY, "\(step): \(number) in \(row)")
        }
    }

    @Test func numbersMatchTheLines() async throws {
        let text = (1...300).map { $0 % 7 == 0 ? "\($0) \(Self.long)" : $0 % 5 == 0 ? "" : $0 == 3 ? "日本語 🙂" : $0 == 4 ? "\tcode" : "line \($0)" }.joined(separator: "\n")
        let h = try await Harness(text + "\n"), view = h.editor.textView, index = { h.editor.index }
        defer { h.close() }
        check(h, "at first")
        h.select(index().start(of: 2))
        view.insertNewline(nil)
        check(h, "a new line")
        h.type(Self.long)
        check(h, "a line that wraps")
        h.type("a\nb\n\nc")
        check(h, "several lines")
        h.select(index().start(of: 1), index().start(of: 5) - index().start(of: 1))
        view.deleteBackward(nil)
        check(h, "fewer lines")
        h.document.undoManager!.undo()
        check(h, "undo")
        h.editor.update(to: "# New\n\n" + h.editor.text)
        check(h, "another program")
        h.controller.makeTextBigger(nil)
        check(h, "bigger text")
        for fraction in [0.3, 0.7] {
            h.scrollEditor(to: fraction)
            check(h, "scrolled to \(fraction)")
        }
        h.controller.go(to: LinePlace("9999")!)
        check(h, "the empty last line")
        #expect(view.lineNumbers.numbers(in: view.visibleRect).last?.number == h.editor.lineCount)
        h.type("no newline at the end")
        check(h, "a last line with text")
        view.selectAll(nil)
        view.deleteBackward(nil)
        check(h, "nothing")
        #expect(view.lineNumbers.numbers(in: view.visibleRect).map(\.number) == [1])
    }

    /// The part of the gutter beside a line, as drawn: how far its darkest or lightest dot is from the background.
    private func contrast(_ h: Harness, line: Int) -> CGFloat {
        let view = h.editor.textView, area = NSRect(x: 0, y: h.editor.y(ofLine: Double(line)) + 1, width: view.textContainerOrigin.x, height: 15)
        let image = view.bitmapImageRepForCachingDisplay(in: area)!
        view.cacheDisplay(in: area, to: image)
        func level(_ x: Int, _ y: Int) -> CGFloat { image.colorAt(x: x, y: y)!.usingColorSpace(.deviceGray)!.whiteComponent }
        let background = level(0, 0)
        return (0..<image.pixelsWide).flatMap { x in (0..<image.pixelsHigh).map { abs(level(x, $0) - background) } }.max()!
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua]) func theCurrentLineStandsOut(appearance: NSAppearance.Name) async throws {
        let h = try await Harness("one\ntwo\n\nfour\n")
        defer { h.close(); Preference.lineNumbers.isOn = true }
        h.controller.window!.appearance = NSAppearance(named: appearance)
        for current in [1, 2, 3] {
            h.select(h.editor.index.start(of: current))
            for line in 1...3 where line != current { #expect(contrast(h, line: line) > 0.2 && contrast(h, line: line) < contrast(h, line: current) - 0.1) }
        }
        #expect(h.editor.textView.accessibilityValue() == h.editor.text)
        Preference.lineNumbers.isOn = false
        #expect(contrast(h, line: 1) == 0)
    }

    @Test func growsWithoutJumping() async throws {
        let h = try await Harness(String(repeating: "x\n", count: 998)), view = h.editor.textView
        defer { h.close() }
        let width = view.lineNumbers.width
        h.select(0)
        view.insertNewline(nil)
        view.insertNewline(nil)
        #expect(h.editor.lineCount == 1001 && view.lineNumbers.width == width)

        h.type(String(repeating: "y\n", count: 8_998)) // up to 9,999
        #expect(h.editor.lineCount == 9_999 && view.lineNumbers.width == width)
        h.scrollEditor(to: 0.5)
        let line = h.editor.visibleLines().lowerBound + 5
        h.select(h.editor.index.start(of: line))
        let top = h.editor.line(atY: h.editor.contentView.bounds.minY)
        view.insertNewline(nil)
        let wider = view.lineNumbers.width
        let now = h.editor.line(atY: h.editor.contentView.bounds.minY)
        #expect(wider > width && abs(now - top) < 0.2, "from \(top) to \(now)")
        check(h, "10,000 lines")
        view.deleteBackward(nil)
        #expect(h.editor.lineCount == 9_999 && view.lineNumbers.width == wider)
        view.insertNewline(nil)
        #expect(view.lineNumbers.width == wider)
    }

    @Test(arguments: [ScrollSync.Pane.editor, .preview]) func theSameLineStaysAtTheTop(leader: ScrollSync.Pane) async throws {
        Preference.lineNumbers.isOn = false
        let h = try await Harness(Corpus.mixed(bytes: 200_000)), view = h.editor.textView
        defer { h.close() }
        #expect(view.textContainerOrigin.x == 16 && !view.lineNumbers.isShown)
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: h.editor)
        h.scrollEditor(to: 0.4)
        try await h.panesAgree()
        if leader == .preview {
            h.preview.onUserInput()
            _ = try await h.js("scrollTo(0, 0.6 * document.documentElement.scrollHeight)")
            try await Task.sleep(for: .milliseconds(300))
            try await h.panesAgree()
        }
        func top() -> Double {
            _ = h.editor.line(atY: h.editor.contentView.bounds.minY) // a first look can still change the heights above
            return h.editor.line(atY: h.editor.contentView.bounds.minY)
        }
        func previewLine() async throws -> Double { h.pipeline.shown.line(for: try #require(await h.preview.position())) }
        let before = (top(), try await previewLine())
        for isOn in [true, false, true] {
            h.controller.toggleLineNumbers(nil)
            #expect(view.lineNumbers.isShown == isOn && (view.textContainerOrigin.x > 40) == isOn)
            #expect(Int(top()) == Int(before.0), "at once, \(isOn): from \(before.0) to \(top())")
            try await Task.sleep(for: .milliseconds(400)) // while TextKit looks at the rest
            let now = (top(), try await previewLine())
            #expect(abs(now.0 - before.0) < 1 && abs(now.1 - before.1) < 2.5, "\(isOn): from \(before) to \(now)")
        }
        check(h, "after the changes")
        #expect(h.controller.sync!.leader == leader)
    }

    @Test func theBarsMoveAlong() async throws {
        Preference.lineNumbers.isOn = false
        let h = try await Harness("Some words here\n\n| a | b |\n|---|---|\n| c | d |\n"), view = h.editor.textView
        defer { h.close() }
        h.controller.window!.makeFirstResponder(view)
        h.select(5, 5)
        view.selectionMade()
        try await h.until("the formatting bar") { view.isBarVisible }
        // A pane this narrow leaves the bar no room to move sideways, so ask where it would appear now.
        Preference.lineNumbers.isOn = true
        try await Task.sleep(for: .milliseconds(50))
        let moved = view.formatBar!.frame
        #expect(view.isBarVisible)
        view.hideBar()
        view.showBar()
        #expect(view.formatBar!.frame == moved)

        h.select((h.editor.text as NSString).range(of: "c").location)
        try await h.until("the table bar") { view.isTableBarVisible }
        for isOn in [false, true] {
            Preference.lineNumbers.isOn = isOn
            let x = h.editor.textRect(ofLine: 2).minX
            #expect((x > 40) == isOn)
            try await h.until("the table bar moves") { view.isTableBarVisible && abs(view.tableBar!.frame.minX - x) <= 1 }
        }
    }

    @Test func isThereFromTheStart() async throws {
        let file = try temporaryFolder().appending(path: "a.md")
        try Data(String(repeating: "x\n", count: 12_000).utf8).write(to: file)
        var early: (width: CGFloat, count: Int)?
        let h = try await Harness(contentsOf: file, beforePreview: { early = ($0.editor.textView.lineNumbers.width, $0.editor.textView.lineNumbers.numbers(in: $0.editor.textView.visibleRect).count) })
        defer { h.close() }
        #expect(early!.count > 10 && early!.width == h.editor.textView.lineNumbers.width)
        let small = try await Harness("x")
        defer { small.close() }
        #expect(small.editor.textView.lineNumbers.width < early!.width)
    }

    @Test func theMenuAndTheSettingsAgree() async throws {
        let h = try await Harness("x")
        defer { h.close(); SettingsWindow.shared?.close() }
        let view = MainMenu.make(recents: AppDelegate()).items.first { $0.title == "View" }!.submenu!
        let item = try #require(view.items.first { $0.title == "Line Numbers" })
        SettingsWindow.show()
        let box = try #require(SettingsWindow.shared?.checkboxes.first { $0.preference === Preference.lineNumbers }?.button)
        for isOn in [true, false, true] {
            #expect(h.controller.validateMenuItem(item) && item.state == (isOn ? .on : .off) && box.state == item.state)
            #expect(h.editor.textView.lineNumbers.isShown == isOn)
            if isOn { box.performClick(nil) } else { NSApp.sendAction(item.action!, to: h.controller, from: item) }
        }
    }
}
