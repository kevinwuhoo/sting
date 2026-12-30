import Foundation

/// Finds paths by a few letters of them, in order but with others in between: `gdset` finds `guides/settings.mdx`.
/// Made once for a list of files, off the main thread, and then asked for every key.
struct FuzzyMatch: Sendable {
    private struct Path: Sendable {
        /// Without case and accents.
        var letters: [UInt8]
        /// Whether a word starts at each.
        var starts: [Bool]
        /// Where the file's own name begins.
        var name: Int
    }
    private let paths: [Path]

    private init(paths: [Path]) { self.paths = paths }

    @concurrent static func index(_ paths: [String]) async -> FuzzyMatch { FuzzyMatch(paths) }
    init(_ paths: [String]) { self.init(paths: paths.map(Self.read)) }

    private static func fold(_ text: String) -> String {
        text.utf8.allSatisfy { $0 < 128 } ? text : text.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
    }
    private static func lower(_ c: UInt8) -> UInt8 { (65...90).contains(c) ? c + 32 : c }

    private static func read(_ path: String) -> Path {
        let bytes = Array(fold(path).utf8)
        var starts = [Bool](repeating: false, count: bytes.count)
        for (i, c) in bytes.enumerated() {
            guard i > 0 else { starts[i] = true; continue }
            let before = bytes[i - 1]
            let isLetter = c >= 128 || (48...57).contains(c) || (97...122).contains(c), isCapital = (65...90).contains(c)
            starts[i] = isCapital ? !(65...90).contains(before) : isLetter && [32, 45, 46, 47, 95].contains(before) // space - . / _
        }
        let isASCII = bytes.allSatisfy { $0 < 128 }
        return Path(letters: isASCII ? bytes.map(lower) : Array(String(decoding: bytes, as: UTF8.self).lowercased().utf8).fitted(to: bytes),
                    starts: starts, name: (bytes.lastIndex(of: 47) ?? -1) + 1)
    }

    /// The places of the best matches in the list, best first. Without a query, the first ones.
    @concurrent func best(_ query: String, most: Int = 100) async -> [Int] { find(query, most: most) }

    func find(_ query: String, most: Int = 100) -> [Int] {
        let query = Array(Self.fold(query).lowercased().utf8.filter { $0 != 32 })
        guard !query.isEmpty else { return Array(paths.indices.prefix(most)) }
        var found: [(index: Int, score: Int)] = []
        for (i, path) in paths.enumerated() {
            if i % 1024 == 0, Task.isCancelled { return [] }
            if let score = Self.score(query, path) { found.append((i, score)) }
        }
        // Of equal ones the shorter path, then the one that is listed first.
        found.sort { ($1.score, paths[$0.index].letters.count, $0.index) < ($0.score, paths[$1.index].letters.count, $1.index) }
        return found.prefix(most).map(\.index)
    }

    /// Nil if the letters are not all there. A match in the name beats any that needs the folders.
    private static func score(_ query: [UInt8], _ path: Path) -> Int? {
        if let score = score(query, path, from: path.name) { return score + 1_000 - (path.letters.count - path.name) / 4 }
        return score(query, path, from: 0).map { $0 - path.letters.count / 8 }
    }

    /// The best way to place the letters. The starts of words and letters in a row count most.
    private static func score(_ query: [UInt8], _ path: Path, from start: Int) -> Int? {
        let letters = path.letters, count = letters.count
        var next = 0
        for i in start..<max(count, start) where next < query.count && letters[i] == query[next] { next += 1 }
        guard next == query.count else { return nil } // most paths end here
        let none = Int.min / 2
        // For each place, the best score with the letter so far exactly there.
        var row = [Int](repeating: none, count: count - start)
        for (q, letter) in query.enumerated() {
            var above = none, diagonal = none // the best of the last row before this place, and right before it
            for i in start..<count {
                let old = row[i - start]
                if letters[i] == letter {
                    let bonus = 1 + (path.starts[i] ? 8 : 0) + (i == start ? 4 : 0)
                    row[i - start] = q == 0 ? bonus : max(above, diagonal + 6) + bonus
                } else {
                    row[i - start] = none
                }
                above = max(above, old)
                diagonal = old
            }
        }
        return row.max().flatMap { $0 > 0 ? $0 : nil }
    }
}

private extension [UInt8] {
    /// In the rare text whose capitals take another number of bytes, case has to match.
    func fitted(to original: [UInt8]) -> [UInt8] { count == original.count ? self : original }
}
