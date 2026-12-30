import AppKit
import SourceEditing
import SourceHighlighting

/// A small bar that floats over the text.
///
/// It is a subview of the text view, not a window: it scrolls with the text, stays out from under the Find bar, and
/// has no way to take the keyboard. It is made the first time it is shown. `GoToLineBar` only shares the looks.
class FloatingBar: NSView {
    init(label: String) {
        super.init(frame: .zero)
        shadow = NSShadow()
        shadow?.shadowColor = .black.withAlphaComponent(0.25)
        shadow?.shadowBlurRadius = 8
        shadow?.shadowOffset = NSSize(width: 0, height: -2)
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(label)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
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

/// The bar over selected text.
final class FormatBar: FloatingBar {
    private typealias Button = (format: Format, symbol: String, name: String)
    private static let groups: [[Button]] = [
        [(.bold, "bold", "Bold (⌘B)"), (.italic, "italic", "Italic (⌘I)"), (.strikethrough, "strikethrough", "Strikethrough (⌥⌘X)"),
         (.code, "chevron.left.forwardslash.chevron.right", "Inline Code (⌥⌘C)"), (.link, "link", "Link (⌘K)")],
        [(.bulleted, "list.bullet", "Bulleted List (⌥⌘4)"), (.numbered, "list.number", "Numbered List (⌥⌘5)"), (.task, "checklist", "Task List (⌥⌘6)")],
        [(.quote, "text.quote", "Quote (⌘')"), (.codeBlock, "curlybraces", "Code Block (⌥⇧⌘C)"), (.note, "exclamationmark.bubble", "Callout")], // the last one opens a menu
    ]
    private static let callout = 2

    /// The headings.
    private let blocks = NSPopUpButton(frame: .zero, pullsDown: true)
    private let buttons = groups.map { _ in NSSegmentedControl() }
    let callouts = NSMenu()
    private var active: Set<Format> = []
    private weak var textView: SourceTextView?

    init(for textView: SourceTextView) {
        self.textView = textView
        super.init(label: "Formatting")

        blocks.isBordered = false
        blocks.addItem(withTitle: "") // a pull-down button shows its first item
        add([(.body, "Text")] + Format.headings.map { ($0, "Heading \($0.headingLevel)") }, to: blocks.menu!)
        blocks.toolTip = "Text or heading"
        blocks.setAccessibilityLabel("Text or heading")
        add(Format.callouts.map { ($0.format, $0.mark.capitalized) }, to: callouts)

        for (control, group) in zip(buttons, Self.groups) {
            control.segmentCount = group.count
            control.trackingMode = .selectAny
            for (i, button) in group.enumerated() {
                let image = NSImage(systemSymbolName: button.symbol, accessibilityDescription: button.name)
                control.setImage(image?.withSymbolConfiguration(.init(pointSize: 15, weight: .medium)), forSegment: i)
                control.setToolTip(button.name, forSegment: i)
            }
            control.target = self
            control.action = #selector(press)
        }
        for control in [blocks] + buttons {
            control.controlSize = .large
            control.font = .systemFont(ofSize: 14)
            control.refusesFirstResponder = true
            addSubview(control)
        }
    }

    private func add(_ formats: [(Format, String)], to menu: NSMenu) {
        menu.autoenablesItems = false
        for (format, name) in formats {
            let item = menu.addItem(withTitle: name, action: #selector(choose), keyEquivalent: "")
            item.target = self
            item.tag = format.rawValue
        }
    }

    /// Shows which formats the selection has, and which it can get.
    func update(_ active: Set<Format>, available: Set<Format>) {
        self.active = active
        let isCallout = Format.callouts.contains { active.contains($0.format) }
        for (control, group) in zip(buttons, Self.groups) {
            for (i, button) in group.enumerated() {
                control.setSelected(button.format == .note ? isCallout : active.contains(button.format), forSegment: i)
                control.setEnabled(available.contains(button.format), forSegment: i)
            }
        }
        for item in blocks.itemArray.dropFirst() + callouts.items { item.state = Format(rawValue: item.tag).map(active.contains) == true ? .on : .off }
        // Short, to leave room for the buttons.
        let canTurn = available.contains(.body), level = active.map(\.headingLevel).max() ?? 0
        blocks.item(at: 0)?.title = level > 0 ? "H\(level)" : active.contains(.codeBlock) ? "Code" : canTurn && active.isDisjoint(with: [.body] + Format.lists) ? "Mixed" : "Text"
        blocks.isEnabled = canTurn
    }

    /// One row where the buttons get enough room, and otherwise two.
    private func fit(_ maxWidth: CGFloat) {
        let gap = 6.0, rowHeight = 44.0
        blocks.sizeToFit() // for the height; the width it picks leaves a gap
        let title = blocks.attributedTitle.size().width + 38
        let count = Self.groups.reduce(0) { $0 + $1.count }
        let single = min(40, ((maxWidth - title - gap * CGFloat(buttons.count + 2)) / CGFloat(count)).rounded(.down))
        let rows: [(controls: [NSControl], width: CGFloat)] = single >= 30 ? [([blocks] + buttons, single)] : [
            // In the narrowest pane, leave the menu room for a few letters.
            ([blocks, buttons[0]], min(40, ((maxWidth - 66) / CGFloat(Self.groups[0].count)).rounded(.down))),
            (Array(buttons[1...]), min(40, ((maxWidth - gap * 3) / CGFloat(count - Self.groups[0].count)).rounded(.down))),
        ]
        var width = 0.0
        for (i, row) in rows.enumerated() {
            for control in row.controls.compactMap({ $0 as? NSSegmentedControl }) {
                for segment in 0..<control.segmentCount { control.setWidth(row.width, forSegment: segment) }
                control.sizeToFit()
            }
            if i == 0 { // cuts the title short
                let others = row.controls.dropFirst().reduce(0) { $0 + $1.frame.width + gap }
                blocks.setFrameSize(NSSize(width: min(title, maxWidth - others - gap * 2), height: blocks.frame.height))
            }
            var x = gap
            for control in row.controls {
                control.setFrameOrigin(NSPoint(x: x, y: CGFloat(rows.count - 1 - i) * (rowHeight - gap) + ((rowHeight - control.frame.height) / 2).rounded()))
                x = control.frame.maxX + gap
            }
            width = max(width, x)
        }
        setFrameSize(NSSize(width: width, height: rowHeight + CGFloat(rows.count - 1) * (rowHeight - gap)))
    }

    /// Goes above the selection's first row, or below its last one where there is no room, and always stays in view.
    func place(first: NSRect, last: NSRect, in visible: NSRect) {
        fit(visible.width - 16)
        let above = first.minY - frame.height - 6
        let y = above >= visible.minY + 4 ? above : last.maxY + 6
        setFrameOrigin(NSPoint(x: max(visible.minX + 8, min(first.minX, visible.maxX - frame.width - 8)).rounded(),
                               y: max(visible.minY + 4, min(y, visible.maxY - frame.height - 4)).rounded()))
    }

    @objc private func press(_ control: NSSegmentedControl) {
        guard let group = buttons.firstIndex(of: control), Self.groups[group].indices.contains(control.selectedSegment) else { return }
        let format = Self.groups[group][control.selectedSegment].format
        if format == .note {
            // The click has already switched the button over.
            control.setSelected(Format.callouts.contains { active.contains($0.format) }, forSegment: Self.callout)
            callouts.popUp(positioning: nil, at: NSPoint(x: control.frame.maxX - control.width(forSegment: Self.callout), y: control.frame.minY - 4), in: self)
        } else if format.rawValue <= Format.link.rawValue {
            textView?.apply(format)
        } else {
            textView?.turn(into: format)
        }
    }
    @objc private func choose(_ item: NSMenuItem) { if let format = Format(rawValue: item.tag) { textView?.turn(into: format) } }
}

// MARK: - When it appears

extension SourceTextView {
    static var showsBar: Bool {
        get { Preference.formatBar.isOn }
        set { Preference.formatBar.isOn = newValue }
    }
    /// Long enough that a third click does not make it flicker.
    static let barDelay = 0.2

    @objc func showBar() { formatBarOverlay.show() }
    @objc func hideBar() { formatBarOverlay.hide() }
}

final class FormatBarOverlay: SourceOverlay {
    /// Reading the formatting of more text than this is not worth the wait, and nobody formats that much at once.
    private static let limit = 100_000

    private(set) var bar: FormatBar?
    /// It is about to appear.
    var isDue = false
    var isVisible: Bool { bar?.isHidden == false }

    override func selectionChanged(byUser: Bool) { hide() }
    override func pointerPressed() { hide() }
    override func pointerReleased() { selectionMade() }
    override func contextMenuWillOpen() { hide() }
    override func focusLost() { hide() }
    override func handles(_ command: Selector) -> Bool {
        guard command == #selector(NSResponder.cancelOperation(_:)), isVisible || isDue else { return false }
        hide()
        return true
    }
    override var shown: [NSView] { bar.map { $0.isHidden ? [] : [$0] } ?? [] }

    /// Call after the user has selected something with the mouse. The keyboard does not count: whoever uses it has the
    /// shortcuts, and the bar would come and go between presses of Shift-arrow.
    func selectionMade() {
        guard textView.selectedRange().length > 0, SourceTextView.showsBar else { return }
        hide()
        _ = madeBar // now, so that it notices when the window goes to the back
        isDue = true
        textView.perform(#selector(SourceTextView.showBar), with: nil, afterDelay: SourceTextView.barDelay)
    }

    /// Runs on every key, so it does nothing unless there is something to hide.
    func hide() {
        if isDue {
            isDue = false
            NSObject.cancelPreviousPerformRequests(withTarget: textView, selector: #selector(SourceTextView.showBar), object: nil)
        }
        if isVisible { bar?.isHidden = true }
    }

    func show() {
        isDue = false
        guard textView.window?.firstResponder === textView, textView.isEditable, !textView.hasMarkedText(), !textView.isWritingToolsActive,
              let now = selectedDraft?.activeFormats() else { return textView.tableBarOverlay.update() }
        let bar = madeBar
        bar.update(now.formats, available: now.available)
        textView.tableButtonsOverlay.hide()
        textView.tableBarOverlay.hide()
        bar.isHidden = false
        layoutChanged()
    }

    private var madeBar: FormatBar {
        if let bar { return bar }
        let bar = FormatBar(for: textView)
        bar.isHidden = true
        self.bar = bar
        textView.addSubview(bar)
        NotificationCenter.default.addObserver(textView, selector: #selector(SourceTextView.hideBar), name: NSWindow.didResignKeyNotification, object: textView.window)
        return bar
    }

    override var followsLayout: Bool { isVisible }

    /// The bar goes away with its selection instead of staying at the edge.
    override func layoutChanged() {
        guard isVisible, let bar, let layoutManager = textView.layoutManager, let textContainer = textView.textContainer, let range = selectedText else { return }
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil), origin = textView.textContainerOrigin
        var first: NSRect?, last = NSRect.zero
        layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: textContainer) { rect, _ in
            last = rect.offsetBy(dx: origin.x, dy: origin.y)
            first = first ?? last
        }
        let visible = textView.visibleRect
        guard let first, first.minY < visible.maxY, last.maxY > visible.minY else { return hide() }
        bar.place(first: first, last: last, in: visible)
    }

    /// Once out of view, the bar does not come back.
    override func scrolled() {
        if let bar, isVisible, !textView.visibleRect.intersects(bar.frame) { hide() }
    }

    /// From the start of the first selection to the end of the last.
    private var selectedText: NSRange? {
        let ranges = textView.selectedRanges
        guard let first = ranges.first?.rangeValue, let last = ranges.last?.rangeValue, last.upperBound > first.location else { return nil }
        return NSRange(location: first.location, length: last.upperBound - first.location)
    }

    private var selectedDraft: Draft? {
        guard let range = selectedText, let editor, let storage = textView.textStorage else { return nil }
        let index = editor.index
        guard index.start(of: index.line(at: range.upperBound) + 1) - index.start(of: index.line(at: range.location)) <= Self.limit else { return nil }
        return Draft(storage.mutableString, index, selections: textView.selectedRanges.map(\.rangeValue))
    }
}
