import cmark_gfm
import Foundation

/// GitHub's emoji names, such as `:tada:`.
///
/// GitHub replaces them in the text of the finished page, whatever Markdown or HTML it came from, except in `<pre>`,
/// `<code>` and `<tt>`. Here the parser does it as it writes its text nodes, so that only colons cost anything.
public enum EmojiNames {
    static let maxLength = 40

    // MARK: The table

    /// A binary search in the constant text of `EmojiTable`, so nothing is made at launch or on first use.
    static func emoji(named name: UnsafeBufferPointer<UInt8>) -> UnsafeBufferPointer<UInt8>? {
        guard !name.isEmpty, name.count <= maxLength else { return nil }
        let line = line(from: name), end = line.start + name.count
        guard end < table.count, table[end] == 32, memcmp(table.baseAddress! + line.start, name.baseAddress!, name.count) == 0 else { return nil }
        return UnsafeBufferPointer(rebasing: table[end + 1..<line.end])
    }

    private static var table: UnsafeBufferPointer<UInt8> { UnsafeBufferPointer(start: EmojiTable.lines.utf8Start, count: EmojiTable.lines.utf8CodeUnitCount) }

    /// The first line that does not come before `name`, or the end of the table.
    private static func line(from name: UnsafeBufferPointer<UInt8>) -> (start: Int, end: Int) {
        let table = table
        func end(from start: Int) -> Int { var i = start; while i < table.count, table[i] != 10 { i += 1 }; return i }
        var low = 0, high = table.count // both are starts of lines, or the end
        while low < high {
            var start = (low + high) / 2
            while start > low, table[start - 1] != 10 { start -= 1 }
            let end = end(from: start)
            // The space after a name in the table sorts before any character that could follow in a longer one.
            let order = memcmp(table.baseAddress! + start, name.baseAddress!, min(name.count, end - start))
            if order < 0 { low = min(end + 1, table.count) } else { high = start }
        }
        return (low, end(from: low))
    }

    /// Names that start with the query, then those with a later word that does. For suggestions while typing.
    public static func matching(_ query: String) -> [(name: String, emoji: String)] {
        var query = query.lowercased()
        return query.withUTF8 { query in
            guard !query.isEmpty, query.allSatisfy(isNameByte) else { return [] }
            var first: [(String, String)] = [], others: [(String, String)] = []
            for line in table.split(separator: 10) {
                let name = line.prefix { $0 != 32 }
                let isFirst = name.starts(with: query)
                guard isFirst || name.indices.contains(where: { name[$0] == 95 && name[($0 + 1)...].starts(with: query) }) else { continue }
                let found = (String(decoding: name, as: UTF8.self), String(decoding: line[(name.endIndex + 1)...], as: UTF8.self))
                if isFirst { first.append(found) } else { others.append(found) }
            }
            return first + others
        }
    }

    private static func isNameByte(_ c: UInt8) -> Bool { (97...122).contains(c) || (48...57).contains(c) || c == 95 || c == 43 || c == 45 }

    /// The name between the colon at `start` and the next one, if it is on the list.
    static func match(in text: UnsafeBufferPointer<UInt8>, at start: Int) -> (emoji: UnsafeBufferPointer<UInt8>, end: Int)? {
        var end = start + 1
        while end < text.count, end - start <= maxLength, isNameByte(text[end]) { end += 1 }
        guard end < text.count, text[end] == colon, let emoji = emoji(named: UnsafeBufferPointer(rebasing: text[start + 1..<end])) else { return nil }
        return (emoji, end + 1)
    }

    /// The same in UTF-16.
    static func match(in text: [UInt16], at start: Int) -> (emoji: String, end: Int)? {
        let bytes = [UInt8](text[start..<min(start + maxLength + 2, text.count)].map { UInt8(exactly: $0) ?? 0 })
        return bytes.withUnsafeBufferPointer { b in match(in: b, at: 0).map { (String(decoding: $0.emoji, as: UTF8.self), start + $0.end) } }
    }

    private static let colon = UInt8(ascii: ":"), backslash = UInt8(ascii: "\\")

    // MARK: In Markdown

    /// Runs at each colon in text, never in code, tags or addresses, which cmark takes first. It looks back from what
    /// may be the closing colon: by then the name is there as text, even if the opening colon had a backslash, which
    /// GitHub does not see any more when it looks for names.
    ///
    /// The emoji becomes a text node, so that alternative texts get it too. The node around it keeps it apart from the
    /// other text and holds the name, which is what anchors are made of.
    // Process-wide and immutable once made.
    nonisolated(unsafe) static let cmarkExtension: UnsafeMutablePointer<cmark_syntax_extension> = {
        let ext = cmark_syntax_extension_new("emoji")!
        cmark_syntax_extension_set_special_inline_chars(ext, cmark_llist_append(cmark_get_default_mem_allocator(), nil, UnsafeMutableRawPointer(bitPattern: UInt(colon))))
        cmark_syntax_extension_set_match_inline_func(ext) { _, _, parent, character, parser in
            guard character == EmojiNames.colon, let parent, let parser, let chunk = cmark_inline_parser_get_chunk(parser) else { return nil }
            let offset = Int(cmark_inline_parser_get_offset(parser))
            return EmojiNames.node(closedAt: offset, in: UnsafeBufferPointer(start: chunk.pointee.data, count: Int(chunk.pointee.len)), parent: parent, parser: parser)
        }
        return ext
    }()

    private static func node(closedAt offset: Int, in text: UnsafeBufferPointer<UInt8>, parent: Node, parser: OpaquePointer) -> Node? {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: maxLength) { name in
            var from = maxLength, i = offset - 1
            while i >= 0, from > 0, isNameByte(text[i]) {
                from -= 1
                name[from] = text[i]
                i -= 1
                if i >= 0, text[i] == backslash, name[from] == 95 || name[from] == 43 || name[from] == 45 { i -= 1 } // thinking\_face
            }
            guard from < maxLength, i >= 0, text[i] == colon, let emoji = emoji(named: UnsafeBufferPointer(rebasing: name[from...])) else { return nil }

            // The nodes that hold the name. A colon always starts a new one. Where it belongs to an address or to the name
            // before, as in ":tada:tada:", there is something other than text.
            var length = maxLength - from + 1, first: Node?
            while length > 0 {
                guard let node = first.map(cmark_node_previous) ?? cmark_node_last_child(parent), cmark_node_get_type(node) == CMARK_NODE_TEXT,
                      let s = cmark_node_get_literal(node), case let count = strlen(s), count > 0, count <= length else { return nil }
                (length, first) = (length - count, node)
            }
            guard !isInCode(parent), let node = cmark_node_new(CMARK_NODE_CUSTOM_INLINE), let shown = cmark_node_new(CMARK_NODE_TEXT) else { return nil }
            var old = first
            while let next = old { old = cmark_node_next(next); cmark_node_free(next) }
            cmark_node_set_literal(shown, String(decoding: emoji, as: UTF8.self))
            cmark_node_set_user_data(shown, UnsafeMutableRawPointer(mutating: emoji.baseAddress!))
            cmark_node_append_child(node, shown)
            cmark_inline_parser_set_offset(parser, Int32(offset + 1))
            return node
        }
    }

    /// The name, with its colons, if this is the text of an emoji that had one.
    static func name(of text: Node) -> String? {
        guard let parent = cmark_node_parent(text), cmark_node_get_type(parent) == CMARK_NODE_CUSTOM_INLINE, let emoji = cmark_node_get_user_data(text) else { return nil }
        let end = emoji.assumingMemoryBound(to: UInt8.self) - 1 // in the table, where the name is before it
        var start = end
        while UnsafePointer(start) > table.baseAddress!, start[-1] != 10 { start -= 1 }
        return ":" + String(decoding: UnsafeBufferPointer(start: start, count: end - start), as: UTF8.self) + ":"
    }

    /// Whether the end of what has been parsed is in a `<code>`, `<pre>` or `<tt>` tag. Notes the depth in each node it
    /// has seen, so that a text with thousands of names is not read from its start for each of them.
    private static func isInCode(_ parent: Node) -> Bool {
        var node = cmark_node_last_child(parent)
        while let n = node, cmark_node_get_user_data(n) == nil { node = cmark_node_previous(n) }
        var depth = node.map { Int(bitPattern: cmark_node_get_user_data($0)) - 1 } ?? 0
        node = node.map(cmark_node_next) ?? cmark_node_first_child(parent)
        while let n = node {
            if cmark_node_get_type(n) == CMARK_NODE_HTML_INLINE, let s = cmark_node_get_literal(n) {
                depth = max(0, depth + codeDepth(of: UnsafeBufferPointer(start: UnsafeRawPointer(s).assumingMemoryBound(to: UInt8.self), count: strlen(s))))
            }
            cmark_node_set_user_data(n, UnsafeMutableRawPointer(bitPattern: depth + 1))
            node = cmark_node_next(n)
        }
        return depth > 0
    }

    typealias Node = UnsafeMutablePointer<cmark_node>

    // MARK: In HTML

    /// 1 for a tag that opens an element in which names stay as they are, -1 for one that closes it, 0 for any other.
    private static func codeDepth(of tag: some Collection<UInt8>) -> Int {
        let isClosing = tag.dropFirst().first == UInt8(ascii: "/")
        let name = tag.dropFirst(isClosing ? 2 : 1).prefix(7).map { $0 | 32 }.prefix { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        return ["pre", "code", "tt", "script", "style"].contains { name.elementsEqual($0.utf8) } ? (isClosing ? -1 : 1) : 0
    }

    /// The same HTML with an emoji for each name in its text, or nil if it has none. cmark leaves blocks of HTML as they are.
    static func replacing(inHTML html: UnsafeBufferPointer<UInt8>) -> String? {
        func next(_ c: UInt8, from i: Int) -> Int { memchr(html.baseAddress! + i, Int32(c), html.count - i).map { UnsafeRawPointer($0) - UnsafeRawPointer(html.baseAddress!) } ?? html.count }
        guard !html.isEmpty else { return nil }
        var i = next(colon, from: 0)
        while i < html.count, match(in: html, at: i) == nil { i = next(colon, from: i + 1) }
        guard i < html.count else { return nil } // nearly always

        var out: [UInt8] = [], copied = 0, depth = 0
        i = 0
        while i < html.count {
            if html[i] == UInt8(ascii: "<") {
                let end = endOfTag(at: i, in: html)
                if end > i + 1 { depth = max(0, depth + codeDepth(of: html[i..<end])) }
                i = end
            } else if html[i] == colon, depth == 0, let (emoji, end) = match(in: html, at: i) {
                out += html[copied..<i]
                out += emoji
                (i, copied) = (end, end)
            } else {
                i += 1
            }
        }
        guard copied > 0 else { return nil }
        return String(decoding: out + html[copied...], as: UTF8.self)
    }

    /// Behind the tag or comment that starts here. A `<` that starts none is text.
    private static func endOfTag(at start: Int, in html: UnsafeBufferPointer<UInt8>) -> Int {
        func at(_ i: Int) -> UInt8 { i < html.count ? html[i] : 0 }
        var i = start + 1
        if at(i) == 33, at(i + 1) == 45, at(i + 2) == 45 {
            return memmem(html.baseAddress! + i, html.count - i, "-->", 3).map { UnsafeRawPointer($0) - UnsafeRawPointer(html.baseAddress!) + 3 } ?? html.count
        }
        guard [33, 47, 63].contains(at(i)) || (97...122).contains(at(i) | 32) else { return i }
        var quote: UInt8 = 0
        while i < html.count, quote != 0 || html[i] != 62 {
            if quote != 0 { if html[i] == quote { quote = 0 } } else if html[i] == 34 || html[i] == 39 { quote = html[i] }
            i += 1
        }
        return min(i + 1, html.count)
    }
}
