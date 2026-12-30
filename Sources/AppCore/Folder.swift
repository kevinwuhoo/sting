import AppKit

/// Hears of changes in a folder. Several windows can show the same one.
@MainActor protocol FolderObserver: AnyObject {
    /// The entries of this folder were read again and differ, or the root is gone or back.
    func folder(_ folder: Folder, didChange node: Folder.Node)
}

/// A folder that is open in one or more windows: the part of its tree that somebody has looked at, kept up to date.
///
/// It exists once per folder and only while a window shows it. A folder in the tree is read when it is first opened
/// there, and all reading is done off the main thread.
@MainActor final class Folder {
    /// A row in the tree. It keeps its identity while its siblings change, and with it whether it is open.
    final class Node {
        let name: String
        /// Relative to the root, whose own is "".
        let path: String
        let isFolder: Bool
        /// Stands for the entries that are left out of a very large folder.
        let isNote: Bool
        fileprivate(set) weak var parent: Node?
        /// Nil until they have been read.
        fileprivate(set) var children: [Node]?
        fileprivate var isCut = false
        fileprivate var loading: Task<Void, Never>?

        fileprivate init(_ name: String, in parent: Node?, isFolder: Bool, isNote: Bool = false) {
            (self.name, self.parent, self.isFolder, self.isNote) = (name, parent, isFolder, isNote)
            path = parent.map { $0.path.isEmpty ? name : $0.path + "/" + name } ?? ""
        }
    }

    private(set) var url: URL
    let root = Node("", in: nil, isFolder: true)
    /// The folder itself is gone or cannot be read.
    private(set) var isMissing = false
    var name: String { url.lastPathComponent }
    /// For opening it again after a relaunch.
    private(set) var bookmark: Data?

    private var access: FolderAccess?
    private var watcher: FolderWatcher?
    private var preparing: Task<Void, Never>?
    private var loaded: [String: Node] = [:]
    private let observers = NSHashTable<AnyObject>.weakObjects()

    // MARK: Opening

    private struct Weak { weak var folder: Folder? }
    private static var open: [Weak] = []

    /// The same one for every window that shows this folder. Reads nothing yet.
    static func at(_ url: URL, bookmark: Data? = nil) -> Folder {
        open.removeAll { $0.folder == nil }
        if let known = open.lazy.compactMap(\.folder).first(where: { $0.url.path == url.path }) { return known }
        let folder = Folder(url, bookmark: bookmark)
        open.append(Weak(folder: folder))
        return folder
    }

    private init(_ url: URL, bookmark: Data?) {
        (self.url, self.bookmark) = (url, bookmark)
        prepare()
    }

    isolated deinit {
        preparing?.cancel()
        scan?.cancel()
    }

    /// Gets access and starts to watch. Again when the folder itself has been moved, which its bookmark follows.
    private func prepare() {
        let url = url, bookmark = bookmark
        preparing = Task { [weak self] in
            let access = await FolderAccess.open(url, bookmark: bookmark)
            let onChange: @Sendable (FolderWatcher.Change) -> Void = { change in Task { @MainActor in self?.changed(change) } }
            let watcher = await Self.watcher(of: access.url, onChange)
            guard let self, !Task.isCancelled else { return }
            // A folder in the Trash is as good as gone.
            if access.url.path != url.path, !access.url.pathComponents.contains(".Trash") {
                self.url = access.url
                MarkdownDocument.follow(from: url, to: access.url)
            }
            // Without a folder there is nothing to watch, but the earlier watcher says when it is back.
            (self.access, self.watcher, self.bookmark) = (access, watcher ?? self.watcher, access.bookmark ?? bookmark)
        }
    }

    @concurrent private static func watcher(of url: URL, _ onChange: @escaping @Sendable (FolderWatcher.Change) -> Void) async -> FolderWatcher? {
        FolderListing.realPath(url.path).flatMap { FolderWatcher(root: $0, onChange: onChange) }
    }

    func add(_ observer: any FolderObserver) { observers.add(observer) }
    private func tell(_ node: Node) { for case let observer as any FolderObserver in observers.allObjects { observer.folder(self, didChange: node) } }

    // MARK: Paths

    func url(of path: String) -> URL { path.isEmpty ? url : URL(filePath: url.path + "/" + path, directoryHint: .inferFromPath) }

    /// Nil for a file outside the folder.
    func path(of file: URL) -> String? {
        let root = url.path == "/" ? "/" : url.path + "/", file = file.path
        return file.hasPrefix(root) ? String(file.dropFirst(root.count)) : nil
    }

    // MARK: The tree

    /// Reads a folder's entries, or reads them again.
    func load(_ node: Node) async {
        let earlier = node.loading
        let task = Task { [weak self] in
            await earlier?.value // in order, so that the newest reading wins
            await self?.preparing?.value
            guard let self else { return }
            let root = url.path, path = node.path
            let read = await Self.read(path, in: root)
            show(read, in: node)
        }
        node.loading = task
        await task.value
    }

    /// The folders on the way to a path, each read if it was not yet. Ends early if one is not there.
    func nodes(to path: String) async -> [Node] {
        var node = root, found: [Node] = []
        for name in path.split(separator: "/") {
            if node.children == nil { await load(node) }
            guard let next = node.children?.first(where: { $0.name == name && !$0.isNote }) else { break }
            found.append(next)
            node = next
        }
        return found
    }

    @concurrent private static func read(_ path: String, in root: String) async -> (entries: [FolderListing.Entry], isCut: Bool)? {
        FolderListing.read(path.isEmpty ? root : root + "/" + path, root: root).map { (FolderListing.sorted($0.entries), $0.isCut) }
    }

    private func show(_ read: (entries: [FolderListing.Entry], isCut: Bool)?, in node: Node) {
        let wasMissing = isMissing, isFirst = node.children == nil
        if node === root { isMissing = read == nil }
        let entries = read?.entries ?? [], isCut = read?.isCut ?? false, old = node.children ?? []
        let same = !isFirst && isCut == node.isCut && entries.elementsEqual(old.lazy.filter { !$0.isNote }) { $0.name == $1.name && $0.isFolder == $1.isFolder }
        guard !same || wasMissing != isMissing else { return }
        let known = Dictionary(old.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        var children = entries.map { entry in
            if let old = known[entry.name], old.isFolder == entry.isFolder, !old.isNote { return old }
            return Node(entry.name, in: node, isFolder: entry.isFolder)
        }
        if isCut { children.append(Node("More files are not shown", in: node, isFolder: false, isNote: true)) }
        let kept = Set(children.map(ObjectIdentifier.init))
        for gone in old where !kept.contains(ObjectIdentifier(gone)) { forget(gone) }
        (node.children, node.isCut) = (children, isCut)
        loaded[node.path] = node
        tell(node)
    }

    private func forget(_ node: Node) {
        if loaded[node.path] === node { loaded[node.path] = nil }
        for child in node.children ?? [] { forget(child) }
    }

    private func changed(_ change: FolderWatcher.Change) {
        scan = nil
        switch change {
        case .folders(let paths): for path in paths { if let node = loaded[path] { Task { await load(node) } } }
        case .root, .everything:
            if case .root = change { prepare() }
            for node in loaded.values { Task { await load(node) } }
        }
    }

    // MARK: All files

    private var scan: Task<FolderListing.Files?, Never>?

    /// Every file at any depth. Looked for once, and again after a change.
    func files() async -> FolderListing.Files {
        let task = scan ?? Task { [weak self] in
            await self?.preparing?.value
            guard let root = self?.url.path else { return nil }
            return await FolderListing.files(in: root)
        }
        scan = task
        return await task.value ?? FolderListing.Files()
    }
}
