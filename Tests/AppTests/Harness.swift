import AppKit
import MarkdownCore
import TestCorpus
import Testing
import WebKit
@testable import AppCore

/// Drives the real document, window, editor and web view.
@MainActor final class Harness {
    let document: MarkdownDocument
    var controller: DocumentWindowController { document.windowController! }
    var editor: EditorView { controller.editor }
    var preview: PreviewView { controller.preview! }
    var pipeline: RenderPipeline { controller.pipeline! }

    /// The first document controller created becomes the shared one, as in the app.
    static func startApp() { _ = controllerOnce }
    private static let controllerOnce = (NSApplication.shared, DocumentController())

    init(_ text: String) async throws {
        Self.startApp()
        document = MarkdownDocument()
        try document.read(from: Data(text.utf8), ofType: MarkdownDocument.typeName)
        try await open()
    }

    init(contentsOf url: URL) async throws {
        Self.startApp()
        document = try MarkdownDocument(contentsOf: url, ofType: MarkdownDocument.typeName)
        try await open()
    }

    private func open() async throws {
        document.makeWindowControllers()
        controller.window!.setFrame(NSRect(x: 60, y: 60, width: 1000, height: 700), display: true)
        controller.showWindow(nil)
        controller.window!.orderFrontRegardless()
        try await until("preview attached") { self.controller.pipeline != nil }
        preview.keepRenderingWhenHidden()
        try await settle()
    }

    func until(_ what: String, _ timeout: Duration = .seconds(4), _ condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while try await !condition() {
            if ContinuousClock.now > deadline { throw Timeout(what: what) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
    struct Timeout: Error { var what: String }

    func settle() async throws { try await until("preview settled") { self.pipeline.shownGeneration == self.pipeline.generation } }

    func type(_ s: String) { editor.textView.insertText(s, replacementRange: NSRange(location: NSNotFound, length: 0)) }
    func select(_ location: Int, _ length: Int = 0) { editor.textView.setSelectedRange(NSRange(location: location, length: length)) }
    func js(_ s: String) async throws -> Any? { try await preview.call(s) }

    /// The page must hold exactly what a from-scratch render of the current text would give.
    func pageMatchesText() async throws -> Bool {
        let want = TextSnapshot(copying: editor.text as NSString).withUTF8(GFMDialect().render).blocks.map(\.html)
        return try await preview.call("""
            const want = html.map(preview.clean);
            const have = preview.html();
            return want.length === have.length && want.every((h, i) => h === have[i]);
            """, ["html": want]) as? Bool ?? false
    }
    func close() { document.updateChangeCount(.changeCleared); document.close() }
}

func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "mde-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.resolvingSymlinksInPath()
}
