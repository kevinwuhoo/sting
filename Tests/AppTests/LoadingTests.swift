import AppKit
import MarkdownCore
import TestCorpus
import Testing
@testable import AppCore

/// What can happen between opening a document and seeing all of its preview.
@MainActor @Suite(.serialized) struct LoadingTests {
    private static let long = Corpus.mixed(bytes: 1_000_000)

    /// Waits for the moment when only the first screen is in the page.
    private func firstScreen(_ h: Harness) async throws {
        try await h.until("first screen") { h.preview.alphaValue == 1 }
        #expect(h.pipeline.shownGeneration == -1, "the rest should still be on its way")
    }

    /// Only a document with a file has a folder, and setting that asks for a reload before the first load.
    private func longFile() throws -> URL {
        let file = try temporaryFolder().appending(path: "a.md")
        try Data(Self.long.utf8).write(to: file)
        return file
    }

    @Test func firstScreenShowsBeforeTheRest() async throws {
        let h = try await Harness(Self.long) { h in
            #expect(h.preview.alphaValue == 0)
            try await firstScreen(h)
        }
        defer { h.close() }
        #expect(try await h.pageMatchesText())
    }

    @Test func anEditWhileThePageLoadsWins() async throws {
        let h = try await Harness("one\n\ntwo\n") { h in
            #expect(h.pipeline.shownGeneration == -1)
            h.select(3)
            h.type(" more")
        }
        defer { h.close() }
        #expect(h.pipeline.shown.blocks.first?.html.contains("one more") == true)
        #expect(try await h.pageMatchesText())
    }

    @Test func anEditAfterTheFirstScreenWins() async throws {
        let h = try await Harness(Self.long) { h in
            try await firstScreen(h)
            h.select(0)
            h.type("```\n") // changes every block
        }
        defer { h.close() }
        #expect(try await h.pageMatchesText())
    }

    @Test func textCommittedWhileThePageLoadsIsShown() async throws {
        let h = try await Harness("x") { h in
            h.select(1)
            h.editor.textView.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            try await Task.sleep(for: .milliseconds(20))
            h.type("日")
        }
        defer { h.close() }
        #expect(try await h.pageMatchesText())
        #expect(h.editor.text == "x日")
    }

    @Test func aReloadWhileThePageLoadsStartsOver() async throws {
        let h = try await Harness(Self.long) { h in
            h.pipeline.reload()
            try await firstScreen(h)
            h.pipeline.reload()
        }
        defer { h.close() }
        #expect(try await h.pageMatchesText())
    }

    @Test(arguments: [ScrollSync.Pane.editor, .preview]) func scrollingTheFirstScreenIsKept(leader: ScrollSync.Pane) async throws {
        let h = try await Harness(contentsOf: longFile()) { h in
            try await firstScreen(h)
            if leader == .editor {
                h.editor.onUserInput()
                h.scrollEditor(to: 0.6)
            } else {
                h.preview.onUserInput()
                _ = try await h.js("scrollTo(0, 400)")
            }
        }
        defer { h.close() }
        try await h.panesAgree()
        guard leader == .preview else { return }
        #expect(try await h.js("return scrollY") as? Double == 400)

        // With syncing off, nothing left over from loading may move the preview.
        h.controller.sync!.isEnabled = false
        _ = try await h.js("scrollTo(0, 3000)")
        h.editor.onUserInput()
        h.pipeline.textChanged(byUser: false)
        try await h.settle()
        try await Task.sleep(for: .milliseconds(80))
        #expect(try await h.js("return scrollY") as? Double == 3000)
    }

    @Test func aScrollBeforeThePreviewExistsIsFollowed() async throws {
        let h = try await Harness(contentsOf: longFile(), beforePreview: { $0.scrollEditor(to: 0.6) })
        defer { h.close() }
        try await h.panesAgree()
    }

    /// A click alone must not make the preview, which is still at the top, move the editor there.
    @Test(arguments: [0, 300]) func aClickOnTheFirstScreenKeepsTheScrollOfTheEditor(pause: Int) async throws {
        let h = try await Harness(contentsOf: longFile(), whileLoading: { h in
            try await firstScreen(h)
            h.preview.onUserInput()
        }, beforePreview: { $0.scrollEditor(to: 0.6) })
        defer { h.close() }
        try await Task.sleep(for: .milliseconds(pause)) // the page measures its blocks when idle
        let line = h.editor.syncLine
        #expect(line > 1_000)
        try await h.panesAgree()
        #expect(abs(h.editor.syncLine - line) < 2.5)
    }

    /// The first keys land in blocks that are not in the page yet, the later ones are patched into it.
    @Test func typingWhileTheRestLoadsKeepsThePageInStep() async throws {
        var newest = -1
        let h = try await Harness(Self.long) { h in
            let previous = h.pipeline.onShown
            h.pipeline.onShown = { previous($0); #expect($0 >= newest); newest = $0 }
            try await firstScreen(h)
            let middle = (h.editor.text as NSString).range(of: "\n\n", range: NSRange(location: 500_000, length: 5_000)).location
            h.select(middle)
            h.editor.textView.scrollRangeToVisible(NSRange(location: middle, length: 0))
            for s in ["\n\n", "o", "n", "e", "\n\n", "# Two", "\n\n", "t", "h", "r", "e", "e"] {
                h.type(s)
                try await Task.sleep(for: .milliseconds(15))
            }
        }
        defer { h.close() }
        #expect(h.pipeline.shown == h.fullRender())
        #expect(try await h.pageMatchesText())
        try await h.panesAgree()
        try await h.pageHeightIsExact(after: "typing")
    }

    /// An element's name can shadow a property of `document`.
    @Test func theFirstScreenIsDrawnWhateverTheDocumentNames() async throws {
        let h = try await Harness("<img name=\"hidden\" alt=x>\n")
        defer { h.close() }
        #expect(try await h.js("return document.hidden === false") as? Bool == false, "the name should shadow it")
        #expect(try await h.js("return preview.drawn() instanceof Promise") as? Bool == true)
    }
}
