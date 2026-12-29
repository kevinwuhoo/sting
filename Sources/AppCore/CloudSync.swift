import AppKit
import CloudDocuments

/// Keeps an online document and its working copy together. Typing and autosave only ever touch the working copy;
/// the service hears of it when the user saves.
@MainActor final class CloudSync {
    enum Question { case replaceAll, changedOnline }
    enum Choice { case mine, theirs, cancel }

    private weak var document: MarkdownDocument?
    private(set) var copy: WorkingCopy
    private let accounts: CloudAccounts
    /// The edit at which the text was what the service has. Nil if it was not.
    private var syncedEdit: Int?
    private var note: String?
    private(set) var isBusy = false { didSet { showStatus() } }
    private var isSendDue = false

    /// Replaced by the tests.
    static var ask: (Question, WorkingCopy, NSWindow) async -> Choice = askInSheet

    /// Documents being sent, which quitting waits for.
    private(set) static var sending = 0

    /// Nil for a document that is only on this Mac.
    init?(_ document: MarkdownDocument, accounts: CloudAccounts = .shared) {
        guard let file = document.fileURL, let editor = document.windowController?.editor,
              let copy = WorkingCopy(at: file, in: accounts.root) else { return nil }
        (self.document, self.copy, self.accounts) = (document, copy, accounts)
        if SignedAddresses.areSame(editor.text, copy.link.base) { syncedEdit = editor.editCount }
        showStatus()
    }

    private var editor: EditorView? { document?.windowController?.editor }
    var hasUnsentEdits: Bool { syncedEdit == nil || syncedEdit != editor?.editCount }

    func showStatus() {
        let name = copy.link.kind.name
        document?.windowController?.onlineStatus = if isBusy { "\(name) · Syncing…" } else if let note { "\(name) · \(note)" }
            else if hasUnsentEdits { "\(name) · Edited, ⌘S to send" } else { name }
    }

    /// Shows what others changed since the document was last open. Unsent edits stay, and sending them asks.
    func refresh() async {
        guard !isBusy else { return }
        isBusy = true
        note = nil
        do {
            let page = try await accounts.service(copy.link.kind).load(copy.link.id)
            if !hasUnsentEdits, editor?.isComposing == false, document?.isClosed == false { try await take(page.text) }
        } catch {
            note = "Couldn’t check for changes" // perhaps only offline; sending says more
        }
        finish()
    }

    /// The document stays until it is sent, even if its window closes.
    func startSending() {
        Task { [document] in
            await send()
            withExtendedLifetime(document) {}
        }
    }

    /// Sends the text as it is now. While that runs, another call makes it send once more.
    func send() async {
        guard !isBusy else { return isSendDue = true }
        isBusy = true
        note = nil
        Self.sending += 1
        defer { Self.sending -= 1 }
        do {
            try await sendNow()
        } catch {
            note = "Not sent"
            isSendDue = false
            if let document, !document.isClosed, let window = document.windowForSheet {
                document.presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
            } else {
                NSApp.presentError(error)
            }
        }
        finish()
    }

    private func finish() {
        isBusy = false
        guard isSendDue else { return }
        isSendDue = false
        startSending()
    }

    private func sendNow() async throws {
        let id = copy.link.id, service = try accounts.service(copy.link.kind)
        guard hasUnsentEdits else { return }
        let current = try await service.load(id).text
        if !SignedAddresses.areSame(current, copy.link.base), let text = editor?.text, !SignedAddresses.areSame(current, text) {
            switch await ask(.changedOnline) {
            case .mine: break
            case .theirs: return try await take(current)
            case .cancel: return
            }
        }
        if copy.link.kind == .googleDocs, !copy.link.mayReplaceAll {
            guard await ask(.replaceAll) == .mine else { return }
            copy.link.mayReplaceAll = true
        }
        guard let editor else { return }
        let text = editor.text, edit = editor.editCount
        try await service.save(text, to: id, over: current)
        // The service may write some things differently, or not have them at all. Showing that is honest, and it keeps
        // later edits small.
        let stored = try await service.load(id).text
        if editor.editCount == edit, document?.isClosed == false, !editor.isComposing {
            try await take(stored)
        } else {
            copy.link.base = stored
            try copy.storeLink()
        }
    }

    private func ask(_ question: Question) async -> Choice {
        guard let document, !document.isClosed, let window = document.windowForSheet else { return .cancel }
        return await Self.ask(question, copy, window)
    }

    /// Makes the service's text the document's, as an edit that can be undone. The file comes before the link: if Sting
    /// quits in between, the next save asks, rather than taking an old text for an edit.
    private func take(_ text: String) async throws {
        guard let document, let editor, let file = document.fileURL else { return }
        if text != editor.text {
            editor.keepingCaret { document.undoManager?.asOneStep { editor.update(to: text) } }
        }
        syncedEdit = editor.editCount
        guard text != copy.link.base || document.isDocumentEdited else { return }
        try await document.save(to: file, ofType: MarkdownDocument.typeName, for: .saveOperation)
        copy.link.base = text
        try copy.storeLink()
    }

    private static func askInSheet(_ question: Question, copy: WorkingCopy, window: NSWindow) async -> Choice {
        let alert = NSAlert(), name = copy.link.kind.name
        switch question {
        case .changedOnline:
            alert.messageText = "This document has changed in \(name)."
            alert.informativeText = "Sending yours replaces those changes. If you use the other version, Undo brings yours back."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Use Version from \(name)")
            alert.addButton(withTitle: "Send Mine").hasDestructiveAction = true
        case .replaceAll:
            alert.messageText = "Replace everything in this Google Doc?"
            alert.informativeText = "Google can’t change only part of a document from Markdown. Comments, suggestions, and formatting that Markdown doesn’t have may be lost. You can go back in Google Docs with File > Version history."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Replace").hasDestructiveAction = true
        }
        let answer = await alert.beginSheetModal(for: window)
        switch (question, answer) {
        case (.changedOnline, .alertSecondButtonReturn): return .theirs
        case (.changedOnline, .alertThirdButtonReturn), (.replaceAll, .alertSecondButtonReturn): return .mine
        default: return .cancel
        }
    }
}

extension EditorView {
    /// By line and column, for a change that rewrites much but moves little.
    func keepingCaret(_ change: () -> Void) {
        let range = textView.selectedRange(), line = index.line(at: range.location), column = range.location - index.start(of: line)
        change()
        guard !isComposing else { return }
        let now = min(line, index.count - 1), start = index.start(of: now)
        textView.setSelectedRange(NSRange(location: min(start + column, index.contentEnd(of: now)), length: 0))
    }
}
