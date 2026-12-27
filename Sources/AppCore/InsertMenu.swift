import AppKit
import SourceHighlighting

/// Something that the menu behind `/` can insert.
struct Insertion: MenuRow {
    enum Kind: Equatable { case format(Format), table, divider, image, details }
    var kind: Kind, title: String, symbol: String, hint: String
    /// Other words that find it.
    var words: [String] = []
    /// Shown before anything is typed. The others only turn up in a search.
    var isCommon = true

    static let all: [Insertion] = Format.headings.map { format in
        let n = format.headingLevel
        return Insertion(kind: .format(format), title: "Heading \(n)", symbol: "number", hint: String(repeating: "#", count: n), words: ["h\(n)", "title"], isCommon: n < 4)
    } + [
        .init(kind: .format(.bulleted), title: "Bulleted List", symbol: "list.bullet", hint: "-", words: ["ul", "unordered"]),
        .init(kind: .format(.numbered), title: "Numbered List", symbol: "list.number", hint: "1.", words: ["ol", "ordered"]),
        .init(kind: .format(.task), title: "Task List", symbol: "checklist", hint: "- [ ]", words: ["todo", "to-do", "checkbox"]),
        .init(kind: .table, title: "Table", symbol: "tablecells", hint: "| |", words: ["grid"]),
        .init(kind: .format(.codeBlock), title: "Code Block", symbol: "curlybraces", hint: "```", words: ["fence", "pre"]),
        .init(kind: .format(.quote), title: "Quote", symbol: "text.quote", hint: ">", words: ["blockquote"]),
    ] + Format.callouts.map { format, mark in
        .init(kind: .format(format), title: "\(mark.capitalized) Callout", symbol: "exclamationmark.bubble", hint: "[!\(mark)]", words: ["callout", "alert", "admonition"], isCommon: format == .note)
    } + [
        .init(kind: .divider, title: "Divider", symbol: "minus", hint: "---", words: ["hr", "rule", "line", "separator"]),
        .init(kind: .image, title: "Image", symbol: "photo", hint: "![]()", words: ["img", "picture", "photo"]),
        .init(kind: .details, title: "Collapsible Section", symbol: "chevron.down.square", hint: "<details>", words: ["details", "toggle", "fold", "summary"]),
    ]

    /// Those with a word that starts with the query. Titles that start with it come first.
    static func matching(_ query: String, in items: [Insertion]) -> [Insertion] {
        let query = query.lowercased()
        guard !query.isEmpty else { return items.filter(\.isCommon) }
        let first = items.filter { $0.title.lowercased().hasPrefix(query) }
        return first + items.filter { item in
            let title = item.title.lowercased()
            return !title.hasPrefix(query) && (title.contains(" " + query) || item.words.contains { $0.hasPrefix(query) })
        }
    }
}

// MARK: - The text

extension Draft {
    /// What can go in the place of the slash just before the caret. Empty unless the slash is the only text in its line,
    /// quote or list item: after other text it is far more often meant literally.
    func insertions() -> [Insertion] {
        guard selections.count == 1, let s = selections.first, s.isCaret, index.isProse(s.start.line) else { return [] }
        let line = s.start.line, caret = s.start.offset, u = units(line)
        guard caret > 0, caret == u.count, u[caret - 1] == 47 else { return [] }
        let own = head(line)
        guard own.body == caret - 1, !isInnerCode(line), !blocks().html.contains(line) else { return [] }
        let item = own.marker == nil ? itemColumn(above: line, depth: own.depth, column: own.column) : own.column
        guard own.column < item + 4 else { return [] } // it would be code
        // GitHub knows no callouts inside quotes and lists.
        let canCallOut = own.depth == 0 && own.marker == nil && item == 0
        return Insertion.all.filter { insertion in canCallOut || !Format.callouts.contains { insertion.kind == .format($0.format) } }
    }

    /// Puts it in the place of the text from `start`, where the slash is, to the caret.
    func inserting(_ kind: Insertion.Kind, from start: Int) -> TextChange? {
        guard selections.count == 1, let s = selections.first, s.isCaret, s.start.offset > start else { return nil }
        let line = s.start.line, own = head(line), u = units(line), next = line + 1
        let hasNext = next < index.count && !head(next).isBlank
        let quote = Units(u[..<own.quote]), emptyLine = Units(quote[..<(quote.lastIndex(of: 62).map { $0 + 1 } ?? 0)])

        // Empty lines keep it apart from a paragraph above, and text below from becoming part of it.
        var above = continuesParagraph(line, above: line - 1), below = false
        if line > 0, index.isProse(line - 1) {
            let h = head(line - 1), other = units(line - 1)
            let isQuote = own.marker == nil && (kind == .format(.quote) || Format.callouts.contains { kind == .format($0.format) })
            // A quote in a list item, which `head` does not count, or one that the new quote would become part of.
            if (h.body < other.count && other[h.body] == 62) || (isQuote && h.depth > own.depth) { above = true }
        }
        var draft = self
        if case .format(let format) = kind, Format.lists.contains(format) {
            if above, itemColumn(above: line, depth: own.depth, column: .max) > 0 { above = false } // the list goes on
            below = hasNext && continuesParagraph(next, above: line) && (own.marker == nil || head(next).column < own.contentColumn) // unless it is in the item
            draft.replace(line, start..<s.start.offset, with: [])
            draft.toggleList(format, canRemove: false, isApart: below)
        } else {
            let isUnderCallout = line > 0 && own.depth > 0 && callout(line - 1) != nil
            var lines = [""], row = 0, selected = 0..<0
            switch kind {
            case .format(.quote):
                (lines, selected, below) = (["> "], 2..<2, hasNext)
            case .format(.codeBlock):
                (lines, row) = (["```", "", "```"], 1)
            case .format(let format):
                if let mark = Format.callouts.first(where: { $0.format == format })?.mark {
                    (lines, row, selected, below) = (["> [!\(mark)]", "> "], 1, 2..<2, hasNext)
                } else {
                    let level = format.headingLevel
                    (lines, selected) = ([String(repeating: "#", count: level) + " "], level + 1..<level + 1)
                }
            case .table:
                (lines, selected, below) = (["| Column 1 | Column 2 |", "| -------- | -------- |", "|          |          |", "|          |          |"], 2..<10, hasNext)
                above = above || isUnderCallout
            case .divider:
                // Dashes would open frontmatter in the first line, close it below a first line of dashes, and be part of the rule after a dash.
                let first = units(0), mayBeFrontmatter = line == 0 || (index.frontmatterLineCount == 0 && first[first.trimmed(0..<first.count)].elementsEqual([45, 45, 45]))
                (lines, row, below) = ([(mayBeFrontmatter && own.marker == nil) || own.marker == .bullet(45) ? "***" : "---", ""], 1, hasNext)
                above = above || isUnderCallout
            case .image:
                (lines, selected, below) = (["![]()"], 4..<4, hasNext)
            case .details:
                (lines, row, selected, below) = (["<details>", "<summary>Title</summary>", "", "", "", "</details>"], 1, 9..<14, hasNext)
                above = above || isUnderCallout
            }

            // GFM shows blocks after a task box as text, so they take its place.
            let from = own.isTask && kind != .image ? own.gapEnd : start
            let prefix = quote + (own.marker == nil ? Units(u[own.quote..<own.indent]) : Units(repeating: 32, count: own.contentColumn))
            var new: Units = [], at = 0
            for (i, text) in lines.enumerated() {
                if i > 0 { new += [10] + (text.isEmpty && i != row ? emptyLine : prefix) }
                if i == row { at = from + new.count }
                new += Units(text)
            }
            draft.replace(line, from..<s.start.offset, with: new)
            draft.selections = [Selection(start: Point(line: line, offset: at + selected.lowerBound), end: Point(line: line, offset: at + selected.upperBound), isCaret: selected.isEmpty)]
        }

        let after = draft.selections, end = draft.units(line).count
        if below { draft.replace(line, end..<end, with: [10] + (head(next).depth >= own.depth ? emptyLine : [])) }
        draft.selections = after
        if above { draft.replace(line, 0..<0, with: emptyLine + [10]) }
        return draft.change()
    }
}

// MARK: - The menu

/// What a row of the menu shows.
protocol MenuRow { var title: String { get }; var symbol: String { get }; var hint: String { get } }

/// The list below a slash or the address of a link. Like `FormatBar` it is a subview of the text view, so it cannot take the keyboard: the text view
/// passes on the few keys that it needs.
final class InsertMenu: NSView {
    private static let rowHeight = 28.0, padding = 5.0, width = 264.0, maxRows = 13

    private(set) var items: [any MenuRow] = []
    private(set) var selected = 0
    /// The first row in view, and how many there are.
    private(set) var top = 0
    private(set) var rows = 0
    /// The part of a row that has been scrolled so far.
    private var scrolled = 0.0
    /// Decided when the menu opens. It would jump if it changed while the list gets shorter.
    private var isAbove: Bool?
    /// Where the slash or address is.
    private(set) var line = NSRect.zero
    private weak var textView: SourceTextView?

    init(for textView: SourceTextView) {
        self.textView = textView
        super.init(frame: .zero)
        shadow = NSShadow()
        shadow?.shadowColor = .black.withAlphaComponent(0.25)
        shadow?.shadowBlurRadius = 8
        shadow?.shadowOffset = NSSize(width: 0, height: -2)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func show(_ items: [any MenuRow], isNew: Bool) {
        self.items = items
        (selected, top) = (0, 0)
        if isNew { isAbove = nil }
        announce()
        needsDisplay = true
    }

    /// Goes below the line, or above it where there is more room.
    func place(at line: NSRect, in visible: NSRect) {
        self.line = line
        func height(_ rows: Int) -> CGFloat { CGFloat(rows) * Self.rowHeight + Self.padding * 2 }
        let below = visible.maxY - line.maxY - 10, above = line.minY - visible.minY - 10
        let isAbove = self.isAbove ?? (below < height(min(items.count, Self.maxRows)) && above > below)
        self.isAbove = isAbove
        rows = min(items.count, Self.maxRows, max(1, Int(((isAbove ? above : below) - Self.padding * 2) / Self.rowHeight)))
        keepSelectionInView()
        let size = NSSize(width: min(Self.width, visible.width - 16), height: height(rows))
        let x = max(visible.minX + 8, min(line.minX - 8, visible.maxX - size.width - 8))
        frame = NSRect(origin: NSPoint(x: x.rounded(), y: (isAbove ? line.minY - 5 - size.height : line.maxY + 5).rounded()), size: size)
        needsDisplay = true
    }

    func move(by step: Int) {
        guard !items.isEmpty else { return }
        selected = (selected + step + items.count) % items.count
        keepSelectionInView()
        announce()
        needsDisplay = true
    }

    private func keepSelectionInView() { top = max(0, min(max(min(top, selected), selected - rows + 1), items.count - rows)) }

    /// The keyboard stays in the text, so VoiceOver would not notice.
    private func announce() {
        guard items.indices.contains(selected), NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: items[selected].title, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    override func accessibilityValue() -> Any? { items.indices.contains(selected) ? items[selected].title : nil }

    // MARK: Drawing

    private func rect(ofRow row: Int) -> NSRect {
        NSRect(x: Self.padding, y: Self.padding + CGFloat(row) * Self.rowHeight, width: bounds.width - Self.padding * 2, height: Self.rowHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        NSColor.windowBackgroundColor.setFill()
        shape.fill()
        NSColor.separatorColor.setStroke()
        shape.stroke()
        for row in 0..<min(rows, items.count - top) {
            let item = items[top + row], rect = rect(ofRow: row), isSelected = top + row == selected
            if isSelected {
                NSColor.controlAccentColor.setFill()
                NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
            }
            let color = isSelected ? NSColor.alternateSelectedControlTextColor : .labelColor
            let dim = isSelected ? color.withAlphaComponent(0.8) : .secondaryLabelColor
            if let image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .medium).applying(.init(paletteColors: [dim]))) {
                image.draw(in: NSRect(x: rect.minX + 19 - image.size.width / 2, y: rect.midY - image.size.height / 2, width: image.size.width, height: image.size.height),
                           from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            let title = NSAttributedString(string: item.title, attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: color]), size = title.size()
            title.draw(with: NSRect(x: rect.minX + 38, y: rect.midY - size.height / 2, width: min(size.width.rounded(.up), rect.width - 42), height: size.height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            let hint = NSAttributedString(string: item.hint, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: dim]), hintSize = hint.size()
            let x = rect.maxX - 8 - hintSize.width
            if x > rect.minX + 38 + size.width + 4 { hint.draw(at: NSPoint(x: x, y: rect.midY - hintSize.height / 2)) } // left out in a narrow pane
        }
    }

    // MARK: The mouse

    private func item(at event: NSEvent) -> Int? {
        let p = convert(event.locationInWindow, from: nil)
        return (0..<rows).first { rect(ofRow: $0).contains(p) }.map { $0 + top }
    }

    override func mouseMoved(with event: NSEvent) {
        guard let item = item(at: event), item != selected else { return }
        selected = item
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        scrolled -= event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / Self.rowHeight : event.scrollingDeltaY
        let step = Int(scrolled)
        guard step != 0 else { return }
        scrolled -= CGFloat(step)
        top = max(0, min(top + step, items.count - rows))
        selected = max(top, min(selected, top + rows - 1))
        needsDisplay = true
    }

    /// Clicks must not reach the text below.
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard let item = item(at: event) else { return }
        selected = item
        textView?.insertSelected()
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

// MARK: - When it appears

extension SourceTextView {
    /// Where the slash is, and what can take its place. The menu itself is hidden while nothing matches.
    struct Slash { var location: Int, items: [Insertion] }

    static var showsInsertMenu: Bool {
        get { Preference.insertMenu.isOn }
        set { Preference.insertMenu.isOn = newValue }
    }

    var isInsertMenuVisible: Bool { insertMenu?.isHidden == false }

    @objc func toggleInsertMenu(_ sender: Any?) {
        Self.showsInsertMenu.toggle()
        closeInsertMenu()
    }

    /// Call after the user has typed a slash.
    func slashTyped() {
        guard Self.showsInsertMenu, isEditable, !hasMarkedText(), let items = draft?.insertions(), !items.isEmpty else { return }
        slash = Slash(location: selectedRange().location - 1, items: items)
        updateInsertMenu(isNew: true)
    }

    /// Runs on every key and does nothing unless a slash is open, like the other functions here.
    @objc func closeInsertMenu() {
        guard slash != nil || typedLink != nil else { return }
        slash = nil
        typedLink?.loading?.cancel()
        typedLink = nil
        insertMenu?.isHidden = true
    }

    /// What has been typed after the slash. Nil when the caret is no longer at the end of it.
    private var slashQuery: String? {
        let caret = selectedRange()
        guard let slash, let storage = textStorage, let editor = delegate as? EditorView, caret.length == 0, caret.location > slash.location, caret.location - slash.location <= 30,
              caret.location <= storage.length, storage.mutableString.character(at: slash.location) == 47 else { return nil }
        let line = editor.index.line(at: slash.location)
        guard editor.index.contentEnd(of: line) == caret.location else { return nil }
        return storage.mutableString.substring(with: NSRange(location: slash.location + 1, length: caret.location - slash.location - 1))
    }

    /// Call when the caret has moved. The text may be in the middle of a change, so this must not look at the layout.
    func checkSlash() { if (slash != nil && slashQuery == nil) || (typedLink != nil && !isInTypedLink) { closeInsertMenu() } }

    /// Call when the text has changed.
    func updateInsertMenu(isNew: Bool = false) {
        guard let slash else { return updateLinkMenu() }
        guard let query = slashQuery else { return closeInsertMenu() }
        let items = Insertion.matching(query, in: slash.items)
        // It returns when the typo is deleted, or when the input method has finished.
        guard !items.isEmpty, !hasMarkedText() else { insertMenu?.isHidden = true; return }
        showMenu(items, named: "Insert", isNew: isNew)
    }

    func showMenu(_ items: [any MenuRow], named name: String, isNew: Bool) {
        let menu = insertMenu ?? makeInsertMenu()
        menu.setAccessibilityLabel(name)
        menu.show(items, isNew: isNew)
        menu.isHidden = false
        placeInsertMenu()
    }

    private func makeInsertMenu() -> InsertMenu {
        let menu = InsertMenu(for: self)
        insertMenu = menu
        addSubview(menu)
        NotificationCenter.default.addObserver(self, selector: #selector(closeInsertMenu), name: NSWindow.didResignKeyNotification, object: window)
        return menu
    }

    /// Call when the layout has changed.
    func placeInsertMenu() {
        guard isInsertMenuVisible, let insertMenu, let start = slash?.location ?? typedLink?.paren, let layoutManager, let textContainer, start < textStorage?.length ?? 0 else { return }
        func rect(_ length: Int) -> NSRect {
            let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: start, length: length), actualCharacterRange: nil)
            return layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        }
        var row = rect(1)
        row.size.height = rect(max(1, selectedRange().location - start)).maxY - row.minY // the text can wrap
        guard row.intersects(visibleRect) else { return closeInsertMenu() }
        insertMenu.place(at: row, in: visibleRect)
    }

    func insertMenuDidScroll() { if let insertMenu, isInsertMenuVisible, !visibleRect.intersects(insertMenu.line) { closeInsertMenu() } }

    /// Whether the menu took the key.
    func insertMenuHandles(_ selector: Selector) -> Bool {
        guard isInsertMenuVisible, !hasMarkedText() else { return false }
        switch selector {
        case #selector(moveUp(_:)): insertMenu?.move(by: -1)
        case #selector(moveDown(_:)): insertMenu?.move(by: 1)
        case #selector(insertNewline(_:)), #selector(insertTab(_:)): insertSelected()
        case #selector(cancelOperation(_:)): closeInsertMenu()
        default: return false
        }
        return true
    }

    func insertSelected() {
        guard isInsertMenuVisible, !hasMarkedText(), let insertMenu, insertMenu.items.indices.contains(insertMenu.selected), let editor = delegate as? EditorView else { return }
        let item = insertMenu.items[insertMenu.selected]
        if let target = item as? LinkTarget { return insert(target) }
        guard let slash, let kind = (item as? Insertion)?.kind else { return }
        let start = slash.location - editor.index.start(of: editor.index.line(at: slash.location))
        closeInsertMenu()
        edit { $0.inserting(kind, from: start) }
    }
}
