import AppKit
import MarkdownCore
import TestCorpus
import Testing
import WebKit
@testable import AppCore
@testable import PreviewCore

/// The windows are really in tabs and in the Dock here.
@MainActor @Suite(.serialized) struct WindowAbsenceTests {
    init() {
        Harness.startApp()
        _ = ownFindPasteboard
        NSPasteboard(name: .find).clearContents()
        WindowAbsence.limit = .milliseconds(300)
    }

    private func window(_ h: Harness) -> NSWindow { h.controller.window! }
    private func select(_ h: Harness) { window(h).tabGroup!.selectedWindow = window(h) }
    /// 0 if there is none.
    private func process(_ h: Harness) -> pid_t { h.preview.value(forKey: "_webProcessIdentifier") as? pid_t ?? 0 }
    private func previewLine(_ h: Harness) async throws -> Double { h.pipeline.shown.line(for: try #require(await h.preview.position())) }

    /// Opens another document, which becomes the selected tab, and waits for what that does to the first.
    private func putAway(_ h: Harness) async throws -> Harness {
        let other = try await Harness("other")
        try #require(window(h).tabGroup === window(other).tabGroup && window(other).tabGroup?.selectedWindow === window(other))
        try await h.until("freed") { h.controller.isPreviewFreed }
        return other
    }

    private func bringBack(_ h: Harness) async throws {
        select(h)
        #expect(!h.controller.isPreviewFreed)
        h.preview.keepRenderingWhenHidden()
        try await h.settle()
    }

    @Test func aTabBehindAnotherLosesItsProcessAfterTheLimit() async throws {
        WindowAbsence.limit = .seconds(600) // on a busy Mac, opening the second window takes a while
        let h = try await Harness("# Text"), other = try await Harness("other")
        defer { h.close(); other.close() }
        select(h)
        WindowAbsence.limit = .milliseconds(300)
        weak let old = h.preview
        let pid = process(h)
        try #require(pid > 0)
        let start = ContinuousClock.now
        select(other)
        try await h.until("freed") { h.controller.isPreviewFreed }
        #expect(ContinuousClock.now - start >= WindowAbsence.limit)
        try await h.until("process ended", .seconds(10)) { kill(pid, 0) != 0 }
        #expect(old == nil)

        // Nothing starts another process while the window is away.
        h.type("More ")
        h.controller.applyTextSize()
        _ = await h.preview.countMatches(FindRules(query: "a", ignoresCase: true, match: .contains))
        h.pipeline.allowsRemoteImages = true
        try await Task.sleep(for: .milliseconds(300))
        #expect(process(h) == 0 && h.preview.alphaValue == 0)
        #expect(!other.controller.isPreviewFreed)

        try await bringBack(h)
        #expect(try await h.pageMatchesText())
        #expect(h.preview.alphaValue == 1 && h.pipeline.allowsRemoteImages)
    }

    @Test func aWindowInTheDockIsAwayToo() async throws {
        let h = try await Harness("# Text")
        defer { h.close() }
        window(h).miniaturize(nil)
        try await h.until("freed", .seconds(10)) { h.controller.isPreviewFreed }
        window(h).deminiaturize(nil)
        try await h.until("back", .seconds(10)) { !h.controller.isPreviewFreed }
        try await h.settle()
        #expect(try await h.pageMatchesText())
    }

    /// AppKit does not promise to tell of these, so this also tells when it stops.
    @Test func aTabThatGetsAWindowOfItsOwnOrIsLeftInFrontIsBack() async throws {
        let h = try await Harness("# Text")
        defer { h.close() }
        var other = try await putAway(h)
        window(h).moveTabToNewWindow(nil)
        #expect(window(h).tabGroup !== window(other).tabGroup)
        try await h.until("back in its own window") { !h.controller.isPreviewFreed }
        window(other).mergeAllWindows(nil)
        try #require(window(h).tabGroup === window(other).tabGroup)
        select(other)
        try await h.until("freed behind the other again") { h.controller.isPreviewFreed }
        other.close()
        try await h.until("back when the one in front closed") { !h.controller.isPreviewFreed }

        // And one that leaves its group before the limit stays as it is.
        WindowAbsence.limit = .seconds(600)
        other = try await Harness("other")
        defer { other.close() }
        let page = h.preview
        WindowAbsence.limit = .milliseconds(300)
        select(h)
        select(other)
        window(h).moveTabToNewWindow(nil)
        try await Task.sleep(for: .milliseconds(700))
        #expect(!h.controller.isPreviewFreed && h.preview === page)
    }

    @Test func aShortAbsenceChangesNothing() async throws {
        WindowAbsence.limit = .seconds(600)
        let h = try await Harness("# Text"), other = try await Harness("other")
        defer { h.close(); other.close() }
        select(h)
        WindowAbsence.limit = .milliseconds(1500)
        let page = h.preview
        _ = try await h.js("globalThis.isSamePage = true")
        for _ in 0..<6 { // longer than the limit in total
            select(other)
            try await Task.sleep(for: .milliseconds(300))
            select(h)
        }
        try await Task.sleep(for: .milliseconds(1600))
        #expect(h.preview === page && !h.controller.isPreviewFreed)
        #expect(try await h.js("return globalThis.isSamePage") as? Bool == true)
    }

    /// As behind a locked screen or another app, or when the app is hidden.
    @Test func aWindowThatOnlyCannotBeSeenIsNotAway() async throws {
        let h = try await Harness("# Text")
        defer { h.close() }
        window(h).orderOut(nil)
        try await Task.sleep(for: .milliseconds(700))
        #expect(!window(h).occlusionState.contains(.visible))
        #expect(!h.controller.isPreviewFreed)
    }

    /// Whichever pane was scrolled, and also if they do not scroll together. The top is never shown on the way.
    @Test(arguments: ["source", "preview", "preview alone", "preview layout"]) func comesBackAtTheSamePlace(leader: String) async throws {
        let h = try await Harness(Corpus.mixed(bytes: 200_000))
        defer { h.close() }
        if leader == "preview layout" {
            let item = NSMenuItem()
            item.tag = DocumentWindowController.Layout.preview.rawValue
            h.controller.changeLayout(item)
        }
        if leader == "preview alone" { h.controller.toggleSyncScrolling(nil) }
        if leader == "source" {
            h.editor.onUserInput()
            h.scrollEditor(to: 0.5)
            try await h.panesAgree()
        } else {
            h.preview.onUserInput()
            _ = await h.preview.scroll(to: BlockPosition(block: h.pipeline.shown.blocks.count / 2, fraction: 0), blockCount: h.pipeline.shown.blocks.count)
            try await h.until("scrolled") { h.controller.sync!.readingLine > 100 }
        }
        try await Task.sleep(for: .milliseconds(300))
        let line = try await previewLine(h), sourceLine = h.editor.syncLine
        #expect(line > 100 && (leader != "preview alone" || sourceLine < 10))

        let other = try await putAway(h)
        defer { other.close() }
        select(h)
        h.preview.keepRenderingWhenHidden()
        try await h.until("visible") { h.preview.alphaValue == 1 }
        #expect(abs(try await previewLine(h) - line) < 2.5)
        try await h.settle()
        try await Task.sleep(for: .milliseconds(400)) // heights are refined when idle
        #expect(abs(try await previewLine(h) - line) < 2.5)
        #expect(abs(h.editor.syncLine - sourceLine) < 1.5)
        #expect(try await h.pageMatchesText())
        #expect(h.controller.sync!.isEnabled == (leader != "preview alone"))
    }

    /// As a link to a heading in a document that is open in another tab does.
    @Test func aJumpOnTheWayBackWins() async throws {
        let h = try await Harness((0..<600).map { "Paragraph \($0)\n\n" }.joined())
        defer { h.close() }
        h.editor.onUserInput()
        h.scrollEditor(to: 0.2)
        try await h.panesAgree()
        let other = try await putAway(h)
        defer { other.close() }
        select(h)
        h.preview.keepRenderingWhenHidden()
        h.controller.jump(toLine: 900)
        try await h.settle()
        try await h.until("preview at the line") { abs(try await previewLine(h) - 900) < 2.5 }
        #expect(abs(h.editor.syncLine - 900) < 1.5)
    }

    @Test func showsWhatAnotherProgramWroteMeanwhile() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "a.md")
        try Data("# Old".utf8).write(to: file)
        let h = try await Harness(contentsOf: file)
        defer { h.close() }
        let other = try await putAway(h)
        defer { other.close() }
        try Data("# New\n\nand more".utf8).write(to: file)
        try await h.until("reloaded") { h.editor.text.hasPrefix("# New") }
        #expect(h.controller.isPreviewFreed && process(h) == 0)
        try await bringBack(h)
        #expect(try await h.pageMatchesText())
        #expect(try await h.js("return document.querySelector('h1').textContent") as? String == "New")
    }

    @Test func aFolderWindowGoesOnWithAnotherFile() async throws {
        let f = try await FolderHarness(["a.md": "# A", "b.md": "# B", "c.md": "# C", "d.md": "# D"])
        defer { f.close() }
        await f.show("a.md")
        f.controller.preview?.keepRenderingWhenHidden()
        try await f.settle()
        await f.show("b.md", inNewTab: true)
        try await f.until("freed") { f.controller.isPreviewFreed }
        await f.show("c.md")
        let preview = try #require(f.controller.preview), window = try #require(f.controller.window)
        #expect(f.shown == "c.md" && f.controller.isPreviewFreed && preview.alphaValue == 0)
        #expect(preview.value(forKey: "_webProcessIdentifier") as? pid_t ?? 0 == 0)

        window.tabGroup?.selectedWindow = window
        #expect(!f.controller.isPreviewFreed)
        preview.keepRenderingWhenHidden()
        try await f.settle()
        #expect(f.controller.preview === preview && preview.alphaValue == 1)
        #expect(try await preview.call("return document.querySelector('main').textContent.trim()") as? String == "C")

        // Links in the new preview open in the folder too.
        preview.onOpenDocument(f.url.appending(path: "d.md"), nil)
        try await f.until("a third tab of the folder") { WindowFolder.windows(of: f.folder.folder).count == 3 }
    }

    @Test func theEditorLayoutLoadsNothingUntilThePreviewIsShown() async throws {
        let h = try await Harness("# Text")
        defer { h.close() }
        let item = NSMenuItem()
        item.tag = DocumentWindowController.Layout.editor.rawValue
        h.controller.changeLayout(item)
        let other = try await putAway(h)
        defer { other.close() }
        select(h)
        try await Task.sleep(for: .milliseconds(200))
        #expect(process(h) == 0)
        item.tag = DocumentWindowController.Layout.split.rawValue
        h.controller.changeLayout(item)
        try await h.settle()
        #expect(try await h.pageMatchesText())
    }

    @Test func theFindBarAndTheFocusStay() async throws {
        let h = try await Harness("needle and needle")
        defer { h.close() }
        FindRules(query: "needle").share()
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        h.controller.previewPane.performFindPanelAction(item)
        let bar = try #require(h.controller.previewPane.findBar)
        try await h.until("counted") { bar.countLabel.stringValue.contains("2") }
        window(h).makeFirstResponder(h.preview)

        let other = try await putAway(h)
        defer { other.close() }
        #expect(bar.countLabel.stringValue.isEmpty)
        try await bringBack(h)
        #expect(window(h).firstResponder === h.preview)
        #expect(h.controller.previewPane.isFindBarVisible && h.preview.frame.maxY == bar.frame.minY)
        try await h.until("counted again") { bar.countLabel.stringValue.contains("2") }
        // The new page reports what is selected in it, as the old one did.
        _ = try await h.js("getSelection().selectAllChildren(document.querySelector('main'))")
        try await h.until("selection") { h.preview.hasSelection }
    }

    @Test func waitsForARenderThatIsDue() async throws {
        WindowAbsence.limit = .milliseconds(5)
        let h = try await Harness("Text")
        defer { h.close() }
        let other = try await Harness("other") // frees it
        defer { other.close() }
        try await bringBack(h)
        h.type("x")
        select(other)
        try await h.until("freed") { h.controller.isPreviewFreed }
        #expect(h.pipeline.confirmedGeneration == h.pipeline.generation)
    }

    @Test(arguments: ["export", "print"]) func waitsForAnExportOrPrint(job: String) async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let h = try await Harness(Corpus.mixed(bytes: 100_000)), other = try await Harness("other")
        defer { h.close(); other.close() }
        select(h)
        h.preview.keepRenderingWhenHidden()
        try await h.settle()
        WindowAbsence.limit = .milliseconds(5)
        var isDone = false
        let work = Task {
            defer { isDone = true }
            if job == "export" { try await h.document.exportHTML(to: folder.appending(path: "a.html")) } else { _ = try await h.document.pdf() }
        }
        try await h.until("started") { h.controller.isBusy() }
        select(other)
        var checks = 0
        while !isDone, h.controller.isBusy() {
            #expect(!h.controller.isPreviewFreed)
            if window(other).tabGroup?.selectedWindow === window(other) { checks += 1 } // printing brings its window back for the progress
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(checks > 3) // else this shows nothing
        try await work.value
        select(other)
        try await h.until("freed") { h.controller.isPreviewFreed }
    }
}
