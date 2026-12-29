import AppKit
import DocumentIO
import MarkdownCore
import SourceEditing
import SourceHighlighting
import UniformTypeIdentifiers

/// A heading, file or folder that a link can lead to.
struct LinkTarget: MenuRow, Sendable {
    enum Kind { case heading, file, image, folder }
    var kind: Kind, title: String, hint = ""
    /// The whole address, written so that it works in the preview and on GitHub.
    var address: String
    /// What it is found by: the words of its name, each after a space.
    private var words: [UInt8]

    init(_ kind: Kind, _ title: String, hint: String = "", address: String, alsoFoundBy other: String = "") {
        (self.kind, self.title, self.hint, self.address) = (kind, title, hint, address)
        words = Array(" \(Self.words(title))\n \(Self.words(other))".utf8)
    }

    var symbol: String {
        switch kind { case .heading: "number"; case .file: "doc.text"; case .image: "photo"; case .folder: "folder" }
    }

    /// Without case, accents and punctuation, so that `#whats-new` finds "What's new?".
    private static func words(_ text: String) -> String {
        var out = "", isGap = false
        for c in text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).unicodeScalars {
            if CharacterSet.alphanumerics.contains(c) { out.unicodeScalars.append(c); isGap = false } else if !isGap { out += " "; isGap = true }
        }
        return out
    }

    /// Those with a word that starts with the query. Names that start with it come first. Without letters or digits it finds everything.
    static func matching(_ query: String, in targets: [LinkTarget]) -> [LinkTarget] {
        let query = words(query).trimmingPrefix(" ")
        guard !query.isEmpty else { return targets }
        let start = Array(" \(query)".utf8)
        var first: [LinkTarget] = [], others: [LinkTarget] = []
        for target in targets {
            if target.words.starts(with: start) { first.append(target) } else if memmem(target.words, target.words.count, start, start.count) != nil { others.append(target) }
        }
        return first + others
    }

    // MARK: Addresses

    /// What the part of an address before the caret asks for.
    enum Place: Equatable {
        /// Of this document if the path is empty.
        case headings(path: String)
        /// The path is empty or ends with a slash.
        case files(path: String, areImages: Bool)

        /// Nil for a web address, and for others that do not lead to a file near the document.
        static func read(_ address: String, isImage: Bool) -> (place: Place, query: String)? {
            func decoded(_ s: some StringProtocol) -> String { String(s).removingPercentEncoding ?? String(s) }
            let path = address.prefix { $0 != "#" }
            guard path.prefixMatch(of: /[A-Za-z][A-Za-z0-9+.\-]*:/) == nil, path.first != "/", path.first != "<", !path.contains("?"), !path.contains("\\") else { return nil }
            if path.endIndex < address.endIndex {
                guard !isImage, path.isEmpty || extensions.contains((path as NSString).pathExtension.lowercased()) else { return nil }
                return (.headings(path: decoded(path)), decoded(address[address.index(after: path.endIndex)...]))
            }
            let folder = path.lastIndex(of: "/").map { path[...$0] } ?? ""
            return (.files(path: decoded(folder), areImages: isImage), decoded(path[folder.endIndex...]))
        }
    }

    static let extensions: Set = ["md", "markdown", "mdown", "mkd", "mdx", "txt"]

    /// Leaves letters of other languages readable, and escapes what could end the address, a table cell or a file's name early.
    static func escaped(_ path: String) -> String {
        // Finder writes accents as separate characters, Git and the web do not.
        path.precomposedStringWithCanonicalMapping.unicodeScalars.map { c in
            let isPlain = c.isASCII ? CharacterSet.alphanumerics.contains(c) || "-._~/!+,=@".unicodeScalars.contains(c) : !CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains(c)
            return isPlain ? String(c) : String(c).utf8.map { "%" + ($0 < 16 ? "0" : "") + String($0, radix: 16, uppercase: true) }.joined()
        }.joined()
    }

    // MARK: Finding them

    private static let renderer = Renderer()

    static func headings(of text: TextSnapshot, as dialect: any Dialect, path: String = "") async -> [LinkTarget] {
        let headings = await renderer.render(text, as: dialect).outline
        return await named(headings, path: escaped(path))
    }

    @concurrent private static func named(_ headings: [OutlineHeading], path: String) async -> [LinkTarget] {
        let count = Dictionary(headings.map { ($0.title, 1) }, uniquingKeysWith: +)
        return headings.compactMap { heading in
            guard let anchor = heading.anchor else { return nil }
            // Headings with the same text can only be told apart by their anchors.
            let hint = count[heading.title]! > 1 ? "#" + anchor : String(repeating: "#", count: heading.level)
            return LinkTarget(.heading, heading.title, hint: hint, address: path + "#" + anchor, alsoFoundBy: anchor)
        }
    }

    /// Of a file next to the document.
    @concurrent static func headings(ofFile path: String, in folder: URL, as dialect: any Dialect) async -> [LinkTarget] {
        let file = folder.appending(path: path).resolvingSymlinksInPath()
        guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), info.isRegularFile == true, info.fileSize ?? .max <= 5_000_000,
              let data = try? Data(contentsOf: file), let text = try? TextFile(decoding: data).text, !Task.isCancelled else { return [] }
        return await headings(of: TextSnapshot(copying: text as NSString), as: dialect, path: path)
    }

    /// The files in a folder, then its folders. Reads no more than `limit` entries.
    @concurrent static func files(at path: String, in folder: URL, areImages: Bool, except document: URL? = nil, limit: Int = 5_000) async -> [LinkTarget] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
        guard let entries = FileManager.default.enumerator(at: folder.appending(path: path, directoryHint: .isDirectory).resolvingSymlinksInPath(), includingPropertiesForKeys: keys,
                                                           options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]) else { return [] }
        let own = document?.resolvingSymlinksInPath().path, prefix = escaped(path)
        var files: [LinkTarget] = [], folders: [LinkTarget] = [], count = 0
        while count < limit, !Task.isCancelled, let entry = entries.nextObject() as? URL {
            count += 1
            var info = try? entry.resourceValues(forKeys: Set(keys))
            if info?.isSymbolicLink == true { info = try? entry.resolvingSymlinksInPath().resourceValues(forKeys: Set(keys)) }
            let name = entry.lastPathComponent, type = entry.pathExtension.lowercased()
            if info?.isDirectory == true, info?.isPackage != true {
                folders.append(LinkTarget(.folder, name, hint: "/", address: prefix + escaped(name) + "/"))
            } else if areImages ? UTType(filenameExtension: type)?.conforms(to: .image) == true : extensions.contains(type), info?.isDirectory == false, entry.resolvingSymlinksInPath().path != own {
                files.append(LinkTarget(areImages ? .image : .file, name, address: prefix + escaped(name)))
            }
        }
        func sorted(_ targets: [LinkTarget]) -> [LinkTarget] { targets.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending } }
        return sorted(files) + sorted(folders)
    }
}

// MARK: - When the list appears

extension SourceTextView {
    /// The link whose address is being typed, and what it could lead to.
    struct TypedLink {
        /// Where its opening parenthesis is.
        var paren: Int
        var place: LinkTarget.Place?
        /// Nil until they have been found.
        var targets: [LinkTarget]?
        var loading: Task<Void, Never>?
    }

    /// Call after a key or command that can start an address or a new part of one.
    func addressTyped() {
        guard slash == nil, typedLink == nil, Preference.linkTargets.isOn, isEditable, !hasMarkedText(), let editor = delegate as? EditorView,
              let draft, let address = draft.address() else { return }
        typedLink = TypedLink(paren: editor.index.start(of: editor.index.line(at: selectedRange().location)) + address.paren)
        updateLinkMenu()
    }

    /// The address, if the caret is still in it.
    private var typedAddress: Draft.Address? {
        guard let link = typedLink, let editor = delegate as? EditorView, let draft, let address = draft.addressAtCaret(),
              editor.index.start(of: editor.index.line(at: selectedRange().location)) + address.paren == link.paren else { return nil }
        return address
    }

    var isInTypedLink: Bool { typedAddress != nil }

    /// Call when the text has changed.
    func updateLinkMenu(isNew: Bool = false) {
        guard let link = typedLink else { return }
        guard !hasMarkedText() else { insertMenu?.isHidden = true; return } // it returns when the input method has finished
        guard let address = typedAddress, let storage = textStorage else { return closeInsertMenu() }
        let typed = storage.mutableString.substring(with: NSRange(location: link.paren + 1, length: address.caret - address.paren - 1))
        guard let (place, query) = LinkTarget.Place.read(typed, isImage: address.isImage) else { return closeInsertMenu() }
        guard place == link.place else { return load(place) }
        guard let targets = link.targets else { return }
        let found = LinkTarget.matching(query, in: targets)
        // Nothing is left to choose once an address is complete, and Return should be an ordinary one again.
        guard !found.isEmpty, !found.contains(where: { $0.address == typed }) else { insertMenu?.isHidden = true; return }
        showMenu(found, named: "Link to", isNew: isNew)
    }

    /// Finds what is there, in the background. Leaving the place cancels it.
    private func load(_ place: LinkTarget.Place) {
        typedLink?.loading?.cancel()
        insertMenu?.isHidden = true
        let owner = window?.windowController?.document as? MarkdownDocument, document = owner?.fileURL, folder = document?.deletingLastPathComponent()
        let find: @Sendable () async -> [LinkTarget]
        switch place {
        case .headings(path: ""):
            guard let text = (delegate as? EditorView)?.snapshot() else { return closeInsertMenu() }
            let dialect = owner?.dialect ?? MarkdownDocument.defaultDialect
            find = { await LinkTarget.headings(of: text, as: dialect) }
        case .headings(let path):
            guard let folder else { return closeInsertMenu() }
            let dialect = MarkdownDocument.defaultDialect // as when the link opens it
            find = { await LinkTarget.headings(ofFile: path, in: folder, as: dialect) }
        case .files(let path, let areImages):
            guard let folder else { return closeInsertMenu() } // not saved yet
            find = { await LinkTarget.files(at: path, in: folder, areImages: areImages, except: document) }
        }
        typedLink?.place = place
        typedLink?.targets = nil
        typedLink?.loading = Task { [weak self] in
            let targets = await find()
            guard !Task.isCancelled, let self else { return }
            typedLink?.targets = targets
            updateLinkMenu(isNew: true)
        }
    }

    func insert(_ target: LinkTarget) {
        closeInsertMenu()
        guard edit({ $0.linking(to: target.address, isFolder: target.kind == .folder) }), target.kind == .folder else { return }
        addressTyped() // for what is in it
    }
}
