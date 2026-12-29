import AppKit
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import AppCore

/// None of these reach the real setting: `DefaultApps.system` is always a stand-in here.
@MainActor @Suite(.serialized) struct DefaultAppTests {
    /// A Mac of our own: which app opens which type, and what was asked of it.
    final class Fake: Sendable {
        let handlers = Mutex<[UTType: URL]>([:]), asked = Mutex<[UTType]>([])
        let problems: [UTType: NSError]
        let own: URL

        init(own: URL, _ app: URL? = nil, problems: [UTType: NSError] = [:]) {
            (self.own, self.problems) = (own, problems)
            for type in MarkdownFileType.all() { handlers.withLock { $0[type.type] = app } }
        }

        var apps: DefaultApps {
            DefaultApps(own: own, current: { type in self.handlers.withLock { $0[type] } }, set: { app, type in
                self.asked.withLock { $0.append(type) }
                if let problem = self.problems[type] { throw problem }
                self.handlers.withLock { $0[type] = app }
            })
        }
    }

    static let textEdit = URL(filePath: "/System/Applications/TextEdit.app"), sting = URL(filePath: "/nowhere/Sting.app")
    let types = MarkdownFileType.all()

    init() { Harness.startApp() }

    /// Opens Settings on that Mac and waits for the row.
    func open(_ apps: DefaultApps) async throws -> SettingsWindow {
        let before = DefaultApps.system
        DefaultApps.system = apps
        defer { DefaultApps.system = before }
        let window = SettingsWindow()
        try await until { !window.defaultApp.label.stringValue.isEmpty }
        return window
    }

    func until(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition() {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func saysWhichAppOpensMarkdownFiles() async throws {
        var row = try await open(Fake(own: Self.sting, Self.textEdit).apps).defaultApp
        #expect(row.label.stringValue == "TextEdit is the default app" && row.button.isEnabled)
        row = try await open(Fake(own: Self.sting, Self.sting).apps).defaultApp
        #expect(row.label.stringValue == "Sting is the default app" && !row.button.isEnabled)
        row = try await open(Fake(own: Self.sting).apps).defaultApp
        #expect(row.label.stringValue == "No default app" && row.button.isEnabled)
    }

    @Test func theButtonTakesEveryMarkdownTypeAndNoOther() async throws {
        let mac = Fake(own: Self.sting, Self.textEdit), row = try await open(mac.apps).defaultApp
        row.button.performClick(nil)
        #expect(!row.button.isEnabled) // one click is one request
        try await until { row.label.stringValue == "Sting is the default app" }
        let asked = mac.asked.withLock { $0 }
        #expect(asked == types.map(\.type) && !asked.contains(.plainText))
        #expect(asked.first == UTType(filenameExtension: "md"))
        #expect(!row.button.isEnabled)
    }

    @Test func whatStingOpensAlreadyIsNotAskedForAgain() async throws {
        let mac = Fake(own: Self.sting, Self.textEdit)
        mac.handlers.withLock { $0[types[0].type] = Self.sting }
        let row = try await open(mac.apps).defaultApp
        guard types.count > 1 else { return } // on a Mac where all extensions have one type
        #expect(row.label.stringValue.hasPrefix("Sting opens all but .") && row.button.isEnabled)
        row.button.performClick(nil)
        try await until { row.label.stringValue == "Sting is the default app" }
        #expect(mac.asked.withLock { $0 } == types.dropFirst().map(\.type))
    }

    @Test func anErrorIsShownAndTheRowStaysTrue() async throws {
        let mac = Fake(own: Self.sting, Self.textEdit, problems: [types[0].type: NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "The disk is asleep."])])
        let window = try await open(mac.apps), row = window.defaultApp
        window.orderFrontRegardless()
        defer { window.close() }
        row.button.sendAction(row.button.action, to: row.button.target) // a click in a visible window is animated, and the end of that stops the run loop here
        try await until { window.attachedSheet != nil }
        let sheet = try #require(window.attachedSheet)
        func text(_ view: NSView) -> [String] { ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(text) }
        let shown = text(sheet.contentView!).joined(separator: "\n")
        window.endSheet(sheet)
        try await until { row.button.isEnabled }
        #expect(shown.contains("Sting could not be made the default app for .md") && shown.contains("The disk is asleep."))
        #expect(row.label.stringValue == "TextEdit is the default app")
        #expect(mac.asked.withLock { $0.count } == 1) // it does not go on to the rest
    }

    @Test(arguments: [NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError), NSError(domain: NSOSStatusErrorDomain, code: -128)])
    func sayingNoToMacOSIsNotAnError(answer: NSError) async throws {
        let mac = Fake(own: Self.sting, Self.textEdit, problems: [types[0].type: answer]), window = try await open(mac.apps), row = window.defaultApp
        row.button.performClick(nil)
        try await until { row.button.isEnabled }
        #expect(window.attachedSheet == nil && row.label.stringValue == "TextEdit is the default app" && mac.asked.withLock { $0.count } == 1)
    }

    @Test func aChangeInFinderShowsWhenTheWindowIsUsedAgain() async throws {
        let mac = Fake(own: Self.sting, Self.textEdit), window = try await open(mac.apps)
        for type in types { mac.handlers.withLock { $0[type.type] = Self.sting } }
        window.becomeKey()
        try await until { window.defaultApp.label.stringValue == "Sting is the default app" }
    }

    @Test func anotherCopyOfStingIsSting() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let copies = try ["a/Sting.app", "b/Sting.app"].map { path in
            let app = folder.appending(path: path), contents = app.appending(path: "Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "test.sting"], format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
            return app
        }
        let apps = Fake(own: copies[0]).apps
        #expect(apps.isOwn(copies[0]) && apps.isOwn(copies[1]) && !apps.isOwn(Self.textEdit))
    }

    @Test func withoutAnAppBundleThereIsNothingToChoose() async throws {
        var apps = Fake(own: Self.sting, Self.textEdit).apps
        apps.own = nil
        let row = try await open(apps).defaultApp
        #expect(row.label.stringValue == "TextEdit is the default app" && !row.button.isEnabled)
    }

    @Test func typesThatHoldOtherFilesAreLeftAlone() throws {
        let markdown = try #require(UTType("net.daringfireball.markdown") ?? UTType(filenameExtension: "md")), made = try #require(UTType(filenameExtension: "sting-test"))
        let found = MarkdownFileType.all { ["md": markdown, "markdown": markdown, "mdown": .plainText, "mkd": made, "mdx": .javaScript][$0] }
        #expect(found == [MarkdownFileType(type: markdown, extensions: ["md", "markdown"]), MarkdownFileType(type: made, extensions: ["mkd"])])
    }
}
