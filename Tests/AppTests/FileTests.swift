import AppKit
import MarkdownCore
import TestCorpus
import Testing
@testable import AppCore
@testable import PreviewCore

@MainActor @Suite(.serialized) struct FileTests {
    @Test func previewRecoversWhenWebKitCrashes() async throws {
        let h = try await Harness("# Still here")
        defer { h.close() }
        h.preview.onCrash()
        h.type("a")
        try await h.settle()
        try await h.until("page restored") { try await h.pageMatchesText() }
    }

    @Test func hiddenPreviewCatchesUpWhenShown() async throws {
        let h = try await Harness("start")
        defer { h.close() }
        let item = NSMenuItem()
        item.tag = DocumentWindowController.Layout.editor.rawValue
        h.controller.changeLayout(item)
        h.select(5)
        h.type(" more")
        try await Task.sleep(for: .milliseconds(100))
        #expect(h.pipeline.shownGeneration < h.pipeline.generation)
        item.tag = DocumentWindowController.Layout.split.rawValue
        h.controller.changeLayout(item)
        try await h.settle()
        #expect(try await h.pageMatchesText())
    }

    @Test(arguments: [true, false]) func externalChangesAppearWithoutMarkingTheDocumentEdited(atomically: Bool) async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "a.md")
        try Data("one\n\ntwo\n".utf8).write(to: file)
        let h = try await Harness(contentsOf: file)
        defer { h.close() }
        for text in ["one\n\ntwo changed\n", "zero\n\none\n\ntwo changed\n"] { // twice: the watch must survive a replaced file
            if atomically { try Data(text.utf8).write(to: file, options: .atomic) } else {
                let handle = try FileHandle(forWritingTo: file)
                try handle.truncate(atOffset: 0)
                try handle.write(contentsOf: Data(text.utf8))
                try handle.close()
            }
            try await h.until("reload") { h.editor.text == text }
            try await Task.sleep(for: .milliseconds(100))
            #expect(!h.document.isDocumentEdited)
        }
        try await h.settle()
        #expect(try await h.pageMatchesText())
    }

    @Test func unsavedEditsSurviveAnExternalChange() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "a.md")
        try Data("one\n".utf8).write(to: file)
        let h = try await Harness(contentsOf: file)
        defer { h.close() }
        h.type("mine ")
        try await Task.sleep(for: .milliseconds(20))
        #expect(h.document.isDocumentEdited)
        try Data("theirs\n".utf8).write(to: file)
        try await Task.sleep(for: .milliseconds(400))
        #expect(h.editor.text == "mine one\n")
    }

    @Test func savingKeepsTheFileFormat() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "a.md")
        try (Data([0xEF, 0xBB, 0xBF]) + Data("one\r\ntwo\r\n".utf8)).write(to: file)
        let h = try await Harness(contentsOf: file)
        defer { h.close() }
        h.type("x")
        try await h.document.save(to: file, ofType: MarkdownDocument.typeName, for: .saveOperation)
        #expect(try Data(contentsOf: file) == Data([0xEF, 0xBB, 0xBF]) + Data("xone\r\ntwo\r\n".utf8))
    }

    @Test func closedDocumentsAreReleased() async throws {
        weak var editor: EditorView?
        weak var preview: PreviewView?
        do {
            let h = try await Harness("bye")
            editor = h.editor
            preview = h.preview
            h.close()
        }
        for _ in 0..<100 where editor != nil || preview != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(editor == nil)
        #expect(preview == nil)
    }

    private func document(_ name: String, _ text: String) async throws -> (Harness, URL) {
        let file = try temporaryFolder().appending(path: name)
        try Data(text.utf8).write(to: file)
        return (try await Harness(contentsOf: file), file)
    }
    private func onDisk(_ file: URL) throws -> String { String(decoding: try Data(contentsOf: file), as: UTF8.self) }
    private func autosave(_ h: Harness) async -> (any Error)? {
        await withCheckedContinuation { c in h.document.autosave(withImplicitCancellability: false) { c.resume(returning: $0) } }
    }

    @Test(arguments: ["notes.txt", "README", "a.mdx", "b.md", "c.markdown"]) func savingKeepsTheFileName(name: String) async throws {
        let (h, file) = try await document(name, "one")
        defer { h.close() }
        h.type("x")
        try await h.until("edited mark") { h.document.isDocumentEdited } // AppKit sets it when the event ends
        #expect(await autosave(h) == nil)
        let names = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path())
        #expect(names == [name], "found \(names)")
        #expect(try onDisk(file) == "xone")
    }

    /// Other files are only shown in Finder, which a test should not make happen.
    @Test func linksToMarkdownAndTextFilesOpenInSting() async throws {
        let names = ["b.md", "c.markdown", "d.mdown", "e.mkd", "f.mdx", "G.MDX", "h.txt"]
        let (h, file) = try await document("a.md", names.map { "[\($0)](\($0))" }.joined(separator: " "))
        defer { h.close() }
        for name in names { try Data("x".utf8).write(to: file.deletingLastPathComponent().appending(path: name)) }
        var opened: [String] = []
        h.preview.onOpenDocument = { file, _ in opened.append(file.lastPathComponent) }
        for (i, name) in names.enumerated() {
            _ = try await h.js("document.links[\(i)].click()")
            try await h.until("opening \(name)") { opened.last == name }
        }
        #expect(opened == names)
    }

    @Test func filesOpenedThroughALinkCanBeSaved() async throws {
        let folder = try temporaryFolder()
        let target = folder.appending(path: "AGENTS.md"), link = folder.appending(path: "CLAUDE.md")
        try Data("one".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        Harness.startApp()
        let opened: NSDocument? = await withCheckedContinuation { c in
            NSDocumentController.shared.openDocument(withContentsOf: link, display: false) { document, _, _ in c.resume(returning: document) }
        }
        #expect(opened?.fileURL?.lastPathComponent == "AGENTS.md")
        opened?.close()
    }

    @Test func reloadLeavesNoOpenUndoGroupAndCanBeUndone() async throws {
        let (h, file) = try await document("a.md", "one")
        defer { h.close() }
        try Data("two".utf8).write(to: file)
        try await h.until("reload") { h.editor.text == "two" }
        #expect(h.document.undoManager?.groupingLevel == 0)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!h.document.isDocumentEdited)
        h.document.undoManager?.undo()
        #expect(h.editor.text == "one")
        #expect(h.document.undoManager?.groupsByEvent == true)
    }

    @Test(arguments: [false, true]) func writeRightAfterARenameIsNotOverwritten(edited: Bool) async throws {
        let (h, file) = try await document("a.md", "one")
        defer { h.close() }
        let moved = file.deletingLastPathComponent().appending(path: "b.md")
        if edited { h.type("x") }
        try FileManager.default.moveItem(at: file, to: moved)
        try Data("theirs".utf8).write(to: moved)
        // What AppKit does once it notices the move, new date included.
        h.document.fileURL = moved
        h.document.fileModificationDate = try FileManager.default.attributesOfItem(atPath: moved.path())[.modificationDate] as? Date
        if edited {
            try await Task.sleep(for: .milliseconds(300))
            #expect(h.document.fileModificationDate == .distantPast)
            #expect(h.editor.text == "xone")
        } else {
            try await h.until("reload") { h.editor.text == "theirs" }
        }
        #expect(try onDisk(moved) == "theirs")
    }

    @Test func changeSkippedDuringEditsAppearsAfterUndo() async throws {
        let (h, file) = try await document("a.md", "one")
        defer { h.close() }
        h.type("mine ")
        try await Task.sleep(for: .milliseconds(20))
        try Data("theirs".utf8).write(to: file)
        try await Task.sleep(for: .milliseconds(250))
        #expect(h.editor.text == "mine one")
        h.document.undoManager?.undo()
        try await h.until("their text") { h.editor.text == "theirs" }
    }

    @Test func truncationAndNormalizationChangesAreNoticed() async throws {
        let (h, file) = try await document("a.md", "caf\u{e9}\nmore")
        defer { h.close() }
        try Data("cafe\u{301}\nmore".utf8).write(to: file)
        try await h.until("decomposed text") { h.editor.text.utf16.count == 10 }
        truncate(file.path(), 4)
        try await h.until("shorter text") { h.editor.text == "cafe" }
    }

    @Test func fileThatReturnsMuchLaterIsStillWatched() async throws {
        let (h, file) = try await document("a.md", "one")
        defer { h.close() }
        try FileManager.default.removeItem(at: file)
        try await Task.sleep(for: .milliseconds(2_600))
        try Data("two".utf8).write(to: file)
        try await h.until("reload") { h.editor.text == "two" }
    }

    @Test func ownSaveDoesNotChangeTheFormat() async throws {
        let (h, file) = try await document("a.md", "one\r\ntwo\r\n")
        defer { h.close() }
        h.editor.textView.selectAll(nil)
        h.type("new")
        #expect(await autosave(h) == nil)
        try await Task.sleep(for: .milliseconds(250))
        h.type("\nline")
        #expect(await autosave(h) == nil)
        #expect(try onDisk(file) == "new\r\nline")
    }

    /// A document with an unsaved edit, whose file then changed.
    private func conflict() async throws -> (Harness, URL) {
        let (h, file) = try await document("a.md", "one")
        #expect(h.controller.changeNotice == nil)
        h.type("mine ")
        try await h.until("edited mark") { h.document.isDocumentEdited }
        try Data("theirs".utf8).write(to: file)
        try await h.until("notice") { h.controller.changeNotice != nil }
        #expect(h.editor.text == "mine one")
        return (h, file)
    }

    @Test func noticeReloadsAndUndoBringsTheEditsBack() async throws {
        let (h, file) = try await conflict()
        defer { h.close() }
        let button = try #require(h.controller.changeNotice?.reloadButton)
        // Not performClick: that stops the main run loop, which ends the test process, as no NSApplication is running.
        #expect(button.sendAction(button.action, to: button.target))
        try await h.until("their text") { h.editor.text == "theirs" }
        #expect(h.controller.changeNotice == nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!h.document.isDocumentEdited)
        h.document.undoManager?.undo()
        #expect(h.editor.text == "mine one")
        try await h.until("edited mark") { h.document.isDocumentEdited }
        #expect(try onDisk(file) == "theirs")
    }

    @Test func noticeGoesAwayWhenTheFileIsPutBack() async throws {
        let (h, file) = try await conflict()
        defer { h.close() }
        try Data("one".utf8).write(to: file)
        try await h.until("no notice") { h.controller.changeNotice == nil }
        #expect(h.editor.text == "mine one")
        #expect(h.document.isDocumentEdited)
    }

    @Test func noticeGoesAwayWhenTheEditsAreUndone() async throws {
        let (h, _) = try await conflict()
        defer { h.close() }
        h.document.undoManager?.undo()
        try await h.until("their text") { h.editor.text == "theirs" }
        #expect(h.controller.changeNotice == nil)
    }

    @Test func noticeGoesAwayWhenTheEditsAreSavedOverTheChange() async throws {
        let (h, file) = try await conflict()
        defer { h.close() }
        // What Save Anyway does in AppKit's prompt: takes on the file's date, then saves.
        h.document.fileModificationDate = try FileManager.default.attributesOfItem(atPath: file.path())[.modificationDate] as? Date
        try await h.document.save(to: file, ofType: MarkdownDocument.typeName, for: .saveOperation)
        try await h.until("no notice") { h.controller.changeNotice == nil }
        #expect(try onDisk(file) == "mine one")
    }

    @Test func noticeKeepsTheWindowSizeAndCoversNoText() async throws {
        let (h, _) = try await conflict()
        defer { h.close() }
        let window = h.controller.window!, view = try #require(h.controller.changeNotice?.view)
        window.layoutIfNeeded()
        #expect(window.frame.size == NSSize(width: 1000, height: 700))
        #expect(!view.convert(view.bounds, to: nil).intersects(h.editor.convert(h.editor.bounds, to: nil)))
        if let path = ProcessInfo.processInfo.environment["NOTICE_PNG"], let frame = window.contentView?.superview {
            let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds)!
            frame.cacheDisplay(in: frame.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: path))
        }
    }
}
