import AppKit
import SourceEditing
import Testing
import ToolRequest
@testable import AppCore
@testable import PreviewCore

@MainActor @Suite(.serialized) struct DocumentLockTests {
    private static let text = "# Trip\n\nSome words here.\n\n- [ ] pack\n- one\n\n| Day | Place |\n| --- | ----- |\n| Mon | Oslo  |\n"

    init() {
        Harness.startApp()
        _ = ownClipboard
        SourceTextView.defaults.removeObject(forKey: "lockedFiles")
    }

    private func write(_ text: String = text) throws -> URL {
        let file = try temporaryFolder().appending(path: "a.md")
        try Data(text.utf8).write(to: file)
        return file
    }
    private func range(_ s: String, _ h: Harness) -> NSRange { (h.editor.text as NSString).range(of: s) }
    private func lockItem(_ h: Harness) -> NSToolbarItem? { lockItem(h.controller) }
    private func lockItem(_ c: DocumentWindowController) -> NSToolbarItem? { c.window!.toolbar!.items.first { $0.itemIdentifier == DocumentWindowController.lockButton } }

    /// Runs each of these on a locked document that has something to undo and to redo.
    private func nothingChanges(_ body: @MainActor (Harness, _ attempt: @escaping @MainActor (String, @MainActor () -> Void) -> Void) async throws -> Void) async throws {
        let h = try await Harness(contentsOf: write())
        defer { h.close() }
        h.controller.window!.makeFirstResponder(h.editor.textView)
        h.document.undoManager!.asOneStep { h.type("A") }
        h.document.undoManager!.asOneStep { h.editor.textView.insertText("B", replacementRange: NSRange(location: 3, length: 0)) }
        h.document.undoManager!.undo()
        let text = h.editor.text
        #expect(text.hasPrefix("A#") && h.document.undoManager!.canUndo && h.document.undoManager!.canRedo)
        try await h.settle()
        h.controller.toggleLock(nil)
        try await body(h) { name, act in
            h.editor.textView.setSelectedRange(range("words", h))
            act()
            #expect(h.editor.text == text, "\(name)")
            #expect(!h.editor.isComposing, "\(name)")
        }
        h.controller.toggleLock(nil)
        // Nothing got lost either.
        h.document.undoManager!.redo()
        #expect(h.editor.text.hasPrefix("A# B"))
        h.document.undoManager!.undo()
        h.document.undoManager!.undo()
        #expect(h.editor.text == Self.text)
        h.type("x")
        #expect(h.editor.text != Self.text)
    }

    @Test func theKeyboardChangesNothing() async throws {
        try await nothingChanges { h, attempt in
            let view = h.editor.textView
            for key in ["x", "(", "*", "/", " "] {
                attempt("the text \(key)") { h.type(key) }
                attempt("the key \(key)") {
                    view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: h.controller.window!.windowNumber, context: nil,
                                                        characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0)!)
                }
            }
            for command in ["insertNewline:", "insertTab:", "insertBacktab:", "deleteBackward:", "deleteForward:", "deleteWordBackward:", "deleteToEndOfLine:", "deleteToBeginningOfLine:",
                            "transpose:", "yank:", "uppercaseWord:", "capitalizeWord:", "insertLineBreak:", "insertParagraphSeparator:"] {
                attempt(command) { view.doCommand(by: Selector((command))) }
            }
            attempt("an input method") { view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0)) }
            attempt("dictation or another app") { view.setAccessibilitySelectedText("spoken") }
            #expect(view.validRequestor(forSendType: nil, returnType: .string) == nil, "Services may not write here")
            #expect(!view.isInsertMenuVisible)
        }
    }

    /// Every item of the menus that can change a text, whether or not it is dimmed.
    @Test func theMenusChangeNothing() async throws {
        let delegate = AppDelegate(), menu = MainMenu.make(recents: delegate)
        func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { $0.submenu.map(items) ?? [$0] }.filter { $0.action != nil } }
        let edit = items(menu.item(withTitle: "Edit")!.submenu!).filter { ["Undo", "Redo", "Cut", "Paste", "Paste as Plain Text", "Move Line Up", "Move Line Down", "Find and Replace…"].contains($0.title) }
        let format = items(menu.item(withTitle: "Format")!.submenu!)
        #expect(edit.count == 8 && format.count > 30)
        try await nothingChanges { h, attempt in
            let window = h.controller.window!, view = h.editor.textView
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("pasted", forType: .string)
            for item in edit + format {
                for place in ["words", "Oslo"] {
                    attempt(item.title) {
                        view.setSelectedRange(range(place, h))
                        // The first in the chain that has the command, as AppKit does it. For undo that is the window.
                        let target = sequence(first: view as NSResponder, next: \.nextResponder).first { $0.responds(to: item.action!) }
                        #expect((target as? NSMenuItemValidation)?.validateMenuItem(item) == false, "\(item.title) is not dimmed")
                        for first in [view, h.preview] as [NSResponder] where item.title != "Find and Replace…" {
                            window.makeFirstResponder(first)
                            _ = window.firstResponder!.tryToPerform(item.action!, with: item)
                        }
                    }
                }
            }
            window.makeFirstResponder(view)
        }
    }

    @Test func pastingAndDroppingChangeNothing() async throws {
        let picture = try temporaryFolder().appending(path: "a.png")
        try Data([0x89, 0x50]).write(to: picture)
        try await nothingChanges { h, attempt in
            let view = h.editor.textView, board = NSPasteboard.general, folder = h.document.fileURL!.deletingLastPathComponent()
            func fill(_ kind: String) {
                let board = NSPasteboard.general
                board.clearContents()
                switch kind {
                case "text": board.setString("one\r\ntwo", forType: .string)
                case "address": board.setString("https://example.com", forType: .string)
                case "web page": board.setString("<b>bold</b>", forType: .html)
                case "cells": board.setString("a\tb\nc\td", forType: .string)
                case "file": board.writeObjects([picture as NSURL])
                default: board.setData(Data([0x89, 0x50]), forType: .png)
                }
            }
            for kind in ["text", "address", "web page", "cells", "file", "picture"] {
                fill(kind)
                attempt("pasting \(kind)") { view.paste(nil) }
                attempt("pasting \(kind) as plain text") { view.pasteAsPlainText(nil) }
                attempt("dropping \(kind)") { _ = view.performDragOperation(Drag(board, over: view, at: 3)) }
                await h.editor.savingImages?.value
                #expect(!view.validateMenuItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "")))
            }
            let drag = Drag(board, over: view, at: 3)
            #expect(view.draggingEntered(drag).isEmpty && view.draggingUpdated(drag).isEmpty)
            let files = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
            #expect(files == ["a.md"], "no image was saved")
        }
    }

    @Test func barsAndTableToolsGoAwayAndChangeNothing() async throws {
        let h = try await Harness(Self.text), view = h.editor.textView
        defer { h.close() }
        h.controller.window!.makeFirstResponder(view)
        func isAnythingShown() -> Bool { view.overlays.contains { !$0.shown.isEmpty } }
        let cell = range("Oslo", h), point = { h.editor.textRect(ofLine: h.editor.index.line(at: cell.location)).insetBy(dx: 5, dy: 5).origin }

        h.select(range("words", h).location, 5)
        view.selectionMade()
        try await h.until("the formatting bar") { view.isBarVisible }
        h.controller.isLocked = true
        #expect(!isAnythingShown())
        view.selectionMade()
        try await Task.sleep(for: .milliseconds(400))
        #expect(!isAnythingShown())
        view.apply(.bold)
        h.controller.isLocked = false

        h.select(cell.location)
        view.tableBarOverlay.update()
        view.updateTableButtons(at: point())
        #expect(view.isTableBarVisible && view.tableButtons.contains { !$0.isHidden })
        let buttons = view.tableButtons
        h.controller.isLocked = true
        #expect(!isAnythingShown())
        view.updateTableButtons(at: point())
        view.tableBarOverlay.update()
        #expect(!isAnythingShown())
        for button in buttons { _ = button.accessibilityPerformPress() }
        for command in TableCommand.allCases { view.applyFromTableBar(command, keepsPlace: false) }
        let click = NSEvent.mouseEvent(with: .rightMouseDown, location: view.convert(point(), to: nil), modifierFlags: [], timestamp: 0, windowNumber: h.controller.window!.windowNumber,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        #expect(view.menu(for: click)?.items.contains { $0.action == #selector(SourceTextView.applyTableCommand) } != true)
        h.controller.isLocked = false

        h.select(range("- one", h).upperBound)
        view.insertNewline(nil)
        view.insertNewline(nil)
        h.type("/")
        #expect(view.isInsertMenuVisible)
        let text = h.editor.text
        h.controller.isLocked = true
        #expect(!isAnythingShown())
        view.insertNewline(nil) // would choose from the menu
        #expect(h.editor.text == text)
    }

    @Test func boxesInThePreviewStayAsTheyAre() async throws {
        let h = try await Harness(Self.text)
        defer { h.close() }
        func click() async throws {
            let p = try #require(try await h.js("const r = document.querySelector('input').getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]") as? [Double])
            // A page that has only just appeared may still give the click to what is behind the box.
            try await h.until("the box can be clicked") { try await h.js("return document.elementFromPoint(\(p[0]), \(p[1])).tagName") as? String == "INPUT" }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: h.preview.convert(NSPoint(x: p[0], y: p[1]), to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: h.controller.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                if type == .leftMouseDown { h.preview.mouseDown(with: event) } else { h.preview.mouseUp(with: event) }
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        func isTicked() async throws -> Bool? { try await h.js("return document.querySelector('input').checked") as? Bool }
        h.controller.isLocked = true
        try await click()
        try await h.until("the notice") { h.controller.lockNotice?.pane === h.controller.previewPane }
        #expect(try await isTicked() == false && h.editor.text == Self.text)
        h.controller.isLocked = false
        try await click()
        #expect(try await isTicked() == true && h.editor.text.contains("- [x] pack"), "the same click works without the lock")
    }

    @Test func aDoubleClickOnlySelectsTheWord() async throws {
        let h = try await Harness("one two\n")
        defer { h.close() }
        let item = NSMenuItem()
        item.tag = DocumentWindowController.Layout.preview.rawValue
        h.controller.changeLayout(item)
        h.controller.isLocked = true
        h.preview.onDoubleClick(try #require(DoubleClick([0, 1, 0.5, "one two", 4, 7] as [Any])))
        #expect(h.controller.layout == .preview)
        h.controller.isLocked = false
        h.preview.onDoubleClick(try #require(DoubleClick([0, 1, 0.5, "one two", 4, 7] as [Any])))
        #expect(h.controller.layout == .split)
    }

    /// The preview that takes the place of one that was let go knows of the lock too.
    @Test func aPreviewThatWasMadeAgainKeepsToTheLock() async throws {
        let limit = WindowAbsence.limit
        WindowAbsence.limit = .milliseconds(300)
        defer { WindowAbsence.limit = limit }
        let h = try await Harness("one two")
        defer { h.close() }
        h.controller.isLocked = true
        weak let old = h.preview
        let other = try await Harness("other") // a tab in front of it
        defer { other.close() }
        try await h.until("freed") { h.controller.isPreviewFreed }
        h.controller.window!.tabGroup!.selectedWindow = h.controller.window
        h.preview.keepRenderingWhenHidden()
        try await h.settle()
        #expect(old == nil)
        let clicked = try #require(DoubleClick([0, 1, 0.5, "one two", 4, 7] as [Any]))
        h.editor.textView.setSelectedRange(NSRange())
        h.preview.onDoubleClick(clicked)
        #expect(h.editor.textView.selectedRange() == NSRange())
        h.controller.isLocked = false
        h.preview.onDoubleClick(clicked)
        #expect(h.editor.textView.selectedRange().location > 0)
    }

    @Test func findWorksButReplacesNothing() async throws {
        let h = try await Harness("one two one\n")
        defer { h.close() }
        func item(_ action: NSTextFinder.Action) -> NSMenuItem {
            let item = NSMenuItem(title: "", action: #selector(NSTextView.performFindPanelAction(_:)), keyEquivalent: "")
            item.tag = action.rawValue
            return item
        }
        let rules = FindRules(query: "one")
        h.editor.performFind(item(.showReplaceInterface))
        let bar = try #require(h.editor.findBar)
        bar.field.stringValue = "one"
        bar.updateButtons()
        bar.replacement.stringValue = "three"
        #expect(bar.isReplacing && bar.replace.isEnabled && bar.replaceAll.isEnabled)
        h.controller.isLocked = true
        #expect(!bar.replace.isEnabled && !bar.replaceAll.isEnabled)
        #expect(!h.editor.canPerformFind(item(.showReplaceInterface)) && h.editor.canPerformFind(item(.showFindInterface)))
        #expect(bar.control(bar.replacement, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))) // Return in the field
        #expect(h.controller.lockNotice?.pane === h.editor)
        for button in [bar.replace, bar.replaceAll] { button.sendAction(button.action, to: button.target) }
        await bar.finish()
        h.select(0, 3)
        #expect(await h.editor.replaceSelected(rules, with: "three") == false)
        #expect(await h.editor.replaceAll(rules, with: "three") == nil)
        #expect(h.editor.text == "one two one\n" && h.document.undoManager?.canUndo == false)
        h.select(0)
        await h.editor.selectNext(rules, backwards: false)
        #expect(h.editor.textView.selectedRange() == NSRange(location: 0, length: 3))
        await h.editor.selectNext(rules, backwards: false)
        #expect(h.editor.textView.selectedRange() == NSRange(location: 8, length: 3))
        h.controller.isLocked = false
        #expect(bar.replaceAll.isEnabled && h.document.undoManager?.canUndo == false, "nothing empty to undo")
        #expect(await h.editor.replaceAll(rules, with: "three") == 2)
    }

    @Test func readingGoesOnWorking() async throws {
        let h = try await Harness(Self.text + String(repeating: "\nwords\n", count: 300) + "\n## End\n"), view = h.editor.textView
        defer { h.close() }
        h.controller.isLocked = true
        #expect(view.isSelectable)
        view.selectAll(nil)
        #expect(view.selectedRange().length == h.editor.text.utf16.count)
        let copy = NSMenuItem(title: "", action: #selector(NSText.copy(_:)), keyEquivalent: "")
        #expect(view.validateMenuItem(copy))
        view.copy(nil)
        #expect(NSPasteboard.general.string(forType: .string) == h.editor.text)
        #expect(await h.controller.jump(toHeading: "end"))
        #expect(h.editor.index.line(at: view.selectedRange().location) == h.editor.lineCount - 2)
        let file = try temporaryFolder().appending(path: "out.html")
        try await h.document.exportHTML(to: file)
        #expect(try String(contentsOf: file, encoding: .utf8).contains("Trip"))
        #expect(h.document.validateUserInterfaceItem(NSMenuItem(title: "", action: #selector(NSDocument.printDocument(_:)), keyEquivalent: "")))
    }

    @Test func anotherProgramsChangesStillAppear() async throws {
        let file = try write("one\n"), h = try await Harness(contentsOf: file)
        defer { h.close() }
        h.controller.isLocked = true
        for text in ["one\ntwo\n", "zero\none\ntwo\n"] {
            try Data(text.utf8).write(to: file, options: .atomic)
            try await h.until("the new text") { h.editor.text == text }
            #expect(!h.editor.textView.isEditable)
            h.type("x")
            #expect(h.editor.text == text)
        }
        try await h.settle()
        #expect(try await h.pageMatchesText())
        h.document.undoManager?.undo()
        #expect(h.editor.text == "zero\none\ntwo\n")
        h.controller.isLocked = false
        h.document.undoManager?.undo()
        #expect(h.editor.text == "one\ntwo\n", "the reload can be undone once it is unlocked")
    }

    /// The bar about unsaved edits still offers what is on disk, because that is no edit.
    @Test func reloadInTheNoticeWorks() async throws {
        let file = try write("one\n"), h = try await Harness(contentsOf: file)
        defer { h.close() }
        h.type("mine ")
        try await h.until("edited mark") { h.document.isDocumentEdited }
        h.controller.isLocked = true
        try Data("theirs\n".utf8).write(to: file)
        try await h.until("notice") { h.controller.changeNotice != nil }
        #expect(h.editor.text == "mine one\n")
        let button = h.controller.changeNotice!.reloadButton
        button.sendAction(button.action, to: button.target)
        try await h.until("their text") { h.editor.text == "theirs\n" }
        #expect(!h.editor.textView.isEditable)
    }

    @Test func commandsOfTheFileThatChangeTheTextAreOff() async throws {
        let file = try temporaryFolder().appending(path: "a.md"), older = try write("older\n")
        try Data([0xFF, 0xFE, 0x61, 0x00]).write(to: file) // UTF-16
        let h = try await Harness(contentsOf: file)
        defer { h.close() }
        func isOn(_ action: Selector) -> Bool { h.document.validateUserInterfaceItem(NSMenuItem(title: "", action: action, keyEquivalent: "")) }
        #expect(isOn(#selector(MarkdownDocument.convertToUTF8)))
        h.controller.isLocked = true
        #expect(!isOn(#selector(MarkdownDocument.convertToUTF8)) && !isOn(#selector(NSDocument.revertToSaved(_:))))
        h.document.convertToUTF8(nil)
        h.document.revertToSaved(nil)
        #expect(!h.document.isDocumentEdited && h.controller.window!.attachedSheet == nil)
        #expect(throws: CocoaError.self) { try h.document.revert(toContentsOf: older, ofType: MarkdownDocument.typeName) } // as an older version is restored
        #expect(h.editor.text == "a")
        h.controller.isLocked = false
        try h.document.revert(toContentsOf: older, ofType: MarkdownDocument.typeName)
        #expect(h.editor.text == "older\n")
    }

    @Test func whatWasUnderWayStops() async throws {
        let h = try await Harness(contentsOf: write("one\n")), view = h.editor.textView
        defer { h.close() }
        // An image that is still being saved.
        let picture = try temporaryFolder().appending(path: "photo.png")
        try Data([0x89, 0x50]).write(to: picture)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([picture as NSURL])
        view.paste(nil)
        #expect(h.editor.savingImages != nil)
        h.controller.isLocked = true
        await h.editor.savingImages?.value
        #expect(h.editor.text == "one\n")
        let folder = h.document.fileURL!.deletingLastPathComponent()
        #expect(try FileManager.default.subpathsOfDirectory(atPath: folder.path(percentEncoded: false)) == ["a.md"], "the copy is taken away again")
        h.controller.isLocked = false
        // A word that an input method has not finished.
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        h.controller.isLocked = true
        #expect(!h.editor.isComposing && h.editor.text == "かone\n")
    }

    // MARK: The notice

    private func key(_ characters: String, in h: Harness, _ modifiers: NSEvent.ModifierFlags = [], plain: String? = nil) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: h.controller.window!.windowNumber, context: nil,
                         characters: characters, charactersIgnoringModifiers: plain ?? characters, isARepeat: false, keyCode: 0)!
    }
    /// Not performClick, which would end the test process.
    private func click(_ button: NSButton) { button.sendAction(button.action, to: button.target) }

    @Test func tryingToEditSaysThatItIsLocked() async throws {
        let h = try await Harness(Self.text), view = h.editor.textView, window = h.controller.window!
        defer { h.close() }
        window.makeFirstResponder(view)
        let saved = NSApp.mainMenu, delegate = AppDelegate()
        NSApp.mainMenu = MainMenu.make(recents: delegate)
        defer { NSApp.mainMenu = saved }
        h.controller.isPointerOnLockNotice = { false }

        h.type("x")
        view.keyDown(with: key("y", in: h))
        #expect(h.controller.lockNotice == nil && view.lockOverlay == nil && view.overlays.count == 5, "not without the lock")
        h.controller.isLocked = true
        #expect(h.controller.lockNotice == nil, "locking alone says nothing")
        let text = h.editor.text

        func says(_ expected: Bool, _ name: String, _ act: () -> Void) {
            h.controller.changeLayout(nil) // the same one, which takes away the last notice
            window.makeFirstResponder(view)
            #expect(h.controller.lockNotice == nil)
            act()
            #expect((h.controller.lockNotice != nil) == expected, "\(name)")
            #expect(h.editor.text == text && window.firstResponder === view, "\(name)")
        }
        for (name, characters) in [("a letter", "x"), ("a space", " "), ("Return", "\r"), ("Tab", "\t"), ("Delete", "\u{7F}"), ("か", "か")] {
            says(true, name) { view.keyDown(with: key(characters, in: h)) }
        }
        says(true, "a dead key") { view.keyDown(with: key("", in: h, .option, plain: "e")) }
        says(true, "Forward Delete") { view.doCommand(by: #selector(NSResponder.deleteForward(_:))) }
        for (name, characters, modifiers) in [("undo", "z", NSEvent.ModifierFlags.command), ("cut", "x", .command), ("paste", "v", .command), ("bold", "b", .command),
                                              ("heading", "1", [.command, .option]), ("replace", "f", [.command, .option]), ("move a line", "\u{F700}", [.command, .control])] {
            says(true, name) { NSApp.sendEvent(key(characters, in: h, modifiers)) }
        }
        says(true, "a drag") { _ = view.draggingEntered(Drag(NSPasteboard.general, over: view, at: 3)) }

        says(false, "arrows") { view.keyDown(with: key("\u{F701}", in: h, [.function, .numericPad])) }
        says(false, "Escape") { view.keyDown(with: key("\u{1B}", in: h)) }
        for (name, characters) in [("copy", "c"), ("find", "f"), ("select all", "a")] {
            says(false, name) { NSApp.sendEvent(key(characters, in: h, .command)) }
        }
        says(false, "text on its way out") {
            let drag = Drag(NSPasteboard.general, over: view, at: 3)
            drag.draggingSource = view
            _ = view.draggingEntered(drag)
        }

        // Pasting into the find field is no edit of the document.
        let find = NSMenuItem()
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        view.performFindPanelAction(find)
        window.makeFirstResponder(h.editor.findBar!.field)
        #expect(window.firstResponder !== view)
        _ = NSApp.mainMenu!.performKeyEquivalent(with: key("v", in: h, .command))
        #expect(h.controller.lockNotice == nil)

        h.controller.isLocked = false
        #expect(view.overlays.count == 5)
        window.makeFirstResponder(view)
        view.keyDown(with: key("x", in: h))
        #expect(h.controller.lockNotice == nil)
    }

    @Test func theNoticeStaysOnceAndUnlocks() async throws {
        let h = try await Harness(Self.text), view = h.editor.textView, window = h.controller.window!
        defer { h.close() }
        window.makeFirstResponder(view)
        h.controller.isLocked = true
        view.keyDown(with: key("x", in: h))
        let notice = try #require(h.controller.lockNotice), room = window.contentView!
        for _ in 0..<5 { view.keyDown(with: key("x", in: h)) }
        #expect(h.controller.lockNotice === notice && room.subviews.count { $0 is LockNotice } == 1)
        for width: CGFloat in [1000, 520] {
            window.setContentSize(NSSize(width: width, height: 500))
            window.layoutIfNeeded()
            #expect(window.contentView!.frame.width == width)
            #expect(room.bounds.contains(notice.frame) && notice.frame.height > 20, "\(width) \(notice.frame)")
            let pane = room.convert(h.editor.bounds, from: h.editor)
            if width == 1000 { #expect(abs(notice.frame.midX - pane.midX) <= 1) }
            let button = notice.unlockButton
            #expect(room.hitTest(room.superview!.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), from: button)) === button)
        }
        if let path = ProcessInfo.processInfo.environment["STING_SHOTS"], let frame = room.superview, let image = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
            window.setContentSize(NSSize(width: 1000, height: 500))
            try await Task.sleep(for: .milliseconds(300))
            frame.cacheDisplay(in: frame.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(filePath: path + "/lock-notice.png"))
        }
        click(notice.unlockButton)
        #expect(!h.controller.isLocked && h.controller.lockNotice == nil && notice.superview == nil && window.firstResponder === view)
        h.type("x")
        #expect(h.editor.text != Self.text)
    }

    @Test func theNoticeGoesAwayByItself() async throws {
        let h = try await Harness(Self.text), view = h.editor.textView
        defer { h.close() }
        h.controller.window!.makeFirstResponder(view)
        h.controller.isLocked = true
        h.controller.lockNoticeTime = .milliseconds(200)
        var isPointerThere = true
        h.controller.isPointerOnLockNotice = { isPointerThere }
        view.keyDown(with: key("x", in: h))
        try await Task.sleep(for: .milliseconds(500))
        #expect(h.controller.lockNotice != nil, "not under the pointer")
        isPointerThere = false
        try await h.until("the notice to go") { h.controller.lockNotice == nil }
        #expect(h.controller.isLocked)
        view.keyDown(with: key("x", in: h))
        #expect(h.controller.lockNotice != nil, "it comes back")
        view.keyDown(with: key("\u{1B}", in: h))
        #expect(h.controller.lockNotice == nil, "Escape closes it")
    }

    // MARK: With other features

    @Test func anEmojiNameOpensNoList() async throws {
        let h = try await Harness("Done \n"), view = h.editor.textView
        defer { h.close(); Preference.emojiNames.isOn = true }
        Preference.emojiNames.isOn = true
        h.controller.window!.makeFirstResponder(view)
        h.select(5)
        h.controller.isLocked = true
        for c in [":", "t", "a"] { view.keyDown(with: key(c, in: h)) }
        #expect(h.controller.lockNotice?.pane === h.editor)
        for c in [":", "t", "a"] { h.type(c) } // as an input method does it
        #expect(!view.insertMenuOverlay.isOpen && !view.isInsertMenuVisible && h.editor.text == "Done \n")

        h.controller.isLocked = false
        for c in [":", "t", "a"] { h.type(c) }
        #expect(view.isInsertMenuVisible, "the same keys open it without the lock")
        h.controller.isLocked = true
        #expect(!view.insertMenuOverlay.isOpen && !view.isInsertMenuVisible)
        view.keyDown(with: key("\r", in: h)) // would choose from the list
        #expect(h.controller.lockNotice != nil && h.editor.text == "Done :ta\n")
    }

    @Test func goToLineWorks() async throws {
        let h = try await Harness((1...400).map { "line \($0)\n" }.joined()), view = h.editor.textView, window = h.controller.window!
        defer { h.close() }
        let saved = NSApp.mainMenu, delegate = AppDelegate()
        NSApp.mainMenu = MainMenu.make(recents: delegate)
        defer { NSApp.mainMenu = saved }
        window.makeFirstResponder(view)
        h.controller.isLocked = true
        #expect(h.controller.lockedShortcuts?.refuse(key("l", in: h, .command)) == false)
        h.controller.goToLine(nil)
        let field = try #require(h.controller.goToLineBar?.field), input = try #require(field.currentEditor() as? NSTextView)
        #expect(h.controller.lockedShortcuts?.refuse(key("v", in: h, .command)) == false, "a number can be pasted into the field")
        input.insertText("200:3", replacementRange: NSRange(location: NSNotFound, length: 0))
        input.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(view.selectedRange() == NSRange(location: h.editor.index.start(of: 199) + 2, length: 0))
        #expect(h.editor.visibleLines().contains(199) && window.firstResponder === view)
        #expect(h.controller.lockNotice == nil && h.controller.isLocked)
    }

    @Test func lineNumbersAreDrawnBehindTheLock() async throws {
        let file = try write("one\ntwo\n"), h = try await Harness(contentsOf: file), view = h.editor.textView, wasOn = Preference.lineNumbers.isOn
        defer { h.close(); Preference.lineNumbers.isOn = wasOn }
        Preference.lineNumbers.isOn = false
        h.controller.window!.makeFirstResponder(view)
        h.controller.isLocked = true
        #expect(view.overlays.first === view.lineNumbers && view.overlays.last === view.lockOverlay, "the lock is asked first about keys")
        h.controller.toggleLineNumbers(nil)
        func numbers() -> [Int] { view.lineNumbers.numbers(in: view.visibleRect).map(\.number) }
        #expect(view.lineNumbers.isShown && numbers() == [1, 2, 3])
        try Data("zero\none\ntwo\n".utf8).write(to: file, options: .atomic)
        try await h.until("the new text") { h.editor.text.hasPrefix("zero") }
        #expect(numbers() == [1, 2, 3, 4])
        view.keyDown(with: key("x", in: h))
        #expect(h.controller.lockNotice != nil && h.editor.text == "zero\none\ntwo\n")
        h.controller.toggleLineNumbers(nil)
        #expect(!view.lineNumbers.isShown)
    }

    @Test func copyAsRichTextWorks() async throws {
        precondition(NSPasteboard.general.name != NSPasteboard.Name("Apple CFPasteboard general"))
        let h = try await Harness("Some **bold** words\n"), board = NSPasteboard.general, delegate = AppDelegate()
        defer { h.close() }
        let item = try #require(MainMenu.make(recents: delegate).item(withTitle: "Edit")?.submenu?.item(withTitle: "Copy as Rich Text"))
        h.controller.window!.makeFirstResponder(h.editor.textView)
        h.controller.isLocked = true
        for (selection, markdown) in [(NSRange(location: 5, length: 8), "**bold**"), (NSRange(location: 0, length: 0), "Some **bold** words\n")] {
            board.clearContents()
            h.select(selection.location, selection.length)
            #expect(h.controller.validateMenuItem(item))
            h.controller.copyAsRichText(nil)
            try await h.until("copied", .seconds(20)) { h.controller.richTextCopy == nil }
            #expect(board.string(forType: .string) == markdown)
            #expect(board.string(forType: .html)?.contains("bold</") == true && board.data(forType: .rtf) != nil)
        }
        #expect(h.controller.lockNotice == nil)
    }

    @Test func theWordCountStays() async throws {
        let usual = DocumentWindowController.defaults
        DocumentWindowController.defaults = MemoryDefaults()
        defer { DocumentWindowController.defaults = usual }
        let file = try write("one two three\n"), h = try await Harness(contentsOf: file)
        defer { h.close() }
        func says(_ start: String) async throws { try await h.until(start) { h.controller.window!.subtitle.hasPrefix(start) } }
        h.controller.isLocked = true
        h.controller.toggleWordCount(nil)
        try await says("3 words")
        h.select(0, 7)
        try await says("Selected: 2 words")
        h.select(0)
        try Data("one two three four\n".utf8).write(to: file, options: .atomic)
        try await says("4 words")
    }

    /// In each layout, in a window that opens for it and in one that is open.
    @Test(arguments: [OpeningLayout.editor, .split, .preview]) func theCommandLineToolGoesToTheLine(layout: OpeningLayout) async throws {
        OpeningLayout.current = layout
        defer { OpeningLayout.current = .split }
        let file = try write((1...600).map { "Line \($0)\n\n" }.joined())
        LockedFiles.set(true, for: file)
        for (line, column) in [(801, 3), (301, 1)] {
            await ToolRequests.open(OpenRequest(files: [.init(path: file.path(percentEncoded: false), line: line, column: column)]))
            let document = try #require(NSDocumentController.shared.document(for: file) as? MarkdownDocument), c = document.windowController!
            for _ in 0..<800 where c.window!.toolbar!.items.count < 4 { try await Task.sleep(for: .milliseconds(5)) } // with the lock
            #expect(c.isLocked && lockItem(c) != nil && c.lockNotice == nil && c.layout.rawValue == ["editor": 0, "split": 1, "preview": 2][layout.rawValue])
            #expect(c.editor.textView.selectedRange() == NSRange(location: c.editor.index.start(of: line - 1) + column - 1, length: 0))
            #expect(abs(c.lineInView - Double(line - 1)) < 1.5, "\(c.lineInView)")
            if let preview = c.preview, let pipeline = c.pipeline {
                preview.keepRenderingWhenHidden()
                var shown = -1.0
                for _ in 0..<400 where abs(shown - Double(line - 1)) >= 2.5 {
                    try await Task.sleep(for: .milliseconds(10))
                    if pipeline.confirmedGeneration == pipeline.generation, let place = await preview.position() { shown = pipeline.shown.line(for: place) }
                }
                #expect(abs(shown - Double(line - 1)) < 2.5, "the preview is at \(shown)")
            }
        }
        NSDocumentController.shared.document(for: file)?.close()
    }

    @Test func theMenuAndTheToolbarShowTheLock() async throws {
        let h = try await Harness("one\n"), delegate = AppDelegate()
        defer { h.close() }
        let menu = MainMenu.make(recents: delegate), file = menu.item(withTitle: "File")!.submenu!, item = try #require(file.item(withTitle: "Lock Document"))
        #expect(item.keyEquivalent == "l" && item.keyEquivalentModifierMask == [.command, .control])
        let taken = menu.items.flatMap { $0.submenu!.items }.filter { $0.keyEquivalent == "l" && $0.keyEquivalentModifierMask == [.command, .control] }
        #expect(taken == [item])
        try await h.until("the toolbar") { h.controller.window!.toolbar!.items.count == 3 }
        #expect(h.controller.validateMenuItem(item) && item.state == .off && lockItem(h) == nil)
        for responder in [h.editor.textView, h.preview] as [NSResponder] { // wherever the keyboard is
            h.controller.window!.makeFirstResponder(responder)
            #expect(h.controller.window!.firstResponder!.tryToPerform(item.action!, with: item) || h.controller.window!.windowController!.tryToPerform(item.action!, with: item))
            #expect(h.controller.validateMenuItem(item) && item.state == .on && h.controller.isLocked)
            let button = try #require(lockItem(h))
            #expect(button.image?.accessibilityDescription == "Locked" && button.isNavigational, "beside the title")
            _ = (button.target as! NSObject).perform(button.action!, with: button)
            #expect(h.controller.validateMenuItem(item) && item.state == .off && !h.controller.isLocked && lockItem(h) == nil)
        }
        if let path = ProcessInfo.processInfo.environment["STING_SHOTS"], let view = h.controller.window!.contentView?.superview, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            h.controller.isLocked = true
            try await Task.sleep(for: .milliseconds(300))
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(filePath: path + "/locked.png"))
        }
    }

    @Test func aFileStaysLockedUntilItIsUnlocked() async throws {
        let file = try write(), other = try write()
        var h = try await Harness(contentsOf: file)
        #expect(!h.controller.isLocked)
        h.controller.isLocked = true
        h.close()
        h = try await Harness(contentsOf: file)
        try await h.until("the toolbar") { lockItem(h) != nil }
        #expect(h.controller.isLocked && !h.editor.textView.isEditable)
        #expect(FileManager.default.isWritableFile(atPath: file.path(percentEncoded: false)), "the file itself is not locked")
        // Under a new name too, and the old name is free again.
        let renamed = file.deletingLastPathComponent().appending(path: "b.md")
        try await h.document.move(to: renamed)
        #expect(LockedFiles.contains(renamed) && !LockedFiles.contains(file))
        let another = try await Harness(contentsOf: other)
        #expect(!another.controller.isLocked)
        another.close()
        h.controller.isLocked = false
        h.close()
        h = try await Harness(contentsOf: renamed)
        #expect(!h.controller.isLocked)
        h.close()
    }

    /// The window goes on with another file, and the lock is the file's.
    @Test func inAFolderWindowTheLockBelongsToTheFile() async throws {
        let f = try await FolderHarness(["a.md": "# A", "b.md": "# B"])
        defer { f.close() }
        let a = f.url.appending(path: "a.md"), b = f.url.appending(path: "b.md")
        await f.show("a.md")
        try await f.until("the toolbar") { f.controller.window!.toolbar!.items.count == 3 }
        f.controller.toggleLock(nil)
        f.type("x")
        f.controller.editor.textView.doCommand(by: #selector(NSResponder.deleteForward(_:)))
        #expect(f.text == "# A" && f.controller.lockNotice != nil && LockedFiles.contains(a))

        await f.show("b.md")
        #expect(f.shown == "b.md" && !f.controller.isLocked && lockItem(f.controller) == nil && f.controller.lockNotice == nil)
        #expect(LockedFiles.contains(a) && !LockedFiles.contains(b), "leaving a file does not unlock it")
        f.document!.undoManager!.asOneStep { f.type("x") }
        #expect(f.text == "x# B")
        f.document!.undoManager!.undo()
        #expect(f.text == "# B")

        await f.show("a.md")
        #expect(f.shown == "a.md" && f.controller.isLocked && lockItem(f.controller) != nil)
        f.type("x")
        #expect(f.text == "# A")
        f.controller.toggleLock(nil)
        #expect(!LockedFiles.contains(a))
        f.type("x")
        #expect(f.text == "x# A")
    }

    @Test func newDocumentsAndCopiesAreNotLocked() async throws {
        let h = try await Harness(contentsOf: write())
        defer { h.close() }
        h.controller.isLocked = true
        let copy = try h.document.duplicate() as! MarkdownDocument
        defer { copy.updateChangeCount(.changeCleared); copy.close() }
        if copy.windowController == nil { copy.makeWindowControllers() }
        #expect(!copy.windowController!.isLocked && copy.windowController!.editor.textView.isEditable && h.controller.isLocked)
        let new = try await Harness("")
        #expect(!new.controller.isLocked)
        new.close()
    }

    @Test func onlyTheOldestLocksAreForgotten() {
        func file(_ i: Int) -> URL { URL(filePath: "/nowhere/\(i).md") }
        for i in 0..<LockedFiles.limit + 2 { LockedFiles.set(true, for: file(i)) }
        #expect(!LockedFiles.contains(file(0)) && !LockedFiles.contains(file(1)) && LockedFiles.contains(file(2)) && LockedFiles.contains(file(LockedFiles.limit + 1)))
        for i in 2..<LockedFiles.limit + 2 { LockedFiles.set(false, for: file(i)) }
        #expect(SourceTextView.defaults.dictionary(forKey: "lockedFiles") == nil)
    }
}
