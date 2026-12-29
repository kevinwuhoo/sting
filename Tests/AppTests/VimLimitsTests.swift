import AppKit
import Testing
import TestCorpus
@testable import AppCore

/// Commands that would keep the app waiting end by themselves and change nothing, and ordinary ones stay quick in a
/// large document.
@MainActor @Suite(.serialized) struct VimLimitsTests {
    private static let large = Corpus.mixed(bytes: 10_000_000)

    private func time(_ act: () -> Void) -> Double {
        let start = ContinuousClock.now
        act()
        return (ContinuousClock.now - start) / .milliseconds(1)
    }

    /// The times are generous and the best of several, because the suites run side by side in a debug build. There,
    /// searching all the text takes a hundred times as long as in the app.
    @Test func commandsInALargeDocument() {
        let t = VimTyper(Self.large)
        defer { t.close() }
        t.view.setSelectedRange(NSRange(location: t.editor.utf16Count / 2, length: 0))
        t.view.scrollRangeToVisible(t.view.selectedRange())
        t.keys("jk")
        for (keys, most) in [("j", 50.0), ("w", 50), ("x", 100), ("dd", 200), ("u", 200), ("p", 200), ("G", 500), ("gg", 500), ("/zebra<CR>", 30_000), ("ix<Esc>", 200), ("v", 50), ("<Esc>", 50)] {
            var times: [Double] = []
            for _ in 0..<(most < 300 ? 15 : most < 1000 ? 3 : 1) {
                times.append(time { for name in VimTyper.split(keys) { t.key(name) } })
                t.endEvent()
            }
            times.sort()
            print("Vim, 10 MB: \(keys) \(String(format: "%.2f", times[times.count / 2])) ms, at most \(String(format: "%.2f", times.last!))")
            #expect(times[0] < most, "\(keys)")
        }
    }

    @Test func aCommandThatTakesTooLongChangesNothing() {
        let t = VimTyper(String(repeating: "a b a b a b a b\n", count: 20_000))
        defer { t.close(); VimEngine.limit = 5 }
        t.keys("x")
        let text = t.text
        VimEngine.limit = 0.05
        let took = time { t.keys(":%s/a/bbb/g<CR>") }
        #expect(t.text == text && t.mode == .normal && t.pane.message.hasPrefix("Stopped"), "\(t.pane.message)")
        #expect(took < 3000)
        VimEngine.limit = 5
        // The line index was put back too, and everything goes on.
        let fresh = EditorView()
        fresh.load(text)
        #expect(t.editor.index.count == fresh.index.count && t.editor.index.start(of: 9000) == fresh.index.start(of: 9000))
        t.keys("u")
        #expect(t.text.hasPrefix("a b a"))
        t.keys("jxu")
        #expect(t.text.hasPrefix("a b a"))
    }

    @Test func globalCommandsOverMoreLinesThanTheEngineCanTakeChangeNothing() {
        let t = VimTyper(String(repeating: "a\n", count: 20_000))
        defer { t.close(); VimEngine.limit = 5 }
        let text = t.text
        VimEngine.limit = 2
        t.keys(":g/a/d<CR>")
        VimEngine.limit = 5
        #expect(t.text == text && t.mode == .normal && t.pane.message.contains("Nothing was changed"), "\(t.pane.message.prefix(200))")
        t.keys("dd")
        #expect(t.text.utf16.count == text.utf16.count - 2)
    }

    @Test func aMacroThatCallsItselfEnds() {
        let t = VimTyper("one two three\nfour\n")
        defer { t.close() }
        t.keys("qaa!<Esc>@aq")
        let text = t.text
        let took = time { t.keys("@a") }
        #expect(took < 10_000 && t.text == text && t.mode == .normal && t.pane.message.contains("Nothing was changed"), "\(t.pane.message.prefix(200)), \(took)")
        t.keys("x")
        #expect(t.text.utf16.count == text.utf16.count - 1)
    }

    /// JavaScriptCore gives up on a match after about a second, and the pattern then counts as not found.
    @Test func aPatternThatNeverEndsIsGivenUp() {
        let t = VimTyper(String(repeating: "a", count: 40) + "!\nb\n")
        defer { t.close() }
        let took = time { t.keys("/(a+)+$<CR>") }
        print("a pattern that never ends: \(Int(took)) ms")
        #expect(took > 200 && took < 20_000 && t.mode == .normal && t.pane.message.hasPrefix("No match found"), "\(took) \(t.pane.message)")
        t.keys("x")
        #expect(t.text.hasPrefix(String(repeating: "a", count: 39) + "!"))
    }

    /// The search while typing waits for a pause and gives up soon.
    @Test func searchingWhileTypingIsShort() {
        let t = VimTyper(Self.large)
        defer { t.close() }
        t.keys("l/")
        let field = t.pane.bar!
        t.keys("zq")
        let took = time { field.searchIfDue() }
        #expect(took < 1000 && field.hasKeyboard && field.field.stringValue == "zq")
        t.keys("[xy]{3}")
        #expect(time { field.searchIfDue() } < 1000 && field.hasKeyboard && t.pane.line == .prompt("/", "zq[xy]{3}"))
        t.keys("<Esc>")
        #expect(t.mode == .normal && !field.hasKeyboard)
    }

    @Test func aLongRunOfTypingIsQuickToHandOver() {
        let t = VimTyper(String(repeating: "word\n", count: 1000)).keys("i")
        defer { t.close() }
        for i in 0..<2000 { t.key(i % 9 == 8 ? "<BS>" : "a") }
        let took = time { t.key("<Esc>") }
        print("Escape after 2,000 keys: \(Int(took)) ms")
        #expect(took < 1000 && t.mode == .normal)
    }
}
