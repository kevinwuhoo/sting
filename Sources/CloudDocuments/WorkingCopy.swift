import Foundation

public enum CloudKind: String, Codable, Sendable, CaseIterable {
    case notion, googleDocs
    public var name: String { self == .notion ? Notion.name : GoogleDocs.name }
}

/// The file on this Mac that an online document is edited in. Everything else in the app treats it as any other file.
/// Beside it lies what the service had when both were last the same.
public struct WorkingCopy: Sendable, Equatable {
    public struct Link: Codable, Sendable, Equatable {
        public var kind: CloudKind
        public var id: String
        public var address: URL?
        /// The service's text when the two last met. Anything else there is somebody's change.
        public var base: String
        /// The user knows that saving replaces everything, or there was nothing before.
        public var mayReplaceAll: Bool

        public init(kind: CloudKind, id: String, address: URL?, base: String, mayReplaceAll: Bool) {
            (self.kind, self.id, self.address, self.base, self.mayReplaceAll) = (kind, id, address, base, mayReplaceAll)
        }
    }

    public let file: URL
    public var link: Link

    private static let linkName = "link.json"

    /// The one for this file, if it is one. Cheap for all other files, as it only looks at the path.
    public init?(at file: URL, in root: URL) {
        let folder = file.deletingLastPathComponent().standardizedFileURL.pathComponents, root = root.standardizedFileURL.pathComponents
        guard folder.count == root.count + 2, folder.starts(with: root),
              let data = try? Data(contentsOf: file.deletingLastPathComponent().appending(path: Self.linkName)),
              let link = try? JSONDecoder().decode(Link.self, from: data) else { return nil }
        (self.file, self.link) = (file, link)
    }

    /// The one for this document, if there is one already.
    public init?(of kind: CloudKind, id: String, in root: URL) {
        let folder = Self.folder(of: kind, id: id, in: root)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        guard let file = files.first(where: { $0.pathExtension == "md" }) else { return nil }
        self.init(at: file, in: root)
    }

    /// Makes one. `stored` is what the service made of the page's text.
    public init(of page: CloudPage, kind: CloudKind, stored: String, mayReplaceAll: Bool, in root: URL) throws {
        let folder = Self.folder(of: kind, id: page.id, in: root)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        file = folder.appending(path: Self.fileName(for: page.title) + ".md")
        link = Link(kind: kind, id: page.id, address: page.address, base: stored, mayReplaceAll: mayReplaceAll)
        try Data(stored.utf8).write(to: file, options: .atomic)
        try storeLink()
    }

    public func storeLink() throws {
        try JSONEncoder().encode(link).write(to: file.deletingLastPathComponent().appending(path: Self.linkName), options: .atomic)
    }

    private static func folder(of kind: CloudKind, id: String, in root: URL) -> URL {
        // IDs come from the services. Both use only these characters, and nothing else may get into a path.
        root.appending(path: kind.name).appending(path: id.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
    }

    static func fileName(for title: String) -> String {
        let name = String(title.map { "/:\\".contains($0) || $0.isNewline || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } ? "-" : $0 })
            .trimmingCharacters(in: .whitespaces)
        var short = String(name.prefix(80))
        while short.utf8.count > 200 { short.removeLast() }
        while short.hasPrefix(".") { short.removeFirst() } // the Finder would hide it
        return short.isEmpty ? "Untitled" : short
    }
}
