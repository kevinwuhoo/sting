/// A place in the preview: a block and how far down it (0...1).
public struct BlockPosition: Sendable, Equatable {
    public var block: Int
    public var fraction: Double
    public init(block: Int, fraction: Double) { self.block = block; self.fraction = fraction }
}

/// Converts between fractional source lines and preview positions.
///
/// Each block owns the lines from its start to the next block's start. That way blank lines and link
/// definitions, which render nothing, never leave a gap and the mapping is continuous both ways.
extension RenderedDocument {
    public func position(forLine line: Double) -> BlockPosition? {
        guard let first = blocks.first else { return nil }
        if line <= Double(first.startLine) { return BlockPosition(block: 0, fraction: 0) }
        var lo = 0, hi = blocks.count
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if Double(blocks[mid].startLine) <= line { lo = mid } else { hi = mid }
        }
        let start = blocks[lo].startLine, length = endLine(ofBlock: lo) - start
        let fraction = length > 0 ? (line - Double(start)) / Double(length) : 1
        return BlockPosition(block: lo, fraction: min(max(fraction, 0), 1))
    }

    public func line(for position: BlockPosition) -> Double {
        guard blocks.indices.contains(position.block) else { return 0 }
        if position.block == 0, position.fraction <= 0 { return 0 }
        let start = blocks[position.block].startLine
        return Double(start) + position.fraction * Double(endLine(ofBlock: position.block) - start)
    }

    public func sourceLines(ofBlock i: Int) -> Range<Int> { blocks[i].startLine..<endLine(ofBlock: i) }

    private func endLine(ofBlock i: Int) -> Int {
        i + 1 < blocks.count ? blocks[i + 1].startLine : max(lineCount, blocks[i].startLine)
    }
}
