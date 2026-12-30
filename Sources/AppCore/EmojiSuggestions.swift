import AppKit
import MarkdownCore
import SourceEditing

/// An emoji that a name being typed could stand for.
struct EmojiSuggestion: MenuRow {
    var name: String, emoji: String
    var title: String { name }
    var symbol: String { "" }
    var picture: String? { emoji }
    var hint: String { "" }
}

/// The list below a colon and the start of a name. It inserts the name, not the character: that is what GitHub's own
/// list does, and it stays readable in the file.
extension InsertMenuOverlay {
    /// Call after the user has typed a colon.
    func colonTyped() {
        guard !isOpen, Preference.emojiNames.isOn, textView.isEditable, !textView.hasMarkedText(), textView.draft?.opensEmojiName() == true else { return }
        colon = textView.selectedRange().location - 1
    }

    /// What has been typed after the colon. Nil when it can no longer be a name, or the caret is not at the end of it.
    var emojiQuery: String? {
        let caret = textView.selectedRange()
        guard let colon, let text = textView.textStorage?.mutableString, caret.length == 0, caret.location > colon, caret.location - colon <= 41,
              caret.location <= text.length, text.character(at: colon) == 58 else { return nil }
        let query = text.substring(with: NSRange(location: colon + 1, length: caret.location - colon - 1))
        func isName(_ c: UInt8) -> Bool { (97...122).contains(c | 32) || (48...57).contains(c) || c == 95 || c == 43 || c == 45 }
        guard query.utf8.allSatisfy(isName) else { return nil }
        if caret.location < text.length, let next = UInt8(exactly: text.character(at: caret.location)), isName(next) || next == 58 { return nil }
        return query
    }

    /// Call when the text has changed. Two characters are needed, so that Return after ":D" or ":p" stays an ordinary one.
    func updateEmoji() {
        guard let query = emojiQuery else { return close() }
        guard query.utf8.count > 1, !textView.hasMarkedText() else { return hide() }
        let found = EmojiNames.matching(query)
        guard !found.isEmpty else { return hide() }
        show(found.map { EmojiSuggestion(name: $0.name, emoji: $0.emoji) }, named: "Emoji", isNew: !isVisible)
    }

    func insert(_ suggestion: EmojiSuggestion) {
        guard let colon, let editor else { return }
        let start = colon - editor.index.start(of: editor.index.line(at: colon))
        close()
        textView.edit { $0.naming(emoji: suggestion.name, from: start) }
    }
}
