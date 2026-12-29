import Foundation

/// Which lines of a text are new or changed, to show the reader what another program did to a file.
///
/// A change is a range of lines in the new text. An empty one is a place where lines were removed and nothing came
/// instead. Changes to empty lines alone are left out, because nobody would see a difference.
public enum ChangedLines {
    /// Longer texts are not compared, which would hold up the reload. This many take a few milliseconds. In UTF-16 units.
    public static let maxLength = 2_000_000
    /// More changes than this are not worth telling apart. The first ones count.
    static let most = 1_000

    /// `old` and `new` are whole lines, and `firstLine` is the number of the first one. Nothing is left of the old text
    /// if they are all there is and have nothing in common. Then no line stands out, and the result is empty.
    public static func find(from old: String, to new: String, firstLine: Int, isWholeText: Bool) -> [Range<Int>] {
        let old = Lines(old), new = Lines(new)
        let hunks = hunks(from: old.hashes, to: new.hashes)
        if isWholeText {
            let texts = new.isBlank.count { !$0 }, changed = hunks.reduce(0) { $0 + new.isBlank[$1.new].count { !$0 } }
            if changed == texts { return [] }
        }

        var found: [Range<Int>] = []
        for hunk in hunks {
            var start = hunk.new.lowerBound, end = hunk.new.upperBound
            while start < end, new.isBlank[start] { start += 1 }
            while end > start, new.isBlank[end - 1] { end -= 1 }
            if start == end {
                guard hunk.old.contains(where: { !old.isBlank[$0] }) else { continue }
                // Right above the text that follows.
                while end < new.isBlank.count, new.isBlank[end] { end += 1 }
                if let last = found.last, last.upperBound == end || !last.isEmpty && new.isBlank[last.upperBound..<end].allSatisfy(\.self) { continue }
                found.append(end..<end)
            } else if let last = found.last, new.isBlank[last.upperBound..<start].allSatisfy(\.self) {
                // Also takes the place of a removal right above it.
                found[found.count - 1] = (last.isEmpty ? start : last.lowerBound)..<end
            } else {
                found.append(start..<end)
            }
        }
        return found.prefix(most).map { $0.lowerBound + firstLine..<$0.upperBound + firstLine }
    }

    private struct Lines {
        var hashes: [Int] = [], isBlank: [Bool] = []

        init(_ text: String) {
            var text = text
            text.withUTF8 { text in
                var start = 0
                while start < text.count {
                    let end = text[start...].firstIndex(of: 10) ?? text.count
                    let line = UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(text)[start..<end])
                    var hasher = Hasher()
                    hasher.combine(bytes: line)
                    hashes.append(hasher.finalize())
                    isBlank.append(line.allSatisfy { $0 == 32 || $0 == 9 })
                    start = end + 1
                }
            }
        }
    }

    typealias Hunk = (old: Range<Int>, new: Range<Int>)

    /// The lines between those that both texts have in the same order. The standard library compares them, which takes
    /// time and memory by the square of the difference, so it gets only the lines that are in both texts and not in step.
    static func hunks(from old: [Int], to new: [Int]) -> [Hunk] {
        let inOld = Set(old), inNew = Set(new)
        let a = old.indices.filter { inNew.contains(old[$0]) }, b = new.indices.filter { inOld.contains(new[$0]) }
        var isKeptOld = old.map(inNew.contains), isKeptNew = new.map(inOld.contains)
        let shorter = min(a.count, b.count)
        var prefix = 0, suffix = 0
        while prefix < shorter, old[a[prefix]] == new[b[prefix]] { prefix += 1 }
        while suffix < shorter - prefix, old[a[a.count - 1 - suffix]] == new[b[b.count - 1 - suffix]] { suffix += 1 }
        let restOfOld = a[prefix..<a.count - suffix], restOfNew = b[prefix..<b.count - suffix]
        guard max(restOfOld.count, restOfNew.count) <= 1_000 else {
            // Too much for that, so any line that the old text has somewhere counts as unchanged.
            return runs(ofFalseIn: isKeptNew).map { (0..<0, $0) }
        }
        for change in restOfNew.map({ new[$0] }).difference(from: restOfOld.map { old[$0] }) {
            switch change {
            case .remove(let i, _, _): isKeptOld[restOfOld[restOfOld.startIndex + i]] = false
            case .insert(let i, _, _): isKeptNew[restOfNew[restOfNew.startIndex + i]] = false
            }
        }
        var hunks: [Hunk] = [], i = 0, j = 0
        while i < old.count || j < new.count {
            let start = (i, j)
            while i < old.count, !isKeptOld[i] { i += 1 }
            while j < new.count, !isKeptNew[j] { j += 1 }
            if (i, j) != start { hunks.append((start.0..<i, start.1..<j)) }
            i += 1 // the same line in both, or the end of both
            j += 1
        }
        return hunks
    }

    private static func runs(ofFalseIn flags: [Bool]) -> [Range<Int>] {
        var runs: [Range<Int>] = [], i = 0
        while i < flags.count {
            let start = i
            while i < flags.count, !flags[i] { i += 1 }
            if i > start { runs.append(start..<i) }
            i += 1
        }
        return runs
    }
}

extension RenderedDocument {
    /// The blocks to mark for changes in the source. An empty range is a place between blocks, or the end.
    public func blocks(forChangedLines lines: [Range<Int>]) -> [Range<Int>] {
        lines.compactMap { lines in
            let first = firstBlock(startingAt: lines.lowerBound)
            // A definition shows nothing where it stands, and would count as part of the block above it.
            let startsInside = first > 0 && lines.lowerBound < lineCount && (first == blocks.count || blocks[first].startLine > lines.lowerBound)
                && !definitionLines.contains(lines.lowerBound)
            let start = startsInside ? first - 1 : first
            if lines.isEmpty { return start..<first }
            let end = firstBlock(startingAt: lines.upperBound)
            return start < end ? start..<end : nil
        }
    }
}
