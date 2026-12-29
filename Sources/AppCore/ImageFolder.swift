import AppKit

/// Where Sting saves the images that are added to a document.
struct ImageFolder: Equatable, Sendable {
    /// As the user wrote it: from the document's folder, or from `/` or `~`. Empty for the document's folder itself.
    var path: String

    static let own = ImageFolder(path: ""), images = ImageFolder(path: "images")

    private static let key = "imageFolder"
    @MainActor static var current: ImageFolder {
        get { SourceTextView.defaults.string(forKey: key).map(ImageFolder.init) ?? .images }
        set { SourceTextView.defaults.set(newValue.path, forKey: key) }
    }

    /// `..` goes by the names in the path, as it does in the address of an image, and not through symbolic links.
    func url(for document: URL) -> URL {
        let path = (path as NSString).expandingTildeInPath
        var parts = path.hasPrefix("/") ? ["/"] : document.deletingLastPathComponent().pathComponents
        for part in path.split(separator: "/") where part != "." {
            if part != ".." { parts.append(String(part)) } else if parts.count > 1 { parts.removeLast() }
        }
        return URL(filePath: "/" + parts.dropFirst().joined(separator: "/"), directoryHint: .isDirectory)
    }

    /// The way from one folder to another, for an address. Empty or with a slash at the end.
    /// Names are written as they are on the disk, because elsewhere `images` does not find `Images`.
    static func way(from start: URL, to end: URL) -> String {
        func names(_ folder: URL) -> [String] {
            var place = URL(filePath: "/")
            return ["/"] + folder.pathComponents.dropFirst().map { part in
                place.append(path: part)
                return (try? place.resourceValues(forKeys: [.nameKey]).name) ?? part
            }
        }
        let (start, end) = (names(start), names(end)), shared = zip(start, end).prefix { $0 == $1 }.count
        return (Array(repeating: "..", count: start.count - shared) + end[shared...]).map { $0 + "/" }.joined()
    }
}

/// The rows for it in the Settings window: a menu, and a field for a folder of the user's own.
@MainActor final class ImageFolderSetting: NSObject, NSTextFieldDelegate {
    let menu = NSPopUpButton(), field = NSTextField(), note = NSTextField(wrappingLabelWithString: "Starts at the document’s folder, such as assets/pictures or ../images")
    private let onResize: () -> Void
    private static let fixed = [ImageFolder.images, .own]

    init(onResize: @escaping () -> Void) {
        self.onResize = onResize
        super.init()
        let current = ImageFolder.current
        menu.addItems(withTitles: ["Save in “images” folder", "Save next to the document", "Save in another folder"])
        menu.selectItem(at: Self.fixed.firstIndex(of: current) ?? 2)
        menu.target = self
        menu.action = #selector(choose)
        menu.setAccessibilityLabel("Where to save images")
        field.stringValue = isCustom ? current.path : "assets"
        field.delegate = self
        field.setAccessibilityLabel("Folder for images")
        field.setAccessibilityHelp(note.stringValue)
        field.widthAnchor.constraint(equalToConstant: 220).isActive = true
    }

    var isCustom: Bool { menu.indexOfSelectedItem == Self.fixed.count }

    private var typed: String { field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    @objc private func choose() {
        if typed.isEmpty { field.stringValue = "assets" }
        ImageFolder.current = isCustom ? ImageFolder(path: typed) : Self.fixed[menu.indexOfSelectedItem]
        onResize()
        if isCustom { field.window?.makeFirstResponder(field) }
    }

    /// Applies at once, like everything in this window. An empty field changes nothing.
    func controlTextDidChange(_ notification: Notification) {
        if isCustom, !typed.isEmpty { ImageFolder.current = ImageFolder(path: typed) }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if isCustom { field.stringValue = ImageFolder.current.path }
    }
}
