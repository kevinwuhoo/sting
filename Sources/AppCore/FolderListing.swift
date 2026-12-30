import Foundation

/// Which of a folder's entries Sting shows, and the reading of them. Everything here runs off the main thread.
enum FolderListing {
    struct Entry: Equatable, Sendable { var name: String, isFolder: Bool }

    /// Made by programs, and often huge. A fixed list rather than `.gitignore`, which also names private notes that
    /// people want to read.
    static let ignoredFolders: Set = [".git", "node_modules", ".build", "build", "dist"]
    /// How many entries are read of one folder. Far more would only be a list that nobody can use.
    static let mostInFolder = 10_000

    /// Nil if the folder cannot be read. `count` includes what is not shown, and `isCut` says that there is more than was read.
    ///
    /// Links to folders are left out: what they lead to is in the list already, or outside the folder, and following them
    /// could go round in circles. A link to a file counts if the file is inside `root`.
    static func read(_ folder: String, root: String, followsLinks: Bool = true, most: Int = mostInFolder) -> (entries: [Entry], count: Int, isCut: Bool)? {
        guard let stream = opendir(folder) else { return nil }
        defer { closedir(stream) }
        var entries: [Entry] = [], count = 0
        while let entry = readdir(stream) {
            guard entry.pointee.d_name.0 != 46 else { continue } // a dot
            count += 1
            guard count <= most else { return (entries, count, true) }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            var path: String { folder + "/" + name }
            var type = Int32(entry.pointee.d_type)
            if type == DT_UNKNOWN { type = kind(of: path) } // some network volumes do not say
            switch type {
            case DT_DIR:
                if !ignoredFolders.contains(name), !isHidden(path), !isPackage(name, at: path) { entries.append(Entry(name: name, isFolder: true)) }
            case DT_REG:
                if isText(name), !isHidden(path) { entries.append(Entry(name: name, isFolder: false)) }
            case DT_LNK:
                if followsLinks, isText(name), leadsToFile(path, in: root) { entries.append(Entry(name: name, isFolder: false)) }
            default: break
            }
        }
        return (entries, count, false)
    }

    static func isText(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: ".") else { return false }
        return LinkTarget.extensions.contains(name[name.index(after: dot)...].lowercased())
    }

    /// In the order of Finder, with folders and files mixed.
    static func sorted(_ entries: [Entry]) -> [Entry] { entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }

    private static func kind(of path: String) -> Int32 {
        var info = stat()
        guard lstat(path, &info) == 0 else { return DT_UNKNOWN }
        return switch info.st_mode & S_IFMT { case S_IFDIR: DT_DIR; case S_IFREG: DT_REG; case S_IFLNK: DT_LNK; default: DT_UNKNOWN }
    }

    /// Hidden in Finder without a dot, as `~/Library` is.
    private static func isHidden(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_flags & UInt32(UF_HIDDEN) != 0
    }

    /// An app or another folder that Finder shows as one file.
    private static func isPackage(_ name: String, at path: String) -> Bool {
        name.contains(".") && (try? URL(filePath: path, directoryHint: .isDirectory).resourceValues(forKeys: [.isPackageKey]).isPackage) == true
    }

    private static func leadsToFile(_ path: String, in root: String) -> Bool {
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, let target = realPath(path), let root = realPath(root) else { return false }
        return target.hasPrefix(root + "/")
    }

    /// Without symbolic links, and with the `/private` that Foundation leaves out but file system events have.
    static func realPath(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    // MARK: All files

    /// The files at any depth, for Quick Open and Find in Folder.
    struct Files: Equatable, Sendable {
        /// Relative to the folder.
        var paths: [String] = []
        /// There are more, which were not looked for.
        var isCut = false
    }
    static let mostFiles = 50_000, mostEntries = 500_000

    /// Goes through the folders level by level, so that what is left out of a huge folder is what lies deepest.
    /// Nil when cancelled.
    @concurrent static func files(in root: String, mostFiles: Int = mostFiles, mostEntries: Int = mostEntries) async -> Files? {
        var files = Files(), level = [""], left = mostEntries
        while !level.isEmpty {
            var next: [String] = []
            for folder in level {
                if Task.isCancelled { return nil }
                guard let read = read(root + "/" + folder, root: root, followsLinks: false, most: min(left, mostInFolder)) else { continue }
                files.isCut = files.isCut || read.isCut
                left -= read.count + 1
                let prefix = folder.isEmpty ? "" : folder + "/"
                for entry in sorted(read.entries) {
                    if entry.isFolder { next.append(prefix + entry.name) } else { files.paths.append(prefix + entry.name) }
                }
                if left <= 0 || files.paths.count >= mostFiles {
                    files.paths = Array(files.paths.prefix(mostFiles))
                    files.isCut = true
                    return files
                }
            }
            level = next
        }
        return files
    }
}
