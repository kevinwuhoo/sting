import cmark_gfm
import Foundation

/// HTML from the clipboard, read as inert data: nothing runs and nothing is loaded. It knows as much of HTML's rules
/// as browsers and office apps need when they copy.
package final class HTMLNode {
    /// Lowercase, and empty for text.
    package let name: String
    package let attributes: [String: String]
    package let text: String
    package private(set) var children: [HTMLNode] = []
    /// The `style` attribute, in lowercase.
    private(set) lazy var css: [String: String] = Self.declarations(attributes["style"])

    private init(_ name: String, _ attributes: [String: String] = [:], text: String = "") {
        (self.name, self.attributes, self.text) = (name, attributes, text)
    }

    /// Elements without text to read, or whose text is not part of the page.
    private static let skipped: Set<String> = ["audio", "button", "canvas", "col", "colgroup", "head", "iframe", "link", "meta", "noembed", "noscript", "object",
        "script", "select", "style", "svg", "template", "textarea", "title", "video", "xml"]
    var isSkipped: Bool {
        Self.skipped.contains(name) || attributes["hidden"] != nil || attributes["aria-hidden"] == "true" || css["display"] == "none" || css["mso-hide"] == "all"
    }
    var isBlank: Bool { name.isEmpty ? text.allSatisfy(\.isWhitespace) : !["img", "hr", "input"].contains(name) && children.allSatisfy { $0.isSkipped || $0.isBlank } }

    func contains(_ names: Set<String>) -> Bool { children.contains { names.contains($0.name) || $0.contains(names) } }

    private static func declarations(_ style: String?) -> [String: String] {
        var found: [String: String] = [:]
        for part in style?.lowercased().split(separator: ";") ?? [] {
            guard let colon = part.firstIndex(of: ":") else { continue }
            found[part[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)] = part[part.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return found
    }

    // MARK: Reading

    private static let maxDepth = 100
    private static let void: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"]
    /// Everything up to the closing tag is text, even if it looks like tags.
    private static let raw: Set<String> = ["iframe", "noembed", "noscript", "script", "style", "textarea", "title"]
    /// These end a paragraph that is still open.
    static let blocks: Set<String> = ["address", "article", "aside", "blockquote", "center", "dd", "details", "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure",
        "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li", "main", "menu", "nav", "ol", "p", "pre", "section", "summary", "table", "ul"]
    /// Which open elements a tag closes, and which ones it does not look past.
    private static let closes: [String: (closed: Set<String>, limit: Set<String>)] = [
        "li": (["li"], ["ul", "ol", "menu", "dir", "table"]), "dt": (["dt", "dd"], ["dl", "table"]), "dd": (["dt", "dd"], ["dl", "table"]),
        "td": (["td", "th"], ["tr", "table"]), "th": (["td", "th"], ["tr", "table"]), "tr": (["tr"], ["table"]),
        "thead": (["thead", "tbody", "tfoot"], ["table"]), "tbody": (["thead", "tbody", "tfoot"], ["table"]), "tfoot": (["thead", "tbody", "tfoot"], ["table"]),
        "body": (["head"], []),
    ]
    private static let tableParts: Set<String> = ["table", "thead", "tbody", "tfoot", "tr", "td", "th", "body", "html"]

    /// Nil when elements are nested too deeply to be worth it.
    package static func parse(_ html: String) -> HTMLNode? {
        var html = html
        return html.withUTF8(parse)
    }

    private static func parse(_ b: UnsafeBufferPointer<UInt8>) -> HTMLNode? {
        let root = HTMLNode("html")
        var open = [root], i = 0

        func find(_ text: String, from: Int) -> Int? {
            guard from < b.count else { return nil }
            return memmem(b.baseAddress! + from, b.count - from, text, text.utf8.count).map { UnsafeRawPointer($0) - UnsafeRawPointer(b.baseAddress!) }
        }
        func pop(_ names: Set<String>, limit: Set<String>) {
            guard let at = open.lastIndex(where: { names.contains($0.name) || limit.contains($0.name) }), at > 0, names.contains(open[at].name) else { return }
            open.removeSubrange(at...)
        }
        func addText(_ range: Range<Int>) { if !range.isEmpty { open.last!.children.append(HTMLNode("", text: decoded(b[range]))) } }
        func isLetter(_ c: UInt8) -> Bool { (97...122).contains(c | 32) }
        func isSpace(_ c: UInt8) -> Bool { c == 32 || (9...13).contains(c) }

        while i < b.count {
            // Text, up to something that is a tag
            var tag = i
            while let next = find("<", from: tag), next + 1 < b.count, !isLetter(b[next + 1]), ![33, 47, 63].contains(b[next + 1]) { tag = next + 1 }
            tag = find("<", from: tag) ?? b.count
            guard tag + 1 < b.count else { addText(i..<b.count); break }
            addText(i..<tag)
            i = tag + 1

            if b[i] == 33 || b[i] == 63 { // a comment, or a condition as in <![if !supportLists]>
                let isComment = b[i...].starts(with: "!--".utf8)
                i = find(isComment ? "-->" : ">", from: i + (isComment ? 1 : 0)).map { $0 + (isComment ? 3 : 1) } ?? b.count
                continue
            }
            let isClosing = b[i] == 47
            if isClosing { i += 1 }
            var j = i
            while j < b.count, !isSpace(b[j]), b[j] != 62, b[j] != 47 { j += 1 }
            let name = String(decoding: b[i..<j], as: UTF8.self).lowercased()
            i = j
            var attributes: [String: String] = [:]
            while i < b.count, b[i] != 62 {
                if isSpace(b[i]) || b[i] == 47 { i += 1; continue }
                j = i + 1
                while j < b.count, !isSpace(b[j]), b[j] != 61, b[j] != 62, b[j] != 47 { j += 1 }
                let key = String(decoding: b[i..<j], as: UTF8.self).lowercased()
                while j < b.count, isSpace(b[j]) { j += 1 }
                i = j
                guard i < b.count, b[i] == 61 else { attributes[key] = attributes[key] ?? ""; continue }
                i += 1
                while i < b.count, isSpace(b[i]) { i += 1 }
                guard i < b.count else { break }
                let quote = b[i] == 34 || b[i] == 39 ? b[i] : nil
                if quote != nil { i += 1 }
                j = i
                while j < b.count, quote.map({ b[j] != $0 }) ?? (!isSpace(b[j]) && b[j] != 62) { j += 1 }
                if attributes[key] == nil { attributes[key] = decoded(b[i..<j]) }
                i = quote != nil ? min(j + 1, b.count) : j
            }
            guard i < b.count else { break } // the tag has no end
            i += 1

            if isClosing {
                pop([name], limit: tableParts.contains(name) ? (name == "table" ? [] : ["table"]) : ["td", "th"])
                continue
            }
            if let rule = closes[name] { pop(rule.closed, limit: rule.limit) }
            if blocks.contains(name) { pop(["p"], limit: ["td", "th", "table"]) }
            if name == "html" || name == "body" { continue }
            let node = HTMLNode(name, attributes)
            open.last!.children.append(node)
            if raw.contains(name) {
                // Past the text to its closing tag. Without one, all the rest is text, as in browsers.
                while let next = find("</", from: i), !b[(next + 2)...].prefix(name.utf8.count).elementsEqual(name.utf8, by: { $0 | 32 == $1 }) { i = next + 2 }
                i = find("</", from: i) ?? b.count
            } else if !void.contains(name) {
                open.append(node)
                if open.count > maxDepth { return nil }
            }
        }
        return root
    }

    /// With `&amp;` and the like as the characters they stand for.
    private static func decoded(_ bytes: Slice<UnsafeBufferPointer<UInt8>>) -> String {
        guard bytes.contains(38) else { return String(decoding: bytes, as: UTF8.self) }
        let source = UnsafeBufferPointer(rebasing: bytes)
        var buffer = cmark_strbuf()
        cmark_strbuf_init(cmark_get_default_mem_allocator(), &buffer, 0)
        defer { cmark_strbuf_free(&buffer) }
        houdini_unescape_html_f(&buffer, source.baseAddress, bufsize_t(source.count))
        return String(decoding: UnsafeBufferPointer(start: buffer.ptr, count: Int(buffer.size)), as: UTF8.self)
    }
}
