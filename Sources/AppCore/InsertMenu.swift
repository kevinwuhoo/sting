import AppKit
import SourceEditing
import SourceHighlighting

/// What a row of the menu shows.
protocol MenuRow { var title: String { get }; var symbol: String { get }; var picture: String? { get }; var hint: String { get } }
extension Insertion: MenuRow {}
extension MenuRow {
    /// Characters to show in place of the symbol.
    var picture: String? { nil }
}

/// The list below a slash, an emoji name or the address of a link. Like `FormatBar` it is a subview of the text view, so it cannot take the keyboard: the text view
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
            if let picture = item.picture {
                let picture = NSAttributedString(string: picture, attributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: color]), size = picture.size()
                picture.draw(at: NSPoint(x: rect.minX + 19 - size.width / 2, y: rect.midY - size.height / 2))
            } else if let image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)?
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
        textView?.insertMenuOverlay.insertSelected()
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

// MARK: - When it appears

extension SourceTextView {
    static var showsInsertMenu: Bool {
        get { Preference.insertMenu.isOn }
        set { Preference.insertMenu.isOn = newValue }
    }

    @objc func closeInsertMenu() { insertMenuOverlay.close() }
}

/// Opens the menu for a slash, for the address of a link (in LinkTargets.swift) and for an emoji name (in EmojiSuggestions.swift).
final class InsertMenuOverlay: SourceOverlay {
    /// Where the slash is, and what can take its place. The menu itself is hidden while nothing matches.
    struct Slash { var location: Int, items: [Insertion] }

    private(set) var menu: InsertMenu?
    private(set) var slash: Slash?
    var typedLink: TypedLink?
    /// Where the colon is that may open an emoji name.
    var colon: Int?

    var isVisible: Bool { menu?.isHidden == false }
    /// Whether something is being typed that the menu is for, even if nothing matches it.
    var isOpen: Bool { slash != nil || typedLink != nil || colon != nil }

    override func textChanged(byUser: Bool) { if byUser { update() } else { close() } }
    override func compositionChanged() { update() }
    override func selectionChanged(byUser: Bool) { if (slash != nil && slashQuery == nil) || (typedLink != nil && !isInTypedLink) || (colon != nil && emojiQuery == nil) { close() } }
    override func scrolled() { if let menu, isVisible, !textView.visibleRect.intersects(menu.line) { close() } }
    override func pointerPressed() { close() }
    override func contextMenuWillOpen() { close() }
    override func focusLost() { close() }
    override var shown: [NSView] { menu.map { $0.isHidden ? [] : [$0] } ?? [] }

    /// Call after the user has typed a slash.
    func slashTyped() {
        guard SourceTextView.showsInsertMenu, textView.isEditable, !textView.hasMarkedText(), let items = textView.draft?.insertions(), !items.isEmpty else { return }
        slash = Slash(location: textView.selectedRange().location - 1, items: items)
        update(isNew: true)
    }

    /// Runs on every key and does nothing unless a slash is open, like the other functions here.
    func close() {
        guard isOpen else { return }
        slash = nil
        typedLink?.loading?.cancel()
        typedLink = nil
        colon = nil
        menu?.isHidden = true
    }

    /// What has been typed after the slash. Nil when the caret is no longer at the end of it.
    private var slashQuery: String? {
        let caret = textView.selectedRange()
        guard let slash, let storage = textView.textStorage, let editor, caret.length == 0, caret.location > slash.location, caret.location - slash.location <= 30,
              caret.location <= storage.length, storage.mutableString.character(at: slash.location) == 47 else { return nil }
        let line = editor.index.line(at: slash.location)
        guard editor.index.contentEnd(of: line) == caret.location else { return nil }
        return storage.mutableString.substring(with: NSRange(location: slash.location + 1, length: caret.location - slash.location - 1))
    }

    private func update(isNew: Bool = false) {
        if colon != nil { return updateEmoji() }
        guard let slash else { return updateLinks() }
        guard let query = slashQuery else { return close() }
        let items = Insertion.matching(query, in: slash.items)
        // It returns when the typo is deleted, or when the input method has finished.
        guard !items.isEmpty, !textView.hasMarkedText() else { return hide() }
        show(items, named: "Insert", isNew: isNew)
    }

    /// Out of sight, but still open.
    func hide() { menu?.isHidden = true }

    func show(_ items: [any MenuRow], named name: String, isNew: Bool) {
        let menu = menu ?? makeMenu()
        menu.setAccessibilityLabel(name)
        menu.show(items, isNew: isNew)
        menu.isHidden = false
        layoutChanged()
    }

    private func makeMenu() -> InsertMenu {
        let menu = InsertMenu(for: textView)
        self.menu = menu
        textView.addSubview(menu)
        NotificationCenter.default.addObserver(textView, selector: #selector(SourceTextView.closeInsertMenu), name: NSWindow.didResignKeyNotification, object: textView.window)
        return menu
    }

    override var followsLayout: Bool { isVisible }

    override func layoutChanged() {
        guard isVisible, let menu, let start = slash?.location ?? typedLink?.paren ?? colon, let layoutManager = textView.layoutManager, let textContainer = textView.textContainer,
              start < textView.textStorage?.length ?? 0 else { return }
        func rect(_ length: Int) -> NSRect {
            let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: start, length: length), actualCharacterRange: nil)
            return layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer).offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
        }
        var row = rect(1)
        row.size.height = rect(max(1, textView.selectedRange().location - start)).maxY - row.minY // the text can wrap
        guard row.intersects(textView.visibleRect) else { return close() }
        menu.place(at: row, in: textView.visibleRect)
    }

    override func handles(_ command: Selector) -> Bool {
        guard isVisible, !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.moveUp(_:)): menu?.move(by: -1)
        case #selector(NSResponder.moveDown(_:)): menu?.move(by: 1)
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)): insertSelected()
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }

    func insertSelected() {
        guard isVisible, !textView.hasMarkedText(), let menu, menu.items.indices.contains(menu.selected), let editor else { return }
        let item = menu.items[menu.selected]
        if let target = item as? LinkTarget { return insert(target) }
        if let suggestion = item as? EmojiSuggestion { return insert(suggestion) }
        guard let slash, let kind = (item as? Insertion)?.kind else { return }
        let start = slash.location - editor.index.start(of: editor.index.line(at: slash.location))
        close()
        textView.edit { $0.inserting(kind, from: start) }
    }
}
