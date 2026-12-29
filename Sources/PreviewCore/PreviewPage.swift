import MarkdownCore

/// The page the preview loads once. After that only changed blocks are sent to it.
package enum PreviewPage {
    /// `extraStyle` comes after the theme and before the user's own CSS.
    static func html(nonce: String, style: PreviewStyle, extraStyle: String) -> String {
        let sheets = [style.theme.css, extraStyle.isEmpty ? nil : extraStyle, style.own?.text].compactMap(\.self)
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8"><meta name="color-scheme" content="light dark">
        <style nonce="\(nonce)">\(css)\n\(scrollingCSS)\n\(CopyButton.css)\n\(DiagramZoom.css)</style>\(sheets.map { "<style nonce=\"\(nonce)\">\($0)</style>" }.joined())</head><body><main></main></body></html>
        """
    }

    /// Scripts never run in the page, and nothing loads from the network unless the user allows remote images.
    static func contentSecurityPolicy(nonce: String, allowsRemoteImages: Bool) -> String {
        "default-src 'none'; style-src 'nonce-\(nonce)'; img-src \(PreviewSchemeHandler.scheme): data:\(allowsRemoteImages ? " https:" : ""); base-uri 'none'; form-action 'none'"
    }

    /// Runs in an isolated world, but shares the page's `document`, where an element's name can shadow a method.
    /// So everything needed from `document` is taken once, before any content exists, and blocks are held by
    /// reference rather than looked up.
    static let script = WebFile.text(PackageResources.preview_js, [
        "TASK_ATTRIBUTE": TaskBox.attribute,
        "GLIDE_STIFFNESS": "\(glideStiffness)",
        "DOUBLE_CLICK": DoubleClick.script,
        "DIAGRAM_ZOOM": DiagramZoom.script,
        "LINK_TIP": LinkTip.script,
        "COPY_BUTTON": CopyButton.script,
        "FIND_MATCHES": PreviewMatches.script,
    ])

    /// Of the spring that moves the page when it follows the source. The source follows the page with the same one.
    package static let glideStiffness = 16.0

    /// How a document looks. An exported file has the same, but not `scrollingCSS`.
    static let css = WebFile.text(PackageResources.preview_css)

    /// Lets WebKit lay out only the groups near the visible part.
    private static let scrollingCSS = WebFile.text(PackageResources.scrolling_css)
}
