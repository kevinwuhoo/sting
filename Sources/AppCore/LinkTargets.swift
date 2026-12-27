import AppKit
import DocumentIO
import MarkdownCore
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

    static func headings(of text: TextSnapshot, path: String = "") async -> [LinkTarget] {
        let headings = await renderer.render(text, as: GFMDialect()).outline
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
    @concurrent static func headings(ofFile path: String, in folder: URL) async -> [LinkTarget] {
        let file = folder.appending(path: path).resolvingSymlinksInPath()
        guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), info.isRegularFile == true, info.fileSize ?? .max <= 5_000_000,
              let data = try? Data(contentsOf: file), let text = try? TextFile(decoding: data).text, !Task.isCancelled else { return [] }
        return await headings(of: TextSnapshot(copying: text as NSString), path: path)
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

// MARK: - The text

extension Draft {
    /// The address of an inline link or image with the caret in it. Offsets are in the line.
    struct Address {
        var paren: Int, caret: Int, isImage: Bool
        /// Where the address ends, and the link itself. Nil while it has no closing parenthesis.
        var end: Int?, linkEnd: Int?
    }

    /// Nil in code, frontmatter and HTML, like the other typing help.
    func address() -> Address? {
        guard let address = addressAtCaret() else { return nil }
        let line = selections[0].start.line, own = head(line)
        guard !isInnerCode(line), !blocks().html.contains(line),
              !InlineSpan.find(in: units(line), from: own.body).contains(where: { $0.kind == .code && $0.all.contains(address.paren) }) else { return nil }
        let item = own.marker == nil ? itemColumn(above: line, depth: own.depth, column: own.column) : own.column
        return own.column < item + 4 || continuesParagraph(line, above: line - 1) ? address : nil // or it is indented code
    }

    /// The same without a look at what is around it, which cannot change while the caret stays in the address.
    func addressAtCaret() -> Address? {
        guard selections.count == 1, let s = selections.first, s.isCaret, index.isProse(s.start.line) else { return nil }
        let u = units(s.start.line), caret = s.start.offset
        func isEscaped(_ i: Int) -> Bool { !u[..<i].reversed().prefix { $0 == 92 }.count.isMultiple(of: 2) }
        /// The brackets that are still open before `end`, from the inside out.
        func openers(_ open: UInt16, _ close: UInt16, before end: Int) -> [Int] {
            var depth = 0, found: [Int] = []
            for i in (max(0, end - 1_000)..<end).reversed() where (u[i] == open || u[i] == close) && !isEscaped(i) {
                if u[i] == close { depth += 1 } else if depth > 0 { depth -= 1 } else { found.append(i) }
            }
            return found
        }
        let parens = openers(40, 41, before: caret)
        guard let inside = parens.firstIndex(where: { $0 > 0 && u[$0 - 1] == 93 && !isEscaped($0 - 1) }), let bracket = openers(91, 93, before: parens[inside] - 1).first else { return nil }
        let paren = parens[inside]
        var address = Address(paren: paren, caret: caret, isImage: bracket > 0 && u[bracket - 1] == 33 && !isEscaped(bracket - 1))

        var end = caret, depth = inside // the address can hold parentheses itself
        while end < u.count, !u[end].isBlank, u[end] != 41 || depth > 0 {
            if u[end] == 92 { end += 1 } else if u[end] == 40 { depth += 1 } else if u[end] == 41 { depth -= 1 }
            end += 1
        }
        // A title may follow.
        if end < u.count, let rest = String(decoding: u[end...], as: UTF16.self).prefixMatch(of: /(?:[ \t]+(?:"[^"]*"|'[^']*'))?[ \t]*\)/) {
            (address.end, address.linkEnd) = (end, end + rest.output.utf16.count)
        }
        return address
    }

    /// Puts the target in the place of the address. The caret goes behind the link, or to the end of a folder's path, where more can follow.
    func linking(to target: LinkTarget) -> TextChange? {
        guard let old = addressAtCaret() else { return nil }
        let line = selections[0].start.line, isFinished = target.kind != .folder, new = Units(target.address), end = old.end ?? old.caret
        var draft = self
        draft.replace(line, old.paren + 1..<end, with: new + (isFinished && old.linkEnd == nil ? [41] : []))
        let addressEnd = old.paren + 1 + new.count, caret = Point(line: line, offset: isFinished ? addressEnd + (old.linkEnd.map { $0 - end } ?? 1) : addressEnd)
        draft.selections = [Selection(start: caret, end: caret, isCaret: true)]
        return draft.change(movesCaret: true)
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
        typedLink = TypedLink(paren: editor.index.start(of: draft.selections[0].start.line) + address.paren)
        updateLinkMenu()
    }

    /// The address, if the caret is still in it.
    private var typedAddress: Draft.Address? {
        guard let link = typedLink, let editor = delegate as? EditorView, let draft, let address = draft.addressAtCaret(),
              editor.index.start(of: draft.selections[0].start.line) + address.paren == link.paren else { return nil }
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
        let document = (window?.windowController?.document as? NSDocument)?.fileURL, folder = document?.deletingLastPathComponent()
        let find: @Sendable () async -> [LinkTarget]
        switch place {
        case .headings(path: ""):
            guard let text = (delegate as? EditorView)?.snapshot() else { return closeInsertMenu() }
            find = { await LinkTarget.headings(of: text) }
        case .headings(let path):
            guard let folder else { return closeInsertMenu() }
            find = { await LinkTarget.headings(ofFile: path, in: folder) }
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
        guard edit({ $0.linking(to: target) }), target.kind == .folder else { return }
        addressTyped() // for what is in it
    }
}
