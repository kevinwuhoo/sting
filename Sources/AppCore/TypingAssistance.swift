import AppKit
import SourceHighlighting

// MARK: - Pairs

extension Draft {
    private static let closers: [UInt16: UInt16] = [40: 41, 91: 93, 34: 34, 96: 96, 42: 42, 95: 95, 126: 126] // ( [ " ` * _ ~
    /// Typing one of these never adds a second. Before a word they are too often meant literally: ~5, *.md, _id, **kwargs.
    private static func isEmphasis(_ c: UInt16) -> Bool { c == 42 || c == 95 || c == 126 }

    /// Whether typing this character can do more than insert it.
    static func reacts(to c: UInt16) -> Bool { c == 41 || c == 93 || closers[c] != nil }

    /// Typing one character. Nil when it should simply be inserted.
    func typing(_ c: UInt16) -> TextChange? {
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
    func deletingPair() -> TextChange? {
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

// MARK: - The text view

extension SourceTextView {
    static var completes: Bool {
        get { Preference.completion.isOn }
        set { Preference.completion.isOn = newValue }
    }

    @objc func toggleCompletion(_ sender: Any?) { Self.completes.toggle() }
    @objc func applyFormat(_ sender: NSMenuItem) { if let format = Format(rawValue: sender.tag) { apply(format) } }

    func apply(_ format: Format) {
        applyKeepingBar { $0.toggling(format) }
        if format == .link { addressTyped() }
    }
    func turn(into format: Format) { applyKeepingBar { $0.turning(into: format) } }

    private func applyKeepingBar(_ command: (Draft) -> TextChange?) {
        let wasVisible = isBarVisible
        edit(command)
        if wasVisible { hideBar(); showBar() }
    }

    public override func insertText(_ string: Any, replacementRange: NSRange) {
        if replacementRange.location == NSNotFound, let s = string as? String, s.utf16.count == 1, let c = s.utf16.first,
           Draft.reacts(to: c), complete({ $0.typing(c) }) {
            if c == 40 || c == 91 { addressTyped() } // [ around text makes a link
            return
        }
        super.insertText(string, replacementRange: replacementRange)
        guard replacementRange.location == NSNotFound, let s = string as? String else { return }
        if s == "/" { slashTyped() }
        if s == "/" || s == "(" || s == "#" { addressTyped() }
    }

    /// An address pasted over text becomes that text's link. Dropping, Services and rectangular selections are left alone.
    public override func paste(_ sender: Any?) { if !pasteLink(from: .general) { super.paste(sender) } }

    func pasteLink(from board: NSPasteboard) -> Bool {
        guard selectedRange().length > 0, let address = board.string(forType: .string).flatMap(LinkAddress.init(pasted:)) else { return false }
        return complete { $0.linking(to: address) }
    }

    public override func insertNewline(_ sender: Any?) { if !complete({ $0.cellBelow() ?? $0.newline() }) { super.insertNewline(sender) } }
    public override func insertTab(_ sender: Any?) { if !complete({ $0.nextCell(backward: false) ?? $0.indented(outward: false) }) { super.insertTab(sender) } }
    public override func insertBacktab(_ sender: Any?) { if !complete({ $0.nextCell(backward: true) ?? $0.indented(outward: true) }) { super.insertBacktab(sender) } }
    public override func deleteBackward(_ sender: Any?) { if !complete({ $0.deletingPair() }) { super.deleteBackward(sender) } }

    public override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleCompletion(_:)): item.state = Self.completes ? .on : .off; return true
        case #selector(toggleBar(_:)): item.state = Self.showsBar ? .on : .off; return true
        case #selector(toggleInsertMenu(_:)): item.state = Self.showsInsertMenu ? .on : .off; return true
        case #selector(toggleTableButtons(_:)): item.state = Self.showsTableButtons ? .on : .off; return true
        case #selector(applyTableCommand(_:)): return validateTableItem(item)
        case #selector(applyFormat(_:)): return isEditable && !hasMarkedText()
        default: return super.validateMenuItem(item)
        }
    }

    private func complete(_ command: (Draft) -> TextChange?) -> Bool { Self.completes && edit(command) }

    var draft: Draft? {
        guard let editor = delegate as? EditorView, let storage = textStorage else { return nil }
        return Draft(storage.mutableString, editor.index, selections: selectedRanges.map(\.rangeValue))
    }

    /// Separate from `edit`, so that no copy of the line index is alive when the text changes.
    private func change(_ command: (Draft) -> TextChange?) -> TextChange? { draft.flatMap(command) }

    /// Makes the change as one undo step. False when there is none to make.
    @discardableResult func edit(_ command: (Draft) -> TextChange?) -> Bool {
        guard isEditable, !hasMarkedText(), let storage = textStorage, let steps = change(command) else { return false }
        let change = steps.joined(in: storage.mutableString), anchor = steps.edits.isEmpty ? nil : anchor(movedBy: steps.edits)
        if !change.edits.isEmpty {
            breakUndoCoalescing()
            guard shouldChangeText(inRanges: change.edits.map { NSValue(range: $0.range) }, replacementStrings: change.edits.map(\.text)) else { return true }
            storage.beginEditing()
            for edit in change.edits.reversed() {
                storage.replaceCharacters(in: edit.range, with: NSAttributedString(string: edit.text, attributes: SyntaxTheme.base))
            }
            storage.endEditing()
            didChangeText()
            breakUndoCoalescing()
        }
        selectedRanges = change.selections.map { NSValue(range: $0) }
        if let anchor, selectedRange().length > 0 { hold(anchor) } else { scrollRangeToVisible(selectedRange()) }
        return true
    }

    /// The text at the top of the view: where it will be after the edits, and how far it is above the edge.
    /// Nil when nothing selected is in view, which is when the view should move.
    private func anchor(movedBy edits: [TextChange.Edit]) -> (location: Int, above: CGFloat)? {
        guard selectedRange().length > 0, let layoutManager, let textContainer else { return nil }
        let view = visibleRect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y)
        let glyphs = layoutManager.glyphRange(forBoundingRect: view, in: textContainer)
        let shown = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        guard glyphs.length > 0, selectedRanges.contains(where: { NSIntersectionRange($0.rangeValue, shown).length > 0 }) else { return nil }
        let moved = edits.prefix { $0.range.upperBound <= shown.location }.reduce(0) { $0 + $1.text.utf16.count - $1.range.length }
        return (shown.location + moved, view.minY - layoutManager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil).minY)
    }

    /// Keeps the text still. Heights above are estimates until TextKit looks there, so look until they stop changing.
    private func hold(_ anchor: (location: Int, above: CGFloat)) {
        guard let layoutManager, anchor.location < textStorage?.length ?? 0 else { return }
        for _ in 0..<5 {
            let row = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: anchor.location), effectiveRange: nil)
            let y = min(max(0, row.minY + textContainerOrigin.y + anchor.above), max(0, frame.height - visibleRect.height))
            if abs(visibleRect.minY - y) < 0.5 { return }
            scroll(NSPoint(x: visibleRect.minX, y: y))
        }
    }
}
