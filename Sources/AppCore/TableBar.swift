import AppKit
import SourceEditing

/// The bar over the table that the caret is in: how its columns are aligned, and whether it has a header. Everything else about rows and columns is in the menus.
final class TableBar: FloatingBar {
    private static let groups: [[TableCommand]] = [[.alignLeft, .alignCenter, .alignRight], [.headerRow]]
    private let controls = groups.map { _ in NSSegmentedControl() }
    private let press: (TableCommand) -> Void

    init(press: @escaping (TableCommand) -> Void) {
        self.press = press
        super.init(label: "Table")
        let gap = 6.0, height = 40.0
        for (control, group) in zip(controls, Self.groups) {
            control.segmentCount = group.count
            control.trackingMode = .selectAny
            control.controlSize = .large
            control.refusesFirstResponder = true
            control.target = self
            control.action = #selector(pressed)
            for (i, command) in group.enumerated() {
                control.setImage(command.icon, forSegment: i)
                control.setToolTip(command.title, forSegment: i)
                control.setWidth(34, forSegment: i)
            }
            control.sizeToFit()
            control.setFrameOrigin(NSPoint(x: (subviews.last?.frame.maxX ?? 0) + gap, y: ((height - control.frame.height) / 2).rounded()))
            addSubview(control)
        }
        setFrameSize(NSSize(width: controls[1].frame.maxX + gap, height: height))
    }

    /// Shows what the selected cells have.
    func update(_ state: SourceTextView.TableState) {
        for (control, group) in zip(controls, Self.groups) {
            for (i, command) in group.enumerated() {
                control.setEnabled(state.found?.commands.contains(command) == true, forSegment: i)
                control.setSelected(state.isOn(command), forSegment: i)
            }
        }
    }

    @objc private func pressed(_ control: NSSegmentedControl) {
        if let command = command(control, control.selectedSegment) { press(command) }
    }

    /// What a click on the button does.
    func command(_ control: NSSegmentedControl, _ segment: Int) -> TableCommand? {
        guard let group = controls.firstIndex(of: control), Self.groups[group].indices.contains(segment) else { return nil }
        return Self.groups[group][segment]
    }

    /// Where a command is, for tests.
    func button(_ command: TableCommand) -> (control: NSSegmentedControl, segment: Int) {
        let group = Self.groups.firstIndex { $0.contains(command) }!
        return (controls[group], Self.groups[group].firstIndex(of: command)!)
    }
}

// MARK: - Icons

extension TableCommand {
    /// A row is a wide box and a column a tall one, with what happens to it beside it.
    var icon: NSImage {
        let symbol: String? = switch self {
        case .alignLeft: "text.alignleft"
        case .alignCenter: "text.aligncenter"
        case .alignRight: "text.alignright"
        default: nil
        }
        if let symbol {
            return NSImage(systemSymbolName: symbol, accessibilityDescription: title)!.withSymbolConfiguration(.init(pointSize: 14, weight: .medium))!
        }
        // Drawn for a row, with the mark above it. Turned over for below, and on its side for columns.
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            func stroke(_ lines: [[NSPoint]]) {
                let path = NSBezierPath()
                path.lineWidth = 1.5
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                for line in lines { path.move(to: line[0]); line.dropFirst().forEach(path.line) }
                path.stroke()
            }
            func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: y) }
            if self == .headerRow {
                let table = NSBezierPath(roundedRect: NSRect(x: 1.75, y: 2.75, width: 14.5, height: 12.5), xRadius: 2.5, yRadius: 2.5)
                NSGraphicsContext.saveGraphicsState()
                table.addClip()
                NSRect(x: 0, y: 10.5, width: 18, height: 6).fill()
                NSGraphicsContext.restoreGraphicsState()
                table.lineWidth = 1.5
                table.stroke()
                stroke([[p(2, 6.75), p(16, 6.75)], [p(9, 3), p(9, 10)]])
                return true
            }
            let turn = NSAffineTransform()
            turn.translateX(by: 9, yBy: 9)
            switch self {
            case .insertRowBelow, .moveRowDown: turn.rotate(byDegrees: 180)
            case .insertColumnLeft, .moveColumnLeft, .deleteColumn: turn.rotate(byDegrees: 90)
            case .insertColumnRight, .moveColumnRight: turn.rotate(byDegrees: -90)
            default: break
            }
            turn.translateX(by: -9, yBy: -9)
            turn.concat()
            let box = NSBezierPath(roundedRect: NSRect(x: 1.75, y: 1.75, width: 14.5, height: 5), xRadius: 1.5, yRadius: 1.5)
            box.lineWidth = 1.5
            box.stroke()
            switch self {
            case .insertRowAbove, .insertRowBelow, .insertColumnLeft, .insertColumnRight: stroke([[p(9, 9.75), p(9, 16.25)], [p(5.75, 13), p(12.25, 13)]])
            case .deleteRow, .deleteColumn: stroke([[p(6.5, 10.5), p(11.5, 15.5)], [p(6.5, 15.5), p(11.5, 10.5)]])
            default: stroke([[p(9, 9.75), p(9, 16)], [p(6, 13.25), p(9, 16.25), p(12, 13.25)]])
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = title
        return image
    }
}

// MARK: - When it appears

extension SourceTextView {
    static var showsTableBar: Bool {
        get { Preference.tableBar.isOn }
        set { Preference.tableBar.isOn = newValue }
    }

    @objc func updateTableBar() { tableBarOverlay.update() }
}

final class TableBarOverlay: SourceOverlay {
    /// The table that the bar belongs to, as of an edit.
    private struct Table { var edit: Int, lines: ClosedRange<Int> }

    /// Reading a larger table takes too long to do it after every move of the caret.
    private static let limit = (lines: 2_000, characters: 200_000)

    private(set) var bar: TableBar?
    private var table: Table?
    /// It is about to look whether there is a table.
    private(set) var isDue = false
    private var isHeld = false, hasLostFocus = false
    /// The first line of the table where Escape has hidden the bar.
    private var dismissed: Int?

    var isVisible: Bool { bar?.isHidden == false }

    override func textChanged(byUser: Bool) { if byUser || table != nil { mayChange() } }
    override func selectionChanged(byUser: Bool) { if byUser { mayChange() } }
    override func scrolled() { layoutChanged() }
    override func userWillAct() { release() }
    override func pointerReleased() { mayChange() }
    override func pointerMoved(to point: NSPoint) { release() }
    override func pointerLeft() { release() }
    override func focusLost() {
        hide()
        hasLostFocus = true
    }
    /// Back from the Find bar, say. Not when a document opens: then nobody has put the caret anywhere yet.
    override func focusGained() { if hasLostFocus { mayChange() } }
    override var shown: [NSView] { bar.map { $0.isHidden ? [] : [$0] } ?? [] }

    func settingChanged() {
        dismissed = nil
        update()
    }

    /// Call when the user has moved the caret or typed. The work waits for a pause, so typing never pays for it.
    /// Only leaving the table shows at once, because the bar may be over the text there.
    private func mayChange() {
        let mayBeInTable = SourceTextView.showsTableBar && !textView.insertMenuOverlay.isOpen && caretMayBeInTable
        if !mayBeInTable { hide() }
        guard mayBeInTable || dismissed != nil else { return }
        cancel()
        isDue = true
        textView.perform(#selector(SourceTextView.updateTableBar), with: nil, afterDelay: SourceTextView.barDelay)
    }

    private func cancel() {
        guard isDue else { return }
        isDue = false
        NSObject.cancelPreviousPerformRequests(withTarget: textView, selector: #selector(SourceTextView.updateTableBar), object: nil)
    }

    func hide() {
        cancel()
        table = nil
        isHeld = false
        if isVisible { bar?.isHidden = true }
    }

    /// It stays away until the caret has left the table.
    override func handlesEscape() -> Bool {
        if isDue { update() } // about to appear
        guard isVisible else { return false }
        dismissed = table?.lines.lowerBound
        hide()
        return true
    }

    /// Whether Escape was for this table.
    private func isDismissed(_ lines: ClosedRange<Int>) -> Bool { dismissed == lines.lowerBound }

    private var caretTable: ClosedRange<Int>? {
        guard let editor, caretMayBeInTable, isTableShort, textView.currentTable.found != nil else { return nil }
        return textView.draft?.tableLines(around: editor.index.line(at: textView.selectedRange().location))
    }

    private var caretMayBeInTable: Bool {
        guard let editor else { return false }
        return editor.hasBar(editor.index.line(at: textView.selectedRange().location))
    }

    /// Whether the lines around the caret, up to the next empty ones, are few enough to read.
    private var isTableShort: Bool {
        guard let index = editor?.index else { return false }
        let line = index.line(at: textView.selectedRange().location), limit = Self.limit
        func isFilled(_ line: Int) -> Bool { index.contentEnd(of: line) > index.start(of: line) }
        var first = line, last = line
        while last - first < limit.lines, first > 0, isFilled(first - 1) { first -= 1 }
        while last - first < limit.lines, last + 1 < index.count, isFilled(last + 1) { last += 1 }
        return last - first < limit.lines && index.contentEnd(of: last) - index.start(of: first) <= limit.characters
    }

    func update() {
        cancel()
        let formatBar = textView.formatBarOverlay
        guard let editor, textView.window?.firstResponder === textView, textView.isEditable, !textView.hasMarkedText(), !textView.isWritingToolsActive,
              !textView.insertMenuOverlay.isOpen, !formatBar.isVisible, !formatBar.isDue else { return hide() }
        let lines = caretTable
        if let lines, isDismissed(lines) { return hide() }
        dismissed = nil
        guard SourceTextView.showsTableBar, let lines else { return hide() }
        let bar = bar ?? makeBar()
        bar.update(textView.currentTable)
        table = Table(edit: editor.editCount, lines: lines)
        layoutChanged()
    }

    private func makeBar() -> TableBar {
        let bar = TableBar { [weak self] in self?.press($0) }
        bar.isHidden = true
        self.bar = bar
        textView.addSubview(bar)
        return bar
    }

    private func press(_ command: TableCommand) {
        let isUnderPointer = textView.window.map { bar?.frame.contains(textView.convert($0.mouseLocationOutsideOfEventStream, from: nil)) == true } ?? false
        apply(command, keepsPlace: isUnderPointer)
    }

    /// The bar stays under the pointer, for more clicks, until the pointer moves away.
    func apply(_ command: TableCommand, keepsPlace: Bool) {
        guard let bar else { return }
        let seen = textView.visibleRect, place = bar.frame.offsetBy(dx: -seen.minX, dy: -seen.minY)
        textView.tableButtonsOverlay.hide()
        textView.edit { $0.applying(command) }
        update()
        guard keepsPlace, isVisible, bar.frame.size == place.size else { return }
        isHeld = true
        bar.setFrameOrigin(NSPoint(x: place.minX + textView.visibleRect.minX, y: place.minY + textView.visibleRect.minY))
    }

    func release() {
        guard isHeld else { return }
        isHeld = false
        layoutChanged()
    }

    /// The row on the screen that the caret is in. A long line has several.
    private var caretRow: NSRect {
        guard let layoutManager = textView.layoutManager, let length = textView.textStorage?.length, length > 0 else { return .zero }
        let glyph = layoutManager.glyphIndexForCharacter(at: min(textView.selectedRange().location, length - 1))
        return layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
    }

    override var followsLayout: Bool { isVisible }

    /// It goes above the table, or below it where there is no room. In a table that fills the pane it stays at an edge,
    /// away from the caret.
    override func layoutChanged() {
        guard let table, let bar, let editor, table.edit == editor.editCount, !isHeld else { return }
        let seen = textView.visibleRect, visible = editor.visibleLines(), lines = table.lines
        guard lines.overlaps(visible) else { return bar.isHidden = true }
        let first = editor.textRect(ofLine: max(lines.lowerBound, visible.lowerBound)), last = editor.textRect(ofLine: min(lines.upperBound, visible.upperBound - 1))
        guard !first.isNull, !last.isNull else { return bar.isHidden = true }
        let height = bar.frame.height, above = first.minY - height - 6, below = last.maxY + TableButton.side + 8
        let y: CGFloat
        if lines.lowerBound >= visible.lowerBound, above >= seen.minY + 4 {
            y = above
        } else if lines.upperBound < visible.upperBound, below + height <= seen.maxY - 4 {
            y = below
        } else {
            let caret = caretRow
            y = caret.minY < seen.minY + height + 8 && caret.maxY > seen.minY ? seen.maxY - height - 4 : seen.minY + 4
        }
        bar.setFrameOrigin(NSPoint(x: max(seen.minX + 8, min(first.minX, seen.maxX - bar.frame.width - 8)).rounded(), y: y.rounded()))
        bar.isHidden = false
        textView.tableButtonsOverlay.makeRoom(for: bar.frame)
    }
}
