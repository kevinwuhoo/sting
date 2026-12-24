import cmark_gfm
import cmark_gfm_extensions
import Foundation

/// GitHub Flavored Markdown through cmark-gfm. The only file that touches the C parser.
public struct GFMDialect: Dialect {
    /// Beyond this the preview is cut short, so that a small file that expands enormously
    /// (a table with thousands of columns, say) cannot exhaust the web process.
    var maxHTMLBytes = 40_000_000

    public init() {}

    private static let options = CMARK_OPT_FOOTNOTES | CMARK_OPT_UNSAFE | CMARK_OPT_GITHUB_PRE_LANG | CMARK_OPT_VALIDATE_UTF8

    // Process-wide and immutable once registered.
    nonisolated(unsafe) private static let extensions: [UnsafeMutablePointer<cmark_syntax_extension>] = {
        cmark_gfm_core_extensions_ensure_registered()
        let names = ["table", "strikethrough", "autolink", "tasklist", "tagfilter"]
        return names.map { (name: String) in cmark_find_syntax_extension(name)! }
    }()

    public func render(_ utf8: UnsafeBufferPointer<UInt8>) -> RenderedDocument {
        let lineCount = 1 + Self.newlines(in: utf8[...])
        let front = Frontmatter.length(in: utf8)
        let body = UnsafeBufferPointer(rebasing: utf8[front.bytes...])

        guard let parser = cmark_parser_new(Self.options) else { return .empty }
        defer { cmark_parser_free(parser) }
        for ext in Self.extensions { cmark_parser_attach_syntax_extension(parser, ext) }
        body.withMemoryRebound(to: CChar.self) { cmark_parser_feed(parser, $0.baseAddress, $0.count) }
        guard let root = cmark_parser_finish(parser) else { return .empty }
        defer { cmark_node_free(root) }

        var builder = Builder(active: cmark_parser_get_syntax_extensions(parser), firstLine: front.lines, budget: maxHTMLBytes)
        builder.build(root)
        return RenderedDocument(blocks: builder.finish(lineCount: lineCount), lineCount: lineCount)
    }

    static func newlines(in bytes: Slice<UnsafeBufferPointer<UInt8>>) -> Int {
        var n = 0
        for b in bytes where b == 10 { n &+= 1 }
        return n
    }

    // MARK: - Tree to blocks

    private struct Builder {
        typealias Node = UnsafeMutablePointer<cmark_node>

        let active: UnsafeMutablePointer<cmark_llist>?
        let firstLine: Int
        var budget: Int
        var blocks: [Block] = []
        var slugs = HeadingSlugs()
        var html = HTMLPairing()
        var firstFootnoteLine = Int.max
        var truncated = false

        mutating func build(_ root: Node) {
            var next = cmark_node_first_child(root)
            var orphanParagraph: Int?
            while let node = next, !truncated {
                next = cmark_node_next(node)
                let type = cmark_node_get_type(node)
                if type == CMARK_NODE_FOOTNOTE_DEFINITION {
                    firstFootnoteLine = min(firstFootnoteLine, line(cmark_node_get_start_line(node)))
                    continue
                }

                // A table that directly follows paragraph text: cmark reports the paragraph at line 0 and the
                // table at the paragraph's first line. The table's own row count recovers the split.
                let reported = Int(cmark_node_get_start_line(node))
                var start = line(Int32(reported))
                if let paragraph = orphanParagraph {
                    orphanParagraph = nil
                    blocks[paragraph].startLine = start
                    start = max(start, line(cmark_node_get_end_line(node) - Self.childCount(node)))
                } else if reported == 0 {
                    orphanParagraph = blocks.count
                    start = blocks.last?.startLine ?? firstLine
                }

                guard var text = render(node) else { break }
                if type == CMARK_NODE_HEADING {
                    text = slugs.addID(to: text, title: Self.plainText(node))
                } else if type == CMARK_NODE_BLOCK_QUOTE {
                    text = Alert.convert(text)
                } else if type == CMARK_NODE_HTML_BLOCK {
                    html.scan(text, block: blocks.count)
                }
                if type != CMARK_NODE_HTML_BLOCK, html.hasOpenElement { scanInlineHTML(node) }
                blocks.append(Block(html: text, startLine: start))
                // Leaves only the footnotes in the tree, so that they can be rendered together below.
                cmark_node_free(node)
            }
            if firstFootnoteLine != .max, !truncated, let notes = render(root) {
                blocks.append(Block(html: notes, startLine: .max))
            }
        }

        mutating func finish(lineCount: Int) -> [Block] {
            // Footnotes render last. Map them to their source only if they are last there too.
            if let last = blocks.last, last.startLine == .max {
                let previous = blocks.dropLast().last?.startLine ?? -1
                blocks[blocks.count - 1].startLine = firstFootnoteLine > previous ? firstFootnoteLine : lineCount
            }
            blocks = html.merge(blocks)
            if truncated {
                blocks.append(Block(html: "<p class=\"notice\">Preview cut short: this document is too large to display in full.</p>",
                                    startLine: blocks.last?.startLine ?? 0))
            }
            return blocks
        }

        private func line(_ oneBased: Int32) -> Int { firstLine + max(0, Int(oneBased) - 1) }

        private mutating func render(_ node: Node) -> String? {
            guard let raw = cmark_render_html(node, options, active) else { return nil }
            defer { free(raw) }
            let length = strlen(raw)
            budget -= length
            guard budget >= 0 else { truncated = true; return nil }
            let text = String(decoding: UnsafeRawBufferPointer(start: raw, count: length), as: UTF8.self)
            // In a list with blank lines cmark puts the checkbox before the paragraph, on a line of its own.
            let box = " disabled=\"\" /> \n<p>"
            guard strstr(raw, box) != nil else { return text }
            return ["<input type=\"checkbox\"", "<input type=\"checkbox\" checked=\"\""].reduce(text) {
                $0.replacingOccurrences(of: "<li>" + $1 + box, with: "<li><p>" + $1 + " disabled=\"\" /> ")
            }
        }

        /// An element opened by an HTML block may be closed in the middle of a later paragraph.
        private mutating func scanInlineHTML(_ node: Node) {
            guard let iterator = cmark_iter_new(node) else { return }
            defer { cmark_iter_free(iterator) }
            html.beginInline()
            while true {
                let event = cmark_iter_next(iterator)
                if event == CMARK_EVENT_DONE { return }
                guard event == CMARK_EVENT_ENTER, let n = cmark_iter_get_node(iterator) else { continue }
                let type = cmark_node_get_type(n)
                if type == CMARK_NODE_HTML_INLINE || type == CMARK_NODE_HTML_BLOCK, let s = cmark_node_get_literal(n) {
                    html.scanInline(String(cString: s), block: blocks.count)
                }
            }
        }

        private static func childCount(_ node: Node) -> Int32 {
            var n: Int32 = 0
            var child = cmark_node_first_child(node)
            while let c = child { n += 1; child = cmark_node_next(c) }
            return n
        }

        private static func plainText(_ node: Node) -> String {
            guard let iterator = cmark_iter_new(node) else { return "" }
            defer { cmark_iter_free(iterator) }
            var text = "", imageDepth = 0
            while true {
                let event = cmark_iter_next(iterator)
                if event == CMARK_EVENT_DONE { return text }
                guard let n = cmark_iter_get_node(iterator) else { continue }
                let type = cmark_node_get_type(n)
                // GitHub's anchors leave out alt text.
                if type == CMARK_NODE_IMAGE { imageDepth += event == CMARK_EVENT_ENTER ? 1 : -1 }
                guard event == CMARK_EVENT_ENTER, imageDepth == 0 else { continue }
                if type == CMARK_NODE_TEXT || type == CMARK_NODE_CODE, let s = cmark_node_get_literal(n) {
                    text += String(cString: s)
                } else if type == CMARK_NODE_SOFTBREAK || type == CMARK_NODE_LINEBREAK {
                    text += " "
                }
            }
        }
    }
}

/// YAML frontmatter, which GitHub does not show as body text. The highlighter applies the same rule
/// (`LineIndex.frontmatterLineCount`); a test keeps the two in step.
enum Frontmatter {
    static let maxLines = 500

    static func length(in text: UnsafeBufferPointer<UInt8>) -> (bytes: Int, lines: Int) {
        var start = 0
        for line in 0..<maxLines {
            guard start < text.count else { break }
            let end = text[start...].firstIndex(of: 10) ?? text.count
            var last = end
            while last > start, text[last - 1] == 32 || text[last - 1] == 9 { last -= 1 }
            let isFence = last - start == 3 && text[start] == 45 && text[start + 1] == 45 && text[start + 2] == 45
            if line == 0, !isFence { break }
            if line == 1, last == start { break }
            if line > 0, isFence { return (min(end + 1, text.count), line + 1) }
            start = end + 1
        }
        return (0, 0)
    }
}

/// GitHub's `> [!NOTE]` callouts, which cmark leaves as plain quotes.
private enum Alert {
    static func convert(_ html: String) -> String {
        let opening = "<blockquote>\n<p>[!"
        guard html.hasPrefix(opening) else { return html }
        for kind in ["Note", "Tip", "Important", "Warning", "Caution"] {
            let head = opening + kind.uppercased() + "]"
            guard html.prefix(head.count).uppercased() == head.uppercased() else { continue }
            let rest = html.dropFirst(head.count)
            let title = "<blockquote class=\"alert \(kind.lowercased())\">\n<p class=\"alert-title\">\(kind)</p>\n"
            if rest.hasPrefix("<br />\n") { return title + "<p>" + rest.dropFirst(7) } // two spaces after the marker
            if rest.hasPrefix("\n") { return title + "<p>" + rest.dropFirst() }
            if rest.hasPrefix("</p>\n") { return title + rest.dropFirst(5) }
        }
        return html
    }
}
