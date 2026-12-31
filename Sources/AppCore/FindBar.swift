import AppKit
import PreviewCore

/// A pane that can be searched. `EditorView` and `PreviewPane` differ in how they search, not in the bar.
@MainActor protocol FindHost: AnyObject {
    /// Made when Find is first used.
    var findBar: FindBar? { get set }
    var isFindBarVisible: Bool { get }
    var canReplace: Bool { get }
    /// Whether the document is locked, so that nothing can be replaced for now.
    var isLocked: Bool { get }
    /// The user tried to replace something all the same.
    func refuseEdit()
    /// Whether the pane itself draws one.
    var drawsLineBelowFindBar: Bool { get }
    var canFind: Bool { get }
    var hasSelection: Bool { get }

    func showFindBar()
    /// Gives the keyboard back to the pane.
    func hideFindBar()
    func findBarHeightChanged()
    /// The bar looks for something else now, while the selection may be the same.
    func searchChanged()
    var documentUndoManager: UndoManager? { get }
    /// The user is about to move in this pane, so the other one should follow.
    func willFind()

    /// Selects the first match from the start of the selection on, so that a match stays while its text is typed.
    /// Without rules, or a match, nothing stays selected.
    func selectFirst(_ rules: FindRules?) async
    func selectNext(_ rules: FindRules, backwards: Bool) async
    /// Nil if the text changed meanwhile.
    func count(_ rules: FindRules) async -> FindCount?
    /// Makes the selected text what every pane looks for.
    func shareSelection()
    /// False if the selection was not a match, and so only the next one was selected.
    func replaceSelected(_ rules: FindRules, with text: String) async -> Bool
    /// How many there were. Nil if the text changed meanwhile, and nothing was replaced.
    func replaceAll(_ rules: FindRules, with text: String) async -> Int?
}

extension FindHost {
    /// The Edit > Find items name their action in their tag.
    func canPerformFind(_ item: NSValidatedUserInterfaceItem) -> Bool {
        guard canFind, let action = NSTextFinder.Action(rawValue: item.tag) else { return false }
        return switch action {
        case .showFindInterface: true
        case .showReplaceInterface: canReplace && !isLocked
        case .hideFindInterface: isFindBarVisible
        case .nextMatch, .previousMatch: !rulesInUse.query.isEmpty
        case .setSearchString: hasSelection
        default: false
        }
    }

    func performFind(_ sender: Any?) {
        guard let item = sender as? NSValidatedUserInterfaceItem, canPerformFind(item), let action = NSTextFinder.Action(rawValue: item.tag) else { return }
        switch action {
        case .showFindInterface, .showReplaceInterface:
            let bar = findBar ?? FindBar(host: self)
            findBar = bar
            bar.open(replacing: action == .showReplaceInterface)
        case .hideFindInterface: hideFindBar()
        case .nextMatch, .previousMatch:
            willFind()
            let rules = rulesInUse, backwards = action == .previousMatch
            if isFindBarVisible, let findBar { findBar.goToNext(backwards: backwards) } else { Task { await selectNext(rules, backwards: backwards) } }
        case .setSearchString: shareSelection()
        default: break
        }
    }

    private var rulesInUse: FindRules { isFindBarVisible ? findBar?.rules ?? FindRules(query: "") : FindRules() }
}

/// The bar above a pane. AppKit's own shows only a total, only in the source and only until Return, and its rows do not
/// line up when it can replace.
final class FindBar: NSView, NSSearchFieldDelegate {
    private weak var host: FindHost?
    let field = FindField(), replacement: NSTextField = FindReplacementField(), countLabel = NSTextField(labelWithString: "")
    private let arrows = NSSegmentedControl(), done = NSButton(title: "Done", target: nil, action: nil)
    let replace = NSButton(title: "Replace", target: nil, action: nil), replaceAll = NSButton(title: "All", target: nil, action: nil)
    private let disclosure = NSButton(title: "", target: nil, action: nil)
    private(set) var isReplacing = false
    /// Its own, because a second window with the same one would take the keyboard away from the first.
    fileprivate let fieldEditor = FindFieldEditor()
    private var searched: FindRules?
    /// After replacing, ⌘Z in the bar brings the text back, until something is typed here again.
    fileprivate var undoesReplacing = false
    fileprivate var documentUndoManager: UndoManager? { host?.documentUndoManager }

    init(host: FindHost) {
        self.host = host
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: Self.rowHeight + 2 * Self.margin))
        autoresizingMask = .width
        field.placeholderString = "Find"
        field.delegate = self
        (field.target, field.action) = (self, #selector(fieldChanged)) // the clear button, while the keyboard is elsewhere
        field.sendsWholeSearchString = true
        field.setAccessibilityLabel("Find")
        replacement.placeholderString = "Replace with"
        replacement.delegate = self
        replacement.bezelStyle = .roundedBezel
        replacement.setAccessibilityLabel("Replace with")
        for text in [field, replacement] as [NSTextField] { (text.cell as? NSTextFieldCell)?.isScrollable = true }
        countLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        countLabel.textColor = .secondaryLabelColor
        countLabel.alignment = .center
        arrows.segmentCount = 2
        arrows.trackingMode = .momentary
        for (i, name, title) in [(0, "chevron.left", "Previous Match"), (1, "chevron.right", "Next Match")] {
            arrows.setImage(NSImage(systemSymbolName: name, accessibilityDescription: title), forSegment: i)
            arrows.setToolTip(title, forSegment: i)
        }
        disclosure.bezelStyle = .disclosure
        disclosure.setButtonType(.pushOnPushOff)
        disclosure.toolTip = "Replace"
        disclosure.setAccessibilityLabel("Replace")
        replaceAll.setAccessibilityLabel("Replace All")
        for (control, action) in [(arrows, #selector(arrowPressed)), (done, #selector(close)), (replace, #selector(replacePressed)),
                                  (replaceAll, #selector(replaceAllPressed)), (disclosure, #selector(disclosurePressed))] as [(NSControl, Selector)] {
            (control.target, control.action) = (self, action)
        }
        for view in [disclosure, field, countLabel, arrows, done, replacement, replace, replaceAll] as [NSView] { addSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Find bar")
        updateRows()
        fieldEditor.isFieldEditor = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(readOptions), name: FindRules.optionsWereChosen, object: nil)
        for name in [NSApplication.didBecomeActiveNotification, FindRules.selectionWasShared] { center.addObserver(self, selector: #selector(readShared), name: name, object: nil) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Layout

    private static let rowHeight = 24.0, margin = 6.0, gap = 8.0, rowGap = 6.0
    private static let countWidth = 92.0, narrowestWithCount = 380.0, narrowestWithArrows = 220.0

    var fullHeight: CGFloat { (isReplacing ? 2 : 1) * Self.rowHeight + (isReplacing ? Self.rowGap : 0) + 2 * Self.margin + 1 }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    /// The controls on the right make a column of one width, so that both fields end at the same place.
    override func layout() {
        super.layout()
        let gap = Self.gap, hasCount = bounds.width >= Self.narrowestWithCount
        let hasArrows = bounds.width >= Self.narrowestWithArrows // Return does the same
        for button in [replace, replaceAll] { button.controlSize = hasArrows ? .regular : .small }
        func place(_ view: NSView, _ x: CGFloat, _ width: CGFloat, row: CGFloat) {
            let height = min(view.intrinsicContentSize.height, Self.rowHeight), top = Self.margin + row * (Self.rowHeight + Self.rowGap)
            view.frame = NSRect(x: x, y: top + ((Self.rowHeight - height) / 2).rounded(), width: width, height: height)
        }
        let doneWidth = ceil(done.intrinsicContentSize.width), arrowsWidth = hasArrows ? ceil(arrows.intrinsicContentSize.width) + gap : 0
        let allWidth = ceil(replaceAll.intrinsicContentSize.width), replaceWidth = ceil(replace.intrinsicContentSize.width)
        let left = disclosure.isHidden ? 10 : 26.0
        let column = max((hasCount ? Self.countWidth + gap : 0) + arrowsWidth + doneWidth, isReplacing && hasArrows ? replaceWidth + gap + allWidth : 0)
        let right = bounds.width - 10, columnStart = max(right - column, left + 40 + gap), fieldWidth = columnStart - gap - left
        place(disclosure, 7, 14, row: 0)
        place(field, left, fieldWidth, row: 0)
        countLabel.isHidden = !hasCount
        place(countLabel, columnStart, Self.countWidth, row: 0)
        place(done, right - doneWidth, doneWidth, row: 0)
        arrows.isHidden = !hasArrows
        place(arrows, right - doneWidth - arrowsWidth, max(arrowsWidth - gap, 0), row: 0)
        place(replaceAll, right - allWidth, allWidth, row: 1)
        if hasArrows {
            place(replacement, left, fieldWidth, row: 1)
            place(replace, columnStart, right - allWidth - gap - columnStart, row: 1)
        } else { // the buttons need all the room there is
            let start = right - allWidth - 4 - replaceWidth
            place(replacement, 10, start - 4 - 10, row: 1)
            place(replace, start, replaceWidth, row: 1)
        }
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        needsLayout = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        guard host?.drawsLineBelowFindBar != true else { return }
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill(using: .sourceOver)
    }

    private func updateRows() {
        disclosure.isHidden = host?.canReplace != true
        disclosure.state = isReplacing ? .on : .off
        for view in [replacement, replace, replaceAll] { view.isHidden = !isReplacing }
        field.nextKeyView = isReplacing ? replacement : arrows
        replacement.nextKeyView = arrows
        arrows.nextKeyView = done
        done.nextKeyView = isReplacing ? replace : field
        replace.nextKeyView = replaceAll
        replaceAll.nextKeyView = field
        needsLayout = true
        guard frame.height != fullHeight else { return }
        setFrameSize(NSSize(width: frame.width, height: fullHeight))
        host?.findBarHeightChanged()
    }

    // MARK: Opening

    func open(replacing: Bool) {
        readShared()
        if replacing, !isReplacing {
            isReplacing = true
            updateRows()
        }
        host?.showFindBar()
        field.menuNeedsUpdate(for: self)
        window?.makeFirstResponder(field)
        field.selectText(nil)
        updateButtons()
        refresh()
    }

    @objc func close() { host?.hideFindBar() }

    /// Other than by replacing, undo or redo.
    func textWasEdited() { undoesReplacing = false }

    func stop() {
        undoesReplacing = false
        searching?.cancel()
        counting?.cancel()
        setCount("")
    }

    /// What another pane, window or app last searched for.
    @objc func readShared() {
        let query = FindRules.sharedQuery
        if !query.isEmpty { field.stringValue = query }
        readOptions()
    }

    @objc private func readOptions() {
        field.menuNeedsUpdate(for: self)
        guard rules != searched else { return }
        searched = rules
        updateButtons()
        host?.searchChanged()
        refresh()
    }

    // MARK: Searching

    /// Nil while there is nothing to search for.
    var rules: FindRules? {
        guard !field.stringValue.isEmpty else { return nil }
        var rules = FindRules(query: field.stringValue)
        if host?.canReplace != true { rules.match = .contains } // WebKit knows no other
        return rules
    }
    private var searching: Task<Void, Never>?
    private var counting: Task<Void, Never>?
    /// Never cancelled: closing the bar or typing in it must not leave half of the matches replaced.
    private var replacing: Task<Void, Never>?

    func controlTextDidChange(_ note: Notification) {
        if note.object as? NSTextField === field { search() }
    }

    @objc private func fieldChanged() {
        if field.stringValue != searched?.query ?? "" { search() }
    }

    private func search() {
        guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        if !field.stringValue.isEmpty { FindRules(query: field.stringValue).share() }
        queryChanged()
    }

    private func queryChanged() {
        updateButtons()
        let rules = rules
        searched = rules
        searching?.cancel()
        host?.willFind()
        searching = Task { [weak self, replacing] in
            await replacing?.value
            guard !Task.isCancelled else { return }
            await self?.host?.selectFirst(rules)
            if !Task.isCancelled { self?.refresh() }
        }
        refresh()
    }

    func goToNext(backwards: Bool) {
        guard rules != nil else { return }
        host?.willFind()
        afterSearching { bar, host, rules in await host.selectNext(rules, backwards: backwards) }
    }

    /// One at a time, in the order the user asked.
    private func afterSearching(_ act: @escaping @MainActor (FindBar, FindHost, FindRules) async -> Void) {
        guard let rules else { return }
        searching = Task { [weak self, searching, replacing] in
            await searching?.value
            await replacing?.value
            guard !Task.isCancelled, let self, let host else { return }
            await act(self, host, rules)
        }
    }

    private func replace(_ act: @escaping @MainActor (FindBar, FindHost, FindRules) async -> Void) {
        guard let rules else { return }
        if host?.isLocked == true { host?.refuseEdit(); return }
        host?.willFind()
        replacing = Task { [weak self, searching, replacing] in
            await searching?.value
            await replacing?.value
            guard let self, let host else { return }
            await act(self, host, rules)
        }
    }

    /// For tests: until nothing asked for so far is still going on.
    func finish() async {
        while let counting {
            let (searching, replacing) = (searching, replacing)
            await searching?.value
            await replacing?.value
            await counting.value
            if searching == self.searching, replacing == self.replacing, counting == self.counting { return }
        }
    }

    /// Counts again. Call when the selection or the text has changed.
    func refresh(after delay: Duration = .zero) {
        counting?.cancel()
        guard host?.isFindBarVisible == true else { return }
        counting = Task { [weak self] in
            // A number from before stays for a moment, so that it does not flicker with every key.
            let clearing = Task { [weak self] in
                if (try? await Task.sleep(for: .milliseconds(250))) != nil { self?.setCount("") }
            }
            defer { clearing.cancel() }
            try? await Task.sleep(for: delay)
            await self?.searching?.value
            await self?.replacing?.value
            guard !Task.isCancelled, let self, let host else { return }
            var count: FindCount?
            if let rules {
                count = await host.count(rules)
                // The preview forgets its counts when it has drawn formulas or diagrams, and does not say so.
                for wait in [100, 200, 400, 800, 1600, 3200] where count == nil && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(wait))
                    if !Task.isCancelled { count = await host.count(rules) }
                }
                // While WebKit goes to a match, the selection can be something else for a moment. This looks once more.
                if let first = count, first.index == nil, first.total > 0, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                    if !Task.isCancelled { count = await host.count(rules) }
                }
            }
            if !Task.isCancelled { setCount(count?.text ?? "") }
        }
    }

    private func setCount(_ text: String) {
        guard countLabel.stringValue != text else { return }
        countLabel.stringValue = text
        guard !text.isEmpty, window?.isKeyWindow == true else { return }
        NSAccessibility.post(element: countLabel, notification: .announcementRequested, userInfo: [.announcement: text])
    }

    func updateButtons() {
        arrows.isEnabled = !field.stringValue.isEmpty
        for control in [replace, replaceAll] { control.isEnabled = arrows.isEnabled && host?.isLocked != true }
    }

    // MARK: Commands

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(cancelOperation(_:)): close()
        case #selector(insertNewline(_:)):
            if control === replacement { replacePressed() } else { goToNext(backwards: NSEvent.modifierFlags.contains(.shift)) }
        default: return false
        }
        return true
    }

    override func cancelOperation(_ sender: Any?) { close() }

    @objc private func arrowPressed() { goToNext(backwards: arrows.selectedSegment == 0) }

    @objc private func disclosurePressed() {
        isReplacing.toggle()
        let hadKeyboard = (window?.firstResponder as? NSView)?.isDescendant(of: self) == true
        updateRows()
        if hadKeyboard { window?.makeFirstResponder(isReplacing ? replacement : field) }
    }

    @objc private func replacePressed() {
        let text = replacement.stringValue
        replace { bar, host, rules in
            if await host.replaceSelected(rules, with: text) { bar.noteReplaced() }
        }
    }

    @objc private func replaceAllPressed() {
        let text = replacement.stringValue
        replace { bar, host, rules in
            guard let count = await host.replaceAll(rules, with: text) else { return bar.refresh() }
            if count > 0 { bar.noteReplaced() }
            guard host.isFindBarVisible else { return }
            bar.counting?.cancel() // it would say that there are none
            bar.setCount("\(count.formatted()) replaced")
        }
    }

    private func noteReplaced() { undoesReplacing = host?.isFindBarVisible == true }

    @objc func performFindPanelAction(_ sender: Any?) { host?.performFind(sender) }

    func canPerformFind(_ item: NSValidatedUserInterfaceItem) -> Bool { host?.canPerformFind(item) == true }

    // MARK: Options

    @objc fileprivate func toggleCase(_ item: NSMenuItem) { change { $0.ignoresCase.toggle() } }
    @objc fileprivate func chooseMatch(_ item: NSMenuItem) { change { $0.match = FindRules.Match(rawValue: item.tag) ?? .contains } }

    private func change(_ edit: (inout FindRules) -> Void) {
        var rules = field.stringValue.isEmpty ? FindRules() : FindRules(query: field.stringValue)
        edit(&rules)
        rules.share()
        field.menuNeedsUpdate(for: self)
        queryChanged()
        NotificationCenter.default.post(name: FindRules.optionsWereChosen, object: nil)
    }

    fileprivate func optionsMenu() -> NSMenu {
        let rules = FindRules(query: ""), menu = NSMenu(title: "Options")
        func add(_ title: String, _ action: Selector, _ isOn: Bool, tag: Int = 0) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            (item.target, item.tag, item.state) = (self, tag, isOn ? .on : .off)
        }
        add("Ignore Case", #selector(toggleCase), rules.ignoresCase)
        guard host?.canReplace == true else { return menu }
        menu.addItem(.separator())
        for (title, match) in [("Contains", FindRules.Match.contains), ("Starts With", .startsWith), ("Full Word", .fullWord)] {
            add(title, #selector(chooseMatch), rules.match == match, tag: match.rawValue)
        }
        return menu
    }
}

// MARK: The fields

/// The commands of Edit > Find reach the text being edited first, and a plain field would turn them down.
private final class FindFieldEditor: NSTextView {
    private var bar: FindBar? {
        var view = superview
        while let v = view, !(v is FindBar) { view = v.superview }
        return view as? FindBar
    }

    override var undoManager: UndoManager? {
        if let bar, bar.undoesReplacing, let manager = bar.documentUndoManager { return manager }
        return super.undoManager
    }

    override func shouldChangeText(in range: NSRange, replacementString: String?) -> Bool {
        bar?.undoesReplacing = false // before this change is registered
        return super.shouldChangeText(in: range, replacementString: replacementString)
    }

    override func performFindPanelAction(_ sender: Any?) { bar?.performFindPanelAction(sender) }
    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(performFindPanelAction(_:)) ? bar?.canPerformFind(item) == true : super.validateMenuItem(item)
    }
}

final class FindField: NSSearchField {
    override class var cellClass: AnyClass? { get { Cell.self } set {} }
    private final class Cell: NSSearchFieldCell {
        override func fieldEditor(for view: NSView) -> NSTextView? { (view.superview as? FindBar)?.fieldEditor }
    }
    fileprivate func menuNeedsUpdate(for bar: FindBar) { searchMenuTemplate = bar.optionsMenu() }
}

private final class FindReplacementField: NSTextField {
    override class var cellClass: AnyClass? { get { Cell.self } set {} }
    private final class Cell: NSTextFieldCell {
        override func fieldEditor(for view: NSView) -> NSTextView? { (view.superview as? FindBar)?.fieldEditor }
    }
}
