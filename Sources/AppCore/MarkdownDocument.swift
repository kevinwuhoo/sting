import AppKit
import CryptoKit
import DocumentIO
import MarkdownCore
import PreviewCore

@objc(MarkdownDocument)
public final class MarkdownDocument: NSDocument {
    public nonisolated static let typeName = "net.daringfireball.markdown"

    /// What a document is rendered as unless it is told otherwise, and so also a file that is only read for its headings.
    /// Options of the dialect belong here: everything else is handed the document's own.
    static var defaultDialect: any Dialect { GFMDialect() }
    /// The flavour of Markdown for everything made from this document's text. It can change while the document is open.
    var dialect: any Dialect = MarkdownDocument.defaultDialect { didSet { windowController?.dialect = dialect } }

    private var file = TextFile(text: "")
    private var watcher: FileWatcher?
    /// Identifies the bytes this document last read or wrote, to tell other programs' changes from our own.
    private var knownContents: SHA256.Digest?
    /// Another program changed the file while there were unsaved edits.
    private var skippedChange = false {
        didSet {
            guard skippedChange != oldValue else { return }
            if skippedChange {
                windowController?.showChangeNotice { [weak self] in self?.reloadFromDisk(discardingEdits: true) }
            } else {
                windowController?.hideChangeNotice()
            }
        }
    }
    public private(set) var windowController: DocumentWindowController?

    public override init() {
        super.init()
        undoManager = LockableUndoManager()
    }

    public override class var autosavesInPlace: Bool { true }
    /// No "notes~.md" beside the user's file. Saving is still safe: AppKit writes a new file and swaps it in.
    public override var backupFileURL: URL? { nil }
    public override class func canConcurrentlyReadDocuments(ofType typeName: String) -> Bool { false }
    public override class func isNativeType(_ type: String) -> Bool { true }
    public override func writableTypes(for operation: NSDocument.SaveOperationType) -> [String] { [Self.typeName] }
    public override func fileNameExtension(forType typeName: String, saveOperation: NSDocument.SaveOperationType) -> String? {
        // AppKit renames a file on save when its extension differs from this one.
        fileURL.map(\.pathExtension) ?? "md"
    }

    public override func makeWindowControllers() {
        let controller = DocumentWindowController(text: file.text, dialect: dialect, undoManager: undoManager, layout: OpeningLayout.layout(hasFile: fileURL != nil))
        windowController = controller
        controller.isBusy = { [weak self] in self?.isPrintingOrExporting == true }
        file.text = "" // the editor owns the text from here on
        addWindowController(controller)
        controller.show(format: file.format)
        controller.folder = fileURL?.deletingLastPathComponent()
        if opensWhereItWasLeft, let fileURL, let position = ResumePosition.of(fileURL) { controller.editor.resume(at: position) }
        if let fileURL, LockedFiles.contains(fileURL) { controller.isLocked = true }
        controller.onLock = { [weak self] in
            if let self, let fileURL { LockedFiles.set($0, for: fileURL) }
        }
    }

    /// Sting's own lock, on this window. `isLocked` is AppKit's, and says that the file cannot be written.
    private var isWindowLocked: Bool { windowController?.isLocked == true }

    public override func revertToSaved(_ sender: Any?) {
        if !isWindowLocked { super.revertToSaved(sender) }
    }

    /// Also how an older version comes back, from another file. The document's own file is what another program wrote.
    public override func revert(toContentsOf url: URL, ofType typeName: String) throws {
        if isWindowLocked, url != fileURL {
            throw CocoaError(.fileWriteNoPermission, userInfo: [
                NSLocalizedDescriptionKey: "“\(displayName ?? "")” is locked.",
                NSLocalizedRecoverySuggestionErrorKey: "To change it, turn off File > Lock Document.",
            ])
        }
        try super.revert(toContentsOf: url, ofType: typeName)
    }

    /// When the window closes or the app quits.
    func storePosition() {
        guard let fileURL, let windowController, !isClosed else { return }
        windowController.editor.resumePosition(viewing: windowController.lineInView).store(for: fileURL)
    }

    /// For a link in another document, or in this one.
    static func open(_ file: URL, atHeading anchor: String?) {
        let anchor = anchor?.isEmpty == true ? nil : anchor
        NSDocumentController.shared.openDocument(withContentsOf: file, display: anchor == nil) { document, _, error in
            if let error { NSApp.presentError(error) }
            guard let anchor, let document = document as? MarkdownDocument else { return }
            Task { await document.show(heading: anchor) }
        }
    }

    /// A new window appears once it is at the heading, so that it does not show the top first. Without the heading it
    /// opens at the top, and one that was open stays where it is.
    private func show(heading: String) async {
        let isNew = windowControllers.isEmpty
        if isNew { makeWindowControllers() } else { showWindows() }
        let isFound = await windowController?.jump(toHeading: heading) == true
        guard isNew, !isClosed else { return }
        if !isFound { windowController?.jump(toLine: 0) }
        showWindows()
    }

    // MARK: The `sting` command

    var waitingTools: [WaitingTool] = []

    func releaseWaitingTools() {
        for tool in waitingTools { tool.oneIsClosed() }
        waitingTools = []
    }

    /// Goes to the line, if there is one, before a new window appears. Both are counted from 1.
    func show(line: Int?, column: Int?) {
        opensWhereItWasLeft = line == nil
        if windowControllers.isEmpty { makeWindowControllers() }
        if let line, let windowController {
            let line = min(max(line, 1), windowController.editor.index.count) - 1
            windowController.jump(toLine: line, caret: windowController.editor.location(ofLine: line, column: column ?? 1))
        }
        showWindows()
    }
    private var opensWhereItWasLeft = true

    /// For a file that does not exist yet. It is made, empty, with the first edit or when the user saves, because AppKit
    /// takes a missing file for one that was deleted, and then neither takes edits nor saves them.
    func beNew(at url: URL) {
        fileURL = url
        isMissing = true
    }

    private var isMissing = false {
        didSet {
            missingObserver.map(NotificationCenter.default.removeObserver)
            missingObserver = !isMissing ? nil : NotificationCenter.default.addObserver(forName: NSText.didChangeNotification, object: nil, queue: nil) { [weak self] note in
                let view = note.object as? NSTextView
                MainActor.assumeIsolated { if let self, view === self.windowController?.editor.textView { self.makeMissingFile() } }
            }
        }
    }
    private var missingObserver: (any NSObjectProtocol)?

    private func makeMissingFile() {
        guard isMissing, let fileURL else { return }
        isMissing = false
        do {
            try Data().write(to: fileURL, options: .withoutOverwriting)
            knownContents = SHA256.hash(data: Data())
            fileModificationDate = try FileManager.default.attributesOfItem(atPath: fileURL.path(percentEncoded: false))[.modificationDate] as? Date
        } catch {
            fileModificationDate = .distantPast // another program made it, so saving asks first
        }
    }

    public override func save(_ sender: Any?) {
        makeMissingFile()
        super.save(sender)
    }

    // MARK: Folder windows, see WindowFolder.swift

    /// A file that was read off the main thread, by its name without symbolic links.
    struct LoadedFile: Sendable { var url: URL, data: Data, date: Date? }

    @concurrent static func load(_ url: URL) async throws -> LoadedFile {
        let url = url.resolvingSymlinksInPath()
        let date = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date // first, see `contents`
        return LoadedFile(url: url, data: try Data(contentsOf: url), date: date)
    }

    convenience init(_ loaded: LoadedFile) throws {
        self.init()
        fileType = Self.typeName
        try read(from: loaded.data, ofType: Self.typeName)
        fileModificationDate = loaded.date
        fileURL = loaded.url
    }

    /// The state that AppKit has saved for the window may still name the document before this one.
    func isOpenAfterRelaunch() {
        invalidateRestorableState()
        windowController?.invalidateRestorableState()
        windowController?.window?.invalidateRestorableState()
    }

    /// The open documents for a file, or for the files in a folder.
    static func opened(at url: URL) -> [MarkdownDocument] {
        NSDocumentController.shared.documents.compactMap { $0 as? MarkdownDocument }.filter { document in
            document.fileURL.map { $0.path == url.path || $0.path.hasPrefix(url.path + "/") } == true
        }
    }

    /// A file or folder has a new name or place, and so have the documents in it. Some may have heard of it already.
    static func follow(from old: URL, to new: URL) {
        for document in opened(at: old) {
            guard let path = document.fileURL?.path else { continue }
            document.fileURL = URL(filePath: new.path + path.dropFirst(old.path.count), directoryHint: .notDirectory)
        }
    }

    /// Whether the window can show something else without a loss. AppKit counts an edit only when its undo group closes.
    var canLeave: Bool {
        guard let editor = windowController?.editor else { return true }
        return !isDocumentEdited && !hasUnautosavedChanges && (undoManager?.groupingLevel ?? 0) == 0 && !editor.isComposing
            && !editor.isSavingImages && !skippedChange && !isPreparingToPrint && windowForSheet?.attachedSheet == nil
    }

    /// Saves what is not saved yet. False if the document has to stay open: it has no file, cannot be saved, or another
    /// program has changed the file too.
    func saveToLeave() async -> Bool {
        guard let editor = windowController?.editor else { return true }
        if editor.isComposing {
            editor.textView.inputContext?.discardMarkedText()
            editor.textView.unmarkText()
        }
        for _ in 0..<100 {
            guard !skippedChange, !isPreparingToPrint, windowForSheet?.attachedSheet == nil, !isClosed else { return false }
            await editor.savingImages?.value
            if canLeave { return true }
            if undoManager?.groupingLevel ?? 0 > 0 {
                if NSApp.isRunning { NSApp.postEvent(Self.nothing, atStart: false) } // an idle app may leave the group open until then
                try? await Task.sleep(for: .milliseconds(5))
                continue
            }
            // Edited with nothing to autosave is text that AppKit has restored from elsewhere. The user has to decide.
            guard fileURL != nil, hasUnautosavedChanges else { return false }
            let error: (any Error)? = await withCheckedContinuation { done in autosave(withImplicitCancellability: false) { done.resume(returning: $0) } }
            guard error == nil else { return false }
        }
        return false
    }

    private static var nothing: NSEvent {
        NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!
    }

    /// Takes the place of the document in a window, which closes. Only if that `canLeave`. The editor, the preview and
    /// its process go on with this text.
    func takeOver(_ controller: DocumentWindowController) {
        let old = controller.document as? MarkdownDocument
        old?.storePosition()
        old?.windowController = nil // or closing would stop the window's panes
        old?.removeWindowController(controller)
        windowController = controller
        controller.onLock = { _ in } // the lock that comes off here is the window's, not the other document's
        controller.isLocked = false
        controller.isBusy = { [weak self] in self?.isPrintingOrExporting == true }
        controller.replaceDocument(with: file.text, dialect: dialect, undoManager: undoManager)
        file.text = ""
        addWindowController(controller)
        controller.show(format: file.format)
        controller.folder = fileURL?.deletingLastPathComponent()
        if let fileURL, let position = ResumePosition.of(fileURL) { controller.editor.resume(at: position) }
        if let fileURL, LockedFiles.contains(fileURL) { controller.isLocked = true }
        controller.onLock = { [weak self] in
            if let self, let fileURL { LockedFiles.set($0, for: fileURL) }
        }
        controller.startPreview()
        old?.close()
        reloadFromDisk() // if it was changed after it was read
    }

    // MARK: Reading and writing

    public override func read(from data: Data, ofType typeName: String) throws {
        let new = try TextFile(decoding: data)
        // Always the main thread, because concurrent reading is off.
        MainActor.assumeIsolated {
            knownContents = SHA256.hash(data: data)
            file = new
            guard let windowController else { return }
            skippedChange = false
            windowController.editor.update(to: new.text) // Revert
            windowController.show(format: new.format)
            file.text = ""
        }
    }

    public override func data(ofType typeName: String) throws -> Data {
        var file = file
        if let editor = windowController?.editor {
            editor.textView.breakUndoCoalescing()
            file.text = editor.text
        }
        let data = try file.encoded()
        knownContents = SHA256.hash(data: data)
        return data
    }

    @objc func convertToUTF8(_ sender: Any?) {
        guard !isWindowLocked else { return }
        file.format.encoding = .utf8
        file.format.hasBOM = false
        windowController?.show(format: file.format)
        updateChangeCount(.changeDone)
    }

    public override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(printDocument) || item.action == #selector(saveToPDF) { return !isPreparingToPrint && windowForSheet?.attachedSheet == nil }
        if item.action == #selector(exportAsHTML) { return !isExporting && windowForSheet?.attachedSheet == nil }
        if item.action == #selector(convertToUTF8) { return !isWindowLocked && (file.format.encoding != .utf8 || file.format.hasBOM) }
        if item.action == #selector(revertToSaved), isWindowLocked { return false }
        return super.validateUserInterfaceItem(item)
    }

    private var isPrintingOrExporting: Bool { isPreparingToPrint || isExporting || windowForSheet?.attachedSheet != nil }

    // MARK: Printing

    /// Waits here for AppKit to ask for the print operation.
    private var printPage: Result<PreviewView, any Error>?
    private var isPreparingToPrint = false
    private var printError: (any Error)?
    private var isClosed = false

    /// Printing to a file. Asks where first, and the page is made after that.
    public override func saveToPDF(_ sender: Any?) {
        guard let window = windowForSheet else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = exportName
        panel.directoryURL = fileURL?.deletingLastPathComponent()
        let option = PageNumberOption()
        panel.accessoryView = option.view
        panel.beginSheetModal(for: window) { [weak self] response in
            _ = option // the panel keeps only its view
            guard response == .OK, let url = panel.url else { return }
            self?.print(withSettings: [.jobDisposition: NSPrintInfo.JobDisposition.save, .jobSavingURL: url],
                        showPrintPanel: false, delegate: nil, didPrint: nil, contextInfo: nil)
        }
    }

    var exportName: String { fileURL?.deletingPathExtension().lastPathComponent ?? displayName }

    /// Every way of printing comes here. AppKit wants the operation at once, so the page has to be ready before.
    public override func print(withSettings settings: [NSPrintInfo.AttributeKey: Any], showPrintPanel: Bool, delegate: Any?,
                               didPrint: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        guard !isPreparingToPrint else { return }
        // Printing from the Finder opens no window, and without one AppKit blocks the thread that WebKit needs.
        if windowControllers.isEmpty { makeWindowControllers(); showWindows() }
        isPreparingToPrint = true
        let text = TextSnapshot(copying: (windowController?.editor.text ?? "") as NSString)
        let paper = printInfo(with: settings).paperSize
        Task {
            do {
                printPage = .success(try await PrintPage.load(text, as: dialect, folder: fileURL?.deletingLastPathComponent(),
                                                              allowsRemoteImages: windowController?.pipeline?.allowsRemoteImages ?? false,
                                                              style: await PreviewLook.loaded(), paper: paper))
            } catch {
                printPage = .failure(error)
            }
            isPreparingToPrint = false
            guard !isClosed else { return printPage = nil }
            printNow(settings, showPrintPanel, delegate, didPrint, contextInfo)
        }
    }

    /// `super` cannot be used inside a task.
    private func printNow(_ settings: [NSPrintInfo.AttributeKey: Any], _ showPrintPanel: Bool, _ delegate: Any?, _ didPrint: Selector?, _ contextInfo: UnsafeMutableRawPointer?) {
        super.print(withSettings: settings, showPrintPanel: showPrintPanel, delegate: delegate, didPrint: didPrint, contextInfo: contextInfo)
    }

    public override func printOperation(withSettings settings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation {
        guard let page = printPage else { throw CocoaError(.featureUnsupported) }
        printPage = nil
        if case .failure(let error) = page { printError = error }
        let view = try page.get()
        let operation = view.printOperation(with: printInfo(with: settings))
        operation.view?.frame = view.frame // blank otherwise
        operation.view.map(PageNumbers.add)
        operation.canSpawnSeparateThread = true
        operation.jobTitle = exportName
        operation.printPanel.options.formUnion([.showsPaperSize, .showsOrientation, .showsScaling])
        operation.printPanel.addAccessoryController(PageNumberOption())
        objc_setAssociatedObject(operation, &Self.printViewKey, view, .OBJC_ASSOCIATION_RETAIN) // it does not keep the web view itself
        return operation
    }
    private static var printViewKey = 0

    /// Whatever kept the page from being made, AppKit says that printing is not supported.
    public override func willPresentError(_ error: any Error) -> any Error {
        guard let cause = printError else { return super.willPresentError(error) }
        printError = nil
        return CocoaError(.featureUnsupported, userInfo: [
            NSLocalizedDescriptionKey: "“\(displayName ?? "")” couldn’t be prepared for printing.",
            NSLocalizedRecoverySuggestionErrorKey: "Try again. If it keeps happening, reopen the document.", NSUnderlyingErrorKey: cause,
        ])
    }

    private func printInfo(with settings: [NSPrintInfo.AttributeKey: Any]) -> NSPrintInfo {
        let info = printInfo.copy() as! NSPrintInfo
        info.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] = Preference.pageNumbers.isOn
        info.dictionary().addEntries(from: settings)
        info.leftMargin = PrintPage.margin
        info.rightMargin = PrintPage.margin
        info.topMargin = PrintPage.margin
        info.bottomMargin = PrintPage.margin
        return info
    }

    /// AppKit would make Page Setup an edit of the text, with an undo step.
    public override func shouldChangePrintInfo(_ new: NSPrintInfo) -> Bool {
        undoManager?.disableUndoRegistration()
        printInfo = new
        undoManager?.enableUndoRegistration()
        return false
    }

    // MARK: Exporting

    private var isExporting = false

    @objc func exportAsHTML(_ sender: Any?) {
        guard let window = windowForSheet else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        panel.nameFieldStringValue = exportName
        panel.directoryURL = fileURL?.deletingLastPathComponent()
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            Task {
                do {
                    try await self.exportHTML(to: url)
                } catch {
                    guard let window = self.windowForSheet else { NSApp.presentError(error); return }
                    self.presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
                }
            }
        }
    }

    /// Writes the current text, saved or not. The document itself stays as it is.
    func exportHTML(to url: URL) async throws {
        guard url.resolvingSymlinksInPath() != fileURL?.resolvingSymlinksInPath() else {
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSLocalizedDescriptionKey: "“\(url.lastPathComponent)” is the document itself.",
                NSLocalizedRecoverySuggestionErrorKey: "Export it under another name.",
            ])
        }
        isExporting = true
        defer { isExporting = false }
        let text = TextSnapshot(copying: (windowController?.editor.text ?? file.text) as NSString)
        let page = try await HTMLExport.page(for: text, as: dialect, named: exportName, folder: fileURL?.deletingLastPathComponent(),
                                             allowsRemoteImages: windowController?.pipeline?.allowsRemoteImages ?? false, style: await PreviewLook.loaded())
        try await HTMLExport.write(page, to: url)
    }

    // MARK: Changes made by other programs

    public override var fileURL: URL? {
        didSet {
            guard fileURL != oldValue else { return }
            // AppKit may set this from a background save.
            if Thread.isMainThread { MainActor.assumeIsolated { followFile(from: oldValue) } } else { Task { await followFile(from: oldValue) } }
        }
    }

    private func followFile(from old: URL?) {
        watcher = fileURL.map { url in FileWatcher(url) { [weak self] in self?.reloadFromDisk() } }
        windowController?.folder = fileURL?.deletingLastPathComponent()
        windowController?.openFolder?.markShownFile()
        // After a rename AppKit takes on the file's current date, which hides anything written before the new
        // watcher started.
        guard let windowController else { return }
        if let old { LockedFiles.set(false, for: old) }
        if let fileURL { LockedFiles.set(windowController.isLocked, for: fileURL) }
        reloadFromDisk(afterRename: true)
    }

    public override func close() {
        storePosition()
        watcher = nil
        isClosed = true
        windowController?.stop()
        isMissing = false
        super.close()
        releaseWaitingTools()
    }

    /// Undoing every edit makes the document clean again, and then a skipped change can be shown.
    public override func updateChangeCount(_ change: NSDocument.ChangeType) {
        super.updateChangeCount(change)
        guard skippedChange, !isDocumentEdited else { return }
        skippedChange = false
        Task { reloadFromDisk() } // not in the middle of a save
    }

    /// Shows what another program wrote. Unsaved edits stay, and saving them brings up AppKit's own "changed by
    /// another application" prompt. `discardingEdits` replaces them too, which can be undone.
    private func reloadFromDisk(afterRename: Bool = false, discardingEdits: Bool = false) {
        guard let url = fileURL else { return }
        let before = (knownContents, isDocumentEdited)
        Task {
            guard let (data, date, contents) = await Self.contents(of: url), url == fileURL else {
                if discardingEdits { NSSound.beep() } // the file is gone or cannot be read
                return
            }
            // One of our own saves overlapped the read, so what was read may already be out of date.
            guard before == (knownContents, isDocumentEdited) else { return reloadFromDisk(afterRename: afterRename, discardingEdits: discardingEdits) }
            // Our own save, or only the date changed, or the other program put back what was there.
            guard contents != knownContents else { return skippedChange = false }
            guard !isDocumentEdited || discardingEdits else {
                skippedChange = true
                if afterRename { fileModificationDate = .distantPast } // makes sure that saving asks first
                return
            }
            guard let editor = windowController?.editor, let new = try? TextFile(decoding: data) else {
                if discardingEdits { NSSound.beep() }
                return
            }
            skippedChange = false
            isMissing = false
            if isDocumentEdited {
                editor.textView.breakUndoCoalescing()
                updateChangeCount(.changeCleared) // so that `clearEditedMark` sees the reload's own mark
            }
            knownContents = contents
            fileModificationDate = date
            file.format = new.format
            windowController?.show(format: new.format)
            undoManager?.asOneStep { editor.update(to: new.text) }
            await clearEditedMark(after: editor.editCount)
        }
    }

    /// A reload can be undone, so AppKit counts it as an edit, although the document matches the disk. It does so
    /// a little later, when the undo group closes. Wait for that, and leave the mark if the user has typed since.
    private func clearEditedMark(after edit: Int) async {
        for _ in 0..<100 {
            guard windowController?.editor.editCount == edit else { return }
            if isDocumentEdited { return updateChangeCount(.changeCleared) }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @concurrent private static func contents(of url: URL) async -> (Data, Date?, SHA256.Digest)? {
        // Read the date first: if a write lands in between, the older date makes AppKit check again on save.
        let date = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.modificationDate] as? Date
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (data, date, SHA256.hash(data: data))
    }
}
