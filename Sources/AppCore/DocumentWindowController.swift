import AppKit
import DocumentIO

public final class DocumentWindowController: NSWindowController, NSMenuItemValidation, NSToolbarDelegate {
    enum Layout: Int, CaseIterable {
        case editor, split, preview
        var title: String { switch self { case .editor: "Editor"; case .split: "Split"; case .preview: "Preview" } }
        var symbol: String { switch self { case .editor: "square.and.pencil"; case .split: "rectangle.split.2x1"; case .preview: "eye" } }
    }

    public let editor = EditorView()
    public private(set) var preview: PreviewView?
    public private(set) var pipeline: RenderPipeline?
    private(set) var sync: ScrollSync?

    private let split = NSSplitViewController()
    private let editorItem: NSSplitViewItem
    private let previewItem: NSSplitViewItem
    private let layoutControl = NSSegmentedControl()

    var folder: URL? { didSet { pipeline?.folder = folder } }

    private(set) var layout = Layout.split {
        didSet {
            editorItem.isCollapsed = layout == .preview
            previewItem.isCollapsed = layout == .editor
            layoutControl.selectedSegment = layout.rawValue
            pipeline?.isActive = layout != .editor
            window?.makeFirstResponder(layout == .preview ? preview : editor.textView)
        }
    }

    init(text: String, undoManager: UndoManager?) {
        func item(_ view: NSView) -> NSSplitViewItem {
            let controller = NSViewController()
            controller.view = view
            let item = NSSplitViewItem(viewController: controller)
            item.minimumThickness = 240
            item.canCollapse = true
            return item
        }
        editorItem = item(editor)
        previewItem = item(NSView())

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.depthLimit = .twentyfourBitRGB // plenty for text; the default takes twice the memory on wide-colour displays
        super.init(window: window)

        split.splitView.isVertical = true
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
        split.splitView.setPosition(split.splitView.bounds.width / 2, ofDividerAt: 0)

        editor.documentUndoManager = undoManager
        editor.load(text)
        window.initialFirstResponder = editor.textView
        editor.onEdit = { [weak self] in self?.pipeline?.textChanged(byUser: $0) }
    }

    /// Starting WebKit and laying out the toolbar's control each take tens of milliseconds, so draw the text first.
    public override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        guard preview == nil else { return }
        window?.displayIfNeeded()
        CATransaction.flush()
        LaunchTrace.windowWasDrawn()
        DispatchQueue.main.async { [weak self] in
            self?.attachPreview()
            self?.fillToolbar() // while WebKit starts its processes
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    private var isStopped = false

    private func attachPreview() {
        guard preview == nil, !isStopped else { return }
        let preview = PreviewView()
        let pane = previewItem.viewController.view
        preview.frame = pane.bounds
        preview.autoresizingMask = [.width, .height]
        preview.alphaValue = 0 // until there is something to show, to avoid a white flash in dark mode
        pane.addSubview(preview)
        preview.onOpenDocument = { NSDocumentController.shared.openDocument(withContentsOf: $0, display: true) { _, _, error in
            if let error { NSApp.presentError(error) }
        } }

        let pipeline = RenderPipeline(preview: preview, editor: editor)
        let sync = ScrollSync(editor: editor, preview: preview, shown: { [weak pipeline] in pipeline?.shown ?? .empty })
        pipeline.onShown = { [weak preview, weak sync] _ in
            preview?.alphaValue = 1
            sync?.previewDidUpdate()
        }
        pipeline.onReload = { [weak sync] in sync?.pageWillReload() }
        self.preview = preview
        self.sync = sync
        self.pipeline = pipeline
        pipeline.isActive = false
        pipeline.folder = folder
        pipeline.textChanged(byUser: false)
        pipeline.isActive = layout != .editor
    }

    func stop() {
        isStopped = true
        pipeline?.isActive = false
    }

    /// Mentions the file's format only when it is out of the ordinary.
    func show(format: FileFormat) {
        var notes: [String] = []
        if format.encoding != .utf8 || format.hasBOM { notes.append(format.encoding.name + (format.encoding == .utf8 ? " with BOM" : "")) }
        if format.hadMixedLineEndings { notes.append("Mixed line endings, saved as \(format.lineEnding.name)") } else if format.lineEnding != .lf { notes.append(format.lineEnding.name) }
        window?.subtitle = notes.joined(separator: " · ")
    }

    // MARK: Commands

    @objc func changeLayout(_ sender: Any?) {
        let raw = (sender as? NSMenuItem)?.tag ?? layoutControl.selectedSegment
        if let new = Layout(rawValue: raw) { layout = new }
    }

    @objc func toggleSyncScrolling(_ sender: Any?) { sync?.isEnabled.toggle() }
    @objc func toggleRemoteImages(_ sender: Any?) { pipeline?.allowsRemoteImages.toggle() }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(changeLayout): item.state = item.tag == layout.rawValue ? .on : .off
        case #selector(toggleSyncScrolling): item.state = sync?.isEnabled == true ? .on : .off
        case #selector(toggleRemoteImages): item.state = pipeline?.allowsRemoteImages == true ? .on : .off
        default: break
        }
        return true
    }

    // MARK: Toolbar

    private static let layoutItem = NSToolbarItem.Identifier("layout")

    private func fillToolbar() {
        for l in Layout.allCases {
            layoutControl.setImage(NSImage(systemSymbolName: l.symbol, accessibilityDescription: l.title), forSegment: l.rawValue)
            layoutControl.setToolTip(l.title, forSegment: l.rawValue)
        }
        layoutControl.selectedSegment = layout.rawValue
        layoutControl.target = self
        layoutControl.action = #selector(changeLayout)
        window?.toolbar?.itemIdentifiers = [.flexibleSpace, Self.layoutItem]
    }

    public func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [] }
    public func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, Self.layoutItem] }
    public func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard id == Self.layoutItem else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = "Layout"
        item.view = layoutControl
        return item
    }
}
