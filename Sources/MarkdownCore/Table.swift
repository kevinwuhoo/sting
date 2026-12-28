/// A table's cells, apart from how they are written. Row 0 is the head. The line of dashes is not a row.
public struct Table {
    public enum Alignment: Sendable { case none, left, center, right }
    public struct Row {
        public var cells: [[UInt16]]
        /// Nil for a new row.
        public var line: Int?
        public var isChanged = false

        public init(cells: [[UInt16]], line: Int? = nil) { (self.cells, self.line) = (cells, line) }
    }

    /// Wider tables would wrap in the pane, where padding only gets in the way.
    public static let maxWidth = 120, maxRows = 2_000, minColumn = 3

    public var top: Int
    public var rows: [Row]
    public var alignments: [Alignment]
    public var isRuleChanged = false

    public init(top: Int, rows: [Row], alignments: [Alignment]) { (self.top, self.rows, self.alignments) = (top, rows, alignments) }

    /// Columns on the screen. Chinese, Japanese and Korean characters and emoji take two.
    public static func width(_ u: [UInt16]) -> Int {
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
    public func widths() -> [Int]? {
        guard rows.count <= Self.maxRows else { return nil }
        var widths = [Int](repeating: Self.minColumn, count: alignments.count)
        for row in rows { for (i, cell) in row.cells.prefix(widths.count).enumerated() { widths[i] = max(widths[i], Self.width(cell)) } }
        return widths.reduce(1) { $0 + $1 + 3 } <= Self.maxWidth ? widths : nil
    }

    /// A row as text, and where the text of each cell is in it.
    public func written(_ cells: [[UInt16]], _ widths: [Int]?) -> (text: [UInt16], cells: [Range<Int>]) {
        var text: [UInt16] = [124], ranges: [Range<Int>] = []
        for i in 0..<max(cells.count, alignments.count) {
            let cell = i < cells.count ? cells[i] : []
            let space = i < alignments.count ? max(0, (widths?[i] ?? 0) - Self.width(cell)) : 0
            let before = switch i < alignments.count ? alignments[i] : .none { case .right: space; case .center: space / 2; default: 0 }
            text += [UInt16](repeating: 32, count: before + 1)
            ranges.append(text.count..<text.count + cell.count)
            text += cell + [UInt16](repeating: 32, count: space - before + 1) + [124]
        }
        return (text, ranges)
    }

    public func rule(_ widths: [Int]?) -> [UInt16] {
        var text: [UInt16] = [124]
        for (i, alignment) in alignments.enumerated() {
            let left = alignment == .left || alignment == .center, right = alignment == .right || alignment == .center
            let dashes = (widths?[i] ?? Self.minColumn) - (left ? 1 : 0) - (right ? 1 : 0)
            text += [32] + (left ? [58] : []) + [UInt16](repeating: 45, count: dashes) + (right ? [58] : []) + [32, 124]
        }
        return text
    }
}
