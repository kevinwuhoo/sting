import AppKit
import PreviewCore

/// The size of the text in every window, in points of the source font. The preview is zoomed by the same ratio.
@MainActor enum TextSize {
    static let steps: [Double] = [10, 11, 12, 13, 14, 16, 18, 21, 24, 28]
    static let actual = 13.0
    private static let key = "textSize"

    /// Read once, before the first window lays out its text.
    static var current = saved { didSet { SyntaxTheme.base = SyntaxTheme.attributes(size: current) } }

    /// The nearest step, in case the setting comes from elsewhere.
    static var saved: Double {
        let size = DocumentWindowController.defaults.double(forKey: key)
        return size > 0 ? steps.min { abs($0 - size) < abs($1 - size) }! : actual
    }

    static var bigger: Double? { steps.first { $0 > current } }
    static var smaller: Double? { steps.last { $0 < current } }
    static var zoom: Double { current / actual }

    /// Changes all windows, also those in the background and in other tabs.
    static func change(to size: Double?) {
        guard let size, size != current else { return }
        current = size
        DocumentWindowController.defaults.set(size, forKey: key)
        for window in NSApp.windows { (window.windowController as? DocumentWindowController)?.applyTextSize() }
    }
}

extension PreviewView {
    /// Zoom outlasts the page and its process. To the page it looks like a resized window.
    func applyTextSize() { if pageZoom != TextSize.zoom { pageZoom = TextSize.zoom } }
}
