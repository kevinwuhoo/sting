import AppKit
import Testing
@testable import AppCore
@testable import SourceEditing

/// Vim's keys in the real source pane, from the key's event to the text.
@MainActor @Suite struct VimKeysTests {
    private static let lines = "one two three\nfour five six\nseven eight\n"

    @Test(arguments: [
        // keys, text, caret
        ("jl", nil, 15), ("we", nil, 6), ("$", nil, 12), ("$0", nil, 0), ("G", nil, 40), ("2G", nil, 14), ("Ggg", nil, 0), ("/five<CR>", nil, 19), ("/s[a-z]v<CR>", nil, 28),
        ("x", "ne two three\nfour five six\nseven eight\n", 0), ("3x", " two three\nfour five six\nseven eight\n", 0),
        ("dd", "four five six\nseven eight\n", 0), ("yyp", "one two three\none two three\nfour five six\nseven eight\n", 14),
        ("wciwTWO<Esc>", "one TWO three\nfour five six\nseven eight\n", 6), ("ciwX<Esc>jb.", "X two X\nfour five six\nseven eight\n", 6),
        ("vlld", " two three\nfour five six\nseven eight\n", 0), ("Vjd", "seven eight\n", 0), ("3ix<Esc>", "xxxone two three\nfour five six\nseven eight\n", 2),
        ("<C-v>jjIx<Esc>", "xone two three\nxfour five six\nxseven eight\n", 0), ("Rxyz<Esc>", "xyz two three\nfour five six\nseven eight\n", 2),
        ("qaxjq@a", "ne two three\nour five six\nseven eight\n", 26), ("maGdd`ax", "ne two three\nfour five six\nseven eight", 0),
        ("ohello<CR>you<Esc>", "one two three\nhello\nyou\nfour five six\nseven eight\n", 22), (":2d<CR>", "one two three\nseven eight\n", 0),
        (":%s/e/E/g<CR>", "onE two thrEE\nfour fivE six\nsEvEn Eight\n", 34), (":g/five/d<CR>", "one two three\nseven eight\n", 0), (":sort<CR>", "\nfour five six\none two three\nseven eight", 40),
        ("dw.", "three\nfour five six\nseven eight\n", 0), ("yiwwviwp", "one one three\nfour five six\nseven eight\n", 6), ("~", "One two three\nfour five six\nseven eight\n", 1),
        ("\"ayw\"ap", "oone ne two three\nfour five six\nseven eight\n", 4), ("i<C-o>D<Esc>", "\nfour five six\nseven eight\n", 0), ("J", "one two three four five six\nseven eight\n", 13),
    ] as [(String, String?, Int)]) func editsAndMoves(keys: String, text: String?, caret: Int) {
        let t = VimTyper(Self.lines).keys(keys)
        defer { t.close() }
        #expect(t.text == text ?? Self.lines && t.caret == caret && t.mode == .normal, "\(t.text.debugDescription) at \(t.caret)")
        // What the app keeps about the text went along.
        let fresh = EditorView()
        fresh.load(t.text)
        #expect((0..<t.editor.index.count).map { t.editor.index.start(of: $0) } == (0..<fresh.index.count).map { fresh.index.start(of: $0) })
    }

    @Test func emptyDocumentsAndLastLinesWithoutANewline() {
        for (text, keys, want) in [("", "x", ""), ("", "dd", ""), ("", "ihi<Esc>", "hi"), ("", "p", ""), ("", "jkhlwbG", ""), ("a", "x", ""), ("a\nb", "Gdd", "a"), ("a\nb", "Gox<Esc>", "a\nb\nx"),
                                   ("a\nb", "GyyP", "a\nb\nb"), ("a\nb", "jp", "a\nb"), ("\n", "dd", ""), ("a\n", "GOx<Esc>", "a\nx\n")] {
            VimEngine.discard()
            let t = VimTyper(text).keys(keys)
            #expect(t.text == want, "\(keys) in \(text.debugDescription) gave \(t.text.debugDescription)")
            t.close()
        }
    }

    @Test func emojiAndOtherPairsStayWhole() {
        let t = VimTyper("a😀b é 👩‍👩‍👧 z\n")
        defer { t.close() }
        t.keys("lx")
        #expect(t.text == "ab é 👩‍👩‍👧 z\n")
        t.keys("u0ii<BS><Esc>")
        t.view.setSelectedRange(NSRange(location: 3, length: 0))
        t.keys("i<BS><Esc>")
        #expect(t.text == "ab é 👩‍👩‍👧 z\n")
        t.keys("$r😀<Esc>")
        #expect(t.text.hasSuffix(" z\n"))
    }

    @Test func motionsFollowWrappedRows() {
        let t = VimTyper(String(repeating: "word ", count: 100) + "\nend\n")
        defer { t.close() }
        t.keys("gj")
        let row = t.caret
        #expect(row > 10 && row < 200)
        t.keys("g$")
        #expect(t.caret > row && t.caret < 2 * row + 5)
        t.keys("g0")
        #expect(abs(t.caret - row) < 6)
        t.keys("j")
        #expect(t.editor.index.line(at: t.caret) == 1)
    }

    @Test func modesShowInTheBarAndTheCursor() throws {
        let t = VimTyper(Self.lines), bar = try #require(t.pane.bar)
        defer { t.close() }
        #expect(bar.text == "Normal" && t.pane.caret.superview === t.view)
        let block = t.pane.caret.marks
        #expect(block.count == 1 && block[0].rect.width > 4 && block[0].rect.height > 10 && !block[0].isLine)
        for (keys, mode, name) in [("i", VimMode.insert, "Insert"), ("<Esc>", .normal, "Normal"), ("v", .visual, "Visual"), ("V", .visualLine, "Visual line"),
                                   ("<C-v>", .visualBlock, "Visual block"), ("<Esc>", .normal, "Normal"), ("R", .replace, "Replace"), ("<Esc>", .normal, "Normal")] {
            t.keys(keys)
            #expect(t.mode == mode && bar.text == name)
            #expect((t.pane.caret.superview == nil) == (mode == .insert))
        }
        t.keys("R")
        #expect(t.pane.caret.marks.first?.isLine == true)
        t.keys("<Esc>2d")
        #expect(t.pane.pendingKeys == "2d")
        t.keys("<Esc>qa")
        #expect(bar.text.contains("recording"))
        t.keys("q")
        #expect(bar.text == "Normal" && t.pane.pendingKeys == "")
        t.keys("<C-v>jjI")
        #expect(t.pane.caret.marks.count == 3)
        t.keys("<Esc>")
        #expect(!t.pane.caret.isAccessibilityElement())
    }

    /// With an engine and a pasteboard of its own, because the registers hold what other tests left.
    @Test func aMessageOfSeveralLinesGetsTheRoomForAllOfThem() throws {
        VimPane.pasteboard = .withUniqueName()
        let t = VimTyper(Self.lines, engine: VimEngine()), bar = try #require(t.pane.bar)
        defer { t.close() }
        t.keys("yy\"ayy\"byy:registers<CR>")
        #expect(bar.text.contains("Registers") && bar.text.split(separator: "\n").count == 6 && bar.frame.height > 80 && bar.showsAllOfItsText)
        t.keys("<Esc>")
        #expect(bar.text == "Normal" && bar.frame.height < 30)
    }

    /// Nothing sets the source so yet, but whatever else edits asks the text view first, and so does this.
    @Test func aTextThatMayNotBeChangedStaysAsItIs() {
        let t = VimTyper("one two\nthree\n")
        defer { t.close() }
        t.keys("x")
        t.view.isEditable = false
        for keys in ["x", "dd", "p", "ix<Esc>", ":s/two/2/<CR>", "J", "~", "rX", "cwz<Esc>", ">>", "ODD<Esc>", "u", "<C-r>", ".", "Vd", ":%d<CR>", ":g/e/d<CR>", ":sort<CR>", "qaxq@a"] {
            t.keys(keys)
            #expect(t.text == "ne two\nthree\n" && t.mode == .normal, "\(keys)")
        }
        t.keys("x")
        #expect(t.pane.message == "This document can’t be changed.")
        t.keys("l") // moving is fine, and says nothing
        #expect(t.pane.message.isEmpty)
        let menu = NSMenuItem(title: "", action: Selector(("undo:")), keyEquivalent: "")
        #expect((t.view.supplementalTarget(forAction: menu.action!, sender: nil) as? VimMenuTarget)?.validateMenuItem(menu) == false)
        t.view.isEditable = true
        t.keys("ggxu")
        #expect(t.text == "ne two\nthree\n")
        t.keys("u")
        #expect(t.text == "one two\nthree\n")
    }

    @Test func blocksAreSeveralSelections() {
        let t = VimTyper("abcd\nabcd\nabcd\n").keys("l<C-v>jjl")
        defer { t.close() }
        #expect(t.view.selectedRanges.map(\.rangeValue) == [NSRange(location: 1, length: 2), NSRange(location: 6, length: 2), NSRange(location: 11, length: 2)])
        t.keys("d")
        #expect(t.text == "ad\nad\nad\n")
    }

    @Test func aSelectionMadeWithTheMouseIsVisualMode() {
        let t = VimTyper(Self.lines).keys("l")
        defer { t.close() }
        t.pane.pointerPressed()
        t.view.setSelectedRange(NSRange(location: 4, length: 3))
        t.pane.pointerReleased()
        #expect(t.mode == .visual && t.view.selectedRange() == NSRange(location: 4, length: 3))
        t.keys("d")
        #expect(t.text == "one  three\nfour five six\nseven eight\n" && t.mode == .normal)
    }

    @Test func aSelectionMadeWithAShortcutIsVisualMode() async throws {
        let t = VimTyper(Self.lines, engine: VimEngine()).keys("l") // another test discards the shared one
        defer { t.close() }
        t.view.selectAll(nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(t.mode == .visual)
        t.keys("d")
        #expect(t.text == "" && t.mode == .normal)
        t.keys("u")
        #expect(t.text == Self.lines)
    }

    /// The bar comes up after a selection with the mouse, and its buttons work on what Vim has selected.
    @Test func formattingWorksOnAVisualSelection() {
        let t = VimTyper(Self.lines).keys("wviw")
        defer { t.close() }
        #expect(t.view.selectedRange() == NSRange(location: 4, length: 3))
        let item = NSMenuItem()
        item.tag = Format.bold.rawValue
        t.view.applyFormat(item)
        t.endEvent()
        #expect(t.text.hasPrefix("one **two** three"))
        t.keys("<Esc>u")
        #expect(t.text == Self.lines && t.mode == .normal)
    }

    @Test func plusAndStarAreTheClipboard() {
        VimPane.pasteboard = .withUniqueName()
        let t = VimTyper(Self.lines), board = VimPane.pasteboard
        defer { t.close() }
        t.keys("yyw")
        #expect(board.string(forType: .string) == nil) // Vim's own registers are for Vim
        t.keys("0\"+yy")
        #expect(board.string(forType: .string) == "one two three\n")
        t.keys("j\"*p")
        #expect(t.text == "one two three\nfour five six\none two three\nseven eight\n")
        VimPane.writeClipboard("X\r\nY") // by another app
        t.keys("gg\"+P")
        #expect(t.text.hasPrefix("X\nYone two three\n"))
    }

    @Test func escapeClosesTheInsertMenuFirst() {
        let t = VimTyper("").keys("i/")
        defer { t.close() }
        #expect(t.view.isInsertMenuVisible && t.mode == .insert)
        t.keys("<Esc>")
        #expect(!t.view.isInsertMenuVisible && t.mode == .insert)
        t.keys("<Esc>")
        #expect(t.mode == .normal)
    }

    @Test func typingHelpWorksInInsertMode() {
        let t = VimTyper("").keys("i- one<CR>two")
        defer { t.close() }
        #expect(t.text == "- one\n- two")
        t.keys("<CR><CR>(x")
        #expect(t.text == "- one\n- two\n\n(x)")
        t.keys("<Esc>o<Esc>i(y<Esc>.") // a completed pair can be repeated
        #expect(t.text == "- one\n- two\n\n(x)\n((y)y)")
    }

    @Test func commandShortcutsAreLeftAlone() {
        let t = VimTyper(Self.lines)
        defer { t.close() }
        for keys in ["", "i", "<Esc>v"] {
            t.keys(keys)
            #expect(!t.pane.handles(key: VimTyper.event("<M-l>")) && !t.pane.handles(key: VimTyper.event("<C-M-l>")))
        }
    }

    // MARK: Undo

    @Test(arguments: ["dd", "ciwX<Esc>", "ione<CR>two<Esc>", "3x", ":%s/e/E/g<CR>", "<C-v>jjIab<Esc>", "ohello<Esc>", "3ix<Esc>", "vjd", "J", "ia<BS>bc<Left>d<Esc>", "Rabc<Esc>", "yyp", ":g/e/d<CR>", ":sort<CR>"])
    func oneChangeIsOneStep(keys: String) {
        for menu in [false, true] {
            let t = VimTyper(Self.lines)
            defer { t.close() }
            t.keys("x").keys(keys)
            let changed = t.text
            func step(_ isRedo: Bool) {
                if menu { t.pane.stepBackFromMenu(isRedo: isRedo) } else { t.keys(isRedo ? "<C-r>" : "u") }
                t.endEvent()
            }
            step(false)
            #expect(t.text == String(Self.lines.dropFirst()), "\(keys), \(t.text.debugDescription)")
            step(true)
            #expect(t.text == changed, "\(keys) again")
            step(false)
            step(false)
            #expect(t.text == Self.lines && !t.undo.canUndo)
            step(true)
            step(true)
            #expect(t.text == changed && !t.undo.canRedo)
        }
    }

    @Test func aMacroIsOneStep() {
        let t = VimTyper("a\nb\nc\nd\n").keys("qqA!<Esc>jq")
        defer { t.close() }
        t.keys("2@q")
        #expect(t.text == "a!\nb!\nc!\nd\n")
        t.keys("u")
        #expect(t.text == "a!\nb\nc\nd\n")
    }

    @Test func typingWithoutVimBeforeAndAfterIsNotSwallowed() {
        let t = VimTyper("one\n").keys("iab<Esc>")
        defer { t.close() }
        t.keys("iX")
        t.pane.stepBackFromMenu(isRedo: false) // while typing: only the last piece
        t.endEvent()
        #expect(t.text == "abone\n" && t.mode == .insert)
        t.keys("Y<Esc>u")
        #expect(t.text == "abone\n")
        t.keys("u")
        #expect(t.text == "one\n")
    }
}
