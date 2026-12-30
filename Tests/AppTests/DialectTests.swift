import AppKit
import MarkdownCore
import PDFKit
import Synchronization
import Testing
@testable import AppCore

/// GitHub's Markdown with every letter moved 13 places on, so "Setup" becomes "Frghc" and its anchor "frghc".
/// Notes what it is asked for, and can take its time.
private final class Rot13: Dialect {
    let delay: Duration
    private let counts = Mutex((all: 0, parts: 0))
    var fullRenders: Int { counts.withLock { $0.all } }
    var partialRenders: Int { counts.withLock { $0.parts } }

    init(delay: Duration = .zero) { self.delay = delay }

    func render(_ utf8: UnsafeBufferPointer<UInt8>) -> RenderedDocument {
        counts.withLock { $0.all += 1 }
        if delay > .zero { Thread.sleep(forTimeInterval: delay / .seconds(1)) }
        return Self.moved(utf8).withUnsafeBufferPointer(GFMDialect().render)
    }

    func render(_ utf8: UnsafeBufferPointer<UInt8>, for region: EditRegion, in document: RenderedDocument) -> BlockPatch? {
        counts.withLock { $0.parts += 1 }
        return Self.moved(utf8).withUnsafeBufferPointer { GFMDialect().render($0, for: region, in: document) }
    }

    func count(_ utf8: UnsafeBufferPointer<UInt8>, isFromTop: Bool) -> TextCount { GFMDialect().count(utf8, isFromTop: isFromTop) }

    private static func moved(_ utf8: UnsafeBufferPointer<UInt8>) -> [UInt8] {
        utf8.map { byte in
            switch byte {
            case 65...90: (byte - 65 + 13) % 26 + 65
            case 97...122: (byte - 97 + 13) % 26 + 97
            default: byte
            }
        }
    }
}

/// Everything made from a document's text goes through the dialect of that document.
@MainActor @Suite(.serialized) struct DialectTests {
    init() {
        Harness.startApp()
        DocumentWindowController.defaults = MemoryDefaults()
    }

    private func show(_ layout: DocumentWindowController.Layout, _ h: Harness) {
        let item = NSMenuItem()
        item.tag = layout.rawValue
        h.controller.changeLayout(item)
    }
    private func outline(_ h: Harness) -> [String] {
        guard let list = h.controller.outline?.list else { return [] }
        return (0..<list.numberOfRows).map { (list.item(atRow: $0) as! OutlineSidebar.Node).heading.title }
    }
    private func words(_ h: Harness) async throws -> String { try #require(try await h.js("return document.querySelector('main').textContent") as? String) }

    @Test func aDocumentIsGitHubMarkdownUnlessToldOtherwise() {
        #expect(MarkdownDocument.defaultDialect is GFMDialect && MarkdownDocument().dialect is GFMDialect)
    }

    @Test func theWindowOpensWithTheDocumentsDialect() throws {
        let document = MarkdownDocument(), dialect = Rot13()
        document.dialect = dialect
        document.makeWindowControllers()
        defer { document.close() }
        #expect(document.windowController?.dialect as? Rot13 === dialect)
    }

    @Test func thePreviewFollowsAChange() async throws {
        let h = try await Harness("# Setup\n\nHello\n\nWorld\n"), dialect = Rot13()
        defer { h.close() }
        #expect(try await words(h).contains("Hello"))
        h.document.dialect = dialect
        #expect(h.pipeline.confirmedGeneration != h.pipeline.generation)
        try await h.settle()
        #expect(try await words(h).contains("Uryyb"))
        #expect(try await h.pageMatchesText())
        #expect(dialect.partialRenders == 0) // nothing was added to what the old dialect made

        h.select((h.editor.text as NSString).range(of: "Hello").upperBound)
        h.type(" again")
        try await h.settle()
        #expect(dialect.partialRenders > 0)
        #expect(try await words(h).contains("Uryyb ntnva"))
        #expect(try await h.pageMatchesText())

        h.document.dialect = GFMDialect()
        try await h.settle()
        #expect(try await words(h).contains("Hello again"))
        #expect(try await h.pageMatchesText())
    }

    /// The old dialect's render is under way, and there is a new edit, when the dialect changes.
    @Test func aRenderOfTheOldDialectIsDropped() async throws {
        let h = try await Harness("# Setup\n\nHello\n"), slow = Rot13(delay: .milliseconds(300))
        defer { h.close() }
        h.document.dialect = slow
        try await h.until("render under way") { slow.fullRenders == 1 }
        var wasShown = false
        let onShown = h.pipeline.onShown
        h.pipeline.onShown = { [pipeline = h.pipeline] in
            wasShown = wasShown || pipeline.shown.blocks.contains { $0.html.contains("Frghc") } // far from the edit
            onShown($0)
        }
        h.select(h.editor.utf16Count)
        h.type("\nmore\n")
        h.document.dialect = GFMDialect()
        try await h.settle()
        #expect(!wasShown)
        #expect(try await words(h).contains("Hello"))
        #expect(try await h.pageMatchesText())
    }

    @Test func aHiddenPreviewCatchesUp() async throws {
        let h = try await Harness("Hello\n")
        defer { h.close() }
        show(.editor, h)
        h.document.dialect = Rot13()
        show(.split, h)
        try await h.settle()
        #expect(try await words(h).contains("Uryyb"))
    }

    @Test(arguments: [DocumentWindowController.Layout.split, .preview]) func thePlaceIsKept(layout: DocumentWindowController.Layout) async throws {
        let h = try await Harness((0..<400).map { "## Part \($0)\n\nSome words to read here.\n\n" }.joined())
        defer { h.close() }
        h.controller.jump(toLine: 800)
        try await h.panesAgree()
        show(layout, h)
        try await Task.sleep(for: .milliseconds(300)) // the new width
        func line() async throws -> Double { h.pipeline.shown.line(for: try #require(await h.preview.position())) }
        let before = try await line()
        #expect(before > 700)
        h.document.dialect = Rot13()
        try await h.settle()
        try await Task.sleep(for: .milliseconds(300))
        #expect(abs(try await line() - before) < 2.5)
        #expect(try await h.pageMatchesText())
    }

    @Test(arguments: DocumentWindowController.Layout.allCases) func theTableOfContents(layout: DocumentWindowController.Layout) async throws {
        let h = try await Harness("# Setup\n\ntext\n\n## Other\n")
        defer { h.close() }
        show(layout, h)
        h.controller.toggleOutline(nil)
        try await h.until("headings") { outline(h) == ["Setup", "Other"] }
        h.document.dialect = Rot13()
        try await h.until("new headings") { outline(h) == ["Frghc", "Bgure"] }
    }

    /// The text is still being rendered for the table of contents when the dialect changes.
    @Test func theTableOfContentsWithoutAPreviewIsNeverOutOfDate() async throws {
        let h = try await Harness("# Setup\n"), slow = Rot13(delay: .milliseconds(200))
        defer { h.close() }
        show(.editor, h)
        h.controller.toggleOutline(nil)
        try await h.until("headings") { outline(h) == ["Setup"] }
        h.document.dialect = slow
        try await h.until("render under way") { slow.fullRenders == 1 }
        h.document.dialect = GFMDialect()
        try await Task.sleep(for: .milliseconds(800))
        #expect(outline(h) == ["Setup"])
    }

    @Test func headingsThatLinksLeadTo() async throws {
        let h = try await Harness("# First\n\ntext\n\n# Setup\n")
        defer { h.close() }
        h.document.dialect = Rot13()
        #expect(await h.controller.jump(toHeading: "frghc"))
        #expect(h.editor.textView.selectedRange().location == (h.editor.text as NSString).range(of: "# Setup").location)
        #expect(await !h.controller.jump(toHeading: "setup"))
    }

    /// Another file has no dialect of its own until it is opened, so it is read as it would be then.
    @Test func linkSuggestions() async throws {
        let folder = try temporaryFolder(), file = folder.appending(path: "doc.md")
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("# Setup\n\n".utf8).write(to: file)
        try Data("# Other\n".utf8).write(to: folder.appending(path: "other.md"))
        let h = try await Harness(contentsOf: file), view = h.editor.textView
        defer { h.close() }
        h.document.dialect = Rot13()
        for (typed, address) in [("[a](#", "#frghc"), ("[b](other.md#", "other.md#other")] {
            h.editor.update(to: "# Setup\n\n")
            h.select(h.editor.utf16Count)
            for c in typed { h.type(String(c)) }
            try await h.until("list for \(typed)") { view.typedLink?.targets?.map(\.address) == [address] }
        }
        try await h.settle()
    }

    @Test func exportAndPrint() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let h = try await Harness("# Setup\n\nHello\n")
        defer { h.close() }
        h.document.dialect = Rot13()
        let file = folder.appending(path: "out.html")
        try await h.document.exportHTML(to: file)
        let page = try String(contentsOf: file, encoding: .utf8)
        #expect(page.contains("Uryyb") && page.contains("Frghc") && !page.contains("Hello"))
        let paper = try #require(try await h.document.pdf().string)
        #expect(paper.contains("Uryyb") && !paper.contains("Hello"))
    }
}
