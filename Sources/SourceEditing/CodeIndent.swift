import Foundation
import SourceHighlighting

// MARK: - Tab and Shift-Tab in code

extension Draft {
    /// A code block without its fences. Lines that start left of `column` would leave it, or the list item it is in.
    private struct CodeBlock { var all: ClosedRange<Int>, content: Range<Int>, depth: Int, column: Int }
    private struct Step { var isTab: Bool, width: Int }

    /// Indents the selected code, or moves the caret to the next step. Nil when the key should do what it always does.
    ///
    /// Several selected lines of anything else stay as they are: a tab would replace them, and indenting would make them code.
    public func indentedCode(outward: Bool) -> TextChange? {
        var draft = self
        if selections.count == 1, selections[0].isCaret {
            let line = selections[0].start.line
            guard let block = codeBlock(around: line) else { return nil }
            if block.content.contains(line) { // and not a fence
                if outward { draft.shift(line, in: block, by: step(of: block), outward: true) } else { draft.insertStep(line, in: block) }
            }
            return draft.change(movesCaret: true)
        }
        let lines = selectedLines
        var found: (block: CodeBlock, step: Step)?
        for line in lines where !head(line).isBlank {
            if found?.block.all.contains(line) != true { found = codeBlock(around: line).map { ($0, step(of: $0)) } }
            guard let (block, step) = found else {
                let isOneLine = lines.count == 1 && selections[0].start.line == selections[0].end.line
                return isOneLine || tableLines(around: lines[0])?.contains(lines.last!) == true ? nil : change(movesCaret: true)
            }
            if block.content.contains(line) { draft.shift(line, in: block, by: step, outward: outward) }
        }
        return found == nil && lines.count == 1 ? nil : draft.change(movesCaret: true)
    }

    private func codeBlock(around line: Int) -> CodeBlock? {
        if let fence = fence(around: line) {
            let own = head(fence.open)
            return CodeBlock(all: fence.open...fence.last, content: fence.open + 1..<max(fence.open + 1, fence.isClosed ? fence.last : fence.last + 1),
                             depth: own.depth, column: own.marker == nil ? own.column : own.contentColumn)
        }
        guard line >= index.frontmatterLineCount, index.isProse(line) else { return nil }
        let code = readCode(line...min(index.count - 1, line + 200)).code
        guard let column = code[line] else { return nil }
        var first = line, last = line
        let depth = head(line).depth
        func goesOn(_ line: Int) -> Bool {
            let h = head(line)
            return h.depth == depth && (code[line] == column || (code[line] == nil && index.isProse(line) && h.isBlank))
        }
        while first > index.frontmatterLineCount, goesOn(first - 1) { first -= 1 }
        while last + 1 < index.count, goesOn(last + 1) { last += 1 }
        return CodeBlock(all: first...last, content: first..<last + 1, depth: depth, column: column)
    }

    /// How the block is indented already, going by its first lines.
    private func step(of block: CodeBlock) -> Step {
        var tabs = 0, spaces = 0, steps: [Int: Int] = [:], previous: Int?
        for line in block.content.prefix(500) {
            let h = head(line, depth: block.depth)
            if h.isBlank { continue }
            if units(line)[h.quote..<h.indent].contains(9) { tabs += 1 } else if h.column > block.column + 1 { spaces += 1 }
            // A larger one is more likely two steps.
            if let previous, (2...4).contains(abs(h.column - previous)) { steps[abs(h.column - previous), default: 0] += 1 }
            previous = h.column
        }
        if tabs > 0, tabs >= spaces { return Step(isTab: true, width: 4) }
        return Step(isTab: false, width: steps.max { ($0.value, -$0.key) < ($1.value, -$1.key) }?.key ?? 4)
    }

    private mutating func shift(_ line: Int, in block: CodeBlock, by step: Step, outward: Bool) {
        let u = units(line), h = head(line, depth: block.depth), before = selections
        if outward {
            let target = max(block.column, h.column - step.width)
            guard target < h.column else { return }
            var kept = h.quote, column = 0
            while u[kept].column(after: column) <= target { column = u[kept].column(after: column); kept += 1 }
            replace(line, kept..<h.indent, with: Units(repeating: 32, count: target - column)) // of a tab cut in two
        } else {
            replace(line, h.indent..<h.indent, with: step.isTab ? [9] : Units(repeating: 32, count: step.width))
        }
        // Whole lines stay selected as whole lines.
        for (i, s) in before.enumerated() where !s.isCaret && s.start.line == line && s.start.offset <= h.quote { selections[i].start = s.start }
    }

    /// Fills up to the next step from the caret.
    private mutating func insertStep(_ line: Int, in block: CodeBlock) {
        let u = units(line), quote = head(line, depth: block.depth).quote, caret = max(selections[0].start.offset, quote), step = step(of: block)
        selections[0].start.offset = caret // never before the quote marks
        let column = u[quote..<caret].reduce(0) { $1.column(after: $0) } - block.column
        replace(line, caret..<caret, with: column >= 0 && step.isTab ? [9] : Units(repeating: 32, count: column < 0 ? -column : step.width - column % step.width))
    }
}
