import AppKit
import Testing
import ToolRequest
@testable import AppCore

/// The `sting` command, from the Apple event that it sends.
@MainActor @Suite(.serialized) struct ToolRequestTests {
    private static let numbered = (1...600).map { "Line \($0)\n" }.joined()
    private let folder: URL

    init() throws {
        Harness.startApp()
        folder = try temporaryFolder()
        for document in NSDocumentController.shared.documents { document.close() }
    }

    private func write(_ name: String, _ text: String = numbered) throws -> String {
        let file = folder.appending(path: name)
        try Data(text.utf8).write(to: file)
        return file.path(percentEncoded: false)
    }

    /// Hands over the files of the current event as AppKit does, which is not running here.
    @MainActor private final class Opener: NSObject {
        var waits = false
        @objc func open(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
            let list = event.paramDescriptor(forKeyword: keyDirectObject)!, files = (1...list.numberOfItems).map { list.atIndex($0)!.fileURLValue! }
            Task {
                if waits { try? await Task.sleep(for: .milliseconds(50)) }
                for file in files { NSDocumentController.shared.openDocument(withContentsOf: file, display: true) { _, _, error in #expect(error == nil) } }
            }
        }
    }
    private static let opener = Opener()
    private static let listenOnce: Void = {
        NSAppleEventManager.shared().setEventHandler(opener, andSelector: #selector(Opener.open), forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEOpenDocuments))
        ToolRequests.listen()
    }()

    private func send(_ request: OpenRequest) throws {
        try send(request.event())
    }

    private func send(_ event: NSAppleEventDescriptor) throws {
        _ = Self.listenOnce
        event.setAttribute(.currentProcess(), forKeyword: AEKeyword(keyAddressAttr))
        _ = try event.sendEvent(options: .noReply, timeout: 5)
    }

    private var documents: [MarkdownDocument] { NSDocumentController.shared.documents.compactMap { $0 as? MarkdownDocument } }

    private func until(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<800 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition(), "\(what)")
    }

    private func open(_ request: OpenRequest, count: Int) async throws -> [MarkdownDocument] {
        try send(request)
        try await until("\(count) windows") { documents.filter { $0.windowController?.window?.isVisible == true }.count == count }
        return documents
    }

    /// What the tool does with --wait.
    @MainActor private final class Waiter {
        let pipe: WaitPipe
        private(set) var result: Bool?
        init() throws { pipe = try WaitPipe() }
        func start() {
            let pipe = pipe
            Thread.detachNewThread { let result = pipe.wait(); DispatchQueue.main.async { MainActor.assumeIsolated { self.result = result } } }
        }
    }

    private func caret(_ document: MarkdownDocument) -> (line: Int, column: Int) {
        let editor = document.windowController!.editor, location = editor.textView.selectedRange().location, line = editor.index.line(at: location)
        return (line + 1, location - editor.index.start(of: line) + 1)
    }

    /// As it does when it has windows of the last session to bring back.
    @Test func appKitMayOpenTheFilesLater() async throws {
        Self.opener.waits = true
        defer { Self.opener.waits = false }
        #expect(try await open(OpenRequest(files: [.init(path: try write("a.md"), line: 50), .init(path: folder.path() + "/new.md")]), count: 2).map(caret).map(\.line) == [50, 1])
        for document in documents { document.close() }
    }

    @Test func requestsThatOverlapAreAllAnswered() async throws {
        Self.opener.waits = true
        defer { Self.opener.waits = false }
        let waiters = [try Waiter(), try Waiter()], path = try write("a.md")
        for waiter in waiters {
            waiter.start()
            try send(OpenRequest(files: [.init(path: path), .init(path: path, line: 9)], pipe: waiter.pipe.path))
        }
        try await until("both wait") { documents.first?.waitingTools.count == 4 } // each named it twice
        #expect(documents.count == 1)
        documents.first?.close()
        try await until("released") { waiters.allSatisfy { $0.result == true } }
    }

    @Test func otherEventsOpenFilesAsBefore() async throws {
        let path = try write("a.md"), event = try OpenRequest(files: [.init(path: path)]).event()
        event.removeParamDescriptor(withKeyword: 0x5374_6E67)
        try send(event)
        try await until("a window") { documents.first?.windowController?.window?.isVisible == true }
        documents.first?.close()
    }

    @Test func aLineWinsOverWhereTheFileWasLeft() async throws {
        let path = try write("a.md")
        var document = try #require(try await open(OpenRequest(files: [.init(path: path, line: 100)]), count: 1).first)
        document.close()
        document = try #require(try await open(OpenRequest(files: [.init(path: path)]), count: 1).first)
        #expect(caret(document) == (100, 1), "without a line, it opens where it was left")
        document.close()

        document = try #require(try await open(OpenRequest(files: [.init(path: path, line: 300, column: 3)]), count: 1).first)
        let editor = document.windowController!.editor
        #expect(caret(document) == (300, 3) && abs(editor.syncLine - 299) < 1.5)
        try await until("preview") { document.windowController?.pipeline?.shownGeneration ?? -1 >= 0 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(abs(editor.syncLine - 299) < 1.5)

        // Now it is open already.
        _ = try await open(OpenRequest(files: [.init(path: path, line: 9999, column: 9999)]), count: 1)
        try await until("the last line") { caret(document).line == 601 }
        try send(OpenRequest(files: [.init(path: path, line: 20, column: 9999)]))
        try await until("line 20") { caret(document) == (20, 8) }
        // Any program can send a request, with any numbers.
        try send(OpenRequest(files: [.init(path: path, line: .max, column: .min)]))
        try await until("the last line again") { caret(document) == (601, 1) }
        try send(OpenRequest(files: [.init(path: path, line: .min, column: .max)]))
        try await until("the first line") { caret(document).line == 1 && caret(document).column > 1 }
        document.close()
    }

    @Test func columnsAreCharacters() async throws {
        let document = try #require(try await open(OpenRequest(files: [.init(path: try write("a.md", "👨‍👩‍👧é日x\n"), line: 1, column: 4)]), count: 1).first)
        #expect(document.windowController!.editor.textView.selectedRange().location == "👨‍👩‍👧é日".utf16.count)
        document.close()
    }

    @Test func waitsForEveryDocument() async throws {
        let waiter = try Waiter(), folder = URL(filePath: waiter.pipe.path).deletingLastPathComponent().path()
        waiter.start()
        let open = try await open(OpenRequest(files: [.init(path: try write("a.md")), .init(path: try write("b.md"))], pipe: waiter.pipe.path), count: 2)
        #expect(open.map(\.fileURL?.lastPathComponent) == ["a.md", "b.md"])
        try await until("the pipe is hidden") { !FileManager.default.fileExists(atPath: folder) }
        open[0].close()
        try await Task.sleep(for: .milliseconds(100))
        #expect(waiter.result == nil)
        open[1].windowController!.editor.textView.insertText("unsaved", replacementRange: NSRange(location: 0, length: 0))
        open[1].close()
        try await until("released") { waiter.result != nil }
        #expect(waiter.result == true)
    }

    @Test func quittingEndsTheWait() async throws {
        let waiter = try Waiter()
        waiter.start()
        let open = try await open(OpenRequest(files: [.init(path: try write("a.md"))], text: Data("text".utf8), pipe: waiter.pipe.path), count: 2)
        AppDelegate().applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        try await until("released") { waiter.result != nil }
        #expect(waiter.result == true)
        for document in open { document.close() }
    }

    @Test func aFileThatCannotBeOpenedEndsTheWaitWithAFailure() async throws {
        var errors = 0
        let present = ToolRequests.present
        ToolRequests.present = { _ in errors += 1 }
        defer { ToolRequests.present = present }
        let waiter = try Waiter(), binary = folder.appending(path: "x")
        try Data([0, 1, 2]).write(to: binary)
        waiter.start()
        try send(OpenRequest(files: [.init(path: binary.path())], pipe: waiter.pipe.path))
        try await until("released") { waiter.result != nil }
        #expect(waiter.result == false && errors == 1 && documents.isEmpty)
    }

    /// Ctrl-C in the terminal.
    @Test func aToolThatStoppedChangesNothing() async throws {
        let path = folder.appending(path: "pipe").path()
        try #require(mkfifo(path, 0o600) == 0)
        let reader = Darwin.open(path, O_RDONLY | O_NONBLOCK)
        let document = try #require(try await open(OpenRequest(files: [.init(path: try write("a.md"))], pipe: path), count: 1).first)
        #expect(document.waitingTools.count == 1)
        Darwin.close(reader)
        document.close() // writing to the pipe would end this process
        #expect(documents.isEmpty)
    }

    /// Any program could send a request.
    @Test func onlyPipesAreWrittenTo() async throws {
        let file = try write("precious", "text"), link = folder.appending(path: "link"), pipe = folder.appending(path: "pipe").path()
        try #require(mkfifo(pipe, 0o600) == 0)
        try FileManager.default.createSymbolicLink(atPath: link.path(), withDestinationPath: pipe)
        for path in [file, link.path(), folder.path(), folder.path() + "/missing"] { #expect(WaitingTool(path: path) == nil) }
        #expect(try String(contentsOfFile: file, encoding: .utf8) == "text")
    }

    @Test func pipedTextIsANewUnsavedDocument() async throws {
        let document = try #require(try await open(OpenRequest(text: Data("# Log\r\none\r\n".utf8)), count: 1).first)
        #expect(document.windowController!.editor.text == "# Log\none\n")
        #expect(document.fileURL == nil && document.isDocumentEdited)
        #expect(documents.count == 1)
        document.close()
    }

    @Test func aMissingFileIsMadeWhenItIsSaved() async throws {
        let file = folder.appending(path: "new plan.md")
        let document = try #require(try await open(OpenRequest(files: [.init(path: file.path(percentEncoded: false), line: 5)]), count: 1).first)
        defer { document.close() }
        #expect(document.fileURL == file && !document.isDocumentEdited)
        #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
        _ = try await open(OpenRequest(files: [.init(path: file.path(percentEncoded: false))]), count: 1) // the same document
        document.windowController!.editor.textView.insertText("mine", replacementRange: NSRange(location: 0, length: 0))
        try await until("edited mark") { document.isDocumentEdited }
        document.save(nil)
        try await until("saved") { (try? String(contentsOf: file, encoding: .utf8)) == "mine" && !document.isDocumentEdited }
        try await Task.sleep(for: .milliseconds(200))
        try Data("theirs".utf8).write(to: file)
        try await until("changes by others") { document.windowController!.editor.text == "theirs" }
    }

    // MARK: Installing

    @Test func installsWhereTheShellLooksAndItCanWrite() throws {
        let tool = folder.appending(path: "New.app/Contents/Helpers/sting"), manager = FileManager.default
        try manager.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: tool)
        let names = ["readonly", "elsewhere", "first", "second"], folders = names.map { folder.appending(path: $0).path() }
        for name in folders { try manager.createDirectory(atPath: name, withIntermediateDirectories: true) }
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folders[0])
        let installer = ToolInstaller(tool: tool, folders: folders)
        let path = [folders[3], folders[2], folders[0], "/usr/bin"] // not "elsewhere"
        let link = URL(filePath: folders[2] + "/sting")

        #expect(try installer.install(path: ["/usr/bin"]) == .needsCommand("sudo mkdir -p '/usr/local/bin' && sudo ln -sf '\(tool.path())' '/usr/local/bin/sting'"))
        #expect(try installer.install(path: path) == .installed(link))
        #expect(link.resolvingSymlinksInPath() == tool)
        #expect(try installer.install(path: path) == .alreadyInstalled(link))

        // Left by a copy of the app that is gone.
        try manager.removeItem(at: link)
        try manager.createSymbolicLink(atPath: link.path(), withDestinationPath: "/nowhere/Sting.app/Contents/Helpers/sting")
        #expect(try installer.install(path: path) == .installed(link))
        #expect(link.resolvingSymlinksInPath() == tool)

        // Another program, which would also be found first.
        let other = folders[3] + "/sting"
        try Data("other".utf8).write(to: URL(filePath: other))
        #expect(try installer.install(path: path) == .taken(URL(filePath: other)))
        #expect(try String(contentsOfFile: other, encoding: .utf8) == "other")
    }

    @Test func asksTheShellForItsFolders() async throws {
        let shell = folder.appending(path: "shell")
        try Data("#!/bin/sh\necho noise\nPATH=/one:relative:/two\nexport PATH\neval \"$2\"\n".utf8).write(to: shell)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shell.path())
        #expect(await ToolInstaller.shellPath(shell.path()) == ["/one", "/two"])
        #expect(await ToolInstaller.shellPath("/usr/bin/false") == ["/usr/local/bin", "/usr/bin", "/bin"])
        #expect(ToolInstaller.loginShell.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: ToolInstaller.loginShell))
    }

    @Test func theMenuOffersToInstall() throws {
        let menu = try #require(MainMenu.make(recents: AppDelegate()).items.first?.submenu)
        #expect(menu.items.contains { $0.title == "Install Command Line Tool…" && $0.action == #selector(AppDelegate.installCommandLineTool) })
    }
}
