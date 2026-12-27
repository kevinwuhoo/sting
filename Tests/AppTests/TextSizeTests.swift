import AppKit
import MarkdownCore
import TestCorpus
import Testing
@testable import AppCore

@MainActor @Suite(.serialized) struct TextSizeTests {
    init() {
        DocumentWindowController.defaults = MemoryDefaults()
        TextSize.current = TextSize.actual
    }

    /// The sizes of all fonts in the text, after AppKit has replaced those that lack a character.
    private func sizes(_ h: Harness) -> Set<Double> {
        let storage = h.editor.textView.textStorage!, all = NSRange(location: 0, length: storage.length)
        storage.ensureAttributesAreFixed(in: all)
        var sizes: Set<Double> = []
        storage.enumerateAttribute(.font, in: all) { font, _, _ in sizes.insert(Double((font as? NSFont)?.pointSize ?? 0)) }
        return sizes
    }
    private func zoom(_ h: Harness) async throws -> Double {
        let size = try await h.js("return innerWidth") as! Double
        return h.preview.frame.width / size
    }
    private func previewLine(_ h: Harness) async throws -> Double { h.pipeline.shown.line(for: try #require(await h.preview.position())) }
    private func rowHeight(_ h: Harness) -> CGFloat { h.editor.textRect(ofLine: 0).height }

    /// The user starts to drag the scroller.
    private func takeEditor(_ h: Harness) { NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: h.editor) }

    private func press(_ key: String, shift: Bool = false, code: UInt16, in menu: NSMenu, _ h: Harness) -> Bool {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? [.command, .shift] : .command, timestamp: 0,
                                     windowNumber: h.controller.window!.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!
        return menu.performKeyEquivalent(with: event)
    }

    @Test func menuItemsKeysAndLimits() async throws {
        let h = try await Harness("# Title\n\ntext\n")
        defer { h.close() }
        let view = MainMenu.make(recents: AppDelegate()).items.first { $0.title == "View" }!.submenu!
        let items = view.items.filter { $0.title.contains("Text") || $0.title == "Actual Size" }
        #expect(items.filter { !$0.isHidden }.map(\.title) == ["Actual Size", "Make Text Bigger", "Make Text Smaller"])
        for item in items { item.target = h.controller } // no window is key in a test
        func enabled() -> [Bool] { items.filter { !$0.isHidden }.map(h.controller.validateMenuItem) }

        #expect(enabled() == [false, true, true])
        #expect(press("=", code: 24, in: view, h) && TextSize.current == 14)
        #expect(press("+", shift: true, code: 24, in: view, h) && TextSize.current == 16)
        #expect(enabled() == [true, true, true])
        #expect(press("-", code: 27, in: view, h) && TextSize.current == 14)
        #expect(press("0", code: 29, in: view, h) && TextSize.current == 13)
        for _ in 0..<20 { h.controller.makeTextBigger(nil) }
        #expect(TextSize.current == TextSize.steps.last && enabled() == [true, false, true])
        for _ in 0..<20 { h.controller.makeTextSmaller(nil) }
        #expect(TextSize.current == TextSize.steps.first && enabled() == [true, true, false])
    }

    @Test func appliesToEveryWindowAndIsRemembered() async throws {
        let a = try await Harness("# Title\n\ntext\n"), b = try await Harness("")
        defer { a.close(); b.close() }
        let height = rowHeight(a)
        a.controller.makeTextBigger(nil)
        a.controller.makeTextBigger(nil)
        for h in [a, b] {
            #expect(h.editor.textView.font?.pointSize == 16 && (h.editor.textView.typingAttributes[.font] as? NSFont)?.pointSize == 16)
            try await h.until("zoom") { try await abs(zoom(h) - 16 / 13.0) < 0.01 }
        }
        #expect(rowHeight(a) > height * 1.15)
        b.type("x")
        #expect(sizes(a) == [16] && sizes(b) == [16])

        TextSize.current = TextSize.actual
        TextSize.current = TextSize.saved // as the next launch does
        #expect(TextSize.current == 16)
        var early: (CGFloat, Set<Double>)?
        let file = try temporaryFolder().appending(path: "a.md")
        try Data("# Title\n\ntext\n".utf8).write(to: file)
        let c = try await Harness(contentsOf: file, beforePreview: { early = (rowHeight($0), sizes($0)) })
        defer { c.close() }
        #expect(early?.0 == rowHeight(a) && early?.1 == [16])
        #expect(try await abs(zoom(c) - 16 / 13.0) < 0.01)
    }

    @Test func takesTheNearestStepOfAStrangeSetting() {
        for (saved, size) in [(0.0, 13.0), (-5, 13), (1, 10), (17.2, 18), (900, 28), (.nan, 13)] {
            DocumentWindowController.defaults.set(saved, forKey: "textSize")
            #expect(TextSize.saved == size)
        }
    }

    @Test func isNotAnEditAndKeepsSelectionAndColours() async throws {
        let h = try await Harness("# Title\n\nSome **bold** text and 日本語 🙂\n")
        defer { h.close() }
        let text = h.editor.text, bold = (text as NSString).range(of: "bold")
        #expect(sizes(h) == [13])
        h.select(bold.location, bold.length)
        let edits = h.editor.editCount, generation = h.pipeline.generation
        h.controller.makeTextBigger(nil)
        #expect(sizes(h) == [14])
        #expect(h.editor.textView.selectedRange() == bold && h.editor.text == text)
        #expect(h.editor.editCount == edits && h.pipeline.generation == generation)
        #expect(h.document.undoManager?.canUndo == false && !h.document.isDocumentEdited)
        try await Task.sleep(for: .milliseconds(50)) // AppKit counts changes a little later
        #expect(!h.document.isDocumentEdited)
        #expect(h.editor.color(at: 2) == SyntaxTheme.colors[.heading] && h.editor.color(at: bold.location) == SyntaxTheme.colors[.strong])
    }

    /// Undo keeps the old text together with its font.
    @Test func undoAndRedoBringBackTextInTheNewSize() async throws {
        let original = "one 日本語 two\n\n- item\n\nthree four\n"
        let h = try await Harness(original)
        defer { h.close() }
        let undo = h.document.undoManager!
        undo.groupsByEvent = false
        func step(_ change: () -> Void) { undo.beginUndoGrouping(); change(); h.editor.textView.breakUndoCoalescing(); undo.endUndoGrouping() }

        _ = sizes(h)
        step { // two places in one step
            h.select(0, 9); h.type("")
            h.select((h.editor.text as NSString).range(of: "four").location, 4); h.type("4")
        }
        step { h.select((h.editor.text as NSString).range(of: "three").location, 5); h.editor.textView.apply(.bold) }
        let last = h.editor.text
        h.controller.makeTextBigger(nil)
        undo.undo(); undo.undo()
        #expect(h.editor.text == original && sizes(h) == [14])
        h.controller.makeTextBigger(nil)
        undo.redo(); undo.redo()
        #expect(h.editor.text == last && sizes(h) == [16])
        undo.undo(); undo.undo()
        #expect(h.editor.text == original && sizes(h) == [16])
        try await h.settle()
        #expect(try await h.pageMatchesText())
    }

    @Test func newTextHasTheNewSize() async throws {
        let h = try await Harness("- one\n")
        defer { h.close() }
        h.controller.makeTextSmaller(nil)
        h.select(5)
        h.editor.textView.insertNewline(nil) // the typing help
        #expect(h.editor.text == "- one\n- \n")
        h.type("two")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("pasted\r\n日本", forType: .string)
        #expect(h.editor.textView.readSelection(from: board, type: .string))
        h.editor.update(to: h.editor.text + "from disk 語\n")
        #expect(sizes(h) == [12])
    }

    @Test func compositionSurvives() async throws {
        let h = try await Harness("text ")
        defer { h.close() }
        h.select(5)
        h.editor.textView.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        h.controller.makeTextBigger(nil)
        #expect(h.editor.isComposing && h.editor.textView.markedRange() == NSRange(location: 5, length: 2))
        h.type("日本")
        #expect(!h.editor.isComposing && h.editor.text == "text 日本" && sizes(h) == [14])
    }

    @Test(arguments: [ScrollSync.Pane.editor, .preview], [true, false]) func thePlaceBeingReadStays(leader: ScrollSync.Pane, synced: Bool) async throws {
        let h = try await Harness(Corpus.mixed(bytes: 200_000))
        defer { h.close() }
        takeEditor(h)
        h.scrollEditor(to: 0.4)
        try await h.panesAgree()
        if !synced { h.controller.toggleSyncScrolling(nil) }
        if leader == .preview {
            h.preview.onUserInput()
            _ = try await h.js("scrollTo(0, 0.7 * document.documentElement.scrollHeight)")
            if synced { try await h.panesAgree() } else { try await Task.sleep(for: .milliseconds(200)) }
        } else if !synced {
            takeEditor(h)
            h.scrollEditor(to: 0.7)
        }
        let lines = (h.editor.heldLine ?? h.editor.syncLine, try await previewLine(h))
        #expect(synced == (abs(lines.0 - lines.1) < 4))

        func check(_ step: String) async throws {
            try await h.until("the same place after \(step)") { try await abs(previewLine(h) - lines.1) < 2.5 }
            try await Task.sleep(for: .milliseconds(500)) // while heights are measured
            let now = (h.editor.syncLine, try await previewLine(h))
            #expect(abs(now.0 - lines.0) < 1.5 && abs(now.1 - lines.1) < 2.5, "\(step): from \(lines) to \(now)")
        }
        for _ in 0..<3 { h.controller.makeTextBigger(nil) } // without waiting
        try await check("bigger")
        for _ in 0..<5 { h.controller.makeTextSmaller(nil); try await Task.sleep(for: .milliseconds(30)) }
        try await check("smaller")
        h.controller.makeTextActualSize(nil)
        try await check("actual size")
        #expect(h.controller.sync!.leader == leader)
    }

    @Test(arguments: [10.0, 11, 16, 28]) func thePreviewWorksAsUsual(size: Double) async throws {
        let h = try await Harness(Corpus.mixed(bytes: 200_000))
        defer { h.close() }
        TextSize.change(to: size)
        try await h.until("zoom") { try await abs(zoom(h) - TextSize.zoom) < 0.01 }
        try await h.pageHeightIsExact(after: "zoom")
        let share = try await h.js("""
            const groups = [...document.querySelector('main').children];
            return groups.filter(g => !g.firstChild.checkVisibility({ contentVisibilityAuto: true })).length / groups.length;
            """) as! Double
        #expect(share > 0.6, "only \(share) skipped")
        #expect(try await h.js("return document.querySelectorAll('main > .loose').length") as? Int == 0)

        h.preview.onUserInput()
        for fraction in [0.3, 1, 0.6, 0] {
            _ = try await h.js("scrollTo(0, \(fraction) * document.documentElement.scrollHeight)")
            try await h.until("editor follows to \(fraction)") {
                let line = try await previewLine(h)
                switch fraction {
                case 0: return h.editor.syncLine == 0
                case 1: return h.editor.syncLine == Double(h.editor.lineCount)
                default: return h.editor.syncLine > 1 && abs(line - h.editor.syncLine) < 2.5
                }
            }
        }
        takeEditor(h)
        for fraction in [0.5, 1] {
            h.editor.contentView.scroll(to: NSPoint(x: 0, y: fraction * (h.editor.textView.frame.height - h.editor.contentView.bounds.height)))
            try await h.until("preview follows to \(fraction)") { try await abs(previewLine(h) - h.editor.syncLine) < 2.5 && h.editor.syncLine > 1 }
        }
    }

    @Test func reloadsAndCrashesKeepTheSizeAndPlace() async throws {
        let h = try await Harness(Corpus.mixed(bytes: 100_000))
        defer { h.close() }
        takeEditor(h)
        h.scrollEditor(to: 0.5)
        try await h.panesAgree()
        let line = h.editor.syncLine
        for step in ["reload", "crash", "size during a reload"] {
            switch step {
            case "reload": h.pipeline.allowsRemoteImages = true; h.controller.makeTextBigger(nil)
            case "crash": h.preview.perform(NSSelectorFromString("_killWebContentProcessAndResetState"))
                try await h.until("new page") { h.pipeline.shownGeneration < 0 }
            default: h.pipeline.reload(); h.controller.makeTextBigger(nil); h.controller.makeTextBigger(nil)
            }
            try await h.settle()
            try await h.until("size and place after \(step)") {
                let now = try await (zoom(h), previewLine(h))
                return abs(now.0 - TextSize.zoom) < 0.01 && abs(now.1 - line) < 2.5 && abs(h.editor.syncLine - line) < 1.5
            }
        }
        #expect(TextSize.current == 18)
    }
}
