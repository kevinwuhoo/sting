import Foundation
import SourceHighlighting

// Brackets, quotes and backticks that come in pairs while typing.

extension Draft {
    private static let closers: [UInt16: UInt16] = [40: 41, 91: 93, 34: 34, 96: 96, 42: 42, 95: 95, 126: 126] // ( [ " ` * _ ~
    /// Typing one of these never adds a second. Before a word they are too often meant literally: ~5, *.md, _id, **kwargs.
    private static func isEmphasis(_ c: UInt16) -> Bool { c == 42 || c == 95 || c == 126 }

    /// Whether typing this character can do more than insert it.
    public static func reacts(to c: UInt16) -> Bool { c == 41 || c == 93 || closers[c] != nil }

    /// Typing one character. Nil when it should simply be inserted.
    public func typing(_ c: UInt16) -> TextChange? {
        guard let s = selections.first, selections.allSatisfy({ lines($0).allSatisfy(index.isProse) }) else { return nil }
        if selections.contains(where: { !$0.isCaret }) { return selections.contains { isInnerCode($0.start.line) } ? nil : (c == 91 ? linking() : nil) ?? wrapping(c) }
        guard selections.count == 1 else { return nil }

        let line = s.start.line, caret = s.start.offset, u = units(line), gapEnd = min(head(line).gapEnd, caret)
        let previous = caret > 0 ? u[caret - 1] : nil, next = caret < u.count ? u[caret] : nil
        guard previous != 92 else { return nil }
        if c == next, stepsOver(c, in: u, at: caret, from: gapEnd) || continuesParagraph(line, waitingFor: c, before: caret) {
            var draft = self
            draft.selections[0].start.offset += 1
            return isInnerCode(line) ? nil : draft.change(movesCaret: true)
        }

        func waiting(_ c: UInt16) -> Bool { Self.waiting(for: c, in: u, gapEnd..<caret) > 0 }
        guard let closer = Self.closers[c], !Self.isEmphasis(c), caret >= head(line).gapEnd, c == 96 || !waiting(96) else { return nil }
        guard next.map({ $0.isBlank || Units(")]}.,;:!?").contains($0) || ($0 != c && Self.closers[$0] == $0 && waiting($0)) }) ?? true else { return nil }
        if closer == c {
            guard !waiting(c), Self.canPrecedeOpener(previous), previous != c else { return nil }
        } else if let previous, Units(":;-").contains(previous) { // a sad face
            return nil
        }
        guard !isInnerCode(line) else { return nil }
        var draft = self
        draft.replace(line, caret..<caret, with: [c, closer])
        draft.selections[0].start.offset = caret + 1
        return draft.change()
    }

    /// Backspace inside an empty pair.
    public func deletingPair() -> TextChange? {
        guard selections.count == 1, let s = selections.first, s.isCaret, index.isProse(s.start.line) else { return nil }
        let u = units(s.start.line), caret = s.start.offset
        guard isInEmptyPair(u, caret, s.start.line), !isInnerCode(s.start.line) else { return nil }
        var draft = self
        draft.replace(s.start.line, caret - 1..<caret + 1, with: [])
        return draft.change()
    }

    /// For Return: how many closing halves between the caret and the end of the line have nothing to close yet.
    func emptyPairs(_ line: Int, _ caret: Int) -> Int {
        let u = units(line)
        guard isInEmptyPair(u, caret, line) else { return 0 }
        var n = 1
        while n < caret, caret + n < u.count, Self.closers[u[caret - 1 - n]] == u[caret + n] { n += 1 }
        return u[(caret + n)...].allSatisfy(\.isBlank) ? n : 0
    }

    /// The end of the line, if only closing halves that are due separate the caret from it.
    func endAfterClosers(_ line: Int, _ caret: Int) -> Int? {
        let u = units(line), from = min(head(line).gapEnd, caret)
        var i = caret
        while i < u.count, stepsOver(u[i], in: u, at: i, from: from) { i += 1 }
        return i == u.count ? i : nil
    }

    private func isInEmptyPair(_ u: Units, _ caret: Int, _ line: Int) -> Bool {
        guard caret > 0, caret < u.count, let closer = Self.closers[u[caret - 1]], u[caret] == closer else { return false }
        return Self.isEmphasis(closer) ? Self.isInEmptyEmphasis(u, caret) : Self.waiting(for: closer, in: u, min(head(line).gapEnd, caret)..<caret) > 0
    }

    /// Whether the character at the caret closes something before it, so that typing it again only moves the caret.
    private func stepsOver(_ c: UInt16, in u: Units, at caret: Int, from start: Int) -> Bool {
        let open = Self.waiting(for: c, in: u, start..<caret)
        guard Self.isEmphasis(c) else { return open > 0 }
        return open == u[caret...].prefix { $0 == c }.count && !u[caret - 1].isBlank && !Self.isInEmptyEmphasis(u, caret)
    }

    /// Whether a bracket or quote from an earlier line of the same paragraph is still open.
    private func continuesParagraph(_ line: Int, waitingFor c: UInt16, before caret: Int) -> Bool {
        guard !Self.isEmphasis(c) else { return false }
        var first = line, text = Units(units(line)[min(head(line).gapEnd, caret)..<caret])
        while first > max(0, line - 50), head(first).marker == nil, index.isProse(first - 1), !head(first - 1).isBlank {
            first -= 1
            text = units(first)[head(first).gapEnd...] + [10] + text
        }
        return first < line && Self.waiting(for: c, in: text, 0..<text.count) > 0
    }

    private func wrapping(_ c: UInt16) -> TextChange? {
        guard let closer = Self.closers[c] else { return nil }
        var draft = self, segments = segments(asTyped: true)
        guard !segments.isEmpty else { return nil }
        if c != closer || c == 34 { // brackets and quotes go around the whole selection, the others around each line
            for i in selections.indices.reversed() {
                guard let first = segments.first(where: { $0.selection == i }), let last = segments.last(where: { $0.selection == i }) else { continue }
                draft.replace(last.line, last.range.upperBound..<last.range.upperBound, with: [closer])
                draft.replace(first.line, first.range.lowerBound..<first.range.lowerBound, with: [c])
            }
            return draft.change()
        }
        while let s = segments.popLast() {
            draft.replace(s.line, s.range.upperBound..<s.range.upperBound, with: [c])
            draft.replace(s.line, s.range.lowerBound..<s.range.lowerBound, with: [c])
        }
        return draft.change()
    }

    private static func canPrecedeOpener(_ c: UInt16?) -> Bool { c.map { $0.isBlank || Units("([{\"'*_~-/>|").contains($0) } ?? true }

    /// Between two equal runs, such as `**|**`.
    private static func isInEmptyEmphasis(_ u: Units, _ caret: Int) -> Bool {
        let before = u[..<caret].reversed().prefix { $0 == u[caret] }.count
        return before == u[caret...].prefix { $0 == u[caret] }.count && canPrecedeOpener(caret > before ? u[caret - before - 1] : nil)
    }

    /// How many openers in the range still wait for this closer.
    private static func waiting(for closer: UInt16, in u: Units, _ range: Range<Int>) -> Int {
        guard let opener = closers.first(where: { $0.value == closer })?.key else { return 0 }
        var open = 0, i = range.lowerBound
        while i < range.upperBound {
            defer { i += 1 }
            if u[i] == 92 { i += 1; continue }
            guard u[i] == opener || u[i] == closer else { continue }
            if opener != closer { open = u[i] == opener ? open + 1 : max(0, open - 1); continue }
            var end = i + 1
            while end < range.upperBound, u[end] == opener { end += 1 }
            let count = end - i, followsText = i > range.lowerBound && !u[i - 1].isBlank
            if open > 0, followsText || !isEmphasis(opener) {
                open = max(0, open - count)
            } else if !isEmphasis(opener) || (end < u.count && !u[end].isBlank) {
                open += count
            }
            i = end - 1
        }
        return open
    }
}
