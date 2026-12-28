import Foundation

/// One top-level piece of the preview.
public struct Block: Sendable, Equatable {
    public var html: String
    /// Zero-based source line where the block starts.
    public var startLine: Int
    /// The anchors of the headings in it.
    var headings: [HeadingSlugs.Heading]
    /// False for a table right below a paragraph. Its header row was the last line of that paragraph until the
    /// parser reached the next line, and without the paragraph it could be a list, HTML or code instead.
    var startsAlone = true
    /// Footnotes with task boxes that render far below their source. Line edits in between change their distance.
    var hasTasksAbove = false

    public init(html: String, startLine: Int) { self.init(html: html, startLine: startLine, headings: []) }

    init(html: String, startLine: Int, headings: [HeadingSlugs.Heading]) {
        self.html = html
        self.html.makeContiguousUTF8() // for rendersSame
        self.startLine = startLine
        self.headings = headings
    }

    /// Line numbers are ignored: a block that only moved needs no DOM change. Compares bytes, because `==` on
    /// strings also accepts another Unicode spelling of the same text.
    func rendersSame(as other: Block) -> Bool {
        html.utf8.withContiguousStorageIfAvailable { a in
            other.html.utf8.withContiguousStorageIfAvailable { b in
                a.count == b.count && (a.isEmpty || memcmp(a.baseAddress!, b.baseAddress!, a.count) == 0)
            }
        } == true
    }
}

public struct RenderedDocument: Sendable, Equatable {
    public var blocks: [Block]
    public var lineCount: Int
    /// The top-level headings, in order. Those inside quotes and lists are left out, as they have no anchors either.
    public internal(set) var outline: [OutlineHeading] = []

    // What `region(for:)` needs to know about the rest of the document.
    /// Where the text after any frontmatter starts. If above 0, the first block is the frontmatter.
    var bodyStart = 0
    /// Lines that may define a link or a footnote.
    var definitionLines: [Int] = []
    var slugs = HeadingSlugs()
    var isCutShort = false

    public init(blocks: [Block], lineCount: Int) {
        self.blocks = blocks
        self.lineCount = lineCount
    }

    /// Where the heading with this anchor starts.
    public func line(ofHeading anchor: String) -> Int? { blocks.first { $0.headings.contains { $0.id == anchor } }?.startLine }

    public static let empty = RenderedDocument(blocks: [], lineCount: 0)
}

/// Replace `removed` blocks at `start` with `inserted`.
public struct BlockSplice: Sendable, Equatable {
    public var start: Int
    public var removed: Int
    public var inserted: [String]

    /// The smallest single splice that turns `old` into `new`, or nil when they render the same.
    public init?(from old: [Block], to new: [Block]) {
        let shorter = min(old.count, new.count)
        var prefix = 0
        while prefix < shorter, old[prefix].rendersSame(as: new[prefix]) { prefix += 1 }
        if prefix == old.count, prefix == new.count { return nil }
        var suffix = 0
        while suffix < shorter - prefix,
              old[old.count - 1 - suffix].rendersSame(as: new[new.count - 1 - suffix]) { suffix += 1 }
        start = prefix
        removed = old.count - prefix - suffix
        inserted = new[prefix..<(new.count - suffix)].map(\.html)
    }
}
