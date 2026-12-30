import AppKit
import MarkdownCore
import Testing
@testable import AppCore
@testable import PreviewCore

/// What another program changes in an open file is marked, and brought into view.
@MainActor @Suite(.serialized) struct ChangeMarkTests {
    init() {
        useOwnSettings()
        OutsideChanges.stay = .seconds(30)
        OutsideChanges.isReaderBusy = { _ in false }
    }

    /// `write` stands for the other program.
    private func open(_ text: String, layout: DocumentWindowController.Layout = .split) async throws -> (Harness, write: (String) throws -> Void) {
        let file = try temporaryFolder().appending(path: "a.md")
        try Data(text.utf8).write(to: file)
        let h = try await Harness(contentsOf: file)
        h.editor.isWindowVisible = { true }
        if layout != .split {
            let item = NSMenuItem()
            item.tag = layout.rawValue
            h.controller.changeLayout(item)
        }
        return (h, { try Data($0.utf8).write(to: file) })
    }

    private func reload(_ h: Harness, _ text: String) async throws {
        try await h.until("reload") { h.editor.text == text }
        if h.controller.layout != .editor { try await h.settle() }
    }

    /// The text of each marked block, with a sign for removals.
    private func marks(_ h: Harness) async throws -> [String] {
        try await h.js("""
            return [...document.querySelectorAll('.changed, .cut-above, .cut-below')].map(b =>
              (b.classList.contains('cut-above') ? '^' : '') + (b.classList.contains('changed') ? b.textContent.trim() : '') + (b.classList.contains('cut-below') ? '$' : ''))
            """) as? [String] ?? []
    }
    private func isInView(_ h: Harness, _ text: String) async throws -> Bool {
        try await h.preview.call("""
            const b = [...document.querySelectorAll('.block')].find(b => b.textContent.trim() === text).getBoundingClientRect();
            return b.top >= 0 && b.bottom <= innerHeight
            """, ["text": text]) as? Bool == true
    }
    private func scrollTop(_ h: Harness) async throws -> Double { try await h.js("return scrollY") as? Double ?? -1 }

    private static let long = (0..<400).map { "Line \($0)\n\n" }.joined()

    @Test func marksOnlyWhatDiffersInBothPanes() async throws {
        let text = "# Title\n\nOne\n\nTwo\n\nThree\n\nFour\n\nFive\n"
        let (h, write) = try await open(text)
        defer { h.close() }
        let new = "# Title\n\n1\n\nTwo\n\nThree\n\nFive\n\nSix\n"
        try write(new)
        try await reload(h, new)
        #expect(h.controller.changes?.lines == [2..<3, 8..<8, 10..<11])
        try await h.until("marks") { try await marks(h) == ["1", "^", "Six"] }
        let overlay = h.editor.textView.changeOverlay
        #expect(overlay.marks.count == 3)
        for (i, line) in [2, 8, 10].enumerated() {
            let mark = try #require(overlay.marks[i]).frame, row = h.editor.textRect(ofLine: line)
            #expect(i == 1 ? abs(mark.maxY - row.minY) < 6 : mark.minY <= row.minY + 1 && mark.maxY >= row.maxY - 1, "\(mark) at \(row)")
        }
        // They are in the way of nothing.
        #expect(overlay.shown.isEmpty)
        let point = NSPoint(x: 60, y: h.editor.textRect(ofLine: 2).midY)
        #expect(h.editor.textView.hitTest(h.editor.textView.convert(point, to: h.editor.textView.superview)) === h.editor.textView)
        #expect(try await h.pageMatchesText())
        #expect(!h.document.isDocumentEdited)
    }

    @Test func marksGoAway() async throws {
        OutsideChanges.stay = .milliseconds(300)
        let (h, write) = try await open("One\n\nTwo\n")
        defer { h.close() }
        var isVisible = false
        h.editor.isWindowVisible = { isVisible }
        try write("One\n\n2\n")
        try await reload(h, "One\n\n2\n")
        try await h.until("marks") { try await marks(h) == ["2"] }
        try await Task.sleep(for: .milliseconds(700))
        #expect(try await marks(h) == ["2"], "nobody has seen them yet")
        isVisible = true
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: h.controller.window)
        try await h.until("fading") { try await h.js("return document.querySelectorAll('.fading').length") as? Int == 1 }
        #expect(h.controller.changes?.isMarking == false)
        try await h.until("no marks") { try await marks(h).isEmpty }
        try await h.until("no marks in the source") { h.editor.textView.subviews.allSatisfy { $0.frame.width < h.editor.textView.frame.width } }
        #expect(try await h.js("return document.querySelectorAll('.fading').length") as? Int == 0)
        #expect(h.controller.changes?.lines == [2..<3], "for going to it")
    }

    @Test func ownChangesMarkNothing() async throws {
        let (h, write) = try await open("One\n\nTwo\n")
        defer { h.close() }
        h.type("x")
        h.document.undoManager?.undo()
        h.type("y")
        try await h.document.save(to: h.document.fileURL!, ofType: MarkdownDocument.typeName, for: .saveOperation)
        try await Task.sleep(for: .milliseconds(300))
        try await h.settle()
        #expect(h.controller.changes == nil)
        // An edit ends the marks, and so does undoing the reload.
        for edit in [{ h.type("z") }, { h.document.undoManager?.undo() }] {
            let new = h.editor.text + "\nMore\n"
            try await h.until("saved") { !h.document.isDocumentEdited }
            try write(new)
            try await reload(h, new)
            try await h.until("marks") { try await marks(h) == ["More"] }
            edit()
            #expect(h.controller.changes?.lines.isEmpty == true && h.editor.textView.changeOverlay.marks.isEmpty)
            try await h.settle()
            #expect(try await marks(h).isEmpty)
            try await h.document.save(to: h.document.fileURL!, ofType: MarkdownDocument.typeName, for: .saveOperation)
        }
        // Revert to Saved. The user knows what that does.
        try h.document.read(from: Data("Other\n\nMore\n".utf8), ofType: MarkdownDocument.typeName)
        try await h.settle()
        #expect(try await marks(h).isEmpty)
    }

    @Test(arguments: [DocumentWindowController.Layout.split, .editor, .preview]) func goesToTheFirstChange(layout: DocumentWindowController.Layout) async throws {
        let (h, write) = try await open(Self.long, layout: layout)
        defer { h.close() }
        let new = Self.long.replacing("Line 250\n", with: "New 250\n").replacing("Line 350\n", with: "New 350\n")
        try write(new)
        try await reload(h, new)
        if layout != .preview { try await h.until("the source") { h.editor.visibleLines().contains(500) && !h.editor.isGliding } }
        if layout != .editor {
            try await h.until("the preview") { try await isInView(h, "New 250") }
            #expect(try await marks(h) == ["New 250", "New 350"])
        }
        if layout == .split { try await h.panesAgree() }
        #expect(h.controller.changes?.current == 0)
        #expect(h.editor.textView.selectedRange().location == 0, "the caret stays")

        h.controller.showNextChange(nil)
        #expect(h.controller.changes?.current == 1)
        if layout != .preview { try await h.until("the source") { h.editor.visibleLines().contains(700) } }
        if layout != .editor { try await h.until("the preview") { try await isInView(h, "New 350") } }
        h.controller.showNextChange(nil)
        #expect(h.controller.changes?.current == 0)
        h.controller.showPreviousChange(nil)
        #expect(h.controller.changes?.current == 1)
    }

    @Test func staysWhereAChangeIsInView() async throws {
        let (h, write) = try await open(Self.long)
        defer { h.close() }
        let before = (try await scrollTop(h), h.editor.contentView.bounds.minY)
        let new = Self.long.replacing("Line 3\n", with: "New 3\n").replacing("Line 350\n", with: "New 350\n")
        try write(new)
        try await reload(h, new)
        try await h.until("a decision") { h.controller.changes?.current == 0 }
        try await Task.sleep(for: .milliseconds(300))
        let now = (try await scrollTop(h), h.editor.contentView.bounds.minY)
        #expect(abs(now.0 - before.0) < 40 && abs(now.1 - before.1) < 40, "\(before) to \(now)") // the strip above the text
    }

    @Test func aBusyReaderStays() async throws {
        let (h, write) = try await open(Self.long)
        defer { h.close() }
        let before = (try await scrollTop(h), h.editor.contentView.bounds.minY)
        var text = Self.long.replacing("Line 1\n", with: "New 1\n"), asked = 0
        try write(text)
        try await reload(h, text)
        try await h.until("a decision") { h.controller.changes?.current == 0 }
        OutsideChanges.isReaderBusy = { _ in asked += 1; return true }
        text = text.replacing("Line 350\n", with: "New 350\n")
        try write(text)
        try await h.until("the question") { asked == 1 }
        try await Task.sleep(for: .milliseconds(300))
        let now = (try await scrollTop(h), h.editor.contentView.bounds.minY)
        #expect(abs(now.0 - before.0) < 40 && abs(now.1 - before.1) < 40, "\(before) to \(now)") // the strip above the text
        #expect(h.controller.changes?.lines == [700..<701] && h.controller.changes?.current == nil)
    }

    @Test func theNextReloadReplacesTheMarks() async throws {
        let (h, write) = try await open("One\n\nTwo\n\nThree\n")
        defer { h.close() }
        try write("One\n\n2\n\nThree\n")
        try await h.until("first") { h.editor.text.contains("2") }
        try write("One\n\n2\n\n3\n")
        try await reload(h, "One\n\n2\n\n3\n")
        try await h.until("marks") { try await marks(h) == ["3"] }
        #expect(h.editor.textView.changeOverlay.marks.count == 1)
        // The same text again, and another date.
        try write("One\n\n2\n\n3\n")
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await marks(h) == ["3"])
        // Nothing is left to compare with.
        try write("Another text\n")
        try await reload(h, "Another text\n")
        #expect(try await marks(h).isEmpty && h.editor.textView.changeOverlay.marks.isEmpty)
    }

    @Test func theSameTextMarksNothing() async throws {
        let (h, write) = try await open("One\n\nTwo\n")
        defer { h.close() }
        try write("One\n\nTwo\n")
        try await Task.sleep(for: .milliseconds(300))
        #expect(h.controller.changes == nil)
        try write("One\n\n\nTwo\n")
        try await reload(h, "One\n\n\nTwo\n")
        #expect(try await marks(h).isEmpty && h.controller.changes?.lines.isEmpty == true)
    }

    /// Its preview is made again when the window returns, and only then is there a page to mark anything in.
    @Test func aWindowThatWasPutAwayShowsTheMarksWhenItReturns() async throws {
        let limit = WindowAbsence.limit
        WindowAbsence.limit = .milliseconds(300)
        defer { WindowAbsence.limit = limit }
        let (h, write) = try await open("One\n\nTwo\n")
        defer { h.close() }
        let window = h.controller.window!, other = try await Harness("other") // a tab in front of it
        defer { other.close() }
        try await h.until("freed") { h.controller.isPreviewFreed }
        try write("One\n\n2\n")
        try await h.until("reload") { h.editor.text == "One\n\n2\n" }
        #expect(h.controller.changes?.lines == [2..<3])
        try await Task.sleep(for: .milliseconds(200))
        #expect(h.preview.value(forKey: "_webProcessIdentifier") as? pid_t ?? 0 == 0, "marking starts no process")
        window.tabGroup!.selectedWindow = window
        h.preview.keepRenderingWhenHidden()
        try await h.settle()
        try await h.until("marks") { try await marks(h) == ["2"] }
    }

    @Test func anotherFileInAFolderWindowHasNoneOfTheMarks() async throws {
        let f = try await FolderHarness(["a.md": "One\n\nTwo\n", "b.md": "Three\n\nFour\n"])
        defer { f.close() }
        await f.show("a.md")
        f.controller.editor.isWindowVisible = { true }
        f.controller.preview!.keepRenderingWhenHidden()
        try await f.settle()
        func marked() async throws -> Int? { try await f.controller.preview!.call("return document.querySelectorAll('.changed').length") as? Int }
        try f.write("a.md", "One\n\n2\n")
        try await f.until("marks") { try await marked() == 1 }
        #expect(f.controller.editor.textView.changeOverlay.marks.count == 1)
        await f.show("b.md")
        try await f.settle()
        #expect(f.shown == "b.md" && f.controller.changes?.lines == [] && f.controller.changes?.isMarking == false)
        #expect(f.controller.editor.textView.changeOverlay.marks.isEmpty)
        #expect(try await marked() == 0)
        // The next change is marked in this file.
        try f.write("b.md", "3\n\nFour\n")
        try await f.until("marks in the other file") { try await marked() == 1 }
        #expect(f.controller.changes?.lines == [0..<1])
    }

    @Test func canBeTurnedOff() async throws {
        let (h, write) = try await open("One\n\nTwo\n")
        defer { h.close(); Preference.changeMarks.isOn = true }
        try write("One\n\n2\n")
        try await reload(h, "One\n\n2\n")
        try await h.until("marks") { try await marks(h) == ["2"] }
        Preference.changeMarks.isOn = false
        #expect(h.editor.textView.changeOverlay.marks.isEmpty)
        #expect(try await marks(h).isEmpty)
        try write("One\n\n3\n")
        try await reload(h, "One\n\n3\n")
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await marks(h).isEmpty && h.controller.changes?.lines.isEmpty == true)
    }

    @Test func marksStayOutOfFilesPaperAndCopies() async throws {
        let (h, write) = try await open("One\n\nTwo\n\nThree\n")
        defer { h.close() }
        let new = "One\n\n2\n"
        try write(new)
        try await reload(h, new)
        try await h.until("marks") { try await marks(h) == ["2"] }
        let text = TextSnapshot(copying: new as NSString)
        let page = String(decoding: try await HTMLExport.page(for: text, as: h.document.dialect, named: "a", folder: nil, allowsRemoteImages: false), as: UTF8.self)
        let paper = try await PrintPage.load(text, as: h.document.dialect, folder: nil, allowsRemoteImages: false, paper: NSSize(width: 595, height: 842))
        let printed = try #require(try await paper.call("return document.documentElement.outerHTML") as? String)
        for made in [page, printed] {
            #expect(made.contains("<p>2</p>"))
            for name in ["changed", "cut-above", "cut-below", "fading"] { #expect(!made.contains(name)) }
        }
        #expect(try await h.js("return preview.html().join()") as? String == "<p>One</p>\n,<p>2</p>\n")
        #expect(try Data(contentsOf: h.document.fileURL!) == Data(new.utf8))
        // Copying takes the elements around the blocks along.
        _ = try await h.js("document.dispatchEvent(new ClipboardEvent('copy', { bubbles: true }))")
        #expect(try await marks(h).isEmpty)
    }

    /// The other program's version instead of unsaved edits: what differs from those is marked.
    @Test func theReloadButtonMarksToo() async throws {
        let (h, write) = try await open("One\n\nTwo\n\nThree\n")
        defer { h.close() }
        h.type("My ")
        try await h.until("edited mark") { h.document.isDocumentEdited }
        try write("One\n\nTwo\n\n3\n")
        try await h.until("the notice") { h.controller.changeNotice != nil }
        #expect(h.controller.changes == nil)
        let button = try #require(h.controller.changeNotice?.reloadButton)
        button.sendAction(button.action, to: button.target)
        try await reload(h, "One\n\nTwo\n\n3\n")
        try await h.until("marks") { try await marks(h) == ["One", "3"] }
    }

    @Test func aDocumentWithMarksIsReleased() async throws {
        weak var editor: EditorView?
        weak var changes: OutsideChanges?
        do {
            let (h, write) = try await open("One\n\nTwo\n")
            try write("One\n\n2\n")
            try await reload(h, "One\n\n2\n")
            editor = h.editor
            changes = h.controller.changes
            #expect(changes?.isMarking == true)
            h.close()
        }
        for _ in 0..<100 where editor != nil || changes != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(editor == nil && changes == nil)
    }

    /// Names in the document that shadow what the script needs, and that it uses itself.
    @Test func documentsCannotGetInTheWay() async throws {
        let text = "<img name=\"adoptedStyleSheets\"><p class=\"changed\">a</p>\n\n<form><input name=\"classList\"></form>\n\nOne\n"
        let (h, write) = try await open(text)
        defer { h.close() }
        try write(text + "\nTwo\n")
        try await reload(h, text + "\nTwo\n")
        try await h.until("the mark") {
            try await h.js("return [...document.querySelectorAll('.changed')].map(e => e.textContent.trim() + ':' + getComputedStyle(e, '::before').position).join()") as? String == "a:static,Two:absolute"
        }
    }
}
