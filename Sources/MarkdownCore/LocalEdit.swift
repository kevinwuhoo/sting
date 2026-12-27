import Frontmatter

/// An edit in whole lines: the `old` lines were replaced by `newCount` lines starting at the same place.
public struct LineChange: Sendable, Equatable {
    public var old: Range<Int>
    public var newCount: Int
    public init(old: Range<Int>, newCount: Int) { self.old = old; self.newCount = newCount }

    /// How far the lines after the edit moved.
    public var delta: Int { newCount - old.count }

    /// This edit and a later one as a single edit that covers both.
    public func followed(by next: LineChange) -> LineChange {
        let start = min(old.lowerBound, next.old.lowerBound)
        let end = max(old.lowerBound + newCount, next.old.upperBound) // in the text between the two
        return LineChange(old: start..<end - delta, newCount: end + next.delta - start)
    }
}

/// The part of a document that has to be rendered again after an edit.
///
/// cmark reads line by line, and opening a top-level block closes everything before it. So text can be rendered
/// alone from a line where such a block starts, up to a line where one starts both before and after the edit.
/// That line then opens the same block both times, unless it does not start alone (see `Block.startsAlone`).
public struct EditRegion: Sendable, Equatable {
    /// The blocks to replace.
    var blocks: Range<Int>
    /// Their source lines before the edit.
    var oldLines: Range<Int>
    var delta: Int
    /// A block must still start on the line after the region. False when the region reaches the end of the text.
    var endsAtBlock: Bool

    /// The lines after the region stay part of the source, because the parser needs them to see that a block
    /// starts there. A table takes two lines to recognise.
    public var sourceLines: Range<Int> { oldLines.lowerBound..<oldLines.upperBound + delta + (endsAtBlock ? 2 : 0) }
}

/// New blocks for an `EditRegion`.
public struct BlockPatch: Sendable {
    var region: EditRegion
    var blocks: [Block]
    var removedSlugs: [String]
    var addedSlugs: [String]
    var outline: [OutlineHeading]
    /// Nil when the page already shows this content.
    public var splice: BlockSplice?
}

extension RenderedDocument {
    /// Nil when the edit may change how other parts of the document read.
    public func region(for change: LineChange) -> EditRegion? {
        let first = change.old.lowerBound
        guard !isCutShort, first >= bodyStart, change.delta == 0 || blocks.last?.hasTasksAbove != true else { return nil }
        // A document that starts with "---" can gain frontmatter from an edit to any of its first lines.
        if bodyStart == 0, first < FrontmatterRule.maxLines, let top = blocks.first, top.startLine == 0, top.html.hasPrefix("<hr") { return nil }

        // The block that was open when the parser reached the edit, or the start of the text below the frontmatter.
        let body = bodyStart > 0 ? 1 : 0
        var lower = max(body, firstBlock(startingAt: first) - 1)
        if lower > body, !blocks[lower].startsAlone { lower -= 1 }
        let isBelowFirstBlock = lower < blocks.count && blocks[lower].startLine < first
        let start = isBelowFirstBlock ? blocks[lower].startLine : bodyStart

        var upper = firstBlock(startingAt: change.old.upperBound)
        if upper < blocks.count, !blocks[upper].startsAlone { upper += 1 }
        // Footnotes that render last without being last in the source count as starting after the final line.
        let endsAtBlock = upper < blocks.count && blocks[upper].startLine < lineCount
        let lines = start..<(endsAtBlock ? blocks[upper].startLine : lineCount)

        // Definitions and footnotes affect the whole document. cmark counts the inner reference in "[^[^1]]" but
        // cuts the output off after "[^[".
        if !definitionLines.isEmpty {
            guard !definitionLines.contains(where: lines.contains),
                  !blocks[lower..<upper].contains(where: { $0.html.contains("class=\"footnote-ref\"") || $0.html.contains("[^") }) else { return nil }
        }
        return EditRegion(blocks: lower..<upper, oldLines: lines, delta: change.delta, endsAtBlock: endsAtBlock)
    }

    /// The first block that starts at `line` or later.
    private func firstBlock(startingAt line: Int) -> Int {
        var lo = 0, hi = blocks.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if blocks[mid].startLine < line { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    public mutating func apply(_ patch: BlockPatch) {
        let region = patch.region
        blocks.replaceSubrange(region.blocks, with: patch.blocks)
        slugs.replace(patch.removedSlugs, with: patch.addedSlugs)
        outline.replace(region.oldLines, with: patch.outline, delta: region.delta)
        guard region.delta != 0 else { return }
        lineCount += region.delta
        for i in (region.blocks.lowerBound + patch.blocks.count)..<blocks.count { blocks[i].startLine += region.delta }
        for i in definitionLines.indices where definitionLines[i] >= region.oldLines.upperBound { definitionLines[i] += region.delta }
    }
}
