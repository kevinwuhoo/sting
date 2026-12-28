import cmark_gfm
import Foundation

/// GitHub's `$a$`, `` $`a`$ `` and `$$a$$`, as an extension to cmark. It takes a formula out of the text before cmark
/// can read `_`, `*` or `\\` in it as Markdown, and never sees code, HTML tags or link addresses, which cmark takes first.
///
/// A formula becomes `<span class="math"><code>a</code></span>`, or `class="math display"`; see `PreviewPage`.
/// ```` ```math ```` needs nothing here, as it is an ordinary code block.
public enum MathSyntax {
    // Process-wide and immutable once made.
    nonisolated(unsafe) static let cmarkExtension: UnsafeMutablePointer<cmark_syntax_extension> = {
        let ext = cmark_syntax_extension_new("math")!
        cmark_syntax_extension_set_special_inline_chars(ext, cmark_llist_append(cmark_get_default_mem_allocator(), nil, UnsafeMutableRawPointer(bitPattern: UInt(dollar))))
        cmark_syntax_extension_set_match_inline_func(ext) { _, _, _, _, parser in
            guard let parser, let chunk = cmark_inline_parser_get_chunk(parser) else { return nil }
            let text = UnsafeBufferPointer(start: chunk.pointee.data, count: Int(chunk.pointee.len))
            guard let formula = MathSyntax.formula(in: text, at: Int(cmark_inline_parser_get_offset(parser))) else { return nil }
            cmark_inline_parser_set_offset(parser, Int32(formula.end))
            // A code node inside, so that anchors, alternative texts and the table of contents get the source.
            guard let node = cmark_node_new(CMARK_NODE_CUSTOM_INLINE), let code = cmark_node_new(CMARK_NODE_CODE) else { return nil }
            cmark_node_set_on_enter(node, formula.isDisplay ? "<span class=\"math display\">" : "<span class=\"math\">")
            cmark_node_set_on_exit(node, "</span>")
            cmark_node_set_literal(code, String(decoding: text[formula.source], as: UTF8.self))
            cmark_node_append_child(node, code)
            return node
        }
        return ext
    }()

    private static let dollar = UInt8(ascii: "$"), backtick = UInt8(ascii: "`"), backslash = UInt8(ascii: "\\")

    /// The formula that the dollar sign at `start` opens. Looks no further than the next dollar sign that could close
    /// it, so a text full of prices takes no longer than any other.
    ///
    /// As on GitHub, what is inside may not start or end with a space, and a letter or digit may not touch the outside:
    /// "$5 and $10" and "US$" stay text.
    static func formula(in text: UnsafeBufferPointer<UInt8>, at start: Int) -> (source: Range<Int>, end: Int, isDisplay: Bool)? {
        func at(_ i: Int) -> UInt8 { text.indices.contains(i) ? text[i] : 10 }
        func isEscaped(_ i: Int) -> Bool {
            var n = i
            while n > 0, text[n - 1] == backslash { n -= 1 }
            return (i - n) % 2 == 1
        }
        func run(_ i: Int) -> Int { var n = 0; while at(i + n) == dollar { n += 1 }; return n }

        let marks = run(start)
        guard marks <= 2, at(start - 1) != dollar, !isWord(at(start - 1)) else { return nil }
        let quoted = marks == 1 && at(start + 1) == backtick
        let from = start + marks + (quoted ? 1 : 0)

        var close = from
        while true {
            guard close < text.count, let hit = memchr(text.baseAddress! + close, Int32(dollar), text.count - close) else { return nil }
            close = UnsafeRawPointer(hit) - UnsafeRawPointer(text.baseAddress!)
            if isEscaped(close) { close += 1; continue }
            let n = run(close)
            if marks == 2, n == 1 { close += 1; continue } // $$ \text{$a$} $$
            guard n == marks else { return nil }
            break
        }

        let end = close + marks
        guard close > from, !isWord(at(end)) else { return nil }
        let source = from..<(quoted ? close - 1 : close)
        guard text[source].contains(where: { !isSpace($0) }) else { return nil }
        if quoted { return at(close - 1) == backtick ? (source, end, false) : nil }

        // $$ may stand on lines of their own.
        var line = start
        while line > 0, at(line - 1) == 32 || at(line - 1) == 9 { line -= 1 }
        if marks == 1 || at(line - 1) != 10 {
            guard !isSpace(at(from)), !isSpace(at(close - 1)) else { return nil }
        }
        return isInterrupted(text[source]) ? nil : (source, end, marks == 2)
    }

    /// Whether code, a link or a tag starts between the two dollar signs, which then have nothing to do with each other.
    private static func isInterrupted(_ source: Slice<UnsafeBufferPointer<UInt8>>) -> Bool {
        var depth = 0, previous: UInt8 = 0, beforePrevious: UInt8 = 0
        for c in source {
            switch c {
            case backtick: return true
            case UInt8(ascii: "["): depth += 1
            case UInt8(ascii: "]"): depth -= 1
            case UInt8(ascii: "(") where previous == UInt8(ascii: "]") && depth < 0: return true // $5](address$
            case UInt8(ascii: "/") where previous == c && beforePrevious == UInt8(ascii: ":"): return true // an address
            case UInt8(ascii: "\"") where previous == UInt8(ascii: "="): return true // an attribute
            default: break
            }
            (beforePrevious, previous) = (previous, c)
        }
        return false
    }

    /// Whether the place between the two texts, which are one paragraph, is in a formula.
    public static func holds(_ before: String, before after: String) -> Bool {
        let caret = before.utf8.count
        var text = before + after
        return text.withUTF8 { b in
            var i = 0
            while i < caret {
                if b[i] == backslash { i += 2; continue }
                guard b[i] == dollar else { i += 1; continue }
                guard let formula = formula(in: b, at: i) else { while i < caret, b[i] == dollar { i += 1 }; continue }
                if caret < formula.end { return true }
                i = formula.end
            }
            return false
        }
    }

    private static func isSpace(_ c: UInt8) -> Bool { c == 32 || (9...13).contains(c) }
    private static func isWord(_ c: UInt8) -> Bool { (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) }
}
