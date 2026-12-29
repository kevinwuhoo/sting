import AppKit
import MarkdownCore
import TestCorpus
import Testing
@testable import AppCore

@MainActor @Suite(.serialized) struct HeadingLinkTests {
    private let folder: URL
    init() throws {
        Harness.startApp()
        folder = try temporaryFolder()
    }

    private static func guide(_ heading: String, size: Int = 100_000) -> String {
        let filler = Corpus.mixed(bytes: size)
        return filler + "\n\n## \(heading)\n\nThe text\n\n" + filler
    }

    private func write(_ name: String, _ text: String) throws -> URL {
        let file = folder.appending(path: name)
        try Data(text.utf8).write(to: file)
        return file
    }

    private func click(_ link: String, in h: Harness) async throws {
        _ = try await h.js("[...document.querySelectorAll('a')].find(a => a.getAttribute('href') === '\(link)').click()")
    }

    private func document(_ name: String) -> MarkdownDocument? {
        NSDocumentController.shared.documents.first { $0.fileURL?.lastPathComponent == name } as? MarkdownDocument
    }

    /// The document's controller, as soon as its window is on screen.
    private func opened(_ name: String, _ h: Harness) async throws -> DocumentWindowController {
        try await h.until("\(name) opens") { document(name)?.windowController?.window?.isVisible == true }
        return document(name)!.windowController!
    }

    private func line(of heading: String, in c: DocumentWindowController) -> Int {
        c.editor.index.line(at: (c.editor.text as NSString).range(of: "## " + heading).location)
    }

    private func previewLine(_ c: DocumentWindowController) async throws -> Double {
        c.pipeline!.shown.line(for: try #require(await c.preview!.position()))
    }

    private func close(_ c: DocumentWindowController) { (c.document as? MarkdownDocument)?.close() }

    @Test(arguments: [("Install it", "install-it"), ("Über uns", "über-uns"), ("Über uns", "%C3%BCber-uns"), ("日本語", "日本語")])
    func opensAtTheHeadingWithoutShowingTheTop(heading: String, anchor: String) async throws {
        _ = try write("guide.md", Self.guide(heading))
        let h = try await Harness(contentsOf: write("a.md", "[x](guide.md#\(anchor))\n"))
        defer { h.close() }
        // As the page has it, which may be encoded.
        _ = try await h.js("document.querySelector('a').click()")
        let c = try await opened("guide.md", h)
        defer { close(c) }
        let target = line(of: heading, in: c)
        #expect(target > 100)
        #expect(abs(c.editor.syncLine - Double(target)) < 1.5)
        #expect(c.editor.textView.selectedRange().location == c.editor.index.start(of: target))
        try await h.until("preview") { c.preview != nil }
        c.preview!.keepRenderingWhenHidden()
        try await h.until("preview visible") { c.preview!.alphaValue == 1 }
        #expect(abs(try await previewLine(c) - Double(target)) < 2.5)
    }

    @Test func aMissingHeadingOpensTheTop() async throws {
        _ = try write("guide.md", Self.guide("Install"))
        let h = try await Harness(contentsOf: write("a.md", "[x](guide.md#nothing) [y](guide.md) [z](guide.md#)\n"))
        defer { h.close() }
        for link in ["guide.md#nothing", "guide.md", "guide.md#"] {
            try await click(link, in: h)
            let c = try await opened("guide.md", h)
            #expect(c.editor.syncLine < 1 && c.editor.textView.selectedRange().location == 0)
            close(c)
        }
    }

    @Test(arguments: DocumentWindowController.Layout.allCases) func goesToTheHeadingInAnOpenDocument(layout: DocumentWindowController.Layout) async throws {
        _ = try write("guide.md", Self.guide("Install"))
        let h = try await Harness(contentsOf: write("a.md", "[x](guide.md#install) [y](guide.md) [z](guide.md#nothing)\n"))
        defer { h.close() }
        try await click("guide.md", in: h)
        let c = try await opened("guide.md", h)
        defer { close(c) }
        try await h.until("preview") { c.pipeline != nil }
        c.preview!.keepRenderingWhenHidden()
        try await h.until("settled") { c.pipeline!.confirmedGeneration == c.pipeline!.generation }
        let item = NSMenuItem()
        item.tag = layout.rawValue
        c.changeLayout(item)
        c.editor.textView.insertText("New\n\n", replacementRange: NSRange(location: 0, length: 0)) // the text on screen counts, not the file

        try await click("guide.md#install", in: h)
        let target = Double(line(of: "Install", in: c))
        try await h.until("the source is there") { abs(c.editor.syncLine - target) < 1.5 }
        if layout == .editor {
            item.tag = DocumentWindowController.Layout.split.rawValue
            c.changeLayout(item)
        }
        try await h.until("the preview is there") { try await abs(previewLine(c) - target) < 2.5 }
        // The edit reaches the page about now, and heights are measured when idle. It should stay there.
        try await h.until("settled again") { c.pipeline!.confirmedGeneration == c.pipeline!.generation }
        try await Task.sleep(for: .milliseconds(400))
        #expect(abs(try await previewLine(c) - target) < 2.5)

        try await click("guide.md#nothing", in: h)
        try await Task.sleep(for: .milliseconds(150))
        #expect(abs(c.editor.syncLine - target) < 1.5, "a missing heading should not move it")
        (c.document as? NSDocument)?.updateChangeCount(.changeCleared)
    }

    @Test func onlyRealHeadingsCount() {
        let text = "# A\n\n# A\n\n> # Quoted\n\n<h2 id=\"raw\">x</h2>\n\nTitle\n=====\n"
        let document = TextSnapshot(copying: text as NSString).withUTF8(GFMDialect().render)
        #expect(["a", "a-1", "title", "quoted", "raw", "A", ""].map(document.line(ofHeading:)) == [0, 2, 8, nil, nil, nil, nil])
    }
}
