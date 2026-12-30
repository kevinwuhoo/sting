import AppKit
import MarkdownCore
import Synchronization
import TestCorpus
import Testing
@testable import AppCore

/// GitHub's Markdown, which notes how often it is asked to count, and can take its time to render like a long document.
private final class Counting: Dialect {
    private struct Log { var counts = 0, renderTime = Duration.zero, isRendering = false, countedWhileRendering = false }
    private let log = Mutex(Log())
    var counts: Int { log.withLock { $0.counts } }
    var countedWhileRendering: Bool { log.withLock { $0.countedWhileRendering } }
    func setRenderTime(_ time: Duration) { log.withLock { $0.renderTime = time } }

    func render(_ utf8: UnsafeBufferPointer<UInt8>) -> RenderedDocument {
        let time = log.withLock { $0.isRendering = true; return $0.renderTime }
        defer { log.withLock { $0.isRendering = false } }
        if time > .zero { Thread.sleep(forTimeInterval: Double(time.components.attoseconds) / 1e18 + Double(time.components.seconds)) }
        return GFMDialect().render(utf8)
    }
    func render(_ utf8: UnsafeBufferPointer<UInt8>, for region: EditRegion, in document: RenderedDocument) -> BlockPatch? { GFMDialect().render(utf8, for: region, in: document) }
    func count(_ utf8: UnsafeBufferPointer<UInt8>, isFromTop: Bool) -> TextCount {
        log.withLock { $0.counts += 1; if $0.isRendering { $0.countedWhileRendering = true } }
        return GFMDialect().count(utf8, isFromTop: isFromTop)
    }
}

@MainActor @Suite(.serialized) struct WordCountTests {
    /// The other suites run at the same time and share the usual defaults.
    init() { DocumentWindowController.defaults = MemoryDefaults() }

    private func layout(_ l: DocumentWindowController.Layout, _ h: Harness) {
        let item = NSMenuItem()
        item.tag = l.rawValue
        h.controller.changeLayout(item)
    }
    private func subtitle(_ h: Harness) -> String { h.controller.window!.subtitle }
    private func fresh(_ text: String, isFromTop: Bool = true) -> TextCount { TextSnapshot(copying: text as NSString).withUTF8 { GFMDialect().count($0, isFromTop: isFromTop) } }
    private func isCurrent(_ h: Harness) -> Bool { h.controller.wordCount?.document == fresh(h.editor.text) }
    private func state(_ h: Harness) -> NSControl.StateValue {
        let item = NSMenuItem(title: "", action: #selector(DocumentWindowController.toggleWordCount), keyEquivalent: "")
        return h.controller.validateMenuItem(item) ? item.state : .mixed
    }

    @Test func nothingIsCountedWhileItIsHidden() async throws {
        let h = try await Harness("# One two\n\nthree\n"), dialect = Counting()
        defer { h.close() }
        h.document.dialect = dialect
        try await h.settle()
        #expect(state(h) == .off && subtitle(h) == "")
        h.type("more words ")
        h.select(0, 8)
        layout(.editor, h)
        h.type("x")
        try await Task.sleep(for: .milliseconds(500))
        #expect(dialect.counts == 0 && h.controller.wordCount == nil)

        h.controller.toggleWordCount(nil)
        try await h.until("count") { isCurrent(h) }
        #expect(state(h) == .on && dialect.counts == 1)
        h.controller.toggleWordCount(nil)
        #expect(state(h) == .off && subtitle(h) == "")
        h.type("more")
        h.select(0, 3)
        try await Task.sleep(for: .milliseconds(500))
        #expect(dialect.counts == 1 && h.controller.wordCount == nil)
    }

    @Test func showsInEveryWindowAndIsRemembered() async throws {
        let a = try await Harness("One **two** three\n"), b = try await Harness("One\r\n")
        defer { a.close(); b.close() }
        #expect(subtitle(b) == "CRLF")
        a.controller.toggleWordCount(nil)
        try await a.until("both") { subtitle(a) == "3 words · less than 1 min read · 13 characters" && subtitle(b) == "1 word · less than 1 min read · 3 characters · CRLF" }
        let c = try await Harness("")
        defer { c.close() }
        try await c.until("new window") { subtitle(c) == "0 words · 0 characters" }
        c.controller.toggleWordCount(nil)
        #expect([a, b, c].map(subtitle) == ["", "CRLF", ""])
        let d = try await Harness("One\n")
        defer { d.close() }
        #expect(d.controller.wordCount == nil && subtitle(d) == "")
    }

    @Test(arguments: [DocumentWindowController.Layout.split, .editor, .preview])
    func followsEdits(in l: DocumentWindowController.Layout) async throws {
        let h = try await Harness("---\nt: x\n---\n\n" + Corpus.mixed(bytes: 5_000, unicode: true, seed: 7))
        defer { h.close() }
        layout(l, h)
        h.controller.toggleWordCount(nil)
        try await h.until("first count") { isCurrent(h) }
        var random = Corpus.Random(seed: 3)
        for _ in 0..<4 {
            for _ in 0..<5 {
                let length = (h.editor.text as NSString).length, at = Int.random(in: 0..<length - 40, using: &random)
                let range = (h.editor.text as NSString).rangeOfComposedCharacterSequences(for: NSRange(location: at, length: Int.random(in: 0..<30, using: &random)))
                h.select(range.location, range.length)
                h.type(["word ", "\n\n", "**", "```\n", "日本語", "[a](b)", ""].randomElement(using: &random)!)
            }
            h.select(0)
            try await h.until("count after edits") { isCurrent(h) }
        }
        h.document.undoManager!.undo()
        try await h.until("count after undo") { isCurrent(h) }
        h.editor.update(to: "Another program wrote this\n")
        try await h.until("other programs' changes") { h.controller.wordCount?.document == TextCount(words: 4, characters: 26) }
    }

    @Test func waitsForAPauseInTyping() async throws {
        let h = try await Harness("One\n"), dialect = Counting()
        defer { h.close() }
        h.controller.toggleWordCount(nil)
        try await h.until("first count") { isCurrent(h) }
        h.document.dialect = dialect
        try await h.until("new dialect") { dialect.counts == 1 }
        for _ in 0..<30 {
            h.type("a ")
            try await Task.sleep(for: .milliseconds(10))
        }
        try await h.until("count") { isCurrent(h) }
        #expect(dialect.counts <= 3) // one, unless the machine held up the typing
    }

    @Test(arguments: [DocumentWindowController.Layout.split, .editor])
    func thePreviewComesFirst(in l: DocumentWindowController.Layout) async throws {
        let h = try await Harness("One\n"), dialect = Counting()
        defer { h.close() }
        layout(l, h)
        h.controller.toggleWordCount(nil)
        try await h.until("first count") { isCurrent(h) }
        h.document.dialect = dialect
        try await h.until("new dialect") { dialect.counts == 1 }
        if l == .split { try await h.settle() }
        dialect.setRenderTime(.milliseconds(600)) // as for a long document
        h.type("two ")
        // Without a preview there is nothing to wait for.
        try await h.until("count", .seconds(l == .split ? 4 : 1)) { dialect.counts == 2 && isCurrent(h) }
        #expect(!dialect.countedWhileRendering)
    }

    @Test func countsTheSelection() async throws {
        let text = "---\ntitle: x\n---\n\nOne **two** three\n\n---\nfour: 4\n---\n"
        let h = try await Harness(text)
        defer { h.close() }
        let count = { h.controller.wordCount?.selection }
        func select(_ s: String) { let r = (text as NSString).range(of: s); h.select(r.location, r.length) }
        h.controller.toggleWordCount(nil)
        try await h.until("document") { isCurrent(h) }
        let whole = subtitle(h)
        #expect(count() == nil)

        select("two** three")
        try await h.until("selection") { count()?.words == 2 }
        #expect(subtitle(h).hasPrefix("Selected: 2 words · "))
        select("---\nfour: 4\n---") // no frontmatter down here
        try await h.until("not frontmatter") { count()?.words == 2 && count()?.characters == 7 }
        h.select(0, (text as NSString).length)
        try await h.until("everything") { count() == h.controller.wordCount?.document }
        let ranges = ["One", "three"].map { NSValue(range: (text as NSString).range(of: $0)) }
        h.editor.textView.selectedRanges = ranges
        try await h.until("two parts") { count() == TextCount(words: 2, characters: 9) }

        layout(.preview, h) // where it cannot be seen
        #expect(count() == nil && subtitle(h) == whole)
        layout(.split, h)
        try await h.until("back") { count()?.words == 2 }
        h.select(3)
        #expect(count() == nil && subtitle(h) == whole)
        select("One")
        h.type("")
        #expect(count() == nil)
        try await h.until("one less") { isCurrent(h) && h.controller.wordCount?.document?.words == 4 }
        h.select(0, 5)
        h.controller.toggleWordCount(nil)
        #expect(subtitle(h) == "")
    }

    @Test func aLongSelectionWaitsUntilItStaysPut() async throws {
        let h = try await Harness(String(repeating: "word ", count: 10_000)), dialect = Counting()
        defer { h.close() }
        h.controller.toggleWordCount(nil)
        try await h.until("first count") { isCurrent(h) }
        h.document.dialect = dialect
        try await h.until("new dialect") { dialect.counts == 1 }
        try await Task.sleep(for: .milliseconds(50))
        for i in 0..<20 {
            h.select(0, 40_000 + 5 * i)
            try await Task.sleep(for: .milliseconds(10))
        }
        try await h.until("selection") { h.controller.wordCount?.selection?.words == 8_019 }
        #expect(dialect.counts <= 3) // one more, unless the machine held up the selecting
    }

    @Test func countsWhatAnInputMethodCommits() async throws {
        let h = try await Harness("")
        defer { h.close() }
        h.controller.toggleWordCount(nil)
        try await h.until("empty") { isCurrent(h) }
        h.editor.textView.setMarkedText("かんじ", selectedRange: NSRange(location: 0, length: 3), replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(400))
        #expect(h.controller.wordCount?.document == TextCount() && h.controller.wordCount?.selection == nil)
        h.type("漢字")
        try await h.until("committed") { h.controller.wordCount?.document == TextCount(words: 1, characters: 2) }
    }

    @Test func numbersAreWrittenAsTheUserDoes() {
        let count = TextCount(words: 12_345, characters: 67_890)
        #expect(WordCount.describe(count, locale: Locale(identifier: "en_US")) == "12,345 words · 51 min read · 67,890 characters")
        #expect(WordCount.describe(count, locale: Locale(identifier: "de_DE")) == "12.345 words · 51 min read · 67.890 characters")
        #expect(WordCount.describe(TextCount(words: 1, characters: 1), locale: Locale(identifier: "en_US")) == "1 word · less than 1 min read · 1 character")
    }
}
