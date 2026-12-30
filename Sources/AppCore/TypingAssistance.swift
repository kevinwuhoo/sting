import AppKit
import SourceEditing
import SourceHighlighting

extension SourceTextView {
    static var completes: Bool {
        get { Preference.completion.isOn }
        set { Preference.completion.isOn = newValue }
    }

    @objc func applyFormat(_ sender: NSMenuItem) { if let format = Format(rawValue: sender.tag) { apply(format) } }

    func apply(_ format: Format) {
        applyKeepingBar { $0.toggling(format) }
        if format == .link { insertMenuOverlay.addressTyped() }
    }
    func turn(into format: Format) { applyKeepingBar { $0.turning(into: format) } }

    private func applyKeepingBar(_ command: (Draft) -> TextChange?) {
        let wasVisible = formatBarOverlay.isVisible
        edit(command)
        if wasVisible { hideBar(); showBar() }
    }

    public override func insertText(_ string: Any, replacementRange: NSRange) {
        if replacementRange.location == NSNotFound, let s = string as? String, s.utf16.count == 1, let c = s.utf16.first,
           Draft.reacts(to: c), complete({ $0.typing(c) }) {
            if c == 40 || c == 91 { insertMenuOverlay.addressTyped() } // [ around text makes a link
            return
        }
        super.insertText(string, replacementRange: replacementRange)
        guard replacementRange.location == NSNotFound, let s = string as? String else { return }
        if s == "/" { insertMenuOverlay.slashTyped() }
        if s == ":" { insertMenuOverlay.colonTyped() }
        if s == "/" || s == "(" || s == "#" { insertMenuOverlay.addressTyped() }
    }

    /// An address pasted over text becomes that text's link. Dropping, Services and rectangular selections are left alone.
    public override func paste(_ sender: Any?) { if !pasteImages(from: .general), !pasteLink(from: .general), !pasteMarkdown(from: .general), !pasteInCell(from: .general) { super.paste(sender) } }

    func pasteLink(from board: NSPasteboard) -> Bool {
        guard selectedRange().length > 0, let address = board.string(forType: .string).flatMap(LinkAddress.init(pasted:)) else { return false }
        return complete { $0.linking(to: address) }
    }

    public override func insertNewline(_ sender: Any?) { if !complete({ $0.cellBelow() ?? $0.newline() }) { super.insertNewline(sender) } }
    public override func insertTab(_ sender: Any?) { if !complete({ $0.nextCell(backward: false) ?? $0.indented(outward: false) ?? $0.indentedCode(outward: false) }) { super.insertTab(sender) } }
    public override func insertBacktab(_ sender: Any?) { if !complete({ $0.nextCell(backward: true) ?? $0.indented(outward: true) ?? $0.indentedCode(outward: true) }) { super.insertBacktab(sender) } }
    public override func deleteBackward(_ sender: Any?) { if !complete({ $0.deletingPair() }) { super.deleteBackward(sender) } }

    public override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(applyTableCommand(_:)): return validateTableItem(item)
        case #selector(moveLineUp(_:)), #selector(moveLineDown(_:)): return canMoveLines(down: item.action == #selector(moveLineDown(_:)))
        case #selector(applyFormat(_:)): return isEditable && !hasMarkedText()
        case #selector(paste(_:)): return super.validateMenuItem(item) || (isEditable && PastedImages.pictureType(on: .general) != nil)
        case #selector(performFindPanelAction(_:)): return (enclosingScrollView as? EditorView)?.canPerformFind(item) == true
        default: return super.validateMenuItem(item)
        }
    }

    private func complete(_ command: (Draft) -> TextChange?) -> Bool { Self.completes && edit(command) }

    var draft: Draft? { draft(at: selectedRanges.map(\.rangeValue)) }

    func draft(at selections: [NSRange]) -> Draft? {
        guard let editor = delegate as? EditorView, let storage = textStorage else { return nil }
        return Draft(storage.mutableString, editor.index, selections: selections)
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
