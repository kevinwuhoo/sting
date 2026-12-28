import Foundation
import SourceHighlighting

/// Something that the menu behind `/` can insert.
public struct Insertion: Sendable {
    public enum Kind: Equatable, Sendable { case format(Format), table, divider, image, details }
    public var kind: Kind, title: String, symbol: String, hint: String
    /// Other words that find it.
    var words: [String] = []
    /// Shown before anything is typed. The others only turn up in a search.
    var isCommon = true

    public static let all: [Insertion] = Format.headings.map { format in
        let n = format.headingLevel
        return Insertion(kind: .format(format), title: "Heading \(n)", symbol: "number", hint: String(repeating: "#", count: n), words: ["h\(n)", "title"], isCommon: n < 4)
    } + [
        .init(kind: .format(.bulleted), title: "Bulleted List", symbol: "list.bullet", hint: "-", words: ["ul", "unordered"]),
        .init(kind: .format(.numbered), title: "Numbered List", symbol: "list.number", hint: "1.", words: ["ol", "ordered"]),
        .init(kind: .format(.task), title: "Task List", symbol: "checklist", hint: "- [ ]", words: ["todo", "to-do", "checkbox"]),
        .init(kind: .table, title: "Table", symbol: "tablecells", hint: "| |", words: ["grid"]),
        .init(kind: .format(.codeBlock), title: "Code Block", symbol: "curlybraces", hint: "```", words: ["fence", "pre"]),
        .init(kind: .format(.quote), title: "Quote", symbol: "text.quote", hint: ">", words: ["blockquote"]),
    ] + Format.callouts.map { format, mark in
        .init(kind: .format(format), title: "\(mark.capitalized) Callout", symbol: "exclamationmark.bubble", hint: "[!\(mark)]", words: ["callout", "alert", "admonition"], isCommon: format == .note)
    } + [
        .init(kind: .divider, title: "Divider", symbol: "minus", hint: "---", words: ["hr", "rule", "line", "separator"]),
        .init(kind: .image, title: "Image", symbol: "photo", hint: "![]()", words: ["img", "picture", "photo"]),
        .init(kind: .details, title: "Collapsible Section", symbol: "chevron.down.square", hint: "<details>", words: ["details", "toggle", "fold", "summary"]),
    ]

    /// Those with a word that starts with the query. Titles that start with it come first.
    public static func matching(_ query: String, in items: [Insertion]) -> [Insertion] {
        let query = query.lowercased()
        guard !query.isEmpty else { return items.filter(\.isCommon) }
        let first = items.filter { $0.title.lowercased().hasPrefix(query) }
        return first + items.filter { item in
            let title = item.title.lowercased()
            return !title.hasPrefix(query) && (title.contains(" " + query) || item.words.contains { $0.hasPrefix(query) })
        }
    }
}

extension Draft {
    /// What can go in the place of the slash just before the caret. Empty unless the slash is the only text in its line,
    /// quote or list item: after other text it is far more often meant literally.
    public func insertions() -> [Insertion] {
        guard selections.count == 1, let s = selections.first, s.isCaret, index.isProse(s.start.line) else { return [] }
        let line = s.start.line, caret = s.start.offset, u = units(line)
        guard caret > 0, caret == u.count, u[caret - 1] == 47 else { return [] }
        let own = head(line)
        guard own.body == caret - 1, !isInnerCode(line), !blocks().html.contains(line) else { return [] }
        let item = own.marker == nil ? itemColumn(above: line, depth: own.depth, column: own.column) : own.column
        guard own.column < item + 4 else { return [] } // it would be code
        // GitHub knows no callouts inside quotes and lists.
        let canCallOut = own.depth == 0 && own.marker == nil && item == 0
        return Insertion.all.filter { insertion in canCallOut || !Format.callouts.contains { insertion.kind == .format($0.format) } }
    }

    /// Puts it in the place of the text from `start`, where the slash is, to the caret.
    public func inserting(_ kind: Insertion.Kind, from start: Int) -> TextChange? {
        guard selections.count == 1, let s = selections.first, s.isCaret, s.start.offset > start else { return nil }
        let line = s.start.line, own = head(line), u = units(line), next = line + 1
        let hasNext = next < index.count && !head(next).isBlank
        let quote = Units(u[..<own.quote]), emptyLine = Units(quote[..<(quote.lastIndex(of: 62).map { $0 + 1 } ?? 0)])

        // Empty lines keep it apart from a paragraph above, and text below from becoming part of it.
        var above = continuesParagraph(line, above: line - 1), below = false
        if line > 0, index.isProse(line - 1) {
            let h = head(line - 1), other = units(line - 1)
            let isQuote = own.marker == nil && (kind == .format(.quote) || Format.callouts.contains { kind == .format($0.format) })
            // A quote in a list item, which `head` does not count, or one that the new quote would become part of.
            if (h.body < other.count && other[h.body] == 62) || (isQuote && h.depth > own.depth) { above = true }
        }
        var draft = self
        if case .format(let format) = kind, Format.lists.contains(format) {
            if above, itemColumn(above: line, depth: own.depth, column: .max) > 0 { above = false } // the list goes on
            below = hasNext && continuesParagraph(next, above: line) && (own.marker == nil || head(next).column < own.contentColumn) // unless it is in the item
            draft.replace(line, start..<s.start.offset, with: [])
            draft.toggleList(format, canRemove: false, isApart: below)
        } else {
            let isUnderCallout = line > 0 && own.depth > 0 && callout(line - 1) != nil
            var lines = [""], row = 0, selected = 0..<0
            switch kind {
            case .format(.quote):
                (lines, selected, below) = (["> "], 2..<2, hasNext)
            case .format(.codeBlock):
                (lines, row) = (["```", "", "```"], 1)
            case .format(let format):
                if let mark = Format.callouts.first(where: { $0.format == format })?.mark {
                    (lines, row, selected, below) = (["> [!\(mark)]", "> "], 1, 2..<2, hasNext)
                } else {
                    let level = format.headingLevel
                    (lines, selected) = ([String(repeating: "#", count: level) + " "], level + 1..<level + 1)
                }
            case .table:
                (lines, selected, below) = (["| Column 1 | Column 2 |", "| -------- | -------- |", "|          |          |", "|          |          |"], 2..<10, hasNext)
                above = above || isUnderCallout
            case .divider:
                // Dashes would open frontmatter in the first line, close it below a first line of dashes, and be part of the rule after a dash.
                let first = units(0), mayBeFrontmatter = line == 0 || (index.frontmatterLineCount == 0 && first[first.trimmed(0..<first.count)].elementsEqual([45, 45, 45]))
                (lines, row, below) = ([(mayBeFrontmatter && own.marker == nil) || own.marker == .bullet(45) ? "***" : "---", ""], 1, hasNext)
                above = above || isUnderCallout
            case .image:
                (lines, selected, below) = (["![]()"], 4..<4, hasNext)
            case .details:
                (lines, row, selected, below) = (["<details>", "<summary>Title</summary>", "", "", "", "</details>"], 1, 9..<14, hasNext)
                above = above || isUnderCallout
            }

            // GFM shows blocks after a task box as text, so they take its place.
            let from = own.isTask && kind != .image ? own.gapEnd : start
            let prefix = quote + (own.marker == nil ? Units(u[own.quote..<own.indent]) : Units(repeating: 32, count: own.contentColumn))
            var new: Units = [], at = 0
            for (i, text) in lines.enumerated() {
                if i > 0 { new += [10] + (text.isEmpty && i != row ? emptyLine : prefix) }
                if i == row { at = from + new.count }
                new += Units(text)
            }
            draft.replace(line, from..<s.start.offset, with: new)
            draft.selections = [Selection(start: Point(line: line, offset: at + selected.lowerBound), end: Point(line: line, offset: at + selected.upperBound), isCaret: selected.isEmpty)]
        }

        let after = draft.selections, end = draft.units(line).count
        if below { draft.replace(line, end..<end, with: [10] + (head(next).depth >= own.depth ? emptyLine : [])) }
        draft.selections = after
        if above { draft.replace(line, 0..<0, with: emptyLine + [10]) }
        return draft.change()
    }
}
