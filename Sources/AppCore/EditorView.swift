import AppKit
import DocumentIO
import MarkdownCore
import PreviewCore
import SourceHighlighting

/// The source pane: a plain-text TextKit 1 view with highlighting applied only to visible lines.
///
/// TextKit 1 is deliberate. TextKit 2 estimates off-screen heights, which made scrolling to a source line
/// miss, and scroll sync depends on that. Do not touch `textLayoutManager`.
public final class EditorView: NSScrollView, NSTextViewDelegate, @preconcurrency NSTextStorageDelegate {
    public let textView: SourceTextView
    private let storage = NSTextStorage()
    private let layoutManager = SourceLayoutManager()
    private let container = SourceContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))

    private(set) var index = LineIndex()
    /// Whether each line's colours are current.
    private var isColored: [Bool] = [false]
    private var tokens: [Token] = []
    private var isLoading = false
    private var isColoring = false
    private var isUpdating = false

    /// The text changed through typing, paste, undo and so on.
    /// The argument is false when another program made the change.
    var onEdit: (_ byUser: Bool) -> Void = { _ in }
    private(set) var editCount = 0
    /// The lines changed since `takeEdits` was last called.
    private var edits: LineChange?
    var onScroll: () -> Void = {}
    var onSelectionChange: () -> Void = {}
    /// The user is working in this pane, so it should lead scroll sync.
    var onUserInput: () -> Void = {}
    var documentUndoManager: UndoManager?
    /// Nothing the user does changes the text. `NSTextView` asks `shouldChangeText` about every change, and that says no
    /// while the view is not editable. Only `update` gets through, with what another program wrote.
    var isLocked = false {
        didSet {
            guard isLocked != oldValue else { return }
            if isComposing { // what is there so far stays
                textView.unmarkText()
                textView.inputContext?.discardMarkedText()
            }
            textView.isEditable = !isLocked
            textView.lockOverlay = isLocked ? LockOverlay(over: textView) : nil
            textView.hideBar()
            textView.closeInsertMenu()
            textView.tableButtonsOverlay.hide()
            textView.tableBarOverlay.update()
            findBar?.updateButtons()
        }
    }

    /// The user tried to change the locked text, here or, with a click on a task, in the preview.
    var onRefusedEdit: (_ inPreview: Bool) -> Void = { _ in }
    func refuseEdit() { onRefusedEdit(false) }

    public init() {
        layoutManager.allowsNonContiguousLayout = true
        storage.addLayoutManager(layoutManager)
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        container.lineUpListItems = Preference.listIndent.isOn
        textView = SourceTextView(frame: .zero, textContainer: container)
        super.init(frame: NSRect(x: 0, y: 0, width: 500, height: 700))
        container.lineStart = { [weak self] location in self.map { $0.index.start(of: $0.index.line(at: location)) } ?? location }

        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.textContainerInset = NSSize(width: SourceTextView.margin, height: SourceTextView.margin)
        textView.isVerticallyResizable = true
        textView.autoresizingMask = .width
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.frame = NSRect(origin: .zero, size: contentSize)
        useBaseForTyping()
        textView.font = SyntaxTheme.base[.font] as? NSFont
        textView.setAccessibilityLabel("Markdown source")
        usualSelection = textView.selectedTextAttributes
        textView.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: textView))

        hasVerticalScroller = true
        documentView = textView
        textView.delegate = self
        storage.delegate = self
        if Preference.lineNumbers.isOn { textView.lineNumbers.show(true) }
        textView.beforeDrawing = { [weak self] in
            self?.colorVisibleLines()
            self?.textView.vim?.markMatches()
            self?.highlightMatches()
        }
        textView.onUserInput = { [weak self] in self?.userWillScroll() }

        contentView.postsBoundsChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(didScroll), name: NSView.boundsDidChangeNotification, object: contentView)
        textView.postsFrameChangedNotifications = true
        center.addObserver(self, selector: #selector(heightChanged), name: NSView.frameDidChangeNotification, object: textView)
        center.addObserver(self, selector: #selector(userWillScroll), name: NSScrollView.willStartLiveScrollNotification, object: self)
        textView.applyVimKeys()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Text

    public var text: String { storage.mutableString.copy() as! String }
    var utf16Count: Int { storage.length }
    func text(in range: NSRange) -> String { storage.mutableString.substring(with: range) }

    /// Nil while an input method is composing, because that text is not final.
    func snapshot() -> TextSnapshot? {
        isComposing ? nil : TextSnapshot(copying: storage.mutableString)
    }

    /// Lines past the end are left out.
    func snapshot(ofLines lines: Range<Int>) -> TextSnapshot {
        let start = index.start(of: lines.lowerBound), end = index.start(of: lines.upperBound)
        return TextSnapshot(copying: storage.mutableString, range: NSRange(location: start, length: end - start))
    }

    /// The selected parts of the text, which Option makes several. Empty while an input method is composing.
    var selectedParts: [NSRange] { isComposing ? [] : textView.selectedRanges.map(\.rangeValue).filter { $0.length > 0 } }

    /// Each part on lines of its own.
    func snapshot(of parts: [NSRange]) -> TextSnapshot {
        if parts.count == 1 { return TextSnapshot(copying: storage.mutableString, range: parts[0]) }
        return TextSnapshot(copying: parts.map(text(in:)).joined(separator: "\n") as NSString)
    }

    /// Where images go once they are saved. The places move along with the text around them.
    private var places: [Int: NSRange] = [:]
    private var lastPlace = 0
    var savingImages: Task<Void, Never>?
    var isSavingImages: Bool { !places.isEmpty }

    func hold(_ range: NSRange) -> Int {
        lastPlace += 1
        places[lastPlace] = range
        return lastPlace
    }
    func release(_ place: Int) -> NSRange { places.removeValue(forKey: place)! }
    func movePlaces(at old: NSRange, to new: Int) { places = places.mapValues { $0 == old ? NSRange(location: new, length: 0) : $0 } }

    private func movePlaces(past range: NSRange, delta: Int) {
        let start = range.location, end = range.upperBound - delta // before the change
        places = places.mapValues { place in
            if start >= place.upperBound, end > place.location || start == end { return place }
            return end <= place.location ? NSRange(location: place.location + delta, length: place.length) : NSRange(location: range.upperBound, length: 0)
        }
    }

    var isComposing: Bool { textView.hasMarkedText() }

    func takeEdits() -> LineChange? {
        defer { edits = nil }
        return edits
    }

    public func load(_ text: String) {
        isLoading = true
        storage.setAttributedString(NSAttributedString(string: text, attributes: SyntaxTheme.base))
        isLoading = false
        index.rebuild(length: storage.length, read: read)
        isColored = Array(repeating: false, count: index.count)
        textView.lineNumbers.textLoaded()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.vim?.textWasLoaded()
        colorVisibleLines()
    }

    /// Another document takes the place of this one, with nothing left of the old: no undo, matches or place.
    func replaceDocument(with text: String, undoManager: UndoManager?) {
        stopGliding()
        textView.breakUndoCoalescing()
        for overlay in textView.overlays { overlay.focusLost() }
        showFoundMatch(nil)
        (found, marked, restored, undoHoldsOldSizes) = (nil, nil, nil, false)
        documentUndoManager = undoManager
        load(text)
        edits = nil
        editCount += 1 // for whoever is working on the old text
        for overlay in textView.overlays { overlay.textChanged(byUser: false) }
        heldLine = nil
        contentView.scroll(to: .zero)
        reflectScrolledClipView(contentView)
        if isFindBarVisible {
            findBar?.stop()
            findBar?.refresh()
        }
    }

    /// Swaps in new text by changing only the part that differs, so the caret, scroll position and undo survive.
    func update(to new: String) {
        let old = storage.mutableString.copy() as! NSString, new = new as NSString
        let limit = min(old.length, new.length)
        var prefix = old.commonPrefixLength(with: new, limit: limit)
        var suffix = 0
        while suffix < limit - prefix, old.character(at: old.length - 1 - suffix) == new.character(at: new.length - 1 - suffix) { suffix += 1 }
        // Never cut a surrogate pair or a composed character in half.
        if prefix < old.length { prefix = min(prefix, old.rangeOfComposedCharacterSequence(at: prefix).location) }
        if prefix < new.length { prefix = min(prefix, new.rangeOfComposedCharacterSequence(at: prefix).location) }
        while suffix > 0, UTF16.isTrailSurrogate(old.character(at: old.length - suffix)) { suffix -= 1 }
        let range = NSRange(location: prefix, length: old.length - prefix - suffix)
        let replacement = new.substring(with: NSRange(location: prefix, length: new.length - prefix - suffix))
        guard range.length > 0 || !replacement.isEmpty else { return }
        if isLocked { textView.isEditable = true }
        replace(range, with: replacement)
        if isLocked { textView.isEditable = false }
    }

    /// Ticks or clears a task's box as one undo step, and moves nothing else. False if the box is not there.
    func toggleTask(_ task: RenderedDocument.TaskItem) -> Bool {
        if isLocked { onRefusedEdit(true) }
        guard textView.isEditable, !isComposing, index.count > task.line else { return false }
        let start = index.start(of: task.line), length = index.contentEnd(of: task.line) - start
        let line = [UInt16](unsafeUninitializedCapacity: min(length, task.column + 4)) {
            $1 = min(length, task.column + 4)
            if $1 > 0 { storage.mutableString.getCharacters($0.baseAddress!, range: NSRange(location: start, length: $1)) }
        }
        guard TaskBox.state(in: line, at: task.column) == task.isTicked else { return false }
        let selection = textView.selectedRanges
        isUpdating = true // for the selection too
        defer { isUpdating = false }
        guard replace(NSRange(location: start + task.column + 1, length: 1), with: task.isTicked ? " " : "x") else { return false }
        if textView.selectedRanges != selection { textView.selectedRanges = selection }
        return true
    }

    /// A change from outside this pane, which neither scrolls it nor makes it lead scroll sync.
    @discardableResult private func replace(_ range: NSRange, with replacement: String) -> Bool {
        let wasUpdating = isUpdating
        isUpdating = true
        defer { isUpdating = wasUpdating }
        textView.breakUndoCoalescing()
        guard textView.shouldChangeText(in: range, replacementString: replacement) else { return false }
        storage.replaceCharacters(in: range, with: NSAttributedString(string: replacement, attributes: SyntaxTheme.base))
        textView.didChangeText()
        textView.breakUndoCoalescing()
        return true
    }

    private func useBaseForTyping() {
        textView.typingAttributes = SyntaxTheme.base
        textView.defaultParagraphStyle = SyntaxTheme.base[.paragraphStyle] as? NSParagraphStyle
    }

    /// Takes on the size in `SyntaxTheme.base`, with the same line at the sync point. Not an edit: nothing to undo or save.
    func applyTextSize() {
        let line = heldLine ?? syncLine, scrolls = maxScroll > 0
        for overlay in textView.overlays { overlay.layoutWillChange() }
        storage.setAttributes(SyntaxTheme.base, range: NSRange(location: 0, length: storage.length))
        useBaseForTyping()
        textView.lineNumbers.fit()
        undoHoldsOldSizes = true
        if scrolls { scroll(toSyncLine: line) }
        placeOverlays()
        DispatchQueue.main.async { [weak self] in self?.finishCheckingFonts() }
    }

    /// Takes on the setting, with the same line at the sync point.
    func applyListIndent() {
        guard container.lineUpListItems != Preference.listIndent.isOn else { return }
        let line = heldLine ?? syncLine, scrolls = maxScroll > 0
        container.lineUpListItems.toggle()
        for overlay in textView.overlays { overlay.layoutWillChange() }
        layoutManager.invalidateLayout(forCharacterRange: NSRange(location: 0, length: storage.length), actualCharacterRange: nil)
        if scrolls { scroll(toSyncLine: line) }
        placeOverlays()
    }

    /// Takes on the setting, with the same line at the top.
    func applyLineNumbers() {
        guard textView.lineNumbers.isShown != Preference.lineNumbers.isOn else { return }
        keepTopLine { textView.lineNumbers.show(Preference.lineNumbers.isOn) }
        // Holding on to the line keeps it from drifting as TextKit refines its estimates.
        if maxScroll > 0 { heldLine = syncLine }
    }

    /// The number of lines has got another digit. The caret may be about to scroll into view, so nothing is held.
    func widenGutter() { keepTopLine { textView.lineNumbers.fit() } }

    private func keepTopLine(during change: () -> Void) {
        let top = contentView.bounds.minY, line = line(atY: top)
        for overlay in textView.overlays { overlay.layoutWillChange() }
        change()
        // Looking at the text around the line can move it once more, because everything above has only an estimated height.
        for _ in 0..<5 where top > 0 {
            scroll(line: line, toOffset: 0)
            _ = visibleLines()
            _ = self.line(atY: contentView.bounds.minY)
            if abs(y(ofLine: line) - contentView.bounds.minY) <= 1 { break }
        }
        placeOverlays()
    }

    /// Undo puts text back with the font it had, which may be of another size by now.
    private var undoHoldsOldSizes = false
    private var restored: NSRange?

    private func noteRestored(_ range: NSRange, delta: Int) {
        guard let old = restored else { return restored = range }
        // One undo can change several places. Too much does no harm.
        let start = min(old.location, range.location), end = min(max(old.upperBound + max(delta, 0), range.upperBound), storage.length)
        restored = NSRange(location: start, length: end - start)
    }

    private var read: LineIndex.Reader {
        let string = storage.mutableString
        return { string.getCharacters($2, range: NSRange(location: $0, length: $1)) }
    }

    public func undoManager(for view: NSTextView) -> UndoManager? { documentUndoManager }

    /// Memory always holds LF. `SourceTextView.readSelection` handles paste; this catches any other way in.
    public func textView(_ view: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
        guard let replacementString, replacementString.utf8.contains(13) else { return true }
        view.insertText(TextFile.normalizingLineEndings(replacementString), replacementRange: range)
        return false
    }

    public func textDidChange(_ notification: Notification) {
        editCount += 1
        if let range = restored {
            restored = nil
            storage.setAttributes(SyntaxTheme.base, range: range)
        }
        colorVisibleLines()
        for overlay in textView.overlays { overlay.textChanged(byUser: !isUpdating) }
        if isFindBarVisible {
            if documentUndoManager?.isUndoing != true, documentUndoManager?.isRedoing != true { findBar?.textWasEdited() }
            findBar?.refresh(after: .milliseconds(150))
        }
        onEdit(!isUpdating)
    }

    /// Covers typing, clicking and Find. `scrollRangeToVisible` would be no use as a signal, because TextKit also
    /// calls it while refining layout.
    public func textViewDidChangeSelection(_ notification: Notification) {
        let byUser = !isLoading && !isUpdating
        for overlay in textView.overlays { overlay.selectionChanged(byUser: byUser) }
        if isFindBarVisible { noteFoundMatch() }
        if isFindBarVisible { findBar?.refresh(after: found?.version == version ? .zero : .milliseconds(150)) }
        if byUser { userWillScroll() }
        onSelectionChange()
    }

    /// Only bookkeeping happens here. Changing attributes at this point would widen the edited range and
    /// make `NSTextView` move the caret.
    public func textStorage(_ storage: NSTextStorage, willProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int) {
        guard mask.contains(.editedCharacters), !isInBatch else { return }
        version += 1
        guard !isLoading else { return }
        if undoHoldsOldSizes, let undo = documentUndoManager, undo.isUndoing || undo.isRedoing { noteRestored(range, delta: delta) }
        noteEdit(range, delta: delta)
    }

    private func noteEdit(_ range: NSRange, delta: Int) {
        if !places.isEmpty { movePlaces(past: range, delta: delta) }
        let change = index.edit(location: range.location, newLength: range.length, delta: delta, read: read)
        if change.replaced.count != change.insertedCount {
            isColored.replaceSubrange(change.replaced, with: repeatElement(false, count: change.insertedCount))
        }
        for line in change.dirty { isColored[line] = false }
        let edit = LineChange(old: change.replaced, newCount: change.insertedCount)
        edits = edits?.followed(by: edit) ?? edit
        textView.vim?.textWasEdited(range, delta: delta, byUser: !isUpdating)
    }

    private var isInBatch = false

    /// Starts several changes that are one to the text view and its layout, while the line index follows each of them.
    /// Nothing may look at the layout before the end.
    func beginBatch() {
        isInBatch = true
        storage.beginEditing()
    }
    func replaceInBatch(_ range: NSRange, with text: String) {
        storage.replaceCharacters(in: range, with: NSAttributedString(string: text, attributes: SyntaxTheme.base))
        version += 1
        let length = text.utf16.count
        noteEdit(NSRange(location: range.location, length: length), delta: length - range.length)
    }
    func endBatch() {
        storage.endEditing()
        isInBatch = false
    }

    /// Undo in Vim's sense, see VimUndo.swift.
    var undoSteps: UndoSteps?

    /// Lets AppKit check the fonts of all the text, for characters that need another one. It does that lazily, and
    /// until it has reached the end of the text once, every key makes it check the next 64 K characters again.
    /// The first call takes a few milliseconds per MB, later ones nothing.
    func finishCheckingFonts() {
        guard storage.length <= 2_000_000 else { return } // too long a stall
        storage.ensureAttributesAreFixed(in: NSRange(location: 0, length: storage.length))
    }

    // MARK: Find, see SourceFind.swift

    /// Goes up with every change, unlike `editCount` also while an input method composes.
    private(set) var version = 0
    /// The matches in that version of the text.
    var found: (rules: FindRules, version: Int, matches: [NSRange])?
    /// How a selection looks when it is not a match.
    private(set) var usualSelection: [NSAttributedString.Key: Any] = [:]
    /// Where matches are marked.
    var marked: (rules: FindRules, version: Int, range: NSRange)?

    // MARK: Highlighting

    /// In the Preview layout. The lines get their colours when the pane is next drawn.
    private var isPaneHidden = false

    private func colorVisibleLines() {
        guard !isColoring, !isLoading, !isPaneHidden else { return }
        isColoring = true
        defer { isColoring = false }
        let visible = visibleLines()
        var line = visible.lowerBound
        while line < visible.upperBound {
            guard !isColored[line] else { line += 1; continue }
            var end = line + 1
            while end < visible.upperBound, !isColored[end] { end += 1 }
            color(line..<end)
            line = end
        }
    }

    private func color(_ lines: Range<Int>) {
        index.tokens(in: lines, read: read, into: &tokens)
        let start = index.start(of: lines.lowerBound)
        layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: start, length: index.start(of: lines.upperBound) - start))
        for token in tokens {
            guard let color = SyntaxTheme.colors[token.kind] else { continue }
            layoutManager.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: NSRange(location: token.location, length: token.length))
        }
        for line in lines { isColored[line] = true }
        darkenFoundMatch(in: NSRange(location: start, length: index.start(of: lines.upperBound) - start))
    }

    func visibleLines() -> Range<Int> {
        let origin = textView.textContainerOrigin
        let glyphs = layoutManager.glyphRange(forBoundingRect: textView.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        return index.line(at: characters.location)..<index.line(at: max(characters.location, characters.upperBound - 1)) + 1
    }

    /// The match that Find is at stands out, with black text as in the preview. Nil for none.
    func showFoundMatch(_ match: NSRange?) {
        guard match != layoutManager.foundMatch else { return }
        let old = layoutManager.foundMatch
        layoutManager.foundMatch = match
        for range in [old, match].compactMap({ $0 }) where range.upperBound <= storage.length {
            color(index.line(at: range.location)..<index.line(at: range.upperBound) + 1)
            layoutManager.invalidateDisplay(forCharacterRange: range)
        }
    }

    private func darkenFoundMatch(in range: NSRange) {
        guard let match = layoutManager.foundMatch?.intersection(range), match.length > 0 else { return }
        layoutManager.addTemporaryAttribute(.foregroundColor, value: NSColor.black, forCharacterRange: match)
    }

    /// The colour shown at a character, for tests.
    func color(at location: Int) -> NSColor? {
        layoutManager.temporaryAttribute(.foregroundColor, atCharacterIndex: location, effectiveRange: nil) as? NSColor
    }

    // AppKit would put back the old offsets when it reopens the windows, whatever is in the file by now. See
    // ResumePosition.swift.
    public override func encodeRestorableState(with coder: NSCoder) {}
    public override func restoreState(with coder: NSCoder) {}

    // MARK: Scrolling by source line

    @objc private func didScroll() {
        colorVisibleLines()
        for overlay in textView.overlays { overlay.scrolled() }
        onScroll()
    }

    /// The line this pane was last told to show, held until the user scrolls here.
    private(set) var heldLine: Double?

    @objc private func userWillScroll() {
        heldLine = nil
        stopGliding()
        onUserInput()
    }

    /// TextKit refines its height estimates in the background, which would let a synced position drift.
    @objc private func heightChanged() {
        placeOverlays()
        guard heldLine != nil, glideLink == nil else { return }
        DispatchQueue.main.async { [weak self] in // not during layout, which is when this arrives
            guard let self, let heldLine, glideLink == nil else { return }
            scroll(toSyncLine: heldLine)
        }
    }

    /// The text keeps its height when only the pane gets shorter.
    public override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        placeOverlays()
    }

    /// A view below the text, which gets that much less room.
    var bottomBar: NSView? {
        didSet {
            guard bottomBar !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let bottomBar { addSubview(bottomBar) }
            tile()
        }
    }
    public override func tile() {
        super.tile()
        guard let bottomBar else { return }
        let height = min(bottomBar.frame.height, bounds.height), end = bounds.height - height
        bottomBar.frame = NSRect(x: 0, y: isFlipped ? end : 0, width: bounds.width, height: height)
        for view in [contentView, verticalScroller].compactMap({ $0 }) where view.frame.maxY > end {
            view.setFrameSize(NSSize(width: view.frame.width, height: max(0, end - view.frame.minY)))
        }
    }

    private func placeOverlays() {
        guard textView.overlays.contains(where: { $0.followsLayout }) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            for overlay in textView.overlays { overlay.layoutChanged() }
        }
    }

    public override func scrollWheel(with event: NSEvent) {
        userWillScroll()
        if event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 { for overlay in textView.overlays { overlay.userWillAct() } }
        super.scrollWheel(with: event)
    }

    private var maxScroll: CGFloat { max(0, textView.frame.height - contentView.bounds.height) }

    /// The source line at the sync point.
    ///
    /// The sync point slides from the top of the viewport to the bottom as the document scrolls from start to
    /// end. Both panes use the same rule, so they reach their ends together without special cases.
    var syncLine: Double {
        guard maxScroll > 0 else { return 0 }
        let scroll = min(max(contentView.bounds.minY, 0), maxScroll)
        return line(atY: scroll * textView.frame.height / maxScroll)
    }

    /// The line the user is looking at. Text that fits the pane never scrolls, so there the caret has to tell.
    var readingLine: Double { heldLine ?? (maxScroll > 0 ? syncLine : Double(index.line(at: textView.selectedRange().location))) }

    private var glide: Glide?
    private var glideLink: CADisplayLink?
    /// Tests replace this, because their windows cover each other.
    lazy var isWindowVisible: () -> Bool = { [weak self] in self?.window?.occlusionState.contains(.visible) == true }

    /// Follows the other pane smoothly. A pane or window that cannot be seen gets no frames, so there it moves at once.
    func glide(toSyncLine line: Double) {
        guard isWindowVisible(), !isHiddenOrHasHiddenAncestor else { return scroll(toSyncLine: line) }
        heldLine = line
        guard glideLink == nil else { return }
        glide = Glide(from: contentView.bounds.minY)
        glideLink = displayLink(target: self, selector: #selector(glideOn))
        glideLink?.add(to: .main, forMode: .common)
    }

    @objc private func glideOn(_ link: CADisplayLink) {
        guard let line = heldLine, maxScroll > 0, var next = glide else { return stopGliding() }
        let seconds = min(max(link.targetTimestamp - link.timestamp, 0), 0.05)
        guard next.step(to: target(ofSyncLine: line), seconds: seconds, limit: contentView.bounds.height) else { return scroll(toSyncLine: line) }
        glide = next
        let scale = window?.backingScaleFactor ?? 1
        contentView.scroll(to: NSPoint(x: contentView.bounds.minX, y: (next.position * scale).rounded() / scale))
        reflectScrolledClipView(contentView)
    }

    public override func viewDidHide() {
        super.viewDidHide()
        isPaneHidden = true
        if glideLink != nil, let heldLine { scroll(toSyncLine: heldLine) }
    }

    public override func viewDidUnhide() {
        super.viewDidUnhide()
        isPaneHidden = false
        textView.needsDisplay = true
    }

    var isGliding: Bool { glideLink != nil }

    /// The link holds on to this view, so this has to be called before the window closes.
    func stopGliding() {
        glideLink?.invalidate()
        glideLink = nil
        glide = nil
    }

    /// How far to scroll for a line. An estimate as long as TextKit has not looked at the text there.
    private func target(ofSyncLine line: Double) -> Double {
        let y = self.y(ofLine: line)
        return min(max(y * maxScroll / textView.frame.height, 0), maxScroll)
    }

    func scroll(toSyncLine line: Double) {
        stopGliding()
        heldLine = line
        // Heights far from the viewport are estimates until something looks there, and scrolling makes TextKit
        // look. Correct the position until it stops moving; one extra pass is usually enough.
        for _ in 0..<5 {
            guard maxScroll > 0 else { return }
            let target = target(ofSyncLine: line).rounded()
            if abs(contentView.bounds.minY - target) <= 1 { break }
            contentView.scroll(to: NSPoint(x: contentView.bounds.minX, y: target))
        }
        reflectScrolledClipView(contentView)
    }

    /// Shows a line this far below the top of the pane.
    func scroll(line: Double, toOffset offset: CGFloat) {
        stopGliding()
        heldLine = nil
        for _ in 0..<5 { // as above
            let target = min(max(y(ofLine: line) - offset, 0), maxScroll).rounded()
            if abs(contentView.bounds.minY - target) <= 1 { break }
            contentView.scroll(to: NSPoint(x: contentView.bounds.minX, y: target))
        }
        reflectScrolledClipView(contentView)
    }

    func offset(ofLine line: Int) -> CGFloat { y(ofLine: Double(line)) - contentView.bounds.minY }

    /// Scrolls only if the caret is out of view.
    func revealCaret() {
        guard storage.length > 0 else { return }
        let location = textView.selectedRange().location // at the very end, the last letter tells
        let row = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: min(location, storage.length - 1)), effectiveRange: nil)
        let top = row.minY + textView.textContainerOrigin.y, view = textView.visibleRect
        guard top < view.minY || top + row.height > view.maxY else { return }
        scroll(toSyncLine: Double(index.line(at: location)))
        textView.scrollRangeToVisible(textView.selectedRange()) // a long line, or one at the edge
    }

    /// After a jump to its line, of which a long one can have the caret far below, and the last one shows only its upper
    /// edge. Holds the place it ends up at, not the line's start, which would scroll back there.
    func showCaretAfterJump() {
        let held = heldLine, top = contentView.bounds.minY
        heldLine = nil
        textView.scrollRangeToVisible(textView.selectedRange())
        heldLine = contentView.bounds.minY == top ? held : syncLine
    }

    /// The caret's line, unless the user has scrolled it out of view.
    var visibleCaretLine: Int? {
        let line = index.line(at: textView.selectedRange().location)
        return visibleLines().contains(line) ? line : nil
    }

    public var lineCount: Int { index.count }

    func line(atY y: CGFloat) -> Double {
        if y <= textView.textContainerOrigin.y { return 0 }
        if y >= textView.frame.height - textView.textContainerInset.height { return Double(index.count) }
        let point = NSPoint(x: 1, y: y - textView.textContainerOrigin.y)
        let glyph = layoutManager.glyphIndex(for: point, in: container)
        let line = index.line(at: layoutManager.characterIndexForGlyph(at: glyph))
        let frame = self.frame(ofLine: line)
        return Double(line) + Double(min(max((point.y - frame.minY) / max(frame.height, 1), 0), 1))
    }

    func y(ofLine line: Double) -> CGFloat {
        if line <= 0 { return 0 }
        if line >= Double(index.count) { return textView.frame.height }
        let frame = self.frame(ofLine: Int(line))
        return frame.minY + frame.height * CGFloat(line - line.rounded(.down)) + textView.textContainerOrigin.y
    }

    /// Whether a line can belong to a table: it has a `|`.
    func hasBar(_ line: Int) -> Bool {
        let start = index.start(of: line), length = index.contentEnd(of: line) - start
        return length > 0 && length < 5_000 && storage.mutableString.range(of: "|", options: .literal, range: NSRange(location: start, length: length)).length > 0
    }

    /// Where a line's text is in the text view, without the empty part at its right.
    func textRect(ofLine line: Int) -> NSRect {
        let start = index.start(of: line), length = index.contentEnd(of: line) - start
        guard length > 0 else { return .null }
        let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: start, length: length), actualCharacterRange: nil)
        return layoutManager.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
    }

    /// A source line's rectangle in container coordinates, covering all of its wrapped rows.
    private func frame(ofLine line: Int) -> NSRect {
        let start = index.start(of: line), length = index.start(of: line + 1) - start
        guard length > 0 else { return layoutManager.extraLineFragmentRect }
        let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: start, length: length), actualCharacterRange: nil)
        guard glyphs.length > 0 else { return .zero }
        let first = layoutManager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        return first.union(layoutManager.lineFragmentRect(forGlyphAt: glyphs.upperBound - 1, effectiveRange: nil))
    }
}

public final class SourceTextView: NSTextView {
    /// Where the typing help keeps its settings. Tests replace it, because their processes run side by side.
    static var defaults = UserDefaults.standard
    public override func encodeRestorableState(with coder: NSCoder) {} // see EditorView
    public override func restoreState(with coder: NSCoder) {}
    fileprivate var onUserInput: () -> Void = {}
    /// Whether Escape closed something outside the source.
    var onEscape: () -> Bool = { false }
    fileprivate var beforeDrawing: () -> Void = {}

    /// What floats over the text. They hear of events in this order, so the table bar already knows whether a menu is
    /// open. Keys and commands are offered in the opposite order, to the one in front first.
    private(set) lazy var overlays: [SourceOverlay] = [lineNumbers, formatBarOverlay, insertMenuOverlay, tableBarOverlay, tableButtonsOverlay]
    /// In front of the others, and there only while the document is locked.
    var lockOverlay: LockOverlay? {
        didSet {
            overlays.removeAll { $0 === oldValue }
            if let lockOverlay { overlays.append(lockOverlay) }
        }
    }
    /// Vim's modes and commands. Nil unless the user has turned them on, and then the overlay behind all the others.
    private(set) var vim: VimPane?

    /// Takes on the setting.
    func applyVimKeys() {
        guard Preference.vimKeys.isOn != (vim != nil) else { return }
        if let vim {
            vim.stop()
            overlays.removeAll { $0 === vim }
            self.vim = nil
        } else {
            let pane = VimPane(over: self)
            vim = pane
            overlays.insert(pane, at: 0)
            pane.start()
        }
    }

    public override func shouldChangeText(inRanges ranges: [NSValue], replacementStrings: [String]?) -> Bool {
        vim?.textWillChange()
        return super.shouldChangeText(inRanges: ranges, replacementStrings: replacementStrings)
    }

    public override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        vim?.target(for: action) ?? super.supplementalTarget(forAction: action, sender: sender)
    }
    // These have names because they make room for each other, and because commands use them.
    private(set) lazy var lineNumbers = LineNumbers(over: self)
    private(set) lazy var formatBarOverlay = FormatBarOverlay(over: self)
    private(set) lazy var insertMenuOverlay = InsertMenuOverlay(over: self)
    private(set) lazy var tableBarOverlay = TableBarOverlay(over: self)
    private(set) lazy var tableButtonsOverlay = TableButtonsOverlay(over: self)

    public override func setFrameSize(_ size: NSSize) {
        if size.width != frame.width { for overlay in overlays { overlay.layoutWillChange() } }
        super.setFrameSize(size)
    }

    /// The empty strip around the text.
    static let margin = 16.0

    /// The inset is the same on both sides, so half of the room for line numbers is moved over from the right.
    public override var textContainerOrigin: NSPoint {
        var origin = super.textContainerOrigin
        origin.x += lineNumbers.width / 2
        return origin
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard lineNumbers.isShown, let context = NSGraphicsContext.current?.cgContext else { return super.draw(dirtyRect) }
        context.saveGState() // it leaves everything outside of the text clipped
        super.draw(dirtyRect)
        context.restoreGState()
        lineNumbers.draw(in: dirtyRect, context)
    }

    /// TextKit calls this for the rows that change or move. Their numbers go with them.
    public override func setNeedsDisplay(_ rect: NSRect, avoidAdditionalLayout flag: Bool) {
        super.setNeedsDisplay(lineNumbers.isShown ? rect.union(NSRect(x: 0, y: rect.minY, width: 1, height: rect.height)) : rect, avoidAdditionalLayout: flag)
    }

    public override func viewWillDraw() {
        beforeDrawing()
        super.viewWillDraw()
    }

    public override func keyDown(with event: NSEvent) {
        onUserInput()
        for overlay in overlays { overlay.userWillAct() }
        for overlay in overlays.reversed() where overlay.handles(key: event) { return }
        super.keyDown(with: event)
    }
    public override func mouseDown(with event: NSEvent) {
        onUserInput()
        for overlay in overlays { overlay.pointerPressed() }
        super.mouseDown(with: event) // returns when the button is released
        for overlay in overlays { overlay.pointerReleased() }
    }

    public override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        for overlay in overlays { overlay.contextMenuWillOpen() }
        super.willOpenMenu(menu, with: event)
    }
    public override func resignFirstResponder() -> Bool {
        for overlay in overlays { overlay.focusLost() }
        return super.resignFirstResponder()
    }
    public override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        for overlay in overlays { overlay.focusGained() }
        return true
    }

    public override func doCommand(by selector: Selector) {
        for overlay in overlays.reversed() where overlay.handles(selector) { return }
        if selector == #selector(cancelOperation(_:)) {
            if onEscape() { return }
            for overlay in overlays.reversed() where overlay.handlesEscape() { return }
        }
        super.doCommand(by: selector)
    }

    /// `NSTextView` leaves its subviews out, so VoiceOver would not find them.
    public override func accessibilityChildren() -> [Any]? {
        let shown = overlays.flatMap(\.shown)
        return shown.isEmpty ? super.accessibilityChildren() : (super.accessibilityChildren() ?? []) + shown
    }

    /// `NSTextView` sets its own pointer even over a subview.
    public override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if overlays.contains(where: { $0.shown.contains { $0.frame.contains(point) } }) { return NSCursor.arrow.set() }
        super.mouseMoved(with: event)
        for overlay in overlays { overlay.pointerMoved(to: point) }
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        for overlay in overlays { overlay.pointerLeft() }
    }
    public override func performFindPanelAction(_ sender: Any?) { (enclosingScrollView as? EditorView)?.performFind(sender) }
    public override func performTextFinderAction(_ sender: Any?) { performFindPanelAction(sender) }

    /// Cleans up line endings before AppKit starts the paste, so that rectangular selections and undo work as usual.
    public override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard let text = pasteboard.string(forType: type), text.utf8.contains(13) else {
            return super.readSelection(from: pasteboard, type: type)
        }
        let clean = NSPasteboard.withUniqueName()
        defer { clean.releaseGlobally() }
        clean.setString(TextFile.normalizingLineEndings(text), forType: type)
        return super.readSelection(from: clean, type: type)
    }

    public override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        for overlay in overlays { overlay.compositionChanged() }
    }

    /// Committing a composition may leave the text unchanged, so AppKit sends no change notification.
    public override func unmarkText() {
        let wasComposing = hasMarkedText()
        super.unmarkText()
        if wasComposing { didChangeText() }
    }
}

private extension NSString {
    func commonPrefixLength(with other: NSString, limit: Int) -> Int {
        var i = 0
        while i < limit, character(at: i) == other.character(at: i) { i += 1 }
        return i
    }
}
