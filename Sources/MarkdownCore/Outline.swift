/// A heading as the table of contents lists it.
public struct OutlineHeading: Sendable, Equatable {
    public var level: Int
    /// Without formatting. An image counts as its alt text.
    public var title: String
    /// Zero-based source line.
    public var line: Int
    /// What a link to it needs after the `#`. Nil if its text has nothing to make one from.
    public var anchor: String?

    public init(level: Int, title: String, line: Int, anchor: String? = nil) { (self.level, self.title, self.line, self.anchor) = (level, title, line, anchor) }

    func matches(_ other: OutlineHeading) -> Bool { level == other.level && title == other.title }
}

/// Where a new list of headings differs from an old one, apart from line numbers.
public struct OutlineChange: Equatable {
    public var old, new: Range<Int>

    public init(from old: [OutlineHeading], to new: [OutlineHeading]) {
        let shorter = min(old.count, new.count)
        var prefix = 0, suffix = 0
        while prefix < shorter, old[prefix].matches(new[prefix]) { prefix += 1 }
        while suffix < shorter - prefix, old[old.count - 1 - suffix].matches(new[new.count - 1 - suffix]) { suffix += 1 }
        self.old = prefix..<old.count - suffix
        self.new = prefix..<new.count - suffix
    }
}

extension [OutlineHeading] {
    /// How many headings start above `line`.
    public func count(above line: Int) -> Int {
        var lo = 0, hi = count
        while lo < hi {
            let mid = (lo + hi) / 2
            if self[mid].line < line { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Replaces the headings in `lines` and moves those below by `delta`.
    mutating func replace(_ lines: Range<Int>, with new: [OutlineHeading], delta: Int) {
        let old = count(above: lines.lowerBound)..<count(above: lines.upperBound)
        if !old.isEmpty || !new.isEmpty { replaceSubrange(old, with: new) }
        guard delta != 0 else { return }
        for i in (old.lowerBound + new.count)..<count { self[i].line += delta }
    }
}
