import AppKit
import TestCorpus
import Testing
@testable import AppCore
@testable import PreviewCore

@MainActor @Suite(.serialized) struct OpeningLayoutTests {
    private typealias Layout = DocumentWindowController.Layout
    private static let numbered = "# Title\n\n" + (0..<600).map { "Paragraph \($0)\n\n## Part \($0)\n\n" }.joined()

    init() {
        Harness.startApp()
        DocumentWindowController.defaults = MemoryDefaults() // the table of contents
        OpeningLayout.current = .split
        OpeningLayout.lastUsed = .split
    }

    private func write(_ text: String) throws -> URL {
        let file = try temporaryFolder().appending(path: "a.md")
        try Data(text.utf8).write(to: file)
        return file
    }

    /// Without `Harness`, which waits for a preview. Returns when the window has everything it opens with.
    private func open(_ file: URL? = nil, whenDrawn: (DocumentWindowController) -> Void = { _ in }) async throws -> DocumentWindowController {
        let document = try file.map { try MarkdownDocument(contentsOf: $0, ofType: MarkdownDocument.typeName) } ?? MarkdownDocument()
        NSDocumentController.shared.addDocument(document) // which keeps it
        document.makeWindowControllers()
        let c = document.windowController!
        c.window!.setFrame(NSRect(x: 60, y: 60, width: 1000, height: 700), display: true)
        c.showWindow(nil)
        c.window!.orderFrontRegardless()
        whenDrawn(c)
        try await until("the toolbar") { c.window!.toolbar!.items.count == 3 }
        return c
    }

    private func close(_ c: DocumentWindowController) {
        guard let document = c.document as? MarkdownDocument else { return } // closed already
        document.updateChangeCount(.changeCleared)
        document.close()
    }

    private func until(_ what: String, _ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while await !condition() {
            if ContinuousClock.now > deadline { throw Harness.Timeout(what: what) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func settle(_ c: DocumentWindowController) async throws {
        c.preview!.keepRenderingWhenHidden()
        try await until("the preview") { c.pipeline!.confirmedGeneration == c.pipeline!.generation }
    }

    private func choose(_ layout: Layout, in c: DocumentWindowController) {
        let item = NSMenuItem()
        item.tag = layout.rawValue
        c.changeLayout(item)
    }

    /// What is on screen is what the window says it shows.
    private func check(_ c: DocumentWindowController, _ layout: Layout) {
        c.window!.layoutIfNeeded()
        #expect(c.layout == layout)
        #expect(c.editor.isHiddenOrHasHiddenAncestor == (layout == .preview))
        #expect(c.previewPane.isHiddenOrHasHiddenAncestor == (layout == .editor))
        let width = c.window!.contentView!.bounds.width
        for pane in [c.editor, c.previewPane] where !pane.isHiddenOrHasHiddenAncestor { #expect(abs(pane.frame.width - (layout == .split ? width / 2 : width)) < 3) }
        for tag in 0..<3 {
            let item = NSMenuItem(title: "", action: #selector(DocumentWindowController.changeLayout), keyEquivalent: "")
            item.tag = tag
            _ = c.validateMenuItem(item)
            #expect((item.state == .on) == (tag == layout.rawValue))
        }
    }

    @Test(arguments: [("Editor", 0), ("Split", 1), ("Preview", 2)]) func documentsOpenInTheChosenLayout(title: String, tag: Int) async throws {
        let settings = SettingsWindow(), layout = Layout(rawValue: tag)!
        #expect(settings.layoutMenu.titleOfSelectedItem == "Split")
        let before = try await open(write("before"))
        settings.layoutMenu.selectItem(withTitle: title)
        settings.layoutMenu.sendAction(settings.layoutMenu.action, to: settings.layoutMenu.target)
        #expect(SettingsWindow().layoutMenu.titleOfSelectedItem == title)
        check(before, .split) // only documents opened from now on
        close(before)
        let c = try await open(write("# One\n"))
        defer { close(c) }
        check(c, layout)
        for other in [Layout.preview, .editor, .split, layout] {
            choose(other, in: c)
            check(c, other)
        }
    }

    @Test func theEditorAloneStartsNoPreview() async throws {
        OpeningLayout.current = .editor
        DocumentWindowController.defaults.set(true, forKey: "showsOutline")
        let c = try await open(write(Self.numbered))
        defer { close(c) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(c.preview == nil && c.pipeline == nil && c.previewPane.subviews.isEmpty)
        #expect(c.window!.firstResponder === c.editor.textView)
        // The table of contents works, and follows the text.
        try await until("the headings") { c.outline?.list.numberOfRows ?? 0 > 600 }
        c.editor.contentView.scroll(to: NSPoint(x: 0, y: c.editor.textView.frame.height / 2))
        try await until("the section in view") { c.outline!.list.selectedRow > 200 || c.outline!.list.selectedRowIndexes.contains { $0 > 200 } }
        // What was typed and where the user is reaches the preview once it is there.
        c.editor.textView.insertText("New\n\n", replacementRange: NSRange(location: 0, length: 0))
        c.editor.contentView.scroll(to: NSPoint(x: 0, y: c.editor.textView.frame.height / 2))
        let line = c.editor.syncLine
        #expect(line > 100)
        choose(.split, in: c)
        #expect(c.preview != nil)
        try await settle(c)
        #expect(c.pipeline!.shown.blocks.first?.html.contains("New") == true)
        try await Task.sleep(for: .milliseconds(400))
        let place = try #require(await c.preview!.position())
        #expect(abs(c.pipeline!.shown.line(for: place) - line) < 2.5)
        #expect(abs(c.editor.syncLine - line) < 2.5)
    }

    @Test func commandsOfThePreviewWorkBeforeThereIsOne() async throws {
        OpeningLayout.current = .editor
        let c = try await open(write("one\n"))
        defer { close(c) }
        func state(_ action: Selector) -> NSControl.StateValue {
            let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
            _ = c.validateMenuItem(item)
            return item.state
        }
        #expect(state(#selector(DocumentWindowController.toggleSyncScrolling)) == .on && state(#selector(DocumentWindowController.toggleRemoteImages)) == .off)
        #expect(c.preview == nil)
        c.toggleSyncScrolling(nil)
        c.toggleRemoteImages(nil)
        #expect(state(#selector(DocumentWindowController.toggleSyncScrolling)) == .off && state(#selector(DocumentWindowController.toggleRemoteImages)) == .on)
        check(c, .editor)
    }

    @Test func thePreviewAloneDoesNotColourTheSource() async throws {
        OpeningLayout.current = .preview
        let c = try await open(write("# Title\n\ntext\n"), whenDrawn: { #expect($0.editor.color(at: 0) == nil) })
        defer { close(c) }
        try await settle(c)
        #expect(c.window!.firstResponder === c.preview && c.preview!.alphaValue == 1)
        #expect(c.editor.color(at: 0) == nil)
        choose(.split, in: c)
        try await until("colours, once it is drawn") { c.editor.color(at: 0) != nil }
        #expect(c.window!.firstResponder === c.editor.textView)
    }

    @Test(arguments: [OpeningLayout.editor, .preview]) func filesStillOpenWhereTheyWereLeft(layout: OpeningLayout) async throws {
        let file = try write(Self.numbered)
        var c = try await open(file)
        try await settle(c)
        c.editor.contentView.scroll(to: NSPoint(x: 0, y: c.editor.textView.frame.height / 2))
        let line = c.editor.syncLine
        close(c)
        OpeningLayout.current = layout
        c = try await open(file)
        defer { close(c) }
        #expect(line > 100 && abs(c.lineInView - line) < 1.5)
        choose(.split, in: c)
        try await settle(c)
        let place = try #require(await c.preview!.position())
        #expect(abs(c.pipeline!.shown.line(for: place) - line) < 2.5)
        #expect(abs(c.editor.syncLine - line) < 2.5)
    }

    /// The last choice counts, in whichever window it was made.
    @Test func usedLastIsTheLastChoiceInAnyWindow() async throws {
        let a = try await open(write("a")), b = try await open(write("b"))
        defer { close(a); close(b) }
        choose(.editor, in: b)
        choose(.preview, in: a)
        OpeningLayout.current = .last // chosen afterwards, and still right
        let c = try await open(write("c"))
        check(c, .preview)
        close(c)
        choose(.editor, in: b)
        close(b)
        let d = try await open(write("d"))
        check(d, .editor)
        close(d)
        check(a, .preview)
    }

    @Test func aDoubleClickIsNoChoiceOfALayout() async throws {
        (OpeningLayout.current, OpeningLayout.lastUsed) = (.last, .preview)
        let c = try await open(write("one two\n"))
        defer { close(c) }
        try await settle(c)
        c.preview!.onDoubleClick(try #require(DoubleClick([0, 1, 0.5, "one two", 4, 7] as [Any])))
        check(c, .split)
        #expect(OpeningLayout.lastUsed == .preview)
    }

    /// There would be nowhere to type.
    @Test func aNewDocumentAlwaysHasTheSource() async throws {
        OpeningLayout.current = .preview
        var c = try await open()
        check(c, .split)
        close(c)
        OpeningLayout.current = .editor
        c = try await open()
        check(c, .editor)
        close(c)
    }

    /// The window's own state needs a coder that only AppKit can make.
    private static func parts(_ c: DocumentWindowController) -> [NSResponder] {
        let split = c.window!.contentViewController as! NSSplitViewController
        return [c, split, split.splitView, c.editor, c.editor.textView, c.previewPane]
    }

    /// AppKit keeps the state of windows that were open at quitting. It must not hide a pane that the layout shows.
    @Test func aRestoredWindowOpensAsTheSettingSays() async throws {
        let file = try write("one\n"), old = try await open(file)
        choose(.preview, in: old)
        let state = NSKeyedArchiver(requiringSecureCoding: true)
        for part in Self.parts(old) { part.encodeRestorableState(with: state) }
        close(old)
        OpeningLayout.current = .editor
        let c = try await open(file), saved = try NSKeyedUnarchiver(forReadingFrom: state.encodedData)
        defer { close(c) }
        for part in Self.parts(c) { part.restoreState(with: saved) }
        check(c, .editor)
        #expect(c.preview == nil)
    }

    /// How AppKit reopens a document's window at launch.
    @Test(arguments: [(OpeningLayout.editor, 0), (.preview, 2)]) func reopeningAtLaunchFollowsTheSetting(setting: OpeningLayout, tag: Int) async throws {
        let document = try MarkdownDocument(contentsOf: write("one\n"), ofType: MarkdownDocument.typeName)
        NSDocumentController.shared.addDocument(document)
        OpeningLayout.current = setting
        let nothing = NSKeyedArchiver(requiringSecureCoding: true)
        nothing.finishEncoding()
        var window: NSWindow?
        document.restoreWindow(withIdentifier: NSUserInterfaceItemIdentifier("document"), state: try NSKeyedUnarchiver(forReadingFrom: nothing.encodedData)) { restored, _ in window = restored }
        try await until("the window") { document.windowController != nil }
        let c = document.windowController!
        defer { close(c) }
        #expect(window == nil || window === c.window)
        c.showWindow(nil)
        try await until("the toolbar") { c.window!.toolbar!.items.count == 3 }
        check(c, Layout(rawValue: tag)!)
        #expect((c.preview == nil) == (setting == .editor))
    }
}
