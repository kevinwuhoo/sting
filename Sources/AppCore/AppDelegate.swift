import AppKit
import UniformTypeIdentifiers

/// Every file opens as Markdown, with or without an app bundle to declare document types.
final class DocumentController: NSDocumentController {
    override var defaultType: String? { MarkdownDocument.typeName }
    override var documentClassNames: [String] { ["MarkdownDocument"] }
    override func documentClass(forType typeName: String) -> AnyClass? { MarkdownDocument.self }
    override func typeForContents(of url: URL) throws -> String { MarkdownDocument.typeName }

    // AppKit cannot save through a symbolic link, so open what it points to.
    override func openDocument(withContentsOf url: URL, display: Bool, completionHandler: @escaping (NSDocument?, Bool, (any Error)?) -> Void) {
        if ToolRequests.take(url) { return completionHandler(nil, true, nil) }
        let url = url.resolvingSymlinksInPath()
        guard !isFolder(url) else { return openFolder(url, display: display, completionHandler) }
        super.openDocument(withContentsOf: url, display: display, completionHandler: completionHandler)
    }

    /// Asks the disk, because an address does not always end in a slash. AppKit is about to read there anyway.
    private func isFolder(_ url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    private func openFolder(_ url: URL, display: Bool, _ completionHandler: @escaping (NSDocument?, Bool, (any Error)?) -> Void) {
        Task {
            do { completionHandler(try await WindowFolder.open(url, display: display), false, nil) } catch { completionHandler(nil, false, error) }
        }
    }

    override func reopenDocument(for url: URL?, withContentsOf contents: URL, display: Bool, completionHandler: @escaping (NSDocument?, Bool, (any Error)?) -> Void) {
        // Two addresses that differ say that the contents are an autosaved copy, which AppKit deletes after a save. So
        // the file's own must stay the same as the other.
        let file = url?.resolvingSymlinksInPath(), isCopy = url?.path != contents.path
        super.reopenDocument(for: file, withContentsOf: isCopy ? contents : file ?? contents, display: display, completionHandler: completionHandler)
    }

    override func beginOpenPanel(_ panel: NSOpenPanel, forTypes types: [String]?, completionHandler: @escaping (Int) -> Void) {
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.text] + ["md", "markdown", "mdx", "mdown", "mkd"].compactMap { UTType(filenameExtension: $0) }
        super.beginOpenPanel(panel, forTypes: nil, completionHandler: completionHandler)
    }
}

@MainActor public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    public static func run() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(LaunchTrace.isOn ? .prohibited : .regular) // a benchmark must not take the keyboard
        withExtendedLifetime(delegate) { app.run() }
    }

    public func applicationWillFinishLaunching(_ notification: Notification) {
        _ = DocumentController() // the first one created becomes the shared controller
        ToolRequests.listen()
        Appearance.apply()
        NSApp.mainMenu = MainMenu.make(recents: self, updater: Updater.shared)
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        if !LaunchTrace.isOn {
            NSApp.activate()
            Updater.shared?.startSoon()
        }
        LaunchTrace.reportWhenReady()
    }

    public func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    public func applicationWillTerminate(_ notification: Notification) {
        for case let document as MarkdownDocument in NSDocumentController.shared.documents { document.storePosition(); document.releaseWaitingTools() }
    }

    @objc func showSettings(_ sender: Any?) { SettingsWindow.show() }
    @objc func quickOpen(_ sender: Any?) { QuickOpen.toggle(over: NSApp.mainWindow) }

    // MARK: The `sting` command

    @objc func installCommandLineTool(_ sender: Any?) { Task { await ToolInstaller.run() } }

    // MARK: Help

    var openInBrowser: (URL) -> Void = { NSWorkspace.shared.open($0) } // replaced by the tests

    @objc func openUserGuide(_ sender: Any?) { openInBrowser(URL(string: "https://sting.kevinformatics.com")!) }
    @objc func openSettingsGuide(_ sender: Any?) { openInBrowser(URL(string: "https://sting.kevinformatics.com/guides/settings/")!) }

    // MARK: Open Recent

    public func menuNeedsUpdate(_ menu: NSMenu) {
        let controller = NSDocumentController.shared
        menu.items = controller.recentDocumentURLs.map { url in
            let item = NSMenuItem(title: url.lastPathComponent, action: #selector(openRecent), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            item.toolTip = url.path(percentEncoded: false)
            return item
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: "Clear Menu", action: #selector(NSDocumentController.clearRecentDocuments), keyEquivalent: "")
    }

    @objc private func openRecent(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL else { return }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
            if let error { NSApp.presentError(error) }
        }
    }
}

/// With STING_TRACE_LAUNCH set, prints how long launch took and quits. Used by the benchmarks.
@MainActor enum LaunchTrace {
    static let isOn = ProcessInfo.processInfo.environment["STING_TRACE_LAUNCH"] != nil
    private static var windowDrawn: Double?

    static func windowWasDrawn() { if windowDrawn == nil { windowDrawn = sinceProcessStart() } }

    static func reportWhenReady() {
        guard isOn else { return }
        Task {
            @MainActor func isReady(_ window: NSWindow) -> Bool {
                guard let controller = window.windowController as? DocumentWindowController else { return false }
                return controller.pipeline?.shownGeneration ?? -1 >= 0 || controller.layout == .editor && windowDrawn != nil // which has no preview
            }
            while !NSApp.windows.contains(where: isReady) { try? await Task.sleep(for: .milliseconds(1)) }
            let ready = sinceProcessStart()
            print("launch editor=\(windowDrawn ?? 0) screen=\(firstScreenDrawn ?? ready) preview=\(ready)")
            exit(0)
        }
    }

    private static var firstScreenDrawn: Double?
    static func firstScreenWasDrawn() { if firstScreenDrawn == nil { firstScreenDrawn = sinceProcessStart() } }

    private static func sinceProcessStart() -> Double {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&query, 4, &info, &size, nil, 0)
        let start = info.kp_proc.p_starttime
        return (Date().timeIntervalSince1970 - Double(start.tv_sec) - Double(start.tv_usec) / 1e6) * 1000
    }
}
