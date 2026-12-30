import AppKit

/// What makes a window a folder window: the folder's files in the sidebar, next to the table of contents, and the ways
/// to show one of them. A window with a single file has none of this.
///
/// The window shows one document at a time. Choosing a file saves that document, closes it, and hands its window to the
/// new one, which goes on with the same editor and preview: fifty files in a row cost no more than one. A document that
/// cannot be saved stays, and the file opens in a new tab.
@MainActor final class WindowFolder {
    /// What the sidebar shows, chosen by the buttons at its top.
    enum Pane: Int, CaseIterable {
        case files, contents, find
        var title: String { switch self { case .files: "Files"; case .contents: "Table of Contents"; case .find: "Find in Folder" } }
        var symbol: String { switch self { case .files: "folder"; case .contents: "list.bullet.indent"; case .find: "magnifyingglass" } }
        var shortcut: String { switch self { case .files: "⇧⌘E"; case .contents: "⌃⌘S"; case .find: "⇧⌘F" } }
    }

    /// Where to go in a file.
    enum Place: Sendable {
        case heading(String)
        /// The range is within the line.
        case line(Int, NSRange)
    }

    let folder: Folder
    let files: FileSidebar
    /// Made when it is first used.
    private(set) var find: FindInFolder?
    let switcher = NSSegmentedControl()
    /// Below the buttons.
    let content: NSView
    private(set) var pane: Pane
    private weak var controller: DocumentWindowController?
    /// Tests replace it, because an alert would wait for a click.
    lazy var report: (any Error) -> Void = { [weak self] error in
        guard let window = self?.controller?.window else { return }
        window.presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
    }

    var width: CGFloat { content.frame.width }
    private static let barHeight = 34.0

    init(_ folder: Folder, in controller: DocumentWindowController, sidebar: NSView, pane: Pane) {
        (self.folder, self.controller, self.pane) = (folder, controller, pane)
        files = FileSidebar(folder: folder)
        content = NSView(frame: NSRect(x: 0, y: 0, width: sidebar.bounds.width, height: sidebar.bounds.height - Self.barHeight))
        content.autoresizingMask = [.width, .height]
        for view in sidebar.subviews { view.removeFromSuperview() }
        sidebar.addSubview(content)

        switcher.segmentCount = Pane.allCases.count
        switcher.segmentDistribution = .fillEqually
        for pane in Pane.allCases {
            switcher.setImage(NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title), forSegment: pane.rawValue)
            switcher.setToolTip("\(pane.title) (\(pane.shortcut))", forSegment: pane.rawValue)
        }
        switcher.setAccessibilityLabel("Sidebar")
        (switcher.target, switcher.action) = (self, #selector(switched))
        switcher.frame = NSRect(x: 10, y: content.frame.maxY + 5, width: max(sidebar.bounds.width - 20, 0), height: 24)
        switcher.autoresizingMask = [.width, .minYMargin]
        sidebar.addSubview(switcher)

        files.onLeave = { [weak controller] in controller?.focusText() }
        files.onCommand = { [weak self] in self?.perform($0, on: $1) }
        show(pane)
        markShownFile()
    }

    func stop() { find?.stop() }

    // MARK: The sidebar

    @objc private func switched() { if let pane = Pane(rawValue: switcher.selectedSegment) { show(pane) } }

    func show(_ new: Pane) {
        guard let controller else { return }
        pane = new
        switcher.selectedSegment = new.rawValue
        if !controller.showsOutline { controller.toggleSidebar() }
        if new == .find, find == nil {
            let find = FindInFolder(folder: folder)
            find.onOpen = { [weak self] in self?.show($0, inNewTab: $2, at: $1) }
            find.onLeave = { [weak controller] in controller?.focusText() }
            self.find = find
        }
        if new == .contents { controller.fillOutline() } // adds itself
        let views: [NSView?] = [files, controller.outline, find]
        let isInSidebar = views.contains { $0.map { view in (controller.window?.firstResponder as? NSView)?.isDescendant(of: view) == true && view !== views[new.rawValue] } == true }
        if isInSidebar { controller.focusText() }
        for (i, view) in views.enumerated() {
            guard let view else { continue }
            view.isHidden = i != new.rawValue
            guard !view.isHidden, view.superview !== content || view.frame != content.bounds else { continue }
            view.frame = content.bounds
            view.autoresizingMask = [.width, .height]
            content.addSubview(view)
        }
        controller.window?.invalidateRestorableState()
    }

    /// For the commands that show or hide one of them.
    func toggle(_ wanted: Pane) {
        guard let controller else { return }
        if controller.showsOutline, pane == wanted { controller.toggleSidebar() } else { show(wanted) }
        controller.window?.invalidateRestorableState()
    }

    /// The keyboard goes to the list, and back to the text if it is there already.
    func focusFiles() {
        guard let controller, let window = controller.window else { return }
        if pane == .files, controller.showsOutline, window.firstResponder === files.list { return controller.focusText() }
        show(.files)
        window.makeFirstResponder(files.list)
        if files.list.selectedRow < 0, files.list.numberOfRows > 0 { files.list.selectRowIndexes([0], byExtendingSelection: false) }
    }

    func focusFind() {
        show(.find)
        find?.focus()
    }

    private var document: MarkdownDocument? { controller?.document as? MarkdownDocument }

    /// Call when the window has another document, or its file another name.
    func markShownFile() {
        let path = document?.fileURL.flatMap(folder.path(of:))
        Task { await files.show(path) }
    }

    // MARK: Showing files

    private var requests = 0

    /// A file in this window, or in a new tab. One that is open already comes to the front where it is.
    @discardableResult func show(_ file: URL, inNewTab: Bool = false, at place: Place? = nil) -> Task<Void, Never> {
        if !inNewTab { requests += 1 }
        let request = requests
        return Task {
            do {
                try await open(file, inNewTab: inNewTab, at: place) { inNewTab || request == self.requests }
            } catch {
                report(error)
            }
            markShownFile() // a click has selected the file, whatever came of it
        }
    }

    /// `isWanted` turns false when the user has chosen another file meanwhile.
    private func open(_ file: URL, inNewTab: Bool, at place: Place?, isWanted: () -> Bool) async throws {
        if try await bringForward(file, at: place) { return }
        let loaded = try await MarkdownDocument.load(file)
        guard isWanted() else { return }
        let current = document
        var staysHere = !inNewTab
        if staysHere, let current { staysHere = await current.saveToLeave() }
        // Each wait may have changed what is open.
        guard isWanted(), let controller, controller.window != nil, self.document === current else { return }
        if try await bringForward(loaded.url, at: place) { return }
        let document = try MarkdownDocument(loaded)
        NSDocumentController.shared.addDocument(document)
        if staysHere, current?.canLeave != false {
            document.takeOver(controller)
        } else {
            document.makeWindowControllers()
            guard let new = document.windowController else { return }
            new.open(folder)
            let folders = files.openFolders
            if let sidebar = new.openFolder?.files { Task { await sidebar.openFolders(folders) } }
            if let window = new.window { controller.window?.addTabbedWindow(window, ordered: .above) }
            document.showWindows()
        }
        document.isOpenAfterRelaunch()
        await go(to: place, in: document)
    }

    private func bringForward(_ file: URL, at place: Place?) async throws -> Bool {
        guard let document = MarkdownDocument.opened(at: file).first(where: { $0.windowController != nil }) else { return false }
        if document !== self.document { document.showWindows() }
        await go(to: place, in: document)
        return true
    }

    private func go(to place: Place?, in document: MarkdownDocument) async {
        guard let controller = document.windowController else { return }
        switch place {
        case .heading(let anchor): _ = await controller.jump(toHeading: anchor)
        case .line(let line, let range):
            // The text may have changed since it was searched.
            let index = controller.editor.index
            guard line < index.count else { return }
            let fits = index.start(of: line) + range.upperBound <= index.contentEnd(of: line)
            controller.jump(toLine: line, selecting: fits ? range : NSRange())
        case nil: break
        }
    }

    /// For a link in the preview. Like other links it opens a tab, but one that belongs to the folder.
    func opens(link: URL, atHeading anchor: String?) -> Bool {
        guard folder.path(of: link.resolvingSymlinksInPath()) != nil else { return false }
        show(link, inNewTab: true, at: anchor.flatMap { $0.isEmpty ? nil : .heading($0) })
        return true
    }

    // MARK: Changing files

    private func perform(_ command: FileSidebar.Command, on node: Folder.Node?) {
        let url = folder.url(of: node?.path ?? "")
        switch command {
        case .open: show(url)
        case .openInNewTab: show(url, inNewTab: true)
        case .reveal: NSWorkspace.shared.activateFileViewerSelecting([url])
        case .newFile, .newFolder: Task { await create(isFolder: command == .newFolder, near: node) }
        case .rename: if let node { files.rename(node) { [weak self] name in if let name { Task { await self?.rename(node, to: name) } } } }
        case .trash: if let node { Task { await moveToTrash(node) } }
        }
    }

    /// Makes it with a name of its own, which can be typed over at once. A file is shown after that.
    func create(isFolder: Bool, near node: Folder.Node?) async {
        let parent = node.map { $0.isFolder ? $0 : $0.parent ?? folder.root } ?? folder.root
        do {
            let url = try await FileOperations.create(isFolder: isFolder, in: folder.url(of: parent.path))
            await folder.load(parent)
            await files.reveal(folder.path(of: url))
            guard let new = files.selectedNode, new.name == url.lastPathComponent else { return }
            files.rename(new) { [weak self] name in
                Task {
                    let named = if let name { await self?.rename(new, to: name) } else { url }
                    if !isFolder { self?.show(named ?? url) }
                }
            }
        } catch { report(error) }
    }

    /// Returns the new place, or nil if it kept the old name. Open documents go along.
    @discardableResult func rename(_ node: Folder.Node, to typed: String) async -> URL? {
        let old = folder.url(of: node.path), parent = node.parent ?? folder.root
        do {
            let name = try FileOperations.name(typed, for: node.name, isFolder: node.isFolder)
            // In every tab, because a folder with a new name is a new row.
            let lists = Self.windows(of: folder).compactMap(\.openFolder?.files).map { files in
                (files, open: files.openFolders.filter { $0 == node.path || $0.hasPrefix(node.path + "/") })
            }
            let new = try await FileOperations.rename(old, to: name)
            MarkdownDocument.follow(from: old, to: new)
            await folder.load(parent)
            guard let path = folder.path(of: new) else { return new }
            for (files, open) in lists { await files.openFolders(open.map { path + $0.dropFirst(node.path.count) }) }
            await files.reveal(path)
            return new
        } catch {
            report(error)
            return nil
        }
    }

    /// Saves and closes the documents first, so that what goes to the Trash is the newest text. The folder's last window
    /// stays, with an empty document. If the tab closes instead, the one that comes forward shows the list as it was here.
    func moveToTrash(_ node: Folder.Node) async {
        let url = folder.url(of: node.path), parent = node.parent ?? folder.root, shown = document?.fileURL
        let documents = MarkdownDocument.opened(at: url)
        for document in documents where !(await document.saveToLeave()) { return report(FileOperations.Failure.unsaved(document.displayName)) }
        if let document = documents.first(where: { !$0.canLeave }) { return report(FileOperations.Failure.unsaved(document.displayName)) } // edited since
        let next = files.pathAfterRemoving(node), open = files.openFolders, place = files.contentView.bounds.origin
        for document in documents { Self.close(document) }
        var files = files
        let windows = Self.windows(of: folder)
        if !windows.contains(where: { $0 === controller }), let front = windows.first(where: { $0.window?.tabGroup?.selectedWindow === $0.window }) ?? windows.first,
           let list = front.openFolder?.files {
            files = list
            await files.openFolders(open)
            files.scroll(to: place)
        }
        do {
            try await FileOperations.moveToTrash(url)
        } catch {
            report(error)
            if let shown, document?.fileURL == nil { show(shown) }
            return await folder.load(parent)
        }
        await folder.load(parent)
        if let next { files.select(path: next) }
    }

    private static func close(_ document: MarkdownDocument) {
        guard let controller = document.windowController, let folder = controller.openFolder?.folder else { return document.close() }
        guard windows(of: folder).count == 1 else { return document.close() }
        guard let empty = try? MarkdownDocument(type: MarkdownDocument.typeName) else { return }
        NSDocumentController.shared.addDocument(empty)
        empty.takeOver(controller)
    }

    // MARK: Folder windows

    static func windows(of folder: Folder) -> [DocumentWindowController] {
        NSDocumentController.shared.documents.compactMap { ($0 as? MarkdownDocument)?.windowController }.filter { $0.openFolder?.folder === folder }
    }

    /// Opens a window for a folder, or brings forward the one it has. It starts with the folder's README or index, as
    /// websites do, or else with an empty document, which the first file that is chosen replaces.
    static func open(_ url: URL, display: Bool = true) async throws -> MarkdownDocument {
        let folder = Folder.at(url)
        if let known = windows(of: folder).first, let document = known.document as? MarkdownDocument {
            if display { document.showWindows() }
            return document
        }
        await folder.load(folder.root)
        guard !folder.isMissing else { throw CocoaError(.fileReadNoPermission, userInfo: [NSURLErrorKey: url, NSFilePathErrorKey: url.path]) }
        let first = ["readme", "index"].lazy.compactMap { name in
            folder.root.children?.first { !$0.isFolder && ($0.name as NSString).deletingPathExtension.lowercased() == name }
        }.first
        var document: MarkdownDocument?
        if let first, let loaded = try? await MarkdownDocument.load(folder.url(of: first.path)), MarkdownDocument.opened(at: loaded.url).isEmpty {
            document = try? MarkdownDocument(loaded)
        }
        let shown = try document ?? MarkdownDocument(type: MarkdownDocument.typeName)
        NSDocumentController.shared.addDocument(shown)
        shown.makeWindowControllers()
        shown.windowController?.open(folder)
        if display { shown.showWindows() }
        shown.isOpenAfterRelaunch()
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        return shown
    }

    // MARK: Opening again after a relaunch

    private enum Key { static let path = "folderPath", bookmark = "folderBookmark", pane = "folderPane", open = "folderOpenFolders", isHidden = "folderHidesSidebar" }

    func encode(with coder: NSCoder) {
        coder.encode(folder.url.path as NSString, forKey: Key.path)
        if let bookmark = folder.bookmark { coder.encode(bookmark as NSData, forKey: Key.bookmark) }
        coder.encode(pane.rawValue, forKey: Key.pane)
        coder.encode(files.openFolders.prefix(200).map { $0 as NSString } as NSArray, forKey: Key.open)
        coder.encode(controller?.showsOutline == false, forKey: Key.isHidden)
    }

    static func restore(in controller: DocumentWindowController, from coder: NSCoder) {
        guard let path = coder.decodeObject(of: NSString.self, forKey: Key.path) as String? else { return }
        let bookmark = coder.decodeObject(of: NSData.self, forKey: Key.bookmark) as Data?
        let folder = Folder.at(URL(filePath: path, directoryHint: .isDirectory), bookmark: bookmark)
        controller.open(folder, pane: Pane(rawValue: coder.decodeInteger(forKey: Key.pane)) ?? .files)
        if coder.decodeBool(forKey: Key.isHidden) { controller.toggleSidebar() }
        let open = coder.decodeArrayOfObjects(ofClass: NSString.self, forKey: Key.open) ?? []
        if let files = controller.openFolder?.files { Task { await files.openFolders(open.map { $0 as String }) } }
    }
}
