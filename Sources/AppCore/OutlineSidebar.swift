import AppKit
import MarkdownCore

/// The table of contents: the document's headings as a tree.
final class OutlineSidebar: NSScrollView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    static let width = 220.0

    /// A heading in the tree. It keeps its identity while its text or place changes, and with it whether it is open.
    final class Node {
        fileprivate(set) var heading: OutlineHeading
        fileprivate(set) var children: [Node] = []
        fileprivate weak var parent: Node?
        fileprivate var isClosed = false
        fileprivate init(_ heading: OutlineHeading) { self.heading = heading }
    }

    /// Clicks leave the keyboard where it was, so that typing can go on. The list of files is one too.
    class ListView: NSOutlineView {
        private var isClicked = false
        override var acceptsFirstResponder: Bool { !isClicked && NSApp.currentEvent?.type != .leftMouseDown && super.acceptsFirstResponder }
        override func mouseDown(with event: NSEvent) {
            isClicked = true
            super.mouseDown(with: event) // returns when the button is released
            isClicked = false
        }
    }

    let list: NSOutlineView = ListView()
    let emptyNote = NSTextField(wrappingLabelWithString: "No Headings\nStart a line with # to add one.")
    /// The user picked the heading on this line.
    var onSelect: (Int) -> Void = { _ in }

    private(set) var headings: [OutlineHeading] = []
    private var nodes: [Node] = []
    private var roots: [Node] = []
    private(set) var current: Node?
    private var isUpdating = false

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 700))
        let column = NSTableColumn(identifier: .init("heading"))
        list.addTableColumn(column)
        list.outlineTableColumn = column
        list.headerView = nil
        list.style = .sourceList
        list.rowSizeStyle = .custom
        list.rowHeight = 24
        list.indentationPerLevel = 12
        list.backgroundColor = .windowBackgroundColor
        list.dataSource = self
        list.delegate = self
        list.target = self
        list.action = #selector(clicked)
        list.setAccessibilityLabel("Table of contents")
        documentView = list
        hasVerticalScroller = true
        backgroundColor = .windowBackgroundColor

        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        let text = NSMutableAttributedString(string: emptyNote.stringValue, attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: centered,
        ])
        text.addAttribute(.font, value: NSFont.systemFont(ofSize: 13, weight: .medium), range: NSRange(location: 0, length: 11))
        emptyNote.attributedStringValue = text
        emptyNote.isSelectable = false
        emptyNote.isHidden = true
        addSubview(emptyNote)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func tile() {
        super.tile()
        list.sizeLastColumnToFit()
        let size = emptyNote.sizeThatFits(NSSize(width: max(bounds.width - 24, 0), height: .greatestFiniteMagnitude))
        emptyNote.frame = NSRect(x: 12, y: ((bounds.height - size.height) * 0.4).rounded(), width: bounds.width - 24, height: size.height)
    }

    // MARK: Content

    /// Takes on a new list of headings. Rows are only built again when the tree changes, not when a title does.
    func show(_ new: [OutlineHeading]) {
        emptyNote.isHidden = !new.isEmpty
        guard new != headings else { return }
        let change = OutlineChange(from: headings, to: new)
        let keepsShape = change.old == change.new && change.old.allSatisfy { headings[$0].level == new[$0].level }
        headings = new
        if keepsShape {
            for i in change.new {
                nodes[i].heading = new[i]
                let row = list.row(forItem: nodes[i])
                if row >= 0, let cell = list.view(atColumn: 0, row: row, makeIfNecessary: false) as? NSTableCellView { fill(cell, nodes[i]) }
            }
        } else {
            replaceNodes(change)
            rebuildTree()
        }
    }

    /// Until the headings of another document are known.
    func clear() {
        show([])
        emptyNote.isHidden = true
    }

    /// Headings that were edited or moved keep their node.
    private func replaceNodes(_ change: OutlineChange) {
        let old = nodes[change.old]
        var added: [Node]
        if change.old.count == change.new.count {
            added = Array(old)
        } else {
            var known: [String: [Node]] = [:]
            for node in old.reversed() { known[node.heading.title, default: []].append(node) }
            added = change.new.map { known[headings[$0].title]?.popLast() ?? Node(headings[$0]) }
        }
        nodes.replaceSubrange(change.old, with: added)
        for i in change.new { nodes[i].heading = headings[i] }
    }

    private func rebuildTree() {
        roots = []
        var open: [Node] = []
        for node in nodes {
            node.children = []
            while let last = open.last, last.heading.level >= node.heading.level { open.removeLast() }
            node.parent = open.last
            if let parent = open.last { parent.children.append(node) } else { roots.append(node) }
            open.append(node)
        }
        let position = contentView.bounds.origin
        isUpdating = true
        list.reloadData()
        list.beginUpdates() // opening thousands of rows one at a time is ten times slower
        list.expandItem(nil, expandChildren: true)
        for node in nodes.reversed() where node.isClosed && !node.children.isEmpty { list.collapseItem(node) }
        list.endUpdates()
        isUpdating = false
        contentView.scroll(to: contentView.constrainBoundsRect(NSRect(origin: position, size: contentView.bounds.size)).origin)
        reflectScrolledClipView(contentView)
        selectCurrent()
    }

    // MARK: The section being read

    /// Marks the last heading that starts above `line`.
    func highlight(above line: Int) {
        let i = headings.count(above: line) - 1
        let node = nodes.indices.contains(i) ? nodes[i] : nil
        guard node !== current else { return }
        current = node
        let row = selectCurrent()
        if row >= 0 { list.scrollRowToVisible(row) }
    }

    /// The heading's row, or that of the closest one above it in the tree that is not folded away.
    private var currentRow: Int {
        var node = current, row = -1
        while let n = node, row < 0 { row = list.row(forItem: n); node = n.parent }
        return row
    }

    @discardableResult private func selectCurrent() -> Int {
        let row = currentRow
        guard row != list.selectedRow else { return row }
        isUpdating = true
        defer { isUpdating = false }
        if row < 0 { list.deselectAll(nil) } else { list.selectRowIndexes([row], byExtendingSelection: false) }
        return row
    }

    @objc private func clicked() { pick(list.clickedRow) }

    private func pick(_ row: Int) {
        guard let node = list.item(atRow: row) as? Node, let i = nodes.firstIndex(where: { $0 === node }) else { return }
        current = node
        selectCurrent()
        onSelect(headings[i].line)
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        // Folding the section being read selects the row that now stands in for it. That is not a pick.
        guard !isUpdating, list.selectedRow != currentRow else { return }
        if list.selectedRow < 0 { selectCurrent() } else { pick(list.selectedRow) } // the arrow keys, or a click
    }

    func outlineViewItemDidCollapse(_ notification: Notification) { didFold(notification, isClosed: true) }
    func outlineViewItemDidExpand(_ notification: Notification) { didFold(notification, isClosed: false) }
    private func didFold(_ notification: Notification, isClosed: Bool) {
        guard !isUpdating, let node = notification.userInfo?["NSObject"] as? Node else { return }
        node.isClosed = isClosed
        selectCurrent()
    }

    // MARK: Rows

    func outlineView(_ view: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { (item as? Node)?.children.count ?? roots.count }
    func outlineView(_ view: NSOutlineView, child i: Int, ofItem item: Any?) -> Any { (item as? Node)?.children[i] ?? roots[i] }
    func outlineView(_ view: NSOutlineView, isItemExpandable item: Any) -> Bool { !(item as! Node).children.isEmpty }
    func outlineView(_ view: NSOutlineView, typeSelectStringFor column: NSTableColumn?, item: Any) -> String? { (item as! Node).heading.title }

    func outlineView(_ view: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("heading")
        let cell = view.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? {
            let cell = NSTableCellView(frame: NSRect(x: 0, y: 0, width: 100, height: 24)), label = NSTextField(labelWithString: "")
            cell.identifier = id
            label.lineBreakMode = .byTruncatingTail
            label.allowsExpansionToolTips = true
            label.frame = NSRect(x: 0, y: 4, width: 100, height: 16)
            label.autoresizingMask = [.width, .minYMargin, .maxYMargin]
            cell.addSubview(label)
            cell.textField = label
            return cell
        }()
        fill(cell, item as! Node)
        return cell
    }

    private func fill(_ cell: NSTableCellView, _ node: Node) {
        cell.textField?.stringValue = node.heading.title
        cell.textField?.setAccessibilityLabel("\(node.heading.title), heading level \(node.heading.level)")
    }
}
