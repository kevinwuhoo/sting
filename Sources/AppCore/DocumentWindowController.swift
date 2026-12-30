import AppKit
import DocumentIO
import MarkdownCore
import PreviewCore

public final class DocumentWindowController: NSWindowController, NSMenuItemValidation, NSToolbarDelegate {
    enum Layout: Int, CaseIterable {
        case editor, split, preview
        var title: String { switch self { case .editor: "Editor"; case .split: "Split"; case .preview: "Preview" } }
        var symbol: String { switch self { case .editor: "square.and.pencil"; case .split: "rectangle.split.2x1"; case .preview: "eye" } }
    }

    public let editor = EditorView()
    package private(set) var preview: PreviewView?
    public private(set) var pipeline: RenderPipeline?
    private(set) var sync: ScrollSync?

    private let split = NSSplitViewController()
    private let editorItem: NSSplitViewItem
    private let previewItem: NSSplitViewItem
    let previewPane = PreviewPane()
    private let layoutControl = LayoutControl()
    /// How much of the two panes' width the editor had when both were last on screen.
    private var editorShare = 0.5
    private var laidOutWidths: (CGFloat, CGFloat) = (0, 0)

    /// The table of contents. Made when it is first shown.
    private(set) var outline: OutlineSidebar?
    private var outlineItem: NSSplitViewItem?
    private let outlineRenderer = Renderer()
    private var outlineTask: Task<Void, Never>?
    private var isHighlightDue = false

    var folder: URL? { didSet { pipeline?.folder = folder } }
    /// The document's, which sets it.
    var dialect: any Dialect {
        didSet {
            dialectChanges += 1
            pipeline?.dialect = dialect
            if layout == .editor { updateOutline() } // otherwise the preview reports back
            wordCount?.dialect = dialect
        }
    }
    private var dialectChanges = 0

    /// Nil in a window with a single file, which then does nothing of WindowFolder.swift.
    private(set) var openFolder: WindowFolder?

    private(set) var layout = Layout.split {
        didSet {
            noteEditorShare()
            shrinkCollapsedPanes()
            editorItem.isCollapsed = layout == .preview
            previewItem.isCollapsed = layout == .editor
            layOutPanes()
            layoutControl.selectedSegment = layout.rawValue
            updateActivity()
            window?.makeFirstResponder(layout == .preview ? preview : editor.textView)
            // A preview that has yet to catch up reports back when it has.
            if layout == .editor || pipeline?.shownGeneration == pipeline?.generation { updateOutline() }
            wordCount?.countsSelection = layout != .preview
        }
    }

    init(text: String, dialect: any Dialect, undoManager: UndoManager?) {
        self.dialect = dialect
        func item(_ view: NSView) -> NSSplitViewItem {
            let controller = NSViewController()
            controller.view = view
            let item = NSSplitViewItem(viewController: controller)
            item.minimumThickness = Self.opensWithOutline ? Self.narrowPaneWidth : Self.paneWidth
            item.canCollapse = true
            return item
        }
        editorItem = item(editor)
        previewItem = item(previewPane)

        let window = DocumentWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
                                    styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.depthLimit = .twentyfourBitRGB // plenty for text; the default takes twice the memory on wide-colour displays
        super.init(window: window)

        split.splitView.isVertical = true
        if Self.opensWithOutline { split.addSplitViewItem(makeOutlineItem()) } // empty for now, as the preview is
        split.addSplitViewItem(editorItem)
        split.addSplitViewItem(previewItem)
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1200, height: 800))
        window.minSize = NSSize(width: 520, height: 300)
        window.center()
        window.setFrameAutosaveName("Document")
        window.tabbingMode = .preferred
        window.toolbar = NSToolbar() // empty for now, but already as high as it will be; see showWindow
        window.toolbar?.displayMode = .iconOnly
        window.toolbar?.delegate = self
        layoutControl.segmentCount = Layout.allCases.count
        window.toolbarStyle = .unifiedCompact
        window.layoutIfNeeded()
        layOutPanes()

        editor.documentUndoManager = undoManager
        editor.load(text)
        window.initialFirstResponder = editor.textView
        editor.textView.onEscape = { [weak self] in self?.closeZoom() == true }
        editor.onEdit = { [weak self] in
            self?.changes?.textChanged()
            self?.pipeline?.textChanged(byUser: $0)
            if self?.layout == .editor { self?.updateOutline(afterPause: true) }
            self?.wordCount?.textChanged()
        }
        editor.onSelectionChange = { [weak self] in self?.wordCount?.selectionChanged() }
    }

    /// Starting WebKit and laying out the toolbar's control each take tens of milliseconds, so draw the text first.
    public override func showWindow(_ sender: Any?) {
        if preview == nil { keepOpeningLine() }
        super.showWindow(sender)
        guard preview == nil else { return }
        keepOpeningLine() // it may have become a tab of another window, and taken on its size
        window?.displayIfNeeded()
        CATransaction.flush()
        LaunchTrace.windowWasDrawn()
        DispatchQueue.main.async { [weak self] in
            self?.attachPreview()
            self?.fillToolbar() // while WebKit starts its processes
            if self?.showsOutline == true, self?.openFolder == nil { self?.fillOutline() }
            self?.applyWordCount()
            self?.watchForAbsence()
        }
    }

    /// For a document that opens further down, whatever size its window has by now. In a new window the first attempt can
    /// end far too early, while the heights of short lines are still estimates.
    private func keepOpeningLine() {
        guard let line = editor.heldLine else { return }
        for _ in 0..<3 {
            editor.scroll(toSyncLine: line)
            if abs(editor.syncLine - line) < 1 { return }
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    private var isStopped = false

    private func attachPreview() {
        guard preview == nil, !isStopped else { return }
        makePreview()
        startPreview()
    }

    /// Connects the panes for the document in the window. If there is no preview yet, that is still to come.
    func startPreview() {
        guard let preview else { return }
        let pipeline = RenderPipeline(preview: preview, editor: editor, dialect: dialect)
        let sync = ScrollSync(editor: editor, preview: preview, shown: { [weak pipeline] in pipeline?.shown ?? .empty })
        pipeline.onShown = { [weak self, weak sync] _ in
            self?.preview?.alphaValue = 1
            sync?.previewDidUpdate()
            self?.updateOutline()
            self?.previewPane.findBar?.refresh(after: .milliseconds(150))
            self?.changes?.previewUpdated()
        }
        sync.onMove = { [weak self] in self?.highlightSection() }
        pipeline.onReload = { [weak self, weak sync] in
            sync?.pageWillReload()
            if self?.pipeline?.allowsRemoteImages == true { self?.previewPane.stopOfferingImages() }
        }
        pipeline.lineToRestore = { [weak sync] in sync?.lineToRestore }
        self.sync = sync
        self.pipeline = pipeline
        pipeline.isActive = false
        pipeline.folder = folder
        pipeline.textChanged(byUser: false)
        updateActivity()
    }

    /// Also for the view that takes the place of one that was let go, so whatever a preview is given belongs here.
    @discardableResult private func makePreview() -> PreviewView {
        let preview = PreviewView()
        preview.alphaValue = 0 // until there is something to show, to avoid a white flash in dark mode
        previewPane.attach(preview)
        preview.onOpenDocument = { [weak self] in
            if self?.openFolder?.opens(link: $0, atHeading: $1) != true { MarkdownDocument.open($0, atHeading: $1) }
        }
        preview.onDoubleClick = { [weak self] in
            if Preference.doubleClick.isOn, let location = self?.pipeline?.sourceLocation(of: $0) { self?.edit(at: location) }
        }
        preview.onBlockedImage = { [weak self] in
            guard let self, self.pipeline?.allowsRemoteImages == false else { return } // the last page may still report one
            previewPane.offerImages { [weak self] in self?.pipeline?.allowsRemoteImages = true }
        }
        self.preview = preview
        return preview
    }

    private func updateActivity() { pipeline?.isActive = layout != .editor && !isPreviewFreed }

    // MARK: Put away

    private var absence: WindowAbsence?
    /// The window is away, and its preview is an empty view until it returns.
    private(set) var isPreviewFreed = false { didSet { updateActivity() } }
    /// Whether the document is being printed or exported.
    var isBusy: () -> Bool = { false }

    private func watchForAbsence() {
        guard let window, preview != nil, !isStopped else { return }
        absence = WindowAbsence(of: window, onLongAbsence: { [weak self] in self?.freePreview() ?? true },
                                onReturn: { [weak self] in self?.isPreviewFreed = false })
    }

    /// WebKit's process for the page is most of what an open document takes, and it ends only with its view: with an
    /// empty page it keeps more than half. A new view starts no process before it loads something, which happens when
    /// the window returns, as after a crash. False if the page is needed now.
    private func freePreview() -> Bool {
        guard let pipeline, let sync, pipeline.isIdle, !isBusy() else { return false }
        let hadFocus = window?.firstResponder === preview
        isPreviewFreed = true
        previewPane.stopFinding()
        let new = makePreview()
        pipeline.preview = new
        sync.preview = new
        pipeline.reload()
        if hadFocus { window?.makeFirstResponder(new) }
        return true
    }

    /// Another document takes the place of the one in the window. `startPreview` comes next.
    func replaceDocument(with text: String, dialect: any Dialect, undoManager: UndoManager?) {
        pipeline?.retire()
        (pipeline, sync) = (nil, nil)
        changes?.forget()
        hideChangeNotice()
        preview?.alphaValue = 0 // until its page is there
        previewPane.documentWasReplaced()
        outline?.clear()
        editor.replaceDocument(with: text, undoManager: undoManager)
        self.dialect = dialect
    }

    /// The source line that the panes show, or the one the user scrolled last if they do not scroll together.
    var lineInView: Double { sync?.lineInView ?? editor.lineInView }

    func stop() {
        isStopped = true
        absence = nil
        changes?.forget()
        editor.stopGliding()
        pipeline?.isActive = false
        previewPane.stopFinding()
        editor.findBar?.stop()
        applyWordCount()
        openFolder?.stop()
    }

    private var shownFormat = FileFormat()

    /// Mentions the file's format only when it is out of the ordinary.
    func show(format: FileFormat) {
        shownFormat = format
        var notes = openFolder.map { [$0.folder.name] } ?? []
        if format.encoding != .utf8 || format.hasBOM { notes.append(format.encoding.name + (format.encoding == .utf8 ? " with BOM" : "")) }
        if format.hadMixedLineEndings { notes.append("Mixed line endings, saved as \(format.lineEnding.name)") } else if format.lineEnding != .lf { notes.append(format.lineEnding.name) }
        formatNotes = notes
        updateSubtitle()
    }
    private var formatNotes: [String] = []

    private func updateSubtitle() {
        // A blank one keeps the title from moving when the first count arrives.
        let count = Self.showsWordCount ? [wordCount?.summary ?? " "] : []
        let subtitle = (count + formatNotes).joined(separator: " · ")
        if window?.subtitle != subtitle { window?.subtitle = subtitle }
    }

    /// Present while the file has changes that are not shown.
    private(set) var changeNotice: ChangeNotice?

    func showChangeNotice(onReload: @escaping () -> Void) {
        guard changeNotice == nil, let window else { return }
        let notice = ChangeNotice(onReload: onReload)
        changeNotice = notice
        window.addTitlebarAccessoryViewController(notice)
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: ChangeNotice.message])
    }

    func hideChangeNotice() {
        changeNotice?.removeFromParent()
        changeNotice = nil
    }

    /// What another program changed. Made the first time that happens.
    private(set) var changes: OutsideChanges?

    /// Takes on what another program wrote.
    func showChange(to text: String) {
        guard Preference.changeMarks.isOn else {
            editor.update(to: text)
            return
        }
        if changes == nil { changes = OutsideChanges(in: self) }
        changes?.take(text)
    }

    // MARK: Commands

    @objc func showNextChange(_ sender: Any?) { changes?.step(by: 1) }
    @objc func showPreviousChange(_ sender: Any?) { changes?.step(by: -1) }

    @objc func changeLayout(_ sender: Any?) {
        let raw = (sender as? NSMenuItem)?.tag ?? layoutControl.selectedSegment
        if let new = Layout(rawValue: raw) { layout = new }
    }

    /// Made when it is first used.
    var goToLineBar: GoToLineBar?

    @objc func toggleLineNumbers(_ sender: Any?) { Preference.lineNumbers.isOn.toggle() }
    @objc func toggleSyncScrolling(_ sender: Any?) { sync?.isEnabled.toggle() }
    @objc func toggleRemoteImages(_ sender: Any?) { pipeline?.allowsRemoteImages.toggle() }

    @objc func makeTextActualSize(_ sender: Any?) { TextSize.change(to: TextSize.actual) }
    @objc func makeTextBigger(_ sender: Any?) { TextSize.change(to: TextSize.bigger) }
    @objc func makeTextSmaller(_ sender: Any?) { TextSize.change(to: TextSize.smaller) }

    func applyTextSize() {
        guard let sync, let preview else { return editor.applyTextSize() } // the preview takes on the size when it is made
        sync.keepPlace {
            editor.applyTextSize()
            preview.applyTextSize()
        }
    }

    /// See CopyRichText.swift. Set while a copy is being made.
    var richTextCopy: Task<Void, Never>?

    /// Reached when neither pane has the focus, but the table of contents, for example.
    @objc func performFindPanelAction(_ sender: Any?) {
        if layout == .preview { previewPane.performFindPanelAction(sender) }
    }

    /// For Escape in the source. In the preview the enlarged diagram takes it itself.
    private func closeZoom() -> Bool {
        guard let preview, preview.isZoomed else { return false }
        preview.closeZoom()
        return true
    }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(makeTextActualSize): return TextSize.current != TextSize.actual
        case #selector(makeTextBigger): return TextSize.bigger != nil
        case #selector(makeTextSmaller): return TextSize.smaller != nil
        case #selector(copyAsRichText): return canCopyAsRichText
        case #selector(changeLayout): item.state = item.tag == layout.rawValue ? .on : .off
        case #selector(toggleOutline): item.state = isOutlineVisible ? .on : .off
        case #selector(showFiles):
            item.state = showsOutline && openFolder?.pane == .files ? .on : .off
            return openFolder != nil
        case #selector(findInFolder): return openFolder != nil
        case #selector(toggleLineNumbers): item.state = Preference.lineNumbers.isOn ? .on : .off
        case #selector(toggleSyncScrolling): item.state = sync?.isEnabled == true ? .on : .off
        case #selector(toggleRemoteImages): item.state = pipeline?.allowsRemoteImages == true ? .on : .off
        case #selector(toggleWordCount): item.state = Self.showsWordCount ? .on : .off
        case #selector(showNextChange), #selector(showPreviousChange): return changes?.lines.isEmpty == false
        case #selector(performFindPanelAction): return layout == .preview && previewPane.validateMenuItem(item)
        default: break
        }
        return true
    }

    // MARK: Table of contents

    /// Where the choice is remembered. Tests use their own.
    static var defaults = UserDefaults.standard
    private static let outlineKey = "showsOutline"
    private static var opensWithOutline: Bool { defaults.bool(forKey: outlineKey) }

    var showsOutline: Bool { outlineItem.map(split.splitViewItems.contains) ?? false }

    /// In a folder window the table of contents may share the sidebar with something else.
    private var isOutlineVisible: Bool { showsOutline && (openFolder == nil || openFolder?.pane == .contents) }

    @objc func toggleOutline(_ sender: Any?) {
        if let openFolder { return openFolder.toggle(.contents) }
        toggleSidebar()
        Self.defaults.set(showsOutline, forKey: Self.outlineKey)
        if showsOutline { fillOutline() }
    }

    func toggleSidebar() {
        noteEditorShare()
        if showsOutline, let outlineItem {
            if let focus = window?.firstResponder as? NSView, focus.isDescendant(of: outlineItem.viewController.view) { focusText() }
            split.removeSplitViewItem(outlineItem)
        } else {
            split.insertSplitViewItem(outlineItem ?? makeOutlineItem(), at: 0)
        }
        layOutPanes()
    }

    func focusText() { window?.makeFirstResponder(layout == .preview ? preview : editor.textView) }

    @objc func showFiles(_ sender: Any?) { openFolder?.focusFiles() }
    @objc func findInFolder(_ sender: Any?) { openFolder?.focusFind() }
    /// The toolbar's button. It keeps what a folder window's sidebar shows.
    @objc private func sidebarPressed(_ sender: Any?) { if let openFolder { openFolder.toggle(openFolder.pane) } else { toggleOutline(sender) } }

    /// Makes this the window of a folder, with a sidebar for its files. For a window that has none yet.
    func open(_ folder: Folder, pane: WindowFolder.Pane = .files) {
        guard openFolder == nil else { return }
        if !showsOutline { toggleSidebar() }
        guard let sidebar = outlineItem?.viewController.view else { return }
        openFolder = WindowFolder(folder, in: self, sidebar: sidebar, pane: pane)
        window?.tabbingIdentifier = "folder:" + folder.url.path // its files share a window, and no others join them
        show(format: shownFormat)
        nameSidebarButton()
    }

    public override func encodeRestorableState(with coder: NSCoder) {
        super.encodeRestorableState(with: coder)
        openFolder?.encode(with: coder)
    }

    public override func restoreState(with coder: NSCoder) {
        super.restoreState(with: coder)
        WindowFolder.restore(in: self, from: coder)
    }

    private func makeOutlineItem() -> NSSplitViewItem {
        let controller = NSViewController()
        controller.view = NSView(frame: NSRect(x: 0, y: 0, width: OutlineSidebar.width, height: 700))
        let item = NSSplitViewItem(viewController: controller)
        item.minimumThickness = Self.narrowestOutline
        item.maximumThickness = 480
        item.holdingPriority = .defaultLow + 10 // resizing the window changes the other panes
        outlineItem = item
        return item
    }

    private static let paneWidth = 240.0, narrowPaneWidth = 180.0, narrowestOutline = 140.0
    private var showsBothPanes: Bool { !editorItem.isCollapsed && !previewItem.isCollapsed }

    /// Only when the user has moved the divider or resized the window since: a pane that was too narrow for its share
    /// gets that share back. A collapsed pane's width is out of date.
    private func noteEditorShare() {
        let widths = (editor.frame.width, previewItem.viewController.view.frame.width)
        if showsBothPanes, widths != laidOutWidths, widths.0 + widths.1 > 0 { editorShare = widths.0 / (widths.0 + widths.1) }
    }

    /// A pane comes back as wide as it was, and widens the window if that no longer fits.
    private func shrinkCollapsedPanes() {
        let room = split.splitView.bounds.width - Self.paneWidth - (showsOutline ? Self.narrowestOutline : 0) - 2
        for view in [editorItem, previewItem].filter(\.isCollapsed).map(\.viewController.view) where view.frame.width > room {
            view.setFrameSize(NSSize(width: Self.narrowPaneWidth, height: view.frame.height))
        }
    }

    private func layOutPanes() {
        let view = split.splitView, divider = view.dividerThickness
        // With the sidebar there is less room for the panes. All three have to fit into the smallest window, or they
        // would widen it.
        for item in [editorItem, previewItem] { item.minimumThickness = showsOutline ? Self.narrowPaneWidth : Self.paneWidth }
        view.layoutSubtreeIfNeeded()
        var x = 0.0
        if showsOutline {
            let panes = showsBothPanes ? 2 * Self.narrowPaneWidth + divider : Self.narrowPaneWidth
            // As wide as it was last time.
            let width = min(outline?.frame.width ?? openFolder?.width ?? CGFloat(OutlineSidebar.width), view.bounds.width - panes - divider)
            view.setPosition(width, ofDividerAt: 0)
            x = width + divider
        }
        guard showsBothPanes else { return }
        view.setPosition(x + (view.bounds.width - x - divider) * editorShare, ofDividerAt: showsOutline ? 1 : 0)
        view.layoutSubtreeIfNeeded()
        laidOutWidths = (editor.frame.width, previewItem.viewController.view.frame.width)
    }

    func fillOutline() {
        if outline == nil, let pane = openFolder?.content ?? outlineItem?.viewController.view {
            let outline = OutlineSidebar()
            outline.frame = pane.bounds
            outline.autoresizingMask = [.width, .height]
            pane.addSubview(outline)
            outline.onSelect = { [weak self] in self?.jump(toLine: $0) }
            self.outline = outline
        }
        updateOutline()
    }

    /// The caret goes to the start of the line, or to the place given. `selection` is within the line.
    func jump(toLine line: Int, caret: Int? = nil, selecting selection: NSRange = NSRange()) {
        // Typing goes on from there. While an input method is composing, that would end it.
        let start = editor.index.start(of: line)
        let selected = caret.map { NSRange(location: $0, length: 0) } ?? NSRange(location: start + selection.location, length: selection.length)
        if !editor.isComposing { editor.textView.setSelectedRange(selected) }
        preview?.closeZoom()
        if let sync { sync.jump(to: line) } else { editor.scroll(toSyncLine: Double(line)) } // the preview will follow
    }

    /// Renders the text for this, because the preview may be hidden, behind, or not there yet. False without the heading.
    func jump(toHeading anchor: String) async -> Bool {
        guard let text = editor.snapshot(), let line = await Renderer().render(text, as: dialect).line(ofHeading: anchor),
              !isStopped else { return false }
        jump(toLine: line)
        return true
    }

    /// Goes on from the preview to the same place in the source.
    private func edit(at location: Int) {
        let hadNoEditor = layout == .preview
        if hadNoEditor { layout = .split }
        window?.makeFirstResponder(editor.textView)
        editor.textView.setSelectedRange(NSRange(location: location, length: 0))
        // Both panes have a new width now. Otherwise the preview stays where it is, so that the clicked place does.
        if hadNoEditor { sync?.jump(to: editor.index.line(at: location)) } else { preview?.onUserInput() }
        editor.revealCaret()
    }

    /// The preview's document has the headings already. Without a preview nothing is rendered, so then this renders the
    /// text itself, in the background and only when typing pauses.
    private func updateOutline(afterPause: Bool = false) {
        guard isOutlineVisible, let outline else { return }
        if layout != .editor {
            guard let pipeline, pipeline.shownGeneration >= 0 else { return }
            outline.show(pipeline.shown.outline)
            return highlightSection()
        }
        guard outlineTask == nil else { return } // it notices the change
        outlineTask = Task {
            defer { outlineTask = nil }
            var mayWait = afterPause
            while isOutlineVisible, layout == .editor, !isStopped {
                let edit = editor.editCount, change = dialectChanges
                if mayWait {
                    try? await Task.sleep(for: .milliseconds(200))
                    guard edit == editor.editCount else { continue }
                }
                mayWait = true
                guard let text = editor.snapshot() else { return } // composing; the commit is another edit
                let document = await outlineRenderer.render(text, as: dialect)
                guard layout == .editor, edit == editor.editCount, change == dialectChanges else { continue }
                outline.show(document.outline)
                return highlightSection()
            }
        }
    }

    /// Once per turn of the run loop, and never while a key is being handled.
    private func highlightSection() {
        guard isOutlineVisible, !isHighlightDue else { return }
        isHighlightDue = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isHighlightDue = false
            guard showsOutline, let sync, let outline else { return }
            // At the top, a title right below frontmatter counts as reached. Scrolling to a heading may end a fraction
            // of a line early, hence the rounding.
            let front = editor.index.frontmatterLineCount
            outline.highlight(above: max(Int(sync.readingLine.rounded(.up)), front == 0 ? 0 : front + 1) + 1)
        }
    }

    // MARK: Word count

    /// Nil while the count is hidden, so that nothing is counted.
    private(set) var wordCount: WordCount?
    private static let wordCountKey = "showsWordCount"
    static var showsWordCount: Bool { defaults.bool(forKey: wordCountKey) }

    /// In all windows, also those in the background and in other tabs.
    @objc func toggleWordCount(_ sender: Any?) {
        Self.defaults.set(!Self.showsWordCount, forKey: Self.wordCountKey)
        for window in NSApp.windows { (window.windowController as? DocumentWindowController)?.applyWordCount() }
    }

    private func applyWordCount() {
        if !Self.showsWordCount || isStopped {
            wordCount?.stop()
            wordCount = nil
        } else if wordCount == nil {
            wordCount = WordCount(of: editor, dialect: dialect, countsSelection: layout != .preview, isPreviewBehind: { [weak self] in self?.pipeline?.isBehind == true }) { [weak self] in
                self?.updateSubtitle()
            }
        }
        updateSubtitle()
    }

    // MARK: Toolbar

    private static let layoutItem = NSToolbarItem.Identifier("layout")
    private static let outlineButton = NSToolbarItem.Identifier("outline")

    private func fillToolbar() {
        for l in Layout.allCases {
            layoutControl.setImage(NSImage(systemSymbolName: l.symbol, accessibilityDescription: l.title), forSegment: l.rawValue)
            layoutControl.setWidth(36, forSegment: l.rawValue)
            layoutControl.setToolTip("\(l.title) (⌘\(l.rawValue + 1))", forSegment: l.rawValue)
        }
        layoutControl.selectedSegment = layout.rawValue
        layoutControl.target = self
        layoutControl.action = #selector(changeLayout)
        window?.toolbar?.itemIdentifiers = [Self.outlineButton, .flexibleSpace, Self.layoutItem]
        if openFolder != nil { nameSidebarButton() }
    }

    private func nameSidebarButton() {
        guard let item = window?.toolbar?.items.first(where: { $0.itemIdentifier == Self.outlineButton }) else { return }
        (item.label, item.toolTip) = ("Sidebar", "Show or Hide the Sidebar")
        item.image = NSImage(systemSymbolName: "sidebar.leading", accessibilityDescription: "Sidebar")
    }

    public func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [] }
    public func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [Self.outlineButton, .flexibleSpace, Self.layoutItem] }
    public func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        if id == Self.outlineButton {
            item.label = "Table of Contents"
            item.toolTip = "Table of Contents (⌃⌘S)"
            item.image = NSImage(systemSymbolName: "sidebar.leading", accessibilityDescription: "Table of Contents")
            item.isBordered = true
            item.isNavigational = true // goes before the window's title
            item.target = self
            item.action = #selector(sidebarPressed)
            return item
        }
        guard id == Self.layoutItem else { return nil }
        item.label = "Layout"
        item.view = layoutControl.boxed()
        item.isBordered = false
        return item
    }
}
