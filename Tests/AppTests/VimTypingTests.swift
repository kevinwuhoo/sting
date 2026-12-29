import AppKit
import Testing
@testable import AppCore

/// In insert mode the text view types by itself and the engine hears of it later. That must make no difference.
@MainActor @Suite struct VimTypingTests {
    private struct Random {
        var state: UInt64
        mutating func pick(_ from: [String]) -> String {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return from[Int((state >> 33) % UInt64(from.count))]
        }
    }
    private static let normal = ["h", "j", "k", "l", "w", "b", "0", "$", "x", "dd", "p", "u", "<C-r>", ".", ".", "3.", "i", "a", "A", "o", "O", "ciw", "cw", "3i", "2A", "2o", "I", "v", "V", "d", "y",
                                 "qa", "q", "@a", "2@a", "ma", "`a", "s", "S", "C", "R", "<C-v>j", "I"]
    private static let insert = ["a", "b", " ", "j", "k", "<CR>", "<BS>", "<BS>", "<Del>", "<Esc>", "<Esc>", "<Left>", "<Right>", "x", "yz", "<C-w>", "<C-u>", "<C-o>x", "(", "ab", "- ", "*", "<Tab>"]

    @Test func theEngineHearsOfTypingLater() {
        var random = Random(state: 7), native = 0, all = 0, runs = 0
        let late = VimEngine(), soon = VimEngine(), end = ContinuousClock.now + .seconds(10)
        var differences: [String] = []
        while runs < 20 || runs < 1500 && ContinuousClock.now < end { // at least 20, however busy the Mac is
            runs += 1
            for engine in [late, soon] { engine.app.forProperty("parts").forProperty("CodeMirror").forProperty("Vim").invokeMethod("resetVimGlobalState_", withArguments: []) }
            let text = "one two three\nfour five six\n\n  seven eight\nnine ten\n"
            let a = VimTyper(text, engine: late), b = VimTyper(text, engine: soon)
            b.tellsAtOnce = true
            var keys = ""
            for _ in 0..<50 where a.text.utf16.count < 3000 {
                let isRecording = !a.pane.status.isEmpty
                var next = random.pick(a.mode == .normal || a.mode.isVisual ? Self.normal : Self.insert)
                if next.hasSuffix("@a"), isRecording { next = "l" }
                keys += next
                all += VimTyper.split(next).count
                a.keys(next)
                b.keys(next)
            }
            a.keys("<Esc>")
            b.keys("<Esc>")
            native += a.native
            let (x, y) = (state(a, late), state(b, soon))
            if x != y { differences.append("\(keys)\n\(x)\n\(y)") }
            a.close()
            b.close()
        }
        print("\(runs) runs of random keys, \(native) of \(all) keys without the engine, \(differences.count) differ")
        for difference in differences.prefix(3) { print(difference) }
        #expect(native > 100 && differences.isEmpty)
    }

    private func state(_ t: VimTyper, _ engine: VimEngine) -> String {
        t.pane.finishNote()
        let registers = engine.app.forProperty("parts").forProperty("CodeMirror").forProperty("Vim").invokeMethod("getRegisterController", withArguments: [])!.forProperty("registers")!
        engine.context.setObject(registers, forKeyedSubscript: "testedRegisters" as NSString)
        let all = engine.context.evaluateScript("Object.keys(testedRegisters).filter(k => k !== '+' && k !== '*').map(k => k + '=' + testedRegisters[k]).join(';')")!.toString()!
        return "\(t.text.debugDescription) \(t.view.selectedRange()) \(t.mode) \(all.debugDescription) \(t.pane.message)"
    }
}

/// Input methods and keyboards of other languages.
@MainActor @Suite struct VimInputTests {
    private let anywhere = NSRange(location: NSNotFound, length: 0)

    @Test func composingInInsertModeIsLeftAlone() {
        let t = VimTyper("one\n").keys("i")
        defer { t.close() }
        t.view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: anywhere)
        t.view.setMarkedText("かん", selectedRange: NSRange(location: 2, length: 0), replacementRange: anywhere)
        #expect(!t.pane.handles(key: VimTyper.event("<Esc>")) && !t.pane.handles(key: VimTyper.event("<CR>")) && t.mode == .insert)
        t.view.insertText("感", replacementRange: anywhere)
        #expect(t.text == "感one\n")
        t.keys("<Esc>.")
        #expect(t.text == "感感one\n" && t.mode == .normal)
        t.keys("u")
        #expect(t.text == "感one\n")
    }

    @Test func aCompositionThatIsGivenUpLeavesNothingToRepeat() {
        let t = VimTyper("one\n").keys("i")
        defer { t.close() }
        t.view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: anywhere)
        t.view.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: anywhere)
        t.view.unmarkText()
        t.keys("<Esc>")
        #expect(t.text == "one\n" && t.mode == .normal)
        t.keys("x")
        #expect(t.text == "ne\n")
    }

    /// In normal mode every key without Command is Vim's, so no input method gets to see it.
    @Test func nothingComposesInNormalMode() {
        let t = VimTyper("one\n")
        defer { t.close() }
        for flags in [NSEvent.ModifierFlags.option, [], [.option, .shift]] {
            let dead = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                        characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 14)!
            #expect(t.pane.handles(key: dead))
        }
        t.keys("か")
        #expect(t.text == "one\n" && !t.view.hasMarkedText())
    }

    @Test func keysAreNamedByWhatTheyType() {
        for name in ["x", "X", "$", "<Esc>", "<C-w>", "<C-[>", "<CR>", "<BS>", "<Tab>", "<S-Tab>", "<Space>", "<Left>", "<S-Left>", "<C-Right>", "<Del>", "<PageDown>", "<C-r>", "é", "<C-^>"] {
            #expect(VimKey.name(of: VimTyper.event(name)) == name)
        }
        #expect(VimKey.name(of: VimTyper.event("√")) == "√")
    }
}
