import Foundation
import Frontmatter

/// Frontmatter as a block of its own at the top of the preview.
struct Frontmatter {
    var lines = 0
    var bytes = 0
    var html = ""

    init(in utf8: UnsafeBufferPointer<UInt8>) {
        guard utf8.starts(with: "---".utf8) else { return }
        var starts = [0]
        while starts.count <= FrontmatterRule.maxLines, let newline = utf8[starts.last!...].firstIndex(of: 10) { starts.append(newline + 1) }
        func end(_ line: Int) -> Int { line + 1 < starts.count ? starts[line + 1] - 1 : utf8.count }

        lines = FrontmatterRule.lineCount(of: starts.count) { line, buffer in
            // A UTF-16 unit takes at most three bytes.
            let head = utf8[starts[line]..<min(end(line), starts[line] + 3 * buffer.count)]
            return buffer.update(fromContentsOf: String(decoding: head, as: UTF8.self).utf16.prefix(buffer.count))
        }
        guard lines > 0 else { return }
        bytes = lines < starts.count ? starts[lines] : utf8.count
        html = Self.html(String(decoding: utf8[starts[1]..<end(lines - 2)], as: UTF8.self))
    }

    /// A table if every line is a simple key, value or list item. Otherwise the text as it is: guessing at the rest
    /// of YAML could show something that is not there.
    static func html(_ text: String) -> String {
        guard let rows = rows(text) else { return "<pre class=\"frontmatter\"><code>\(escape(text))\n</code></pre>\n" }
        return "<table class=\"frontmatter\">\n" + rows.map { row in
            let value = row.isList ? "<ul>" + row.values.map { "<li>\(escape($0))</li>" }.joined() + "</ul>" : escape(row.values.first ?? "")
            return "<tr><th scope=\"row\">\(escape(row.key))</th><td>\(value)</td></tr>\n"
        }.joined() + "</table>\n"
    }

    private struct Row {
        var key: String
        var values: [String] = []
        var isList = false
    }

    private static func rows(_ text: String) -> [Row]? {
        var rows: [Row] = [], listIndent: Int?, mayStartList = false
        for line in text.utf8.split(separator: 10).map({ Substring($0) }) {
            let content = trim(line)
            if content.isEmpty { continue }
            let indent = line.utf8.prefix(while: isBlank).count
            if content.hasPrefix("- "), indent == listIndent || (mayStartList && listIndent == nil) {
                guard let item = scalar(content.dropFirst(2)), !item.isEmpty else { return nil }
                rows[rows.count - 1].values.append(item)
                rows[rows.count - 1].isList = true
                listIndent = indent
                continue
            }
            let units = Array(content.utf16)
            guard indent == 0, let length = units.withUnsafeBufferPointer(FrontmatterRule.keyLength),
                  let key = scalar(content.prefix(upTo: content.utf16.index(content.startIndex, offsetBy: length))) else { return nil }
            let value = trim(content[content.utf16.index(content.startIndex, offsetBy: length + 1)...])
            if value.hasPrefix("["), value.hasSuffix("]") {
                let inner = trim(value.dropFirst().dropLast())
                let items = inner.isEmpty ? [] : inner.split(separator: ",", omittingEmptySubsequences: false).map(scalar)
                guard items.allSatisfy({ $0?.isEmpty == false && !$0!.contains(where: "[]{}".contains) }) else { return nil }
                rows.append(Row(key: key, values: items.compactMap(\.self), isList: true))
            } else {
                guard let value = scalar(value) else { return nil }
                rows.append(Row(key: key, values: value.isEmpty ? [] : [value]))
            }
            mayStartList = value.isEmpty
            listIndent = nil
        }
        return rows
    }

    /// A value on one line without its quotes. Nil if it uses more of YAML than that.
    private static func scalar(_ text: Substring) -> String? {
        let text = trim(text)
        guard let first = text.first else { return "" }
        if first == "\"" || first == "'" {
            let inner = text.dropFirst().dropLast()
            return text.count > 1 && text.last == first && !inner.contains { $0 == first || $0 == "\\" } ? String(inner) : nil
        }
        if "&*!|>[]{}%@`#,".contains(first) || text.hasPrefix("- ") || text.hasSuffix(":") { return nil }
        return [": ", ":\t", " #", "\t#"].contains(where: text.contains) ? nil : String(text)
    }

    private static func isBlank(_ c: UInt8) -> Bool { c == 32 || c == 9 || c == 13 }

    private static func trim(_ text: Substring) -> Substring {
        let start = text.utf8.drop(while: isBlank)
        return Substring(start.prefix(start.count - start.reversed().prefix(while: isBlank).count))
    }

    /// By bytes, because a combining mark after a "<" makes both one `Character`.
    private static func escape(_ text: String) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(text.utf8.count)
        for c in text.utf8 {
            switch c {
            case 38: out += "&amp;".utf8
            case 60: out += "&lt;".utf8
            case 62: out += "&gt;".utf8
            case 34: out += "&quot;".utf8
            default: out.append(c)
            }
        }
        return String(decoding: out, as: UTF8.self)
    }
}
