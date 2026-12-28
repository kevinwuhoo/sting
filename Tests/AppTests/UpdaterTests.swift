import AppKit
import Testing
@testable import AppCore

@MainActor @Suite(.serialized) struct UpdaterTests {
    final class FakeUpdater: NSObject, SparkleUpdater {
        var automaticallyChecksForUpdates = true
        var canCheckForUpdates = true
    }

    final class FakeController: NSObject, SparkleController {
        let fake = FakeUpdater()
        var updater: any SparkleUpdater { fake }
        var checks = 0
        override init() {}
        init(startingUpdater: Bool, updaterDelegate: AnyObject?, userDriverDelegate: AnyObject?) {}
        func checkForUpdates(_ sender: Any?) { checks += 1 }
    }

    private func appMenu(_ updater: Updater?) throws -> NSMenu {
        try #require(MainMenu.make(recents: AppDelegate(), updater: updater).items.first?.submenu)
    }

    @Test func menuChecksAndRemembersTheChoice() throws {
        _ = NSApplication.shared
        let sparkle = FakeController()
        var loads = 0
        let updater = Updater { loads += 1; return sparkle }
        let menu = try appMenu(updater)
        #expect(loads == 0) // making the menu is part of launch
        let check = menu.indexOfItem(withTitle: "Check for Updates…"), automatic = menu.indexOfItem(withTitle: "Check for Updates Automatically")
        try #require(check > 0 && automatic > 0)

        menu.update()
        #expect(loads == 0 && menu.items[check].isEnabled && menu.items[automatic].isEnabled) // the system does this during launch too
        menu.performActionForItem(at: check)
        menu.update()
        #expect(menu.items[automatic].state == .on)
        menu.performActionForItem(at: automatic)
        #expect(sparkle.checks == 1 && !sparkle.fake.automaticallyChecksForUpdates)

        sparkle.fake.canCheckForUpdates = false // a check is running
        menu.update()
        #expect(!menu.items[check].isEnabled && menu.items[automatic].isEnabled && menu.items[automatic].state == .off)
        #expect(loads == 1)
    }

    @Test func menuItemsAreOffWhenSparkleIsMissing() throws {
        _ = NSApplication.shared
        let menu = try appMenu(Updater { nil })
        let check = menu.indexOfItem(withTitle: "Check for Updates…")
        menu.performActionForItem(at: check)
        menu.update()
        #expect(!menu.items[check].isEnabled && !menu.items[check + 1].isEnabled)
    }

    @Test func appsYouBuildYourselfDoNotUpdate() throws {
        #expect(Updater.shared == nil)
        #expect(try appMenu(nil).items.allSatisfy { !$0.title.contains("Update") })
    }
}
