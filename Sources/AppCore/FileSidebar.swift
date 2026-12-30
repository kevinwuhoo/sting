import AppKit

/// The files of an open folder as a tree. It looks and behaves like the table of contents, which shares its place.
final class FileSidebar: NSScrollView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, NSTextFieldDelegate, FolderObserver {
    typealias Node = Folder.Node

    /// What the user can do with a file or folder.
    enum Command: Int { case open, openInNewTab, newFile, newFolder, rename, trash, reveal }

    private final class FilesView: OutlineSidebar.ListView {
        override func keyDown(with event: NSEvent) {
            guard let sidebar = delegate as? FileSidebar, sidebar.handles(event) else { return super.keyDown(with: event) }
        }
    }

    let folder: Folder
    let list: NSOutlineView = FilesView()
    let emptyNote = NSTextField(wrappingLabelWithString: "")
    /// Nil stands for the folder itself.
    var onCommand: (Command, Node?) -> Void = { _, _ in }
    /// The user is done with the list and wants to go on in the text.
    var onLeave: () -> Void = {}

    /// The file in the window, by its path in the folder. Its name is bold, wherever the selection is.
    private(set) var shownPath: String?
    private var renaming: (node: Node, field: NSTextField, done: (String?) -> Void)?
    private var hasMissedChanges = false

    init(folder: Folder) {
        self.folder = folder
        super.init(frame: NSRect(x: 0, y: 0, width: OutlineSidebar.width, height: 700))
        let column = NSTableColumn(identifier: .init("file"))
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
        list.setAccessibilityLabel("Files")
        let menu = NSMenu()
        menu.delegate = self
        menu.allowsContextMenuPlugIns = false // AppKit would end the menu with a line, even with nothing to put below it
        list.menu = menu
        documentView = list
        hasVerticalScroller = true
        backgroundColor = .windowBackgroundColor

        emptyNote.font = .systemFont(ofSize: 13, weight: .medium)
        emptyNote.textColor = .secondaryLabelColor
        emptyNote.alignment = .center
        emptyNote.isSelectable = false
        emptyNote.isHidden = true
        addSubview(emptyNote)

        folder.add(self)
        if folder.root.children == nil { Task { await folder.load(folder.root) } } else { showNote() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func tile() {
        super.tile()
        list.sizeLastColumnToFit()
        let size = emptyNote.sizeThatFits(NSSize(width: max(bounds.width - 24, 0), height: .greatestFiniteMagnitude))
        emptyNote.frame = NSRect(x: 12, y: ((bounds.height - size.height) * 0.4).rounded(), width: bounds.width - 24, height: size.height)
    }

    // MARK: Content

    func folder(_ folder: Folder, didChange node: Node) {
        guard renaming == nil else { return hasMissedChanges = true } // the name being typed would be lost
        let selected = selectedNode?.path, place = contentView.bounds.origin
        if node === folder.root { list.reloadData() } else if list.row(forItem: node) >= 0 { list.reloadItem(node, reloadChildren: true) } else { return }
        // Rows that are new objects, such as a file that was replaced by a folder, are found by path.
        if let selected, selectedNode?.path != selected { select(path: selected) }
        scroll(to: place)
        showNote()
    }

    /// As far as the list goes, which may have become shorter.
    func scroll(to place: NSPoint) {
        contentView.scroll(to: contentView.constrainBoundsRect(NSRect(origin: place, size: contentView.bounds.size)).origin)
        reflectScrolledClipView(contentView)
    }

    private func showNote() {
        emptyNote.stringValue = folder.isMissing ? "This folder can’t be found or read." : "No Markdown Files"
        emptyNote.isHidden = folder.root.children?.isEmpty != true
        tile()
    }

    /// Marks this file, and opens the folders around it.
    func show(_ path: String?) async {
        guard path != shownPath else { return select(path: path) }
        shownPath = path
        redrawNames()
        await reveal(path)
    }

    func reveal(_ path: String?) async {
        guard let path else { return select(path: nil) }
        let nodes = await folder.nodes(to: path)
        guard nodes.last?.path == path else { return select(path: nil) }
        for node in nodes.dropLast() { list.expandItem(node) }
        select(path: path)
        if list.selectedRow >= 0 { list.scrollRowToVisible(list.selectedRow) }
    }

    /// The folders that are open in the list, outermost first.
    var openFolders: [String] {
        (0..<list.numberOfRows).compactMap { list.item(atRow: $0) as? Node }.filter { list.isItemExpanded($0) }.map(\.path)
    }

    func openFolders(_ paths: [String]) async {
        for path in paths {
            guard let node = await folder.nodes(to: path).last, node.path == path, node.isFolder else { continue }
            list.expandItem(node)
        }
    }

    // MARK: Selection

    func node(atRow row: Int) -> Node? { row < 0 ? nil : list.item(atRow: row) as? Node }
    var selectedNode: Node? { node(atRow: list.selectedRow) }

    /// What to select once this node is gone, if it or something in it is selected now: the row that takes its place, or
    /// else the one above.
    func pathAfterRemoving(_ node: Node) -> String? {
        guard let selected = selectedNode?.path, selected == node.path || selected.hasPrefix(node.path + "/") else { return nil }
        let row = list.row(forItem: node)
        guard row >= 0 else { return nil }
        let below = (row + 1..<max(list.numberOfRows, row + 1)).first { list.level(forRow: $0) <= list.level(forRow: row) }
        return [below, row - 1].lazy.compactMap { $0.flatMap(self.node(atRow:)) }.first { !$0.isNote }?.path
    }

    func select(path: String?) {
        let row = path.flatMap { path in (0..<list.numberOfRows).first { node(atRow: $0)?.path == path } }
        if let row { list.selectRowIndexes([row], byExtendingSelection: false) } else { list.deselectAll(nil) }
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        // The second click of a double-click would close a folder that the first one opened.
        guard let node = node(atRow: list.clickedRow), (event?.clickCount ?? 1) < 2 else { return }
        list.selectRowIndexes([list.clickedRow], byExtendingSelection: false) // Command would have taken it away
        pick(node, inNewTab: event?.modifierFlags.contains(.command) == true)
    }

    func pick(_ node: Node, inNewTab: Bool) {
        if node.isFolder {
            if list.isItemExpanded(node) { list.animator().collapseItem(node) } else { list.animator().expandItem(node) }
        } else if !node.isNote {
            onCommand(inNewTab ? .openInNewTab : .open, node)
        }
    }

    /// Return shows the selected file, because the arrow keys only move the selection: reading every file on the way
    /// would be slow, and save the one in the window without need.
    func handles(_ event: NSEvent) -> Bool {
        let hasCommand = event.modifierFlags.contains(.command)
        switch event.charactersIgnoringModifiers {
        case "\r", "\u{3}":
            guard let node = selectedNode else { return false }
            pick(node, inNewTab: hasCommand)
        case "\u{7f}" where hasCommand:
            guard let node = selectedNode, !node.isNote else { return false }
            onCommand(.trash, node)
        case "\u{1b}": onLeave()
        default: return false
        }
        return true
    }

    // MARK: Menu

    /// Of the row under the pointer, or of the selected one if the menu was opened with the keyboard. Below the last row
    /// it is for the folder itself.
    func menuNeedsUpdate(_ menu: NSMenu) {
        let isClick = [.rightMouseDown, .leftMouseDown].contains(NSApp.currentEvent?.type)
        fill(menu, for: list.clickedRow >= 0 || isClick ? node(atRow: list.clickedRow) : selectedNode)
    }

    func fill(_ menu: NSMenu, for node: Node?) {
        let node = node?.isNote == true ? nil : node
        func item(_ title: String, _ command: Command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(choose), keyEquivalent: "")
            (item.target, item.tag, item.representedObject) = (self, command.rawValue, node)
            return item
        }
        var items: [NSMenuItem] = []
        if let node, !node.isFolder { items += [item("Open", .open), item("Open in New Tab", .openInNewTab), .separator()] }
        items += [item("New File", .newFile), item("New Folder", .newFolder), .separator()]
        if node != nil { items += [item("Rename…", .rename), item("Move to Trash", .trash), .separator()] }
        menu.items = items + [item("Reveal in Finder", .reveal)]
    }

    @objc private func choose(_ item: NSMenuItem) {
        if let command = Command(rawValue: item.tag) { onCommand(command, item.representedObject as? Node) }
    }

    // MARK: Renaming

    /// Lets the user type a name in the row. `done` gets it once, or nil if the old one stays.
    func rename(_ node: Node, done: @escaping (String?) -> Void) {
        let row = list.row(forItem: node)
        guard renaming == nil, row >= 0, let cell = list.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView, let field = cell.textField else { return done(nil) }
        list.scrollRowToVisible(row)
        renaming = (node, field, done)
        field.isEditable = true
        field.delegate = self
        guard window?.makeFirstResponder(field) == true, let text = field.currentEditor() else { return endRenaming(nil) }
        let stem = node.isFolder ? node.name : (node.name as NSString).deletingPathExtension
        text.selectedRange = NSRange(location: 0, length: stem.utf16.count)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard renaming != nil else { return false }
        switch selector {
        case #selector(insertNewline): endRenaming(textView.string)
        case #selector(cancelOperation): endRenaming(nil)
        default: return false
        }
        return true
    }

    /// The keyboard went elsewhere, which counts as Return, as in Finder.
    func controlTextDidEndEditing(_ note: Notification) {
        if let renaming, note.object as? NSTextField === renaming.field { endRenaming(renaming.field.stringValue) }
    }

    private func endRenaming(_ name: String?) {
        guard let (node, field, done) = renaming else { return }
        renaming = nil // first, because taking the keyboard away ends the editing too
        field.delegate = nil
        if field.currentEditor() != nil { window?.makeFirstResponder(list) }
        field.isEditable = false
        field.stringValue = node.name
        if hasMissedChanges {
            hasMissedChanges = false
            folder(folder, didChange: folder.root)
        }
        done(name == node.name ? nil : name)
    }

    // MARK: Rows

    func outlineView(_ view: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { ((item as? Node) ?? folder.root).children?.count ?? 0 }
    func outlineView(_ view: NSOutlineView, child i: Int, ofItem item: Any?) -> Any { ((item as? Node) ?? folder.root).children![i] }
    func outlineView(_ view: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as! Node).isFolder }
    func outlineView(_ view: NSOutlineView, shouldSelectItem item: Any) -> Bool { !(item as! Node).isNote }
    func outlineView(_ view: NSOutlineView, typeSelectStringFor column: NSTableColumn?, item: Any) -> String? { (item as! Node).name }

    /// A folder is read when it is first opened; its rows follow.
    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? Node, node.children == nil else { return }
        Task { await folder.load(node) }
    }

    func outlineView(_ view: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("file")
        let cell = view.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? {
            let cell = NSTableCellView(frame: NSRect(x: 0, y: 0, width: 100, height: 24)), label = NSTextField(labelWithString: "")
            let icon = NSImageView(frame: NSRect(x: 0, y: 4, width: 16, height: 16))
            cell.identifier = id
            icon.setAccessibilityElement(false) // the label says it
            icon.autoresizingMask = [.maxXMargin, .minYMargin, .maxYMargin]
            label.lineBreakMode = .byTruncatingTail
            label.cell?.isScrollable = false
            label.allowsExpansionToolTips = true
            label.frame = NSRect(x: 21, y: 4, width: 79, height: 16)
            label.autoresizingMask = [.width, .minYMargin, .maxYMargin]
            cell.addSubview(icon)
            cell.addSubview(label)
            (cell.textField, cell.imageView) = (label, icon)
            return cell
        }()
        fill(cell, item as! Node)
        return cell
    }

    private func fill(_ cell: NSTableCellView, _ node: Node) {
        let isShown = node.path == shownPath && !node.isNote
        cell.textField?.stringValue = node.name
        cell.textField?.font = .systemFont(ofSize: 13, weight: isShown ? .semibold : .regular)
        cell.textField?.textColor = node.isNote ? .secondaryLabelColor : .labelColor
        cell.textField?.setAccessibilityLabel(node.name + (node.isFolder ? ", folder" : isShown ? ", shown in this window" : ""))
        cell.imageView?.image = node.isNote ? nil : NSImage(systemSymbolName: node.isFolder ? "folder" : "doc.text", accessibilityDescription: nil)
    }

    private func redrawNames() {
        list.enumerateAvailableRowViews { view, row in
            if let cell = view.view(atColumn: 0) as? NSTableCellView, let node = self.node(atRow: row) { self.fill(cell, node) }
        }
    }
}
