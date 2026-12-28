import Foundation
import SourceHighlighting

/// What the table bar, Format > Table and a right-click in a table can do.
public enum TableCommand: Int, CaseIterable, Sendable {
    case headerRow
    case insertRowAbove, insertRowBelow, insertColumnLeft, insertColumnRight
    case moveRowUp, moveRowDown, moveColumnLeft, moveColumnRight
    case alignLeft, alignCenter, alignRight
    case deleteRow, deleteColumn, deleteTable
}

/// A table's cells, apart from how they are written. Row 0 is the head. The line of dashes is not a row.
private struct Table {
    enum Alignment { case none, left, center, right }
    struct Row {
        var cells: [Units]
        /// Nil for a new row.
        var line: Int?
        var isChanged = false
    }

    /// Wider tables would wrap in the pane, where padding only gets in the way.
    static let maxWidth = 120, maxRows = 2_000, minColumn = 3

    var top: Int
    var rows: [Row]
    var alignments: [Alignment]
    var isRuleChanged = false

    /// Columns on the screen. Chinese, Japanese and Korean characters and emoji take two.
    static func width(_ u: Units) -> Int {
        if u.allSatisfy({ $0 < 0x300 }) { return u.count }
        return String(decoding: u, as: UTF16.self).reduce(0) { sum, c in
            let first = c.unicodeScalars.first!, v = first.value
            let isWide = first.properties.isEmojiPresentation || c.unicodeScalars.contains { $0 == "\u{FE0F}" }
                || (0x1100...0x115F).contains(v) || (0x2E80...0xA4CF).contains(v) || (0xAC00...0xD7A3).contains(v) || (0xF900...0xFAFF).contains(v)
                || (0xFE30...0xFE6F).contains(v) || (0xFF00...0xFF60).contains(v) || (0xFFE0...0xFFE6).contains(v) || (0x20000...0x3FFFD).contains(v)
            return sum + (isWide ? 2 : 1)
        }
    }

    /// The widths that line the columns up. Nil when the table is too large for it.
    func widths() -> [Int]? {
        guard rows.count <= Self.maxRows else { return nil }
        var widths = [Int](repeating: Self.minColumn, count: alignments.count)
        for row in rows { for (i, cell) in row.cells.prefix(widths.count).enumerated() { widths[i] = max(widths[i], Self.width(cell)) } }
        return widths.reduce(1) { $0 + $1 + 3 } <= Self.maxWidth ? widths : nil
    }

    /// A row as text, and where the text of each cell is in it.
    func written(_ cells: [Units], _ widths: [Int]?) -> (text: Units, cells: [Range<Int>]) {
        var text: Units = [124], ranges: [Range<Int>] = []
        for i in 0..<max(cells.count, alignments.count) {
            let cell = i < cells.count ? cells[i] : []
            let space = i < alignments.count ? max(0, (widths?[i] ?? 0) - Self.width(cell)) : 0
            let before = switch i < alignments.count ? alignments[i] : .none { case .right: space; case .center: space / 2; default: 0 }
            text += Units(repeating: 32, count: before + 1)
            ranges.append(text.count..<text.count + cell.count)
            text += cell + Units(repeating: 32, count: space - before + 1) + [124]
        }
        return (text, ranges)
    }

    func rule(_ widths: [Int]?) -> Units {
        var text: Units = [124]
        for (i, alignment) in alignments.enumerated() {
            let left = alignment == .left || alignment == .center, right = alignment == .right || alignment == .center
            let dashes = (widths?[i] ?? Self.minColumn) - (left ? 1 : 0) - (right ? 1 : 0)
            text += [32] + (left ? [58] : []) + Units(repeating: 45, count: dashes) + (right ? [58] : []) + [32, 124]
        }
        return text
    }
}

/// Rows and columns that a selection touches. A nil row is the line of dashes.
private struct TablePlace { var rows: ClosedRange<Int>?, columns: ClosedRange<Int> }

extension Table {
    fileprivate var hasHeader: Bool { rows[0].cells.contains { !$0.isEmpty } }
}

extension Draft {
    /// The lines of the table that the line is in, from its head to its last row.
    public func tableLines(around line: Int) -> ClosedRange<Int>? {
        guard line < index.count, index.isProse(line) else { return nil }
        let depth = head(line).depth
        // The first head in this block: further down, a line of dashes is just a row.
        var top: Int?, l = line
        while true {
            let h = head(l)
            guard !h.isBlank, h.depth == depth else { break }
            if isTableHead(l), !h.isTask { top = l }
            guard h.marker == nil, !h.startsBlock, l > index.frontmatterLineCount, index.isProse(l - 1) else { break }
            l -= 1
        }
        guard let top else { return nil }
        var draft = self
        draft.selections = [Selection(start: Point(line: top, offset: 0), end: Point(line: top, offset: 0), isCaret: true)]
        let blocks = draft.blocks(), own = head(top)
        guard blocks.tableRows.contains(top), !isInParagraphOutside(top, blocks) else { return nil }
        // A second list marker on the line would be taken for text.
        if own.marker != nil, LineHead(Units(units(top)[own.gapEnd...])).marker != nil { return nil }
        let item = own.marker == nil ? itemColumn(above: top, depth: depth, column: own.column) : own.contentColumn
        guard (item..<item + 4).contains(head(top + 1).column) else { return nil }
        var last = top + 1
        while last + 1 < index.count, index.isProse(last + 1) {
            let u = units(last + 1), h = LineHead(u)
            guard !h.isBlank, h.depth == depth, h.marker == nil, !h.startsBlock, (item..<item + 4).contains(h.column),
                  Self.startsHTML(u[h.body...], inParagraph: false) == nil, !Self.isFootnote(u[h.body...]) else { break }
            last += 1
        }
        return line <= last ? top...last : nil
    }

    /// Whether the line goes on with a paragraph of a list item or quote that it is not in itself. No table can start there.
    private func isInParagraphOutside(_ line: Int, _ blocks: Blocks) -> Bool {
        let own = head(line)
        var l = line
        while own.marker == nil, l > index.frontmatterLineCount, continuesParagraph(l, above: l - 1), blocks.isText(l - 1) || callout(l - 1) != nil, !blocks.tableRows.contains(l - 1) {
            l -= 1
            let h = head(l)
            if own.depth < h.depth { return true }
            if h.marker != nil { return h.body < units(l).count && own.column < h.contentColumn }
        }
        return false
    }

    private func table(_ lines: ClosedRange<Int>) -> Table {
        let rule = units(lines.lowerBound + 1)
        func row(_ line: Int) -> Table.Row { let u = units(line); return .init(cells: cells(line).map { Units(u[$0]) }, line: line) }
        return Table(top: lines.lowerBound, rows: [row(lines.lowerBound)] + lines.dropFirst(2).map(row), alignments: cells(lines.lowerBound + 1).map {
            switch (rule[$0.lowerBound] == 58, rule[$0.upperBound - 1] == 58) {
            case (true, true): .center
            case (true, false): .left
            case (false, true): .right
            case (false, false): .none
            }
        })
    }

    /// Nil before the first bar, where the text belongs to a list or quote.
    private func column(_ p: Point, count: Int) -> Int? {
        let cells = cells(p.line, trimmed: false)
        guard let first = cells.first, p.offset >= first.lowerBound else { return nil }
        return min(cells.firstIndex { p.offset <= $0.upperBound } ?? cells.count, count - 1)
    }

    /// The table that holds the whole selection.
    private func selectedTable() -> (table: Table, place: TablePlace)? {
        guard let a = selections.first?.start, let b = selections.last?.end, let lines = tableLines(around: a.line) else { return nil }
        let isWhole = b.offset == 0 && b.line > a.line, last = isWhole ? b.line - 1 : b.line // whole lines, with the newline
        guard lines.contains(last) else { return nil }
        let count = cells(lines.lowerBound).count, start = column(a, count: count)
        guard let from = isWhole ? 0 : start ?? (selections[0].isCaret ? nil : 0), let to = isWhole ? count - 1 : column(b, count: count) else { return nil }
        func row(_ line: Int) -> Int? { line == lines.lowerBound ? 0 : line == lines.lowerBound + 1 ? nil : line - lines.lowerBound - 1 }
        let rows = row(a.line).map { first in first...max(first, row(last) ?? 0) } ?? row(last).map { 1...$0 }
        return (table(lines), TablePlace(rows: rows, columns: min(from, to)...max(from, to)))
    }

    /// Writes the table back, with its columns lined up, and selects the text of a cell, or from there to that of `corner`.
    /// `part` is what to select in a single cell instead of all of it.
    private func writing(_ table: Table, row: Int, column: Int, to corner: (row: Int, column: Int)? = nil, part: Range<Int>? = nil) -> TextChange? {
        let corner = corner ?? (row, column)
        var draft = self
        let widths = table.widths(), kept = Set(table.rows.compactMap(\.line)), top = table.top
        let prefix = Units(units(top + 1)[..<head(top + 1).indent])
        var last = tableLines(around: top)!.upperBound, host = top, from = Point(line: top, offset: 0), to = from
        if widths != nil || table.isRuleChanged { draft.replace(top + 1, prefix.count..<units(top + 1).count, with: table.rule(widths)) }
        func select(_ i: Int, _ line: Int, _ cells: [Range<Int>], _ offset: Int) {
            if i == row { from = Point(line: line, offset: offset + cells[column].lowerBound + (part?.lowerBound ?? 0)) }
            if i == corner.row { to = Point(line: line, offset: offset + (part.map { cells[corner.column].lowerBound + $0.upperBound } ?? cells[corner.column].upperBound)) }
        }
        func start(_ line: Int) -> Int { line == top ? head(line).body : head(line).indent }
        for (i, row_) in table.rows.enumerated() {
            let (text, cells) = table.written(row_.cells, widths)
            var offset: Int
            if let line = row_.line {
                host = line
                offset = start(line)
                if widths != nil || row_.isChanged {
                    draft.replace(line, offset..<draft.units(line).count, with: text)
                } else if i == row || i == corner.row { // left as it is written
                    let old = self.cells(line)
                    if max(i == row ? column : 0, i == corner.row ? corner.column : 0) < old.count {
                        select(i, line, old, 0)
                        continue
                    }
                    draft.replace(line, offset..<draft.units(line).count, with: text)
                }
            } else {
                if host == top { host = top + 1 }
                let count = draft.units(host).count
                draft.replace(host, count..<count, with: [10] + prefix + text)
                offset = count + 1 + prefix.count
            }
            select(i, host, cells, offset)
        }
        while last > top + 1 { if !kept.contains(last) { draft.remove(last) }; last -= 1 }
        draft.selections = [Selection(start: from, end: to, isCaret: from.line == to.line && from.offset == to.offset)]
        return draft.change(movesCaret: true)
    }

    // MARK: Keys

    /// Tab and Shift-Tab: the next cell or the one before. After the last one comes a new row.
    public func nextCell(backward: Bool) -> TextChange? {
        guard selections.count == 1, selections[0].start.line == selections[0].end.line, let (found, place) = selectedTable() else { return nil }
        var table = found
        let count = table.alignments.count
        guard let row = place.rows?.lowerBound else { return backward ? writing(table, row: 0, column: count - 1) : moveInto(1, 0, &table) }
        if backward {
            if place.columns.lowerBound > 0 { return writing(table, row: row, column: place.columns.lowerBound - 1) }
            return writing(table, row: max(0, row - 1), column: row > 0 ? count - 1 : 0)
        }
        return place.columns.upperBound + 1 < count ? writing(table, row: row, column: place.columns.upperBound + 1) : moveInto(row + 1, 0, &table)
    }

    /// Return: the cell below. In an empty last row, it takes that row away and leaves the table.
    public func cellBelow() -> TextChange? {
        guard selections.count == 1, selections[0].start.line == selections[0].end.line, let (found, place) = selectedTable() else { return nil }
        var table = found
        let row = place.rows?.lowerBound ?? 0, line = selections[0].start.line
        if row > 0, row == table.rows.count - 1, table.rows[row].cells.allSatisfy(\.isEmpty) {
            var draft = self
            let u = units(line), quote = Units(u[..<head(line).quote])
            // Text right below a table would be another row.
            draft.replace(line, 0..<u.count, with: quote[quote.trimmed(0..<quote.count)] + [10] + quote)
            let end = draft.units(line).count
            draft.selections = [Selection(start: Point(line: line, offset: end), end: Point(line: line, offset: end), isCaret: true)]
            return draft.change()
        }
        return moveInto(row + 1, place.columns.lowerBound, &table)
    }

    private func moveInto(_ row: Int, _ column: Int, _ table: inout Table) -> TextChange? {
        if row == table.rows.count { table.rows.append(.init(cells: Array(repeating: [], count: table.alignments.count))) }
        return writing(table, row: row, column: column)
    }

    // MARK: Commands

    /// What can be done where the selection is, and how many rows and columns it covers. Nil outside of tables.
    public func tableCommands() -> (commands: Set<TableCommand>, rows: Int, columns: Int)? {
        guard let (table, place) = selectedTable() else { return nil }
        var commands = Set(TableCommand.allCases)
        // A table has exactly one head, at its top.
        let rows = place.rows ?? 0...0, columns = place.columns
        if rows.lowerBound == 0 { commands.subtract([.insertRowAbove, .deleteRow, .moveRowUp, .moveRowDown]) }
        if rows.lowerBound == 1 { commands.remove(.moveRowUp) }
        if !table.hasHeader, table.rows.count == 1 { commands.remove(.headerRow) }
        if rows.upperBound == table.rows.count - 1 { commands.remove(.moveRowDown) }
        if columns.count == table.alignments.count { commands.remove(.deleteColumn) }
        if columns.lowerBound == 0 { commands.remove(.moveColumnLeft) }
        if columns.upperBound == table.alignments.count - 1 { commands.remove(.moveColumnRight) }
        return (commands, rows.count, columns.count)
    }

    public func applying(_ command: TableCommand) -> TextChange? {
        guard tableCommands()?.commands.contains(command) == true, let (found, place) = selectedTable() else { return nil }
        var table = found
        let rows = place.rows ?? 0...0, columns = place.columns, count = table.alignments.count
        var row = rows.lowerBound, column = columns.lowerBound
        func changeColumns(_ change: (inout [Units]) -> Void) {
            for i in table.rows.indices {
                // Cells that a row leaves out are empty.
                table.rows[i].cells += Array(repeating: [], count: max(0, count - table.rows[i].cells.count))
                change(&table.rows[i].cells)
                table.rows[i].isChanged = true
            }
            table.isRuleChanged = true
        }
        /// Moves the one at `from` to `to`.
        func move<T>(_ items: inout [T], _ from: Int, _ to: Int) { items.insert(items.remove(at: from), at: to) }
        /// The rows keep their lines, so that only the lines in between change.
        func moveRow(_ from: Int, _ to: Int) {
            var cells = table.rows.map(\.cells)
            move(&cells, from, to)
            for i in min(from, to)...max(from, to) { (table.rows[i].cells, table.rows[i].isChanged) = (cells[i], true) }
        }

        switch command {
        case .headerRow:
            // Every table has a line for its head, so without a header that line is empty.
            var cells = table.rows.map(\.cells)
            if table.hasHeader {
                cells.insert(Array(repeating: [], count: count), at: 0)
                table.rows.append(.init(cells: []))
                row += 1
            } else {
                cells.removeFirst()
                table.rows.removeLast()
                row = max(row - 1, 0)
            }
            for i in cells.indices { (table.rows[i].cells, table.rows[i].isChanged) = (cells[i], true) }
        case .insertRowAbove, .insertRowBelow:
            row = command == .insertRowAbove ? row : rows.upperBound + 1
            table.rows.insert(.init(cells: Array(repeating: [], count: count)), at: row)
        case .insertColumnLeft, .insertColumnRight:
            column = command == .insertColumnLeft ? column : columns.upperBound + 1
            changeColumns { $0.insert([], at: column) }
            table.alignments.insert(.none, at: column)
        case .moveRowUp:
            moveRow(rows.lowerBound - 1, rows.upperBound)
            row -= 1
        case .moveRowDown:
            moveRow(rows.upperBound + 1, rows.lowerBound)
            row += 1
        case .moveColumnLeft, .moveColumnRight:
            let (from, to) = command == .moveColumnLeft ? (columns.lowerBound - 1, columns.upperBound) : (columns.upperBound + 1, columns.lowerBound)
            changeColumns { move(&$0, from, to) }
            move(&table.alignments, from, to)
            column += command == .moveColumnLeft ? -1 : 1
        case .alignLeft, .alignCenter, .alignRight:
            let new: Table.Alignment = command == .alignLeft ? .left : command == .alignCenter ? .center : .right
            let isOn = columns.allSatisfy { table.alignments[$0] == new }
            for i in columns { table.alignments[i] = isOn ? .none : new }
            table.isRuleChanged = true
        case .deleteRow:
            table.rows.removeSubrange(rows)
            row = min(row, table.rows.count - 1)
        case .deleteColumn:
            changeColumns { $0.removeSubrange(columns) }
            table.alignments.removeSubrange(columns)
            column = min(column, table.alignments.count - 1)
        case .deleteTable:
            var draft = self
            let top = table.top, start = head(top).body
            draft.replace(top, start..<units(top).count, with: [])
            for line in tableLines(around: top)!.dropFirst() { draft.remove(line) }
            draft.selections = [Selection(start: Point(line: top, offset: start), end: Point(line: top, offset: start), isCaret: true)]
            return draft.change()
        }
        switch command {
        case .headerRow:
            let last = min(row + rows.count, table.rows.count) - 1, isOne = rows.count == 1 && columns.count == 1
            return writing(table, row: row, column: column, to: (last, columns.upperBound), part: isOne && place.rows != nil && (found.hasHeader || rows.lowerBound > 0) ? selectedPart(column) : nil)
        case .moveRowUp, .moveRowDown, .moveColumnLeft, .moveColumnRight, .alignLeft, .alignCenter, .alignRight:
            // The same cells stay selected, so that the command can be repeated, and the caret stays in its text.
            let isOne = rows.count == 1 && columns.count == 1
            return writing(table, row: row, column: column, to: (row + rows.count - 1, column + columns.count - 1), part: isOne && place.rows != nil ? selectedPart(columns.lowerBound) : nil)
        default: return writing(table, row: row, column: column)
        }
    }

    /// Where the selection starts and ends in the text of its cell.
    private func selectedPart(_ column: Int) -> Range<Int>? {
        guard let a = selections.first?.start, let b = selections.last?.end, a.line == b.line else { return nil }
        let cells = cells(a.line)
        guard column < cells.count else { return nil }
        func offset(_ p: Point) -> Int { min(max(p.offset, cells[column].lowerBound), cells[column].upperBound) - cells[column].lowerBound }
        return offset(a)..<offset(b)
    }

    /// Whether the table around the selection has anything in its head.
    public func tableHasHeader() -> Bool { selectedTable()?.table.hasHeader == true }

    /// Which alignment command the selected columns already follow.
    public func activeAlignment() -> TableCommand? {
        guard let (table, place) = selectedTable() else { return nil }
        let all = Set(place.columns.map { table.alignments[$0] })
        guard all.count == 1 else { return nil }
        return switch all.first! { case .left: .alignLeft; case .center: .alignCenter; case .right: .alignRight; case .none: nil }
    }
}
