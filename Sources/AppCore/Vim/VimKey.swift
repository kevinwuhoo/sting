import AppKit
import Carbon.HIToolbox

/// Vim's names for keys: `x`, `<Esc>`, `<C-w>`, `<S-Left>`. By the character typed, not by where the key is, so that they
/// follow the keyboard's layout.
enum VimKey {
    private static let named: [Int: String] = [
        NSUpArrowFunctionKey: "Up", NSDownArrowFunctionKey: "Down", NSLeftArrowFunctionKey: "Left", NSRightArrowFunctionKey: "Right",
        NSHomeFunctionKey: "Home", NSEndFunctionKey: "End", NSPageUpFunctionKey: "PageUp", NSPageDownFunctionKey: "PageDown",
        NSInsertFunctionKey: "Ins", NSHelpFunctionKey: "Ins", NSDeleteFunctionKey: "Del",
        0x1b: "Esc", 0x0d: "CR", 0x03: "CR", 0x0a: "CR", 0x7f: "BS", 0x08: "BS", 0x09: "Tab", 0x19: "Tab", 0x20: "Space",
    ]

    /// Nil for a key that stands for nothing.
    static func name(of event: NSEvent) -> String? {
        let flags = event.modifierFlags, isControl = flags.contains(.control)
        // With Control the system makes a control character of the letter.
        var typed = (isControl ? event.charactersIgnoringModifiers : event.characters) ?? ""
        // A dead key waits for the next one. Here nothing is composed, so it is its own accent, as in `'a` or `^`.
        if typed.isEmpty { typed = character(of: event) ?? "" }
        if isControl, let c = typed.unicodeScalars.first, c.value > 127, c.value < 0xF700 { typed = character(of: event, isLatin: true) ?? typed }
        guard let first = typed.unicodeScalars.first else { return nil }
        let name = named[Int(first.value)]
        if name == nil, (0xF700...0xF8FF).contains(first.value) { return functionKey(Int(first.value)) }
        if name == nil, !isControl { return typed }
        if name == "Space", !isControl, !flags.contains(.shift) { return "<Space>" }
        var modifiers = isControl ? "C-" : ""
        if flags.contains(.option), name != nil, name != "Space" { modifiers += "A-" }
        if flags.contains(.shift), name != nil { modifiers += "S-" }
        return "<" + modifiers + (name ?? typed) + ">"
    }

    private static func functionKey(_ value: Int) -> String? {
        (NSF1FunctionKey...NSF35FunctionKey).contains(value) ? "<F\(value - NSF1FunctionKey + 1)>" : nil
    }

    /// What a key types by itself. `isLatin` asks the layout that shortcuts go by when the one in use has no Latin letters.
    private static func character(of event: NSEvent, isLatin: Bool = false) -> String? {
        let source = isLatin ? TISCopyCurrentASCIICapableKeyboardLayoutInputSource() : TISCopyCurrentKeyboardLayoutInputSource()
        guard let source = source?.takeRetainedValue(), let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        let flags = event.modifierFlags
        var modifiers = 0
        if flags.contains(.shift) { modifiers |= shiftKey }
        if flags.contains(.option), !isLatin { modifiers |= optionKey }
        var state: UInt32 = 0, count = 0, units = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes {
            UCKeyTranslate($0.bindMemory(to: UCKeyboardLayout.self).baseAddress!, event.keyCode, UInt16(kUCKeyActionDown), UInt32(modifiers >> 8 & 0xff),
                           UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &state, units.count, &count, &units)
        }
        return status == noErr && count > 0 ? String(utf16CodeUnits: units, count: count) : nil
    }
}
