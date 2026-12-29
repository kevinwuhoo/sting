import Foundation

/// Notion gives the files in a page addresses that stop working after a while, and new ones each time it is asked.
/// They are the same up to the question mark.
public enum SignedAddresses {
    // Computed, because a Regex cannot be shared between threads.
    private static var address: Regex<(Substring, Substring)> { /(https:\/\/[^\s?"'<>()]+)\?[^\s"'<>()]*(?:X-Amz-|expirationTimestamp=)[^\s"'<>()]*/ }

    /// Whether two texts say the same, whatever the addresses of their files and the empty lines at the end.
    public static func areSame(_ a: String, _ b: String) -> Bool { a == b || plain(a) == plain(b) }

    private static func plain(_ text: String) -> Substring {
        let text = text.contains("https://") ? text.replacing(address) { $0.output.1 } : text
        return text[..<(text.lastIndex { !$0.isWhitespace }.map(text.index(after:)) ?? text.startIndex)]
    }

    /// `text` with the addresses that `current` has for the same files.
    public static func renew(_ text: String, from current: String) -> String {
        var new: [Substring: Substring] = [:]
        for match in current.matches(of: address) { new[match.output.1] = match.output.0 }
        return new.isEmpty ? text : text.replacing(address) { new[$0.output.1] ?? $0.output.0 }
    }
}
