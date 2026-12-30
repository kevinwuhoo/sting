import AppKit
import Testing
@testable import AppCore
@testable import PreviewCore

/// A folder of the test's own, open in a real window.
@MainActor final class FolderHarness {
    let url: URL
    private(set) var controller: DocumentWindowController!
    var errors: [any Error] = []

    var folder: WindowFolder { controller.openFolder! }
    var files: FileSidebar { folder.files }
    var document: MarkdownDocument? { controller.document as? MarkdownDocument }
    var shown: String? { document?.fileURL?.lastPathComponent }
    var text: String { controller.editor.text }

    /// The Trash belongs to whoever runs the tests. A test that moves files there puts a folder in its place first,
    /// and says so here.
    static var hasOwnTrash = false

    /// Paths and what the files say. A path that ends in a slash is a folder.
    init(_ entries: [String: String], display: Bool = true) async throws {
        Harness.startApp()
        if !Self.hasOwnTrash { FileOperations.trash = { _ in throw CocoaError(.featureUnsupported) } }
        DocumentWindowController.defaults = MemoryDefaults()
        url = try temporaryFolder()
        for (path, text) in entries { try write(path, text) }
        controller = try await open(url)
        folder.report = { [weak self] in self?.errors.append($0) }
        try await until("the list") { self.folder.folder.root.children != nil }
    }

    /// As File > Open and the Dock do.
    func open(_ url: URL) async throws -> DocumentWindowController {
        let document: NSDocument = try await withCheckedThrowingContinuation { done in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, error in
                if let document { done.resume(returning: document) } else { done.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
            }
        }
        return try #require((document as? MarkdownDocument)?.windowController)
    }

    func write(_ path: String, _ text: String) throws {
        let file = url.appending(path: path)
        try FileManager.default.createDirectory(at: path.hasSuffix("/") ? file : file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !path.hasSuffix("/") { try Data(text.utf8).write(to: file) }
    }
    func onDisk(_ path: String) -> String? { (try? Data(contentsOf: url.appending(path: path))).map { String(decoding: $0, as: UTF8.self) } }

    var rows: [String] { rows(of: files) }
    func rows(of files: FileSidebar) -> [String] {
        (0..<files.list.numberOfRows).map { String(repeating: " ", count: files.list.level(forRow: $0)) + files.node(atRow: $0)!.name }
    }
    /// The list may not have heard of a new file yet.
    func node(_ path: String) async throws -> Folder.Node {
        var found: Folder.Node?
        try await until(path) { found = await self.folder.folder.nodes(to: path).last { $0.path == path }; return found != nil }
        return found!
    }
    func show(_ path: String, inNewTab: Bool = false, at place: WindowFolder.Place? = nil) async { await folder.show(url.appending(path: path), inNewTab: inNewTab, at: place).value }

    func type(_ s: String) { controller.editor.textView.insertText(s, replacementRange: NSRange(location: NSNotFound, length: 0)) }
    func settle() async throws {
        try await until("preview") { self.controller.pipeline.map { $0.confirmedGeneration == $0.generation } == true }
    }

    func until(_ what: String, _ timeout: Duration = .seconds(5), _ condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while try await !condition() {
            if ContinuousClock.now > deadline { throw Harness.Timeout(what: what) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func close() {
        for case let document as MarkdownDocument in NSDocumentController.shared.documents {
            document.updateChangeCount(.changeCleared)
            document.close()
        }
        try? FileManager.default.removeItem(at: url)
    }
}
