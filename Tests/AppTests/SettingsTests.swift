import AppKit
import Testing
@testable import AppCore

@MainActor @Suite(.serialized) struct SettingsTests {
    init() { useOwnSettings() }

    @Test func eachCheckboxChangesItsOwnSetting() {
        let window = SettingsWindow()
        #expect(window.checkboxes.count == Preference.groups.flatMap(\.preferences).count)
        for (button, preference) in window.checkboxes {
            let atFirst = preference.isOnAtFirst
            #expect(button.state == (atFirst ? .on : .off) && preference.isOn == atFirst)
            button.performClick(nil)
            #expect(preference.isOn != atFirst && window.checkboxes.filter { $0.preference.isOn != $0.preference.isOnAtFirst }.count == 1)
            button.performClick(nil)
            #expect(preference.isOn == atFirst)
        }
    }

    @Test func everySettingHasItsOwnKeyAndIsUsed() {
        SourceTextView.completes = false
        #expect(!Preference.completion.isOn && Preference.formatBar.isOn && SourceTextView.showsBar)
        SourceTextView.completes = true
    }

    @Test func turningOffHidesWhatIsOnScreen() async throws {
        let h = try await Harness("one\n\n"), view = h.editor.textView
        defer { h.close(); SourceTextView.showsBar = true; SourceTextView.showsInsertMenu = true }
        h.select(0, 3)
        view.selectionMade()
        try await h.until("the bar") { view.isBarVisible }
        SourceTextView.showsBar = false
        #expect(!view.isBarVisible)
        h.select(5)
        h.type("/")
        #expect(view.isInsertMenuVisible)
        SourceTextView.showsInsertMenu = false
        #expect(!view.isInsertMenuVisible)
        #expect(SettingsWindow().checkboxes.filter { $0.button.state == .off && $0.preference.isOnAtFirst }.count == 2)
    }

    @Test func theAppearanceChangesBothPanesAndIsRemembered() async throws {
        let h = try await Harness("Hello\n"), app = NSApplication.shared, settings = SettingsWindow()
        defer { h.close(); Appearance.current = .system }
        func choose(_ appearance: Appearance) {
            settings.appearanceMenu.selectItem(withTitle: appearance.title)
            settings.appearanceMenu.sendAction(settings.appearanceMenu.action, to: settings.appearanceMenu.target)
        }
        #expect(settings.appearanceMenu.titleOfSelectedItem == Appearance.system.title && app.appearance == nil)
        for (appearance, name) in [(Appearance.dark, NSAppearance.Name.darkAqua), (.light, .aqua)] {
            choose(appearance)
            try await h.until("the windows") { h.editor.textView.effectiveAppearance.name == name && settings.effectiveAppearance.name == name }
            try await h.until("the preview") { try await h.js("return matchMedia('(prefers-color-scheme: dark)').matches") as? Bool == (appearance == .dark) }
            app.appearance = nil
            Appearance.apply() // as at launch
            #expect(app.appearance?.name == name)
            #expect(SettingsWindow().appearanceMenu.titleOfSelectedItem == appearance.title)
        }
        choose(.system)
        #expect(app.appearance == nil)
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
        window.contentView?.layoutSubtreeIfNeeded()
        let text = window.contentView?.subviews.first { ($0 as? NSTextField)?.stringValue == SettingsWindow.helpText }
        #expect(text.map { window.contentView!.bounds.contains($0.frame) && $0.frame.maxX <= window.help.frame.minX } == true)
        if let path = ProcessInfo.processInfo.environment["STING_SHOTS"], let view = window.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(filePath: path + "/settings.png"))
        }
    }
}
