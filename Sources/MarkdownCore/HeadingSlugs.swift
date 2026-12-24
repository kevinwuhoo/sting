import Foundation

/// GitHub-style heading anchors, so that `[link](#some-heading)` works.
struct HeadingSlugs {
    private var used: [String: Int] = [:]

    mutating func addID(to html: String, title: String) -> String {
        // cmark renders a heading as "<hN>...".
        guard html.hasPrefix("<h"), let close = html.utf8.firstIndex(of: 62) else { return html }
        let base = Self.slug(title)
        guard !base.isEmpty else { return html }
        let slug = unique(base)
        return html[..<close] + " id=\"" + slug + "\"" + html[close...]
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
            if u == " " { out.append("-") } else if u == "-" || u == "_" || CharacterSet.alphanumerics.contains(u) { out.append(u) }
        }
        return String(out)
    }
}
