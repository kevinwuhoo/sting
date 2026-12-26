import AppKit
import CryptoKit
import DocumentIO
import MarkdownCore

@objc(MarkdownDocument)
public final class MarkdownDocument: NSDocument {
    public nonisolated static let typeName = "net.daringfireball.markdown"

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
        let controller = DocumentWindowController(text: file.text, undoManager: undoManager)
        windowController = controller
        file.text = "" // the editor owns the text from here on
        addWindowController(controller)
        controller.show(format: file.format)
        controller.folder = fileURL?.deletingLastPathComponent()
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
        file.format.encoding = .utf8
        file.format.hasBOM = false
        windowController?.show(format: file.format)
        updateChangeCount(.changeDone)
    }

    public override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(exportAsHTML) { return !isExporting && windowForSheet?.attachedSheet == nil }
        if item.action == #selector(convertToUTF8) { return file.format.encoding != .utf8 || file.format.hasBOM }
        return super.validateUserInterfaceItem(item)
    }

    // MARK: Exporting

    private var isExporting = false

    var htmlName: String { fileURL?.deletingPathExtension().lastPathComponent ?? displayName }

    @objc func exportAsHTML(_ sender: Any?) {
        guard let window = windowForSheet else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        panel.nameFieldStringValue = htmlName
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
        let page = try await HTMLExport.page(for: text, named: htmlName, folder: fileURL?.deletingLastPathComponent(),
                                             allowsRemoteImages: windowController?.pipeline?.allowsRemoteImages ?? false)
        try await HTMLExport.write(page, to: url)
    }

    // MARK: Changes made by other programs

    public override var fileURL: URL? {
        didSet {
            guard fileURL != oldValue else { return }
            // AppKit may set this from a background save.
            if Thread.isMainThread { MainActor.assumeIsolated(followFile) } else { Task { await followFile() } }
        }
    }

    private func followFile() {
        watcher = fileURL.map { url in FileWatcher(url) { [weak self] in self?.reloadFromDisk() } }
        windowController?.folder = fileURL?.deletingLastPathComponent()
        // After a rename AppKit takes on the file's current date, which hides anything written before the new
        // watcher started.
        if windowController != nil { reloadFromDisk(afterRename: true) }
    }

    public override func close() {
        watcher = nil
        windowController?.stop()
        super.close()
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
            if isDocumentEdited {
                editor.textView.breakUndoCoalescing()
                updateChangeCount(.changeCleared) // so that `clearEditedMark` sees the reload's own mark
            }
            knownContents = contents
            fileModificationDate = date
            file.format = new.format
            windowController?.show(format: new.format)
            // In an idle app the usual per-event undo group stays open until the next event, so use our own.
            let ownsGroup = undoManager?.groupingLevel == 0
            if ownsGroup { undoManager?.groupsByEvent = false; undoManager?.beginUndoGrouping() }
            editor.update(to: new.text)
            if ownsGroup { undoManager?.endUndoGrouping(); undoManager?.groupsByEvent = true }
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
