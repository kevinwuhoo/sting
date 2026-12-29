/// Shows one diagram enlarged over the preview. Part of the preview's page, but not of an exported or printed one.
enum DiagramZoom {
    /// Sent with whether a diagram is enlarged now.
    static let messageName = "zoomed"

    /// The dialog is made when it is needed and lies outside the document, so it changes no heights and moves nothing.
    /// It holds a copy of the diagram's image, which stays an image.
    static let script = WebFile.text(PackageResources.diagram_zoom_js, ["MESSAGE": messageName])

    static let css = WebFile.text(PackageResources.diagram_zoom_css)
}
