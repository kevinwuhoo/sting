import AppKit
import Testing
@testable import AppCore

@MainActor @Suite(.serialized) struct SettingsTests {
    init() { useOwnSettings() }

    @Test func eachCheckboxChangesItsOwnSetting() {
        let window = SettingsWindow()
        #expect(window.checkboxes.count == Preference.groups.flatMap(\.preferences).count)
        for (button, preference) in window.checkboxes {
            #expect(button.state == .on && preference.isOn)
            button.performClick(nil)
            #expect(!preference.isOn && window.checkboxes.filter { !$0.preference.isOn }.count == 1)
            button.performClick(nil)
            #expect(preference.isOn)
        }
    }

    @Test func everySettingHasItsOwnKeyAndIsUsed() {
        SourceTextView.completes = false
        #expect(!Preference.completion.isOn && Preference.formatBar.isOn && SourceTextView.showsBar)
        SourceTextView.completes = true
    }

    @Test func followsTheFormatMenu() {
        let window = SettingsWindow(), box = window.checkboxes[0]
        EditorView().textView.toggleCompletion(nil)
        window.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        #expect(box.button.state == .off)
        SourceTextView.completes = true
    }

    @Test func opensFromTheMenuWithoutADocument() throws {
        let app = NSApplication.shared, delegate = AppDelegate()
        app.delegate = delegate
        defer { app.delegate = nil; SettingsWindow.shared?.close() }
        let menu = try #require(MainMenu.make(recents: delegate).items.first?.submenu)
        let index = menu.indexOfItem(withTitle: "Settings…")
        #expect(menu.item(at: index)?.keyEquivalent == ",")
        menu.update()
        menu.performActionForItem(at: index)
        let window = try #require(SettingsWindow.shared)
        #expect(window.isVisible && window.frame.width > 200 && window.frame.height > 100)
        var opened: URL?
        delegate.openInBrowser = { opened = $0 }
        #expect(window.help.sendAction(window.help.action, to: window.help.target))
        #expect(opened?.path() == "/guides/settings/" && window.contentView?.bounds.contains(window.help.frame) == true)
        if let path = ProcessInfo.processInfo.environment["STING_SHOTS"], let view = window.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(filePath: path + "/settings.png"))
        }
    }
}
