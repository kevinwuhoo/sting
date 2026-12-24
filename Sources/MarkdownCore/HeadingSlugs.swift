import Foundation

/// GitHub-style heading anchors, so that `[link](#some-heading)` works.
struct HeadingSlugs: Sendable, Equatable {
    struct Heading: Sendable, Equatable {
        /// The title's own slug, and the one it got after making it unique.
        var base, id: String
    }

    private var used: [String: Int] = [:]

    mutating func heading(titled title: String) -> Heading? {
        let base = Self.slug(title)
        return base.isEmpty ? nil : Heading(base: base, id: unique(base))
    }

    static func addID(_ id: String, to html: String) -> String {
        // cmark renders a heading as "<hN>...".
        guard html.hasPrefix("<h"), let close = html.utf8.firstIndex(of: 62) else { return html }
        return html[..<close] + " id=\"" + id + "\"" + html[close...]
    }

    // MARK: Editing part of a document

    func contains(_ slug: String) -> Bool { used[slug] != nil }

    /// Whether every other heading would keep its anchor without this one.
    func canRemove(_ heading: Heading) -> Bool {
        guard heading.id == heading.base, used[heading.base] == 0 else { return false }
        // "a-1" may have kept a second "a" from taking that name.
        let digits = heading.base.reversed().prefix { ("0"..."9").contains($0) }.count
        let stem = heading.base.dropLast(digits)
        return digits == 0 || !stem.hasSuffix("-") || used[String(stem.dropLast())] == nil
    }

    mutating func replace(_ old: [String], with new: [String]) {
        for slug in old { used[slug] = nil }
        for slug in new { used[slug] = 0 }
    }

    private mutating func unique(_ base: String) -> String {
        guard var n = used[base] else { used[base] = 0; return base }
        var candidate: String
        repeat { n += 1; candidate = "\(base)-\(n)" } while used[candidate] != nil
        used[base] = n
        used[candidate] = 0
        return candidate
    }

    /// Keeps only letters, digits, marks, `-` and `_`, so the result needs no attribute escaping.
    static func slug(_ title: String) -> String {
        var out = String.UnicodeScalarView()
        for u in title.lowercased().unicodeScalars {
            switch u {
            case " ": out.append("-")
            case "a"..."z", "0"..."9", "-", "_": out.append(u)
            case "\u{80}"... where CharacterSet.alphanumerics.contains(u): out.append(u)
            default: break
            }
        }
        return String(out)
    }
}
