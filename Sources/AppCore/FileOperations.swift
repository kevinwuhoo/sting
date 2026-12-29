import AppKit

/// Changes to files that the sidebar offers. Each is coordinated, so that other programs, iCloud and Sting's own
/// documents hear of it, and runs off the main thread, because coordination can wait for them. Nothing is ever
/// deleted or replaced.
enum FileOperations {
    enum Failure: LocalizedError, Equatable {
        case badName, hiddenName, unsaved(String)

        var errorDescription: String? {
            switch self {
            case .badName: "That name can’t be used."
            case .hiddenName: "Names that start with a dot are hidden."
            case .unsaved(let name): "“\(name)” has edits that can’t be saved."
            }
        }
        var recoverySuggestion: String? {
            switch self {
            case .badName: "A name can’t be empty or contain “/” or “:”."
            case .hiddenName: "The sidebar would not show it any more. Choose another name."
            case .unsaved: "Save or undo them first, then move it to the Trash."
            }
        }
    }

    /// An empty file or folder with a name that is not taken.
    static func create(isFolder: Bool, in folder: URL) async throws -> URL {
        try await run {
            for i in 1...1_000 {
                let name = (isFolder ? "New Folder" : "Untitled") + (i == 1 ? "" : " \(i)") + (isFolder ? "" : ".md")
                let url = folder.appending(path: name, directoryHint: isFolder ? .isDirectory : .notDirectory)
                do {
                    try coordinate(url, []) { url in
                        if isFolder { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) } else { try Data().write(to: url, options: .withoutOverwriting) }
                    }
                    return url
                } catch let error as CocoaError where error.code == .fileWriteFileExists { continue }
            }
            throw CocoaError(.fileWriteFileExists)
        }
    }

    /// What a typed name stands for. A file that is given no extension keeps its own.
    static func name(_ typed: String, for old: String, isFolder: Bool) throws -> String {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/"), !name.contains(":") else { throw Failure.badName }
        guard !name.hasPrefix(".") else { throw Failure.hiddenName }
        let type = (old as NSString).pathExtension
        return isFolder || type.isEmpty || !(name as NSString).pathExtension.isEmpty ? name : name + "." + type
    }

    /// Fails if the name is taken.
    static func rename(_ url: URL, to name: String) async throws -> URL {
        try await run {
            let new = url.deletingLastPathComponent().appending(path: name, directoryHint: .inferFromPath)
            let coordinator = NSFileCoordinator()
            var problem: NSError?, result = Result<Void, any Error>.success(())
            coordinator.coordinate(writingItemAt: url, options: .forMoving, writingItemAt: new, options: [], error: &problem) { from, to in
                // When only the case changes, the coordinator hands back the name that is on the disk.
                let to = to.deletingLastPathComponent().appending(path: name, directoryHint: .inferFromPath)
                result = Result {
                    coordinator.item(at: from, willMoveTo: to)
                    try FileManager.default.moveItem(at: from, to: to)
                    coordinator.item(at: from, didMoveTo: to)
                }
            }
            if let problem { throw problem }
            try result.get()
            return new
        }
    }

    /// Tests replace it, because the Trash is the user's own.
    @MainActor static var trash: @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    @MainActor static func moveToTrash(_ url: URL) async throws {
        let trash = trash
        try await run { try coordinate(url, .forDeleting) { try trash($0) } }
    }

    private static func coordinate(_ url: URL, _ options: NSFileCoordinator.WritingOptions, _ act: (URL) throws -> Void) throws {
        var problem: NSError?, result = Result<Void, any Error>.success(())
        NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &problem) { url in result = Result { try act(url) } }
        if let problem { throw problem }
        try result.get()
    }

    /// On a thread that may wait, unlike those of Swift's tasks.
    private static func run<T: Sendable>(_ act: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(with: Result(catching: act)) }
        }
    }
}
