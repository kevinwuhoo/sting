import CoreServices
import Foundation

/// Reports which folders below a root have changed. One stream for the whole tree, however large it is.
final class FolderWatcher: Sendable {
    enum Change: Sendable {
        /// The entries of these folders, by path relative to the root, which is "".
        case folders(Set<String>)
        /// Too much at once to tell.
        case everything
        /// The root itself was renamed, moved or deleted.
        case root
    }

    /// What the stream holds on to, because it may still call when the watcher is gone.
    private final class Handler: Sendable {
        let root: String, onChange: @Sendable (Change) -> Void
        init(root: String, onChange: @escaping @Sendable (Change) -> Void) { (self.root, self.onChange) = (root, onChange) }

        func received(_ paths: [String], _ flags: UnsafeBufferPointer<FSEventStreamEventFlags>) {
            var folders: Set<String> = [], isAll = false
            for (path, flag) in zip(paths, flags) {
                if flag & UInt32(kFSEventStreamEventFlagRootChanged) != 0 { return onChange(.root) }
                if flag & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 { isAll = true }
                let path = path.hasSuffix("/") ? String(path.dropLast()) : path
                if path == root { folders.insert("") } else if path.hasPrefix(root + "/") { folders.insert(String(path.dropFirst(root.count + 1))) }
            }
            onChange(isAll ? .everything : .folders(folders))
        }
    }

    private nonisolated(unsafe) let stream: FSEventStreamRef // only used by init and deinit

    /// `root` without symbolic links, see `FolderListing.realPath`. The changes arrive on a queue of the watcher's own.
    init?(root: String, onChange: @escaping @Sendable (Change) -> Void) {
        let handler = Handler(root: root, onChange: onChange)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(handler).toOpaque(),
                                           retain: { UnsafeRawPointer(Unmanaged<Handler>.fromOpaque($0!).retain().toOpaque()) },
                                           release: { Unmanaged<Handler>.fromOpaque($0!).release() }, copyDescription: nil)
        let stream = withExtendedLifetime(handler) {
            FSEventStreamCreate(nil, { _, info, count, paths, flags, _ in
                let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
                Unmanaged<Handler>.fromOpaque(info!).takeUnretainedValue().received(paths, UnsafeBufferPointer(start: flags, count: count))
            }, &context, [root] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.2,
            UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot))
        }
        guard let stream else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "folder changes", qos: .utility))
        FSEventStreamStart(stream)
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
