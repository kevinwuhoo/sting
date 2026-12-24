/// One top-level piece of the preview.
public struct Block: Sendable, Equatable {
    public var html: String
    public var hash: UInt64
    /// Zero-based source line where the block starts.
    public var startLine: Int

    public init(html: String, startLine: Int) {
        self.html = html
        self.startLine = startLine
        hash = Self.hash(html)
    }

    /// Line numbers are ignored: a block that only moved needs no DOM change.
    func rendersSame(as other: Block) -> Bool { hash == other.hash && html == other.html }

    private static func hash(_ s: String) -> UInt64 {
        var s = s
        return s.withUTF8 { b in
            var h: UInt64 = 0xcbf2_9ce4_8422_2325
            let raw = UnsafeRawBufferPointer(b)
            var i = 0
            while i + 8 <= raw.count {
                h = (h ^ raw.loadUnaligned(fromByteOffset: i, as: UInt64.self)) &* 0x9E37_79B9_7F4A_7C15
                h ^= h >> 29
                i += 8
            }
            while i < raw.count { h = (h ^ UInt64(raw[i])) &* 0x100_0000_01b3; i += 1 }
            return h
        }
    }
}

public struct RenderedDocument: Sendable {
    public var blocks: [Block]
    public var lineCount: Int

    public init(blocks: [Block], lineCount: Int) {
        self.blocks = blocks
        self.lineCount = lineCount
    }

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
