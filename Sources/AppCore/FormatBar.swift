import AppKit
import SourceHighlighting

/// The small bar over selected text.
///
/// It is a subview of the text view, not a window: it scrolls with the text, stays out from under the Find bar, and
/// has no way to take the keyboard. It is made the first time it is shown.
final class FormatBar: NSView {
    private static let inlineFormats: [(format: Format, symbol: String, name: String)] = [
        (.bold, "bold", "Bold (⌘B)"), (.italic, "italic", "Italic (⌘I)"), (.strikethrough, "strikethrough", "Strikethrough (⌥⌘X)"),
        (.code, "chevron.left.forwardslash.chevron.right", "Inline Code (⌥⌘C)"), (.link, "link", "Link (⌘K)"),
    ]
    private static let blockFormats: [(format: Format, name: String)] = [
        (.body, "Text"), (.heading1, "Heading 1"), (.heading2, "Heading 2"), (.heading3, "Heading 3"),
        (.bulleted, "Bulleted List"), (.numbered, "Numbered List"), (.task, "Task List"), (.quote, "Quote"),
    ]

    private let blocks = NSPopUpButton(frame: .zero, pullsDown: true)
    private let inline = NSSegmentedControl()
    private weak var textView: SourceTextView?

    init(for textView: SourceTextView) {
        self.textView = textView
        super.init(frame: .zero)

        blocks.isBordered = false
        blocks.addItem(withTitle: "") // a pull-down button shows its first item
        for (format, name) in Self.blockFormats {
            if format == .bulleted || format == .quote { blocks.menu?.addItem(.separator()) }
            blocks.menu?.addItem(withTitle: name, action: #selector(turnInto), keyEquivalent: "").target = self
            blocks.lastItem?.tag = format.rawValue
        }
        blocks.toolTip = "Turn into"
        blocks.setAccessibilityLabel("Turn into")

        inline.segmentCount = Self.inlineFormats.count
        inline.trackingMode = .selectAny
        for (i, f) in Self.inlineFormats.enumerated() {
            inline.setImage(NSImage(systemSymbolName: f.symbol, accessibilityDescription: f.name), forSegment: i)
            inline.setToolTip(f.name, forSegment: i)
        }
        inline.target = self
        inline.action = #selector(toggleInline)

        for control in [blocks, inline] {
            control.controlSize = .small
            control.font = .systemFont(ofSize: 12)
            control.refusesFirstResponder = true
            addSubview(control)
        }
        shadow = NSShadow()
        shadow?.shadowColor = .black.withAlphaComponent(0.25)
        shadow?.shadowBlurRadius = 8
        shadow?.shadowOffset = NSSize(width: 0, height: -2)
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Formatting")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// Shows which formats the selection has.
    func update(_ active: Set<Format>, canTurn: Bool) {
        for (i, f) in Self.inlineFormats.enumerated() { inline.setSelected(active.contains(f.format), forSegment: i) }
        for item in blocks.itemArray.dropFirst() { item.state = Format(rawValue: item.tag).map(active.contains) == true && !item.isSeparatorItem ? .on : .off }
        blocks.item(at: 0)?.title = Self.blockFormats.first { active.contains($0.format) }?.name ?? "Style"
        blocks.isEnabled = canTurn
    }

    private func fit(_ maxWidth: CGFloat) {
        blocks.sizeToFit() // for the height; the width it picks leaves a gap
        // In the narrowest pane, leave the menu room for a few letters.
        for i in 0..<inline.segmentCount { inline.setWidth(min(30, ((maxWidth - 62) / CGFloat(inline.segmentCount)).rounded(.down)), forSegment: i) }
        inline.sizeToFit()
        blocks.setFrameSize(NSSize(width: min(blocks.attributedTitle.size().width + 34, maxWidth - inline.frame.width - 18), height: blocks.frame.height)) // cuts its title short
        let height = 32.0
        blocks.setFrameOrigin(NSPoint(x: 6, y: ((height - blocks.frame.height) / 2).rounded()))
        inline.setFrameOrigin(NSPoint(x: blocks.frame.maxX + 6, y: ((height - inline.frame.height) / 2).rounded()))
        setFrameSize(NSSize(width: inline.frame.maxX + 6, height: height))
    }

    /// Goes above the selection's first row, or below its last one where there is no room, and always stays in view.
    func place(first: NSRect, last: NSRect, in visible: NSRect) {
        fit(visible.width - 16)
        let above = first.minY - frame.height - 6
        let y = above >= visible.minY + 4 ? above : last.maxY + 6
        setFrameOrigin(NSPoint(x: max(visible.minX + 8, min(first.minX, visible.maxX - frame.width - 8)).rounded(),
                               y: max(visible.minY + 4, min(y, visible.maxY - frame.height - 4)).rounded()))
    }

    @objc private func toggleInline() { textView?.apply(Self.inlineFormats[inline.selectedSegment].format) }
    @objc private func turnInto(_ item: NSMenuItem) { if let format = Format(rawValue: item.tag) { textView?.turn(into: format) } }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        NSColor.windowBackgroundColor.setFill()
        shape.fill()
        NSColor.separatorColor.setStroke()
        shape.stroke()
    }

    /// A click between the buttons must not reach the text below.
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

// MARK: - When it appears

extension SourceTextView {
    private static let barKey = "hidesFormatBar"
    static var showsBar: Bool {
        get { !UserDefaults.standard.bool(forKey: barKey) }
        set { UserDefaults.standard.set(!newValue, forKey: barKey) }
    }
    /// Long enough that a third click does not make it flicker.
    static let barDelay = 0.2
    /// Reading the formatting of more text than this is not worth the wait, and nobody formats that much at once.
    private static let barLimit = 10_000

    var isBarVisible: Bool { formatBar?.isHidden == false }

    @objc func toggleBar(_ sender: Any?) {
        Self.showsBar.toggle()
        hideBar()
    }

    /// Call after the user has selected something with the mouse. The keyboard does not count: whoever uses it has the
    /// shortcuts, and the bar would come and go between presses of Shift-arrow.
    func selectionMade() {
        guard selectedRange().length > 0, Self.showsBar else { return }
        hideBar()
        _ = bar // now, so that it notices when the window goes to the back
        isBarDue = true
        perform(#selector(showBar), with: nil, afterDelay: Self.barDelay)
    }

    /// Runs on every key, so it does nothing unless there is something to hide.
    @objc func hideBar() {
        if isBarDue {
            isBarDue = false
            NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(showBar), object: nil)
        }
        if isBarVisible { formatBar?.isHidden = true }
    }

    @objc func showBar() {
        isBarDue = false
        guard window?.firstResponder === self, isEditable, !hasMarkedText(), !isWritingToolsActive, let now = selectedDraft?.activeFormats() else { return }
        bar.update(now.formats, canTurn: now.canTurn)
        bar.isHidden = false
        placeBar()
    }

    private var bar: FormatBar {
        if let formatBar { return formatBar }
        let bar = FormatBar(for: self)
        bar.isHidden = true
        formatBar = bar
        addSubview(bar)
        NotificationCenter.default.addObserver(self, selector: #selector(hideBar), name: NSWindow.didResignKeyNotification, object: window)
        return bar
    }

    /// Call when the layout has changed. The bar goes away with its selection instead of staying at the edge.
    func placeBar() {
        guard isBarVisible, let bar = formatBar, let layoutManager, let textContainer, let range = selectedText else { return }
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil), origin = textContainerOrigin
        var first: NSRect?, last = NSRect.zero
        layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: textContainer) { rect, _ in
            last = rect.offsetBy(dx: origin.x, dy: origin.y)
            first = first ?? last
        }
        guard let first, first.minY < visibleRect.maxY, last.maxY > visibleRect.minY else { return hideBar() }
        bar.place(first: first, last: last, in: visibleRect)
    }

    /// Once out of view, the bar does not come back.
    func barDidScroll() {
        if let formatBar, isBarVisible, !visibleRect.intersects(formatBar.frame) { hideBar() }
    }

    /// From the start of the first selection to the end of the last.
    private var selectedText: NSRange? {
        guard let first = selectedRanges.first?.rangeValue, let last = selectedRanges.last?.rangeValue, last.upperBound > first.location else { return nil }
        return NSRange(location: first.location, length: last.upperBound - first.location)
    }

    private var selectedDraft: Draft? {
        guard let range = selectedText, let editor = delegate as? EditorView, let storage = textStorage else { return nil }
        let index = editor.index
        guard index.start(of: index.line(at: range.upperBound) + 1) - index.start(of: index.line(at: range.location)) <= Self.barLimit else { return nil }
        return Draft(storage.mutableString, index, selections: selectedRanges.map(\.rangeValue))
    }
}
