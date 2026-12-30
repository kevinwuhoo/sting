import Foundation

/// Finds the place in Markdown that a piece of the rendered text came from.
///
/// The two differ in marks, addresses and tags. So this compares only letters and digits, and tells one occurrence of
/// a word from another by the text around it. Where that is the same too, as in a table with equal rows, it counts.
public enum SourcePlace {
    /// How much of the text on each side is compared.
    private static let reach = 80

    /// `word` may be empty, for a place without a word. Offsets are in UTF-16. Nil if the place cannot be told.
    public static func find(_ word: Range<Int>, in rendered: String, source: String) -> Int? {
        let shown = Letters(rendered as NSString)
        let start = shown.index(of: word.lowerBound), clicked = start..<max(shown.index(of: word.upperBound), start)
        // In code, what looks like an address or a tag is part of the text, so try with and without them.
        var best: (matches: [Int], score: Int, letters: Letters)?
        for letters in [Letters(source as NSString, skipsHidden: true), Letters(source as NSString)] {
            let (matches, score) = shown.closest(to: clicked, in: letters)
            if !matches.isEmpty, score > best?.score ?? -1 { best = (matches, score, letters) }
        }
        guard let best, best.score > 0 || !clicked.isEmpty else { return nil }
        let earlier = best.matches.count == 1 ? 0 : (0..<start).count { shown.score(of: clicked, at: $0, in: shown) ?? -1 >= best.score }
        let match = best.matches[min(earlier, best.matches.count - 1)]
        return match < best.letters.places.count ? best.letters.places[match] : source.utf16.count
    }

    /// The letters and digits of a text, and where each is.
    private struct Letters {
        var units: [UInt16] = [], places: [Int] = []

        /// Images, the addresses of links, and tags. The limits keep text that opens many and closes none from taking
        /// minutes.
        private static let hidden = try! NSRegularExpression(pattern: #"!\[[^\]\n]{0,500}\]\([^)\n]{0,500}\)|\]\([^)\n]{0,500}\)|\]\[[^\]\n]{0,500}\]|</?[A-Za-z][^>\n]{0,500}>|<!--.{0,500}?-->"#)

        init(_ text: NSString, skipsHidden: Bool = false) {
            var all = [UInt16](repeating: 0, count: text.length)
            text.getCharacters(&all, range: NSRange(location: 0, length: all.count))
            if skipsHidden {
                for match in Self.hidden.matches(in: text as String, range: NSRange(location: 0, length: all.count)) {
                    for i in match.range.location..<match.range.upperBound { all[i] = 32 }
                }
            }
            var next = 0
            for (i, unit) in all.enumerated() where i >= next {
                // An emoji name reads as its emoji, which is at the first colon.
                if unit == 58, skipsHidden, let (emoji, end) = EmojiNames.match(in: all, at: i) {
                    for unit in emoji.utf16 { units.append(unit); places.append(i) }
                    next = end
                }
                guard unit > 127 || (48...57).contains(unit) || (97...122).contains(unit | 32) else { continue }
                units.append(unit)
                places.append(i)
            }
        }

        /// The first letter at or after an offset.
        func index(of offset: Int) -> Int {
            var low = 0, high = places.count
            while low < high {
                let mid = (low + high) / 2
                if places[mid] < offset { low = mid + 1 } else { high = mid }
            }
            return low
        }

        /// How much of the text around a word here is also around `start` in the other. Nil if that is another word.
        func score(of word: Range<Int>, at start: Int, in other: Letters) -> Int? {
            let end = start + word.count
            guard end <= other.units.count else { return nil }
            for i in 0..<word.count where units[word.lowerBound + i] != other.units[start + i] { return nil }
            var before = 0, after = 0
            while before < reach, before < word.lowerBound, before < start, units[word.lowerBound - before - 1] == other.units[start - before - 1] { before += 1 }
            while after < reach, word.upperBound + after < units.count, end + after < other.units.count, units[word.upperBound + after] == other.units[end + after] { after += 1 }
            return before + after
        }

        func closest(to word: Range<Int>, in other: Letters) -> (matches: [Int], score: Int) {
            var matches: [Int] = [], best = -1
            for start in 0...other.units.count {
                guard let score = score(of: word, at: start, in: other), score >= best else { continue }
                if score > best { matches = []; best = score }
                matches.append(start)
            }
            return (matches, best)
        }
    }
}
