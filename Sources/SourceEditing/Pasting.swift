import Foundation
import MarkdownCore
import SourceHighlighting

extension Draft {
    /// Puts Markdown in place of the selection and continues the quote or list item around it.
    /// Nil where Markdown is not what the text is: in code, frontmatter, formulas, HTML and link addresses.
    public func pasting(_ pasted: PastedMarkdown) -> TextChange? {
        guard selections.count == 1, let s = selections.first, takesMarkdown(s) else { return nil }
        let u = units(s.start.line), h = head(s.start.line), end = units(s.end.line)
        if isInCell { return replacing(with: pasted.cell) }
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

    private func takesMarkdown(_ s: Selection) -> Bool {
        guard [s.start.line, s.end.line].allSatisfy({ index.isProse($0) && !isInnerCode($0) }), !isInFormula(s.start) else { return false }
        let html = blocks().html // which goes on until an empty line
        if html.contains(s.start.line) || (head(s.start.line).isBlank && html.contains(s.start.line - 1)) { return false }
        return !InlineSpan.find(in: units(s.start.line), from: head(s.start.line).body).contains { span in
            span.all.lowerBound < s.start.offset && s.start.offset < span.all.upperBound
                && (span.kind == .code || (span.kind == .link || span.kind == .image) && span.close.contains(s.start.offset - 1))
        }
    }

    /// References to images, side by side in one line so that they fit into a list item or a table cell.
    /// Selected text becomes the description of a single image. Nil where Markdown is not what the text is, as for `pasting`.
    public func placing(_ images: [(address: String, description: String)]) -> TextChange? {
        guard selections.count == 1, var s = selections.first else { return nil }
        let line = s.start.line, u = units(line), h = head(line)
        var gap = ""
        if s.end.line == line, let image = InlineSpan.find(in: u, from: h.body).first(where: { $0.kind == .image && $0.all.lowerBound < s.start.offset && s.end.offset < $0.all.upperBound }) {
            // The caret is still in the image that was added before this one.
            s.start.offset = image.all.upperBound
            (s.end, s.isCaret, gap) = (s.start, true, " ")
        }
        var draft = self
        draft.selections = [s]
        guard draft.takesMarkdown(s), index.isProse(s.end.line) else { return nil }

        let table = tableLines(around: line)
        if let table {
            // The nearest cell takes what is dropped at the edge of a row. The line of dashes has none.
            let cells = cells(line, trimmed: false)
            guard line != table.lowerBound + 1, let first = cells.first, let last = cells.last else { return nil }
            if s.isCaret { s.start.offset = min(max(s.start.offset, first.lowerBound), last.upperBound); s.end = s.start }
            draft.selections = [s]
            guard draft.isInCell else { return nil }
        } else {
            let column = h.marker == nil ? itemColumn(above: line, depth: h.depth, column: h.column) : h.column
            guard h.column < column + 4 || continuesParagraph(line, above: line - 1) else { return nil } // it would be code
            // Behind the marks that a line starts with
            var body = h.body
            if let hashes = String(decoding: u[body...], as: UTF16.self).prefixMatch(of: /#{1,6}(?:[ \t]+|$)/) { body += hashes.output.utf16.count }
            s.start.offset = max(s.start.offset, body)
            if s.end.line == line { s.end.offset = max(s.end.offset, body) }
            if s.start.offset == body, body > h.quote, !u[body - 1].isBlank { gap = " " } // "-" and "[ ]" need one
        }

        var text = gap, selected: NSRange?
        if images.count == 1, s.start.line == s.end.line, s.end.offset > s.start.offset {
            let range = s.start.offset..<s.end.offset, content = String(decoding: u[range], as: UTF16.self)
            text += "![\(Self.isBalanced(u[range]) ? content : PastedMarkdown.description(content, inCell: table != nil))](\(images[0].address))"
        } else {
            for (i, image) in images.enumerated() {
                let description = PastedMarkdown.description(image.description, inCell: table != nil)
                text += i > 0 ? " ![" : "!["
                if images.count == 1 { selected = NSRange(location: text.utf16.count, length: description.utf16.count) }
                text += "\(description)](\(image.address))"
            }
        }
        let start = index.start(of: line) + s.start.offset, range = NSRange(location: start, length: index.start(of: s.end.line) + s.end.offset - start)
        return TextChange(edits: [.init(range: range, text: text)],
                          selections: [selected.map { NSRange(location: start + $0.location, length: $0.length) } ?? NSRange(location: start + text.utf16.count, length: 0)])
    }

    /// Whether the text can stand in brackets as it is.
    private static func isBalanced(_ u: ArraySlice<UInt16>) -> Bool {
        var depth = 0, isEscaped = false
        for c in u {
            if isEscaped { isEscaped = false; continue }
            if c == 92 { isEscaped = true } else if c == 91 { depth += 1 } else if c == 93 { depth -= 1 }
            if depth < 0 { return false }
        }
        return depth == 0 && !isEscaped
    }

    /// Text of several lines in a table cell, where a new line would end the table. Nil anywhere else, and for whole rows.
    public func pastingInCell(_ text: String) -> TextChange? {
        guard text.contains(where: \.isNewline), isInCell else { return nil }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if lines.isEmpty || lines.allSatisfy({ $0.hasPrefix("|") }) { return nil }
        return replacing(with: lines.joined(separator: "<br>").replacing(/\\.|\|/) { $0.output == "|" ? "\\|" : $0.output })
    }

    private func replacing(with text: String) -> TextChange {
        let s = selections[0], start = index.start(of: s.start.line) + s.start.offset
        return TextChange(edits: [.init(range: NSRange(location: start, length: index.start(of: s.end.line) + s.end.offset - start), text: text)], selections: [NSRange(location: start + text.utf16.count, length: 0)])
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
