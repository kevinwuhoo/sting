import AppKit
import Testing
@testable import AppCore

/// What the menu of the file list does to the disk and to open documents.
@MainActor @Suite(.serialized) struct FileOperationTests {
    /// Stands in for the Trash of whoever runs the tests.
    private let trash: URL

    init() throws {
        let trash = try temporaryFolder()
        self.trash = trash
        FolderHarness.hasOwnTrash = true
        FileOperations.trash = { try FileManager.default.moveItem(at: $0, to: trash.appending(path: $0.lastPathComponent)) }
    }

    private func inTrash(_ name: String) -> String? { (try? Data(contentsOf: trash.appending(path: name))).map { String(decoding: $0, as: UTF8.self) } }

    @Test func renamingTakesOpenDocumentsAlong() async throws {
        let f = try await FolderHarness(["a.md": "one", "sub/b.md": "two", "taken.md": "mine"])
        defer { f.close() }
        await f.show("a.md")
        f.type("x")
        let first = f.document
        #expect(await f.folder.rename(try await f.node("a.md"), to: " new ")?.lastPathComponent == "new.md") // keeps its extension
        #expect(f.document === first && f.shown == "new.md" && f.onDisk("a.md") == nil)
        try await f.until("the mark") { f.files.shownPath == "new.md" && f.files.selectedNode?.path == "new.md" && f.rows == ["new.md", "sub", "taken.md"] }
        #expect(await f.document?.saveToLeave() == true)
        #expect(f.onDisk("new.md") == "xone" && f.onDisk("a.md") == nil)

        // Only the case changes, which is the same file to most volumes.
        #expect(await f.folder.rename(try await f.node("new.md"), to: "New.md") != nil)
        try await f.until("the case") { f.rows.contains("New.md") && f.shown == "New.md" }

        // A folder with an open document in it.
        await f.show("sub/b.md")
        try await f.until("the way there") { f.files.openFolders == ["sub"] }
        #expect(await f.folder.rename(try await f.node("sub"), to: "other") != nil)
        #expect(f.document?.fileURL?.path == f.url.path + "/other/b.md")
        try await f.until("still open") { f.rows == ["New.md", "other", " b.md", "taken.md"] && f.files.shownPath == "other/b.md" }
        f.type("y")
        #expect(await f.document?.saveToLeave() == true)
        #expect(f.onDisk("other/b.md") == "ytwo" && f.onDisk("sub/b.md") == nil)

        #expect(f.errors.isEmpty)
        for name in ["taken.md", "", "a/b", ".dot"] { #expect(await f.folder.rename(try await f.node("New.md"), to: name) == nil) }
        #expect(f.errors.count == 4 && f.onDisk("taken.md") == "mine" && f.onDisk("New.md") == "xone")
    }

    @Test func newFilesAreNamedAndShown() async throws {
        let f = try await FolderHarness(["Untitled.md": "mine", "sub/a.md": "a"])
        defer { f.close() }
        await f.folder.create(isFolder: false, near: try await f.node("sub/a.md")) // next to it
        try await f.until("a field") { f.files.selectedNode?.path == "sub/Untitled.md" }
        let field = try #require(f.controller.window?.firstResponder as? NSTextView)
        #expect(field.string == "Untitled.md" && field.selectedRange() == NSRange(location: 0, length: 8))
        field.insertText("plan", replacementRange: field.selectedRange())
        try f.write("sub/z.md", "") // the list must not change under the field
        try await Task.sleep(for: .milliseconds(500))
        #expect(field.string == "plan.md" && f.controller.window?.firstResponder === field)
        field.doCommand(by: #selector(NSResponder.insertNewline))
        try await f.until("the file") { f.shown == "plan.md" }
        try await f.until("the list") { f.rows == ["sub", " a.md", " plan.md", " z.md", "Untitled.md"] }
        #expect(f.onDisk("sub/plan.md") == "")

        await f.folder.create(isFolder: false, near: nil)
        try await f.until("another") { f.files.selectedNode?.path == "Untitled 2.md" }
        let second = try #require(f.controller.window?.firstResponder as? NSTextView)
        second.doCommand(by: #selector(NSResponder.cancelOperation))
        try await f.until("the second") { f.shown == "Untitled 2.md" }
        #expect(f.onDisk("Untitled.md") == "mine")

        await f.folder.create(isFolder: true, near: nil)
        try await f.until("a folder") { f.files.selectedNode?.path == "New Folder" }
        #expect(f.shown == "Untitled 2.md" && f.errors.isEmpty)
    }

    @Test func theTrashGetsTheNewestText() async throws {
        let f = try await FolderHarness(["a.md": "one", "sub/b.md": "two", "sub/c.md": "three"])
        defer { f.close() }
        await f.show("a.md")
        f.type("x")
        await f.folder.moveToTrash(try await f.node("a.md"))
        #expect(inTrash("a.md") == "xone" && f.onDisk("a.md") == nil)
        // The window stays, because it is the folder's only one.
        #expect(f.controller.window?.isVisible == true && f.document?.fileURL == nil && f.text == "" && f.rows == ["sub"])

        await f.show("sub/b.md")
        await f.show("sub/c.md", inNewTab: true)
        #expect(WindowFolder.windows(of: f.folder.folder).count == 2)
        await f.folder.moveToTrash(try await f.node("sub"))
        #expect(WindowFolder.windows(of: f.folder.folder).count == 1)
        #expect(f.rows.isEmpty && f.errors.isEmpty)
        #expect(FileManager.default.fileExists(atPath: trash.appending(path: "sub/c.md").path))
    }

    @Test func whatCannotBeSavedOrMovedStays() async throws {
        let f = try await FolderHarness(["b.md": "b"])
        defer { f.close() }
        try Data([0x63, 0x61, 0x66, 0xE9]).write(to: f.url.appending(path: "a.md"))
        await f.show("a.md")
        f.type("🙂")
        await f.folder.moveToTrash(try await f.node("a.md"))
        #expect(f.errors.count == 1 && f.text == "🙂café" && f.shown == "a.md" && inTrash("a.md") == nil)
        f.document?.undoManager?.undo()
        #expect(f.text == "café")

        await f.show("b.md")
        FileOperations.trash = { _ in throw CocoaError(.fileWriteNoPermission) }
        await f.folder.moveToTrash(try await f.node("b.md"))
        #expect(f.errors.count == 2 && f.onDisk("b.md") == "b")
        try await f.until("the file again") { f.shown == "b.md" && f.text == "b" }
    }

    @Test func theMenuFitsTheRow() async throws {
        let f = try await FolderHarness(["a.md": "", "sub/b.md": ""])
        defer { f.close() }
        func titles(_ node: Folder.Node?) -> [String] {
            let menu = NSMenu()
            f.files.fill(menu, for: node)
            return menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        }
        #expect(titles(try await f.node("a.md")) == ["Open", "Open in New Tab", "New File", "New Folder", "Rename…", "Move to Trash", "Reveal in Finder"])
        #expect(titles(try await f.node("sub")) == ["New File", "New Folder", "Rename…", "Move to Trash", "Reveal in Finder"])
        #expect(titles(nil) == ["New File", "New Folder", "Reveal in Finder"])

        // No line at either end, and never two together. AppKit adds one of its own to a menu that takes plug-ins.
        for i in 0...10_000 { FileManager.default.createFile(atPath: f.url.path + "/sub/\(i).x", contents: nil) }
        let sub = try await f.node("sub")
        await f.folder.folder.load(sub)
        let note = try #require(sub.children?.last)
        #expect(note.isNote && f.files.list.menu?.allowsContextMenuPlugIns == false)
        for node in [try await f.node("a.md"), sub, note, nil] {
            let menu = try #require(f.files.list.menu)
            f.files.fill(menu, for: node)
            let lines = menu.items.map(\.isSeparatorItem)
            #expect(lines.first == false && lines.last == false && !zip(lines, lines.dropFirst()).contains { $0 && $1 }, "\(node?.name ?? "empty area")")
        }

        // The keys of the list.
        func key(_ characters: String, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0)!
        }
        var commands: [FileSidebar.Command] = []
        f.files.onCommand = { command, _ in commands.append(command) }
        f.controller.showFiles(nil)
        f.files.list.selectRowIndexes([0], byExtendingSelection: false)
        f.files.list.keyDown(with: key("\r"))
        f.files.list.keyDown(with: key("\r", .command))
        f.files.list.keyDown(with: key("\u{7f}", .command))
        #expect(commands == [.open, .openInNewTab, .trash])
        f.files.list.keyDown(with: key("\u{1b}"))
        #expect(f.controller.window?.firstResponder === f.controller.editor.textView)
    }

    private static let tree = ["a/in/x.md": "x", "a/in/y.md": "y", "a/k.md": "k", "a/l.md": "l", "b/c/z.md": "z", "b/only.md": "o", "r.md": "r", "s.md": "s"]
    private static let allOpen = ["a", "a/in", "b", "b/c"]

    @Test func foldersStayOpenWhenFilesGo() async throws {
        let f = try await FolderHarness(Self.tree)
        defer { f.close() }
        await f.files.openFolders(Self.allOpen)
        await f.show("a/k.md")
        try await f.until("the selection") { f.files.selectedNode?.path == "a/k.md" }

        // The file in the window goes, and the row below takes its place.
        await f.folder.moveToTrash(try await f.node("a/k.md"))
        #expect(f.files.openFolders == Self.allOpen && f.files.selectedNode?.path == "a/l.md" && f.document?.fileURL == nil)
        // The last one in its folder.
        await f.folder.moveToTrash(try await f.node("a/l.md"))
        #expect(f.files.openFolders == Self.allOpen && f.files.selectedNode?.path == "b")
        // Another than the selected one, which leaves its folder empty.
        await f.folder.moveToTrash(try await f.node("b/c/z.md"))
        #expect(f.files.openFolders == Self.allOpen && f.files.selectedNode?.path == "b")
        // A folder with the file in the window.
        await f.show("a/in/y.md")
        try await f.until("the selection") { f.files.selectedNode?.path == "a/in/y.md" }
        await f.folder.moveToTrash(try await f.node("a/in"))
        #expect(f.files.openFolders == ["a", "b", "b/c"] && f.files.selectedNode?.path == "b")
        // The last row of all.
        await f.show("s.md")
        try await f.until("the selection") { f.files.selectedNode?.path == "s.md" }
        await f.folder.moveToTrash(try await f.node("s.md"))
        #expect(f.files.openFolders == ["a", "b", "b/c"] && f.files.selectedNode?.path == "r.md")
        try await Task.sleep(for: .milliseconds(500)) // the watcher has reported all of it by now
        #expect(f.rows == ["a", "b", " c", " only.md", "r.md"] && f.files.openFolders == ["a", "b", "b/c"] && f.files.selectedNode?.path == "r.md")
        #expect(f.errors.isEmpty)
    }

    /// Every tab has a list of its own, and closing one brings another forward.
    @Test func theNextTabShowsTheSameFolders() async throws {
        var tree = Self.tree
        for i in 100..<200 { tree["a/m\(i).md"] = "" }
        let f = try await FolderHarness(tree)
        defer { f.close() }
        await f.show("r.md")
        await f.show("a/k.md", inNewTab: true)
        let tab = try #require(MarkdownDocument.opened(at: f.url.appending(path: "a/k.md")).first?.windowController?.openFolder)
        await tab.files.openFolders(Self.allOpen)
        #expect(f.files.openFolders.isEmpty)
        tab.files.scroll(to: NSPoint(x: 0, y: 900))
        await tab.moveToTrash(try await f.node("a/k.md"))
        #expect(WindowFolder.windows(of: f.folder.folder).count == 1 && f.files.openFolders == Self.allOpen)
        #expect(f.files.contentView.bounds.minY == 900)
        try await f.until("the file in the window") { f.files.selectedNode != nil && f.shown == "r.md" }
    }

    @Test func theListStaysWhereItIs() async throws {
        var tree = Self.tree
        for i in 100..<200 { tree["m/\(i).md"] = "" }
        let f = try await FolderHarness(tree)
        defer { f.close() }
        let open = Self.allOpen + ["m"]
        await f.files.openFolders(open)
        try await f.until("the rows") { f.rows.contains(" 199.md") }
        f.files.scroll(to: NSPoint(x: 0, y: 900))
        let place = f.files.contentView.bounds.origin
        #expect(place.y == 900)
        await f.folder.moveToTrash(try await f.node("m/140.md"))
        #expect(f.files.contentView.bounds.origin == place && f.files.openFolders == open)
        await f.folder.moveToTrash(try await f.node("r.md"))
        #expect(f.files.contentView.bounds.origin == place && f.files.openFolders == open)
        // By another program.
        try FileManager.default.removeItem(at: f.url.appending(path: "m/141.md"))
        try f.write("t.md", "")
        try await f.until("the changes") { !f.rows.contains(" 141.md") && f.rows.contains("t.md") }
        #expect(f.files.contentView.bounds.origin == place && f.files.openFolders == open)
    }

    @Test func foldersStayOpenWhenFilesComeAndChange() async throws {
        let f = try await FolderHarness(Self.tree)
        defer { f.close() }
        await f.files.openFolders(Self.allOpen)
        await f.show("r.md", inNewTab: true)
        let tab = try #require(MarkdownDocument.opened(at: f.url.appending(path: "r.md")).first?.windowController?.openFolder)
        try await f.until("the same folders") { tab.files.openFolders == Self.allOpen }

        #expect(await f.folder.rename(try await f.node("a/k.md"), to: "z.md") != nil)
        #expect(f.files.openFolders == Self.allOpen)
        #expect(await f.folder.rename(try await f.node("a"), to: "d") != nil)
        let renamed = ["b", "b/c", "d", "d/in"]
        #expect(f.files.openFolders == renamed && tab.files.openFolders == renamed)
        for isFolder in [false, true] {
            await f.folder.create(isFolder: isFolder, near: try await f.node("d/in/x.md"))
            (f.controller.window?.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation))
            #expect(f.files.openFolders == renamed && tab.files.openFolders == renamed)
        }

        // By another program.
        try f.write("b/c/new.md", "")
        try f.write("new.md", "")
        try FileManager.default.removeItem(at: f.url.appending(path: "d/in/x.md"))
        try await f.until("the changes") { f.rows.contains("  new.md") && f.rows.contains("new.md") && !f.rows.contains("  x.md") }
        #expect(f.files.openFolders == renamed && tab.files.openFolders == renamed)
        #expect(f.errors.isEmpty)
    }
}
