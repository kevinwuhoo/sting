import Foundation

/// Reports when a file's contents change on disk, whether it is written in place or replaced.
@MainActor final class FileWatcher {
    private let path: String
    private let onChange: () -> Void
    private var source: (any DispatchSourceFileSystemObject)?
    private var pending: Task<Void, Never>?

    init(_ url: URL, onChange: @escaping () -> Void) {
        path = url.path(percentEncoded: false)
        self.onChange = onChange
        if !watch() { changed(replaced: false) } // a new document's file, which is made when it is first saved
    }

    isolated deinit {
        source?.cancel()
        pending?.cancel()
    }

    @discardableResult private func watch() -> Bool {
        source?.cancel()
        source = nil
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return false }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .extend, .attrib, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let events = self.source?.data else { return }
                self.changed(replaced: !events.isDisjoint(with: [.delete, .rename]))
            }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
        return true
    }

    /// Waits a moment, because writers often truncate first or write in several steps.
    private func changed(replaced: Bool) {
        pending?.cancel()
        // The old file is gone; the watch has to move to whatever takes its place.
        if replaced { source?.cancel(); source = nil }
        pending = Task { [weak self] in
            // A missing file may come back much later, for example after switching git branches.
            for attempt in 0... {
                try? await Task.sleep(for: attempt < 40 ? .milliseconds(50) : .seconds(1))
                guard !Task.isCancelled, let self else { return }
                if self.source != nil || self.watch() { return self.onChange() }
            }
        }
    }
}
