import Foundation

/// A flavour of Markdown. GitHub's is the only one so far; Slack mrkdwn and others would conform to this.
public protocol Dialect: Sendable {
    func render(_ utf8: UnsafeBufferPointer<UInt8>) -> RenderedDocument
}

public struct RenderUpdate: Sendable {
    public var document: RenderedDocument
    /// Nil when the preview already shows this content.
    public var splice: BlockSplice?
}

/// Runs parsing off the main thread, one document at a time.
///
/// It keeps no memory of what the preview shows. The caller passes that in, so a failed preview update
/// can never leave the two disagreeing.
public actor Renderer {
    private let queue = DispatchSerialQueue(label: "markdown.render", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    public init() {}

    public func render(_ text: TextSnapshot, as dialect: some Dialect, replacing shown: RenderedDocument) -> RenderUpdate {
        let document = text.withUTF8(dialect.render)
        return RenderUpdate(document: document, splice: BlockSplice(from: shown.blocks, to: document.blocks))
    }
}
