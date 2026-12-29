import AppKit
@testable import AppCore

/// A source pane with Vim keys on, in a window that nobody sees, and keys for it by Vim's names.
@MainActor final class VimTyper {
    let editor = EditorView(), window: NSWindow, undo = UndoManager()
    var view: SourceTextView { editor.textView }
    var pane: VimPane { view.vim! }
    var text: String { editor.text }
    var caret: Int { view.selectedRange().location }
    var mode: VimMode { pane.mode }
    /// Keys that the text view got to do by itself.
    private(set) var native = 0
    /// Tells the engine of every key at once, as the app does not.
    var tellsAtOnce = false

    init(_ text: String, engine: VimEngine? = nil, at caret: Int = 0) {
        _ = NSApplication.shared
        useOwnSettings()
        if !Preference.vimKeys.isOn { Preference.vimKeys.isOn = true }
        if VimPane.pasteboard === NSPasteboard.general { VimPane.pasteboard = .withUniqueName() } // never the user's own
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        view.applyVimKeys()
        window.contentView = editor
        editor.documentUndoManager = undo
        editor.load(text)
        window.makeFirstResponder(view)
        pane.ownEngine = engine
        view.setSelectedRange(NSRange(location: caret, length: 0))
    }

    func close() {
        pane.stop()
        window.close()
    }

    /// `d`, `<Esc>`, `<C-w>` and so on, each as an event of its own, up to `<lt>` for a `<`.
    @discardableResult func keys(_ keys: String) -> Self {
        for name in Self.split(keys) {
            key(name)
            endEvent()
        }
        return self
    }

    /// The end of an event closes the undo manager's group.
    func endEvent() {
        for _ in 0..<100 where undo.groupingLevel > 0 { RunLoop.main.run(mode: .default, before: Date()) }
    }

    static func split(_ keys: String) -> [String] {
        var names: [String] = [], rest = Substring(keys)
        while let first = rest.first {
            if let match = rest.prefixMatch(of: /<[A-Za-z0-9\-\[\]\^]+>/) {
                names.append(match.output == "<lt>" ? "<" : String(match.output))
                rest = rest[match.range.upperBound...]
            } else {
                names.append(String(first))
                rest = rest.dropFirst()
            }
        }
        return names
    }

    func key(_ name: String) {
        if Self.send(name, to: view) { return }
        native += 1
        if tellsAtOnce { pane.tellNotes() }
    }

    /// Whether Vim took the key.
    @discardableResult static func send(_ name: String, to view: SourceTextView) -> Bool {
        let event = Self.event(name)
        if case .prompt? = view.vim?.line {
            let field = view.vim!.bar!.field.currentEditor() as! NSTextView
            if event.modifierFlags.contains(.control) { field.keyDown(with: event) } else { act(event, in: field) }
            return true
        }
        for overlay in view.overlays { overlay.userWillAct() }
        for overlay in view.overlays.reversed() where overlay.handles(key: event) { return true }
        act(event, in: view)
        return false
    }

    /// What the system's key bindings make of an event.
    private static func act(_ event: NSEvent, in view: NSTextView) {
        let shift = event.modifierFlags.contains(.shift)
        let command: Selector? = switch Int(event.characters!.unicodeScalars.first!.value) {
        case 0x0d: #selector(NSResponder.insertNewline(_:))
        case 0x1b: #selector(NSResponder.cancelOperation(_:))
        case 0x7f: #selector(NSResponder.deleteBackward(_:))
        case 0x09: shift ? #selector(NSResponder.insertBacktab(_:)) : #selector(NSResponder.insertTab(_:))
        case NSDeleteFunctionKey: #selector(NSResponder.deleteForward(_:))
        case NSLeftArrowFunctionKey: #selector(NSResponder.moveLeft(_:))
        case NSRightArrowFunctionKey: #selector(NSResponder.moveRight(_:))
        case NSUpArrowFunctionKey: #selector(NSResponder.moveUp(_:))
        case NSDownArrowFunctionKey: #selector(NSResponder.moveDown(_:))
        case NSHomeFunctionKey: #selector(NSResponder.moveToBeginningOfLine(_:))
        case NSEndFunctionKey: #selector(NSResponder.moveToEndOfLine(_:))
        case let c where c < 0x20 || (0xF700...0xF8FF).contains(c): Selector(("noop:"))
        default: nil
        }
        if let command {
            if command != Selector(("noop:")) { view.doCommand(by: command) }
        } else {
            view.insertText(event.characters!, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
    }

    private static let characters: [String: Int] = [
        "Esc": 0x1b, "CR": 0x0d, "BS": 0x7f, "Tab": 9, "Space": 32, "Del": NSDeleteFunctionKey, "Ins": NSInsertFunctionKey, "Left": NSLeftArrowFunctionKey,
        "Right": NSRightArrowFunctionKey, "Up": NSUpArrowFunctionKey, "Down": NSDownArrowFunctionKey, "Home": NSHomeFunctionKey, "End": NSEndFunctionKey,
        "PageUp": NSPageUpFunctionKey, "PageDown": NSPageDownFunctionKey,
    ]

    static func event(_ name: String) -> NSEvent {
        var flags: NSEvent.ModifierFlags = [], typed = name
        if name.count > 1, name.first == "<", name.last == ">" {
            var inner = name.dropFirst().dropLast()
            while inner.count > 2, inner.dropFirst().first == "-", let flag = ["C": NSEvent.ModifierFlags.control, "S": .shift, "A": .option, "M": .command][String(inner.first!)] {
                flags.insert(flag)
                inner = inner.dropFirst(2)
            }
            typed = characters[String(inner)].map { String(UnicodeScalar($0)!) } ?? String(inner)
        }
        let c = typed.unicodeScalars.first!
        if c.properties.isUppercase { flags.insert(.shift) }
        let isLetter = c.value >= 64 && c.value < 128
        let produced = flags.contains(.control) && isLetter ? String(UnicodeScalar(c.value & 0x1f)!) : typed
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                characters: produced, charactersIgnoringModifiers: typed, isARepeat: false, keyCode: c.value == 0x1b ? 53 : 0)!
    }
}
