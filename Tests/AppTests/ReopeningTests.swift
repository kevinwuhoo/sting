import AppKit
import Testing
@testable import AppCore

/// How AppKit opens documents again after a relaunch.
@MainActor @Suite(.serialized) struct ReopeningTests {
    /// AppKit's address for a file may differ from ours, which has no symbolic links: Foundation leaves out the
    /// `/private` of `/private/tmp` and `/private/var`. If only one of the two addresses that AppKit passes were
    /// changed, it would take the file itself for an autosaved copy, and delete it after a save.
    @Test func aFileUnderAnotherAddressIsNotTakenForAnAutosavedCopy() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "a.md")
        try Data("one".utf8).write(to: file)
        let other = URL(filePath: "/private" + file.path)
        try #require(FileManager.default.fileExists(atPath: other.path))
        Harness.startApp()
        let reopened: MarkdownDocument? = await withCheckedContinuation { done in
            NSDocumentController.shared.reopenDocument(for: other, withContentsOf: other, display: true) { document, _, _ in done.resume(returning: document as? MarkdownDocument) }
        }
        let document = try #require(reopened)
        defer { document.updateChangeCount(.changeCleared); document.close() }
        #expect(!document.isDocumentEdited)
        #expect(document.autosavedContentsFileURL == nil)
        #expect(document.fileURL?.path == file.path)

        document.windowController?.editor.textView.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        let deadline = ContinuousClock.now + .seconds(5)
        while !document.hasUnautosavedChanges, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) } // AppKit counts the edit when the event ends
        let error: (any Error)? = await withCheckedContinuation { done in document.autosave(withImplicitCancellability: false) { done.resume(returning: $0) } }
        #expect(error == nil)
        #expect(try String(contentsOf: file, encoding: .utf8) == "xone")
    }
}
