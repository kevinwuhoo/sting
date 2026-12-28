import Foundation
import Frontmatter
import SourceHighlighting

/// What the Format menu, the formatting bar and the menu behind `/` can put on text.
public enum Format: Int, CaseIterable, Sendable {
    case bold, italic, code, strikethrough, link
    case heading1, heading2, heading3, heading4, heading5, heading6, body
    case bulleted, numbered, task, quote, codeBlock
    case note, tip, important, warning, caution

    public static let headings: [Format] = [.heading1, .heading2, .heading3, .heading4, .heading5, .heading6]
    public static let lists: [Format] = [.bulleted, .numbered, .task]
    /// GitHub's, by the word that marks them.
    public static let callouts: [(format: Format, mark: String)] = [(.note, "NOTE"), (.tip, "TIP"), (.important, "IMPORTANT"), (.warning, "WARNING"), (.caution, "CAUTION")]

    /// Zero for anything but a heading.
    public var headingLevel: Int { Self.headings.firstIndex(of: self).map { $0 + 1 } ?? 0 }
}

extension Draft {
    /// Applies a format to the selections, or removes it where all of the selected text already has it.
    public func toggling(_ format: Format) -> TextChange? {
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
    func heading(_ line: Int) -> (mark: Range<Int>, level: Int) {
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
    public func turning(into format: Format) -> TextChange? {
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
    public func activeFormats() -> (formats: Set<Format>, available: Set<Format>)? {
        let passages = passages(), callouts = Format.callouts.map(\.format)
        guard !passages.isEmpty else {
            guard selections.contains(where: { !$0.isCaret }) else { return nil }
            let runs = selections.map(lines).map(withoutBlankEdges)
            // Text in a fenced block has no other formats.
            if runs.allSatisfy({ run in fence(around: run.lowerBound).map { $0.last >= run.upperBound } ?? false }) { return ([.codeBlock], [.codeBlock]) }
            let marks = Set(runs.flatMap { $0 }.map(callout))
            guard marks.count == 1, let kind = marks.first ?? nil else { return nil }
            return ([kind], Set([.quote, .codeBlock] + callouts))
        }
        var active: Set<Format> = []
        // Of a paragraph too long to read, nothing is known.
        let read = passages.contains(where: \.paragraph.isCut) ? [] : passages.map { (prose: prose($0.paragraph), range: $0.range) }
        for (format, kind) in [(Format.bold, InlineSpan.Kind.strong), (.italic, .emphasis), (.strikethrough, .strikethrough), (.code, .code)]
        where !read.isEmpty && read.allSatisfy({ $0.prose.isFormatted($0.range, kind) }) { active.insert(format) }
        if !read.allSatisfy({ $0.prose.links(at: $0.range).isEmpty }) { active.insert(.link) }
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
        var available: Set<Format> = read.isEmpty ? [] : [.bold, .italic, .code, .strikethrough, .link]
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
