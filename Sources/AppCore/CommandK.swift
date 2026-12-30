import AppKit
import SourceEditing

/// Command-K in a folder window, as in Notion: a link for selected text, and otherwise Quick Open. Everywhere else the
/// key belongs to Format > Link alone.
extension DocumentWindowController {
    var commandKOpensFiles: Bool {
        guard openFolder != nil else { return false }
        guard window?.firstResponder === editor.textView else { return true }
        return !editor.isComposing && editor.textView.selectedRanges.allSatisfy { $0.rangeValue.length == 0 }
    }
}

extension NSEvent {
    /// By what the key types with Command, as menus do, whatever the keyboard layout.
    var isCommandK: Bool {
        type == .keyDown && modifierFlags.intersection([.command, .shift, .option, .control]) == .command && characters?.lowercased() == "k"
    }
}

/// A window hears of a shortcut before the menus do.
final class DocumentWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.isCommandK, (windowController as? DocumentWindowController)?.commandKOpensFiles == true else { return super.performKeyEquivalent(with: event) }
        QuickOpen.toggle(over: self)
        return true
    }
}

/// While the Format menu is open, Link shows Command-K only if the key would make a link. Only then, because the menus
/// look for a shortcut before they ask whether its command is available.
@MainActor final class LinkShortcut: NSObject, NSMenuDelegate {
    static let shared = LinkShortcut()

    private func link(in menu: NSMenu) -> NSMenuItem? { menu.items.first { $0.action == #selector(SourceTextView.applyFormat(_:)) && $0.tag == Format.link.rawValue } }

    func menuWillOpen(_ menu: NSMenu) { update(menu, for: NSApp.mainWindow) }
    func menuDidClose(_ menu: NSMenu) { link(in: menu)?.keyEquivalent = "k" }

    func update(_ menu: NSMenu, for window: NSWindow?) {
        link(in: menu)?.keyEquivalent = (window?.windowController as? DocumentWindowController)?.commandKOpensFiles == true ? "" : "k"
    }
}
