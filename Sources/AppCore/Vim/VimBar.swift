import AppKit

/// The line below the source while Vim keys are on: the mode, the keys of an unfinished command, messages, and the field
/// for `:`, `/` and `?`.
final class VimBar: NSView, NSTextFieldDelegate {
    private weak var pane: VimPane?
    private let label = NSTextField(labelWithString: ""), keys = NSTextField(labelWithString: ""), prefix = NSTextField(labelWithString: "")
    let field: NSTextField = VimField()
    /// Its own, as in the find bar.
    fileprivate let fieldEditor = VimFieldEditor()
    /// While the keyboard goes from the text to the field or back because the engine wants it.
    private(set) var isMovingKeyboard = false
    private var pause: Timer?

    private static let rowHeight = 28.0, margin = 10.0, mostLines = 12
    /// How long the user has to pause before what they have typed so far is searched for.
    static let pauseLength = 0.12

    init(pane: VimPane) {
        self.pane = pane
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: Self.rowHeight))
        let font = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        for text in [label, keys, prefix, field] { text.font = font }
        for text in [label, keys, prefix] { text.textColor = .secondaryLabelColor }
        label.maximumNumberOfLines = Self.mostLines
        label.lineBreakMode = .byTruncatingTail
        label.isSelectable = false
        keys.alignment = .right
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        (field.cell as? NSTextFieldCell)?.isScrollable = true
        fieldEditor.isFieldEditor = true
        fieldEditor.onKey = { [weak self] in self?.send($0) }
        for view in [label, keys, prefix, field] as [NSView] { addSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Vim keys")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// What the bar says, for tests.
    var text: String { label.stringValue }
    var hasKeyboard: Bool { window.map { $0.firstResponder === fieldEditor && field.currentEditor() != nil } ?? false }

    // MARK: Showing what the pane has

    func update() {
        guard let pane else { return }
        var isPrompt = false, text = pane.message
        switch pane.line {
        case .none: if text.isEmpty { text = pane.status.isEmpty ? pane.mode.rawValue : "\(pane.mode.rawValue)  \(pane.status)" }
        case .question(let question): text = question
        case .prompt(let prefix, let value):
            isPrompt = true
            set(self.prefix, prefix)
            field.setAccessibilityLabel(prefix == ":" ? "Command" : "Search")
            if field.stringValue != value { field.stringValue = value }
        }
        set(label, text)
        set(keys, isPrompt ? "" : pane.pendingKeys)
        if !isPrompt { moveKeyboard(false) } // before the field is hidden, which would leave the keyboard to nobody
        if field.isHidden == isPrompt || label.isHidden != isPrompt {
            (field.isHidden, prefix.isHidden, label.isHidden) = (!isPrompt, !isPrompt, isPrompt)
        }
        let lines = isPrompt ? 1 : min(Self.mostLines, text.split(separator: "\n", omittingEmptySubsequences: false).count)
        let height = lines > 1 ? Self.rowHeight + Double(lines - 1) * messageLineHeight : Self.rowHeight
        if frame.height != height {
            setFrameSize(NSSize(width: frame.width, height: height))
            (superview as? EditorView)?.tile()
        }
        if isPrompt { moveKeyboard(true) }
    }

    private func set(_ field: NSTextField, _ text: String) { if field.stringValue != text { field.stringValue = text } }
    private var lineHeight: CGFloat { ceil(label.font!.ascender - label.font!.descender + label.font!.leading) }
    /// What a label gives each further line of a message, which is more than the font's own numbers add up to.
    private lazy var messageLineHeight: CGFloat = {
        let cell = NSTextFieldCell(textCell: "x\nx"), room = NSRect(x: 0, y: 0, width: 1000, height: 1000)
        cell.font = label.font
        let two = cell.cellSize(forBounds: room).height
        cell.stringValue = "x"
        return ceil(two - cell.cellSize(forBounds: room).height)
    }()
    /// For tests: no line of a message is cut off.
    var showsAllOfItsText: Bool {
        layoutSubtreeIfNeeded()
        let needed = label.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: label.frame.width, height: 10_000)).height
        return label.isHidden || needed <= label.frame.height + 0.5
    }

    private func moveKeyboard(_ toField: Bool) {
        guard let window, let pane, toField != hasKeyboard else { return }
        // Closing the field leaves the keyboard alone if the user has gone elsewhere meanwhile.
        isMovingKeyboard = true
        defer { isMovingKeyboard = false }
        pause?.invalidate()
        window.makeFirstResponder(toField ? field : pane.textView)
        if toField { fieldEditor.setSelectedRange(NSRange(location: field.stringValue.utf16.count, length: 0)) }
    }

    // MARK: Typing in the field

    func controlTextDidChange(_ note: Notification) {
        guard let pane, case .prompt(let prefix, _) = pane.line, !fieldEditor.hasMarkedText() else { return }
        pane.line = .prompt(prefix, field.stringValue)
        pane.run("promptChanged", [field.stringValue])
        pause?.invalidate()
        let timer = Timer(timeInterval: Self.pauseLength, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.searchNow() } }
        pause = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// For tests: does not wait for the pause.
    func searchIfDue() {
        guard pause?.isValid == true else { return }
        pause?.invalidate()
        searchNow()
    }

    private func searchNow() {
        guard let pane, case .prompt = pane.line else { return }
        pane.run("promptPaused", limit: VimEngine.searchLimit)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(insertNewline(_:)): send("<CR>")
        case #selector(cancelOperation(_:)): send("<Esc>")
        case #selector(moveUp(_:)): send("<Up>")
        case #selector(moveDown(_:)): send("<Down>")
        case #selector(insertTab(_:)), #selector(insertBacktab(_:)): break // would leave the field
        case #selector(deleteBackward(_:)) where field.stringValue.isEmpty: send("<BS>")
        default: return false
        }
        return true
    }

    private func send(_ name: String) {
        pause?.invalidate()
        guard let pane, case .prompt = pane.line else { return }
        pane.message = ""
        pane.run("key", [name, -1, -1])
        if case .prompt = pane.line { fieldEditor.setSelectedRange(NSRange(location: field.stringValue.utf16.count, length: 0)) }
    }

    /// The keyboard has gone elsewhere: to the find bar, say.
    func controlTextDidEndEditing(_ note: Notification) {
        guard !isMovingKeyboard, let pane else { return }
        DispatchQueue.main.async { [weak self, weak pane] in
            if self?.hasKeyboard == false { pane?.leavePrompt() }
        }
    }

    // MARK: Drawing

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let margin = Self.margin, width = bounds.width, top = ((Self.rowHeight - lineHeight) / 2).rounded(), half = max(0, width * 0.3)
        label.frame = NSRect(x: margin, y: top, width: max(0, width - 2 * margin - (keys.stringValue.isEmpty ? 0 : half)), height: bounds.height - top)
        keys.frame = NSRect(x: width - margin - half, y: top, width: half, height: lineHeight)
        prefix.frame = NSRect(x: margin, y: top, width: 12, height: lineHeight)
        field.frame = NSRect(x: margin + 9, y: top, width: max(0, width - 2 * margin - 9), height: lineHeight + 1)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill(using: .sourceOver)
    }
}

private final class VimField: NSTextField {
    override class var cellClass: AnyClass? { get { Cell.self } set {} }
    private final class Cell: NSTextFieldCell {
        override func fieldEditor(for view: NSView) -> NSTextView? { (view.superview as? VimBar)?.fieldEditor }
    }
}

/// Vim's own keys for the field. All others edit it as they would any other.
private final class VimFieldEditor: NSTextView {
    var onKey: (String) -> Void = { _ in }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), !event.modifierFlags.contains(.command), !hasMarkedText(), let name = VimKey.name(of: event) {
            switch name {
            case "<C-u>", "<C-c>", "<C-[>": return onKey(name)
            case "<C-w>": return deleteWordBackward(nil)
            default: break
            }
        }
        super.keyDown(with: event)
    }

    // What is typed here is a command, not prose.
    override var isAutomaticQuoteSubstitutionEnabled: Bool { get { false } set {} }
    override var isAutomaticDashSubstitutionEnabled: Bool { get { false } set {} }
    override var isAutomaticTextReplacementEnabled: Bool { get { false } set {} }
    override var isAutomaticSpellingCorrectionEnabled: Bool { get { false } set {} }
}
