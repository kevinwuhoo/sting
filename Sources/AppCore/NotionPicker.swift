import AppKit
import CloudDocuments

/// A window to choose a Notion page in: the ones edited last, or those with some words in their title. Takes a link too.
@MainActor final class NotionPicker: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 420), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
    let field = NSSearchField(), table = NSTableView()
    private let message = NSTextField(labelWithString: "")
    private let openButton = NSButton(title: "Open", target: nil, action: nil)
    private(set) var pages: [Notion.Found] = []
    private var notion: Notion?
    private var onOpen: (String) -> Void = { _ in }
    private var search: Task<Void, Never>?

    override init() {
        super.init()
        window.title = "Open Notion Page"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 320, height: 240)
        field.placeholderString = "Search titles, or paste a link"
        field.delegate = self
        let column = NSTableColumn(identifier: .init("title"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 26
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(open)
        table.setAccessibilityLabel("Pages")
        openButton.target = self
        openButton.action = #selector(open)
        openButton.keyEquivalent = "\r"
        message.textColor = .secondaryLabelColor
        message.lineBreakMode = .byTruncatingTail
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        let content = window.contentView!
        for view in [field, scroll, message, openButton] { view.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(view) }
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            field.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            field.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: openButton.topAnchor, constant: -10),
            message.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            message.centerYAnchor.constraint(equalTo: openButton.centerYAnchor),
            message.trailingAnchor.constraint(lessThanOrEqualTo: openButton.leadingAnchor, constant: -8),
            openButton.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            openButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])
    }

    func show(_ notion: Notion, onOpen: @escaping (String) -> Void) {
        (self.notion, self.onOpen) = (notion, onOpen)
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(field)
        look(after: .zero)
    }

    func controlTextDidChange(_ notification: Notification) { look(after: .milliseconds(300)) }

    /// The arrow keys move through the list while the field keeps the keyboard.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        let step = command == #selector(NSResponder.moveDown) ? 1 : command == #selector(NSResponder.moveUp) ? -1 : 0
        guard step != 0, !pages.isEmpty else { return false }
        let row = min(max(table.selectedRow + step, 0), pages.count - 1)
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
        return true
    }

    private func look(after pause: Duration) {
        search?.cancel()
        let words = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard Notion.pageID(in: words) == nil, let notion else {
            pages = []
            table.reloadData()
            message.stringValue = "Press Return to open this link."
            return openButton.isEnabled = true
        }
        search = Task {
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            message.stringValue = "Searching…"
            do {
                let found = try await notion.search(words)
                guard !Task.isCancelled else { return }
                pages = found
                message.stringValue = found.isEmpty ? "No pages found" : ""
            } catch {
                guard !Task.isCancelled else { return }
                pages = []
                message.stringValue = error.localizedDescription
            }
            table.reloadData()
            if !pages.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
            openButton.isEnabled = !pages.isEmpty
        }
    }

    @objc private func open(_ sender: Any?) {
        let id = Notion.pageID(in: field.stringValue) ?? (pages.indices.contains(table.selectedRow) ? pages[table.selectedRow].id : nil)
        guard let id else { return NSSound.beep() }
        window.close()
        onOpen(id)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { pages.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("page")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? {
            let cell = NSTableCellView(), label = NSTextField(labelWithString: "")
            cell.identifier = id
            cell.textField = label
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }()
        cell.textField?.stringValue = pages[row].title
        cell.toolTip = pages[row].edited.map { "Edited \($0.formatted(date: .abbreviated, time: .shortened))" }
        return cell
    }
}
