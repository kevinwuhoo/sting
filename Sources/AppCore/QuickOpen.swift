import AppKit

/// A small panel that finds a file by a few letters of its name: among the files of the window's folder, or without a
/// folder among the recent documents. It is made when it is opened, and gone when it closes.
final class QuickOpen: NSPanel, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private(set) static var current: QuickOpen?

    let field = NSSearchField(), list = NSTableView(), status = NSTextField(labelWithString: "")
    private let folder: Folder?
    private let onOpen: (URL, _ inNewTab: Bool) -> Void

    private var paths: [String] = []
    private var isCut = false
    private var matcher: FuzzyMatch?
    /// Places in `paths`.
    private(set) var found: [Int] = []
    private var loading: Task<Void, Never>?
    private var searching: Task<Void, Never>?

    /// Shows the panel over a window, or puts it away if it is there.
    static func toggle(over window: NSWindow?) {
        if let current { return current.close() }
        let panel = if let folder = (window?.windowController as? DocumentWindowController)?.openFolder {
            QuickOpen(folder: folder.folder, recents: []) { [weak folder] in folder?.show($0, inNewTab: $1) }
        } else {
            QuickOpen(folder: nil, recents: NSDocumentController.shared.recentDocumentURLs) { url, _ in
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in if let error { NSApp.presentError(error) } }
            }
        }
        current = panel
        if let frame = window?.frame ?? NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.minY + (frame.height - panel.frame.height) * 0.7))
        }
        panel.makeKeyAndOrderFront(nil)
    }

    init(folder: Folder?, recents: [URL], onOpen: @escaping (URL, _ inNewTab: Bool) -> Void) {
        (self.folder, self.onOpen) = (folder, onOpen)
        super.init(contentRect: NSRect(x: 0, y: 0, width: 560, height: 360), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        title = "Quick Open"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        isRestorable = false
        hidesOnDeactivate = true
        tabbingMode = .disallowed
        animationBehavior = .utilityWindow

        let view = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 360))
        field.frame = NSRect(x: 12, y: 316, width: 536, height: 32)
        field.controlSize = .large
        field.font = .systemFont(ofSize: 15)
        field.placeholderString = folder.map { "Open a file in “\($0.name)”" } ?? "Open a recent document"
        field.setAccessibilityLabel(field.placeholderString)
        field.delegate = self
        field.sendsWholeSearchString = true
        let column = NSTableColumn(identifier: .init("file"))
        column.resizingMask = .autoresizingMask
        list.addTableColumn(column)
        list.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        list.headerView = nil
        list.style = .inset
        list.rowHeight = 38
        list.backgroundColor = .clear
        list.dataSource = self
        list.delegate = self
        list.refusesFirstResponder = true // the arrow keys work from the field
        (list.target, list.action) = (self, #selector(clicked))
        list.setAccessibilityLabel("Files")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 28, width: 560, height: 280))
        scroll.documentView = list
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        status.frame = NSRect(x: 16, y: 7, width: 528, height: 16)
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        for part in [field, scroll, status] { view.addSubview(part) }
        contentView = view
        list.sizeLastColumnToFit() // or long names are cut off at a column's usual width
        initialFirstResponder = field

        status.stringValue = "Looking for files…"
        loading = Task { [weak self] in
            // Folders are recent documents too, and named by where they are.
            let files = await folder?.files() ?? .init(paths: recents.map(\.path))
            let matcher = await FuzzyMatch.index(files.paths)
            guard let self, !Task.isCancelled else { return }
            (paths, isCut, self.matcher) = (files.paths, files.isCut, matcher)
            search()
        }
    }

    override var canBecomeKey: Bool { true }

    override func close() {
        loading?.cancel()
        searching?.cancel()
        if Self.current === self { Self.current = nil }
        super.close()
    }

    override func resignKey() {
        super.resignKey()
        close()
    }

    override func cancelOperation(_ sender: Any?) { close() }

    // MARK: Searching

    func controlTextDidChange(_ note: Notification) { search() }

    private func search() {
        guard let matcher else { return } // it follows when the files are known
        searching?.cancel()
        let query = field.stringValue
        searching = Task { [weak self] in
            let found = await matcher.best(query)
            guard let self, !Task.isCancelled else { return }
            self.found = found
            list.reloadData()
            status.stringValue = isCut ? "This folder is very large. Some files are not listed." : found.isEmpty ? "No files found" : ""
            move(to: 0)
        }
    }

    // MARK: Choosing

    /// The keyboard stays in the field, so VoiceOver has to be told what is selected.
    private func move(to row: Int) {
        guard found.indices.contains(row) else { return }
        list.selectRowIndexes([row], byExtendingSelection: false)
        list.scrollRowToVisible(row)
        let (name, place) = names(paths[found[row]])
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [.announcement: place.isEmpty ? name : "\(name), in \(place)"])
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(moveUp): move(to: list.selectedRow - 1)
        case #selector(moveDown): move(to: list.selectedRow + 1)
        case #selector(insertNewline): open(list.selectedRow, inNewTab: false)
        case #selector(cancelOperation): close()
        default: return false
        }
        return true
    }

    /// Command-Return, which the field does not hear of. And Command-K puts the panel away again; the menu's Link would
    /// change the text in the window behind.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if folder != nil, event.isCommandK { close(); return true }
        guard event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "\r" else { return super.performKeyEquivalent(with: event) }
        open(list.selectedRow, inNewTab: true)
        return true
    }

    @objc private func clicked() { open(list.clickedRow, inNewTab: NSApp.currentEvent?.modifierFlags.contains(.command) == true) }

    func open(_ row: Int, inNewTab: Bool) {
        guard found.indices.contains(row) else { return }
        let path = paths[found[row]]
        let url = folder?.url(of: path) ?? URL(filePath: path)
        close()
        onOpen(url, inNewTab)
    }

    // MARK: Rows

    private func names(_ path: String) -> (name: String, place: String) {
        let path = path as NSString, place = path.deletingLastPathComponent as NSString
        return (path.lastPathComponent, folder == nil ? place.abbreviatingWithTildeInPath : place as String)
    }

    func numberOfRows(in table: NSTableView) -> Int { found.count }

    func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("file"), width = table.bounds.width
        let cell = table.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? {
            let cell = NSTableCellView(frame: NSRect(x: 0, y: 0, width: width, height: 38))
            let name = NSTextField(labelWithString: ""), place = NSTextField(labelWithString: "")
            cell.identifier = id
            name.frame = NSRect(x: 4, y: 18, width: width - 8, height: 17)
            place.frame = NSRect(x: 4, y: 3, width: width - 8, height: 15)
            place.font = .systemFont(ofSize: 11)
            place.textColor = .secondaryLabelColor
            for (label, mode) in [(name, NSLineBreakMode.byTruncatingTail), (place, .byTruncatingHead)] {
                label.lineBreakMode = mode
                label.autoresizingMask = .width
                cell.addSubview(label)
            }
            cell.textField = name
            return cell
        }()
        let (name, place) = names(paths[found[row]])
        cell.textField?.stringValue = name
        cell.textField?.frame.origin.y = place.isEmpty ? 10 : 18 // alone, it is in the middle
        (cell.subviews.last as? NSTextField)?.stringValue = place
        return cell
    }
}
