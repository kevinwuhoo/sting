import Foundation
import SourceHighlighting

// Return, Tab and Shift-Tab in lists and quotes.

extension Draft {
    /// Return. Continues a list or quote, or ends it when the item is empty.
    public func newline() -> TextChange? {
        guard selections.count == 1, let s = selections.first, index.isProse(s.start.line), index.isProse(s.end.line) else { return nil }
        let line = s.start.line, u = units(line), head = head(line)
        let empty = s.isCaret ? emptyPairs(line, s.start.offset) : 0 // or they would lead the next line
        let continues = head.marker == nil ? head.depth > 0 && s.start.offset >= head.quote : head.gapEnd > head.markerEnd && s.start.offset >= head.body
        guard continues || empty > 0, !isInnerCode(line) else { return nil }

        if s.isCaret, u[head.body...].allSatisfy(\.isBlank) {
            var draft = self
            if head.marker != nil, draft.outdent(line) { return draft.change() }
            let kept = head.marker != nil ? Units(u[..<head.quote]) : Units(u[..<u[..<head.quote].lastIndex(of: 62)!])
            // Without an empty line, GFM would take the next text as part of the item above.
            let ends = line > 0 && !self.head(line - 1).isBlank
            draft.replace(line, 0..<u.count, with: ends ? kept[kept.trimmed(0..<kept.count)] + [10] + kept : kept)
            draft.selections[0].start.offset = draft.units(line).count
            return draft.change()
        }

        var prefix = continues ? Units(u[..<head.quote]) : [], start = s.start.offset, end = s.end.offset + empty
        if continues, let marker = head.marker {
            prefix += u[head.quote..<head.indent] + marker.next.units + u[head.markerEnd..<head.gapEnd]
            if head.isTask { prefix += Units("[ ] ") }
            // Closing halves belong to this item, not to the next.
            if s.isCaret, empty == 0, let after = endAfterClosers(line, start) { (start, end) = (after, after) }
        }
        // Blanks after the caret would push the new item's text to the right.
        let rest = units(s.end.line)[end...].prefix(while: \.isBlank).count
        let from = index.start(of: line) + start, to = index.start(of: s.end.line) + end + rest
        return TextChange(edits: [.init(range: NSRange(location: from, length: to - from), text: "\n" + String(decoding: prefix, as: UTF16.self))],
                          selections: [NSRange(location: from + 1 + prefix.count, length: 0)])
    }

    /// Tab and Shift-Tab. Nil when the selection does not start in a list, and no edits when the items cannot move.
    public func indented(outward: Bool) -> TextChange? {
        let lines = selectedLines
        guard let first = lines.first(where: { !head($0).isBlank }), index.isProse(first), head(first).marker != nil, !isInnerCode(first) else { return nil }
        var draft = self, done = 0
        var previous: (line: Int, column: Int)? // the item just moved and the column it came from
        for line in lines where line >= done {
            let head = draft.head(line)
            if head.isBlank { continue }
            guard index.isProse(line), head.marker != nil else { previous = nil; continue }
            done = draft.itemLines(line).upperBound
            let moved = outward ? draft.outdent(line) : draft.indent(line, after: previous?.column == head.column ? previous?.line : nil)
            previous = moved ? (line, head.column) : nil
        }
        return draft.change(movesCaret: true)
    }

    /// Makes the item the last child of the one before it. `moved` is a neighbour that has just gone the same way.
    private mutating func indent(_ line: Int, after moved: Int?) -> Bool {
        let own = head(line).marker!
        if let moved {
            let sibling = head(moved)
            move(line, to: sibling.column, sibling.marker!.next)
            return true
        }
        guard let parent = listItems(above: line).sibling else { return false }
        let column = head(parent).contentColumn
        move(line, to: column, own.first)
        if let sibling = listItems(above: line).sibling.map({ head($0) }) { move(line, to: sibling.column, sibling.marker!.next) }
        return true
    }

    /// Makes the item the next sibling of the one that holds it.
    private mutating func outdent(_ line: Int) -> Bool {
        guard let parent = listItems(above: line, findingParent: true).parent else { return false }
        let target = head(parent)
        var next = itemLines(line).upperBound
        move(line, to: target.column, target.marker!.next)
        // A sibling below is now the first child.
        while next < index.count, head(next).isBlank { next += 1 }
        if next < index.count, index.isProse(next), let marker = head(next).marker, marker != marker.first {
            let above = listItems(above: next, findingParent: true)
            if above.parent == line, above.sibling == nil { move(next, to: head(next).column, marker.first) }
        }
        return true
    }

    /// Rewrites an item's indentation and marker, and keeps everything inside the item inside it.
    private mutating func move(_ line: Int, to column: Int, _ marker: ListMarker) {
        let old = head(line), inside = itemLines(line)
        replace(line, old.quote..<old.markerEnd, with: Units(repeating: 32, count: column) + marker.units)
        shift(inside.dropFirst(), of: old, by: head(line).contentColumn - old.contentColumn)
    }

    mutating func shift(_ lines: some Sequence<Int>, of item: LineHead, by delta: Int) {
        guard delta != 0 else { return }
        for line in lines {
            let h = head(line, depth: item.depth)
            guard !h.isBlank, h.column >= item.contentColumn else { continue }
            replace(line, h.quote..<h.indent, with: Units(repeating: 32, count: max(0, h.column + delta)))
        }
    }

    /// The item's own line and all lines inside it.
    func itemLines(_ line: Int) -> Range<Int> {
        let own = head(line)
        var end = line + 1, next = end, afterBlank = false
        while next < index.count {
            let h = head(next, depth: own.depth)
            guard h.depth == own.depth else { break }
            if h.isBlank { afterBlank = true; next += 1; continue }
            if h.column < own.contentColumn, h.marker != nil || afterBlank || h.startsBlock || index.isFenced(next) { break }
            afterBlank = false
            next += 1
            end = next
        }
        return line..<end
    }

    /// The item before `line` in the same list, and the item that holds that list, as GFM nests them.
    func listItems(above line: Int, findingParent: Bool = false) -> (parent: Int?, sibling: Int?) {
        let own = head(line)
        var sibling: (line: Int, column: Int)?
        var open = Int.max // items whose text starts further right than this have ended
        var above = line - 1
        while above >= max(0, line - 2_000), open > 1 {
            defer { above -= 1 }
            if index.isFenced(above) { continue }
            let h = head(above, depth: own.depth)
            guard h.depth == own.depth else { break }
            if h.isBlank { continue }
            if h.marker != nil {
                guard h.contentColumn <= open else { continue }
                if h.contentColumn <= own.column { return (above, sibling?.line) }
                if h.column < sibling?.column ?? .max { sibling = (above, h.column) }
                if !findingParent, h.column <= own.column { break }
                open = min(open, h.column)
            } else if h.startsBlock || above == 0 || head(above - 1, depth: own.depth).isBlank {
                open = min(open, h.column)
            }
        }
        return (nil, sibling?.line)
    }
}
