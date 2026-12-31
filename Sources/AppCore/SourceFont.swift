import AppKit

/// The font of all the source, in every window: the system's monospaced one, or a family that the user picked.
/// `TextSize` has its size.
@MainActor enum SourceFont {
    private static let key = "sourceFont"

    /// Nil for the system's monospaced font.
    static var family: String? {
        get { SourceTextView.defaults.string(forKey: key) }
        set {
            guard newValue != family else { return }
            if let newValue { SourceTextView.defaults.set(newValue, forKey: key) } else { SourceTextView.defaults.removeObject(forKey: key) }
            SyntaxTheme.base = SyntaxTheme.attributes(size: TextSize.current)
            for window in NSApplication.shared.windows { (window.windowController as? DocumentWindowController)?.applyTextSize() }
        }
    }

    /// A font that has been removed since makes way for the usual one, and is back once it is installed again.
    static func font(ofSize size: Double) -> NSFont {
        family.flatMap { NSFontManager.shared.font(withFamily: $0, traits: [], weight: 5, size: size) } ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }
}

/// The menu for it in the Settings window. Finding out what is installed takes about a tenth of a second, so that waits
/// until the menu is opened.
@MainActor final class SourceFontSetting: NSObject, NSMenuDelegate {
    let menu = NSPopUpButton()
    private static let usual = "System Monospaced"

    override init() {
        super.init()
        menu.addItem(withTitle: Self.usual)
        if let family = SourceFont.family { add(family) }
        menu.selectItem(at: menu.numberOfItems - 1)
        menu.menu?.delegate = self
        menu.target = self
        menu.action = #selector(choose)
        menu.setAccessibilityLabel("Source font")
        menu.widthAnchor.constraint(lessThanOrEqualToConstant: 260).isActive = true
    }

    /// The families, those made for code first.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu.items.count <= 2 else { return }
        let manager = NSFontManager.shared, fixed = Set(manager.availableFontNames(with: .fixedPitchFontMask) ?? [])
        let families = manager.availableFontFamilies.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let isFixed = families.map { family in manager.availableMembers(ofFontFamily: family)?.contains { fixed.contains($0.first as? String ?? "") } == true }
        let current = SourceFont.family
        while menu.items.count > 1 { menu.removeItem(at: 1) }
        for (title, wanted) in [("Fixed Width", true), ("Other Fonts", false)] {
            menu.addItem(.sectionHeader(title: title))
            for (family, isFixed) in zip(families, isFixed) where isFixed == wanted { add(family) }
        }
        let index = current.map { self.menu.indexOfItem(withRepresentedObject: $0) } ?? 0
        if index < 0, let current { add(current) } // no longer installed
        self.menu.selectItem(at: index < 0 ? menu.items.count - 1 : index)
    }

    private func add(_ family: String) {
        let item = NSMenuItem(title: family, action: nil, keyEquivalent: "")
        item.representedObject = family
        menu.menu?.addItem(item)
    }

    @objc private func choose() { SourceFont.family = menu.selectedItem?.representedObject as? String }
}
