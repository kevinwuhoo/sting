import AppKit

/// Whether Sting is light or dark. It follows the Mac until the user chooses one of the two.
@MainActor enum Appearance: String, CaseIterable {
    case system, light, dark

    private static let key = "appearance"

    var title: String {
        switch self {
        case .system: "Same as System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    static var current: Appearance {
        get { SourceTextView.defaults.string(forKey: key).flatMap(Appearance.init) ?? .system }
        set {
            SourceTextView.defaults.set(newValue.rawValue, forKey: key)
            apply()
        }
    }

    /// Changes all windows, and the pages in them. Also called at launch, before there is a window, so that none is
    /// drawn in the wrong colours first.
    static func apply() {
        let name: NSAppearance.Name? = switch current { case .system: nil; case .light: .aqua; case .dark: .darkAqua }
        NSApplication.shared.appearance = name.flatMap { NSAppearance(named: $0) }
    }
}
