import AppKit

/// What Find looks for. All windows, and other apps, share it through the find pasteboard.
struct FindRules: Equatable, Sendable {
    enum Match: Int { case contains, startsWith, fullWord }
    var query: String
    var ignoresCase = true
    var match = Match.contains

    private static var pasteboard: NSPasteboard { NSPasteboard(name: .find) }
    private typealias Key = NSPasteboard.PasteboardType.TextFinderOptionKey

    static var sharedQuery: String { pasteboard.string(forType: .string) ?? "" }

    /// With the shared options, whatever they were last used for.
    init(query: String = Self.sharedQuery) {
        self.query = query
        let options = Self.pasteboard.propertyList(forType: .textFinderOptions) as? [String: Any]
        if let ignores = options?[Key.textFinderCaseInsensitiveKey.rawValue] as? Bool { ignoresCase = ignores }
        if let type = options?[Key.textFinderMatchingTypeKey.rawValue] as? Int { match = Match(rawValue: type) ?? .contains }
    }

    static let selectionWasShared = Notification.Name("StingFindSelectionWasShared")
    static let optionsWereChosen = Notification.Name("StingFindOptionsWereChosen")

    /// For Use Selection for Find. Bars that are open take it on.
    static func share(selection: String) {
        guard !selection.isEmpty else { return }
        FindRules(query: selection).share()
        NotificationCenter.default.post(name: selectionWasShared, object: nil)
    }

    func share() {
        let pasteboard = Self.pasteboard
        guard self != FindRules() else { return }
        pasteboard.declareTypes([.string, .textFinderOptions], owner: nil)
        pasteboard.setString(query, forType: .string)
        pasteboard.setPropertyList([Key.textFinderCaseInsensitiveKey.rawValue: ignoresCase, Key.textFinderMatchingTypeKey.rawValue: match.rawValue], forType: .textFinderOptions)
    }
}

/// Which match is selected, of how many.
struct FindCount: Equatable, Sendable {
    /// Counting ends after this many.
    static let most = 1000
    /// Counted from 1. Nil if the selection is not a match, or one after the last counted.
    var index: Int?
    var total: Int

    var text: String {
        if total == 0 { return "Not found" }
        let all = min(total, Self.most).formatted() + (total > Self.most ? "+" : "")
        if let index, index <= Self.most { return "\(index.formatted()) of \(all)" }
        return "\(all) found"
    }
}

// MARK: The source

/// Finds the same as `NSTextFinder` would.
enum SourceMatches {
    /// Off the main thread. Stops early when cancelled.
    @concurrent static func find(_ rules: FindRules, in text: String, most: Int = FindCount.most + 1) async -> [NSRange] {
        find(rules, in: text as NSString, range: NSRange(location: 0, length: text.utf16.count), most: most)
    }

    @concurrent static func find(_ rules: FindRules, in text: String, range: NSRange, most: Int) async -> [NSRange] {
        find(rules, in: text as NSString, range: range, most: most)
    }

    /// The last match that ends at `end` or before. Searches from the start of a line, so that in "aaaa" it finds the
    /// same as a search from the start of the text.
    @concurrent static func last(_ rules: FindRules, in text: String, before end: Int) async -> NSRange? {
        let text = text as NSString
        var end = end, length = 10_000
        while end > 0, !Task.isCancelled {
            let start = text.lineRange(for: NSRange(location: max(end - length, 0), length: 0)).location
            let found = find(rules, in: text, range: NSRange(location: start, length: end - start), most: .max)
            if let match = found.last(where: { $0.upperBound <= end }) { return match }
            (end, length) = (start == 0 ? 0 : min(start + rules.query.utf16.count, end - 1), length * 2)
        }
        return nil
    }

    /// Matches that start in `range`. Gives up after looking at `tries` places.
    static func find(_ rules: FindRules, in text: NSString, range: NSRange, most: Int, tries: Int = .max) -> [NSRange] {
        let length = text.length, last = range.upperBound, piece = 1 << 20
        // A match can be longer than the query, as "ß" and "ss" are the same.
        let slack = 4 * rules.query.utf16.count + 16
        var found: [NSRange] = [], start = range.location, tries = tries
        while start < last, !Task.isCancelled, found.count < most {
            let end = min(start + piece, last)
            while start < end, !Task.isCancelled, found.count < most {
                guard tries > 0 else { return found }
                tries -= 1
                let match = text.range(of: rules.query, options: rules.ignoresCase ? .caseInsensitive : [], range: NSRange(location: start, length: min(end + slack, length) - start))
                guard match.length > 0, match.location < end else { start = end; break }
                let fits = fits(match, rules.match, in: text)
                if fits { found.append(match) }
                start = fits ? match.upperBound : match.location + 1
            }
        }
        return found
    }

    private static func fits(_ match: NSRange, _ rule: FindRules.Match, in text: NSString) -> Bool {
        if rule == .contains { return true }
        let starts = isEdge(at: match.location, in: text), ends = rule == .startsWith ? true : isEdge(at: match.upperBound, in: text)
        if starts == false || ends == false { return false }
        if starts == true, ends == true { return true }
        let from = max(match.location - 200, 0), to = min(match.upperBound + 200, text.length)
        let around = text.substring(with: NSRange(location: from, length: to - from)) as CFString
        let words = CFStringTokenizerCreate(nil, around, CFRange(location: 0, length: to - from), kCFStringTokenizerUnitWordBoundary, nil)
        func word(at location: Int) -> CFRange {
            CFStringTokenizerGoToTokenAtIndex(words, location - from)
            return CFStringTokenizerGetCurrentTokenRange(words)
        }
        guard starts == true || word(at: match.location).location == match.location - from else { return false }
        if ends == true { return true }
        let last = word(at: match.upperBound - 1)
        return last.location + last.length == match.upperBound - from
    }

    /// Whether a word begins or ends here. Nil where only a tokenizer can tell, which takes a thousand times as long.
    static func isEdge(at location: Int, in text: NSString) -> Bool? {
        guard location > 0, location < text.length else { return true }
        func isLetter(_ c: unichar) -> Bool { (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) }
        func isGap(_ c: unichar) -> Bool { c == 32 || c == 10 || c == 9 }
        let before = text.character(at: location - 1), after = text.character(at: location)
        if isLetter(before), isLetter(after) { return false }
        return isLetter(before) && isGap(after) || isGap(before) && isLetter(after) ? true : nil
    }
}

// MARK: The preview

enum PreviewMatches {
    /// Finds what WebKit's search finds, which can't be asked for its matches either. WebKit ignores accents along with
    /// case, sees text as it is laid out, and never looks across the edges of a paragraph, cell or line break.
    /// Only the number in each block is kept.
    static let script = WebFile.text(PackageResources.find_matches_js)
}
