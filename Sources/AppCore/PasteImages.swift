import AppKit
import ImageIO
import MarkdownCore
import SourceEditing
import UniformTypeIdentifiers

/// Images on the clipboard, or dropped from the Finder.
enum PastedImages: Sendable {
    case files([URL])
    case data(Data, NSPasteboard.PasteboardType)

    /// Nil when there is something else to paste. Text wins, because spreadsheets and office apps add a picture of it.
    @MainActor init?(_ board: NSPasteboard) {
        if board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
            self.init(filesOn: board) // never the picture that comes with a file, which is its icon
        } else if let type = Self.pictureType(on: board), !Self.hasText(board), let data = board.data(forType: type) {
            self = .data(data, type)
        } else {
            return nil
        }
    }

    /// Nil if any of them is not an image that the preview can show.
    @MainActor init?(filesOn board: NSPasteboard) {
        let files = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [NSURL] ?? []).compactMap(\.filePathURL)
        guard !files.isEmpty, files.allSatisfy(Self.isShown) else { return nil }
        self = .files(files)
    }

    private static let shown: [UTType] = [.png, .jpeg, .gif, .webP, .heic, .heif, .tiff, .bmp, .ico, .svg] + [UTType("public.avif")].compactMap { $0 }

    private static func isShown(_ file: URL) -> Bool {
        guard let type = UTType(filenameExtension: file.pathExtension), shown.contains(where: type.conforms) else { return false }
        return (try? file.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    }

    // MARK: The clipboard

    /// Kept as they are. Any other picture becomes a PNG.
    private static let kept: [NSPasteboard.PasteboardType: String] = [.png: "png", .init(UTType.jpeg.identifier): "jpg", .init(UTType.gif.identifier): "gif"]

    static func pictureType(on board: NSPasteboard) -> NSPasteboard.PasteboardType? {
        let types = board.types ?? []
        return [.png, .init(UTType.jpeg.identifier), .init(UTType.gif.identifier), .tiff].first(where: types.contains)
            ?? types.first { UTType($0.rawValue).map { $0.conforms(to: .image) && !$0.conforms(to: .svg) } == true }
    }

    /// An image copied in a browser comes with its address, as text or as HTML. The image itself is what was asked for.
    private static func hasText(_ board: NSPasteboard) -> Bool {
        let text = board.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines.union(["\u{FFFC}"])) ?? ""
        if !text.isEmpty, text != board.string(forType: .URL) { return true }
        return board.string(forType: .html).map { !PastedMarkdown.isImage(html: $0) } ?? false
    }

    // MARK: Saving

    /// Puts them in the folder for images, unless they are there, or in the document's folder or one below it.
    /// If one fails, none is left behind.
    @concurrent func save(for document: URL, in choice: ImageFolder) async throws -> [SavedImage] {
        let own = document.deletingLastPathComponent(), folder = choice.url(for: document), way = ImageFolder.way(from: own, to: folder)
        var saved: [SavedImage] = [], made: [URL] = []
        /// Without where a photo was taken: people share a document's folder, and would not know that this is in it.
        func add(_ data: Data, description: String = "", named name: (Int) -> String) throws {
            if saved.allSatisfy({ $0.copy == nil }) { made = try Self.make(folder, for: own) }
            let copy = try Self.create(PhotoLocation.removed(from: data), in: folder, named: name)
            saved.append(SavedImage(address: LinkTarget.escaped(way + copy.lastPathComponent), description: description, copy: copy, folders: made))
        }
        do {
            switch self {
            case .files(let files):
                for file in files {
                    let name = file.deletingPathExtension().lastPathComponent.precomposedStringWithCanonicalMapping
                    if let path = Self.path(of: file, in: own) ?? Self.path(of: file, in: folder).map({ way + $0 }) {
                        saved.append(SavedImage(address: LinkTarget.escaped(path), description: name))
                    } else {
                        try add(Data(contentsOf: file, options: .mappedIfSafe), description: name) { ($0 == 1 ? name : "\(name) \($0)") + "." + file.pathExtension }
                    }
                }
            case .data(let data, let type):
                // Without spaces, which an address would show as %20.
                let name = document.deletingPathExtension().lastPathComponent.prefix(60).split(whereSeparator: \.isWhitespace).joined(separator: "-")
                let (image, format) = try Self.image(data, type)
                try add(image) { "\(name)-image-\($0).\(format)" }
            }
        } catch {
            saved.discard()
            SavedImage.remove(made)
            throw error
        }
        return saved
    }

    /// Returns the folders that were missing, the innermost first. Never makes one for a document whose own folder is gone.
    private static func make(_ folder: URL, for own: URL) throws -> [URL] {
        var isFolder: ObjCBool = false
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) }
        guard exists(own) else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: own.path]) }
        var missing: [URL] = [], next = folder
        while !exists(next), next.pathComponents.count > 1 {
            missing.append(next)
            next.deleteLastPathComponent()
        }
        guard isFolder.boolValue else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "Images can’t be saved in “\(next.lastPathComponent)”, because it is a file and not a folder."])
        }
        if !missing.isEmpty {
            do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch { SavedImage.remove(missing); throw error }
        }
        return missing
    }

    private static func path(of file: URL, in folder: URL) -> String? {
        func below(_ file: URL, _ folder: URL) -> String? {
            let (file, folder) = (file.pathComponents, folder.pathComponents)
            return file.count > folder.count && file.starts(with: folder) ? file[folder.count...].joined(separator: "/") : nil
        }
        /// Past symbolic links, and in the case that the disk uses.
        func real(_ url: URL) -> URL { (try? url.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath).map { URL(filePath: $0) } ?? url }
        return below(file.standardizedFileURL, folder.standardizedFileURL) ?? below(real(file), real(folder))
    }

    /// Writes a new file under the first name that is free. It never replaces one, even if that appears at the same moment.
    private static func create(_ data: Data, in folder: URL, named name: (Int) -> String) throws -> URL {
        var number = 1
        while true {
            let file = folder.appending(path: name(number), directoryHint: .notDirectory), path = file.path(percentEncoded: false)
            func failure(_ code: CocoaError.Code) -> CocoaError { CocoaError(code, userInfo: [NSFilePathErrorKey: path]) }
            let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
            guard descriptor >= 0 else {
                switch errno {
                case EEXIST: number += 1; continue
                case EACCES, EPERM: throw failure(.fileWriteNoPermission)
                case EROFS: throw failure(.fileWriteVolumeReadOnly)
                case ENOSPC, EDQUOT: throw failure(.fileWriteOutOfSpace)
                default: throw failure(.fileWriteUnknown)
                }
            }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            do {
                try handle.write(contentsOf: data)
                try handle.close()
                return file
            } catch {
                unlink(path)
                throw failure((error as? CocoaError)?.code ?? .fileWriteUnknown)
            }
        }
    }

    private static func image(_ data: Data, _ type: NSPasteboard.PasteboardType) throws -> (data: Data, format: String) {
        let unreadable = CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "The image on the clipboard can’t be read."])
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw unreadable }
        let images = (0..<CGImageSourceGetCount(source)).map { index in
            let info = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
            func number(_ key: CFString) -> Int { info[key] as? Int ?? 0 }
            return (index: index, size: max(number(kCGImagePropertyPixelWidth), number(kCGImagePropertyPixelHeight)), orientation: number(kCGImagePropertyOrientation))
        }
        // A TIFF can hold the same image in several sizes.
        guard let best = images.max(by: { $0.size < $1.size }), best.size > 0 else { throw unreadable }
        if let format = kept[type] { return (data, format) }
        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else { throw unreadable }
        if best.orientation > 1 { // PNG has no reliable way to say it
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: best.size] as CFDictionary
            guard let turned = CGImageSourceCreateThumbnailAtIndex(source, best.index, options) else { throw unreadable }
            CGImageDestinationAddImage(destination, turned, nil)
        } else {
            CGImageDestinationAddImageFromSource(destination, source, best.index, nil)
        }
        guard CGImageDestinationFinalize(destination) else { throw unreadable }
        return (png as Data, "png")
    }
}

struct SavedImage: Sendable {
    var address: String, description = ""
    /// The file that was made for it.
    var copy: URL?
    /// The folders that were made for it and the images saved with it, the innermost first.
    var folders: [URL] = []

    /// Only while they are empty.
    static func remove(_ folders: [URL]) { for folder in folders { rmdir(folder.path(percentEncoded: false)) } }
}

extension [SavedImage] {
    func discard() {
        for image in self { if let copy = image.copy { unlink(copy.path(percentEncoded: false)) } }
        SavedImage.remove(first { $0.copy != nil }?.folders ?? [])
    }
}

/// Where a photo was taken, which cameras and phones write into the file.
enum PhotoLocation {
    /// The rest of the file stays as it is. Only PNG has to be written again, with the same pixels.
    /// Formats that macOS cannot change this in, such as WebP, are returned as they are, and so are animated PNGs. Of a TIFF only the first page changes.
    static func removed(from data: Data) -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let type = CGImageSourceGetType(source), isIn(source),
              let old = CGImageSourceCopyMetadataAtIndex(source, 0, nil), let metadata = CGImageMetadataCreateMutableCopy(old) else { return data }
        for tag in tags(old) { CGImageMetadataRemoveTagWithPath(metadata, nil, tag as CFString) }
        let new = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(new, type, CGImageSourceGetCount(source), nil) else { return data }
        if type as String == UTType.png.identifier {
            guard CGImageSourceGetCount(source) == 1, let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return data }
            let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
            CGImageDestinationAddImageAndMetadata(destination, image, metadata, info.filter { [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight].contains($0.key) } as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return data }
        } else {
            guard CGImageDestinationCopyImageSource(destination, source, [kCGImageDestinationMetadata: metadata, kCGImageDestinationMergeMetadata: false] as CFDictionary, nil) else { return data }
        }
        return new as Data
    }

    static func isIn(_ source: CGImageSource) -> Bool {
        if let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any], info[kCGImagePropertyGPSDictionary] != nil { return true }
        return CGImageSourceCopyMetadataAtIndex(source, 0, nil).map { !tags($0).isEmpty } ?? false
    }

    private static func tags(_ metadata: CGImageMetadata) -> [String] {
        let places: Set = ["photoshop:City", "photoshop:State", "photoshop:Country", "Iptc4xmpCore:Location", "Iptc4xmpCore:CountryCode", "Iptc4xmpExt:LocationCreated", "Iptc4xmpExt:LocationShown"]
        var found: [String] = []
        CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, nil) { path, _ in
            let path = path as String
            if path.hasPrefix("exif:GPS") || places.contains(path) { found.append(path) }
            return true
        }
        return found
    }
}

extension SourceTextView {
    /// False when the clipboard should be pasted in another way.
    func pasteImages(from board: NSPasteboard) -> Bool {
        guard let images = PastedImages(board) else { return false }
        if add(images) { return true }
        guard case .data = images else { return false } // the names of files are useful in code
        NSSound.beep()
        return true
    }

    /// Images from other apps are left to AppKit: they come with an address, or as a promise that may need a download.
    public override func performDragOperation(_ info: any NSDraggingInfo) -> Bool {
        guard isEditable, let images = PastedImages(filesOn: info.draggingPasteboard) else { return super.performDragOperation(info) }
        setSelectedRange(NSRange(location: characterIndexForInsertion(at: convert(info.draggingLocation, from: nil)), length: 0))
        guard add(images) else { return super.performDragOperation(info) }
        super.draggingExited(info) // takes away the mark where they would go
        window?.makeFirstResponder(self)
        return true
    }

    /// Saves the images in the background and then refers to them at the selection. False where images cannot be, as in code.
    private func add(_ images: PastedImages) -> Bool {
        guard isEditable, !hasMarkedText(), selectedRanges.count == 1, let editor = delegate as? EditorView,
              draft?.placing([(address: "a", description: "")]) != nil else { return false }
        let document = window?.windowController?.document as? NSDocument
        guard var file = document?.fileURL else {
            show(CocoaError(.fileWriteUnknown, userInfo: [
                NSLocalizedDescriptionKey: "Save the document before you add images.",
                NSLocalizedRecoverySuggestionErrorKey: "The place where Sting saves images depends on the document’s folder, and this document has no folder yet.",
            ]), in: document)
            return true
        }
        let folder = ImageFolder.current, selection = selectedRange(), version = editor.version, place = editor.hold(selection)
        let earlier = editor.savingImages
        editor.savingImages = Task {
            await earlier?.value // so that they stay in order
            do {
                var saved: [SavedImage]
                while true {
                    saved = try await images.save(for: file, in: folder)
                    while hasMarkedText() { try? await Task.sleep(for: .milliseconds(30)) }
                    guard let now = document?.fileURL, now.deletingLastPathComponent() != file.deletingLastPathComponent() else { break }
                    saved.discard() // the document has moved meanwhile
                    file = now
                }
                let range = editor.release(place), isOpen = window?.windowController?.document === document
                if !isOpen || !refer(to: saved, at: range, movesCaret: editor.version == version && selectedRange() == selection) {
                    saved.discard()
                    if isOpen { NSSound.beep() }
                }
            } catch {
                _ = editor.release(place)
                show(error, in: document)
            }
        }
        return true
    }

    /// False if the text has changed so much that they cannot go there any more.
    private func refer(to images: [SavedImage], at range: NSRange, movesCaret: Bool) -> Bool {
        let kept = selectedRange()
        var isDone = false, end = 0
        undoManager?.asOneStep {
            isDone = edit { _ in
                guard var change = draft(at: [range])?.placing(images.map { ($0.address, $0.description) }) else { return nil }
                end = change.edits.reduce(0) { max($0, $1.range.location + $1.text.utf16.count) }
                if !movesCaret { // the user has gone on
                    let shift = change.edits.filter { $0.range.upperBound <= kept.location }.reduce(0) { $0 + $1.text.utf16.count - $1.range.length }
                    change.selections = [NSRange(location: kept.location + shift, length: kept.length)]
                }
                return change
            }
        }
        if isDone { (delegate as? EditorView)?.movePlaces(at: range, to: end - 1) } // in this image, so that the next one goes behind it
        return isDone
    }

    private func show(_ error: any Error, in document: NSDocument?) {
        guard let document, let window, window.windowController?.document === document else { return } // closed meanwhile
        document.presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
    }
}

extension UndoManager {
    /// In an idle app the usual per-event undo group stays open until the next event, and would take that in too.
    func asOneStep(_ change: () -> Void) {
        let ownsGroup = groupingLevel == 0
        if ownsGroup { groupsByEvent = false; beginUndoGrouping() }
        change()
        if ownsGroup { endUndoGrouping(); groupsByEvent = true }
    }
}
