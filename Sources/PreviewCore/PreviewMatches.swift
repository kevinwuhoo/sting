/// What Find looks for, in the preview and in the source.
package struct FindRules: Equatable, Sendable {
    package enum Match: Int, Sendable { case contains, startsWith, fullWord }
    package var query: String
    package var ignoresCase: Bool
    /// The preview has only `contains`, because WebKit knows no other.
    package var match: Match

    package init(query: String, ignoresCase: Bool, match: Match) { (self.query, self.ignoresCase, self.match) = (query, ignoresCase, match) }
}

/// Which match is selected, of how many.
package struct FindCount: Equatable, Sendable {
    /// Counting ends after this many.
    package static let most = 1000
    /// Counted from 1. Nil if the selection is not a match, or one after the last counted.
    package var index: Int?
    package var total: Int

    package init(index: Int?, total: Int) { (self.index, self.total) = (index, total) }

    package var text: String {
        if total == 0 { return "Not found" }
        let all = min(total, Self.most).formatted() + (total > Self.most ? "+" : "")
        if let index, index <= Self.most { return "\(index.formatted()) of \(all)" }
        return "\(all) found"
    }
}

enum PreviewMatches {
    /// Finds what WebKit's search finds, which can't be asked for its matches either. WebKit ignores accents along with
    /// case, sees text as it is laid out, and never looks across the edges of a paragraph, cell or line break.
    /// Only the number in each block is kept.
    static let script = WebFile.text(PackageResources.find_matches_js)
}
