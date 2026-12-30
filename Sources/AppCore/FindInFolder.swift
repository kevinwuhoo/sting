import AppKit
import PreviewCore

/// Finds text in all files of the folder, in the sidebar, so that the results stay while one after the other is looked
/// at. What it looks for is shared with the find bars, so Find Next goes on in the file.
final class FindInFolder: NSView, NSSearchFieldDelegate, NSOutlineViewDataSource, NSOutlineViewDelegate {
    /// A file with its lines, or one of the lines.
    final class Row {
        let path: String, line: FolderSearch.Line?, lines: [Row]
        fileprivate init(_ result: FolderSearch.FileResult) {
            (path, line) = (result.path, nil)
            lines = result.lines.map { Row(result.path, $0) }
        }
        private init(_ path: String, _ line: FolderSearch.Line) { (self.path, self.line, lines) = (path, line, []) }
    }

    /// Keeps its text readable on a selection in the accent colour, which AppKit does only for text of one colour.
    private final class ResultCell: NSTableCellView {
        let label = NSTextField(labelWithString: "")
        var text = NSAttributedString() { didSet { draw() } }
        override var backgroundStyle: NSView.BackgroundStyle { didSet { draw() } }
        private func draw() {
            let shown = NSMutableAttributedString(attributedString: text)
            if backgroundStyle == .emphasized { shown.addAttribute(.foregroundColor, value: NSColor.alternateSelectedControlTextColor, range: NSRange(location: 0, length: shown.length)) }
            label.attributedStringValue = shown
        }
    }

    private final class ResultsView: OutlineSidebar.ListView {
        override func keyDown(with event: NSEvent) {
            guard let find = delegate as? FindInFolder, find.handles(event) else { return super.keyDown(with: event) }
        }
    }

    let field = NSSearchField(), matchCase = NSButton(title: "Aa", target: nil, action: nil)
    let list: NSOutlineView = ResultsView(), status = NSTextField(wrappingLabelWithString: "")
    private let scroll = NSScrollView()
    private let folder: Folder
    private(set) var results: [Row] = []
    private(set) var searching: Task<Void, Never>?
    var onOpen: (URL, WindowFolder.Place, _ inNewTab: Bool) -> Void = { _, _, _ in }
    /// The user is done here and wants to go on in the text.
    var onLeave: () -> Void = {}

    init(folder: Folder) {
        self.folder = folder
        super.init(frame: NSRect(x: 0, y: 0, width: OutlineSidebar.width, height: 700))
        field.placeholderString = "Find in Folder"
        field.setAccessibilityLabel("Find in Folder")
        field.delegate = self
        (field.target, field.action) = (self, #selector(fieldChanged)) // the clear button
        field.sendsWholeSearchString = true
        matchCase.setButtonType(.pushOnPushOff)
        matchCase.bezelStyle = .recessed
        matchCase.toolTip = "Match Case"
        matchCase.setAccessibilityLabel("Match Case")
        (matchCase.target, matchCase.action) = (self, #selector(search))
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        status.isSelectable = false

        let column = NSTableColumn(identifier: .init("result"))
        list.addTableColumn(column)
        list.outlineTableColumn = column
        list.headerView = nil
        list.style = .sourceList
        list.rowSizeStyle = .custom
        list.rowHeight = 24
        list.indentationPerLevel = 6
        list.backgroundColor = .windowBackgroundColor
        list.dataSource = self
        list.delegate = self
        (list.target, list.action) = (self, #selector(clicked))
        list.setAccessibilityLabel("Results")
        scroll.documentView = list
        scroll.hasVerticalScroller = true
        scroll.backgroundColor = .windowBackgroundColor
        for view in [field, matchCase, status, scroll] { addSubview(view) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let width = bounds.width - 20
        field.frame = NSRect(x: 10, y: 2, width: width - 38, height: 24)
        matchCase.frame = NSRect(x: 10 + width - 32, y: 3, width: 32, height: 22)
        let height = status.stringValue.isEmpty ? 0 : status.sizeThatFits(NSSize(width: width - 4, height: .greatestFiniteMagnitude)).height
        status.frame = NSRect(x: 12, y: 32, width: width - 4, height: height)
        let top = height == 0 ? 32 : status.frame.maxY + 4
        scroll.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(bounds.height - top, 0))
        list.sizeLastColumnToFit()
    }

    func stop() { searching?.cancel() }

    /// Starts with what was last looked for anywhere, such as the selection after Use Selection for Find.
    func focus() {
        let shared = FindRules()
        if !shared.query.isEmpty, shared.query != field.stringValue {
            field.stringValue = shared.query
            matchCase.state = shared.ignoresCase ? .off : .on
        }
        window?.makeFirstResponder(field)
        field.selectText(nil)
        search() // the files may have changed since
    }

    // MARK: Searching

    func controlTextDidChange(_ note: Notification) {
        if (field.currentEditor() as? NSTextView)?.hasMarkedText() != true { search() }
    }

    private var searched = ""
    @objc private func fieldChanged() { if field.stringValue != searched { search() } }

    /// A moment after the last key. A new search ends the one before.
    @objc func search() {
        searching?.cancel()
        searched = field.stringValue
        guard !searched.isEmpty else {
            show([], isNew: true)
            return say("")
        }
        let rules = FindRules(query: searched, ignoresCase: matchCase.state == .off, match: .contains)
        rules.share()
        searching = Task { [weak self, folder] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.say("Searching…")
            let files = await folder.files()
            guard !Task.isCancelled else { return }
            var edited: [String: String] = [:]
            for document in MarkdownDocument.opened(at: folder.url) where document.isDocumentEdited {
                if let file = document.fileURL, let path = folder.path(of: file) { edited[path] = document.windowController?.editor.text }
            }
            var isNew = true // the old results stay until there is something to replace them with
            let summary = await FolderSearch.run(rules, in: files.paths, of: folder.url.path, edited: edited) { batch in
                guard !Task.isCancelled else { return }
                self?.show(batch, isNew: isNew)
                isNew = false
            }
            guard let self, !Task.isCancelled else { return }
            if isNew { show([], isNew: true) }
            say(Self.text(for: summary, isFolderCut: files.isCut), isFinal: true)
        }
    }

    static func text(for summary: FolderSearch.Summary, isFolderCut: Bool) -> String {
        func count(_ n: Int, _ name: String) -> String { "\(n.formatted()) \(name)\(n == 1 ? "" : "s")" }
        var text = summary.lines == 0 ? "Not found" : "\(count(summary.lines, "line")) in \(count(summary.files, "file"))"
        if summary.isCut { text += ". There are more." }
        if isFolderCut { text += summary.isCut ? " The folder is very large, so not all files were searched." : ". The folder is very large, so not all files were searched." }
        if summary.skipped > 0 { text += "\n\(count(summary.skipped, "file")) skipped: over 5 MB or only in iCloud" }
        return text
    }

    private func say(_ text: String, isFinal: Bool = false) {
        status.stringValue = text
        needsLayout = true
        if isFinal, let window { NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: text]) }
    }

    private func show(_ batch: [FolderSearch.FileResult], isNew: Bool) {
        let rows = batch.map(Row.init)
        if isNew {
            results = rows
            list.reloadData()
            list.scroll(.zero)
        } else {
            let start = results.count
            results += rows
            list.insertItems(at: IndexSet(start..<results.count), inParent: nil)
        }
        list.beginUpdates()
        for row in rows { list.expandItem(row) }
        list.endUpdates()
    }

    // MARK: Choosing

    func pick(_ row: Row, inNewTab: Bool) {
        guard let line = row.line else { return list.isItemExpanded(row) ? list.collapseItem(row) : list.expandItem(row) }
        onOpen(folder.url(of: row.path), .line(line.number, line.match), inNewTab)
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        guard let row = list.item(atRow: list.clickedRow) as? Row, (event?.clickCount ?? 1) < 2 else { return }
        list.selectRowIndexes([list.clickedRow], byExtendingSelection: false)
        pick(row, inNewTab: event?.modifierFlags.contains(.command) == true)
    }

    func handles(_ event: NSEvent) -> Bool {
        switch event.charactersIgnoringModifiers {
        case "\r", "\u{3}":
            guard let row = list.item(atRow: list.selectedRow) as? Row else { return false }
            pick(row, inNewTab: event.modifierFlags.contains(.command))
        case "\u{1b}": onLeave()
        default: return false
        }
        return true
    }

    /// Down goes on to the results, and Return searches again.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(moveDown):
            guard list.numberOfRows > 0 else { return false }
            window?.makeFirstResponder(list)
            if list.selectedRow < 0 { list.selectRowIndexes([min(1, list.numberOfRows - 1)], byExtendingSelection: false) }
        case #selector(insertNewline): search()
        case #selector(cancelOperation): onLeave()
        default: return false
        }
        return true
    }

    // MARK: Rows

    func outlineView(_ view: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { (item as? Row)?.lines.count ?? results.count }
    func outlineView(_ view: NSOutlineView, child i: Int, ofItem item: Any?) -> Any { (item as? Row)?.lines[i] ?? results[i] }
    func outlineView(_ view: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as! Row).line == nil }
    func outlineView(_ view: NSOutlineView, typeSelectStringFor column: NSTableColumn?, item: Any) -> String? { (item as! Row).path }

    func outlineView(_ view: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("result"), row = item as! Row
        let cell = view.makeView(withIdentifier: id, owner: nil) as? ResultCell ?? {
            let cell = ResultCell(frame: NSRect(x: 0, y: 0, width: 100, height: 24))
            cell.identifier = id
            cell.label.frame = NSRect(x: 0, y: 4, width: 100, height: 16)
            cell.label.autoresizingMask = [.width, .minYMargin, .maxYMargin]
            cell.addSubview(cell.label)
            return cell
        }()
        cell.text = Self.text(for: row)
        cell.toolTip = row.line?.text ?? row.path
        cell.label.setAccessibilityLabel(row.line.map { "Line \($0.number + 1): \($0.text)" } ?? "\(row.path), \(row.lines.count) lines")
        return cell
    }

    private static func text(for row: Row) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        func piece(_ text: String, _ size: Double, _ weight: NSFont.Weight, _ color: NSColor) -> NSMutableAttributedString {
            NSMutableAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: style])
        }
        guard let line = row.line else {
            let text = piece((row.path as NSString).lastPathComponent, 13, .medium, .labelColor), folder = (row.path as NSString).deletingLastPathComponent
            text.append(piece("  \(row.lines.count)" + (folder.isEmpty ? "" : "  \(folder)"), 11, .regular, .secondaryLabelColor))
            return text
        }
        let text = piece(line.text, 12, .regular, .secondaryLabelColor)
        text.addAttributes([.font: NSFont.systemFont(ofSize: 12, weight: .bold), .foregroundColor: NSColor.labelColor], range: line.shown)
        return text
    }
}
