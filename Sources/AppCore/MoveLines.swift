import AppKit
import Frontmatter
import SourceHighlighting

// MARK: - Moving lines up and down

extension Draft {
    /// How many quotes something is in, and where the text of the list item around it starts.
    private struct Level { var depth: Int, column: Int }

    /// Moves the selected lines past what is next to them. Nil when they cannot go further.
    ///
    /// What belongs together stays together: list items with everything in them, code blocks with their fences, tables
    /// and quotes. Nothing leaves the item, quote or code block that it is in, or becomes part of another.
    func movingLines(down: Bool) -> TextChange? {
        var first = Int.max, last = -1
        for s in selections.map(lines).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            guard last < 0 || s.lowerBound <= last + 1 else { return nil } // apart from each other
            (first, last) = (min(first, s.lowerBound), max(last, s.upperBound))
        }
        guard first >= index.frontmatterLineCount, last <= end else { return nil }

        if let code = codeLines(around: first), code.content.contains(first), code.content.contains(last) {
            let next = down ? last + 1 : first - 1
            return code.content.contains(next) && next <= end ? moving(first...last, to: down ? next + 1 : next) : nil
        }
        if let table = tableRows(around: first), table.contains(last), table != first...last { return movingRows(down: down) }
        guard let (lines, level, isItems) = movable(first...last) else { return nil }
        if isItems {
            let above = sibling(of: lines, level, below: false), below = sibling(of: lines, level, below: true)
            if let next = down ? below : above { return exchanging(lines, next) }
            // An item stays in its list, but the whole list can move.
            guard above == nil, below == nil else { return nil }
        }
        return passing(lines, level, down: down)
    }

    /// The last line that can move. The empty one after a final newline stays there.
    private var end: Int { index.count - (index.count > 1 && index.start(of: index.count - 1) == index.length ? 2 : 1) }

    private func movingRows(down: Bool) -> TextChange? {
        var draft = self
        if selections.count == 1, let s = selections.first, s.isCaret, let cell = cells(s.start.line, trimmed: false).first { // the caret can be before the first bar
            draft.selections[0].start.offset = max(cell.lowerBound, s.start.offset)
            draft.selections[0].end = draft.selections[0].start
        }
        return draft.applying(down ? .moveRowDown : .moveRowUp)
    }

    // MARK: What belongs together

    /// The lines with everything that has to come along.
    private func movable(_ selected: ClosedRange<Int>) -> (lines: ClosedRange<Int>, level: Level, isItems: Bool)? {
        var first = selected.lowerBound, last = selected.upperBound
        let code = blocks().code
        while true {
            let before = first...last
            for line in [first, last] {
                let code = codeLines(around: line)
                guard code?.isClosed != false else { return nil } // an open fence takes in all below it
                let whole = code?.all ?? tableRows(around: line) ?? underlined(line) ?? line...line
                (first, last) = (min(first, whole.lowerBound), max(last, whole.upperBound))
            }

            let heads = (first...last).map { index.isProse($0) ? head($0) : head($0, depth: 0) }, texts = heads.filter { !$0.isBlank }
            var depth = (texts.isEmpty ? heads : texts).map(\.depth).min()!
            // A whole quote moves like anything else at its place.
            while depth > 0, quoteDepth(first - 1) < depth, quoteDepth(last + 1) < depth { depth -= 1 }
            // Empty lines are where the text below them is.
            let text = (first...max(last, min(end, last + 100))).first { !head($0, depth: depth).isBlank } ?? first
            let own = item(above: text, depth: depth, column: head(text, depth: depth).column)

            var line = first, isItems = !texts.isEmpty, leavesItem = false
            while line <= last, !leavesItem {
                let h = head(line, depth: depth)
                defer { line += 1 }
                if h.isBlank || index.isFenced(line) { isItems = isItems && h.isBlank; continue }
                if let own, h.column < own.column { leavesItem = true; continue }
                if !index.isProse(line) { isItems = false; continue }
                if h.marker != nil, head(line).depth == depth, !code.contains(line) || opensFence(line) {
                    let inside = itemLines(line)
                    last = max(last, inside.upperBound - 1)
                    line = inside.upperBound - 1
                } else {
                    isItems = false
                }
            }
            if leavesItem { first = own!.line }
            guard first...last == before else { continue }
            if isItems {
                while head(first, depth: depth).isBlank { first += 1 }
                while head(last, depth: depth).isBlank { last -= 1 }
            }
            return (first...last, Level(depth: depth, column: own?.column ?? 0), isItems)
        }
    }

    /// What the line is part of, seen from this level. Nil when it is outside of it.
    private func unit(at line: Int, _ level: Level) -> ClosedRange<Int>? {
        guard line >= index.frontmatterLineCount, line <= end else { return nil }
        let code = codeLines(around: line)
        var all = code?.all ?? line...line
        if index.isProse(line), quoteDepth(line) > level.depth {
            var first = all.lowerBound, last = all.upperBound
            while quoteDepth(first - 1) > level.depth { first -= 1 }
            while quoteDepth(last + 1) > level.depth { last += 1 }
            all = first...last
        }
        var top = all.lowerBound
        guard head(top, depth: level.depth).depth == level.depth else { return nil }
        if head(top, depth: level.depth).isBlank { return all }
        while let item = item(above: top, depth: level.depth, column: head(top, depth: level.depth).column), item.column > level.column { top = item.line }
        guard head(top, depth: level.depth).column >= level.column else { return nil }
        if startsItem(top, level) {
            let inside = itemLines(top)
            if inside.contains(line) { return top...max(all.upperBound, inside.upperBound - 1) }
        }
        if code?.isClosed == false, all == code?.all { return nil }
        return all.count > 1 ? all : tableRows(around: line) ?? underlined(line) ?? all
    }

    /// `tableLines` reads up to the next empty line, which can be far away. Tables have bars.
    private func tableRows(around line: Int) -> ClosedRange<Int>? {
        var bar = line
        while bar > line - 100, isText(bar), !units(bar).contains(124) { bar -= 1 }
        return bar >= index.frontmatterLineCount && bar <= end && units(bar).contains(124) ? tableLines(around: line) : nil
    }

    private func startsItem(_ line: Int, _ level: Level) -> Bool {
        index.isProse(line) && head(line).marker != nil && head(line).depth == level.depth && (!isInnerCode(line) || opensFence(line))
    }

    private func opensFence(_ line: Int) -> Bool { codeLines(around: line).map { $0.all.lowerBound == line && !$0.content.contains(line) } ?? false }

    /// The next item of the list, also after empty lines.
    private func sibling(of lines: ClosedRange<Int>, _ level: Level, below: Bool) -> ClosedRange<Int>? {
        var line = below ? lines.upperBound + 1 : lines.lowerBound - 1
        while line >= index.frontmatterLineCount, line <= end, index.isProse(line), head(line).isBlank, head(line).depth == level.depth { line += below ? 1 : -1 }
        return unit(at: line, level).flatMap { startsItem($0.lowerBound, level) ? $0 : nil }
    }

    private func quoteDepth(_ line: Int) -> Int { line >= index.frontmatterLineCount && line <= end && index.isProse(line) ? head(line).depth : 0 }

    // MARK: What must not be next to each other

    /// Whether `below` would become part of what `above` is in, or change what it is.
    private func joins(_ above: Int, _ below: Int) -> Bool {
        guard above >= index.frontmatterLineCount, above <= end, below >= index.frontmatterLineCount, below <= end, index.isProse(below) else { return false }
        guard isText(above) || tableRows(around: above) != nil else { return false }
        let start = paragraphStart(above), a = head(start), b = head(below), column = textColumn(start)
        if b.isBlank { return false }
        if underlines(below, above) { return true }
        let isInside = a.depth > b.depth || (a.depth == b.depth && column > b.column)
        if let marker = b.marker { return marker != marker.first && !isInside && a.marker == nil } // GFM reads it as text
        guard !b.startsBlock else { return false }
        if isInside || underlined(below) != nil || b.column >= column + 4 { return !isInnerCode(above) }
        return tableRows(around: above) != nil
    }

    /// The same for lines with empty ones between them: an item goes on with whatever is indented far enough.
    private func takesIn(_ above: Int, _ below: Int) -> Bool {
        guard above >= index.frontmatterLineCount, below <= end else { return false }
        let b = index.isProse(below) ? head(below) : head(below, depth: 0), start = paragraphStart(above), a = head(start), own = textColumn(start)
        guard a.depth == b.depth else { return false }
        let column = own <= b.column && index.isProse(above) ? own : itemColumn(above: start, depth: b.depth, column: b.column)
        return column > itemColumn(above: below, depth: b.depth, column: b.column)
    }

    /// Whether a paragraph can go on below the line, going by the line alone.
    private func isText(_ line: Int) -> Bool {
        guard line >= index.frontmatterLineCount, line <= end, index.isProse(line) else { return false }
        let h = head(line)
        return !h.isBlank && !h.startsBlock
    }

    /// Text may go on in an item or quote without being indented or marked, so only the first line tells.
    private func paragraphStart(_ line: Int) -> Int {
        var start = line
        while start > line - 1_000, isText(start), head(start).marker == nil, isText(start - 1), head(start - 1).depth >= head(start).depth { start -= 1 }
        return start
    }

    /// Where the text starts in the list item that the line is in.
    private func textColumn(_ line: Int) -> Int {
        let h = head(line)
        return h.marker != nil ? h.contentColumn : itemColumn(above: line, depth: h.depth, column: h.column)
    }

    /// Whether `sign`, a line of dashes or equals signs, would make the text a heading.
    private func underlines(_ sign: Int, _ text: Int) -> Bool {
        let u = units(sign), b = head(sign), marks = u[u.trimmed(b.quote..<u.count)]
        guard let c = marks.first, c == 45 || c == 61, marks.allSatisfy({ $0 == c }), isText(text) else { return false }
        let start = paragraphStart(text), column = textColumn(start)
        return head(start).depth == b.depth && (column..<column + 4).contains(b.column)
    }

    /// The heading with a line below it that the line is in.
    private func underlined(_ line: Int) -> ClosedRange<Int>? {
        var sign = line
        while sign < line + 1_000, sign <= end, index.isProse(sign) {
            if sign > index.frontmatterLineCount, underlines(sign, sign - 1) { return tableRows(around: sign - 1) == nil ? paragraphStart(sign - 1)...sign : nil }
            guard isText(sign), sign == line || head(sign).marker == nil else { return nil }
            sign += 1
        }
        return nil
    }

    // MARK: Moving

    /// Goes on until the lines fit between their new neighbours.
    private func passing(_ lines: ClosedRange<Int>, _ level: Level, down: Bool) -> TextChange? {
        let first = lines.lowerBound, last = lines.upperBound, near = down ? last + 1 : first - 1
        func isEmpty(_ line: Int) -> Bool { index.isProse(line) && head(line).isBlank }
        let top = lines.first { !isEmpty($0) }, bottom = lines.last { !isEmpty($0) }
        /// The first line with text from here on, without those that move.
        func text(from line: Int, _ step: Int) -> Int {
            var line = line
            while line >= index.frontmatterLineCount, line <= end, lines.contains(line) || isEmpty(line) { line += step }
            return line
        }
        /// Whether the lines, put between these two, would get into an item above or take in what is below.
        func mix(_ above: Int, _ below: Int) -> Bool {
            guard let top, let bottom else { return takesIn(text(from: above, -1), text(from: below, 1)) }
            return takesIn(text(from: above, -1), top) || takesIn(bottom, text(from: below, 1))
        }
        // The lines on both sides meet.
        guard !takesIn(text(from: first - 1, -1), text(from: last + 1, 1)),
              down ? !joins(first - 1, near) || joins(first - 1, first) : !joins(near, last + 1) || joins(last, last + 1) else { return nil }
        var next = near
        while let unit = unit(at: next, level) {
            let far = down ? unit.upperBound : unit.lowerBound
            next = down ? far + 1 : far - 1
            let (above, below) = down ? (far, next) : (next, far)
            if !joins(above, first), !joins(last, below), !mix(above, below) { return moving(lines, to: below) }
        }
        // At the end, an empty line keeps them apart.
        let (above, below) = down ? (next - 1, next) : (next, next + 1)
        guard next != near, !(down ? joins(last, below) : joins(above, first)), !mix(above, below) else { return nil }
        let quote = units(first).prefix(head(first, depth: level.depth).quote)
        return moving(lines, to: below, apart: Units(quote.reversed().drop(while: \.isBlank).reversed()))
    }

    /// Exchanges list items. If their numbers counted up, they still do.
    private func exchanging(_ lines: ClosedRange<Int>, _ other: ClosedRange<Int>) -> TextChange? {
        func items(_ lines: ClosedRange<Int>) -> [Int] {
            var items: [Int] = [], line = lines.lowerBound
            while line <= lines.upperBound {
                if head(line).marker == nil { line += 1 } else { items.append(line); line = itemLines(line).upperBound }
            }
            return items
        }
        let (above, below) = other.lowerBound < lines.lowerBound ? (other, lines) : (lines, other)
        let old = items(above) + items(below), new = items(below) + items(above), markers = old.map { head($0).marker! }
        var draft = self
        if zip(markers, markers.dropFirst()).allSatisfy({ $1 == $0.next && $1 != $0 }) {
            for (line, marker) in zip(new, markers) where head(line).marker != marker { draft.move(line, to: head(line).column, marker) }
        }
        let gap = Array(above.upperBound + 1..<below.lowerBound)
        return draft.arranging(Array(below) + gap + Array(above), moved: lines)
    }

    /// Moves the lines to before `target`.
    private func moving(_ lines: ClosedRange<Int>, to target: Int, apart: Units? = nil) -> TextChange? {
        let gap: [Int?] = apart == nil ? [] : [nil]
        return arranging(target > lines.upperBound ? Array(lines.upperBound + 1..<target) + gap + Array(lines) : Array(lines) + gap + Array(target..<lines.lowerBound), moved: lines, emptyLine: apart ?? [])
    }

    /// Puts neighbouring lines in this order, where nil is a new empty line. The selection goes with the moved ones.
    private func arranging(_ order: [Int?], moved: ClosedRange<Int>, emptyLine: Units = []) -> TextChange? {
        let all = order.compactMap { $0 }, first = all.min()!, last = all.max()!, start = index.start(of: first)
        var text: Units = [], places: [Int: Int] = [:]
        for (i, line) in order.enumerated() {
            if i > 0 { text.append(10) }
            if let line { places[line] = start + text.count }
            text += line.map(units) ?? emptyLine
        }
        // Lines must not become frontmatter, and a dash line above must not end it.
        if first < FrontmatterRule.maxLines {
            let lines = text.split(separator: 10, omittingEmptySubsequences: false), added = lines.count - all.count
            let count = FrontmatterRule.lineCount(of: index.count + added) { line, buffer in
                let u = line < first ? units(line)[...] : line < first + lines.count ? lines[line - first] : units(line - added)[...]
                _ = buffer.update(fromContentsOf: u.prefix(buffer.count))
                return min(u.count, buffer.count)
            }
            guard count == index.frontmatterLineCount else { return nil }
        }
        let range = NSRange(location: start, length: index.contentEnd(of: last) - start), length = index.length - range.length + text.count
        func location(_ p: Point) -> Int {
            if p.line < moved.lowerBound { return places[moved.lowerBound]! }
            if let place = moved.contains(p.line) ? places[p.line] : nil { return place + p.offset }
            return min(length, places[moved.upperBound]! + units(moved.upperBound).count + 1) // the newline is selected too
        }
        return TextChange(edits: [.init(range: range, text: String(decoding: text, as: UTF16.self))], selections: selections.map {
            let from = location($0.start)
            return NSRange(location: from, length: $0.isCaret ? 0 : max(0, location($0.end) - from))
        })
    }
}

extension SourceTextView {
    @objc func moveLineUp(_ sender: Any?) { moveLines(down: false) }
    @objc func moveLineDown(_ sender: Any?) { moveLines(down: true) }

    func canMoveLines(down: Bool) -> Bool { isEditable && !hasMarkedText() && draft?.movingLines(down: down) != nil }

    private func moveLines(down: Bool) {
        guard edit({ $0.movingLines(down: down) }) else { return }
        let moved = selectedRange()
        scrollRangeToVisible(NSRange(location: down ? max(moved.location, moved.upperBound - 1) : moved.location, length: 0))
    }
}
