import AppKit
import UniformTypeIdentifiers

/// What macOS knows and changes about the apps that open files. The tests replace it, so that they never change the Mac they run on.
struct DefaultApps: Sendable {
    /// This copy of Sting. There is none when it runs without an app bundle, as from `.build`: macOS could not open files with that.
    var own: URL?
    var current: @Sendable (UTType) -> URL?
    /// macOS may ask the user first. It then returns after the answer.
    var set: @Sendable (URL, UTType) async throws -> Void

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

/// The rows for it in the Settings window: which app opens Markdown files, and a button that makes it Sting.
@MainActor final class DefaultAppSetting: NSObject {
    let label = NSTextField(labelWithString: ""), button = NSButton(title: "Make Sting the Default", target: nil, action: nil)
    private let apps = DefaultApps.system
    private var lookup: Task<Void, Never>?
    private var isChanging = false

    override init() {
        super.init()
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.init(1), for: .horizontal) // a long name must not widen the window
        button.target = self
        button.action = #selector(makeDefault)
        button.isEnabled = false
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

    struct Found: Sendable {
        /// The name of the app that opens `.md` files.
        var app: String?
        /// The types that another app opens, or none.
        var others: [MarkdownFileType]
        var isOwn: Bool

        var text: String {
            guard let app else { return "No default app" }
            guard isOwn, !others.isEmpty else { return "\(app) is the default app" }
            return "Sting opens all but \(names(others))"
        }
    }

    private nonisolated static func find(_ apps: DefaultApps) -> Found {
        let types = MarkdownFileType.all(), app = types.first.flatMap { apps.current($0.type) }
        let others = types.filter { apps.current($0.type).map(apps.isOwn) != true }
        return Found(app: app.map(name), others: others, isOwn: app.map(apps.isOwn) == true)
    }

    private func show(_ found: Found) {
        label.stringValue = found.text
        label.toolTip = found.text
        button.isEnabled = apps.own != nil && !found.others.isEmpty && !isChanging
    }

    @objc private func makeDefault() {
        guard let own = apps.own, !isChanging else { return }
        isChanging = true
        button.isEnabled = false
        Task {
            let others = await Task.detached { [apps] in Self.find(apps).others }.value
            var failed: [MarkdownFileType] = [], problem: (any Error)?
            for type in others {
                do { try await apps.set(own, type.type) } catch {
                    if Self.isRefusal(error) { break } // the user said no, and need not be told or asked again
                    failed.append(type)
                    problem = problem ?? error
                    if type.extensions.contains("md") { break } // without this one the others are of little use
                }
            }
            isChanging = false
            refresh()
            if let problem { report(problem, failed) }
        }
    }

    private static func isRefusal(_ error: any Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain && error.code == NSUserCancelledError
            || error.domain == NSOSStatusErrorDomain && error.code == userCanceledErr
            || error.underlyingErrors.contains(where: isRefusal)
    }

    private func report(_ problem: any Error, _ failed: [MarkdownFileType]) {
        guard let window = button.window else { return }
        let error = NSError(domain: "Sting", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Sting could not be made the default app for \(names(failed)) files.",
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

private func names(_ types: [MarkdownFileType]) -> String {
    types.flatMap(\.extensions).map { "." + $0 }.formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))
}
