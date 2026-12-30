import Foundation

/// The right to use a folder that the user chose, kept as a bookmark. Nothing else in the app asks for or gives up
/// access to folders, so this is the one place to change for a sandboxed app. The bookmark also finds a folder that
/// was renamed or moved.
///
/// Both functions read the disk, so they run off the main thread.
final class FolderAccess: Sendable {
    /// Without symbolic links, as the files that Sting opens.
    let url: URL
    /// Nil if macOS would not make one. The path then has to do.
    let bookmark: Data?
    private let isScoped: Bool

    private init(_ url: URL, bookmark: Data?) {
        isScoped = url.startAccessingSecurityScopedResource()
        self.url = url.resolvingSymlinksInPath()
        self.bookmark = bookmark ?? (try? url.bookmarkData(options: .withSecurityScope))
    }

    deinit { if isScoped { url.stopAccessingSecurityScopedResource() } }

    @concurrent static func open(_ url: URL, bookmark: Data?) async -> FolderAccess {
        var isStale = false
        guard let bookmark, let found = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting], bookmarkDataIsStale: &isStale)
        else { return FolderAccess(url, bookmark: nil) }
        return FolderAccess(found, bookmark: isStale ? nil : bookmark)
    }
}
