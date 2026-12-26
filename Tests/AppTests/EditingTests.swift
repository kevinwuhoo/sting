import AppKit
import MarkdownCore
import TestCorpus
import Testing
@testable import AppCore

@MainActor @Suite(.serialized) struct EditingTests {
    @Test func typingUpdatesThePreviewAndKeepsTheCaret() async throws {
        let h = try await Harness("# Title\n\nHello world\n")
        defer { h.close() }
        h.select(14)
        for (i, c) in " *there*".enumerated() {
            h.type(String(c))
            #expect(h.editor.textView.selectedRange().location == 15 + i)
        }
        try await h.settle()
        #expect(try await h.js("return document.querySelector('em').textContent") as? String == "there")
        #expect(try await h.pageMatchesText())
    }

    @Test func randomEditsNeverLeaveThePageOutOfStep() async throws {
        let h = try await Harness(Corpus.mixed(bytes: 20_000, unicode: true))
        defer { h.close() }
        var r = Corpus.Random(seed: 5)
        let pieces = ["x", "\n\n", "```\n", "<details>\n\n", "</details>\n\n", "[^1]: note\n", "[^1]", "# h\n", "| a |\n|---|\n", "---\n", "key: value\n"]
        for step in 1...150 {
            let n = h.editor.utf16Count
            let at = Int.random(in: 0...(step % 4 == 0 ? min(n, 60) : n), using: &r) // the frontmatter is at the top
            h.select(at, step % 5 == 0 ? min(Int.random(in: 0...300, using: &r), n - at) : 0)
            if step % 11 == 0 { h.editor.textView.undoManager?.undo() } else { h.type(pieces.randomElement(using: &r)!) }
            if step % 3 == 0 { try await Task.sleep(for: .milliseconds(2)) }
        }
        try await h.settle()
        #expect(try await h.pageMatchesText())
        #expect(h.pipeline.shown == h.fullRender())
    }

    @Test func editingFrontmatterUpdatesThePreview() async throws {
        let h = try await Harness("---\ntitle: One\n---\n\n# Head\n")
        defer { h.close() }
        func value() async throws -> String? { try await h.js("return document.querySelector('table.frontmatter td')?.textContent ?? null") as? String }
        #expect(try await value() == "One")
        h.select(14)
        for (typed, shown) in [("s", "Ones"), ("\ntags:\n- a", "Ones"), ("\n<b>: |", nil)] as [(String, String?)] {
            h.type(typed)
            try await h.settle()
            #expect(try await value() == shown)
            #expect(try await h.pageMatchesText())
            #expect(h.pipeline.shown == h.fullRender())
        }
        h.select(4, 6) // without a key it is Markdown again
        h.type("")
        try await h.settle()
        #expect(try await h.js("return document.querySelectorAll('.frontmatter').length") as? Int == 0)
        #expect(try await h.pageMatchesText())
    }

    @Test func editedBlocksAppearBeforeTheFullRender() async throws {
        let h = try await Harness(Corpus.mixed(bytes: 200_000))
        defer { h.close() }
        var wasConfirmed = false // when it was first shown
        let previous = h.pipeline.onShown
        h.pipeline.onShown = { previous($0); wasConfirmed = h.pipeline.confirmedGeneration == $0 }
        h.select((h.editor.text as NSString).range(of: "\n\n", range: NSRange(location: 100_000, length: 5_000)).location)
        for s in ["x", "\n", "\n", "# New", "\n", "- item"] { // each lands on the page before the next
            h.type(s)
            try await h.until("shown") { h.pipeline.shownGeneration == h.pipeline.generation }
            #expect(!wasConfirmed)
            #expect(h.pipeline.shown == h.fullRender())
            #expect(try await h.pageMatchesText())
        }
        // Opening a fence changes everything below it, so this has to wait for the full render.
        h.type("\n\n```\n")
        try await h.until("shown") { h.pipeline.shownGeneration == h.pipeline.generation }
        #expect(wasConfirmed)
        #expect(try await h.pageMatchesText())
    }

    @Test func editsDuringAFullRenderAreNeverTakenBack() async throws {
        let h = try await Harness(Corpus.mixed(bytes: 1_000_000))
        defer { h.close() }
        h.select((h.editor.text as NSString).range(of: "\n\n", range: NSRange(location: 500_000, length: 5_000)).location)
        h.type("\n\nstart")
        var newest = -1
        let previous = h.pipeline.onShown
        h.pipeline.onShown = { previous($0); #expect($0 >= newest); newest = $0 }
        for step in 0..<40 { // long pauses let full renders start, and the next key arrives while they run
            h.type("x")
            try await Task.sleep(for: .milliseconds(step % 4 == 0 ? 210 : 15))
        }
        try await h.settle()
        #expect(h.pipeline.shown == h.fullRender())
        #expect(try await h.pageMatchesText())
    }

    @Test func undoRestoresTextAndPreview() async throws {
        let h = try await Harness("one\n\ntwo\n")
        defer { h.close() }
        h.select(3)
        h.type("abc")
        try await h.settle()
        h.editor.textView.undoManager?.undo()
        try await h.settle()
        #expect(h.editor.text == "one\n\ntwo\n")
        #expect(try await h.pageMatchesText())
    }

    @Test func visibleSourceIsColoured() async throws {
        let h = try await Harness("# Heading\n\nplain\n\n```\ncode\n```\n\n**bold**\n")
        defer { h.close() }
        let text = h.editor.text as NSString
        #expect(h.editor.color(at: 2) == SyntaxTheme.colors[.heading])
        #expect(h.editor.color(at: text.range(of: "plain").location) == nil)
        #expect(h.editor.color(at: text.range(of: "bold").location) == SyntaxTheme.colors[.strong])
        // Opening a fence above recolours everything below it.
        h.select(text.range(of: "plain").location)
        h.type("```\n")
        #expect(h.editor.color(at: (h.editor.text as NSString).range(of: "plain").location) == SyntaxTheme.colors[.codeBlock])
    }

    @Test func toolbarFillsLaterWithoutMovingTheText() async throws {
        Harness.startApp()
        let document = MarkdownDocument()
        document.makeWindowControllers()
        defer { document.close() }
        let controller = document.windowController!, window = controller.window!
        let previewOnly = NSMenuItem()
        previewOnly.tag = DocumentWindowController.Layout.preview.rawValue
        controller.changeLayout(previewOnly) // a shortcut can arrive before the control exists
        controller.showWindow(nil)
        let area = window.contentLayoutRect
        #expect(window.toolbar?.items.isEmpty == true)

        for _ in 0..<400 where window.toolbar?.items.isEmpty != false { try await Task.sleep(for: .milliseconds(5)) }
        window.layoutIfNeeded()
        #expect(window.contentLayoutRect == area)
        let control = try #require(window.toolbar?.items.last?.view?.subviews.first as? LayoutControl)
        let hovered = control.trackingAreas.filter { $0.owner.map { "\(type(of: $0))" } == "NSToolTipManager" }
        #expect(hovered.count == 3) // drawing the control ourselves loses the system's
        #expect(control.toolTipTags.map { control.view(control, stringForToolTip: $0, point: .zero, userData: nil) } == ["Editor (⌘1)", "Split (⌘2)", "Preview (⌘3)"])
        #expect(control.selectedSegment == DocumentWindowController.Layout.preview.rawValue)
        control.selectedSegment = DocumentWindowController.Layout.split.rawValue
        control.sendAction(control.action, to: control.target)
        #expect(controller.layout == .split)
    }

    @Test func pastedLineEndingsBecomeLF() async throws {
        let h = try await Harness("")
        defer { h.close() }
        h.type("a\r\nb\rc")
        #expect(h.editor.text == "a\nb\nc")
    }

    @Test func compositionIsNotRenderedUntilCommitted() async throws {
        let h = try await Harness("x")
        defer { h.close() }
        h.select(1)
        h.editor.textView.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await h.js("return document.querySelector('p').textContent") as? String == "x")
        h.type("日")
        try await h.settle()
        #expect(try await h.js("return document.querySelector('p').textContent") as? String == "x日")
    }

    private func paste(_ s: String, into h: Harness) {
        let board = NSPasteboard.withUniqueName() // never the user's clipboard
        defer { board.releaseGlobally() }
        board.setString(s, forType: .string)
        _ = h.editor.textView.readSelection(from: board, type: .string)
    }

    @Test(arguments: ["\n", "\r\n"]) func pasteWorksTheSameWithEitherLineEnding(ending: String) async throws {
        let h = try await Harness("abcd\nabcd\nabcd\n")
        defer { h.close() }
        h.editor.textView.selectedRanges = [0, 5, 10].map { NSValue(range: NSRange(location: $0, length: 2)) }
        paste("X\(ending)Y", into: h)
        #expect(h.editor.text == "X\nYcd\ncd\ncd\n")
        h.editor.textView.undoManager?.undo()
        #expect(h.editor.text == "abcd\nabcd\nabcd\n")
    }

    @Test func caretIsRevealedOnlyWhileTheUserCanSeeIt() async throws {
        let h = try await Harness(Corpus.mixed(bytes: 200_000))
        defer { h.close() }
        h.select(100)
        h.type("x")
        #expect(h.editor.visibleCaretLine != nil)
        h.editor.contentView.scroll(to: NSPoint(x: 0, y: h.editor.textView.frame.height / 2))
        #expect(h.editor.visibleCaretLine == nil)
        try await h.settle()
        try await h.until("preview stays with the editor") {
            let p = try await h.js("return preview.position()") as! [Double]
            return abs(h.pipeline.shown.line(for: BlockPosition(block: Int(p[0]), fraction: p[1])) - h.editor.syncLine) < 4
        }
    }

    /// 16-bit layers would double the memory of the text on wide-colour displays.
    @Test func sourceIsDrawnWithEightBitsPerChannel() async throws {
        let h = try await Harness("# Title")
        defer { h.close() }
        h.controller.window!.displayIfNeeded()
        func drawn(_ layer: CALayer) -> [CALayer] { (layer.contents == nil ? [] : [layer]) + (layer.sublayers ?? []).flatMap(drawn) }
        let formats = drawn(try #require(h.editor.textView.layer)).map(\.contentsFormat)
        #expect(!formats.isEmpty && formats.allSatisfy { $0 == .RGBA8Uint })
    }
}
