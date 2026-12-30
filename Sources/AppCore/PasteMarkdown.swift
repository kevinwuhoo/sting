import AppKit
import MarkdownCore
import SourceEditing

extension SourceTextView {
    /// Pastes a web page or spreadsheet cells as Markdown. False when the clipboard should be pasted as plain text.
    /// Rectangular and multiple selections are left alone.
    func pasteMarkdown(from board: NSPasteboard) -> Bool {
        guard Preference.markdownPaste.isOn, selectedRanges.count == 1, isEditable, !hasMarkedText(), Self.ownCopy.map({ $0 != (board.name, board.changeCount) }) ?? true,
              let pasted = Self.markdown(from: board) else { return false }
        return edit { $0.pasting(pasted) }
    }

    /// Plain text of several lines would end the table it is pasted into.
    func pasteInCell(from board: NSPasteboard) -> Bool {
        guard Preference.markdownPaste.isOn, selectedRanges.count == 1, let text = board.string(forType: .string) else { return false }
        return edit { $0.pastingInCell(text) }
    }

    private static func markdown(from board: NSPasteboard) -> PastedMarkdown? {
        let types = board.types ?? []
        guard !types.contains(.multipleTextSelection) else { return nil }
        if types.contains(.html) {
            // An address on its own is wanted as it is.
            if let text = board.string(forType: .string), LinkAddress(pasted: text) != nil { return nil }
            guard let data = board.data(forType: .html), let html = String(data: data, encoding: data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) ? .utf16 : .utf8) else { return nil }
            return PastedMarkdown(html: html)
        }
        return board.string(forType: .string).flatMap(PastedMarkdown.init(tabSeparated:))
    }

    /// What was copied here is Markdown already, even if there are tabs in it.
    private static var ownCopy: (NSPasteboard.Name, Int)?
    static func noteOwnCopy(on board: NSPasteboard) { ownCopy = (board.name, board.changeCount) }
    public override func writeSelection(to board: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        defer { Self.noteOwnCopy(on: board) }
        return super.writeSelection(to: board, types: types)
    }
}
