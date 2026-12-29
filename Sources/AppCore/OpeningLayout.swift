import Foundation

/// The layout that documents open in. Split until the user chooses another. Changing the layout of a window is separate.
@MainActor enum OpeningLayout: String, CaseIterable {
    case editor, split, preview, last

    var title: String {
        switch self {
        case .editor: "Editor"
        case .split: "Split"
        case .preview: "Preview"
        case .last: "Layout used last"
        }
    }

    private var layout: DocumentWindowController.Layout? {
        switch self { case .editor: .editor; case .split: .split; case .preview: .preview; case .last: nil }
    }

    private static let key = "openingLayout", lastKey = "lastLayout"

    static var current: OpeningLayout {
        get { SourceTextView.defaults.string(forKey: key).flatMap(OpeningLayout.init) ?? .split }
        set { SourceTextView.defaults.set(newValue.rawValue, forKey: key) }
    }

    /// What the user last chose in the toolbar or the View menu, in any window. It is always noted, so that "used last"
    /// is right from the moment it is chosen. A layout that Sting changed by itself, after a double-click, does not count.
    static var lastUsed: DocumentWindowController.Layout {
        get { SourceTextView.defaults.string(forKey: lastKey).flatMap(OpeningLayout.init)?.layout ?? .split }
        set {
            guard newValue != lastUsed, let new = allCases.first(where: { $0.layout == newValue }) else { return }
            SourceTextView.defaults.set(new.rawValue, forKey: lastKey)
        }
    }

    /// A new document needs a place to type, so it never opens as a preview only.
    static func layout(hasFile: Bool) -> DocumentWindowController.Layout {
        let layout = current.layout ?? lastUsed
        return layout == .preview && !hasFile ? .split : layout
    }
}
