import AppKit
import MarkdownCore
import TestCorpus
import Testing
@testable import AppCore

@MainActor @Suite(.serialized) struct ResumePositionTests {
    private static let long = Corpus.mixed(bytes: 200_000)
    private static let numbered = (0..<600).map { "Paragraph \($0)\n\n" }.joined()

    init() {
        Harness.startApp()
        Preference.resume.isOn = true
    }

    private func write(_ text: String) throws -> URL {
        let file = try temporaryFolder().appending(path: "a.md")
        try Data(text.utf8).write(to: file)
        return file
    }

    private func previewLine(_ h: Harness) async throws -> Double { h.pipeline.shown.line(for: try #require(await h.preview.position())) }

    /// Opens a file, leaves it with the caret and both panes further down, and closes it.
    private func leave(_ file: URL, at fraction: Double = 0.6) async throws -> (line: Double, caret: Int) {
        let h = try await Harness(contentsOf: file)
        h.select(h.editor.index.start(of: h.editor.lineCount / 2) + 3)
        h.scrollEditor(to: fraction)
        try await h.panesAgree()
        let place = (h.editor.syncLine, h.editor.textView.selectedRange().location)
        h.close()
        return place
    }

    /// The first thing on screen, in either pane, is the old place.
    @Test func opensWhereItWasLeftWithoutShowingTheTop() async throws {
        let file = try write(Self.long)
        let old = try await leave(file)
        var firstLine: Double?, firstPreview: Double?
        let h = try await Harness(contentsOf: file, whileLoading: { h in
            try await h.until("preview visible") { h.preview.alphaValue == 1 }
            firstPreview = try await previewLine(h)
        }, beforePreview: { firstLine = $0.editor.syncLine })
        defer { h.close() }
        #expect(h.editor.textView.selectedRange() == NSRange(location: old.caret, length: 0))
        #expect(abs(try #require(firstLine) - old.line) < 1.5)
        #expect(abs(try #require(firstPreview) - old.line) < 2.5)
        try await Task.sleep(for: .milliseconds(400)) // heights are refined when idle
        #expect(abs(h.editor.syncLine - old.line) < 1.5)
        #expect(abs(try await previewLine(h) - old.line) < 2.5)
        #expect(try await h.pageMatchesText())
    }

    /// A tab takes on the size of the window it joins, which wraps the text anew.
    @Test func opensThereAsATabOfASmallerWindow() async throws {
        let file = try write(Self.long)
        let old = try await leave(file)
        let other = try await Harness("other")
        defer { other.close() }
        other.controller.window!.setFrame(NSRect(x: 60, y: 60, width: 620, height: 420), display: true)
        let document = try MarkdownDocument(contentsOf: file, ofType: MarkdownDocument.typeName)
        defer { document.close() }
        document.makeWindowControllers()
        let window = document.windowController!.window!
        document.showWindows()
        #expect(window.tabbedWindows?.count == 2 && window.frame.width == 620)
        #expect(abs(document.windowController!.editor.syncLine - old.line) < 1.5)
    }

    @Test func findsTheTextAgainAfterAChangeElsewhere() async throws {
        let file = try write(Self.numbered)
        let old = try await leave(file)
        try Data((String(repeating: "New\n\n", count: 40) + Self.numbered).utf8).write(to: file)
        let h = try await Harness(contentsOf: file)
        defer { h.close() }
        #expect(abs(h.editor.syncLine - old.line - 80) < 1.5)
        #expect(h.editor.textView.selectedRange().location == old.caret + 200)
        try await h.panesAgree()
    }

    @Test func opensAtTheTopWhenTheTextIsGone() async throws {
        let file = try write(Self.numbered)
        _ = try await leave(file)
        try Data(Self.numbered.replacing("Paragraph", with: "Other").utf8).write(to: file)
        let h = try await Harness(contentsOf: file)
        defer { h.close() }
        #expect(h.editor.lineInView == 0 && h.editor.textView.selectedRange().location == 0)
        #expect(try await previewLine(h) == 0)
    }

    @Test func remembersAPreviewThatWasScrolledByItself() async throws {
        let file = try write(Self.numbered)
        var h = try await Harness(contentsOf: file)
        h.preview.onUserInput()
        _ = try await h.js("scrollTo(0, 5000)")
        try await h.panesAgree()
        let line = try await previewLine(h)
        h.close()
        h = try await Harness(contentsOf: file)
        #expect(abs(try await previewLine(h) - line) < 2.5)
        h.close()
    }

    @Test func quittingRemembersOpenFiles() async throws {
        let file = try write(Self.numbered)
        let h = try await Harness(contentsOf: file)
        NSDocumentController.shared.addDocument(h.document)
        h.select(500)
        h.scrollEditor(to: 0.4)
        #expect(ResumePosition.of(file) == nil, "scrolling alone stores nothing")
        AppDelegate().applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        #expect(ResumePosition.of(file) != nil)
        h.close()
    }

    @Test func turningItOffForgetsEverything() async throws {
        let file = try write(Self.numbered)
        _ = try await leave(file)
        #expect(ResumePosition.of(file) != nil)
        Preference.resume.isOn = false
        Preference.resume.isOn = true
        #expect(ResumePosition.of(file) == nil)
        Preference.resume.isOn = false
        _ = try await leave(file)
        Preference.resume.isOn = true
        #expect(ResumePosition.of(file) == nil)
    }

    /// So that the preview of a long one can show its first screen early.
    @Test func aFileThatWasNotScrolledIsNotStored() async throws {
        let file = try write(Self.numbered)
        (try await Harness(contentsOf: file)).close()
        #expect(ResumePosition.of(file) == nil)
    }

    @Test func keepsTheNewestHundredFiles() throws {
        ResumePosition.forgetAll()
        let anchor = ResumePosition.Anchor(line: 5, hash: 1, distance: 0), start = ResumePosition.Anchor(line: 0, hash: 1, distance: 0)
        func file(_ i: Int) -> URL { URL(filePath: "/nowhere/\(i).md") }
        for i in 0..<ResumePosition.limit + 3 { ResumePosition(view: anchor, caret: anchor, column: i).store(for: file(i)) }
        #expect((0..<ResumePosition.limit + 3).filter { ResumePosition.of(file($0)) == nil } == [0, 1, 2])
        #expect(ResumePosition.of(file(50))?.column == 50)
        ResumePosition(view: start, caret: start, column: 0).store(for: file(50))
        #expect(ResumePosition.of(file(50)) == nil, "the top needs no entry")
    }

    @Test(arguments: ["", "\n\n\n", "one", "a 👨‍👩‍👧 b\n\n\n", "日本\n"]) func everyPlaceSurvivesARoundTrip(text: String) {
        let editor = EditorView()
        editor.load(text)
        var i = 0
        while i <= text.utf16.count {
            editor.textView.setSelectedRange(NSRange(location: i, length: 0))
            let place = editor.textView.selectedRange().location, position = editor.resumePosition(viewing: 0)
            editor.textView.setSelectedRange(NSRange(location: 0, length: 0))
            editor.resume(at: position)
            #expect(editor.textView.selectedRange().location == place)
            i += 1
        }
    }

    /// AppKit's own copy of the place would not follow the text, or the setting.
    @Test func windowRestorationLeavesThePlaceAlone() {
        let editor = EditorView()
        editor.load(Self.numbered)
        editor.textView.setSelectedRange(NSRange(location: 500, length: 0))
        for view in [editor, editor.textView] as [NSResponder] {
            let state = NSKeyedArchiver(requiringSecureCoding: false), nothing = NSKeyedArchiver(requiringSecureCoding: false)
            view.encodeRestorableState(with: state)
            #expect(state.encodedData == nothing.encodedData)
        }
    }
}
