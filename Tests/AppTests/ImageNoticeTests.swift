import AppKit
import Testing
@testable import AppCore

/// The addresses lead back to this Mac, where nothing answers.
@MainActor @Suite(.serialized) struct ImageNoticeTests {
    private static let image = "![](https://127.0.0.1:1/a.png)"

    private func notice(_ h: Harness) -> ImageNotice? { h.controller.previewPane.imageNotice }
    /// Not performClick, which would end the test process.
    private func click(_ button: NSButton) { button.sendAction(button.action, to: button.target) }

    @Test func offersOnlyImagesThatTheButtonWouldLoad() async throws {
        let h = try await Harness("""
            ![](http://127.0.0.1:1/a.png) ![](//127.0.0.1:1/b.png) ![](local.png) ![](data:image/png;base64,AAAA) `\(Self.image)`

            <https://127.0.0.1:1/a.png>
            """)
        defer { h.close() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(notice(h) == nil)
        h.type("\(Self.image)\n\n")
        try await h.until("notice") { notice(h) != nil }
    }

    @Test(arguments: ["<IMG src='https://127.0.0.1:1/a.png'>", "<img srcset='https://127.0.0.1:1/a.png 2x'>",
                      "<picture><source srcset='https://127.0.0.1:1/a.png'><img src='local.png'></picture>"])
    func noticesImagesInHTML(_ html: String) async throws {
        let h = try await Harness(html)
        defer { h.close() }
        try await h.until("notice") { notice(h) != nil }
    }

    @Test func loadingTurnsTheSettingOnAndEndsTheOffer() async throws {
        let h = try await Harness(Self.image)
        defer { h.close() }
        try await h.until("notice") { notice(h) != nil }
        click(try #require(notice(h)).loadButton)
        #expect(h.pipeline.allowsRemoteImages && notice(h) == nil)
        try await h.settle()
        #expect(h.preview.frame == h.controller.previewPane.bounds)
        h.controller.toggleRemoteImages(nil)
        try await h.settle()
        try await Task.sleep(for: .milliseconds(200))
        #expect(notice(h) == nil, "the user has just turned them off")
    }

    @Test func menuCommandEndsTheOfferToo() async throws {
        let h = try await Harness(Self.image)
        defer { h.close() }
        try await h.until("notice") { notice(h) != nil }
        h.controller.toggleRemoteImages(nil)
        #expect(notice(h) == nil)
    }

    @Test func staysAwayOnceClosed() async throws {
        let h = try await Harness(Self.image)
        defer { h.close() }
        try await h.until("notice") { notice(h) != nil }
        let button = try #require(notice(h)).closeButton
        h.controller.window!.makeFirstResponder(button)
        click(button)
        #expect(notice(h) == nil && !h.pipeline.allowsRemoteImages)
        #expect(h.controller.window!.firstResponder === h.preview)
        h.type("![](https://127.0.0.1:1/b.png)\n\n")
        h.pipeline.reload()
        try await h.settle()
        try await Task.sleep(for: .milliseconds(200))
        #expect(notice(h) == nil)
    }

    @Test func hasAStripOfItsOwn() async throws {
        let h = try await Harness(Self.image + "\n\nneedle")
        defer { h.close() }
        try await h.until("notice") { notice(h) != nil }
        let pane = h.controller.previewPane, window = h.controller.window!, strip = try #require(notice(h))
        func isStacked(_ step: String) {
            window.layoutIfNeeded()
            let bar = pane.isFindBarVisible ? pane.findBarView!.frame.height : 0
            #expect(strip.frame == NSRect(x: 0, y: pane.bounds.height - bar - 30, width: pane.bounds.width, height: 30), "\(step)")
            #expect(h.preview.frame == NSRect(x: 0, y: 0, width: pane.bounds.width, height: strip.frame.minY), "\(step)")
            #expect(strip.convert(strip.closeButton.bounds, from: strip.closeButton).maxX <= strip.bounds.width, "\(step)")
            #expect(strip.convert(strip.loadButton.bounds, from: strip.loadButton).midY == 15, "\(step)")
        }
        isStacked("alone")
        window.makeFirstResponder(h.preview)
        let find = NSMenuItem()
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        pane.performFindPanelAction(find)
        #expect(pane.isFindBarVisible)
        isStacked("with the find bar")
        let layout = NSMenuItem()
        for choice in [DocumentWindowController.Layout.editor, .preview, .split] {
            layout.tag = choice.rawValue
            h.controller.changeLayout(layout)
            if choice != .editor { isStacked("\(choice)") }
        }
        window.setContentSize(NSSize(width: 520, height: 400))
        isStacked("narrow")
        find.tag = NSTextFinder.Action.hideFindInterface.rawValue
        pane.performFindPanelAction(find)
        isStacked("find bar closed")
        if let path = ProcessInfo.processInfo.environment["NOTICE_PNG"] {
            let bitmap = pane.bitmapImageRepForCachingDisplay(in: pane.bounds)!
            pane.cacheDisplay(in: pane.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: path))
        }
    }
}
