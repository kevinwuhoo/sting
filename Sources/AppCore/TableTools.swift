import AppKit
import SourceEditing
import SourceHighlighting

// MARK: - The commands in menus

extension TableCommand {
    var title: String {
        switch self {
        case .headerRow: "Header Row"
        case .insertRowAbove: "Insert Row Above"
        case .insertRowBelow: "Insert Row Below"
        case .insertColumnLeft: "Insert Column Left"
        case .insertColumnRight: "Insert Column Right"
        case .moveRowUp: "Move Row Up"
        case .moveRowDown: "Move Row Down"
        case .moveColumnLeft: "Move Column Left"
        case .moveColumnRight: "Move Column Right"
        case .alignLeft: "Align Left"
        case .alignCenter: "Align Center"
        case .alignRight: "Align Right"
        case .deleteRow: "Delete Row"
        case .deleteColumn: "Delete Column"
        }
    }

    /// Without a target they go to the text with the keyboard.
    @MainActor static func menuItems(target: AnyObject? = nil) -> [NSMenuItem] {
        let groups: [[TableCommand]] = [
            [.headerRow],
            [.insertRowAbove, .insertRowBelow, .insertColumnLeft, .insertColumnRight], [.moveRowUp, .moveRowDown, .moveColumnLeft, .moveColumnRight],
            [.alignLeft, .alignCenter, .alignRight], [.deleteRow, .deleteColumn],
        ]
        return groups.enumerated().flatMap { i, group in
            (i > 0 ? [.separator()] : []) + group.map { command in
                let item = NSMenuItem(title: command.title, action: #selector(SourceTextView.applyTableCommand(_:)), keyEquivalent: "")
                item.tag = command.rawValue
                item.image = command.icon
                item.target = target
                return item
            }
        }
    }
}

extension SourceTextView {
    /// What the menus need to know, kept until the text or selection changes, because they ask once for every item.
    struct TableState { var edit: Int, selection: [NSValue], found: (commands: Set<TableCommand>, rows: Int, columns: Int)?, alignment: TableCommand?, hasHeader: Bool, isAtTop: Bool

        func isOn(_ command: TableCommand) -> Bool { command == alignment || command == .headerRow && hasHeader }

        func title(of command: TableCommand) -> String {
            let count = command == .deleteRow ? found?.rows ?? 1 : command == .deleteColumn ? found?.columns ?? 1 : 1
            return count > 1 ? "Delete \(count) \(command == .deleteRow ? "Rows" : "Columns")" : command.title
        }
    }

    var currentTable: TableState {
        let edit = (delegate as? EditorView)?.editCount ?? 0
        if let tableState, tableState.edit == edit, tableState.selection == selectedRanges { return tableState }
        let draft = draft, state = TableState(edit: edit, selection: selectedRanges, found: draft?.tableCommands(), alignment: draft?.activeAlignment(), hasHeader: draft?.tableHasHeader() == true, isAtTop: draft?.isAtTopOfTable() == true)
        tableState = state
        return state
    }

    @objc func applyTableCommand(_ sender: NSMenuItem) {
        guard let command = TableCommand(rawValue: sender.tag) else { return }
        hideTableButtons()
        edit { $0.applying(command) }
    }

    func validateTableItem(_ item: NSMenuItem) -> Bool {
        guard let command = TableCommand(rawValue: item.tag), isEditable, !hasMarkedText() else { return false }
        let state = currentTable
        item.state = state.isOn(command) ? .on : .off
        item.title = state.title(of: command)
        return state.found?.commands.contains(command) == true
    }

    /// Right-click in a table: its commands come first, for the cell under the pointer.
    public override func menu(for event: NSEvent) -> NSMenu? {
        let before = selectedRanges
        guard let menu = super.menu(for: event) else { return nil } // selects the word under the pointer
        for item in menu.items where item.representedObject as? String == Self.tableItem { menu.removeItem(item) }
        guard isEditable, !hasMarkedText(), let editor = delegate as? EditorView else { return menu }
        let location = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        guard draft?.tableLines(around: editor.index.line(at: location)) != nil else { return menu }
        if !selectedRanges.contains(where: { NSLocationInRange(location, $0.rangeValue) || $0.rangeValue.upperBound == location }) {
            setSelectedRange(NSRange(location: location, length: 0))
        }
        // Between two cells that word is the bar, which would count as both.
        if selectedRanges != before, let found = currentTable.found, found.rows * found.columns > 1 { setSelectedRange(NSRange(location: location, length: 0)) }
        guard currentTable.found != nil else { return menu }
        for item in (TableCommand.menuItems(target: self) + [.separator()]).reversed() {
            item.representedObject = Self.tableItem
            menu.insertItem(item, at: 0)
        }
        return menu
    }
    private static let tableItem = "table"
}

// MARK: - The + buttons

/// A small + beside or below a table. A subview of the text view, like the formatting bar.
final class TableButton: NSView {
    static let side = 18.0
    let isRow: Bool
    private let press: () -> Void
    private var isHovered = false { didSet { needsDisplay = true } }

    init(isRow: Bool, press: @escaping () -> Void) {
        self.isRow = isRow
        self.press = press
        super.init(frame: NSRect(origin: .zero, size: NSSize(width: Self.side, height: Self.side)))
        isHidden = true
        toolTip = isRow ? "Add Row" : "Add Column"
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(toolTip)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        (isHovered ? NSColor.controlAccentColor : .windowBackgroundColor).setFill()
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        shape.fill()
        if !isHovered { NSColor.separatorColor.setStroke(); shape.stroke() }
        (isHovered ? NSColor.white : .secondaryLabelColor).setStroke()
        let plus = NSBezierPath()
        plus.lineWidth = 1.5
        plus.lineCapStyle = .round
        for (x, y) in [(4.0, 0.0), (0, 4)] {
            plus.move(to: NSPoint(x: bounds.midX - x, y: bounds.midY - y))
            plus.line(to: NSPoint(x: bounds.midX + x, y: bounds.midY + y))
        }
        plus.stroke()
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func viewDidHide() { super.viewDidHide(); isHovered = false }
    override func mouseDown(with event: NSEvent) {} // must not reach the text below
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        let old = frame
        press()
        // It stays under the pointer, for more clicks, until the pointer moves away.
        guard let view = superview as? SourceTextView else { return }
        let point = view.convert(event.locationInWindow, from: nil)
        view.updateTableButtons(at: point)
        if old.contains(point), view.tableButtons.contains(where: { !$0.isHidden }) { frame = old; isHidden = false }
    }
    override func rightMouseDown(with event: NSEvent) {}
    override func accessibilityPerformPress() -> Bool { press(); return true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

extension SourceTextView {
    /// The table last found under the pointer, or the line where there was none.
    struct HoveredTable { var edit: Int, lines: ClosedRange<Int>, isTable: Bool }

    private static let tableButtonsKey = "hidesTableButtons"
    static var showsTableButtons: Bool {
        get { !defaults.bool(forKey: tableButtonsKey) }
        set { defaults.set(!newValue, forKey: tableButtonsKey) }
    }

    @objc func toggleTableButtons(_ sender: Any?) {
        Self.showsTableButtons.toggle()
        hideTableButtons()
    }

    /// Runs on every key and does nothing unless they are shown.
    func hideTableButtons() { for button in tableButtons where !button.isHidden { button.isHidden = true } }

    /// Call when the pointer has moved, with its place in the view. Typing never gets here.
    func updateTableButtons(at point: NSPoint) {
        guard Self.showsTableButtons, isEditable, !hasMarkedText(), !isBarVisible, !isBarDue, slash == nil, visibleRect.contains(point),
              let editor = delegate as? EditorView, let lines = hoveredTable(at: point, editor) else { return hideTableButtons() }
        let visible = editor.visibleLines(), shown = lines.clamped(to: visible.lowerBound...visible.upperBound - 1)
        let area = shown.reduce(NSRect.null) { $0.union(editor.textRect(ofLine: $1)) }
        guard !area.isNull, area.insetBy(dx: -30, dy: -24).contains(point) else { return hideTableButtons() }
        if tableButtons.isEmpty {
            tableButtons = [true, false].map { isRow in TableButton(isRow: isRow) { [weak self] in self?.addToTable(isRow: isRow) } }
            tableButtons.forEach(addSubview)
        }
        let row = tableButtons[0], column = tableButtons[1], right = min(area.maxX, visibleRect.maxX - TableButton.side - 6)
        // Right of the text there, if a list or heading follows without an empty line.
        let next = lines.upperBound + 1 < editor.index.count ? editor.textRect(ofLine: lines.upperBound + 1) : .null
        let x = max((area.minX + right - row.frame.width) / 2, next.isNull ? 0 : next.maxX + 8)
        row.setFrameOrigin(NSPoint(x: x.rounded(), y: (area.maxY + 1).rounded()))
        row.isHidden = lines.upperBound >= visible.upperBound || row.frame.maxX > min(area.maxX + 30, visibleRect.maxX) // further away the pointer would not reach it
        column.setFrameOrigin(NSPoint(x: (right + 5).rounded(), y: (max(area.minY, visibleRect.minY) + (min(area.maxY, visibleRect.maxY) - max(area.minY, visibleRect.minY) - column.frame.height) / 2).rounded()))
        column.isHidden = false
        if isTableBarVisible, let bar = tableBar?.frame { for button in tableButtons where button.frame.intersects(bar) { button.isHidden = true } }
    }

    /// Looks at the line under the pointer and, just below a table, at the one above.
    private func hoveredTable(at point: NSPoint, _ editor: EditorView) -> ClosedRange<Int>? {
        let line = min(Int(editor.line(atY: point.y)), editor.index.count - 1)
        if let hovered, hovered.edit == editor.editCount, hovered.lines.contains(line) || (hovered.isTable && hovered.lines.upperBound + 1 == line) { return hovered.isTable ? hovered.lines : nil }
        for line in [line, line - 1] where line >= 0 && editor.hasBar(line) {
            if let lines = draft?.tableLines(around: line) {
                hovered = HoveredTable(edit: editor.editCount, lines: lines, isTable: true)
                return lines
            }
        }
        hovered = HoveredTable(edit: editor.editCount, lines: line...line, isTable: false)
        return nil
    }

    private func addToTable(isRow: Bool) {
        guard let hovered, hovered.isTable, let editor = delegate as? EditorView, hovered.edit == editor.editCount, let draft, isEditable, !hasMarkedText() else { return }
        // Below the last row in its first column, or to the right of the last column in the head.
        let line = isRow ? hovered.lines.upperBound : hovered.lines.lowerBound, cells = draft.cells(line)
        guard let cell = isRow ? cells.first : cells.last else { return }
        hideTableButtons()
        window?.makeFirstResponder(self)
        setSelectedRange(NSRange(location: editor.index.start(of: line) + cell.lowerBound, length: 0))
        edit { $0.applying(isRow ? .insertRowBelow : .insertColumnRight) }
    }
}
