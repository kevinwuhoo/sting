import AppKit
import MarkdownCore
import TestCorpus
import Testing
@testable import AppCore

/// Clicks are mouse and key events sent to the view, because the page ignores any that a script makes.
@MainActor @Suite(.serialized) struct TaskBoxClickTests {
    private func click(_ h: Harness, _ selector: String, at index: Int = 0) async throws {
        let p = try #require(try await h.js("""
            const e = document.querySelectorAll('\(selector)')[\(index)];
            e.scrollIntoView({ block: 'nearest' });
            const r = e.getBoundingClientRect();
            return [r.x + Math.min(r.width / 2, 20), r.y + r.height / 2];
            """) as? [Double])
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: h.preview.convert(NSPoint(x: p[0], y: p[1]), to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: h.controller.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            if type == .leftMouseDown { h.preview.mouseDown(with: event) } else { h.preview.mouseUp(with: event) }
        }
    }

    private func waitForText(_ h: Harness, _ text: String) async throws { try await h.until("text is \(text.debugDescription), not \(h.editor.text.debugDescription)") { h.editor.text == text } }

    /// What the boxes show, once the page is done with every click.
    private func ticks(_ h: Harness) async throws -> [Bool] {
        try await Task.sleep(for: .milliseconds(60))
        return try #require(try await h.js("return [...document.querySelectorAll('input[type=checkbox]')].map(b => b.checked)") as? [Bool])
    }

    @Test(arguments: [DocumentWindowController.Layout.split, .preview]) func clickingABoxIsOneUndoStep(layout: DocumentWindowController.Layout) async throws {
        let h = try await Harness("intro\n\n- [ ] a\n- [x] b\n  - [ ] c\n")
        defer { h.close() }
        let item = NSMenuItem()
        item.tag = layout.rawValue
        h.controller.changeLayout(item)
        h.select(3)
        #expect(!h.document.isDocumentEdited)
        _ = try await h.js("globalThis.box = document.querySelectorAll('input')[2]")
        try await click(h, "input", at: 2)
        try await waitForText(h, "intro\n\n- [ ] a\n- [x] b\n  - [x] c\n")
        #expect(try await ticks(h) == [false, true, true])
        #expect(h.document.isDocumentEdited && h.editor.textView.selectedRange() == NSRange(location: 3, length: 0))
        #expect(h.pipeline.shownGeneration == h.pipeline.generation)
        #expect(h.pipeline.shown == h.fullRender())
        try await h.settle()
        #expect(try await h.pageMatchesText())
        #expect(try await h.js("return box.isConnected") as? Bool == true) // so it keeps the keyboard focus

        try await click(h, "input", at: 1)
        try await waitForText(h, "intro\n\n- [ ] a\n- [ ] b\n  - [x] c\n")
        let undo = try #require(h.controller.window!.firstResponder?.undoManager)
        #expect(h.controller.window!.firstResponder!.tryToPerform(Selector(("undo:")), with: nil)) // as the menu does
        #expect(h.editor.text == "intro\n\n- [ ] a\n- [x] b\n  - [x] c\n")
        undo.undo()
        #expect(h.editor.text == "intro\n\n- [ ] a\n- [x] b\n  - [ ] c\n" && !undo.canUndo && !h.document.isDocumentEdited)
        try await h.settle()
        #expect(try await ticks(h) == [false, true, false])
        #expect(try await h.pageMatchesText())
        undo.redo()
        try await h.settle()
        #expect(try await ticks(h) == [false, true, true])
    }

    /// Undone before anything is rendered, the text is what was rendered last, but the page has changed.
    @Test func undoRightAfterAClickClearsTheBox() async throws {
        let h = try await Harness("- [ ] a\n")
        defer { h.close() }
        let previous = h.editor.onEdit
        h.editor.onEdit = { byUser in
            previous(byUser)
            h.editor.onEdit = previous
            DispatchQueue.main.async { h.editor.textView.undoManager?.undo() }
        }
        try await click(h, "input")
        try await h.until("undone") { h.editor.textView.undoManager?.canRedo == true }
        try await h.settle()
        #expect(h.editor.text == "- [ ] a\n")
        #expect(try await ticks(h) == [false])
    }

    @Test func boxesAreFoundInEveryKindOfDocument() async throws {
        let h = try await Harness("""
            ---
            title: x
            ---
            <details open>

            - [ ] one [ ]

            1. [X] two

            </details>

            ```
            - [ ] code
            ```

            text[^1]

            [^1]: note

                * [ ] three

            > [!TIP]
            > - [ ] four

            """)
        defer { h.close() }
        for (i, name) in ["one [ ]", "two", "four", "three"].enumerated() {
            #expect(try await h.js("return document.querySelectorAll('input')[\(i)].ariaLabel") as? String == name)
            let wasTicked = i == 1, before = h.editor.text
            try await click(h, "input", at: i)
            try await waitForText(h, before.replacing(wasTicked ? "[X] \(name)" : "[ ] \(name)", with: wasTicked ? "[ ] \(name)" : "[x] \(name)"))
        }
        #expect(try await ticks(h) == [true, false, true, true])
        try await h.settle()
        #expect(try await h.pageMatchesText())
        #expect(h.pipeline.shown == h.fullRender())
    }

    /// Each round clicks while an edit that moves the box is on its way to the page.
    @Test func clicksNeverChangeTheWrongPlaceWhileTheTextIsAhead() async throws {
        let tasks = (0..<40).map { "- [ ] task \($0)\n" }.joined()
        let h = try await Harness("top\n\n" + tasks)
        defer { h.close() }
        var clicked = 0
        for round in 0..<12 {
            h.select(0)
            let before = h.editor.text
            try await click(h, "input", at: round)
            h.type(round % 2 == 0 ? "- [ ] new\n" : "x\n")
            try await Task.sleep(for: .milliseconds(round * 3))
            try await click(h, "input", at: round + 20)
            try await h.settle()
            let ticked = try await ticks(h), lines = h.editor.text.components(separatedBy: "\n").filter { $0.hasPrefix("- [") }
            #expect(ticked == lines.map { $0.hasPrefix("- [x]") })
            #expect(try await h.pageMatchesText())
            // The text may differ from before only by the typed line and by marks.
            #expect(h.editor.text.replacing("[x]", with: "[ ]").hasSuffix(before.replacing("[x]", with: "[ ]")))
            clicked = lines.count { $0.hasPrefix("- [x]") }
        }
        #expect(clicked > 0)
    }

    @Test func nothingChangesWhileTheTextIsNotFinal() async throws {
        let h = try await Harness("- [ ] a\n\nx")
        defer { h.close() }
        h.select(10)
        h.editor.textView.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(100))
        let text = h.editor.text
        try await click(h, "input")
        try await Task.sleep(for: .milliseconds(100))
        // The click may end the composition, as any click in another pane may, but the mark stays.
        #expect(h.editor.text.hasPrefix("- [ ] a") && text.hasPrefix("- [ ] a"))
        #expect(try await ticks(h) == [false])
    }

    @Test func aPageThatIsBehindRefusesTheClick() async throws {
        let h = try await Harness("- [ ] a\n- [ ] b\n")
        defer { h.close() }
        let shown = h.pipeline.shown, note = try #require(shown.blocks[0].html.components(separatedBy: TaskBox.attribute + "=\"")[1].components(separatedBy: "\"").first)
        #expect(h.preview.onToggleTask(note, 0, 2) == false) // the page holds one block
        #expect(h.preview.onToggleTask(note, 1, 1) == false)
        #expect(h.preview.onToggleTask("5.2", 0, 1) == false)
        h.select(0)
        h.type("- [ ] new\n")
        #expect(h.preview.onToggleTask(note, 0, 1) == false)
        try await h.settle()
        #expect(h.editor.text == "- [ ] new\n- [ ] a\n- [ ] b\n")
        #expect(h.preview.onToggleTask(note, 0, 1) == true)
        #expect(h.editor.text == "- [x] new\n- [ ] a\n- [ ] b\n")
    }

    @Test func theSelectionStaysAndThePreviewLeads() async throws {
        let h = try await Harness("a\n- [ ] b\n- [ ] c\n")
        defer { h.close() }
        for (i, selection) in [NSRange(location: 0, length: 9), NSRange(location: 5, length: 0), NSRange(location: 5, length: 1), NSRange(location: 6, length: 0), NSRange(location: 2, length: 16)].enumerated() {
            h.select(selection.location, selection.length)
            try await click(h, "input")
            try await waitForText(h, "a\n- [\(i % 2 == 0 ? "x" : " ")] b\n- [ ] c\n")
            #expect(h.editor.textView.selectedRange() == selection)
            #expect(h.controller.sync!.leader == .preview)
        }
    }

    @Test func onlyABoxInTheSourceIsChanged() async throws {
        let h = try await Harness("- [x] a\n- ( ) b\n")
        defer { h.close() }
        let other = TextSnapshot(copying: "- [ ] a\n- [ ] b\n\n\n\n- [ ] c" as NSString).withUTF8(GFMDialect().render)
        for (block, note) in [(0, "0.2"), (0, "1.2"), (0, "5.2")] {
            #expect(!h.editor.toggleTask(try #require(other.task(note, inBlock: block)))) // ticked, not a box, not a line
        }
        #expect(h.editor.text == "- [x] a\n- ( ) b\n")
    }

    /// A refused click puts the box back.
    @Test func aRefusedClickShowsWhatTheSourceSays() async throws {
        let h = try await Harness("- [ ] a\n- [x] b\n")
        defer { h.close() }
        h.editor.textView.isEditable = false
        try await click(h, "input", at: 0)
        try await click(h, "input", at: 1)
        #expect(try await ticks(h) == [false, true])
        #expect(h.editor.text == "- [ ] a\n- [x] b\n")
    }

    @Test func documentsCannotTickBoxes() async throws {
        let source = """
            <form name="contains"><input type="checkbox" class="raw" task="0.2" data-task="0.2"><input name="querySelectorAll"><input name="childNodes"></form>

            <label class="around">

            - [ ] real

            <span class="text">click me</span>

            </label>

            <label class="raw2">a <input type="checkbox"> label</label>

            """
        let h = try await Harness(source)
        defer { h.close() }
        let ours = "li input"
        _ = try await h.js("document.querySelector('\(ours)').click(); document.querySelector('.text').click()")
        #expect(try await ticks(h) == [false, false, false] && h.editor.text == source)
        for selector in [".raw", ".text", ".raw2", ".raw2 input"] {
            try await click(h, selector)
            #expect(try await ticks(h) == [false, false, false], "\(selector)")
            #expect(h.editor.text == source, "\(selector)")
        }
        try await click(h, ours)
        try await waitForText(h, source.replacing("- [ ] real", with: "- [x] real"))
        #expect(try await ticks(h) == [false, true, false])
        #expect(try await h.js("return document.body.innerHTML.includes('\(TaskBox.attribute)')") as? Bool == false)
    }

    @Test func theKeyboardAndVoiceOverCanTickABox() async throws {
        let h = try await Harness("- [ ] a *b*\n  - [ ] c\n")
        defer { h.close() }
        #expect(try await h.js("return [...document.querySelectorAll('input')].map(b => b.ariaLabel)") as? [String] == ["a b", "c"])
        h.controller.window!.makeFirstResponder(h.preview)
        _ = try await h.js("document.querySelector('input').focus()")
        for (n, text) in ["- [x] a *b*\n  - [ ] c\n", "- [ ] a *b*\n  - [ ] c\n"].enumerated() {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: h.controller.window!.windowNumber,
                                             context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!
                if type == .keyDown { h.preview.keyDown(with: event) } else { h.preview.keyUp(with: event) }
            }
            try await waitForText(h, text)
            try await h.settle()
            #expect(try await ticks(h) == [n == 0, false])
            #expect(try await h.js("return document.activeElement === document.querySelector('input')") as? Bool == true)
        }
    }

    @Test func aVeryLongListWorks() async throws {
        let h = try await Harness((0..<10_000).map { "- [ ] task \($0)\n" }.joined())
        defer { h.close() }
        for i in [9_999, 5_000, 0] {
            try await click(h, "input", at: i)
            try await h.until("ticked") { h.editor.text.contains("- [x] task \(i)\n") }
        }
        #expect(h.editor.text.components(separatedBy: "[x]").count == 4)
        try await h.settle()
        #expect(try await h.pageMatchesText())
    }

    @Test func nothingScrollsInALongDocument() async throws {
        let h = try await Harness(Corpus.mixed(bytes: 60_000) + (0..<300).map { "- [ ] task \($0)\n" }.joined() + "\n" + Corpus.mixed(bytes: 60_000, seed: 3))
        defer { h.close() }
        h.select(5, 20)
        h.scrollEditor(to: 0.5)
        try await h.panesAgree()
        let boxes = try #require(try await h.js("return [...document.querySelectorAll('input')].findIndex(b => b.getBoundingClientRect().y > 200)") as? Int)
        func places() async throws -> [Double] { [h.editor.contentView.bounds.minY, try #require(try await h.js("return scrollY") as? Double)] }
        try await Task.sleep(for: .milliseconds(400))
        let before = try await places(), text = h.editor.text
        for i in 0..<5 { try await click(h, "input", at: boxes + i); try await Task.sleep(for: .milliseconds(30)) }
        try await h.until("ticked") { zip(h.editor.text.utf8, text.utf8).count { $0 != $1 } == 5 }
        try await h.settle()
        try await Task.sleep(for: .milliseconds(300))
        let after = try await places()
        #expect(zip(before, after).allSatisfy { abs($0 - $1) < 2 }, "\(before) \(after)")
        #expect(h.editor.textView.selectedRange() == NSRange(location: 5, length: 20))
        #expect(try await h.pageMatchesText())
    }
}
