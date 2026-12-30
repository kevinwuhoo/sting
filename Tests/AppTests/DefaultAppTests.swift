import AppKit
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import AppCore

/// None of these reach the real setting: `DefaultApps.system` is always a stand-in here.
@MainActor @Suite(.serialized) struct DefaultAppTests {
    /// The same on every Mac: one type with two extensions, and two that no app describes.
    nonisolated static let types = [
        MarkdownFileType(type: UTType(filenameExtension: "md")!, extensions: ["md", "markdown"]),
        MarkdownFileType(type: UTType(filenameExtension: "sting-test-mkd")!, extensions: ["mkd"]),
        MarkdownFileType(type: UTType(filenameExtension: "sting-test-mdx")!, extensions: ["mdx"]),
    ]

    /// A Mac of our own: which app opens which type, and what was asked of it.
    final class Fake: Sendable {
        let handlers = Mutex<[UTType: URL]>([:]), asked = Mutex<[UTType]>([])
        let problem: NSError?
        let own: URL

        init(own: URL = sting, _ apps: URL?..., problem: NSError? = nil) {
            (self.own, self.problem) = (own, problem)
            for (type, app) in zip(types, apps) { handlers.withLock { $0[type.type] = app } }
        }

        var apps: DefaultApps {
            DefaultApps(own: own, current: { type in self.handlers.withLock { $0[type] } }, set: { app, type in
                self.asked.withLock { $0.append(type) }
                if let problem = self.problem { throw problem }
                self.handlers.withLock { $0[type] = app }
            }, types: { types })
        }
    }

    nonisolated static let textEdit = URL(filePath: "/System/Applications/TextEdit.app"), sting = URL(filePath: "/nowhere/Sting.app")

    init() { Harness.startApp() }

    /// Opens Settings on that Mac and waits for the lines.
    func open(_ apps: DefaultApps) async throws -> SettingsWindow {
        let before = DefaultApps.system
        DefaultApps.system = apps
        defer { DefaultApps.system = before }
        let window = SettingsWindow()
        try await until { texts(window) != [" "] }
        return window
    }

    func texts(_ window: SettingsWindow) -> [String] { window.defaultApp.lines.map(\.label.stringValue) }
    func buttons(_ window: SettingsWindow) -> [NSButton] { window.defaultApp.lines.compactMap(\.button) }
    func hasNote(_ window: SettingsWindow) -> Bool { window.defaultApp.view.arrangedSubviews.contains { ($0 as? NSTextField)?.stringValue == "macOS will ask you to confirm." } }

    func until(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition() {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func saysWhichAppOpensEachKind() async throws {
        let window = try await open(Fake(Self.textEdit, nil, Self.sting).apps)
        #expect(texts(window) == ["Sting: .mdx", "TextEdit: .md, .markdown", "No app: .mkd"])
        #expect(window.defaultApp.lines.map { $0.button?.title } == [nil, "Use Sting", "Use Sting"] && hasNote(window))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(window.defaultApp.lines.allSatisfy { $0.label.frame.width >= $0.label.fittingSize.width }) // nothing is cut off
        #expect(buttons(window).first?.accessibilityLabel() == "Use Sting for .md and .markdown files")
    }

    @Test func thereIsNothingToClickWhenStingHasThemAll() async throws {
        let window = try await open(Fake(Self.sting, Self.sting, Self.sting).apps)
        #expect(texts(window) == ["Sting is the default app"] && buttons(window).isEmpty && !hasNote(window))
        #expect(window.defaultApp.lines[0].label.toolTip == ".md, .markdown, .mkd and .mdx")
    }

    @Test func oneKindNeedsNoListOfExtensions() async throws {
        let all = MarkdownFileType(type: Self.types[0].type, extensions: ["md", "markdown", "mdown", "mkd", "mdx"])
        for (app, text) in [(Self.textEdit, "TextEdit is the default app"), (nil, "No default app")] {
            var apps = Fake(app).apps
            apps.types = { [all] }
            let window = try await open(apps)
            #expect(texts(window) == [text] && buttons(window).count == 1 && hasNote(window))
        }
    }

    @Test func oneClickChangesOneTypeOnly() async throws {
        let mac = Fake(Self.textEdit, Self.textEdit, Self.textEdit), window = try await open(mac.apps), all = buttons(window)
        #expect(all.count == 3 && mac.asked.withLock { $0.isEmpty })
        all[1].performClick(nil)
        #expect(all.allSatisfy { !$0.isEnabled }) // one question at a time
        try await until { texts(window) == ["Sting: .mkd", "TextEdit: .md, .markdown", "TextEdit: .mdx"] }
        #expect(mac.asked.withLock { $0 } == [Self.types[1].type])
        #expect(buttons(window).count == 2 && buttons(window).allSatisfy(\.isEnabled))
        for left in [1, 0] {
            buttons(window)[0].performClick(nil)
            try await until { buttons(window).count == left }
        }
        #expect(texts(window) == ["Sting is the default app"] && mac.asked.withLock { $0.count } == 3)
    }

    @Test func theWindowIsAsTallAsItsLines() async throws {
        let mac = Fake(Self.textEdit, Self.textEdit, Self.textEdit), window = try await open(mac.apps)
        let tall = window.frame
        for type in Self.types { mac.handlers.withLock { $0[type.type] = Self.sting } }
        window.becomeKey()
        try await until { buttons(window).isEmpty }
        #expect(window.frame.height < tall.height && window.frame.maxY == tall.maxY && window.contentView?.fittingSize.height == window.contentView?.frame.height)
    }

    @Test func anErrorIsShownAndTheLinesStayTrue() async throws {
        let mac = Fake(Self.textEdit, Self.textEdit, Self.textEdit, problem: NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "The disk is asleep."]))
        let window = try await open(mac.apps), before = texts(window), button = buttons(window)[0]
        window.orderFrontRegardless()
        defer { window.close() }
        button.sendAction(button.action, to: button.target) // a click in a visible window is animated, and the end of that stops the run loop here
        try await until { window.attachedSheet != nil }
        let sheet = try #require(window.attachedSheet)
        func text(_ view: NSView) -> [String] { ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(text) }
        let shown = text(sheet.contentView!).joined(separator: "\n")
        window.endSheet(sheet)
        #expect(shown.contains("Sting could not be made the default app for .md and .markdown files.") && shown.contains("The disk is asleep."))
        #expect(texts(window) == before && button.isEnabled && mac.asked.withLock { $0.count } == 1)
    }

    @Test(arguments: [NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError), NSError(domain: NSOSStatusErrorDomain, code: -128)])
    func sayingNoToMacOSIsNotAnError(answer: NSError) async throws {
        let mac = Fake(Self.textEdit, Self.sting, Self.sting, problem: answer), window = try await open(mac.apps), button = buttons(window)[0]
        button.performClick(nil)
        #expect(!button.isEnabled)
        try await until { button.isEnabled }
        #expect(window.attachedSheet == nil && texts(window).last == "TextEdit: .md, .markdown" && mac.asked.withLock { $0.count } == 1)
    }

    @Test func aChangeInFinderShowsWhenTheWindowIsUsedAgain() async throws {
        let mac = Fake(Self.sting, Self.sting, Self.sting), window = try await open(mac.apps)
        mac.handlers.withLock { $0[Self.types[2].type] = Self.textEdit }
        window.becomeKey()
        try await until { texts(window) == ["Sting: .md, .markdown, .mkd", "TextEdit: .mdx"] }
        #expect(buttons(window).count == 1)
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
        var apps = Fake(Self.textEdit, Self.textEdit, nil).apps
        apps.own = nil
        let window = try await open(apps)
        #expect(texts(window) == ["TextEdit: .md, .markdown", "TextEdit: .mkd", "No app: .mdx"] && buttons(window).isEmpty && !hasNote(window))
    }

    @Test func extensionsOfOneTypeAreOneKind() throws {
        let markdown = try #require(UTType(filenameExtension: "md"))
        #expect(MarkdownFileType.all { _ in markdown } == [MarkdownFileType(type: markdown, extensions: ["md", "markdown", "mdown", "mkd", "mdx"])])
    }

    /// STING_SHOTS=folder saves a picture of the window in each state.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["STING_SHOTS"] != nil)) func pictures() async throws {
        let folder = ProcessInfo.processInfo.environment["STING_SHOTS"]!
        for (name, mac) in [("others", Fake(Self.textEdit, Self.textEdit, nil)), ("long", Fake(URL(filePath: "/nowhere/Microsoft Word.app"), Self.sting, nil)), ("some", Fake(Self.sting, Self.sting, Self.textEdit)), ("all", Fake(Self.sting, Self.sting, Self.sting))] {
            let window = try await open(mac.apps), view = try #require(window.contentView)
            window.appearance = NSAppearance(named: .aqua)
            window.orderFrontRegardless()
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(200))
            let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(filePath: folder + "/settings-\(name).png"))
            print(name, view.bounds.size)
        }
    }

    @Test func typesThatHoldOtherFilesAreLeftAlone() throws {
        let markdown = try #require(UTType("net.daringfireball.markdown") ?? UTType(filenameExtension: "md")), made = try #require(UTType(filenameExtension: "sting-test"))
        let found = MarkdownFileType.all { ["md": markdown, "markdown": markdown, "mdown": .plainText, "mkd": made, "mdx": .javaScript][$0] }
        #expect(found == [MarkdownFileType(type: markdown, extensions: ["md", "markdown"]), MarkdownFileType(type: made, extensions: ["mkd"])])
    }
}
