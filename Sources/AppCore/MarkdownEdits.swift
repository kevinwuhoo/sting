import Foundation
import Frontmatter
import SourceHighlighting

typealias Units = [UInt16]

/// Replacements to make as one undo step, in document order, and what to select afterwards.
struct TextChange: Equatable {
    struct Edit: Equatable { var range: NSRange; var text: String }
    var edits: [Edit]
    var selections: [NSRange]

    /// The same change with neighbouring edits made as one, because the time TextKit takes grows with the square of their number.
    func joined(in text: NSString) -> TextChange {
        guard edits.count > 100 else { return self }
        var joined: [Edit] = [], parts: [String] = [], start = 0, end = 0
        func finish() { if !parts.isEmpty { joined.append(Edit(range: NSRange(location: start, length: end - start), text: parts.joined())) } }
        for edit in edits {
            if parts.isEmpty || edit.range.location - end > 1_000 {
                finish()
                (parts, start) = ([], edit.range.location)
            } else {
                parts.append(text.substring(with: NSRange(location: end, length: edit.range.location - end)))
            }
            parts.append(edit.text)
            end = edit.range.upperBound
        }
        finish()
        return TextChange(edits: joined, selections: selections)
    }
}

/// A working copy of the lines that a command touches. It knows nothing about views, so anything can use it.
///
/// Commands rewrite lines one after another and selections follow along. The result is the smallest edit per line.
struct Draft {
    struct Point { var line: Int, offset: Int }
    struct Selection { var start: Point, end: Point, isCaret: Bool }

    let text: NSString
    let index: LineIndex
    var selections: [Selection] = []
    private var changed: [Int: Units] = [:]
    private var removed: Set<Int> = []

    init(_ text: NSString, _ index: LineIndex, selections: [NSRange]) {
        self.text = text
        self.index = index
        func point(_ location: Int) -> Point {
            let line = index.line(at: location)
            return Point(line: line, offset: location - index.start(of: line))
        }
        self.selections = selections.map { Selection(start: point($0.location), end: point($0.upperBound), isCaret: $0.length == 0) }
    }

    /// The line without its newline.
    func units(_ line: Int) -> Units { changed[line] ?? original(line) }

    private func original(_ line: Int) -> Units {
        let start = index.start(of: line), count = index.contentEnd(of: line) - start
        return Units(unsafeUninitializedCapacity: count) {
            if count > 0 { text.getCharacters($0.baseAddress!, range: NSRange(location: start, length: count)) }
            $1 = count
        }
    }

    func head(_ line: Int, depth: Int = .max) -> LineHead { LineHead(units(line), depth: depth) }

    mutating func replace(_ line: Int, _ range: Range<Int>, with new: Units) {
        changed[line] = units(line).replacing(range, with: new)
        /// Text inserted exactly at a selection's edge stays outside it. A caret moves past it.
        func move(_ p: inout Point, pastInsertion: Bool) {
            guard p.line == line, p.offset > range.lowerBound || (range.isEmpty && pastInsertion && p.offset == range.lowerBound) else { return }
            p.offset = p.offset >= range.upperBound ? p.offset + new.count - range.count : min(p.offset, range.lowerBound + new.count)
        }
        for i in selections.indices {
            move(&selections[i].start, pastInsertion: true)
            move(&selections[i].end, pastInsertion: selections[i].isCaret)
        }
    }

    /// Takes a line out together with its newline. It can still be read.
    mutating func remove(_ line: Int) { removed.insert(line) }

    /// The lines a selection covers. One that ends at the start of a line does not cover that line.
    func lines(_ s: Selection) -> ClosedRange<Int> { s.start.line...max(s.start.line, s.end.offset == 0 ? s.end.line - 1 : s.end.line) }
    var selectedLines: [Int] { Set(selections.flatMap { Array(lines($0)) }).sorted() }

    /// Nil when nothing would change.
    func change(movesCaret: Bool = false) -> TextChange? {
        var edits: [TextChange.Edit] = [], shifts: [(line: Int, delta: Int)] = []
        var collapsed: [Int: Int] = [:] // where removed lines were, before anything moves
        for line in Set(changed.keys).union(removed).sorted() {
            if removed.contains(line) {
                guard !removed.contains(line - 1) else { continue }
                let end = (line...).first { !removed.contains($0) }!, isLast = end >= index.count
                // The last line has no newline of its own, so the one before it goes.
                let from = isLast && line > 0 ? index.contentEnd(of: line - 1) : index.start(of: line), to = isLast ? index.length : index.start(of: end)
                for l in line..<end { collapsed[l] = from }
                if to > from { edits.append(.init(range: NSRange(location: from, length: to - from), text: "")) }
                shifts.append((end - 1, from - to))
                continue
            }
            let new = changed[line]!
            let old = original(line), shorter = min(old.count, new.count)
            guard old != new else { continue }
            var prefix = 0, suffix = 0
            while prefix < shorter, old[prefix] == new[prefix] { prefix += 1 }
            while suffix < shorter - prefix, old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
            edits.append(.init(range: NSRange(location: index.start(of: line) + prefix, length: old.count - prefix - suffix),
                               text: String(decoding: new[prefix..<new.count - suffix], as: UTF16.self)))
            shifts.append((line, new.count - old.count))
        }
        guard !edits.isEmpty || movesCaret else { return nil }
        var next = 0, shift = 0
        func location(_ p: Point) -> Int { // points arrive in document order
            while next < shifts.count, shifts[next].line < p.line { shift += shifts[next].delta; next += 1 }
            // Further removed lines have not been counted yet, but the first one of a group has to come first.
            return (collapsed[p.line] ?? index.start(of: p.line) + p.offset) + shift
        }
        return TextChange(edits: edits, selections: selections.map {
            let start = location($0.start)
            return NSRange(location: start, length: $0.isCaret ? 0 : max(0, location($0.end) - start))
        })
    }
}

// MARK: - The start of a line

enum ListMarker: Equatable {
    case bullet(UInt16)
    case number(Int, UInt16)

    var units: Units {
        switch self { case .bullet(let c): [c]; case .number(let n, let end): Units(String(n).utf16) + [end] }
    }
    /// GFM allows nine digits.
    var next: ListMarker { if case .number(let n, let end) = self { .number(min(n + 1, 999_999_999), end) } else { self } }
    /// A nested list must start at 1: GFM reads any other number below a line of text as more text.
    var first: ListMarker { if case .number(_, let end) = self { .number(1, end) } else { self } }
}

/// Quote marks, indentation, list marker and task box, read the way GFM does.
/// Offsets count UTF-16 units. Columns count from the end of the quote marks, with tab stops every 4.
struct LineHead {
    private(set) var depth = 0
    /// The end of the quote marks.
    private(set) var quote = 0
    /// The end of the indentation.
    private(set) var indent = 0
    private(set) var column = 0
    private(set) var marker: ListMarker?
    private(set) var markerEnd = 0
    /// The end of the blanks between the marker and the text or task box.
    private(set) var gapEnd = 0
    /// Where text must start to be inside this list item.
    private(set) var contentColumn = 0
    private(set) var isTask = false
    /// Where the text starts, after all of the above.
    private(set) var body = 0
    private(set) var isBlank = false
    /// Not a paragraph line, so it cannot continue the paragraph above.
    private(set) var startsBlock = false
    private(set) var isRule = false

    /// Reads at most `depth` quote marks. Any more count as text.
    init(_ u: Units, depth limit: Int = .max) {
        var i = 0
        while depth < limit {
            var j = i
            while j < min(i + 3, u.count), u[j] == 32 { j += 1 }
            guard j < u.count, u[j] == 62 else { break }
            i = j + 1
            if i < u.count, u[i] == 32 { i += 1 }
            depth += 1
        }
        quote = i
        while i < u.count, u[i].isBlank { column = u[i].column(after: column); i += 1 }
        indent = i
        (markerEnd, gapEnd, body, contentColumn) = (i, i, i, column)
        guard i < u.count else { isBlank = true; return }

        let c = u[i]
        isRule = [42, 45, 95].contains(c) && u[i...].allSatisfy { $0 == c || $0.isBlank } && u[i...].count { $0 == c } > 2
        startsBlock = isRule || c == 35 || c == 62 || u[i...].starts(with: [96, 96, 96]) || u[i...].starts(with: [126, 126, 126])
        guard !isRule else { return }

        var end = i, found: ListMarker?
        if [42, 43, 45].contains(c) {
            (end, found) = (i + 1, .bullet(c))
        } else {
            while end < u.count, u[end] >= 48, u[end] <= 57 { end += 1 }
            guard (1...9).contains(end - i), end < u.count, u[end] == 46 || u[end] == 41 else { return }
            found = .number(Int(String(decoding: u[i..<end], as: UTF16.self))!, u[end])
            end += 1
        }
        guard end == u.count || u[end].isBlank else { return }
        marker = found
        markerEnd = end
        let afterMarker = column + end - i
        var next = afterMarker
        body = end
        while body < u.count, u[body].isBlank { next = u[body].column(after: next); body += 1 }
        contentColumn = next
        if body == u.count {
            contentColumn = afterMarker + 1
        } else if next - afterMarker > 4 { // the text is indented code
            contentColumn = afterMarker + 1
            body = end + 1
        }
        gapEnd = body
        if body + 2 < u.count, u[body] == 91, u[body + 2] == 93, u[body + 1].isBlank || u[body + 1] | 32 == 120, body + 3 == u.count || u[body + 3].isBlank {
            isTask = true
            body += 3
            if body < u.count { body += 1 }
        }
    }
}

extension UInt16 {
    var isBlank: Bool { self == 32 || self == 9 }
    fileprivate func column(after column: Int) -> Int { self == 9 ? (column / 4 + 1) * 4 : column + 1 }
    /// A letter or digit. Halves of emoji count as neither.
    var isWord: Bool { Unicode.Scalar(self).map(CharacterSet.alphanumerics.contains) ?? false }
    var isPunctuation: Bool { Unicode.Scalar(self).map { (33..<127).contains(self) && !isWord || CharacterSet.punctuationCharacters.contains($0) } ?? false }
}

extension Units {
    init(_ s: String) { self = Units(s.utf16) }
    func replacing(_ range: Range<Int>, with new: Units) -> Units { var copy = self; copy.replaceSubrange(range, with: new); return copy }
    /// The range without blanks at either end.
    func trimmed(_ range: Range<Int>) -> Range<Int> {
        var (a, b) = (range.lowerBound, Swift.max(range.lowerBound, range.upperBound))
        while a < b, self[a].isBlank { a += 1 }
        while a < b, self[b - 1].isBlank { b -= 1 }
        return a..<b
    }
}

// MARK: - Lists

extension Draft {
    /// Return. Continues a list or quote, or ends it when the item is empty.
    func newline() -> TextChange? {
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
    func indented(outward: Bool) -> TextChange? {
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
    mutating func move(_ line: Int, to column: Int, _ marker: ListMarker) {
        let old = head(line), inside = itemLines(line)
        replace(line, old.quote..<old.markerEnd, with: Units(repeating: 32, count: column) + marker.units)
        shift(inside.dropFirst(), of: old, by: head(line).contentColumn - old.contentColumn)
    }

    private mutating func shift(_ lines: some Sequence<Int>, of item: LineHead, by delta: Int) {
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
    private func listItems(above line: Int, findingParent: Bool = false) -> (parent: Int?, sibling: Int?) {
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

// MARK: - Code that the line index does not see

extension Draft {
    /// Whether the line is in a code block inside a quote or list item, or in an indented one.
    ///
    /// Reads down to the line from the last one that certainly starts a new block, or from 1,000 lines above.
    func isInnerCode(_ line: Int) -> Bool { innerCode(line...line).contains(line) }

    /// All such lines, read in one go.
    private func innerCode(_ lines: ClosedRange<Int>) -> Set<Int> { readCode(lines).code }

    /// A fenced block. `last` is its closing fence, or its last line when it has none.
    private struct Fence { var open: Int, last: Int, isClosed = false }

    private func readCode(_ lines: ClosedRange<Int>) -> (code: Set<Int>, fences: [Fence]) {
        var first = lines.lowerBound
        while first > max(index.frontmatterLineCount, lines.lowerBound - 1_000) {
            let h = head(first)
            if index.isProse(first), h.depth == 0, h.marker == nil, h.column == 0, !h.isBlank, head(first - 1).isBlank { break }
            first -= 1
        }
        var depth = 0, inText = false
        var items: [Int] = [] // the content columns of the open list items
        var fence: (char: UInt16, count: Int, column: Int)?
        var code: Set<Int> = [], fences: [Fence] = []
        for l in first...lines.upperBound {
            let u = units(l)
            if let open = fence {
                let h = LineHead(u, depth: depth)
                if h.depth == depth, h.isBlank || h.column >= open.column {
                    let run = u[h.indent...].prefix { $0 == open.char }.count
                    if run >= open.count, h.column < open.column + 4, u[(h.indent + run)...].allSatisfy(\.isBlank) {
                        fence = nil
                        fences[fences.count - 1].isClosed = true
                    }
                    code.insert(l)
                    if !h.isBlank || fence != nil { fences[fences.count - 1].last = l }
                    continue
                }
                fence = nil
            }
            let h = LineHead(u)
            if h.depth != depth { (depth, inText, items) = (h.depth, inText && h.depth < depth, []) } // text may go on without its quote mark
            if h.isBlank {
                if !inText, h.column >= (items.last { $0 <= h.column } ?? 0) + 4 { code.insert(l) }
                inText = false
                continue
            }
            while let last = items.last, h.column < last { items.removeLast() }
            if h.column >= (items.last ?? 0) + 4 { // code, unless it continues a paragraph
                if !inText { code.insert(l) }
                continue
            }
            if h.marker != nil { items.append(h.contentColumn) }
            let text = u[h.body...], run = text.prefix { $0 == text.first }.count
            if let c = text.first, c == 96 || c == 126, run >= 3, c == 126 || !text.dropFirst(run).contains(96) {
                fence = (c, run, items.last ?? 0)
                code.insert(l)
                fences.append(Fence(open: l, last: l))
            }
            inText = !text.isEmpty && fence == nil && (h.marker != nil || !h.startsBlock)
        }
        return (code, fences)
    }

    /// The fenced block that the line is in, with its fences.
    private func fence(around line: Int) -> Fence? {
        guard line >= index.frontmatterLineCount else { return nil }
        guard !index.isProse(line) else {
            guard isInnerCode(line) else { return nil }
            var span = 1_000
            while true {
                let end = min(index.count - 1, line + span)
                guard let fence = readCode(line...end).fences.first(where: { $0.open <= line && line <= $0.last }) else { return nil }
                if fence.isClosed || end == index.count - 1 || (fence.last + 1...end + 1).contains(where: { $0 <= end && !head($0).isBlank }) { return fence }
                span *= 4 // it goes on
            }
        }
        var open = line, last = line
        while index.isFenced(open) { open -= 1 }
        while last + 1 < index.count, index.isFenced(last + 1) { last += 1 }
        let mark = units(open)[head(open, depth: 0).indent...], count = mark.prefix { $0 == mark.first }.count
        let end = units(last)[head(last, depth: 0).indent...], run = end.prefix { $0 == mark.first }
        return Fence(open: open, last: last, isClosed: last > open && run.count >= count && end[run.endIndex...].allSatisfy(\.isBlank))
    }

    /// The code block that the line is in, and its lines without the fences. An indented block has none and always ends.
    func codeLines(around line: Int) -> (all: ClosedRange<Int>, content: Range<Int>, isClosed: Bool)? {
        if let fence = fence(around: line) {
            return (fence.open...fence.last, fence.open + 1..<max(fence.open + 1, fence.isClosed ? fence.last : fence.last + 1), fence.isClosed)
        }
        guard line >= index.frontmatterLineCount, index.isProse(line), isInnerCode(line) else { return nil }
        let depth = head(line).depth
        var span = 200
        while true {
            let from = max(index.frontmatterLineCount, line - span), to = min(index.count - 1, line + span), code = innerCode(from...to)
            func goesOn(_ l: Int) -> Bool { (from...to).contains(l) && head(l).depth == depth && (code.contains(l) || (head(l).isBlank && index.isProse(l))) }
            var first = line, last = line
            while goesOn(first - 1) { first -= 1 }
            while goesOn(last + 1) { last += 1 }
            if (first > from || from == index.frontmatterLineCount) && (last < to || to == index.count - 1) {
                while first < line, head(first).isBlank { first += 1 }
                while last > line, head(last).isBlank { last -= 1 }
                return (first...last, first..<last + 1, true)
            }
            span *= 4
        }
    }
}

// MARK: - Lines that are not plain text

extension Draft {
    struct Blocks {
        /// Code that the line index does not see.
        var code: Set<Int> = []
        /// Rules, the lines under headings and table heads, and link definitions. Any mark would break them.
        var signs: Set<Int> = []
        var tableRows: Set<Int> = []
        var html: Set<Int> = []
        /// Headings with a line below them, with that line, and the line under a table's head.
        var underlined: Set<Int> = []

        func isText(_ line: Int) -> Bool { !code.contains(line) && !signs.contains(line) && !html.contains(line) }
    }

    /// What the selected lines are, read the way GFM does. Lines around them can be in it too.
    func blocks() -> Blocks {
        var blocks = Blocks()
        // Selections far apart are read on their own.
        var runs: [ClosedRange<Int>] = []
        for lines in selections.map(lines).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = runs.last, lines.lowerBound - last.upperBound < 1_000 {
                runs[runs.count - 1] = last.lowerBound...max(last.upperBound, lines.upperBound)
            } else {
                runs.append(lines)
            }
        }
        for run in runs { read(run, into: &blocks) }
        return blocks
    }

    private func read(_ lines: ClosedRange<Int>, into blocks: inout Blocks) {
        var line = lines.lowerBound
        while line > max(0, lines.lowerBound - 1_000), index.isProse(line - 1), !head(line - 1).isBlank { line -= 1 }
        blocks.code.formUnion(innerCode(line...lines.upperBound))
        var start = line, depth = 0, inTable = false, inHTML = false // `start` is the paragraph's
        while line < min(index.count, lines.upperBound + 1_000) {
            defer { line += 1 }
            let u = units(line), h = head(line)
            if h.isBlank || !index.isProse(line) || blocks.code.contains(line) {
                if line > lines.upperBound { return }
                (start, inTable, inHTML) = (line + 1, false, false)
                continue
            }
            if h.depth != depth, !inHTML || h.depth < depth {
                if h.depth > depth { start = line }
                (depth, inTable, inHTML) = (h.depth, false, false)
            }
            if inHTML { blocks.html.insert(line); continue }
            if callout(line) != nil { blocks.signs.insert(line); continue }
            let text = u[h.body...], sign = u[u.trimmed(h.indent..<u.count)]
            if inTable, Self.isFootnote(text) { (start, inTable) = (line, false) }
            if line > start, sign.allSatisfy({ $0 == 45 }) || sign.allSatisfy({ $0 == 61 }), !inTable {
                blocks.signs.insert(line)
                blocks.underlined.formUnion(start...line)
                start = line + 1
            } else if h.isRule {
                if line > lines.upperBound { return }
                blocks.signs.insert(line)
                (start, inTable) = (line + 1, false)
            } else if let ends = Self.startsHTML(text, inParagraph: line > start && !inTable) {
                blocks.html.insert(line)
                (start, inTable, inHTML) = (line + 1, false, !ends)
            } else if inTable, h.marker == nil, !h.startsBlock {
                blocks.tableRows.insert(line)
            } else if isTableHead(line) {
                blocks.tableRows.insert(line)
                blocks.signs.insert(line + 1)
                blocks.underlined.insert(line + 1)
                line += 1
                (start, inTable) = (line + 1, true)
            } else if line == start || h.marker != nil, Self.isDefinition(text) {
                blocks.signs.insert(line)
                start = line + 1
            } else if h.marker != nil || h.startsBlock {
                if line > lines.upperBound { return }
                (start, inTable) = (line + 1, false) // nothing below underlines an item or heading
            }
        }
    }

    /// `[label]: address "title"`, but not a footnote, which holds text.
    private static func isDefinition(_ text: ArraySlice<UInt16>) -> Bool {
        guard text.first == 91, text.dropFirst().first != 94, let end = text.firstIndex(of: 93), end + 1 < text.endIndex, text[end + 1] == 58,
              !text[(text.startIndex + 1)..<end].allSatisfy(\.isBlank) else { return false }
        let address = text[(end + 2)...].drop(while: \.isBlank), title = address.drop { !$0.isBlank }.drop(while: \.isBlank)
        return !address.isEmpty && (title.first.map { [34, 39, 40].contains($0) } ?? true)
    }

    /// `[^label]:`
    static func isFootnote(_ text: ArraySlice<UInt16>) -> Bool {
        guard text.starts(with: [91, 94]) else { return false }
        let label = text.dropFirst(2).prefix { $0 != 93 && !$0.isBlank }
        return !label.isEmpty && text[label.endIndex...].starts(with: [93, 58])
    }

    private static let blockTags: Set<String> = ["address", "article", "aside", "blockquote", "body", "center", "dd", "details", "dialog", "dir", "div", "dl", "dt",
        "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hr", "html", "iframe", "legend", "li", "link",
        "main", "menu", "nav", "ol", "optgroup", "option", "p", "param", "pre", "script", "section", "style", "summary", "table", "tbody", "td", "textarea", "tfoot",
        "th", "thead", "title", "tr", "track", "ul"]

    /// Nil when the line starts no HTML block, and otherwise whether the block ends with the line.
    static func startsHTML(_ text: ArraySlice<UInt16>, inParagraph: Bool) -> Bool? {
        guard text.first == 60, let next = text.dropFirst().first else { return nil }
        if next == 33 || next == 63 { return text.dropFirst(2).contains(62) }
        let name = text.dropFirst(next == 47 ? 2 : 1).prefix { $0 < 128 && $0.isWord }
        guard let first = name.first, first > 64 else { return nil }
        let after = text[name.endIndex...].first ?? 32
        if blockTags.contains(String(decoding: name, as: UTF16.self).lowercased()), after.isBlank || after == 62 || after == 47 { return false }
        // Any other tag only when it has the line to itself.
        guard !inParagraph, after.isBlank || after == 62 || after == 47 || after == 45, let end = text.firstIndex(of: 62), text[(end + 1)...].allSatisfy(\.isBlank) else { return nil }
        return false
    }

    /// The text between a table row's bars, with or without the blanks around it.
    func cells(_ line: Int, trimmed: Bool = true) -> [Range<Int>] {
        let u = units(line), all = u.trimmed(head(line).body..<u.count)
        var cells: [Range<Int>] = [], start = all.lowerBound, isEscaped = false
        for i in all {
            if u[i] == 124, !isEscaped {
                if i > all.lowerBound { cells.append(trimmed ? u.trimmed(start..<i) : start..<i) }
                start = i + 1
            }
            isEscaped = u[i] == 92 // GFM looks only at the one before the bar
        }
        if start < all.upperBound { cells.append(trimmed ? u.trimmed(start..<all.upperBound) : start..<all.upperBound) }
        return cells
    }

    /// `inFence` reads what is between fences as if they were gone.
    func isTableHead(_ line: Int, inFence: Bool = false) -> Bool {
        guard line + 1 < index.count, inFence || (index.isProse(line) && index.isProse(line + 1)) else { return false }
        guard head(line).isTask || heading(line).level == 0 else { return false }
        let below = units(line + 1), body = head(line + 1).body
        guard below[body...].contains(124), below[body...].allSatisfy({ $0.isBlank || [45, 58, 124].contains($0) }), head(line).depth == head(line + 1).depth else { return false }
        let marks = cells(line + 1)
        return marks.count == cells(line).count && marks.allSatisfy { cell in
            let dashes = below[cell].trimmingPrefix([58]).drop { $0 == 45 }
            return below[cell].contains(45) && (dashes.isEmpty || dashes.elementsEqual([58]))
        }
    }
}

// MARK: - Commands

enum Format: Int, CaseIterable {
    case bold, italic, code, strikethrough, link
    case heading1, heading2, heading3, heading4, heading5, heading6, body
    case bulleted, numbered, task, quote, codeBlock
    case note, tip, important, warning, caution

    static let headings: [Format] = [.heading1, .heading2, .heading3, .heading4, .heading5, .heading6]
    static let lists: [Format] = [.bulleted, .numbered, .task]
    /// GitHub's, by the word that marks them.
    static let callouts: [(format: Format, mark: String)] = [(.note, "NOTE"), (.tip, "TIP"), (.important, "IMPORTANT"), (.warning, "WARNING"), (.caution, "CAUTION")]

    /// Zero for anything but a heading.
    var headingLevel: Int { Self.headings.firstIndex(of: self).map { $0 + 1 } ?? 0 }
}

extension Draft {
    /// Applies a format to the selections, or removes it where all of the selected text already has it.
    func toggling(_ format: Format) -> TextChange? {
        var draft = self
        switch format {
        case .bold: draft.toggle(.strong)
        case .italic: draft.toggle(.emphasis)
        case .code: draft.toggle(.code)
        case .strikethrough: draft.toggle(.strikethrough)
        case .link: draft.toggleLink()
        case .heading1, .heading2, .heading3, .heading4, .heading5, .heading6, .body: draft.toggleHeading(format.headingLevel)
        case .bulleted, .numbered, .task: draft.toggleList(format)
        case .quote: draft.toggleQuote()
        case .codeBlock: draft.toggleCodeBlock()
        case .note, .tip, .important, .warning, .caution: draft.toggleCallout(format)
        }
        if Format.lists.contains(format) { draft.keepTablesApart(below: selectedLines) }
        return draft.change(movesCaret: true)
    }

    /// Selected lines with text, or the caret's line even when it is empty.
    private var formattedLines: [Int] {
        let blocks = blocks(), selected = selectedLines, lines = selected.filter { index.isProse($0) && !blocks.code.contains($0) && !blocks.html.contains($0) && !blocks.tableRows.contains($0) }
        return selected.count == 1 ? lines.filter { callout($0) == nil } : lines.filter { !head($0).isBlank && !blocks.signs.contains($0) }
    }

    private mutating func toggleHeading(_ level: Int) {
        let lines = formattedLines, new = lines.allSatisfy { heading($0).level == level } ? 0 : level
        for line in lines { setHeading(line, new) }
    }

    /// GFM shows number signs after a task box as text, so a heading takes the place of the box.
    private mutating func setHeading(_ line: Int, _ level: Int) {
        let mark = heading(line).mark, head = head(line), start = level > 0 && head.isTask ? head.gapEnd : mark.lowerBound
        replace(line, start..<mark.upperBound, with: level == 0 ? [] : Units(repeating: 35, count: level) + [32])
    }

    /// The number signs with the blanks after them. Level 0 is no heading.
    private func heading(_ line: Int) -> (mark: Range<Int>, level: Int) {
        let u = units(line), start = head(line).body
        var end = start
        while end < u.count, u[end] == 35 { end += 1 }
        guard (1...6).contains(end - start), end == u.count || u[end].isBlank else { return (start..<start, 0) }
        let level = end - start
        while end < u.count, u[end].isBlank { end += 1 }
        return (start..<end, level)
    }

    /// The formatted lines without further lines of a list item's text.
    private var itemStarts: [Int] {
        var item: LineHead?
        return formattedLines.filter { line in
            let h = head(line)
            if h.marker != nil { item = h }
            return h.marker != nil || h.column < item?.contentColumn ?? .max
        }
    }

    /// `isApart`: an empty line will follow, so nothing below becomes part of the new item.
    mutating func toggleList(_ format: Format, canRemove: Bool = true, isApart: Bool = false) {
        func has(_ h: LineHead) -> Bool {
            switch h.marker {
            case nil: false
            case _ where h.isTask: format == .task
            case .bullet: format == .bulleted
            case .number: format == .numbered
            }
        }
        let lines = itemStarts
        let items = Set(lines)
        let isOn = canRemove && lines.allSatisfy { has(head($0)) }
        for line in lines {
            let old = head(line)
            if isOn { // what was inside the item stays where it is, so that the command can be reversed
                replace(line, old.indent..<old.body, with: [])
                continue
            }
            if has(old), format != .numbered { continue }
            let marker: ListMarker = switch listItems(above: line).sibling.flatMap({ head($0).marker }) {
            case .number(let n, let end) where format == .numbered: .number(n, end).next
            case .bullet(let c) where format != .numbered: .bullet(c)
            default: format == .numbered ? .number(1, 46) : .bullet(45)
            }
            let inside = old.marker == nil ? codeBelow(line, unless: items, isApart: isApart) : isApart ? 0..<0 : itemLines(line).dropFirst()
            // A task box takes the place of a heading, as in `setHeading`.
            replace(line, old.indent..<(format == .task ? heading(line).mark.upperBound : old.body), with: marker.units + Units(format == .task ? " [ ] " : " "))
            shift(inside, of: old, by: head(line).contentColumn - old.contentColumn)
        }
    }

    /// The indented code block after a paragraph and an empty line. It has to move along to stay code when the paragraph
    /// becomes a list item. Of several lines that become items, only the last one takes it.
    private func codeBelow(_ line: Int, unless items: Set<Int>, isApart: Bool) -> Range<Int> {
        let own = head(line)
        func isText(_ l: Int) -> Bool { l < index.count && index.isProse(l) && head(l).depth == own.depth && !head(l).isBlank }
        var first = line + 1
        while !isApart, isText(first) {
            if head(first).marker != nil || head(first).startsBlock || items.contains(first) { return first..<first }
            first += 1
        }
        var end = first, next = first
        while next < index.count, index.isProse(next) {
            let h = head(next, depth: own.depth)
            guard h.depth == own.depth, h.isBlank || h.column >= own.column + 4 else { break }
            next += 1
            if !h.isBlank { end = next }
        }
        return first..<end
    }

    /// The selected lines, with all of their list items and code blocks, but without empty lines around them. Nil inside a code block, which a mark would end up in.
    private var quotableLines: [Int]? {
        var lines: [Int] = []
        let code = blocks().code
        for line in selectedLines where line > lines.last ?? -1 {
            lines += index.isProse(line) && head(line).marker != nil && !code.contains(line) ? Array(itemLines(line)) : [line]
            while let next = lines.last.map({ $0 + 1 }), next < index.count, index.isFenced(next) { lines.append(next) }
        }
        if let last = lines.last, last + 1 < index.count {
            let code = innerCode(last...min(index.count - 1, last + 1_000))
            if code.contains(last) { lines += (last + 1..<index.count).prefix(while: code.contains) }
        }
        if lines.contains(where: { !head($0).isBlank }) {
            func isEmpty(_ line: Int) -> Bool { head(line).isBlank && head(line).depth == 0 }
            lines = Array(lines.drop(while: isEmpty))
            while let last = lines.last, isEmpty(last) { lines.removeLast() }
        }
        // Quoting a whole code block is fine. Starting inside one is not.
        guard let first = lines.first, !index.isFenced(first), first == 0 || !isInnerCode(first) || !isInnerCode(first - 1), index.isProse(first) || (first + 1 < index.count && index.isFenced(first + 1)) else { return nil }
        return lines
    }

    private func areQuoted(_ lines: [Int]) -> Bool {
        lines.allSatisfy { head($0).depth > 0 || (lines.count > 1 && head($0).isBlank) } && lines.contains { head($0).depth > 0 }
    }

    /// `apart` keeps the rest of a paragraph out with an empty line, which repeating the command does not take back.
    private mutating func toggleQuote(apart: Bool = false) {
        guard let lines = quotableLines else { return }
        let isOn = areQuoted(lines), callouts = isOn ? quoteTops(lines).filter { callout($0) != nil } : []
        guard callouts.isEmpty else { // which become plain quotes
            for top in callouts { _ = removeCalloutMark(top) }
            return
        }
        if isOn { unquote(lines) } else { quote(lines) }
        // Without an empty line, a paragraph would go on across the edge, and a table would become part of it.
        let own = Set(lines), edges = isOn ? lines.filter { !own.contains($0 - 1) } : lines.map { $0 + 1 }.filter { !own.contains($0) }
        for line in edges.filter({ (apart || isTableHead($0)) && continuesParagraphAbove($0) }) { insertEmptyLine(above: line) }
    }

    private mutating func quote(_ lines: [Int]) {
        // Items and paragraphs deep in a list would be indented code outside of it.
        let own = Set(lines), code = blocks().code
        for first in lines where !own.contains(first - 1) && !code.contains(first) {
            let run = (first...).prefix(while: own.contains), columns = run.map { head($0, depth: 0) }.filter { !$0.isBlank }.map(\.column)
            guard let column = columns.min(), column > 3, head(first).marker != nil || itemColumn(above: first, depth: 0, column: column) > 0,
                  head(first).marker != nil || first == 0 || head(first - 1).isBlank else { continue }
            for line in run {
                let h = head(line, depth: 0)
                if !h.isBlank { replace(line, 0..<h.indent, with: Units(repeating: 32, count: h.column - column)) }
            }
        }
        for line in lines { replace(line, 0..<0, with: Units(units(line).isEmpty && lines.count > 1 ? ">" : "> ")) }
    }

    private mutating func unquote(_ lines: some Sequence<Int>) {
        for line in lines {
            let u = units(line)
            if let mark = u.firstIndex(of: 62), head(line).depth > 0 { replace(line, mark..<LineHead(u, depth: 1).quote, with: []) }
        }
    }
}

// MARK: - Callouts

extension Draft {
    /// The kind of callout that starts with this line, which is `> [!NOTE]` and nothing else.
    func callout(_ line: Int) -> Format? {
        let u = units(line), h = LineHead(u, depth: 1)
        guard h.depth == 1, h.column < 4, u[h.indent...].starts(with: [91, 33]) else { return nil }
        let mark = String(decoding: u[u.trimmed(h.indent..<u.count)], as: UTF16.self).uppercased()
        guard let kind = Format.callouts.first(where: { mark == "[!\($0.mark)]" }), quoteTop(line) == line, !isInItem(line) else { return nil }
        return kind.format
    }

    /// GitHub does not make callouts of quotes in lists.
    private func isInItem(_ top: Int) -> Bool { itemColumn(above: top, depth: 0, column: head(top, depth: 0).column) > 0 }

    /// The first line of the quote that the line is in. Text may go on in it without quote marks.
    private func quoteTop(_ line: Int) -> Int {
        var top = line
        while top > index.frontmatterLineCount {
            var above = top - 1
            while above > max(0, top - 1_000), head(above).depth == 0, continuesParagraphAbove(above) { above -= 1 }
            guard index.isProse(above), head(above).depth > 0 else { break }
            top = above
        }
        return top
    }

    private func quoteLines(from top: Int) -> ClosedRange<Int> {
        var last = top
        while last + 1 < index.count, index.isProse(last + 1), head(last + 1).depth > 0 || continuesParagraphAbove(last + 1) { last += 1 }
        return top...last
    }

    private func quoteTops(_ lines: [Int]) -> [Int] {
        var tops: [Int] = [], last = -1
        for line in lines where line > last && head(line).depth > 0 {
            tops.append(quoteTop(line))
            last = quoteLines(from: line).upperBound
        }
        return tops
    }

    /// GitHub knows callouts only as whole quotes, so a quote changes as a whole.
    private mutating func toggleCallout(_ kind: Format, apart: Bool = false) {
        guard let lines = quotableLines, let mark = Format.callouts.first(where: { $0.format == kind }).map({ Units("[!\($0.mark)]") }) else { return }
        let blocks = blocks(), own = Set(lines)
        guard !areQuoted(lines) else {
            let tops = quoteTops(lines).filter { !isInItem($0) }, isOn = tops.allSatisfy { callout($0) == kind }
            for top in tops {
                if isOn {
                    let all = quoteLines(from: top), first = removeCalloutMark(top)
                    unquote(first..<all.upperBound + 1)
                    if first <= all.upperBound, apart || isTableHead(first), continuesParagraph(first, above: top - 1) { insertEmptyLine(above: first) }
                    let next = all.upperBound + 1
                    if apart || isTableHead(next), continuesParagraphAbove(next) { insertEmptyLine(above: next) }
                } else if callout(top) != nil {
                    let u = units(top)
                    replace(top, u.trimmed(LineHead(u, depth: 1).indent..<u.count), with: mark)
                } else {
                    let quote = Units(units(top)[...units(top).firstIndex(of: 62)!])
                    replace(top, 0..<0, with: quote + [32] + mark + [10] + (needsGap(top, blocks, isAlone: quoteLines(from: top).count == 1) ? quote + [10] : []))
                }
            }
            return
        }
        quote(lines)
        for line in lines where !own.contains(line + 1) && line + 1 < index.count {
            // Another quote right below would become part of this one.
            if index.isProse(line + 1), head(line + 1).depth > 0 { replace(line + 1, 0..<0, with: [10]) }
            else if apart || isTableHead(line + 1), continuesParagraphAbove(line + 1) { insertEmptyLine(above: line + 1) }
        }
        for line in lines where !own.contains(line - 1) {
            let isAlone = !own.contains(line + 1), joins = quoteTop(line) != line
            replace(line, 0..<0, with: (joins ? [10] : []) + [62, 32] + mark + [10] + (needsGap(line, blocks, isAlone: isAlone) ? [62, 10] : []))
        }
    }

    /// Whether the quoted line would be read together with the callout's mark right above it, or not start its own block.
    private func needsGap(_ line: Int, _ blocks: Blocks, isAlone: Bool) -> Bool {
        let u = units(line), h = LineHead(u, depth: 1)
        if h.isBlank { return !isAlone }
        if h.column > 3 || blocks.signs.contains(line) || blocks.html.contains(line) || blocks.underlined.contains(line) || (blocks.code.contains(line) && !h.startsBlock) { return true }
        if let marker = h.marker { return u[h.gapEnd...].allSatisfy(\.isBlank) || marker != marker.first }
        let text = u[h.body...]
        return text.starts(with: [91, 94]) || text.allSatisfy { $0 == 61 || $0.isBlank } || text.allSatisfy { $0 == 45 || $0.isBlank }
    }

    /// Leaves a plain quote, and returns its first line. An empty line below the mark goes with it.
    private mutating func removeCalloutMark(_ top: Int) -> Int {
        let all = quoteLines(from: top)
        remove(top)
        guard top + 1 < all.upperBound, head(top + 1).depth == 1, head(top + 1).isBlank else { return top + 1 }
        remove(top + 1)
        return top + 2
    }
}

// MARK: - Code blocks

extension Draft {
    /// Puts fences around the selected lines, or takes away those around them. What is between them stays as it is.
    private mutating func toggleCodeBlock() {
        var runs = selections.map(lines).sorted { $0.lowerBound < $1.lowerBound }.map(withoutBlankEdges)
        let around = runs.map { run in fence(around: run.lowerBound).flatMap { $0.last >= run.upperBound ? $0 : nil } }
        if around.allSatisfy({ $0 != nil }) {
            var done = -1
            for fence in around.compactMap({ $0 }) where fence.open > done { removeFences(fence); done = fence.last }
            return
        }
        guard runs.allSatisfy({ $0.lowerBound >= index.frontmatterLineCount }) else { return }
        let blocks = blocks()
        runs = runs.map { whole($0, blocks) }
        var joined: [ClosedRange<Int>] = []
        for run in runs {
            if let last = joined.last, run.lowerBound <= last.upperBound + 1 { joined[joined.count - 1] = last.lowerBound...max(last.upperBound, run.upperBound) } else { joined.append(run) }
        }
        for run in joined { addFences(run) }
    }

    private func withoutBlankEdges(_ lines: ClosedRange<Int>) -> ClosedRange<Int> {
        guard let first = lines.first(where: { !head($0).isBlank }), let last = lines.last(where: { !head($0).isBlank }) else { return lines }
        return first...last
    }

    /// With the rest of a code block, table, HTML block or underlined heading, which would not survive without it.
    private func whole(_ lines: ClosedRange<Int>, _ blocks: Blocks) -> ClosedRange<Int> {
        var first = fence(around: lines.lowerBound)?.open ?? lines.lowerBound, last = fence(around: lines.upperBound)?.last ?? lines.upperBound
        func goesOn(_ line: Int) -> Bool { // into the next one
            if blocks.html.contains(line), blocks.html.contains(line + 1) { return true }
            if blocks.tableRows.contains(line) { return blocks.tableRows.contains(line + 1) || (blocks.signs.contains(line + 1) && blocks.underlined.contains(line + 1)) }
            guard blocks.underlined.contains(line) else { return false }
            return blocks.signs.contains(line) ? blocks.tableRows.contains(line + 1) && !blocks.underlined.contains(line - 1) : blocks.underlined.contains(line + 1)
        }
        while first > 0, goesOn(first - 1) { first -= 1 }
        while last + 1 < index.count, goesOn(last) { last += 1 }
        return first...last
    }

    private mutating func addFences(_ lines: ClosedRange<Int>) {
        let depth = lines.map { head($0).depth }.min()!
        let column = lines.map { head($0, depth: depth) }.filter { !$0.isBlank }.map(\.column).min() ?? 0
        let item = itemColumn(above: lines.lowerBound, depth: depth, column: column)
        let quote = units(lines.lowerBound)[..<head(lines.lowerBound, depth: depth).quote]
        var longest = 2, run = 0
        for line in lines { run = 0; for c in units(line) { run = c == 96 ? run + 1 : 0; longest = max(longest, run) } }
        // Four columns more than the text of the list item would be indented code.
        let fence = quote + Units(repeating: 32, count: column < item + 4 ? column : item) + Units(repeating: 96, count: longest + 1)
        let before = selections // a caret at the end stays inside
        replace(lines.upperBound, units(lines.upperBound).count..<units(lines.upperBound).count, with: [10] + fence)
        selections = before
        replace(lines.lowerBound, 0..<0, with: fence + [10])
    }

    /// Where the text starts in the list item that holds a line with this column. Zero outside of lists.
    func itemColumn(above line: Int, depth: Int, column: Int) -> Int { item(above: line, depth: depth, column: column)?.column ?? 0 }

    /// That item's first line, and where its text starts.
    func item(above line: Int, depth: Int, column: Int) -> (line: Int, column: Int)? {
        var limit = column, above = line - 1
        while limit > 1, above >= max(index.frontmatterLineCount, line - 1_000) {
            defer { above -= 1 }
            guard index.isProse(above) else { continue }
            let h = head(above, depth: depth)
            guard h.depth == depth else { return nil }
            if h.isBlank { continue }
            // An item without text ends at an empty line.
            let isEmpty = h.marker != nil && units(above)[h.gapEnd...].allSatisfy(\.isBlank) && above + 1 < index.count && head(above + 1).isBlank
            if h.marker != nil, h.contentColumn <= limit, !isEmpty { return (above, h.contentColumn) }
            if h.marker != nil || h.startsBlock || above == 0 || head(above - 1, depth: depth).isBlank { limit = min(limit, h.column) }
        }
        return nil
    }

    private mutating func removeFences(_ fence: Fence) {
        let own = head(fence.open), content = fence.open + 1..<(fence.isClosed ? fence.last : fence.last + 1)
        if own.marker == nil {
            remove(fence.open)
        } else if let first = content.first { // the item's text starts with the code
            let h = head(first, depth: own.depth)
            replace(first, 0..<h.indent, with: units(fence.open)[..<own.body] + Units(repeating: 32, count: max(0, h.column - own.contentColumn)))
            remove(fence.open)
        } else {
            replace(fence.open, own.body..<units(fence.open).count, with: [])
        }
        if fence.isClosed { remove(fence.last) }
        // An example of frontmatter must not become the document's.
        if fence.open == 0, own.marker == nil, let first = content.first {
            let after = Array(content) + Array((fence.last + 1)..<max(fence.last + 1, min(index.count, fence.last + FrontmatterRule.maxLines)))
            let count = FrontmatterRule.lineCount(of: after.count) { line, buffer in
                let u = units(after[line]).prefix(buffer.count)
                _ = buffer.update(fromContentsOf: u)
                return u.count
            }
            if count > 0 { replace(first, 0..<0, with: [10]) }
        }
        // The code must not become a heading because of a line below it.
        let next = fence.last + 1
        guard fence.isClosed, next < index.count, index.isProse(next), head(next).depth == own.depth, !content.isEmpty else { return }
        let u = units(next), sign = u[u.trimmed(head(next).indent..<u.count)]
        func isUnderline(_ u: ArraySlice<UInt16>) -> Bool { !u.isEmpty && (u.allSatisfy { $0 == 45 } || u.allSatisfy { $0 == 61 }) }
        let end = units(content.last!)
        guard isUnderline(sign), !isUnderline(end[end.trimmed(head(content.last!).indent..<end.count)]) else { return }
        var line = fence.last - 1, isParagraph = false
        while line >= max(index.frontmatterLineCount, fence.open - 1_000) {
            defer { line -= 1 }
            if line == fence.open { continue }
            let h = head(line)
            if h.isBlank || h.depth != own.depth || h.startsBlock || (line < fence.open && !index.isProse(line)) { break }
            if line > 0, isTableHead(line - 1, inFence: true) { isParagraph = false; break }
            isParagraph = h.marker == nil && h.column < 4
            if h.marker != nil { break }
        }
        if isParagraph { insertEmptyLine(above: next) }
    }
}

// MARK: - Turning one kind of block into another

extension Draft {
    /// Unlike `toggling`, replaces a heading by a list and the other way round, and keeps what is around it as it was.
    /// Quotes can hold both, so they stay.
    func turning(into format: Format) -> TextChange? {
        guard format != .codeBlock else { return toggling(.codeBlock) }
        guard let now = activeFormats(), now.available.contains(format) else { return nil }
        guard format.rawValue < Format.quote.rawValue else {
            var draft = self
            if format == .quote { draft.toggleQuote(apart: true) } else { draft.toggleCallout(format, apart: true) }
            return draft.change(movesCaret: true)
        }
        let isOff = now.formats.contains(format)
        guard !isOff || Format.lists.contains(format) else { return nil }
        let lines = itemStarts
        let edges = Set(lines.flatMap { line in
            head(line).marker != nil ? [line, itemLines(line).upperBound] : heading(line).level > 0 ? [line, line + 1] : []
        })
        var draft = self
        if isOff { // a heading in the item stays one
            for line in lines { draft.removeMarker(line) }
        } else if Format.lists.contains(format) {
            for line in lines { draft.setHeading(line, 0) }
            draft.toggleList(format, canRemove: false)
        } else {
            for line in lines {
                draft.removeMarker(line)
                draft.setHeading(line, format.headingLevel)
            }
        }
        for line in edges.filter(draft.continuesParagraphAbove) { draft.insertEmptyLine(above: line) }
        draft.keepTablesApart(below: lines.filter { !edges.contains($0 + 1) })
        return draft.change(movesCaret: true)
    }

    /// The formats that all of the selected text has, and those that a command can change. Tables, HTML and underlined
    /// headings cannot become another kind of block, because a mark at the start of a line would break them.
    /// Nil when there is nothing to format.
    func activeFormats() -> (formats: Set<Format>, available: Set<Format>)? {
        let segments = segments(), callouts = Format.callouts.map(\.format)
        guard !segments.isEmpty else {
            guard selections.contains(where: { !$0.isCaret }) else { return nil }
            let runs = selections.map(lines).map(withoutBlankEdges)
            // Text in a fenced block has no other formats.
            if runs.allSatisfy({ run in fence(around: run.lowerBound).map { $0.last >= run.upperBound } ?? false }) { return ([.codeBlock], [.codeBlock]) }
            let marks = Set(runs.flatMap { $0 }.map(callout))
            guard marks.count == 1, let kind = marks.first ?? nil else { return nil }
            return ([kind], Set([.quote, .codeBlock] + callouts))
        }
        var active: Set<Format> = []
        for (format, kind) in [(Format.bold, InlineSpan.Kind.strong), (.italic, .emphasis), (.strikethrough, .strikethrough), (.code, .code)]
        where segments.allSatisfy({ isFormatted($0, kind) }) { active.insert(format) }
        if !segments.allSatisfy({ links($0).isEmpty }) { active.insert(.link) }
        let lines = itemStarts
        if !lines.isEmpty, lines.allSatisfy({ head($0).depth > 0 }) {
            let kinds = Set(quoteTops(lines).map(callout))
            if kinds.count == 1 { active.insert(kinds.first! ?? .quote) } // Quote makes plain quotes of a mixture first
        }
        let blocks = blocks(), fixed = blocks.tableRows.union(blocks.html).union(blocks.underlined)
        let canTurn = !lines.isEmpty && !selectedLines.contains(where: fixed.contains)
        let kinds = Set(lines.map { line -> Format? in
            let h = head(line)
            switch h.marker {
            case _? where h.isTask: return .task
            case .bullet: return .bulleted
            case .number: return .numbered
            case nil: return ([.body] + Format.headings)[heading(line).level]
            }
        })
        if canTurn, kinds.count == 1, let kind = kinds.first ?? nil { active.insert(kind) }
        var available: Set<Format> = [.bold, .italic, .code, .strikethrough, .link]
        if canTurn { available.formUnion([.body] + Format.headings + Format.lists) }
        if canTurn, let quotable = quotableLines {
            available.insert(.quote)
            if !areQuoted(quotable) || quoteTops(quotable).contains(where: { !isInItem($0) }) { available.formUnion(callouts) }
        }
        if selectedLines.first! >= index.frontmatterLineCount { available.insert(.codeBlock) }
        return (active, available)
    }

    /// Takes a line out of its list, and moves what was inside the item to the left with it.
    private mutating func removeMarker(_ line: Int) {
        let item = head(line)
        guard item.marker != nil else { return } // or `itemLines` would read on to the end
        let inside = itemLines(line).dropFirst()
        let first = inside.map { head($0, depth: item.depth) }.filter { !$0.isBlank && $0.column >= item.contentColumn }.map(\.column).min() ?? 0
        replace(line, item.indent..<item.body, with: [])
        shift(inside, of: item, by: item.column - (first < item.contentColumn + 4 ? first : item.contentColumn)) // 4 more is code, and stays code
    }

    /// In the same quote.
    private mutating func insertEmptyLine(above line: Int) {
        let quote = units(line)[..<head(line).quote]
        replace(line, 0..<0, with: quote[quote.lastIndex(of: 62).map { 0..<$0 + 1 } ?? 0..<0] + [10])
    }

    /// A table can follow a paragraph without an empty line, but not a paragraph in a list or quote that it is not in itself.
    private mutating func keepTablesApart(below lines: [Int]) {
        let own = Set(lines)
        for line in lines where !own.contains(line + 1) && isTableHead(line + 1) && continuesParagraphAbove(line + 1) {
            let above = head(line), table = head(line + 1)
            if table.depth < above.depth || table.column < above.contentColumn { insertEmptyLine(above: line + 1) }
        }
    }

    /// Whether GFM reads the line as part of the paragraph above, or as its underline.
    private func continuesParagraphAbove(_ line: Int) -> Bool { continuesParagraph(line, above: line - 1) }

    func continuesParagraph(_ line: Int, above other: Int) -> Bool {
        guard other >= 0, line < index.count, index.isProse(line), index.isProse(other) else { return false }
        let above = head(other), own = head(line)
        guard !above.isBlank, !own.isBlank, own.depth <= above.depth, !above.startsBlock, heading(other).level == 0 else { return false }
        if above.depth == 1, own.depth == 1, own.marker == nil, !own.startsBlock, callout(other) != nil { return false } // text belongs right below the mark
        return switch own.marker {
        case nil: !own.startsBlock || units(line)[own.indent] == 45
        case .bullet: false
        case .number(let n, _): n != 1 && above.marker == nil && above.column <= own.column
        }
    }
}

// MARK: - Inline formatting

struct InlineSpan: Equatable {
    enum Kind { case strong, emphasis, strikethrough, code, link, image }
    var kind: Kind
    var open: Range<Int>, close: Range<Int>
    var all: Range<Int> { open.lowerBound..<close.upperBound }
    var content: Range<Int> { open.upperBound..<close.lowerBound }

    /// The formatting in one line from `start` on, following cmark-gfm's rules for which delimiters pair up.
    static func find(in u: Units, from start: Int) -> [InlineSpan] {
        struct Run { var range: Range<Int>, char: UInt16, count: Int, canOpen: Bool, canClose: Bool }
        var spans: [InlineSpan] = [], runs: [Run] = [], brackets: [(at: Int, runs: Int, isImage: Bool, isActive: Bool)] = []

        func runEnd(_ i: Int) -> Int { u[i...].firstIndex { $0 != u[i] } ?? u.count }
        func run(_ range: Range<Int>) -> Run {
            // Like cmark-gfm, look past tildes for what is next to the run.
            let before = u[start..<range.lowerBound].last { $0 != 126 } ?? 32, after = u[range.upperBound...].first { $0 != 126 } ?? 32
            func isSpace(_ c: UInt16) -> Bool { c.isBlank || c == 160 }
            let opens = !isSpace(after) && (!after.isPunctuation || isSpace(before) || before.isPunctuation)
            let closes = !isSpace(before) && (!before.isPunctuation || isSpace(after) || after.isPunctuation)
            let isUnderscore = u[range.lowerBound] == 95
            return Run(range: range, char: u[range.lowerBound], count: range.count,
                       canOpen: opens && (!isUnderscore || !closes || before.isPunctuation),
                       canClose: closes && (!isUnderscore || !opens || after.isPunctuation))
        }
        /// Pairs up the runs from `first` on and forgets them.
        func pair(from first: Int) {
            var c = first
            var searched: [Int: Int] = [:] // where a search found no opener, by kind of closer: later ones stop there
            while c < runs.count {
                let closer = runs[c], kind = Int(closer.char) * 3 + closer.count % 3
                guard closer.canClose, !closer.range.isEmpty else { c += 1; continue }
                guard let o = (max(first, searched[kind] ?? 0)..<c).last(where: {
                    let r = runs[$0]
                    guard r.char == closer.char, r.canOpen, !r.range.isEmpty else { return false }
                    return !((r.canClose || closer.canOpen) && (r.count + closer.count) % 3 == 0 && r.count % 3 != 0)
                }) else { searched[kind] = c; c += 1; continue }
                if closer.char == 126, runs[o].count != closer.count { // these cancel each other out
                    for i in o...c { runs[i].range = 0..<0 }
                    continue
                }
                let opener = runs[o].range, n = closer.char == 126 ? closer.count : min(opener.count, closer.range.count, 2)
                spans.append(InlineSpan(kind: closer.char == 126 ? .strikethrough : n == 2 ? .strong : .emphasis,
                                        open: opener.upperBound - n..<opener.upperBound, close: closer.range.lowerBound..<closer.range.lowerBound + n))
                runs[o].range = opener.dropLast(n)
                runs[c].range = closer.range.dropFirst(n)
                for between in o + 1..<c { runs[between].range = 0..<0 }
            }
            runs.removeSubrange(first...)
        }
        func destinationEnd(_ paren: Int) -> Int? {
            var depth = 0, i = paren
            while i < u.count {
                if u[i] == 92 { i += 2; continue }
                if u[i] == 40 { depth += 1 } else if u[i] == 41 { depth -= 1 }
                i += 1
                guard depth == 0 else { continue }
                // An address cannot contain blanks, but a title may follow it.
                let inside = u[u.trimmed(paren + 1..<i - 1)], title = inside.drop { !$0.isBlank }.first { !$0.isBlank }
                return title == nil || inside.first == 60 || [34, 39, 40].contains(title) ? i : nil
            }
            return nil
        }

        var i = start
        while i < u.count {
            switch u[i] {
            case 92: i += 2
            case 96:
                let open = runEnd(i)
                var k = open, close: Range<Int>?
                while let next = u[k...].firstIndex(of: 96), close == nil {
                    k = runEnd(next)
                    if k - next == open - i { close = next..<k }
                }
                guard let close else { i = open; continue }
                // Blanks that only keep the content's own backticks apart from ours belong to the delimiters.
                let isPadded = close.lowerBound - open > 2 && u[open] == 32 && u[close.lowerBound - 1] == 32 && (u[open + 1] == 96 || u[close.lowerBound - 2] == 96)
                spans.append(InlineSpan(kind: .code, open: i..<open + (isPadded ? 1 : 0), close: close.lowerBound - (isPadded ? 1 : 0)..<close.upperBound))
                i = close.upperBound
            case 42, 95, 126:
                let end = runEnd(i)
                if u[i] != 126 || end - i < 3 { runs.append(run(i..<end)) }
                i = end
            case 91:
                brackets.append((i, runs.count, i > start && u[i - 1] == 33, true))
                i += 1
            case 93:
                guard let open = brackets.popLast(), open.isActive, i + 1 < u.count, u[i + 1] == 40, let end = destinationEnd(i + 1) else { i += 1; continue }
                pair(from: open.runs)
                spans.append(InlineSpan(kind: open.isImage ? .image : .link, open: open.at - (open.isImage ? 1 : 0)..<open.at + 1, close: i..<end))
                if !open.isImage { for b in brackets.indices where !brackets[b].isImage { brackets[b].isActive = false } } // links do not nest
                i = end
            default: i += 1
            }
        }
        pair(from: 0)
        return spans
    }
}

extension Draft {
    struct Segment { var selection: Int, line: Int, range: Range<Int>, cell: Range<Int>? }

    /// The selected text of each line and table cell, without markers, headings' number signs and blanks at the ends.
    /// `asTyped` leaves nothing but code out, because a bracket or quote can go around anything.
    func segments(asTyped: Bool = false) -> [Segment] {
        guard selections.contains(where: { !$0.isCaret }) else { return [] }
        let blocks = blocks()
        return selections.indices.flatMap { i -> [Segment] in
            let s = selections[i]
            guard !s.isCaret else { return [] }
            return lines(s).flatMap { line -> [Segment] in
                guard index.isProse(line), asTyped ? !blocks.code.contains(line) : blocks.isText(line) else { return [] }
                let u = units(line)
                let from = max(textStart(line), line == s.start.line ? s.start.offset : 0), to = line == s.end.line ? s.end.offset : u.count
                guard from < to else { return [] }
                let cells = !asTyped && blocks.tableRows.contains(line) ? cells(line) : nil
                return (cells ?? [from..<to]).compactMap { part in
                    let range = u.trimmed(part.clamped(to: from..<to))
                    return range.isEmpty ? nil : Segment(selection: i, line: line, range: range, cell: cells == nil ? nil : part)
                }
            }
        }
    }

    /// Where a line's inline text starts.
    private func textStart(_ line: Int) -> Int {
        let u = units(line), body = head(line).body
        let end = u[body...].firstIndex { $0 != 35 } ?? u.count
        return (1...6).contains(end - body) && end < u.count && u[end].isBlank ? end : body
    }

    private func spans(_ line: Int) -> [InlineSpan] { InlineSpan.find(in: units(line), from: textStart(line)) }

    private func word(_ line: Int, at offset: Int) -> Range<Int> {
        let u = units(line)
        var a = offset, b = offset
        while a > textStart(line), u[a - 1].isWord { a -= 1 }
        while b < u.count, u[b].isWord { b += 1 }
        return a..<max(a, b)
    }

    /// Grows a range until no other formatting is cut in half, because delimiters that cross do not work.
    private func balanced(_ range: Range<Int>, _ spans: [InlineSpan], for kind: InlineSpan.Kind) -> Range<Int> {
        var range = range, grew = true
        while grew {
            grew = false
            for s in spans where s.kind != kind && s.all.overlaps(range) && !range.contains(s.all) {
                if s.content.contains(range), s.kind != .code, s.kind != .image { continue }
                range = min(range.lowerBound, s.all.lowerBound)..<max(range.upperBound, s.all.upperBound)
                grew = true
            }
        }
        return range
    }

    private static func delimiter(_ kind: InlineSpan.Kind) -> Units {
        switch kind { case .strong: Units("**"); case .emphasis: Units("*"); case .strikethrough: Units("~~"); default: Units("`") }
    }

    private func canFormat(at caret: Point) -> Bool {
        guard index.isProse(caret.line), caret.offset >= textStart(caret.line), !(head(caret.line).isRule && units(caret.line).contains(45)) else { return false }
        // An empty pair alone on its line, as in `~~|~~`, looks like the start of a code block but has to come off again.
        guard isInnerCode(caret.line) else { return true }
        let u = units(caret.line), before = u[head(caret.line).body..<caret.offset]
        return !before.isEmpty && before.elementsEqual(u[caret.offset...]) && before.allSatisfy { $0 == 126 || $0 == 96 } && (caret.line == 0 || !isInnerCode(caret.line - 1))
    }

    private mutating func toggle(_ kind: InlineSpan.Kind) {
        var segments = segments()
        if selections.count == 1, selections[0].isCaret {
            let caret = selections[0].start
            guard canFormat(at: caret) else { return }
            guard let range = rangeAtCaret(kind, caret) else { return }
            segments = [Segment(selection: 0, line: caret.line, range: range, cell: nil)]
        }
        let isOn = segments.allSatisfy { isFormatted($0, kind) }
        // From the end, so that earlier segments of the same line stay where they are.
        for s in segments.reversed() {
            if isOn || !isFormatted(s, kind) { set(kind, !isOn, s) }
        }
    }

    /// Adds or removes formatting so that GFM sees exactly that change.
    ///
    /// GFM does not accept delimiters between a word and punctuation, as in `a**.**b`. There the range grows to the
    /// words around it. If nothing helps, the line stays as it is rather than showing stray stars in the preview.
    private mutating func set(_ kind: InlineSpan.Kind, _ isOn: Bool, _ s: Segment) {
        let u = units(s.line), start = textStart(s.line), selected = selections
        /// The text without delimiters, and which of it has the format.
        func appearance() -> (text: Units, offsets: [Int], isOn: [Bool]) {
            let u = units(s.line), spans = spans(s.line)
            var isMark = [Bool](repeating: false, count: u.count), isOn = isMark
            for t in spans {
                for i in t.open { isMark[i] = true }
                for i in t.close { isMark[i] = true }
                if t.kind == kind { for i in t.content { isOn[i] = true } }
            }
            let offsets = u.indices.filter { !isMark[$0] && !u[$0].isBlank }
            return (offsets.map { u[$0] }, offsets, offsets.map { isOn[$0] })
        }
        let old = appearance()
        func grown(_ range: Range<Int>, over isPart: (UInt16) -> Bool) -> Range<Int> {
            var (a, b) = (range.lowerBound, range.upperBound)
            while a > max(start, s.cell?.lowerBound ?? 0), isPart(u[a - 1]) { a -= 1 }
            while b < s.cell?.upperBound ?? u.count, isPart(u[b]) { b += 1 }
            return a..<b
        }
        let toWords = grown(s.range) { !$0.isBlank && !$0.isPunctuation }, toBlanks = grown(s.range) { !$0.isBlank }
        for range in [s.range, toWords, toBlanks] {
            var attempt = s
            attempt.range = range
            widen(s, to: range)
            let target = isOn ? add(kind, attempt) : remove(kind, attempt)
            let new = appearance()
            // Marks inside code are text, so for code the text may change.
            if kind == .code ? !isOn || new.isOn.count { $0 } >= old.offsets.count(where: target.contains)
                : new.text == old.text && zip(old.offsets, zip(old.isOn, new.isOn)).allSatisfy({ $1.1 == (target.contains($0) ? isOn : $1.0) }) { return }
            changed[s.line] = u
            selections = selected
        }
    }

    /// The text a caret stands for. Nil when the caret was dealt with here, because there is no word to format.
    private mutating func rangeAtCaret(_ kind: InlineSpan.Kind, _ caret: Point) -> Range<Int>? {
        if let end = spans(caret.line).first(where: { $0.kind == kind && $0.close.lowerBound == caret.offset }) { // done typing bold text
            selections[0].start.offset = end.close.upperBound
            return nil
        }
        let word = word(caret.line, at: caret.offset)
        guard word.isEmpty else { return word }
        if let marked = textOfMarks(at: caret) {
            selections[0].start.offset = min(max(caret.offset, marked.lowerBound), marked.upperBound)
            return marked
        }
        let u = units(caret.line), d = Self.delimiter(kind)
        // An empty pair. `**|**` is one for bold but not for italic, and `***|***` is one for both.
        let run = u[..<caret.offset].reversed().prefix { $0 == d[0] }.count
        if run == u[caret.offset...].prefix(while: { $0 == d[0] }).count, kind == .emphasis ? run % 2 == 1 : run >= d.count {
            replace(caret.line, caret.offset - d.count..<caret.offset + d.count, with: [])
            selections[0].start.offset = caret.offset - d.count
        } else {
            replace(caret.line, caret.offset..<caret.offset, with: d + d)
            selections[0].start.offset = caret.offset + d.count
        }
        return nil
    }

    /// The next word for a caret at opening marks, as in `*|*bold**`, and the last one for closing marks.
    private func textOfMarks(at caret: Point) -> Range<Int>? {
        var found: [(content: Range<Int>, edge: Int)] = []
        for s in spans(caret.line) {
            if s.kind == .link || s.kind == .image { // new marks would break it
                if s.all.lowerBound < caret.offset, caret.offset < s.all.upperBound, !(s.content.lowerBound...s.content.upperBound).contains(caret.offset) { return s.all }
            } else if s.open.contains(caret.offset) || s.open.contains(caret.offset - 1) {
                found.append((s.content, s.content.lowerBound))
            } else if s.close.contains(caret.offset - 1) {
                found.append((s.content, s.content.upperBound))
            }
        }
        guard let innermost = found.min(by: { $0.content.count < $1.content.count }) else { return nil }
        let word = word(caret.line, at: innermost.edge)
        return word.isEmpty ? innermost.content : word
    }

    private func isFormatted(_ s: Segment, _ kind: InlineSpan.Kind) -> Bool {
        let u = units(s.line), spans = spans(s.line)
        let text = balanced(s.range, spans, for: kind).filter { i in
            !u[i].isBlank && !spans.contains { $0.open.contains(i) || $0.close.contains(i) }
        }
        return !text.isEmpty && text.allSatisfy { i in spans.contains { $0.kind == kind && $0.content.contains(i) } }
    }

    /// Selects what a command really worked on, so that applying it again reverses it.
    private mutating func widen(_ s: Segment, to range: Range<Int>) {
        guard !selections[s.selection].isCaret, range != s.range else { return }
        if selections[s.selection].start.line == s.line { selections[s.selection].start.offset = min(selections[s.selection].start.offset, range.lowerBound) }
        if selections[s.selection].end.line == s.line { selections[s.selection].end.offset = max(selections[s.selection].end.offset, range.upperBound) }
    }

    /// Joins up with the same formatting next to the range, so that `**a** b` becomes `**a b**`.
    private mutating func add(_ kind: InlineSpan.Kind, _ s: Segment) -> Range<Int> {
        let u = units(s.line), spans = spans(s.line), range = balanced(s.range, spans, for: kind)
        widen(s, to: range)
        let joined = spans.filter { t in
            guard t.kind == kind else { return false }
            if t.all.overlaps(range) { return true }
            let gap = t.all.upperBound <= range.lowerBound ? t.all.upperBound..<range.lowerBound : range.upperBound..<t.all.lowerBound
            return u[gap].allSatisfy(\.isBlank)
        }
        let from = min(range.lowerBound, joined.map(\.all.lowerBound).min() ?? .max), to = max(range.upperBound, joined.map(\.all.upperBound).max() ?? 0)
        var open = joined.first.map { Units(u[$0.open]) } ?? Self.delimiter(kind), close = open
        if kind == .code {
            let content = (from..<to).filter { i in !joined.contains { $0.open.contains(i) || $0.close.contains(i) } }.map { u[$0] }
            let longest = content.split { $0 != 96 }.map(\.count).max() ?? 0
            let pad: Units = content.first == 96 || content.last == 96 ? [32] : []
            open = Units(repeating: 96, count: longest + 1) + pad
            close = pad + Units(repeating: 96, count: longest + 1)
        }
        var edits = joined.flatMap { [($0.open, Units()), ($0.close, Units())] }
        func put(_ new: Units, at offset: Int, over old: Range<Int>?) {
            if let old, Units(u[old]) == new { edits.removeAll { $0.0 == old } } else { edits.append((offset..<offset, new)) }
        }
        put(open, at: from, over: joined.first { $0.open.lowerBound == from }?.open)
        put(close, at: to, over: joined.first { $0.close.upperBound == to }?.close)
        apply(edits, to: s.line)
        return range
    }

    /// Leaves the same formatting on what surrounds the range, so that `**a b**` becomes `**a** b`.
    private mutating func remove(_ kind: InlineSpan.Kind, _ s: Segment) -> Range<Int> {
        let u = units(s.line), spans = spans(s.line)
        var range = balanced(s.range, spans, for: kind)
        let removed = spans.filter { $0.kind == kind && $0.all.overlaps(range) }
        for inner in spans where inner.kind != kind && inner.all.overlaps(range) && removed.contains(where: { $0.content.contains(inner.all) }) {
            range = min(range.lowerBound, inner.all.lowerBound)..<max(range.upperBound, inner.all.upperBound)
        }
        widen(s, to: range)
        var edits: [(Range<Int>, Units)] = []
        for t in removed {
            let left = u.trimmed(t.content.lowerBound..<max(t.content.lowerBound, range.lowerBound))
            let right = u.trimmed(min(t.content.upperBound, range.upperBound)..<t.content.upperBound)
            edits.append(left.isEmpty ? (t.open, []) : (left.upperBound..<left.upperBound, Units(u[t.close])))
            edits.append(right.isEmpty ? (t.close, []) : (right.lowerBound..<right.lowerBound, Units(u[t.open])))
        }
        apply(edits, to: s.line)
        return range
    }

    /// Edits in the line's current offsets. Where two start together, the insertion comes first in the text.
    private mutating func apply(_ edits: [(Range<Int>, Units)], to line: Int) {
        for (range, new) in edits.sorted(by: { ($0.0.lowerBound, $0.0.upperBound) < ($1.0.lowerBound, $1.0.upperBound) }).reversed() {
            replace(line, range, with: new)
        }
    }

    /// The links that a segment touches.
    private func links(_ s: Segment) -> [InlineSpan] {
        spans(s.line).filter { $0.kind == .link && ($0.all.overlaps(s.range) || ($0.open.lowerBound < s.range.lowerBound && s.range.upperBound < $0.close.upperBound)) }
    }

    private mutating func toggleLink() {
        var segments = segments()
        if selections.count == 1, selections[0].isCaret {
            let caret = selections[0].start
            guard canFormat(at: caret) else { return }
            segments = [Segment(selection: 0, line: caret.line, range: word(caret.line, at: caret.offset), cell: nil)]
        }
        let removing = segments.contains { !links($0).isEmpty }
        for s in segments.reversed() {
            let u = units(s.line)
            if removing {
                for link in links(s).reversed() {
                    // A link without text still has an address worth keeping.
                    let kept = link.content.isEmpty ? link.close.lowerBound + 2..<link.close.upperBound - 1 : link.content
                    replace(s.line, kept.upperBound..<link.close.upperBound, with: [])
                    replace(s.line, link.open.lowerBound..<kept.lowerBound, with: [])
                    if segments.count == 1 {
                        let start = Point(line: s.line, offset: link.open.lowerBound), end = Point(line: s.line, offset: link.open.lowerBound + kept.count)
                        selections[s.selection] = Selection(start: start, end: end, isCaret: kept.isEmpty)
                    }
                }
                continue
            }
            let range = s.range.isEmpty ? s.range : balanced(s.range, spans(s.line), for: .link)
            let isAddress = LinkAddress(String(decoding: u[range], as: UTF16.self)) != nil
            replace(s.line, range.upperBound..<range.upperBound, with: Units(isAddress ? ")" : "]()"))
            replace(s.line, range.lowerBound..<range.lowerBound, with: Units(isAddress ? "[](" : "["))
            if segments.count == 1 {
                let caret = Point(line: s.line, offset: isAddress || range.isEmpty ? range.lowerBound + 1 : range.upperBound + 3)
                selections[s.selection] = Selection(start: caret, end: caret, isCaret: true)
            }
        }
    }
}

/// Text that is a web or mail address and nothing else.
struct LinkAddress {
    /// Written so that nothing in it can end the link, or the table cell around it, early.
    let destination: Units
    /// Copied without `mailto:`.
    private(set) var isPlainMail = false

    /// Also takes me@example.com, as people copy it. Not icon@2x.png, which is a file.
    init?(pasted text: String) {
        let mail = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isPlainMail(mail) else { self.init(text); return }
        self.init("mailto:" + mail)
        isPlainMail = true
    }

    static func isPlainMail(_ text: String) -> Bool {
        text.utf16.count < 255 && text.wholeMatch(of: /[A-Za-z0-9._+'\-]+@(?![0-9]x\.)(?:[A-Za-z0-9](?:[A-Za-z0-9\-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,}/) != nil
    }

    init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines), lower = text.prefix(8).lowercased()
        guard let scheme = ["https://", "http://", "mailto:"].first(where: lower.hasPrefix), text.count > scheme.count,
              !text.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }) else { return nil }
        var depth = 0, isBalanced = true
        for c in text.utf16 where c == 40 || c == 41 {
            depth += c == 40 ? 1 : -1
            if depth < 0 { isBalanced = false }
        }
        var escapes = ["<": "%3C", ">": "%3E", "|": "%7C", "\\": "%5C"]
        if !isBalanced || depth != 0 { escapes.merge(["(": "%28", ")": "%29"]) { $1 } }
        destination = Units(text.map { escapes[String($0)] ?? String($0) }.joined())
    }
}

extension Draft {
    /// Makes the selected text a link. With an address the caret goes behind the link, without one to where the
    /// address belongs. Nil where a link makes no sense: in code, in or around another link, in a tag or a link definition.
    func linking(to address: LinkAddress? = nil) -> TextChange? {
        guard selections.count == 1, lines(selections[0]).count == 1, // a triple click also selects the newline
              case let segments = segments(), segments.count == 1, let s = segments.first else { return nil }
        let u = units(s.line), spans = spans(s.line), before = Units(u[..<s.range.lowerBound])
        let isTaken = spans.contains {
            switch $0.kind {
            case .link: $0.all.overlaps(s.range)
            case .image: $0.all.overlaps(s.range) && !s.range.contains($0.all)
            case .code: $0.all.contains(s.range) && $0.all != s.range
            default: false
            }
        }
        let next = s.range.upperBound < u.count ? u[s.range.upperBound] : 32
        let body = head(s.line).body, text = String(decoding: u[s.range], as: UTF16.self).trimmingCharacters(in: ["<", ">"])
        let finishesLink = next == 40 || next == 91 || (next == 58 && s.range.lowerBound == body)
        guard address == nil ? !finishesLink : LinkAddress(text) == nil, address?.isPlainMail != true || !LinkAddress.isPlainMail(text), !isTaken,
              !before.ends(with: Units("=")), !before.ends(with: Units("=\"")), !before.ends(with: Units("='")),
              !(before[before.trimmed(body..<before.count)].ends(with: Units("]:")) && before[body] == 91 && before[body + 1] != 94) // [^1]: holds text
        else { return nil }

        let range = balanced(s.range, spans, for: .link)
        var draft = self
        draft.replace(s.line, range.upperBound..<range.upperBound, with: Units("](") + (address?.destination ?? []) + Units(")"))
        draft.replace(s.line, range.lowerBound..<range.lowerBound, with: Units("["))
        guard let link = draft.spans(s.line).first(where: { $0.kind == .link && $0.open.lowerBound == range.lowerBound }),
              link.content.count == range.count else { return nil } // such as a lone bracket in the text
        let caret = Point(line: s.line, offset: address == nil ? link.close.upperBound - 1 : link.close.upperBound)
        draft.selections = [Selection(start: caret, end: caret, isCaret: true)]
        return draft.change()
    }
}

private extension Collection where Element == UInt16 {
    func ends(with other: Units) -> Bool { suffix(other.count).elementsEqual(other) }
}
