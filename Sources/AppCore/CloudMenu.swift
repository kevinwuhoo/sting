import AppKit
import CloudDocuments

/// File > Notion and File > Google Docs. An item's tag says which.
@MainActor final class CloudMenu: NSObject, NSMenuItemValidation {
    static let shared = CloudMenu()

    private var accounts: CloudAccounts { .shared }
    private var signIn: Task<Void, Never>?
    private var picker: NotionPicker?
    var openInBrowser: (URL) -> Void = { NSWorkspace.shared.open($0) } // replaced by the tests

    func items() -> [NSMenuItem] {
        CloudAccounts.available.map { kind in
            let item = NSMenuItem(title: kind.name, action: nil, keyEquivalent: ""), menu = NSMenu(title: kind.name)
            let what = kind == .notion ? "Page" : "Document"
            func add(_ title: String, _ action: Selector) {
                let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
                item.target = self
                item.tag = CloudKind.allCases.firstIndex(of: kind)!
            }
            add("Open \(what)…", #selector(openPage))
            add("New \(what)…", #selector(newPage))
            add("Send a Copy to \(kind.name)…", #selector(sendCopy))
            add("Show in Browser", #selector(showInBrowser))
            menu.addItem(.separator())
            add("Disconnect", #selector(disconnect))
            item.submenu = menu
            return item
        }
    }

    private func kind(_ sender: Any?) -> CloudKind { CloudKind.allCases[(sender as? NSMenuItem)?.tag ?? 0] }
    private var document: MarkdownDocument? { NSDocumentController.shared.currentDocument as? MarkdownDocument }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(sendCopy): document != nil
        case #selector(showInBrowser): document?.cloud?.copy.link.kind == kind(item) && document?.cloud?.copy.link.address != nil
        default: true // asking the keychain can bring up a window, so not here
        }
    }

    // MARK: Commands

    @objc private func openPage(_ sender: Any?) {
        switch kind(sender) {
        case .googleDocs: signInToGoogle(picking: true) { for id in $0 { await self.open(id, in: .googleDocs) } }
        case .notion: whenConnected(to: .notion) {
            guard let notion = try self.accounts.service(.notion) as? Notion else { return }
            let picker = self.picker ?? NotionPicker()
            self.picker = picker
            picker.show(notion) { id in Task { await self.open(id, in: .notion) } }
        }
        }
    }

    @objc private func newPage(_ sender: Any?) {
        let kind = kind(sender)
        whenConnected(to: kind) {
            guard let title = self.askForTitle("New \(kind.name) document", suggesting: "", button: "Create") else { return }
            try await self.create(title: title, text: "", in: kind)
        }
    }

    @objc private func sendCopy(_ sender: Any?) {
        let kind = kind(sender)
        guard let document, let text = document.windowController?.editor.text else { return }
        whenConnected(to: kind) {
            guard let title = self.askForTitle("Send a copy to \(kind.name)", suggesting: document.exportName, button: "Send") else { return }
            try await self.create(title: title, text: text, in: kind)
        }
    }

    @objc private func showInBrowser(_ sender: Any?) { document?.cloud?.copy.link.address.map(openInBrowser) }

    @objc private func disconnect(_ sender: Any?) {
        let kind = kind(sender), alert = NSAlert()
        alert.messageText = "Disconnect from \(kind.name)?"
        alert.informativeText = "Sting deletes its access from your keychain. Copies of documents you opened stay on this Mac. To withdraw the access itself, use the settings of your \(kind == .notion ? "Notion" : "Google") account."
        alert.addButton(withTitle: "Disconnect")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do { try accounts.disconnect(kind) } catch { NSApp.presentError(error) }
    }

    // MARK: Documents

    /// A document that was open before keeps its working copy, which may have edits that were never sent. It catches up
    /// by itself when it opens.
    func open(_ id: String, in kind: CloudKind) async {
        do {
            if let copy = WorkingCopy(of: kind, id: id, in: accounts.root) { return try await show(copy) }
            let page = try await accounts.service(kind).load(id)
            try await show(WorkingCopy(of: page, kind: kind, stored: page.text, mayReplaceAll: false, in: accounts.root))
        } catch { NSApp.presentError(error) }
    }

    func create(title: String, text: String, in kind: CloudKind) async throws {
        let service = try accounts.service(kind)
        let page = try await service.create(title: title, text: text)
        let stored = try await service.load(page.id).text
        try await show(WorkingCopy(of: page, kind: kind, stored: stored, mayReplaceAll: true, in: accounts.root))
    }

    private func show(_ copy: WorkingCopy) async throws {
        _ = try await NSDocumentController.shared.openDocument(withContentsOf: copy.file, display: true)
    }

    // MARK: Connecting

    private func whenConnected(to kind: CloudKind, _ work: @escaping @MainActor () async throws -> Void) {
        let run = { @MainActor in
            do { try await work() } catch { NSApp.presentError(error) }
        }
        if accounts.isConnected(kind) { Task { await run() } }
        else if kind == .googleDocs { signInToGoogle(picking: false) { _ in await run() } }
        else { Task { if await connectToNotion() { await run() } } }
    }

    private func connectToNotion() async -> Bool {
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = "Personal access token"
        while true {
            let alert = NSAlert()
            alert.messageText = "Connect to Notion"
            alert.informativeText = "Sting needs a personal access token, which you make on Notion’s website. With it, Sting can open and change the pages that you can. It is kept in your keychain and sent only to Notion."
            alert.accessoryView = field
            alert.addButton(withTitle: "Connect")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Get a Token…")
            alert.window.initialFirstResponder = field
            switch alert.runModal() {
            case .alertThirdButtonReturn: openInBrowser(Notion.tokenPage)
            case .alertFirstButtonReturn:
                let token = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !token.isEmpty else { continue }
                do {
                    _ = try await Notion(token: token).search("") // does it work?
                    try accounts.connect(.notion, with: Data(token.utf8))
                    return true
                } catch { NSApp.presentError(error) }
            default: return false
            }
        }
    }

    /// Goes on when the browser comes back, or gives up after ten minutes or when another one starts.
    private func signInToGoogle(picking: Bool, then work: @escaping @MainActor ([String]) async -> Void) {
        guard let client = CloudAccounts.googleClient else { return }
        signIn?.cancel()
        signIn = Task {
            let limit = Task { [signIn] in try await Task.sleep(for: .seconds(600)); signIn?.cancel() }
            defer { limit.cancel() }
            do {
                let google = GoogleSignIn(client: client), visits = Visits()
                let answer = try await LocalAnswer().wait { redirect in
                    let visit = google.visit(redirect: redirect, picking: picking)
                    visits.current = visit
                    Task { @MainActor in self.openInBrowser(visit.address) }
                } read: { path in visits.current.flatMap { google.answer(in: path, to: $0) } }
                guard case .granted(let code, let picked) = answer, let visit = visits.current else { return }
                try accounts.connect(.googleDocs, with: JSONEncoder().encode(try await google.access(for: code, from: visit)))
                NSApp.activate()
                await work(picked)
            } catch is CancellationError {
            } catch { NSApp.presentError(error) }
        }
    }

    /// Both closures run on the listener's queue, one after the other.
    private final class Visits: @unchecked Sendable { var current: GoogleSignIn.Visit? }

    private func askForTitle(_ message: String, suggesting title: String, button: String) -> String? {
        let alert = NSAlert(), field = NSTextField(string: title)
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        field.placeholderString = "Title"
        alert.messageText = message
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let new = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return new.isEmpty ? "Untitled" : new
    }
}
