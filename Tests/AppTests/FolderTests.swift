import AppKit
import MarkdownCore
import Testing
@testable import AppCore
@testable import PreviewCore

/// Opening a folder, its list, and choosing files.
@MainActor @Suite(.serialized) struct FolderTests {
    @Test func listsWhatIsWorthListing() async throws {
        let f = try await FolderHarness([
            "README.md": "# Read me", "b.txt": "b", "A10.md": "", "A2.markdown": "", "photo.png": "", ".hidden.md": "", "Makefile": "",
            "notes/deep/x.md": "x", "notes/y.mdx": "y", ".git/z.md": "", "node_modules/z.md": "", "dist/z.md": "", "build/z.md": "", ".build/z.md": "",
            "Thing.app/z.md": "",
        ])
        defer { f.close() }
        let fm = FileManager.default, outside = try temporaryFolder()
        defer { try? fm.removeItem(at: outside) }
        try Data("secret".utf8).write(to: outside.appending(path: "secret.md"))
        try fm.createSymbolicLink(at: f.url.appending(path: "loop"), withDestinationURL: f.url)
        try fm.createSymbolicLink(at: f.url.appending(path: "notes/up"), withDestinationURL: f.url)
        try fm.createSymbolicLink(at: f.url.appending(path: "away"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: f.url.appending(path: "secret.md"), withDestinationURL: outside.appending(path: "secret.md"))
        try fm.createSymbolicLink(at: f.url.appending(path: "link.md"), withDestinationURL: f.url.appending(path: "b.txt"))
        try await f.until("the link") { f.rows.contains("link.md") }
        #expect(f.rows == ["A2.markdown", "A10.md", "b.txt", "link.md", "notes", "README.md"])
        #expect(f.shown == "README.md" && f.text == "# Read me")
        #expect(f.controller.window?.subtitle == f.url.lastPathComponent)

        // Folders are only read when they are opened.
        let notes = try await f.node("notes")
        #expect(notes.children == nil)
        f.files.pick(notes, inNewTab: false)
        try await f.until("its files") { f.rows == ["A2.markdown", "A10.md", "b.txt", "link.md", "notes", " deep", " y.mdx", "README.md"] }

        let all = try #require(await FolderListing.files(in: f.url.path))
        #expect(all == .init(paths: ["A2.markdown", "A10.md", "b.txt", "README.md", "notes/y.mdx", "notes/deep/x.md"]))
        let few = try #require(await FolderListing.files(in: f.url.path, mostFiles: 2))
        #expect(few == .init(paths: ["A2.markdown", "A10.md"], isCut: true))
        #expect(await FolderListing.files(in: f.url.path, mostEntries: 3)?.isCut == true)
        #expect(FolderListing.read(f.url.path, root: f.url.path, most: 2)?.isCut == true)
        try await f.settle()
    }

    @Test func followsChangesOnDisk() async throws {
        let f = try await FolderHarness(["a.md": "a", "sub/b.md": "b"])
        defer { f.close() }
        try await f.until("a watcher") { f.folder.folder.bookmark != nil }
        f.files.pick(try await f.node("sub"), inNewTab: false)
        try await f.until("open") { f.rows == ["a.md", "sub", " b.md"] }
        try f.write("sub/c.md", "c")
        try f.write("new/d.md", "d")
        try await f.until("new entries") { f.rows == ["a.md", "new", "sub", " b.md", " c.md"] }
        try FileManager.default.moveItem(at: f.url.appending(path: "sub/b.md"), to: f.url.appending(path: "sub/z.md"))
        try FileManager.default.removeItem(at: f.url.appending(path: "a.md"))
        try await f.until("changes") { f.rows == ["new", "sub", " c.md", " z.md"] }

        // The folder itself moves, and its bookmark finds it.
        await f.show("sub/c.md")
        let moved = f.url.deletingLastPathComponent().appending(path: f.url.lastPathComponent + "-moved")
        defer { try? FileManager.default.removeItem(at: moved) }
        try FileManager.default.moveItem(at: f.url, to: moved)
        try await f.until("the new place") { f.folder.folder.url.path == moved.path }
        try await f.until("the document") { f.document?.fileURL?.path == moved.path + "/sub/c.md" }
        try Data().write(to: moved.appending(path: "e.md"))
        try await f.until("still watched") { f.rows.contains("e.md") }
        try FileManager.default.removeItem(at: moved)
        try await f.until("gone") { f.folder.folder.isMissing && !f.files.emptyNote.isHidden && f.rows.isEmpty }
    }

    @Test func choosingFilesReusesTheWindow() async throws {
        let f = try await FolderHarness(["one.md": "# One\n\nfirst", "two.md": "# Two\n\n![](http://example.com/a.png)\n\n" + (0..<200).map { "Line \($0)\n\n" }.joined(), "three.md": "# Three"])
        defer { f.close() }
        #expect(f.document?.fileURL == nil) // no README, so an empty document waits
        await f.show("one.md")
        try await f.settle()
        #expect(f.shown == "one.md" && f.text == "# One\n\nfirst")
        #expect(NSDocumentController.shared.documents.count == 1)
        let editor = f.controller.editor, preview = try #require(f.controller.preview), window = f.controller.window
        #expect(window?.title == "one.md" && window?.isDocumentEdited == false)

        f.folder.show(.contents)
        try await f.until("headings") { f.controller.outline?.headings.map(\.title) == ["One"] }
        await f.show("two.md")
        try await f.settle()
        #expect(f.controller.editor === editor && f.controller.preview === preview && f.controller.window === window)
        #expect(f.controller.outline?.headings.map(\.title) == ["Two"])
        #expect(try await preview.call("return document.querySelector('h1').textContent") as? String == "Two")
        #expect(f.document?.undoManager?.canUndo == false)
        f.controller.pipeline?.allowsRemoteImages = true
        f.controller.jump(toLine: 100)
        try await f.settle()

        await f.show("three.md")
        try await f.settle()
        #expect(f.controller.pipeline?.allowsRemoteImages == false) // allowed for the other document only
        #expect(editor.lineInView == 0)
        #expect(try await preview.call("return document.querySelector('main').textContent.trim()") as? String == "Three")
        await f.show("two.md")
        #expect(editor.syncLine > 50) // where it was left
        #expect(NSDocumentController.shared.documents.count == 1)

        // Quick clicks: the last one counts.
        f.folder.show(f.url.appending(path: "one.md"))
        f.folder.show(f.url.appending(path: "two.md"))
        await f.show("three.md")
        try await f.settle()
        #expect(f.shown == "three.md" && f.text == "# Three" && f.errors.isEmpty)
        #expect(try await preview.call("return document.querySelector('main').textContent.trim()") as? String == "Three")
        await f.show("missing.md")
        #expect(f.errors.count == 1 && f.shown == "three.md")
    }

    @Test func editsAreSavedBeforeAnotherFileIsShown() async throws {
        let f = try await FolderHarness(["a.md": "one", "b.md": "two"])
        defer { f.close() }
        await f.show("a.md")
        f.type("x") // and at once, before AppKit has noticed the edit
        await f.show("b.md")
        #expect(f.onDisk("a.md") == "xone")
        #expect(f.shown == "b.md" && f.text == "two" && f.document?.isDocumentEdited == false)
        #expect(NSDocumentController.shared.documents.count == 1)
        f.type("y")
        await f.show("a.md")
        #expect(f.onDisk("b.md") == "ytwo" && f.text == "xone" && f.onDisk("a.md") == "xone")
        f.controller.editor.textView.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        await f.show("b.md")
        #expect(f.onDisk("a.md")?.contains("k") == true && f.text == "ytwo")
    }

    /// Text without a file, text that the file's encoding cannot hold, and a file that has changed too.
    @Test(arguments: ["untitled", "encoding", "conflict"]) func whatCannotBeSavedStays(why: String) async throws {
        let f = try await FolderHarness(["b.md": "two"])
        defer { f.close() }
        if why != "untitled" {
            try Data([0x63, 0x61, 0x66, 0xE9]).write(to: f.url.appending(path: "a.md")) // "café" in Latin 1
            await f.show("a.md")
        }
        f.type("🙂 mine ")
        try await f.until("edited") { f.document?.isDocumentEdited == true }
        if why == "conflict" {
            try f.write("a.md", "theirs")
            try await f.until("the notice") { f.controller.changeNotice != nil }
        }
        let first = f.controller!, before = f.text
        await f.show("b.md")
        #expect(f.controller === first && f.text == before && f.document?.isDocumentEdited == true)
        let other = try #require(MarkdownDocument.opened(at: f.url.appending(path: "b.md")).first?.windowController)
        #expect(other !== first && other.editor.text == "two")
        #expect(other.openFolder?.folder === f.folder.folder)
        #expect(first.window?.tabbedWindows?.contains { $0 === other.window } == true)
        #expect(f.onDisk("a.md") != "🙂 mine café")
    }

    @Test func aFileIsOpenInOnePlaceOnly() async throws {
        let f = try await FolderHarness(["a.md": "one", "b.md": "[a](a.md) [out](../out.md)", "sub/c.md": "three"])
        defer { f.close() }
        await f.show("a.md")
        try await f.until("mark") { f.files.shownPath == "a.md" && f.files.selectedNode?.path == "a.md" }
        f.files.pick(try await f.node("sub"), inNewTab: false)
        try await f.until("open") { f.rows.contains(" c.md") }
        await f.show("sub/c.md", inNewTab: true)
        #expect(f.shown == "a.md")
        let tab = try #require(MarkdownDocument.opened(at: f.url.appending(path: "sub/c.md")).first?.windowController), sidebar = try #require(tab.openFolder?.files)
        try await f.until("the same folders open") { f.rows(of: sidebar) == ["a.md", "b.md", "sub", " c.md"] && sidebar.shownPath == "sub/c.md" }
        await f.show("sub/c.md")
        #expect(NSDocumentController.shared.documents.count == 2 && f.shown == "a.md")
        #expect(try await f.open(f.url) .openFolder?.folder === f.folder.folder)
        #expect(NSDocumentController.shared.documents.count == 2)

        #expect(f.folder.opens(link: f.url.appending(path: "b.md"), atHeading: nil))
        try await f.until("a third tab") { WindowFolder.windows(of: f.folder.folder).count == 3 }
        #expect(!f.folder.opens(link: f.url.deletingLastPathComponent().appending(path: "out.md"), atHeading: nil))
    }

    @Test func theSidebarHasThreePartsAndOneWidth() async throws {
        let f = try await FolderHarness(["a.md": "# A\n\n## B"])
        defer { f.close() }
        await f.show("a.md")
        try await f.settle()
        let c = f.controller!, width = f.files.frame.width
        #expect(c.showsOutline && c.outline == nil && f.folder.find == nil)
        c.toggleOutline(nil)
        try await f.until("headings") { c.outline?.headings.count == 2 }
        #expect(f.folder.pane == .contents && f.files.isHidden && c.outline?.frame == f.folder.content.bounds)
        c.toggleOutline(nil)
        #expect(!c.showsOutline)
        c.showFiles(nil)
        #expect(c.showsOutline && !f.files.isHidden && c.outline?.isHidden == true && f.files.frame.width == width)
        #expect(c.window?.firstResponder === f.files.list && f.files.selectedNode != nil)
        c.showFiles(nil)
        #expect(c.window?.firstResponder === c.editor.textView)
        #expect(!DocumentWindowController.defaults.bool(forKey: "showsOutline")) // of single files
    }

    @Test func aWindowWithOneFileHasNothingOfThis() async throws {
        DocumentWindowController.defaults = MemoryDefaults()
        let h = try await Harness("# A")
        defer { h.close() }
        #expect(h.controller.openFolder == nil && h.controller.outline == nil && !h.controller.showsOutline)
        let files = NSMenuItem(title: "", action: #selector(DocumentWindowController.showFiles), keyEquivalent: "")
        let find = NSMenuItem(title: "", action: #selector(DocumentWindowController.findInFolder), keyEquivalent: "")
        #expect(!h.controller.validateMenuItem(files) && !h.controller.validateMenuItem(find))
        h.controller.toggleOutline(nil)
        #expect(h.controller.outline?.superview?.subviews.count == 1)
    }

    @Test func comesBackAfterARelaunch() async throws {
        let f = try await FolderHarness(["a.md": "a", "sub/deep/c.md": "c", "other/d.md": "d"])
        defer { f.close() }
        await f.show("sub/deep/c.md")
        try await f.until("the way there") { f.files.openFolders == ["sub", "sub/deep"] }
        try await f.until("a bookmark") { f.folder.folder.bookmark != nil }
        let archive = NSKeyedArchiver(requiringSecureCoding: true)
        f.folder.encode(with: archive)
        let file = f.url.appending(path: "a.md")
        let h = try await Harness(contentsOf: file)
        WindowFolder.restore(in: h.controller, from: try NSKeyedUnarchiver(forReadingFrom: archive.encodedData))
        let files = try #require(h.controller.openFolder?.files)
        try await f.until("the same list") { f.rows(of: files) == ["a.md", "other", "sub", " deep", "  c.md"] && files.shownPath == "a.md" }
    }

    @Test func windowsAndFoldersAreReleased() async throws {
        weak var folder: Folder?
        weak var preview: PreviewView?
        do {
            let f = try await FolderHarness(["a.md": "a", "b.md": "b"])
            await f.show("a.md")
            await f.show("b.md")
            try await f.settle()
            (folder, preview) = (f.folder.folder, f.controller.preview)
            f.close()
        }
        for _ in 0..<150 where folder != nil || preview != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(folder == nil && preview == nil)
    }
}
