import SourceHighlighting

extension Draft {
    /// Whether the colon just before the caret can open an emoji name. Not after a word, as in "Note:", "10:30" and
    /// "https:", nor in code, frontmatter, HTML or the address of a link.
    public func opensEmojiName() -> Bool {
        guard selections.count == 1, let s = selections.first, s.isCaret, index.isProse(s.start.line) else { return false }
        let line = s.start.line, caret = s.start.offset, u = units(line)
        guard caret > 0, u[caret - 1] == 58, caret == 1 || !(u[caret - 2].isWord || u[caret - 2] == 58), addressAtCaret() == nil else { return false }
        let own = head(line), blocks = blocks()
        guard !isInnerCode(line), !blocks.html.contains(line),
              span(at: Point(line: line, offset: caret - 1), blocks, where: { $0 == .code }) == nil else { return false }
        let item = own.marker == nil ? itemColumn(above: line, depth: own.depth, column: own.column) : own.column
        return own.column < item + 4 || continuesParagraph(line, above: line - 1) // or it is indented code
    }

    /// Puts the name in the place of the text from `start`, where its first colon is, to the caret.
    public func naming(emoji name: String, from start: Int) -> TextChange? {
        guard selections.count == 1, let s = selections.first, s.isCaret, s.start.offset > start else { return nil }
        let new = Units(":\(name):"), caret = Point(line: s.start.line, offset: start + new.count)
        var draft = self
        draft.replace(s.start.line, start..<s.start.offset, with: new)
        draft.selections = [Selection(start: caret, end: caret, isCaret: true)]
        return draft.change(movesCaret: true)
    }
}
