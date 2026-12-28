import Foundation
import SourceHighlighting

/// Lines whose text GFM reads as one, so that formatting can go on from one to the next: a paragraph, a heading or a table cell.
struct Paragraph {
    var first: Int
    /// Where the text starts in each line, after quote marks, indentation, list markers and number signs.
    var starts: [Int]
    /// The number of the table cell in its row.
    var cell: Int?
    /// Goes on beyond the lines that were read, so nobody knows which of its marks belong together.
    var isCut = false

    var lines: ClosedRange<Int> { first...first + starts.count - 1 }
}

/// A paragraph's text with a blank in place of each line break, and the formatting in it.
struct Prose {
    struct Look: OptionSet {
        var rawValue: UInt8
        /// Not text: a delimiter, an address, a tag or the backslash of a line break.
        static let mark = Look(rawValue: 1)
        init(rawValue: UInt8) { self.rawValue = rawValue }
        init(_ kind: InlineSpan.Kind) {
            switch kind { case .strong: rawValue = 2; case .emphasis: rawValue = 4; case .strikethrough: rawValue = 8; case .code: rawValue = 16; case .link: rawValue = 32; case .image: rawValue = 64; case .verbatim: rawValue = 128 }
        }
    }

    let units: Units
    /// Where the text of each line starts in `units`, one after the line break.
    let lineStarts: [Int]
    let spans: [InlineSpan]
    /// How each unit looks in the preview.
    let looks: [Look]

    init(_ units: Units, lineStarts: [Int]) {
        (self.units, self.lineStarts, spans) = (units, lineStarts, InlineSpan.find(in: units))
        var looks = [Look](repeating: [], count: units.count)
        for s in spans {
            for i in s.content { looks[i].formUnion(Look(s.kind)) }
            for i in s.open { looks[i].insert(.mark) }
            for i in s.close { looks[i].insert(.mark) }
        }
        for start in lineStarts.dropFirst() where Self.endsInBackslash(units[..<(start - 1)]) && !looks[start - 2].contains(Look(.code)) { looks[start - 2].insert(.mark) }
        self.looks = looks
    }

    /// One that is not escaped itself, which makes a line break.
    static func endsInBackslash(_ u: ArraySlice<UInt16>) -> Bool { !u.reversed().prefix { $0 == 92 }.count.isMultiple(of: 2) }

    /// The number of the line that an offset is in, counted from the paragraph's first one.
    func line(at offset: Int) -> Int {
        var low = 0, high = lineStarts.count
        while high - low > 1 {
            let middle = (low + high) / 2
            if lineStarts[middle] <= offset { low = middle } else { high = middle }
        }
        return low
    }

    /// A line's text, without the line break.
    func text(ofLine line: Int) -> Range<Int> { lineStarts[line]..<(line + 1 < lineStarts.count ? lineStarts[line + 1] - 1 : units.count) }

    /// The part of a range in each of its lines, without blanks at the ends and what makes a line break.
    func parts(of range: Range<Int>) -> [Range<Int>] {
        (line(at: range.lowerBound)...line(at: range.upperBound)).compactMap { line in
            let part = withoutBreak(units.trimmed(range.clamped(to: text(ofLine: line))))
            return part.isEmpty ? nil : part
        }
    }

    /// Without the backslash of a line break at the end.
    func withoutBreak(_ range: Range<Int>) -> Range<Int> {
        !range.isEmpty && breaksLine(range.upperBound - 1) ? units.trimmed(range.dropLast()) : range
    }

    /// Whether this is the backslash of a line break.
    func breaksLine(_ i: Int) -> Bool {
        guard i < units.count, units[i] == 92, looks[i].contains(.mark), case let line = line(at: i) else { return false }
        return line + 1 < lineStarts.count && i == lineStarts[line + 1] - 2
    }

    /// Whether the character has a backslash of its own, which must stay with it.
    private func isEscaped(_ i: Int) -> Bool { i > 0 && i < units.count && units[i].isPunctuation && !looks[i].contains(Look(.code)) && Self.endsInBackslash(units[..<i]) }

    /// With all of an escaped character that a selection cuts in two.
    func withEscapes(_ range: Range<Int>) -> Range<Int> {
        range.lowerBound - (isEscaped(range.lowerBound) ? 1 : 0)..<range.upperBound + (isEscaped(range.upperBound) ? 1 : 0)
    }

    typealias Edit = (range: Range<Int>, new: Units)

    /// With changes in it, and where each unit was before. New ones were nowhere, at -1. Line breaks always stay.
    func edited(_ edits: [Edit]) -> (prose: Prose, origins: [Int]) {
        var new = Units(), origins: [Int] = [], starts = [0], next = 0
        new.reserveCapacity(units.count + 8 * edits.count)
        origins.reserveCapacity(units.count + 8 * edits.count)
        func copy(to end: Int, keeping: Bool) {
            while next < end {
                let isBreak = starts.count < lineStarts.count && next == lineStarts[starts.count] - 1
                if keeping || isBreak { new.append(units[next]); origins.append(next) }
                if isBreak { starts.append(new.count) }
                next += 1
            }
        }
        for edit in edits {
            copy(to: edit.range.lowerBound, keeping: true)
            new += edit.new
            origins += Array(repeating: -1, count: edit.new.count)
            copy(to: edit.range.upperBound, keeping: false)
        }
        copy(to: units.count, keeping: true)
        return (Prose(new, lineStarts: starts), origins)
    }
}

extension Draft {
    /// As far as this above and below what is selected, a paragraph is read for formatting.
    static let paragraphLimit = 1_000

    func prose(_ p: Paragraph) -> Prose {
        var text = Units(), starts: [Int] = []
        for (line, start) in zip(p.lines, p.starts) {
            if line > p.first { text.append(32) }
            starts.append(text.count)
            let u = units(line)
            text += u[min(start, u.count)..<(p.cell.map { cells(line, trimmed: false)[$0].upperBound } ?? u.count)]
        }
        return Prose(text, lineStarts: starts)
    }

    func point(_ offset: Int, _ p: Paragraph, _ prose: Prose) -> Point {
        let line = prose.line(at: offset)
        return Point(line: p.first + line, offset: p.starts[line] + offset - prose.lineStarts[line])
    }

    /// Edits in the order of the text, where an insertion comes before what is taken out at the same place.
    mutating func apply(_ edits: [Prose.Edit], to p: Paragraph, _ prose: Prose) {
        for (range, new) in edits.reversed() {
            let first = prose.line(at: range.lowerBound)
            for line in (first...prose.line(at: range.upperBound)).reversed() {
                let part = range.clamped(to: prose.text(ofLine: line)), start = p.starts[line] - prose.lineStarts[line]
                guard !part.isEmpty || line == first else { continue }
                // Here an address starts after the line break, or marks end with it.
                let at = line == first ? min(range.lowerBound, prose.text(ofLine: line).upperBound) : part.lowerBound
                replace(p.first + line, at + start..<max(at, part.upperBound) + start, with: line == first ? new : [])
            }
        }
    }

    /// The text of a selection in a paragraph, without blanks at the ends.
    func selected(_ s: Selection, in p: Paragraph, _ prose: Prose) -> Range<Int>? {
        func offset(_ point: Point) -> Int {
            guard point.line >= p.first else { return 0 }
            guard point.line <= p.lines.upperBound else { return prose.units.count }
            let line = point.line - p.first, all = prose.text(ofLine: line)
            return min(max(all.lowerBound, all.lowerBound + point.offset - p.starts[line]), all.upperBound)
        }
        var range = prose.units.trimmed(offset(s.start)..<max(offset(s.start), offset(s.end)))
        if prose.breaksLine(range.lowerBound) { range = prose.units.trimmed(range.lowerBound + 1..<max(range.lowerBound + 1, range.upperBound)) }
        for tag in prose.spans where tag.kind == .verbatim && tag.content.isEmpty { // one that is cut in two does not count
            if tag.all.dropFirst().contains(range.lowerBound), tag.all.upperBound < range.upperBound { range = tag.all.upperBound..<range.upperBound }
            if tag.all.dropFirst().contains(range.upperBound), range.lowerBound < tag.all.lowerBound { range = range.lowerBound..<tag.all.lowerBound }
        }
        range = prose.withoutBreak(prose.units.trimmed(range))
        return range.isEmpty ? nil : prose.withEscapes(range)
    }

    /// The paragraph that a caret is in, which can be empty. Nil where any mark would break something.
    func paragraph(at caret: Point, _ blocks: Blocks) -> Paragraph? {
        let line = caret.line
        if blocks.tableRows.contains(line) {
            return cellParagraphs(line).last { $0.starts[0] <= caret.offset }.flatMap { caret.offset <= $0.starts[0] + prose($0).units.count ? $0 : nil }
        }
        guard !blocks.html.contains(line), !blocks.signs.contains(line) || head(line).isRule else { return nil } // `****` can be an empty pair
        return paragraphs(line...line, blocks).first ?? Paragraph(first: line, starts: [head(line).body])
    }

    /// The paragraphs, headings and table cells that the lines are in, read the way GFM does.
    func paragraphs(_ lines: ClosedRange<Int>, _ blocks: Blocks) -> [Paragraph] {
        /// Whether the line starts a list item whatever is above it.
        func startsItem(_ line: Int) -> Bool {
            let h = head(line)
            return h.marker != nil && h.marker == h.marker?.first && h.column < 4 && h.body < units(line).count
        }
        var top = lines.lowerBound, isCut = false
        while index.isProse(top), top > 0, index.isProse(top - 1), !head(top - 1).isBlank, !startsItem(top) {
            guard lines.lowerBound - top < Self.paragraphLimit else { isCut = true; break }
            top -= 1
        }
        let own = head(top), item = own.column > 0 ? itemColumn(above: top, depth: own.depth, column: own.column) : 0
        var open = [Container](repeating: .quote, count: own.depth) + (item > 0 ? [.item(item)] : [])
        var found: [Paragraph] = [], current: Paragraph?, line = top
        func finish() {
            if let p = current, p.lines.overlaps(lines) { found.append(p) }
            current = nil
        }
        while line < index.count, line <= lines.upperBound || current != nil {
            defer { line += 1 }
            guard line - lines.upperBound <= Self.paragraphLimit else { current?.isCut = true; break }
            guard index.isProse(line), !blocks.code.contains(line) else { finish(); continue }
            let u = units(line), start = Self.textStart(u, in: &open, inParagraph: current != nil)
            // Text that goes on without the marks of its quote or list item can be neither an underline nor a table.
            if case .more(let start, isInside: false) = start { current?.starts.append(start); continue }
            guard blocks.isText(line) else { finish(); continue }
            if blocks.tableRows.contains(line) {
                finish()
                if lines.contains(line) { found += cellParagraphs(line) }
                continue
            }
            // `blocks` does not see every callout, such as one right below a quote in a list.
            if case .paragraph(let start) = start, u[start...].starts(with: [91, 33]), case let text = String(decoding: u[start...], as: UTF16.self).trimmingCharacters(in: .whitespaces).uppercased(),
               Format.callouts.contains(where: { text == "[!\($0.mark)]" }) { finish(); continue }
            switch start {
            // `blocks` does not see every underlined heading either, such as one in a list item.
            case .more(let start, _) where [[61], [45]].contains(Set(u[u.trimmed(start..<u.count)])): finish()
            case .more(let start, _): current?.starts.append(start)
            case .paragraph(let start): finish(); current = Paragraph(first: line, starts: [start], isCut: isCut && line == top)
            case .heading(let start): finish(); current = Paragraph(first: line, starts: [start]); finish()
            case nil: finish()
            }
        }
        finish()
        return found
    }

    private func cellParagraphs(_ line: Int) -> [Paragraph] {
        cells(line, trimmed: false).enumerated().map { Paragraph(first: line, starts: [$1.lowerBound], cell: $0) }
    }

    /// What a line can be in. An item has the column where its text starts.
    private enum Container { case quote, item(Int) }
    private enum TextStart { case paragraph(Int), more(Int, isInside: Bool), heading(Int) }

    /// Where a line's text starts, and whether it goes on with the paragraph above. Nil without text.
    /// `open` holds what the line above is in, and then what this one is in.
    private static func textStart(_ u: Units, in open: inout [Container], inParagraph: Bool) -> TextStart? {
        var i = 0, column = 0, base = 0, kept = 0, inParagraph = inParagraph
        func skipBlanks() { while i < u.count, u[i].isBlank { column = u[i].column(after: column); i += 1 } }
        func skipQuoteMark() {
            i += 1
            if i < u.count, u[i] == 32 { i += 1 }
            (column, base) = (0, 0) // like `LineHead`
            skipBlanks()
        }
        skipBlanks()
        loop: for container in open {
            switch container {
            case .quote:
                guard i < u.count, u[i] == 62, column - base < 4 else { break loop }
                skipQuoteMark()
            case .item(let least):
                guard i == u.count || column >= least else { break loop }
                base = least
            }
            kept += 1
        }
        let above = open, isInside = kept == open.count
        open.removeSubrange(kept...)
        while i < u.count {
            if column - base >= 4 {
                guard inParagraph else { return nil } // code
                open = above
                return .more(i, isInside: isInside)
            }
            let rest = u[i...]
            if u[i] == 62 {
                open.append(.quote)
                inParagraph = false
                skipQuoteMark()
                continue
            }
            if isFootnote(rest), let end = rest.firstIndex(of: 58) {
                open.append(.item(base + 4))
                inParagraph = false
                column += end + 1 - i
                (i, base) = (end + 1, column)
                skipBlanks()
                continue
            }
            let h = LineHead(Units(rest), depth: 0), signs = rest.prefix { $0 == 35 }
            if h.isRule || startsHTML(rest, inParagraph: inParagraph) != nil { return nil }
            if (1...6).contains(signs.count), signs.endIndex == u.count || u[signs.endIndex].isBlank { return .heading(signs.endIndex) }
            if startsFence(rest) { return nil }
            // In a paragraph, an empty item or one with another number than 1 is text.
            if let marker = h.marker, !inParagraph || !isInside || (marker == marker.first && i + h.gapEnd < u.count) {
                open.append(.item(column + h.contentColumn))
                inParagraph = false
                column += h.contentColumn
                base = column
                i += h.body
                if h.isTask { return i < u.count ? .paragraph(i) : nil }
                skipBlanks()
                continue
            }
            if inParagraph { open = above } // the text can go on without the marks of what it is in
            return inParagraph ? .more(i, isInside: isInside) : .paragraph(i)
        }
        return nil
    }

    static func startsFence(_ text: ArraySlice<UInt16>) -> Bool {
        guard let c = text.first, c == 96 || c == 126 else { return false }
        let run = text.prefix { $0 == c }
        return run.count >= 3 && (c == 126 || !text[run.endIndex...].contains(96))
    }
}
