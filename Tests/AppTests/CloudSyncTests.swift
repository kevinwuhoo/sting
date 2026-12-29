import AppKit
import CloudDocuments
import Synchronization
import Testing
@testable import AppCore

/// Has one page, and tidies what it is given, as the real ones do.
private final class FakeService: CloudService {
    struct State { var text: String, saves = 0, isDown = false, pause = Duration.zero }
    let state: Mutex<State>
    init(_ text: String) { state = Mutex(State(text: text)) }
    var text: String { get { state.withLock { $0.text } } set { state.withLock { $0.text = newValue } } }
    var saves: Int { state.withLock { $0.saves } }

    func load(_ id: String) async throws -> CloudPage {
        try state.withLock { if $0.isDown { throw URLError(.notConnectedToInternet) } }
        return CloudPage(id: id, title: "Page", text: text)
    }
    func create(title: String, text: String) async throws -> CloudPage { self.text = tidy(text); return CloudPage(id: "new", title: title, text: text) }
    func save(_ text: String, to id: String, over current: String) async throws {
        try await Task.sleep(for: state.withLock { $0.pause })
        state.withLock { $0.text = tidy(text); $0.saves += 1 }
    }
    private func tidy(_ text: String) -> String { text.replacing("* ", with: "- ") }
}

@MainActor @Suite(.serialized) struct CloudSyncTests {
    /// A document open in a window, whose service has `online` by then.
    private func open(_ text: String, online: String? = nil, kind: CloudKind = .notion, edited: String? = nil) async throws -> (Harness, FakeService) {
        let service = FakeService(online ?? text), root = try temporaryFolder()
        CloudAccounts.shared = CloudAccounts(root: root, services: [kind: service])
        CloudSync.ask = { question, _, _ in Issue.record("asked \(question)"); return .cancel }
        let copy = try WorkingCopy(of: CloudPage(id: "1", title: "Page", text: text), kind: kind, stored: text, mayReplaceAll: false, in: root)
        if let edited { try Data(edited.utf8).write(to: copy.file) }
        let h = try await Harness(contentsOf: copy.file)
        try await h.until("refreshed") { h.document.cloud?.isBusy == false }
        return (h, service)
    }

    private func close(_ h: Harness) {
        h.close()
        try? FileManager.default.removeItem(at: CloudAccounts.shared.root)
    }

    private func subtitle(_ h: Harness) -> String { h.controller.window!.subtitle }
    private func onDisk(_ h: Harness) throws -> String { try String(contentsOf: h.document.fileURL!, encoding: .utf8) }

    @Test func savingSendsAndAutosavingDoesNot() async throws {
        let (h, service) = try await open("one\n")
        defer { close(h) }
        #expect(subtitle(h) == "Notion")
        h.select(3)
        h.type(" more")
        try await h.until("marked") { subtitle(h) == "Notion · Edited, ⌘S to send" }
        try await h.document.autosave(withImplicitCancellability: false)
        #expect(try onDisk(h) == "one more\n")
        #expect(service.saves == 0)
        h.document.save(nil)
        try await h.until("sent") { service.text == "one more\n" && subtitle(h) == "Notion" }
        h.document.save(nil) // nothing new
        try await Task.sleep(for: .milliseconds(100))
        #expect(service.saves == 1)
    }

    @Test func theTextBecomesWhatTheServiceStoredAndUndoBringsItBack() async throws {
        let (h, service) = try await open("- a\n")
        defer { close(h) }
        h.select(4)
        h.type("* b\n")
        h.select(6)
        h.document.save(nil)
        try await h.until("sent") { service.saves == 1 && h.document.cloud?.isBusy == false }
        #expect(h.editor.text == "- a\n- b\n" && h.editor.textView.selectedRange().location == 6)
        #expect(try onDisk(h) == "- a\n- b\n")
        #expect(h.document.cloud?.hasUnsentEdits == false)
        h.document.undoManager?.undo()
        #expect(h.editor.text == "- a\n* b\n" && h.document.cloud?.hasUnsentEdits == true)
    }

    @Test func changesMadeOnlineAppearOnOpening() async throws {
        let (h, _) = try await open("one\n", online: "two\n")
        defer { close(h) }
        #expect(h.editor.text == "two\n" && subtitle(h) == "Notion")
        #expect(try onDisk(h) == "two\n")
        #expect(h.document.cloud?.copy.link.base == "two\n")
    }

    @Test func unsentEditsSurviveAndSendingAsks() async throws {
        let (h, service) = try await open("one\n", online: "theirs\n", edited: "mine\n")
        defer { close(h) }
        #expect(h.editor.text == "mine\n" && h.document.cloud?.hasUnsentEdits == true)
        var questions: [CloudSync.Question] = [], choice = CloudSync.Choice.cancel
        CloudSync.ask = { question, _, _ in questions.append(question); return choice }
        await h.document.cloud?.send()
        #expect(service.text == "theirs\n" && h.editor.text == "mine\n" && h.document.cloud?.hasUnsentEdits == true)
        choice = .theirs
        await h.document.cloud?.send()
        #expect(service.saves == 0 && h.editor.text == "theirs\n" && h.document.cloud?.hasUnsentEdits == false)
        h.document.undoManager?.undo()
        #expect(h.editor.text == "mine\n")
        service.text = "theirs again\n"
        choice = .mine
        await h.document.cloud?.send()
        #expect(service.text == "mine\n" && questions == [.changedOnline, .changedOnline, .changedOnline])
    }

    @Test func replacingAGoogleDocAsksOnce() async throws {
        let (h, service) = try await open("one\n", kind: .googleDocs)
        defer { close(h) }
        var questions: [CloudSync.Question] = [], choice = CloudSync.Choice.cancel
        CloudSync.ask = { question, _, _ in questions.append(question); return choice }
        h.type("a ")
        await h.document.cloud?.send()
        #expect(service.saves == 0 && h.document.cloud?.hasUnsentEdits == true)
        choice = .mine
        await h.document.cloud?.send()
        h.type("b ")
        await h.document.cloud?.send()
        #expect(service.saves == 2 && questions == [.replaceAll, .replaceAll])
    }

    @Test func typingWhileSendingIsKept() async throws {
        let (h, service) = try await open("one\n")
        defer { close(h) }
        service.state.withLock { $0.pause = .milliseconds(150) }
        h.type("* a ")
        h.document.save(nil)
        try await Task.sleep(for: .milliseconds(60))
        h.type("b ")
        try await h.until("sent") { service.saves == 1 && h.document.cloud?.isBusy == false }
        #expect(h.editor.text == "* a b one\n" && h.document.cloud?.hasUnsentEdits == true)
    }

    @Test func closingTheWindowDoesNotStopSending() async throws {
        let (h, service) = try await open("one\n")
        service.state.withLock { $0.pause = .milliseconds(150) }
        h.type("last ")
        h.document.save(nil)
        try await Task.sleep(for: .milliseconds(60))
        #expect(CloudSync.sending == 1)
        h.close()
        try await h.until("sent") { service.text == "last one\n" && CloudSync.sending == 0 }
        try FileManager.default.removeItem(at: CloudAccounts.shared.root)
    }

    @Test func offlineTheDocumentStillOpens() async throws {
        let (h, service) = try await open("one\n")
        defer { close(h) }
        service.state.withLock { $0.isDown = true }
        await h.document.cloud?.refresh()
        #expect(subtitle(h) == "Notion · Couldn’t check for changes" && h.editor.text == "one\n")
    }

    @Test func onlyWorkingCopiesAreOnline() async throws {
        let (h, _) = try await open("one\n")
        defer { close(h) }
        let rename = NSMenuItem(title: "", action: #selector(NSDocument.rename(_:)), keyEquivalent: "")
        #expect(!h.document.validateUserInterfaceItem(rename))
        let other = try await Harness("local")
        defer { other.close() }
        #expect(other.document.cloud == nil && subtitle(other) == "")
    }

    @Test func aNewDocumentOpensWithWhatTheServiceStored() async throws {
        Harness.startApp()
        let service = FakeService(""), root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        CloudAccounts.shared = CloudAccounts(root: root, services: [.notion: service])
        try await CloudMenu.shared.create(title: "Plan", text: "* a\n", in: .notion)
        let document = try #require(NSDocumentController.shared.documents.compactMap { $0 as? MarkdownDocument }.first { $0.cloud != nil })
        defer { document.close() }
        #expect(document.windowController?.editor.text == "- a\n" && document.fileURL?.lastPathComponent == "Plan.md")
        #expect(document.cloud?.copy.link.mayReplaceAll == true)
    }

    @Test func aPageCanBeChosenWithTheKeyboard() async throws {
        Harness.startApp()
        let body = #"{"results":[{"object":"page","id":"a","properties":{"t":{"type":"title","title":[{"plain_text":"Weekly plan"}]}}},{"object":"page","id":"b","properties":{"t":{"type":"title","title":[{"plain_text":"A very long title that goes on and on, further than this window is wide, so it has to be cut off"}]}}}]}"#
        let notion = Notion(token: "t", transport: Transport { (Data(body.utf8), HTTPURLResponse(url: $0.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!) })
        let picker = NotionPicker()
        var opened: String?
        picker.show(notion) { opened = $0 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(picker.pages.count == 2 && picker.table.selectedRow == 0)
        let content = picker.window.contentView!, button = try #require(content.subviews.compactMap { $0 as? NSButton }.first { $0.title == "Open" })
        #expect(button.isEnabled && button.frame.width > 40 && content.bounds.contains(button.frame), "\(button.frame)")
        _ = picker.control(picker.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.moveDown(_:)))
        NSApp.sendAction(picker.table.doubleAction!, to: picker.table.target, from: nil)
        #expect(opened == "b" && !picker.window.isVisible)
    }

    @Test func theFileMenuOffersNotion() throws {
        let file = try #require(MainMenu.make(recents: AppDelegate()).items.first { $0.submenu?.title == "File" }?.submenu)
        let notion = try #require(file.item(withTitle: "Notion")?.submenu)
        #expect(notion.items.map(\.title) == ["Open Page…", "New Page…", "Send a Copy to Notion…", "Show in Browser", "", "Disconnect"])
        #expect(file.item(withTitle: "Google Docs") == nil) // no client ID in the tests
    }
}
