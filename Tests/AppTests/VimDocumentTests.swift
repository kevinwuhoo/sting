import AppKit
import Testing
@testable import AppCore
@testable import PreviewCore

/// Vim keys in real windows: files, undo and the edited mark, several windows, the find bar, and turning them on and off.
@MainActor @Suite(.serialized) struct VimDocumentTests {
    init() {
        useOwnSettings()
        _ = ownFindPasteboard
        Preference.vimKeys.isOn = true
        VimPane.pasteboard = .withUniqueName()
    }

    /// Sends keys to the pane of a window, as `VimTyper` does.
    private func keys(_ keys: String, _ h: Harness) async throws { try await self.keys(keys, h.controller) }
    private func keys(_ keys: String, _ controller: DocumentWindowController) async throws {
        for name in VimTyper.split(keys) {
            VimTyper.send(name, to: controller.editor.textView)
            try await Task.sleep(for: .milliseconds(1)) // the end of the event
        }
    }

    private func file(_ text: String) throws -> URL {
        let url = try temporaryFolder().appending(path: "note.md")
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func savesAndClosesByCommand() async throws {
        let url = try file("one\r\ntwo\r\n"), h = try await Harness(contentsOf: url)
        defer { h.close() }
        try await keys("x:w<CR>", h)
        try await h.until("the file") { try String(contentsOf: url, encoding: .utf8) == "ne\r\ntwo\r\n" } // with its line endings
        try await h.until("no edited mark") { !h.document.isDocumentEdited }
        try await keys("x:q!<CR>", h) // cannot throw changes away, and says so
        #expect(h.controller.window!.isVisible && h.editor.textView.vim!.message.contains("Revert"))
        var savedText: String?
        VimPane.close = { _ in savedText = try? String(contentsOf: url, encoding: .utf8) }
        try await keys("x:wq<CR>", h)
        try await h.until("closed after saving") { savedText == "\r\ntwo\r\n" }
        #expect(try String(contentsOf: url, encoding: .utf8) == "\r\ntwo\r\n")
    }

    @Test func closesByCommandAsTheMenuDoes() async throws {
        let h = try await Harness("one\n")
        defer { h.close(); VimPane.close = { _ in } }
        var closed: [NSWindow] = []
        VimPane.close = { closed.append($0) }
        try await keys(":q<CR>", h)
        try await h.until("closed") { closed == [h.controller.window!] }
    }

    @Test func undoKeepsTheEditedMarkRight() async throws {
        let h = try await Harness(contentsOf: try file("one two\nthree\n"))
        defer { h.close() }
        try await keys("ciwX", h)
        #expect(h.document.isDocumentEdited) // already while typing
        try await keys("<Esc>jdd", h)
        #expect(h.editor.text == "X two\n" && h.document.isDocumentEdited)
        try await keys("uu", h)
        #expect(h.editor.text == "one two\nthree\n")
        try await h.until("no edited mark") { !h.document.isDocumentEdited }
        try await keys("<C-r>", h)
        #expect(h.editor.text == "X two\nthree\n" && h.document.isDocumentEdited)
        // Edit > Undo finds the pane, although the text view and the window have `undo:` too or not.
        let target = h.editor.textView.supplementalTarget(forAction: Selector(("undo:")), sender: nil) as? NSObject
        #expect(target is VimMenuTarget)
        target?.perform(Selector(("undo:")), with: nil)
        #expect(h.editor.text == "one two\nthree\n")
    }

    /// As the benchmark sends them, through AppKit's own key handling.
    @Test func keyEventsReachThePane() async throws {
        let h = try await Harness("one\ntwo\n"), view = h.editor.textView
        defer { h.close() }
        func press(_ keys: String) {
            for key in keys {
                view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: h.controller.window!.windowNumber, context: nil,
                                                    characters: String(key), charactersIgnoringModifiers: String(key), isARepeat: false, keyCode: key == "\u{1b}" ? 53 : 7)!)
            }
        }
        press("ixx")
        #expect(h.editor.text == "xxone\ntwo\n" && view.selectedRange().location == 2)
        press("\u{1b}jx")
        #expect(h.editor.text == "xxone\nto\n")
    }

    @Test func thePreviewFollows() async throws {
        let h = try await Harness("# One\n\ntwo\n\nthree\n")
        defer { h.close() }
        try await keys("dd:%s/t/T/g<CR>Goend<Esc>uggOnew<Esc>", h)
        try await h.settle()
        #expect(try await h.pageMatchesText())
    }

    @Test func windowsShareRegistersButNotModes() async throws {
        let a = try await Harness("one\n"), b = try await Harness("two\n")
        defer { a.close(); b.close() }
        try await keys("yyi", a)
        try await keys("p", b)
        #expect(b.editor.text == "two\none\n" && a.editor.textView.vim?.mode == .insert && b.editor.textView.vim?.mode == .normal)
        try await keys("x<Esc>", a)
        #expect(a.editor.text == "xone\n")
        a.close()
        try await keys("p", b)
        #expect(b.editor.text == "two\none\none\n")
    }

    @Test func turnsOnAndOffInAnOpenWindow() async throws {
        Preference.vimKeys.isOn = false
        let h = try await Harness("one\ntwo\n"), view = h.editor.textView, height = h.editor.contentView.frame.height
        defer { h.close(); Preference.vimKeys.isOn = true }
        #expect(view.vim == nil && VimEngine.made == nil)
        Preference.vimKeys.isOn = true
        #expect(view.vim != nil && h.editor.contentView.frame.height < height && h.editor.contentView.frame.maxY <= h.editor.bottomBar!.frame.minY)
        try await keys("dd/two<CR>vl", h)
        #expect(h.editor.text == "two\n" && view.vim?.mode == .visual)
        Preference.vimKeys.isOn = false
        #expect(view.vim == nil && VimEngine.made == nil && h.editor.bottomBar == nil && h.editor.contentView.frame.height == height)
        #expect(!view.subviews.contains { $0 is VimCaret } && view.insertionPointColor != .clear)
        h.select(0)
        h.type("x")
        #expect(h.editor.text == "xtwo\n")
        h.document.undoManager!.undo()
        #expect(h.editor.text == "two\n")
    }

    @Test func marksMatchesInViewUntilNoh() async throws {
        let h = try await Harness("one two one\n" + String(repeating: "\n", count: 300) + "one\n"), view = h.editor.textView
        defer { h.close() }
        func marks() -> [Int] {
            view.viewWillDraw()
            return (0..<h.editor.utf16Count).filter { view.layoutManager!.temporaryAttribute(.backgroundColor, atCharacterIndex: $0, effectiveRange: nil) != nil }
        }
        try await keys("/one<CR>", h)
        try await h.until("the marks") { marks() == [0, 1, 2, 8, 9, 10] } // not the one far below
        #expect(view.selectedRange().location == 8)
        FindRules(query: "two").share()
        let bar = FindBar(host: h.editor)
        h.editor.findBar = bar
        bar.open(replacing: false)
        try await h.until("the marks of Find") { marks() == [4, 5, 6] }
        h.editor.hideFindBar()
        try await h.until("the marks again") { marks() == [0, 1, 2, 8, 9, 10] }
        try await keys(":noh<CR>", h)
        try await h.until("no marks") { marks().isEmpty }
    }

    @Test func theLineBelowTheTextTakesTheKeyboard() async throws {
        let h = try await Harness("one\ntwo\n"), view = h.editor.textView, window = h.controller.window!, bar = try #require(view.vim?.bar)
        defer { h.close() }
        try await keys(":", h)
        #expect(bar.hasKeyboard)
        try await keys("s/one/X", h)
        #expect(h.editor.text == "one\ntwo\n" && bar.field.stringValue == "s/one/X")
        try await keys("<CR>", h)
        #expect(h.editor.text == "X\ntwo\n" && window.firstResponder === view)
        try await keys(":<Up>", h)
        #expect(bar.field.stringValue == "s/one/X")
        try await keys("<Esc>", h)
        #expect(window.firstResponder === view && !bar.hasKeyboard)
        try await keys("/two", h)
        window.makeFirstResponder(view) // a click in the text
        #expect(view.vim?.line == VimPane.Line.none && !bar.hasKeyboard)
        try await keys("x", h)
        #expect(h.editor.text == "\ntwo\n")
        try await keys(":%s/t/T/gc<CR>", h)
        #expect(bar.text.contains("replace with"))
        try await keys("y", h)
        #expect(h.editor.text == "\nTwo\n")
        try await keys(":registers<CR>", h)
        #expect(bar.frame.height > 40)
        try await keys("j", h)
        #expect(bar.frame.height < 30)
    }

    /// The same pane goes on with another text.
    @Test func startsAfreshWithAnotherFileInAFolderWindow() async throws {
        let f = try await FolderHarness(["a.md": "one two\n", "b.md": "three four\n"])
        defer { f.close() }
        await f.show("a.md")
        let pane = f.controller.editor.textView.vim!, bar = pane.bar
        f.controller.window!.makeFirstResponder(f.controller.editor.textView)
        try await keys("ciwX", f.controller)
        #expect(f.text == "X two\n" && pane.mode == .insert)
        await f.show("b.md")
        #expect(f.shown == "b.md" && f.onDisk("a.md") == "X two\n")
        #expect(f.controller.editor.textView.vim === pane && pane.bar === bar && pane.mode == .normal)
        try await keys("u", f.controller) // nothing to undo in this one
        #expect(f.text == "three four\n")
        try await keys("wx", f.controller)
        #expect(f.text == "three our\n")
        try await keys("u", f.controller)
        #expect(f.text == "three four\n")

        // A command that waits for more, or for its line, is given up.
        for unfinished in ["2d", ":s/three", "v"] {
            try await keys(unfinished, f.controller)
            await f.show(f.shown == "b.md" ? "a.md" : "b.md")
            #expect(pane.mode == .normal && pane.line == .none && pane.pendingKeys.isEmpty && pane.message.isEmpty, "\(unfinished)")
            #expect(bar?.hasKeyboard == false, "\(unfinished)")
            f.controller.window!.makeFirstResponder(f.controller.editor.textView)
            let text = f.text
            try await keys("0w", f.controller)
            #expect(f.text == text && f.controller.editor.textView.selectedRange().location == (text as NSString).range(of: " ").upperBound, "\(unfinished)")
        }
    }

    @Test func aChangeByAnotherProgramIsNotRepeated() async throws {
        let url = try file("one\ntwo\n"), h = try await Harness(contentsOf: url)
        defer { h.close() }
        try await keys("dd", h)
        try await keys(":w<CR>", h)
        try await h.until("saved") { !h.document.isDocumentEdited }
        try await Task.sleep(for: .milliseconds(50))
        try Data("three\ntwo\n".utf8).write(to: url)
        try await h.until("the change") { h.editor.text == "three\ntwo\n" }
        try await keys("gg.", h)
        #expect(h.editor.text == "two\n")
    }
}
