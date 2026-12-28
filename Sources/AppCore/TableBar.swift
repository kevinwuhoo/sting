import AppKit
import SourceHighlighting

/// The bar over the table that the caret is in, with every table command as a button.
final class TableBar: FloatingBar {
    private static let groups: [[TableCommand]] = [
        [.headerRow],
        [.alignLeft, .alignCenter, .alignRight],
        [.insertRowAbove, .insertRowBelow, .moveRowUp, .moveRowDown, .deleteRow],
        [.insertColumnLeft, .insertColumnRight, .moveColumnLeft, .moveColumnRight, .deleteColumn],
        [.deleteTable],
    ]
    private let controls = groups.map { _ in NSSegmentedControl() }
    private let press: (TableCommand) -> Void

    init(press: @escaping (TableCommand) -> Void) {
        self.press = press
        super.init(label: "Table")
        for (control, group) in zip(controls, Self.groups) {
            control.segmentCount = group.count
            control.trackingMode = group[0] == .headerRow || group[0] == .alignLeft ? .selectAny : .momentary
            control.controlSize = .large
            control.refusesFirstResponder = true
            control.target = self
            control.action = #selector(pressed)
            for (i, command) in group.enumerated() { control.setImage(command.icon, forSegment: i) }
            addSubview(control)
        }
    }

    /// Shows what the selected cells have, and what can be done with them.
    func update(_ state: SourceTextView.TableState) {
        for (control, group) in zip(controls, Self.groups) {
            for (i, command) in group.enumerated() {
                control.setEnabled(state.found?.commands.contains(command) == true, forSegment: i)
                if control.trackingMode == .selectAny { control.setSelected(state.isOn(command), forSegment: i) }
                let title = state.title(of: command)
                if control.toolTip(forSegment: i) != title {
                    control.setToolTip(title, forSegment: i)
                    control.image(forSegment: i)?.accessibilityDescription = title
                }
            }
        }
    }

    /// One row where the buttons get enough room, and otherwise two or three.
    func fit(_ maxWidth: CGFloat) {
        let gap = 6.0, rowHeight = 40.0
        func width(_ rows: [NSSegmentedControl]) -> CGFloat {
            let count = rows.reduce(0) { $0 + $1.segmentCount }
            return min(34, ((maxWidth - gap * CGFloat(rows.count + 1)) / CGFloat(count)).rounded(.down))
        }
        let general = [controls[0], controls[1], controls[4]], row = controls[2], column = controls[3]
        let rows = width(controls) >= 28 ? [controls] : width([row, column]) >= 22 ? [general, [row, column]] : [general, [row], [column]]
        let segment = rows.map(width).min()!
        var size = NSSize(width: 0, height: rowHeight + CGFloat(rows.count - 1) * (rowHeight - gap))
        for (i, row) in rows.enumerated() {
            var x = gap
            for control in row {
                for s in 0..<control.segmentCount where control.width(forSegment: s) != segment { control.setWidth(segment, forSegment: s) }
                control.sizeToFit()
                control.setFrameOrigin(NSPoint(x: x, y: CGFloat(rows.count - 1 - i) * (rowHeight - gap) + ((rowHeight - control.frame.height) / 2).rounded()))
                x = control.frame.maxX + gap
            }
            size.width = max(size.width, x)
        }
        if frame.size != size { setFrameSize(size) }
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

private extension TableCommand {
    /// A row is a wide box and a column a tall one, with what happens to it beside it.
    var icon: NSImage {
        let symbol: String? = switch self {
        case .alignLeft: "text.alignleft"
        case .alignCenter: "text.aligncenter"
        case .alignRight: "text.alignright"
        case .deleteTable: "trash"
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
    /// The table that the bar belongs to, as of an edit.
    struct BarTable { var edit: Int, lines: ClosedRange<Int> }

    private static let tableBarKey = "hidesTableBar"
    static var showsTableBar: Bool {
        get { !defaults.bool(forKey: tableBarKey) }
        set { defaults.set(!newValue, forKey: tableBarKey) }
    }
    /// Reading a larger table takes too long to do it after every move of the caret.
    private static let tableBarLimit = (lines: 2_000, characters: 200_000)

    var isTableBarVisible: Bool { tableBar?.isHidden == false }

    @objc func toggleTableBar(_ sender: Any?) {
        Self.showsTableBar.toggle()
        dismissedTable = nil
        for window in NSApp.windows { (window.firstResponder as? SourceTextView)?.updateTableBar() }
    }

    /// Call when the user has moved the caret or typed. The work waits for a pause, so typing never pays for it.
    /// Only leaving the table shows at once, because the bar may be over the text there.
    func tableBarMayChange() {
        let mayBeInTable = Self.showsTableBar && slash == nil && caretMayBeInTable
        if !mayBeInTable { hideTableBar() }
        guard mayBeInTable || dismissedTable != nil else { return }
        cancelTableBar()
        isTableBarDue = true
        perform(#selector(updateTableBar), with: nil, afterDelay: Self.barDelay)
    }

    private func cancelTableBar() {
        guard isTableBarDue else { return }
        isTableBarDue = false
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(updateTableBar), object: nil)
    }

    func hideTableBar() {
        cancelTableBar()
        barTable = nil
        isTableBarHeld = false
        if isTableBarVisible { tableBar?.isHidden = true }
    }

    /// Escape: it stays away until the caret has left the table.
    func dismissTableBar() {
        dismissedTable = barTable?.lines.lowerBound
        hideTableBar()
    }

    /// Whether Escape was for this table.
    private func isDismissed(_ lines: ClosedRange<Int>) -> Bool { dismissedTable == lines.lowerBound }

    private var caretTable: ClosedRange<Int>? {
        guard let editor = delegate as? EditorView, caretMayBeInTable, isTableShort, currentTable.found != nil else { return nil }
        return draft?.tableLines(around: editor.index.line(at: selectedRange().location))
    }

    private var caretMayBeInTable: Bool {
        guard let editor = delegate as? EditorView else { return false }
        return editor.hasBar(editor.index.line(at: selectedRange().location))
    }

    /// Whether the lines around the caret, up to the next empty ones, are few enough to read.
    private var isTableShort: Bool {
        guard let index = (delegate as? EditorView)?.index else { return false }
        let line = index.line(at: selectedRange().location), limit = Self.tableBarLimit
        func isFilled(_ line: Int) -> Bool { index.contentEnd(of: line) > index.start(of: line) }
        var first = line, last = line
        while last - first < limit.lines, first > 0, isFilled(first - 1) { first -= 1 }
        while last - first < limit.lines, last + 1 < index.count, isFilled(last + 1) { last += 1 }
        return last - first < limit.lines && index.contentEnd(of: last) - index.start(of: first) <= limit.characters
    }

    /// Whether the selection covers more than one cell. Then it is about rows and columns, not about text.
    var selectsSeveralCells: Bool {
        guard Self.showsTableBar, let lines = caretTable, !isDismissed(lines), let found = currentTable.found else { return false }
        return found.rows * found.columns > 1
    }

    @objc func updateTableBar() {
        cancelTableBar()
        guard let editor = delegate as? EditorView, window?.firstResponder === self, isEditable, !hasMarkedText(), !isWritingToolsActive, slash == nil,
              !isBarVisible, !isBarDue else { return hideTableBar() }
        let table = caretTable
        if let table, isDismissed(table) { return hideTableBar() }
        dismissedTable = nil
        guard Self.showsTableBar, let lines = table else { return hideTableBar() }
        let bar = tableBar ?? TableBar { [weak self] in self?.pressTableBar($0) }
        if tableBar == nil {
            bar.isHidden = true
            tableBar = bar
            addSubview(bar)
        }
        bar.update(currentTable)
        barTable = BarTable(edit: editor.editCount, lines: lines)
        placeTableBar()
    }

    private func pressTableBar(_ command: TableCommand) {
        let isUnderPointer = window.map { tableBar?.frame.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) == true } ?? false
        applyFromTableBar(command, keepsPlace: isUnderPointer)
    }

    /// The bar stays under the pointer, for more clicks, until the pointer moves away.
    func applyFromTableBar(_ command: TableCommand, keepsPlace: Bool) {
        guard let bar = tableBar else { return }
        let place = bar.frame.offsetBy(dx: -visibleRect.minX, dy: -visibleRect.minY)
        hideTableButtons()
        edit { $0.applying(command) }
        updateTableBar()
        guard keepsPlace, isTableBarVisible, bar.frame.size == place.size else { return }
        isTableBarHeld = true
        bar.setFrameOrigin(NSPoint(x: place.minX + visibleRect.minX, y: place.minY + visibleRect.minY))
    }

    func releaseTableBar() {
        guard isTableBarHeld else { return }
        isTableBarHeld = false
        placeTableBar()
    }

    /// The row on the screen that the caret is in. A long line has several.
    private var caretRow: NSRect {
        guard let layoutManager, let length = textStorage?.length, length > 0 else { return .zero }
        let glyph = layoutManager.glyphIndexForCharacter(at: min(selectedRange().location, length - 1))
        return layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    /// Call when the layout or the scroll position has changed. It goes above the table, or below it where there is no
    /// room. In a table that fills the pane it stays at an edge, away from the caret.
    func placeTableBar() {
        guard let barTable, let bar = tableBar, let editor = delegate as? EditorView, barTable.edit == editor.editCount, !isTableBarHeld else { return }
        let seen = visibleRect, visible = editor.visibleLines(), lines = barTable.lines
        guard lines.overlaps(visible) else { return bar.isHidden = true }
        let first = editor.textRect(ofLine: max(lines.lowerBound, visible.lowerBound)), last = editor.textRect(ofLine: min(lines.upperBound, visible.upperBound - 1))
        guard !first.isNull, !last.isNull else { return bar.isHidden = true }
        bar.fit(seen.width - 16)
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
        for button in tableButtons where !button.isHidden && button.frame.intersects(bar.frame) { button.isHidden = true }
    }
}
