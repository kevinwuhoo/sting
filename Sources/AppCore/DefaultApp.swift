import AppKit
import UniformTypeIdentifiers

/// What macOS knows and changes about the apps that open files. The tests replace it, so that they never change the Mac they run on.
struct DefaultApps: Sendable {
    /// This copy of Sting. There is none when it runs without an app bundle, as from `.build`: macOS could not open files with that.
    var own: URL?
    var current: @Sendable (UTType) -> URL?
    /// macOS may ask the user first. It then returns after the answer.
    var set: @Sendable (URL, UTType) async throws -> Void
    var types: @Sendable () -> [MarkdownFileType] = { MarkdownFileType.all() }

    @MainActor static var system = DefaultApps(
        own: Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main.bundleURL : nil,
        current: { NSWorkspace.shared.urlForApplication(toOpen: $0) },
        set: { try await NSWorkspace.shared.setDefaultApplication(at: $0, toOpen: $1) })

    /// Any copy of Sting counts, because two copies are one app to the user.
    func isOwn(_ app: URL) -> Bool {
        guard let own else { return false }
        guard let id = Bundle(url: own)?.bundleIdentifier else { return app == own }
        return Bundle(url: app)?.bundleIdentifier == id
    }
}

/// A type of file, and which of the Markdown extensions it stands for on this Mac.
struct MarkdownFileType: Equatable, Sendable {
    let type: UTType
    var extensions: [String]

    /// The type of `.md` comes first. An extension that no installed app describes has a type that macOS makes up for it.
    /// That happens to `.mdx` even where Sting is installed: of all apps that describe Markdown, macOS believes only one.
    static func all(resolve: (String) -> UTType? = { UTType(filenameExtension: $0) }) -> [MarkdownFileType] {
        var all: [MarkdownFileType] = []
        for name in ["md", "markdown", "mdown", "mkd", "mdx"] {
            guard let type = resolve(name), isOnlyMarkdown(type, for: name) else { continue }
            if let i = all.firstIndex(where: { $0.type == type }) { all[i].extensions.append(name) } else { all.append(.init(type: type, extensions: [name])) }
        }
        return all
    }

    /// Another app may count `.mdx` as JavaScript, say. Taking that type would take all scripts along.
    private static func isOnlyMarkdown(_ type: UTType, for name: String) -> Bool {
        if type == .plainText || type == .text { return false }
        if type.isDynamic || name == "md" || name == "markdown" { return true }
        if type.identifier == MarkdownDocument.typeName || UTType(MarkdownDocument.typeName).map(type.conforms) == true { return true }
        return type.tags[.filenameExtension, default: []].allSatisfy { $0 == name }
    }
}

/// The part of the Settings window about it: which app opens each kind of Markdown file, and a button for each that is not Sting's.
/// macOS asks the user about every type on its own, so one button for all of them would bring up one dialog after another.
@MainActor final class DefaultAppSetting: NSObject {
    let view = NSStackView()
    private(set) var lines: [(label: NSTextField, button: NSButton?)] = []
    private let apps = DefaultApps.system
    private let onResize: () -> Void
    private var lookup: Task<Void, Never>?
    private var found: Found?
    private var isChanging = false

    init(onResize: @escaping () -> Void) {
        self.onResize = onResize
        super.init()
        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = 5
        add(" ") // keeps the place of the first line
        refresh()
    }

    /// Asks macOS in the background, because the answer comes from another process.
    func refresh() {
        lookup?.cancel()
        lookup = Task { [weak self, apps] in
            let found = await Task.detached { Self.find(apps) }.value
            if !Task.isCancelled { self?.show(found) }
        }
    }

    struct Found: Equatable, Sendable {
        struct Other: Equatable, Sendable {
            var type: MarkdownFileType
            /// The name of the app that opens it, if there is one.
            var app: String?
        }
        /// The extensions that Sting opens.
        var own: [String] = []
        var others: [Other] = []
    }

    private nonisolated static func find(_ apps: DefaultApps) -> Found {
        var found = Found()
        for type in apps.types() {
            let app = apps.current(type.type)
            if let app, apps.isOwn(app) { found.own += type.extensions } else { found.others.append(.init(type: type, app: app.map(name))) }
        }
        return found
    }

    private func show(_ new: Found) {
        guard new != found else { return }
        found = new
        for line in view.arrangedSubviews { line.removeFromSuperview() }
        lines = []
        if new.others.isEmpty {
            add("Sting is the default app", toolTip: names(new.own))
        } else {
            if !new.own.isEmpty { add(line("Sting", new.own)) }
            let isOnly = new.own.isEmpty && new.others.count == 1
            for other in new.others {
                let text = isOnly ? other.app.map { "\($0) is the default app" } ?? "No default app" : line(other.app ?? "No app", other.type.extensions)
                add(text, toolTip: isOnly ? names(other.type.extensions) : nil, button: apps.own == nil ? nil : button(for: other.type))
            }
            if apps.own != nil {
                let note = NSTextField(labelWithString: "macOS will ask you to confirm.")
                SettingsWindow.style(note)
                view.addArrangedSubview(note)
            }
        }
        onResize()
    }

    /// The app comes first, because the end is cut off if the line is too long.
    private func line(_ app: String, _ extensions: [String]) -> String {
        app + ": " + extensions.map { "." + $0 }.joined(separator: ", ")
    }

    private func button(for type: MarkdownFileType) -> NSButton {
        let button = NSButton(title: "Use Sting", target: self, action: #selector(makeDefault))
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        button.identifier = .init(type.type.identifier)
        button.isEnabled = !isChanging
        button.setAccessibilityLabel("Use Sting for \(names(type.extensions)) files")
        button.setAccessibilityHelp("macOS will ask you to confirm.")
        return button
    }

    private func add(_ text: String, toolTip: String? = nil, button: NSButton? = nil) {
        let label = NSTextField(labelWithString: text)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.init(1), for: .horizontal) // a long name must not widen the window
        label.toolTip = toolTip ?? text
        let line = NSStackView(views: [label] + (button.map { [$0] } ?? []))
        line.alignment = .firstBaseline
        line.distribution = .fill
        label.setContentHuggingPriority(.init(1), for: .horizontal) // the buttons are below each other at the right
        view.addArrangedSubview(line)
        line.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        lines.append((label, button))
    }

    @objc private func makeDefault(_ button: NSButton) {
        guard let own = apps.own, !isChanging, let type = found?.others.first(where: { $0.type.type.identifier == button.identifier?.rawValue })?.type else { return }
        setChanging(true)
        Task {
            var problem: (any Error)?
            do { try await apps.set(own, type.type) } catch {
                if !Self.isRefusal(error) { problem = error } // the user who said no need not be told
            }
            setChanging(false)
            refresh()
            if let problem { report(problem, type) }
        }
    }

    /// One question from macOS at a time.
    private func setChanging(_ isChanging: Bool) {
        self.isChanging = isChanging
        for line in lines { line.button?.isEnabled = !isChanging }
    }

    private static func isRefusal(_ error: any Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain && error.code == NSUserCancelledError
            || error.domain == NSOSStatusErrorDomain && error.code == userCanceledErr
            || error.underlyingErrors.contains(where: isRefusal)
    }

    private func report(_ problem: any Error, _ type: MarkdownFileType) {
        guard let window = view.window else { return }
        let error = NSError(domain: "Sting", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Sting could not be made the default app for \(names(type.extensions)) files.",
            NSLocalizedRecoverySuggestionErrorKey: problem.localizedDescription + "\n\nYou can also choose it in Finder: select such a file, press ⌘I, and look under “Open with”.",
        ])
        window.presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
    }

    /// As Finder shows it, but always without `.app`.
    private nonisolated static func name(of app: URL) -> String {
        let name = FileManager.default.displayName(atPath: app.path(percentEncoded: false))
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}

private func names(_ extensions: [String]) -> String {
    extensions.map { "." + $0 }.formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))
}
