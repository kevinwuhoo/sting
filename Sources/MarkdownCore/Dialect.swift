import Foundation

/// A flavour of Markdown. GitHub's is the only one so far; Slack mrkdwn and others would conform to this.
public protocol Dialect: Sendable {
    func render(_ utf8: UnsafeBufferPointer<UInt8>) -> RenderedDocument
    /// Renders only `region.sourceLines`, given as `utf8`. Returns nil unless applying the result to `document`
    /// gives what `render` would for the whole text.
    func render(_ utf8: UnsafeBufferPointer<UInt8>, for region: EditRegion, in document: RenderedDocument) -> BlockPatch?
    /// Counts the words that a reader reads. Only a text `isFromTop` of its document can start with frontmatter.
    func count(_ utf8: UnsafeBufferPointer<UInt8>, isFromTop: Bool) -> TextCount
}

extension Dialect {
    public func render(_ utf8: UnsafeBufferPointer<UInt8>, for region: EditRegion, in document: RenderedDocument) -> BlockPatch? { nil }
}

/// Runs parsing off the main thread, one document at a time.
///
/// It keeps no memory of what the preview shows. The caller passes that in, so a failed preview update
/// can never leave the two disagreeing.
public actor Renderer {
    private let queue = DispatchSerialQueue(label: "markdown.render", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    public init() {}

    public func render(_ text: TextSnapshot, as dialect: some Dialect) -> RenderedDocument {
        text.withUTF8(dialect.render)
    }

    /// `text` holds `region.sourceLines`. Nil when only a full render will do.
    public func render(_ text: TextSnapshot, for region: EditRegion, in document: RenderedDocument, as dialect: some Dialect) -> BlockPatch? {
        text.withUTF8 { dialect.render($0, for: region, in: document) }
    }

    public func count(_ text: TextSnapshot, isFromTop: Bool = true, as dialect: some Dialect) -> TextCount {
        text.withUTF8 { dialect.count($0, isFromTop: isFromTop) }
    }

    public func splice(from shown: RenderedDocument, to document: RenderedDocument) -> BlockSplice? {
        BlockSplice(from: shown.blocks, to: document.blocks)
    }
}
