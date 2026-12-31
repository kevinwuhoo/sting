import AppKit
import MarkdownCore
import WebKit

/// The preview's page made ready for paper: the same document, styles and rules, in a web view of its own. The pane on
/// screen stays as it is. It lays out only what is in view, may be hidden, and may be dark.
@MainActor package enum PrintPage {
    package nonisolated static let margin = 54.0
    /// WebKit fits this many of the page's pixels into a point.
    static let pixelsPerPoint = 1.25

    /// Nothing scrolls on paper, so everything has to fit its width.
    private static let css = WebFile.text(PackageResources.print_css)

    package static func load(_ text: TextSnapshot, as dialect: any Dialect, folder: URL?, allowsRemoteImages: Bool, style: PreviewStyle = PreviewStyle(), paper: NSSize) async throws -> PreviewView {
        let document = await Renderer().render(text, as: dialect)
        let view = PreviewView()
        // As on paper, so that what the script measures is right. Printing is blank without a size.
        view.frame.size = NSSize(width: (paper.width - 2 * margin) * pixelsPerPoint, height: (paper.height - 2 * margin) * pixelsPerPoint)
        view.appearance = NSAppearance(named: .aqua)
        view.pageZoom = 1
        view.configuration.preferences.shouldPrintBackgrounds = true
        view.style = style
        try await view.loadPage(folder: folder, allowsRemoteImages: allowsRemoteImages, extraStyle: css)
        if let all = BlockSplice(from: [], to: document.blocks) { try await view.apply(all, toBlockCount: 0, revealing: nil) }
        if document.blocks.contains(where: { $0.html.contains("<pre lang=\"") }) { try await view.colorAllCode() }
        try await view.finishDrawings()
        try await view.call(script)
        return view
    }

    /// Finishes the page: everything open and loaded, nothing wider than the paper, and page breaks in good places.
    /// Names in the document can shadow the members of `document`, but not of its prototype.
    private static let script = WebFile.text(PackageResources.print_js)
}
