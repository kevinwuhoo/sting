import AppKit

/// Says that the document is locked, over the pane where the user has just tried to change it. It goes away by itself.
final class LockNotice: FloatingBar {
    static let message = "This document is locked."
    let unlockButton = NSButton(title: "Unlock", target: nil, action: nil)
    /// The pane it is over.
    private(set) weak var pane: NSView?
    private let onUnlock: () -> Void

    init(over pane: NSView, onUnlock: @escaping () -> Void) {
        self.pane = pane
        self.onUnlock = onUnlock
        super.init(label: Self.message)

        let icon = NSImageView(image: NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)!)
        icon.contentTintColor = .secondaryLabelColor
        let label = NSTextField(labelWithString: Self.message)
        unlockButton.toolTip = "Allow changes (⌃⌘L)"
        unlockButton.refusesFirstResponder = true // the keyboard stays in the text
        unlockButton.target = self
        unlockButton.action = #selector(unlock)

        let row = NSStackView(views: [icon, label, unlockButton])
        row.edgeInsets = NSEdgeInsets(top: 11, left: 16, bottom: 11, right: 12)
        addSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    /// At the bottom of its pane, and all of it in the window when the pane is narrower than the notice.
    func place(in window: NSView) {
        guard let pane else { return }
        translatesAutoresizingMaskIntoConstraints = false
        window.addSubview(self)
        let centered = centerXAnchor.constraint(equalTo: pane.centerXAnchor)
        centered.priority = .defaultLow
        NSLayoutConstraint.activate([
            centered, bottomAnchor.constraint(equalTo: pane.bottomAnchor, constant: -24),
            leadingAnchor.constraint(greaterThanOrEqualTo: window.leadingAnchor, constant: 8),
            trailingAnchor.constraint(lessThanOrEqualTo: window.trailingAnchor, constant: -8),
        ])
    }

    @objc private func unlock() { onUnlock() }
}

/// Hears of keys that would change the text. It is among the overlays only while the document is locked, so typing in
/// any other document does nothing for it.
final class LockOverlay: SourceOverlay {
    weak var notice: LockNotice?

    /// Keys that write something. Those that stand for a command, such as Return, come as the command.
    override func handles(key event: NSEvent) -> Bool {
        if let vim = textView.vim, !vim.mode.typesText { return false } // its keys are commands, and it says which of them are refused
        guard event.modifierFlags.isDisjoint(with: [.command, .control]), let first = event.charactersIgnoringModifiers?.unicodeScalars.first,
              first.value >= 0x20, first.value != 0x7F, !(0xF700...0xF8FF).contains(first.value) else { return false } // arrows and the like are in that range
        editor?.refuseEdit()
        return true
    }

    /// Tab too, which would otherwise leave the text.
    override func handles(_ command: Selector) -> Bool {
        let name = NSStringFromSelector(command)
        guard ["insert", "delete", "transpose", "yank", "uppercase", "lowercase", "capitalize"].contains(where: name.hasPrefix) else { return false }
        editor?.refuseEdit()
        return true
    }

    /// The text view shows its own pointer even below the notice.
    override func pointerMoved(to point: NSPoint) {
        if let notice, let room = notice.superview, notice.frame.contains(room.convert(point, from: textView)) { NSCursor.arrow.set() }
    }
}

/// AppKit asks the menus first about a key with Command or Control, and a dimmed item keeps its shortcut without telling
/// anyone. So this asks the window whether the shortcut would change locked text. Letters never come here.
final class MenuBar: NSMenu {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        nonisolated(unsafe) let key = event
        let isRefused = MainActor.assumeIsolated { (key.window?.windowController as? DocumentWindowController)?.lockedShortcuts?.refuse(key) == true }
        return isRefused || super.performKeyEquivalent(with: event)
    }
}

/// The shortcuts of commands that would change the text. A window has them only while its document is locked.
@MainActor final class LockedShortcuts: NSObject {
    private static let commands: Set<Selector> = [
        Selector(("undo:")), Selector(("redo:")), #selector(NSText.cut(_:)), #selector(NSText.paste(_:)), #selector(NSTextView.pasteAsPlainText(_:)),
        #selector(SourceTextView.moveLineUp(_:)), #selector(SourceTextView.moveLineDown(_:)),
        #selector(SourceTextView.applyFormat(_:)), #selector(SourceTextView.applyTableCommand(_:)),
    ]
    private unowned let editor: EditorView
    /// Copies of the items, so that AppKit finds the one for a key as it does in the real menus.
    private lazy var items: NSMenu = {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let main = NSApp.mainMenu { add(from: main, to: menu) }
        return menu
    }()

    private func add(from other: NSMenu, to menu: NSMenu) {
        for item in other.items {
            if let submenu = item.submenu { add(from: submenu, to: menu); continue }
            let replaces = item.action == #selector(NSTextView.performFindPanelAction(_:)) && item.tag == NSTextFinder.Action.showReplaceInterface.rawValue
            guard !item.keyEquivalent.isEmpty, let action = item.action, replaces || Self.commands.contains(action) else { continue }
            let copy = item.copy() as! NSMenuItem
            copy.target = self
            copy.action = #selector(chosen)
            copy.isEnabled = true
            menu.addItem(copy)
        }
    }

    init(for editor: EditorView) {
        self.editor = editor
        super.init()
    }

    /// Whether it was one of them. Not while the keyboard is elsewhere, such as in a field of the find bar, which can be pasted into.
    func refuse(_ event: NSEvent) -> Bool {
        editor.window?.firstResponder === editor.textView && items.performKeyEquivalent(with: event)
    }

    @objc private func chosen() { editor.refuseEdit() }
}

extension SourceTextView {
    /// A view that is not editable takes no drops, and so would not hear of them.
    public override func updateDragTypeRegistration() {
        super.updateDragTypeRegistration()
        if !isEditable { registerForDraggedTypes(acceptableDragTypes) }
    }

    public override func draggingEntered(_ info: any NSDraggingInfo) -> NSDragOperation {
        guard !isEditable else { return super.draggingEntered(info) }
        // Text dragged out of here starts here too.
        if info.draggingSource as? NSView !== self { (delegate as? EditorView)?.refuseEdit() }
        return []
    }

    public override func draggingUpdated(_ info: any NSDraggingInfo) -> NSDragOperation {
        isEditable ? super.draggingUpdated(info) : []
    }
}
