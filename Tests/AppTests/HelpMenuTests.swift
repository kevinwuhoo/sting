import AppKit
import Testing
@testable import AppCore

@MainActor @Suite(.serialized) struct HelpMenuTests {
    @Test func helpOpensTheUserGuideWithoutAWindow() throws {
        let app = NSApplication.shared, delegate = AppDelegate()
        app.delegate = delegate
        defer { app.delegate = nil }
        var opened: [String] = []
        delegate.openInBrowser = { opened.append($0.absoluteString) }

        let main = MainMenu.make(recents: delegate)
        let help = try #require(app.helpMenu)
        #expect(main.items.last?.submenu === help)
        let index = help.indexOfItem(withTitle: "Sting Help")
        let item = try #require(help.item(at: index))
        #expect(item.keyEquivalent == "?" && item.keyEquivalentModifierMask == .command)

        #expect(app.windows.isEmpty)
        help.update()
        #expect(item.isEnabled)
        help.performActionForItem(at: index)
        #expect(opened == ["https://sting.kevinformatics.com"])
    }
}
