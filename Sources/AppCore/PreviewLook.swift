import AppKit
import PreviewCore
import UniformTypeIdentifiers

/// The theme and the user's own CSS, for every preview, for paper and for exported pages.
@MainActor enum PreviewLook {
    private static let key = "previewTheme"

    static var theme: PreviewStyle.Theme {
        get { SourceTextView.defaults.string(forKey: key).flatMap(PreviewStyle.Theme.init) ?? .github }
        set {
            SourceTextView.defaults.set(newValue.rawValue, forKey: key)
            apply()
        }
    }

    /// Without the user's CSS while that is being read. Then `apply` follows, usually before there is a page to show:
    /// WebKit takes far longer to start.
    static var current: PreviewStyle { PreviewStyle(theme: theme, own: StyleFile.current?.css) }

    /// For a page that is made only once. Does not wait for ever, as the file may be on a server that is gone.
    static func loaded() async -> PreviewStyle {
        for _ in 0..<300 where StyleFile.current?.isRead == false { try? await Task.sleep(for: .milliseconds(10)) }
        return current
    }

    /// Changes all windows, also those in the background and in other tabs.
    static func apply() {
        for window in NSApplication.shared.windows { (window.windowController as? DocumentWindowController)?.applyPreviewStyle() }
    }
}

/// The user's own style sheet. It is read away from the main thread, when the first preview is made, and again
/// whenever it changes.
@MainActor final class StyleFile {
    nonisolated static let maxSize = 1_000_000
    private static let key = "previewStyleFile"

    /// Nil if the user has chosen none.
    static var current = saved() {
        didSet {
            if let file = current { SourceTextView.defaults.set(file.stored, forKey: key) } else { SourceTextView.defaults.removeObject(forKey: key) }
            PreviewLook.apply()
        }
    }

    static func saved() -> StyleFile? {
        guard let stored = SourceTextView.defaults.dictionary(forKey: key), let name = stored["name"] as? String, let bookmark = stored["bookmark"] as? Data else { return nil }
        return StyleFile(name: name, bookmark: bookmark)
    }

    /// Told when the file has been read.
    static var onRead: () -> Void = {}

    private(set) var name: String
    private var bookmark: Data
    private var stored: [String: Any] { ["name": name, "bookmark": bookmark] }
    /// Nil if the file cannot be used.
    private(set) var css: OwnCSS?
    private(set) var isRead = false
    private var url: URL?
    private var watcher: FileWatcher?
    private var reads = 0

    /// A bookmark rather than a path, so that the file can be renamed or moved while Sting is not running. It has no
    /// security scope: one with a scope can only be read back by the same build of the app, so any other build would
    /// forget the file. A sandboxed app would need the scope.
    convenience init(_ url: URL) throws {
        self.init(name: url.lastPathComponent, bookmark: try url.bookmarkData())
    }

    private init(name: String, bookmark: Data) {
        (self.name, self.bookmark) = (name, bookmark)
        Task { [weak self] in
            guard let url = await Self.resolve(bookmark) else { self?.show(nil); return }
            guard let self else { return }
            self.url = url
            watcher = FileWatcher(url) { [weak self] in self?.read() }
            read()
        }
    }

    private func read() {
        guard let url else { return }
        reads += 1
        let read = reads
        Task { [weak self] in
            let (css, bookmark) = await Self.css(in: url)
            guard let self, reads == read else { return } // else a newer one is on its way
            if let bookmark { remember(bookmark, name: url.lastPathComponent) }
            show(css)
        }
    }

    /// A bookmark finds the file it was made for, and an editor that saves by replacing the file leaves a new one each
    /// time. So the bookmark is made again whenever the file has been read, or a later rename would lose the file.
    private func remember(_ bookmark: Data, name: String) {
        (self.bookmark, self.name) = (bookmark, name)
        if StyleFile.current === self { SourceTextView.defaults.set(stored, forKey: Self.key) }
    }

    private func show(_ new: OwnCSS?) {
        let isNew = css != new
        (css, isRead) = (new, true)
        guard StyleFile.current === self else { return }
        if isNew { PreviewLook.apply() }
        Self.onRead()
    }

    @concurrent private static func resolve(_ bookmark: Data) async -> URL? {
        var isStale = false // then it still found the file, and reading it makes a new one
        return try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &isStale)
    }

    /// No style sheet unless it is a file of a reasonable size with text in it. Then also a bookmark of the file as it is now.
    @concurrent private static func css(in url: URL) async -> (css: OwnCSS?, bookmark: Data?) {
        guard let info = try? URL(filePath: url.path(percentEncoded: false)).resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), info.isRegularFile == true,
              let size = info.fileSize, size <= maxSize, let data = try? Data(contentsOf: url), data.count <= maxSize,
              let text = String(data: data, encoding: .utf8), !text.contains("\0") else { return (nil, nil) }
        return (OwnCSS(text), try? url.bookmarkData())
    }
}

/// The rows for both in the Settings window.
@MainActor final class PreviewLookSetting: NSObject {
    let themeMenu = NSPopUpButton(), fileMenu = NSPopUpButton()
    static let fileTitle = "CSS on top of theme"
    /// Beside the menu, so that it takes no height.
    let hint = NSTextField(labelWithString: "Only needs the rules you change")
    /// Says what is wrong with the file. Empty if nothing is.
    let note = NSTextField(wrappingLabelWithString: "")
    private let onResize: () -> Void

    init(onResize: @escaping () -> Void) {
        self.onResize = onResize
        super.init()
        themeMenu.addItems(withTitles: PreviewStyle.Theme.allCases.map(\.title))
        themeMenu.selectItem(at: PreviewStyle.Theme.allCases.firstIndex(of: PreviewLook.theme)!)
        themeMenu.target = self
        themeMenu.action = #selector(chooseTheme)
        themeMenu.setAccessibilityLabel("Preview theme")
        fileMenu.target = self
        fileMenu.action = #selector(chooseFile)
        fileMenu.setAccessibilityLabel(Self.fileTitle)
        fileMenu.widthAnchor.constraint(lessThanOrEqualToConstant: 150).isActive = true // a longer name is cut short, and the tool tip has all of it
        StyleFile.onRead = { [weak self] in self?.show() }
        update()
    }

    private func update() {
        let file = StyleFile.current
        fileMenu.removeAllItems()
        fileMenu.addItem(withTitle: "None")
        if let file { fileMenu.menu?.addItem(NSMenuItem(title: file.name, action: nil, keyEquivalent: "")) } // `addItem(withTitle:)` would replace a "None"
        fileMenu.selectItem(at: file == nil ? 0 : 1)
        fileMenu.menu?.addItem(.separator())
        fileMenu.menu?.addItem(NSMenuItem(title: "Choose File…", action: nil, keyEquivalent: ""))
        note.stringValue = if let file, file.isRead {
            switch file.css {
            case nil: "This file can’t be used. It has to be a text file in UTF-8 of up to 1 MB."
            case let css? where css.isShortened: "Parts of this file are ignored. A style sheet can’t load fonts, images or other files."
            default: ""
            }
        } else { "" }
        fileMenu.toolTip = file?.name
        fileMenu.setAccessibilityHelp([hint.stringValue + ".", note.stringValue].filter { !$0.isEmpty }.joined(separator: " "))
    }

    private func show() {
        update()
        onResize()
    }

    @objc private func chooseTheme() { PreviewLook.theme = PreviewStyle.Theme.allCases[themeMenu.indexOfSelectedItem] }

    @objc private func chooseFile() {
        switch fileMenu.indexOfSelectedItem {
        case 0: use(nil)
        case fileMenu.numberOfItems - 1:
            show() // the menu goes on showing what is in use
            guard let window = fileMenu.window else { return }
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [UTType(filenameExtension: "css")].compactMap(\.self)
            panel.message = "Choose a CSS file to add on top of the theme. It only needs the rules you want to change."
            panel.beginSheetModal(for: window) { [weak self] response in
                if response == .OK, let url = panel.url { self?.use(url) }
            }
        default: break
        }
    }

    func use(_ url: URL?) {
        do { StyleFile.current = try url.map(StyleFile.init) } catch { fileMenu.window?.presentError(error) }
        show()
    }
}
