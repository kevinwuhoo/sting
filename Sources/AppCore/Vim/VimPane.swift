import AppKit
import JavaScriptCore

enum VimMode: String {
    case normal = "Normal", insert = "Insert", replace = "Replace", visual = "Visual", visualLine = "Visual line", visualBlock = "Visual block"

    /// By the engine's names.
    init(_ mode: String, _ part: String) {
        switch (mode, part) {
        case ("insert", _): self = .insert
        case ("replace", _): self = .replace
        case ("visual", "linewise"): self = .visualLine
        case ("visual", "blockwise"): self = .visualBlock
        case ("visual", _): self = .visual
        default: self = .normal
        }
    }
    var isVisual: Bool { self == .visual || self == .visualLine || self == .visualBlock }
}

/// Vim's modes and commands in one source pane. Exists only while the setting is on.
///
/// In insert mode the text view types by itself, with its typing help and input methods, and nothing here calls the engine.
/// What was typed is noted and told to the engine before the next key that it has to know about. All other keys go to the
/// engine. What it changes is collected while it runs, and put into the text view once it returns.
final class VimPane: SourceOverlay {
    private static var lastID = 0
    let id: Int = { lastID += 1; return lastID }()
    /// Whether the engine knows this pane. It hears of it with the first key.
    private(set) var isOpen = false
    var engine: VimEngine { ownEngine ?? .shared }
    /// For tests.
    var ownEngine: VimEngine?

    private(set) var mode = VimMode.normal
    /// Bits 1 and 2 of the adapter's answer: insert mode has more for the engine to do.
    private var needsEngine = false

    var bar: VimBar?
    let caret = VimCaret()

    override init(over textView: SourceTextView) { super.init(over: textView) }

    func start() {
        let bar = VimBar(pane: self)
        self.bar = bar
        editor?.bottomBar = bar
        bar.update()
        updateCaret()
    }

    func stop() {
        if isOpen, VimEngine.made != nil || ownEngine != nil { _ = engine.call("close", for: self) }
        isOpen = false
        timers.values.forEach { $0.invalidate() }
        timers = [:]
        if let bar, bar.hasKeyboard { textView.window?.makeFirstResponder(textView) }
        editor?.bottomBar = nil
        bar = nil
        caret.removeFromSuperview()
        if let usualCaretColor { textView.insertionPointColor = usualCaretColor }
        marksMatches = false
        markMatches()
    }

    /// Another text took the place of the whole document.
    func textWasLoaded() {
        guard isOpen else { return }
        _ = engine.call("close", for: self)
        isOpen = false
        (notes, note, mode, needsEngine, marksMatches, cursor) = ([], nil, .normal, false, false, nil)
        line = .none
        (message, status, pendingKeys) = ("", "", "")
        applyToBar()
        updateCaret()
    }

    // MARK: Keys

    override func handles(key event: NSEvent) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        finishNote()
        guard !event.modifierFlags.contains(.command) else { return false }
        if editor?.documentUndoManager?.groupingLevel == 0 { markedGroup = nil }
        let first = event.characters?.unicodeScalars.first?.value
        if mode == .insert, !needsEngine, !event.modifierFlags.contains(.control), first != 0x1b, first != UInt32(NSInsertFunctionKey), first != UInt32(NSHelpFunctionKey) { return false }
        guard let name = VimKey.name(of: event) else { return mode != .insert }
        // The engine would take half of an emoji as the character for `r` or `f`.
        if !mode.typesText, name.first != "<", name.utf16.count > 1 { return true }
        if name == "<Esc>", closesWhatIsInFront() { return true }
        return press(name)
    }

    /// Escape first closes a menu or an enlarged diagram. The bars that come up by themselves go too, but nobody asked for
    /// them, so Vim gets the key as well.
    private func closesWhatIsInFront() -> Bool {
        let escape = #selector(NSResponder.cancelOperation(_:))
        if textView.insertMenuOverlay.handles(escape) || textView.onEscape() { return true }
        if !textView.formatBarOverlay.handles(escape) { _ = textView.tableBarOverlay.handlesEscape() }
        return false
    }

    /// False if the text view has to do what the key says.
    @discardableResult func press(_ name: String) -> Bool {
        if !mode.typesText { startChange() }
        message = ""
        let (start, end) = selection
        let done = run("key", [name, start, end])
        guard let answer = done?.toInt32() else { return true }
        needsEngine = answer & 6 != 0
        return answer & 1 != 0 || !mode.typesText
    }

    /// Calls the engine and puts what it did into the text view. Nil if the command failed, and then nothing has changed.
    @discardableResult func run(_ function: String, _ arguments: [Any] = [], limit: Double = VimEngine.limit) -> JSValue? {
        guard !engine.isRunning else { return nil }
        if !isOpen {
            isOpen = true
            _ = engine.call("open", for: self)
        }
        tellNotes()
        let start = cursor ?? textView.selectedRange().location, outcome = engine.call(function, for: self, arguments, limit: limit)
        if case .done(let answer) = outcome {
            if wasRefused {
                message = "This document can’t be changed."
                editor?.refuseEdit() // the notice has the button that unlocks it
            }
            wasRefused = false
            apply()
            return answer
        }
        wasRefused = false
        if function == "promptPaused" { // the user goes on typing, and Return searches with more time
            (newSelection, newMode, shownOffset) = (nil, nil, nil)
            return nil
        }
        isApplying = true
        takeBack()
        isApplying = false
        (newSelection, newMode, shownOffset, wish, line) = (nil, nil, nil, nil, .none)
        _ = engine.call("recover", for: self, [min(start, length)])
        if case .failed(let reason) = outcome {
            message = reason.hasPrefix("RangeError") ? "Too much for one command. Nothing was changed." : "\(message.isEmpty ? reason : message) Nothing was changed."
        } else {
            message = "Stopped, because it took too long. Nothing was changed."
        }
        needsEngine = false
        apply()
        return nil
    }

    // MARK: What a call leaves to be done

    /// What the line below the text is for.
    enum Line: Equatable { case none, prompt(_ prefix: String, _ text: String), question(String) }
    var line = Line.none
    var message = "", status = "", pendingKeys = ""
    enum Wish { case save, close, saveAndClose }
    /// As the menu does it. That presses the window's button, which would end a test's process, so tests replace this.
    static var close: (NSWindow) -> Void = { $0.performClose(nil) }
    var wish: Wish?
    /// Where the block is. Nil when the selection says it.
    var cursor: Int?
    private var newSelection: [(Int, Int)]?
    private var newMode: VimMode?
    private var shownOffset: Int?

    func willSelect(_ ranges: [(Int, Int)]) { newSelection = ranges }
    func willEnter(_ mode: VimMode) { newMode = mode }
    func willShow(_ offset: Int) { shownOffset = offset }
    func closeLine() { line = .none }
    func setPrompt(_ text: String) { if case .prompt(let prefix, _) = line { line = .prompt(prefix, text) } }

    static func pairs(_ text: String) -> [(Int, Int)] {
        text.split(separator: " ").compactMap { pair in
            let parts = pair.split(separator: ",").compactMap { Int($0) }
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }
    }

    private var isApplying = false

    func apply() {
        isApplying = true // or the text view's own moves of the caret would look like the user's
        commit()
        applySelection()
        isApplying = false
        scrollToShown()
        if let new = newMode, new != mode {
            mode = new
            if !mode.typesText { textView.breakUndoCoalescing() }
            announce()
        }
        newMode = nil
        applyToBar()
        updateCaret()
        guard let wish else { return }
        self.wish = nil
        DispatchQueue.main.async { [weak textView] in (textView?.window?.windowController?.document as? NSDocument)?.grant(wish) }
    }

    /// What the engine has as the selection: where each starts and where its moving end is. Nil once the user or the app
    /// has selected something else.
    private(set) var given: [(Int, Int)]?

    private func applySelection() {
        guard let new = newSelection else { return }
        newSelection = nil
        let ranges = new.map { NSRange(location: clamp(min($0, $1)), length: abs(clamp($0) - clamp($1))) }
        let filled = ranges.filter { $0.length > 0 }, shown = filled.isEmpty ? Array(ranges.prefix(1)) : filled
        if !shown.isEmpty, textView.selectedRanges.map(\.rangeValue) != shown { textView.selectedRanges = shown.map { NSValue(range: $0) } }
        given = new
    }

    /// Minus one when it is still what the engine left.
    private var selection: (Int, Int) {
        if given != nil { return (-1, -1) }
        let range = textView.selectedRange()
        return (range.location, range.upperBound)
    }

    func scrollToShown() {
        guard let offset = shownOffset else { return }
        shownOffset = nil
        reveal(offset)
    }

    func applyToBar() { bar?.update() }

    private func announce() {
        guard textView.window?.isKeyWindow == true else { return }
        NSAccessibility.post(element: textView, notification: .announcementRequested, userInfo: [.announcement: "\(mode.rawValue) mode"])
    }

    // MARK: Changes, see VimText.swift

    /// What the running command has changed so far.
    var edits: [VimEdit] = []
    var isInBatch = false
    /// The changes of an undo that the engine asked for.
    var undone: [String]?
    /// The command wanted to change a text that may not be changed.
    var wasRefused = false

    // MARK: One change of Vim's, from the command that starts it back to normal mode

    private var change = 0
    /// How many of the undo manager's groups belong to it.
    private var groups = 0
    /// Which change the open group belongs to. Zero for none of Vim's.
    private var markedGroup: Int?

    private func startChange() { (change, groups) = (change + 1, 0) }

    /// Before something is registered with the undo manager: separates it from what came before in the same event.
    func textWillChange() {
        guard let undo = editor?.documentUndoManager else { return }
        if undo.groupingLevel == 0, !textView.hasMarkedText() { finishNote() } // a new event, such as a command from the menu
        guard undo.groupingLevel == 1, let markedGroup, markedGroup != change, !undo.isUndoing, !undo.isRedoing else { return }
        undo.endUndoGrouping()
        undo.beginUndoGrouping()
        self.markedGroup = nil
    }

    /// After that.
    func markGroup() {
        guard let undo = editor?.documentUndoManager, undo.groupingLevel > 0, markedGroup != change, !undo.isUndoing, !undo.isRedoing else { return }
        markedGroup = change
        editor?.markUndoGroup(continues: groups > 0)
        groups += 1
    }

    /// By Command-Z while typing, which takes back only the last of them.
    func groupWasUndone() { groups = max(0, groups - 1) }

    /// Before a step back: what comes next is a change of its own.
    func forgetChange() { (groups, markedGroup) = (0, nil) }

    /// Edit > Undo and Redo do what `u` and Control-R do. While typing they go by smaller steps, as they do without Vim.
    private lazy var menuTarget = VimMenuTarget(pane: self)
    func target(for action: Selector) -> Any? { menuTarget.responds(to: action) && VimMenuTarget.actions.contains(action) ? menuTarget : nil }

    func stepBackFromMenu(isRedo: Bool) {
        finishNote()
        guard let undo = editor?.documentUndoManager, textView.isEditable else { return }
        if mode.typesText {
            textView.breakUndoCoalescing()
            if isRedo { undo.redo() } else { undo.undo() }
        } else {
            run("undo", [isRedo])
        }
    }

    // MARK: What the text view did by itself

    private enum Note {
        case typed(from: Int, to: Int, text: String, caret: Int)
        case deleted(from: Int, to: Int, caret: Int)
        case moved(Int)
        case changed(from: Int, to: Int, length: Int)
        case alsoTyped(String, caret: Int)
    }
    private var notes: [Note] = []
    /// The change being made, until the next key shows where it left the caret.
    private var note: (from: Int, to: Int, length: Int, start: Int, end: Int)?

    /// Every change of the text comes here, while it is made.
    func textWasEdited(_ range: NSRange, delta: Int, byUser: Bool) {
        guard !isInBatch else { return }
        let from = range.location, to = range.upperBound - delta, length = range.length
        if undone != nil {
            undone!.append("\(from),\(to - from),\(length)")
            return
        }
        given = nil
        cursor = nil
        let undo = editor?.documentUndoManager, isStep = undo?.isUndoing == true || undo?.isRedoing == true
        if !isStep { mode.typesText && byUser ? markGroup() : noteOtherGroup() }
        guard isOpen else { return }
        if mode.typesText, !isStep, byUser {
            if let old = note, from >= old.from, to <= old.from + old.length { // an input method, or a second change of the same key
                note!.length += delta
                return
            }
            finishNote()
            let selected = textView.selectedRange()
            if from <= selected.location, selected.upperBound <= to { return note = (from, to, length, selected.location, selected.upperBound) }
        }
        finishNote()
        notes.append(.changed(from: from, to: to, length: length))
    }

    private func noteOtherGroup() { if editor?.documentUndoManager?.groupingLevel ?? 0 > 0 { markedGroup = 0 } }

    func finishNote() {
        guard let (from, to, length, start, end) = note else { return }
        note = nil
        let caret = textView.selectedRange().location, isInside = caret >= from && caret <= from + length
        func text(_ from: Int, _ to: Int) -> String { self.text(from: from, to: to) }
        if length == 0, start == end {
            notes.append(.deleted(from: from, to: to, caret: start))
        } else if length > 0, from == start, to == end {
            let new = text(from, from + length), caret = isInside ? caret : from + length
            // A run of letters stays one note, however long.
            if from == to, caret == from + length, case .typed(let first, let last, let old, let oldCaret)? = notes.last, oldCaret == from, first + old.utf16.count == from {
                notes.removeLast()
                notes.append(.typed(from: first, to: last, text: old + new, caret: caret))
            } else {
                notes.append(.typed(from: from, to: to, text: new, caret: caret))
            }
        } else {
            // More than the place at the caret: a list that got new numbers, say. Only what is at the caret can be repeated.
            notes.append(.changed(from: from, to: to, length: length))
            if isInside, caret > start { notes.append(.alsoTyped(text(start, caret), caret: caret)) }
        }
    }

    func tellNotes() {
        finishNote()
        let notes = notes
        self.notes = []
        for note in notes {
            let arguments: [Any] = switch note {
            case .typed(let from, let to, let text, let caret): [0, from, to, text.utf16.count, text, caret]
            case .deleted(let from, let to, let caret): [1, from, to, 0, "", caret]
            case .moved(let caret): [2, caret, caret, 0, "", caret]
            case .changed(let from, let to, let length): [3, from, to, length, "", 0]
            case .alsoTyped(let text, let caret): [4, caret, caret, 0, text, caret]
            }
            _ = engine.call("typed", for: self, arguments)
        }
    }

    override func selectionChanged(byUser: Bool) {
        guard !isApplying else { return }
        given = nil
        cursor = nil
        if isOpen, mode.typesText, note == nil {
            if case .moved? = notes.last { notes.removeLast() }
            notes.append(.moved(textView.selectedRange().location))
        }
        if mode != .insert { updateCaretSoon() }
    }

    private var isPointerDown = false
    /// Goes to visual mode for a selection that the app made, such as with Command-A, and back once it is gone.
    private func followSelection() {
        guard given == nil, !isPointerDown, !mode.typesText, !textView.hasMarkedText(), mode.isVisual != (textView.selectedRange().length > 0) else { return }
        let (start, end) = selection
        run("selected", [start, end])
    }

    override func pointerPressed() {
        finishNote()
        isPointerDown = true
        if case .prompt = line { leavePrompt() }
    }
    /// A selection made with the mouse is visual mode at once.
    override func pointerReleased() {
        isPointerDown = false
        followSelection()
    }

    // MARK: The bar

    /// Vim gives up a command that the user leaves.
    func leavePrompt() { if case .prompt = line { run("key", ["<Esc>", -1, -1]) } }
    override func focusGained() {
        if case .prompt = line, bar?.isMovingKeyboard != true { leavePrompt() }
        updateCaret()
    }
    override func focusLost() { updateCaretSoon() }

    // MARK: Timers

    private var timers: [Int: Timer] = [:]

    func startTimer(_ timer: Int, milliseconds: Double) {
        let made = Timer(timeInterval: max(0, milliseconds) / 1000, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.timers.removeValue(forKey: timer) != nil, self.isOpen else { return }
                self.run("timer", [timer])
            }
        }
        timers[timer] = made
        RunLoop.main.add(made, forMode: .common)
    }
    func stopTimer(_ timer: Int) { timers.removeValue(forKey: timer)?.invalidate() }

    // MARK: Layout

    override var followsLayout: Bool { caret.superview != nil }
    override func layoutChanged() { updateCaret() }

    private var isCaretDue = false
    private func updateCaretSoon() {
        guard !isCaretDue else { return }
        isCaretDue = true
        DispatchQueue.main.async { [weak self] in
            self?.isCaretDue = false
            self?.followSelection()
            self?.updateCaret()
        }
    }

    // MARK: Matches, see VimCaret.swift

    var marksMatches = false { didSet { if marksMatches || oldValue { marked = nil; textView.needsDisplay = true } } }
    var marked: (version: Int, range: NSRange)?
    var hasMarks = false
    var usualCaretColor: NSColor?
}

extension VimMode {
    /// Letters go into the text.
    var typesText: Bool { self == .insert || self == .replace }
}

/// Edit > Undo and Redo while Vim keys are on.
@MainActor final class VimMenuTarget: NSObject, NSMenuItemValidation {
    static let actions = [#selector(undo(_:)), #selector(redo(_:))]
    private weak var pane: VimPane?
    init(pane: VimPane) { self.pane = pane }

    @objc func undo(_ sender: Any?) { pane?.stepBackFromMenu(isRedo: false) }
    @objc func redo(_ sender: Any?) { pane?.stepBackFromMenu(isRedo: true) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let pane, pane.textView.isEditable, let undo = pane.editor?.documentUndoManager else { return false }
        let isRedo = item.action == #selector(redo(_:))
        item.title = isRedo ? undo.redoMenuItemTitle : undo.undoMenuItemTitle
        return isRedo ? undo.canRedo : undo.canUndo
    }
}

private extension NSDocument {
    func grant(_ wish: VimPane.Wish) {
        switch wish {
        case .save: save(nil)
        case .close: windowForSheet.map(VimPane.close)
        case .saveAndClose: save(withDelegate: self, didSave: #selector(vimDidSave(_:didSave:context:)), contextInfo: nil)
        }
    }
    @objc func vimDidSave(_ document: NSDocument, didSave: Bool, context: UnsafeMutableRawPointer?) { if didSave { windowForSheet.map(VimPane.close) } }
}
