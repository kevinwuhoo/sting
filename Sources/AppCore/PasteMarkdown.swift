import AppKit
import MarkdownCore

extension Draft {
    /// Puts Markdown in place of the selection and continues the quote or list item around it.
    /// Nil where Markdown is not what the text is: in code, frontmatter, formulas, HTML and link addresses.
    func pasting(_ pasted: PastedMarkdown) -> TextChange? {
        guard selections.count == 1, let s = selections.first, [s.start.line, s.end.line].allSatisfy({ index.isProse($0) && !isInnerCode($0) }),
              !isInFormula(s.start) else { return nil }
        let html = blocks().html // which goes on until an empty line
        if html.contains(s.start.line) || (head(s.start.line).isBlank && html.contains(s.start.line - 1)) { return nil }
        let u = units(s.start.line), h = head(s.start.line), end = units(s.end.line)
        for span in InlineSpan.find(in: u, from: h.body) where span.all.lowerBound < s.start.offset && s.start.offset < span.all.upperBound {
            if span.kind == .code || (span.kind == .link || span.kind == .image) && span.close.contains(s.start.offset - 1) { return nil }
        }
        if tableLines(around: s.start.line) != nil, !pasted.isInline || pasted.text.utf16.contains(where: { $0 == 10 || $0 == 124 }) { return nil }

        var from = s.start.offset, first = pasted.first
        // Before the text of the line, only the marks in front of the caret go on.
        let isInText = from >= h.gapEnd, isAfterMarker = isInText && h.marker != nil
        var quote = String(decoding: u[..<min(from, h.quote)], as: UTF16.self)
        if quote.hasSuffix(">") { quote += " " }
        let outer = isInText ? quote + String(decoding: u[h.quote..<h.indent], as: UTF16.self) : quote
        var prefix = isAfterMarker ? quote + String(repeating: " ", count: h.contentColumn) : outer

        // A block needs an empty line between it and other text, but not a list next to a list. These are the line breaks for it.
        func isApart(_ edge: PastedMarkdown.Edge, _ line: LineHead) -> Bool { edge != .text && !line.isBlank && !(edge == .list && line.marker != nil) }
        let rest = end[s.end.offset...], isBeforeText = !rest.allSatisfy(\.isBlank)
        var before = 0, after = 0
        if !pasted.isInline {
            if !u[min(from, isInText ? h.body : from)..<from].allSatisfy(\.isBlank) {
                before = first == .text ? 0 : 2
            } else if isAfterMarker {
                if first == .list, !isBeforeText { (from, prefix) = (h.indent, outer) } // in place of the empty item
            } else if s.start.line > index.frontmatterLineCount, case let above = head(s.start.line - 1), isApart(first, above), above.depth == h.depth {
                before = 1
            }
            if isBeforeText {
                after = 2
            } else if s.end.line + 1 < index.count, isApart(pasted.last, head(s.end.line + 1)) {
                after = 1
            }
        }
        let bare = String(prefix.reversed().drop { $0 == " " }.reversed())
        func written(_ lines: [Substring]) -> String { lines.map { "\n" + ($0.isEmpty ? bare : prefix + $0) }.joined() }
        let lines = Array(repeating: "", count: before) + pasted.text.split(separator: "\n", omittingEmptySubsequences: false)
        let text = lines[0] + written(Array(lines.dropFirst())), tail = after == 2 ? "\n" + bare + "\n" + prefix : after == 1 ? "\n" + bare : ""
        let start = index.start(of: s.start.line) + from, range = NSRange(location: start, length: index.start(of: s.end.line) + s.end.offset - start)
        return TextChange(edits: [.init(range: range, text: text + tail)], selections: [NSRange(location: start + text.utf16.count, length: 0)])
    }

    /// Between dollar signs, on one line or several.
    private func isInFormula(_ p: Point) -> Bool {
        func isOpen(_ line: Int) -> Bool { index.isProse(line) && !head(line).isBlank }
        func isFence(_ line: Int) -> Bool { let u = units(line); return u[u.trimmed(head(line).body..<u.count)] == [36, 36] }
        var top = p.line, last = p.line
        while top > max(index.frontmatterLineCount, p.line - 200), isOpen(top - 1) { top -= 1 }
        while last + 1 < min(index.count, p.line + 200), isOpen(last + 1) { last += 1 }
        let marks = (top...last).filter(isFence)
        // Nothing in it yet
        if marks.count(where: { $0 < p.line }) % 2 == 1, marks.contains(where: { $0 > p.line }) { return true }
        let before = (top..<p.line).flatMap { units($0) + [10] } + units(p.line)[..<p.offset]
        guard before.contains(36) else { return false }
        let after = units(p.line)[p.offset...] + (p.line..<last).flatMap { [10] + units($0 + 1) }
        return MathSyntax.holds(String(decoding: before, as: UTF16.self), before: String(decoding: after, as: UTF16.self))
    }
}

extension SourceTextView {
    /// Pastes a web page or spreadsheet cells as Markdown. False when the clipboard should be pasted as plain text.
    /// Rectangular and multiple selections are left alone.
    func pasteMarkdown(from board: NSPasteboard) -> Bool {
        guard Preference.markdownPaste.isOn, selectedRanges.count == 1, isEditable, !hasMarkedText(), Self.ownCopy.map({ $0 != (board.name, board.changeCount) }) ?? true,
              let pasted = Self.markdown(from: board) else { return false }
        return edit { $0.pasting(pasted) }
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
    public override func writeSelection(to board: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        defer { Self.ownCopy = (board.name, board.changeCount) }
        return super.writeSelection(to: board, types: types)
    }
}
