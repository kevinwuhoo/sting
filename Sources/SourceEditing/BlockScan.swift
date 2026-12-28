import Foundation
import SourceHighlighting

// MARK: - Code that the line index does not see

extension Draft {
    /// Whether the line is in a code block inside a quote or list item, or in an indented one.
    ///
    /// Reads down to the line from the last one that certainly starts a new block, or from 1,000 lines above.
    func isInnerCode(_ line: Int) -> Bool { innerCode(line...line).contains(line) }

    /// All such lines, read in one go.
    func innerCode(_ lines: ClosedRange<Int>) -> Set<Int> { Set(readCode(lines).code.keys) }

    /// A fenced block. `last` is its closing fence, or its last line when it has none.
    struct Fence { var open: Int, last: Int, isClosed = false }

    /// `code` has the column that each line must reach to stay where it is.
    func readCode(_ lines: ClosedRange<Int>) -> (code: [Int: Int], fences: [Fence]) {
        var first = lines.lowerBound
        while first > max(index.frontmatterLineCount, lines.lowerBound - 1_000) {
            let h = head(first)
            if index.isProse(first), h.depth == 0, h.marker == nil, h.column == 0, !h.isBlank, head(first - 1).isBlank { break }
            first -= 1
        }
        var depth = 0, inText = false
        var items: [Int] = [] // the content columns of the open list items
        var fence: (char: UInt16, count: Int, column: Int)?
        var code: [Int: Int] = [:], fences: [Fence] = []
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
                    code[l] = open.column
                    if !h.isBlank || fence != nil { fences[fences.count - 1].last = l }
                    continue
                }
                fence = nil
            }
            let h = LineHead(u)
            if h.depth != depth { (depth, inText, items) = (h.depth, inText && h.depth < depth, []) } // text may go on without its quote mark
            if h.isBlank {
                let least = (items.last { $0 <= h.column } ?? 0) + 4
                if !inText, h.column >= least { code[l] = least }
                inText = false
                continue
            }
            while let last = items.last, h.column < last { items.removeLast() }
            if h.column >= (items.last ?? 0) + 4 { // code, unless it continues a paragraph
                if !inText { code[l] = (items.last ?? 0) + 4 }
                continue
            }
            if h.marker != nil { items.append(h.contentColumn) }
            let text = u[h.body...], run = text.prefix { $0 == text.first }.count
            if let c = text.first, c == 96 || c == 126, run >= 3, c == 126 || !text.dropFirst(run).contains(96) {
                fence = (c, run, items.last ?? 0)
                code[l] = items.last ?? 0
                fences.append(Fence(open: l, last: l))
            }
            inText = !text.isEmpty && fence == nil && (h.marker != nil || !h.startsBlock)
        }
        return (code, fences)
    }

    /// The fenced block that the line is in, with its fences.
    func fence(around line: Int) -> Fence? {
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
    public func cells(_ line: Int, trimmed: Bool = true) -> [Range<Int>] {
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
