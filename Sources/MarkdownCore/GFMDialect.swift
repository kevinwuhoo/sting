import cmark_gfm
import cmark_gfm_extensions
import Foundation

/// GitHub Flavored Markdown through cmark-gfm. The only file that touches the C parser.
public struct GFMDialect: Dialect {
    /// Beyond this the preview is cut short, so that a small file that expands enormously
    /// (a table with thousands of columns, say) cannot exhaust the web process.
    var maxHTMLBytes = 40_000_000
    /// Off only where the question is what the Markdown itself says.
    var showsEmoji = true
    private static let cutShortNotice = "<p class=\"notice\">Preview cut short: this document is too large to display in full.</p>"

    public init() {}

    // Not CMARK_OPT_VALIDATE_UTF8: `TextSnapshot` makes only valid UTF-8.
    private static let options = CMARK_OPT_FOOTNOTES | CMARK_OPT_UNSAFE | CMARK_OPT_GITHUB_PRE_LANG

    // Process-wide and immutable once registered.
    nonisolated(unsafe) private static let extensions: [UnsafeMutablePointer<cmark_syntax_extension>] = {
        cmark_gfm_core_extensions_ensure_registered()
        let names = ["table", "strikethrough", "autolink", "tasklist", "tagfilter"]
        return names.map { (name: String) in cmark_find_syntax_extension(name)! }
    }()

    public func render(_ utf8: UnsafeBufferPointer<UInt8>) -> RenderedDocument {
        let (lineCount, definitionLines) = Self.scanLines(utf8)
        let front = Frontmatter(in: utf8)
        let body = UnsafeBufferPointer(rebasing: utf8[front.bytes...])
        let budget = maxHTMLBytes - front.html.utf8.count
        guard budget >= 0 else {
            var document = RenderedDocument(blocks: [Block(html: Self.cutShortNotice, startLine: 0)], lineCount: lineCount)
            document.isCutShort = true
            return document
        }
        guard var builder = build(body, firstLine: front.lines, budget: budget) else { return .empty }
        var blocks = builder.finish(lineCount: lineCount)
        if front.lines > 0 { blocks.insert(Block(html: front.html, startLine: 0), at: 0) }
        var document = RenderedDocument(blocks: blocks, lineCount: lineCount)
        document.bodyStart = front.lines
        document.definitionLines = definitionLines
        document.slugs = builder.slugs
        document.outline = builder.outline
        document.isCutShort = builder.truncated
        return document
    }

    public func render(_ utf8: UnsafeBufferPointer<UInt8>, for region: EditRegion, in document: RenderedDocument) -> BlockPatch? {
        let start = region.oldLines.lowerBound, end = region.oldLines.upperBound + region.delta
        if start == 0, utf8.starts(with: "---".utf8) { return nil } // may become frontmatter
        if start > document.bodyStart, utf8.starts(with: "\u{FEFF}".utf8) { return nil } // cmark skips this at the start of a text
        guard Self.scanLines(utf8).definitions.isEmpty else { return nil }

        let old = document.blocks[region.blocks]
        let headings = old.flatMap(\.headings)
        let part = Builder.Part(endLine: region.endsAtBlock ? end : nil,
                                mayUseDefinitions: !document.definitionLines.isEmpty, document: document.slugs, headings: headings[...])
        guard var builder = build(utf8, firstLine: start, budget: maxHTMLBytes, part: part), let part = builder.part,
              !builder.truncated, !part.dependsOnRest, part.endLine == nil || part.reachedEnd,
              builder.html.isSelfContained, builder.firstFootnoteLine == .max else { return nil }
        let removed = part.removed + part.headings
        guard removed.allSatisfy(document.slugs.canRemove) else { return nil }

        let blocks = builder.finish(lineCount: end)
        var splice = BlockSplice(from: Array(old), to: blocks)
        splice?.start += region.blocks.lowerBound
        return BlockPatch(region: region, blocks: blocks, removedSlugs: removed.map(\.id), addedSlugs: part.added, outline: builder.outline, splice: splice)
    }

    public func count(_ utf8: UnsafeBufferPointer<UInt8>, isFromTop: Bool) -> TextCount {
        let body = isFromTop ? UnsafeBufferPointer(rebasing: utf8[Frontmatter(in: utf8).bytes...]) : utf8
        return parse(body) { root, _, _ in Self.count(root) } ?? TextCount()
    }

    private func build(_ body: UnsafeBufferPointer<UInt8>, firstLine: Int, budget: Int, part: Builder.Part? = nil) -> Builder? {
        parse(body) { root, parser, mayHaveEmoji in
            var builder = Builder(source: body, active: cmark_parser_get_syntax_extensions(parser), firstLine: firstLine, budget: budget, part: part)
            builder.mayHaveEmoji = mayHaveEmoji
            builder.build(root)
            return builder
        }
    }

    private func parse<R>(_ body: UnsafeBufferPointer<UInt8>, _ read: (Builder.Node, UnsafeMutablePointer<cmark_parser>, _ mayHaveEmoji: Bool) -> R) -> R? {
        guard let parser = cmark_parser_new(Self.options) else { return nil }
        defer { cmark_parser_free(parser) }
        for ext in Self.extensions { cmark_parser_attach_syntax_extension(parser, ext) }
        if !body.isEmpty, memchr(body.baseAddress!, 36, body.count) != nil { cmark_parser_attach_syntax_extension(parser, MathSyntax.cmarkExtension) }
        let hasColon = showsEmoji && !body.isEmpty && memchr(body.baseAddress!, 58, body.count) != nil
        if hasColon { cmark_parser_attach_syntax_extension(parser, EmojiNames.cmarkExtension) }
        body.withMemoryRebound(to: CChar.self) { cmark_parser_feed(parser, $0.baseAddress, $0.count) }
        guard let root = cmark_parser_finish(parser) else { return nil }
        defer { cmark_node_free(root) }
        return read(root, parser, hasColon)
    }

    /// Counts lines, and finds those with "]:", without which nothing can be a link or footnote definition.
    private static func scanLines(_ utf8: UnsafeBufferPointer<UInt8>) -> (count: Int, definitions: [Int]) {
        var line = 0, from = 0, definitions: [Int] = []
        while from < utf8.count, let hit = memmem(utf8.baseAddress! + from, utf8.count - from, "]:", 2) {
            let at = UnsafeRawPointer(hit) - UnsafeRawPointer(utf8.baseAddress!)
            line += newlines(in: utf8[from..<at])
            definitions.append(line)
            from = at + 2
        }
        return (1 + line + newlines(in: utf8[from...]), definitions)
    }

    static func newlines(in bytes: Slice<UnsafeBufferPointer<UInt8>>) -> Int {
        var n = 0
        for b in bytes where b == 10 { n &+= 1 }
        return n
    }

    // MARK: - Counting

    /// Counts what a reader reads. Marks, addresses and link definitions are not in the tree's text to begin with. Code
    /// blocks, formulas, diagrams and pictures with their descriptions are left out: nobody reads them as prose, and
    /// people who write to a length mean their prose. Code within a sentence is part of it.
    private static func count(_ root: Builder.Node) -> TextCount {
        guard let iterator = cmark_iter_new(root) else { return TextCount() }
        defer { cmark_iter_free(iterator) }
        var counter = TextCounter()
        /// The text that holds a mark which cmark has left in, and the mark's length.
        var mark: (node: Builder.Node, length: Int)?
        while true {
            let event = cmark_iter_next(iterator)
            guard event != CMARK_EVENT_DONE, let node = cmark_iter_get_node(iterator) else { break }
            guard event == CMARK_EVENT_ENTER else { continue }
            let type = cmark_node_get_type(node)
            switch type {
            case CMARK_NODE_TEXT, CMARK_NODE_CODE:
                guard let s = cmark_node_get_literal(node) else { continue }
                let skipped = mark?.node == node ? mark!.length : 0, length = strlen(s) - skipped
                (s + skipped).withMemoryRebound(to: UInt8.self, capacity: length) { counter.add(UnsafeBufferPointer(start: $0, count: length)) }
            case CMARK_NODE_SOFTBREAK: counter.addSpace()
            case CMARK_NODE_LINEBREAK: counter.addLineBreak()
            case CMARK_NODE_HTML_INLINE:
                if let s = cmark_node_get_literal(node), strncasecmp(s, "<br", 3) == 0 { counter.addLineBreak() }
            case CMARK_NODE_IMAGE, CMARK_NODE_CUSTOM_INLINE: // the latter are formulas
                cmark_iter_reset(iterator, node, CMARK_EVENT_EXIT)
            case CMARK_NODE_HTML_BLOCK:
                counter.endBlock()
                if let s = cmark_node_get_literal(node) { counter.add(html: String(cString: s)) }
            default:
                guard type.rawValue & 0xC000 == 0x8000 else { continue } // a block, table cells included
                counter.endBlock()
                if type == CMARK_NODE_ITEM, Builder.startsWithBracket(node) {
                    mark = (cmark_node_first_child(cmark_node_first_child(node)), 3)
                } else if type == CMARK_NODE_BLOCK_QUOTE, cmark_node_parent(node) == root, let text = cmark_node_first_child(cmark_node_first_child(node)),
                          cmark_node_get_type(text) == CMARK_NODE_TEXT, let s = cmark_node_get_literal(text), Alert.isMark(String(cString: s)) {
                    mark = (text, strlen(s))
                }
            }
        }
        return counter.finish()
    }

    // MARK: - Tree to blocks

    private struct Builder {
        typealias Node = UnsafeMutablePointer<cmark_node>

        /// Set when rendering part of a document. Notes anything that depends on the rest or affects it.
        struct Part {
            /// Stop at the block that starts on this line.
            let endLine: Int?
            let mayUseDefinitions: Bool
            let document: HeadingSlugs
            /// Headings in the old version of this part that have not turned up again.
            var headings: ArraySlice<HeadingSlugs.Heading>
            var removed: [HeadingSlugs.Heading] = []
            var added: [String] = []
            var reachedEnd = false
            var dependsOnRest = false

            /// Headings that were here before keep their anchors. A new one must be the only one of its name.
            /// Compares bytes, as `Block.rendersSame` does.
            mutating func heading(titled title: String) -> HeadingSlugs.Heading? {
                let base = HeadingSlugs.slug(title)
                if base.isEmpty { return nil }
                if let i = headings.firstIndex(where: { $0.base.utf8.elementsEqual(base.utf8) }) {
                    removed += headings[..<i]
                    headings = headings[i...]
                    return headings.removeFirst()
                }
                if document.contains(base) || added.contains(base) { dependsOnRest = true }
                added.append(base)
                return HeadingSlugs.Heading(base: base, id: base)
            }
        }

        let source: UnsafeBufferPointer<UInt8>
        let active: UnsafeMutablePointer<cmark_llist>?
        let firstLine: Int
        var budget: Int
        var part: Part?
        var blocks: [Block] = []
        var slugs = HeadingSlugs()
        var outline: [OutlineHeading] = []
        var html = HTMLPairing()
        var firstFootnoteLine = Int.max
        var truncated = false
        var hasTasks = false
        var mayHaveEmoji = false
        /// Where a line of the source starts, to find the next one from there.
        private var place = (line: 0, start: 0)

        init(source: UnsafeBufferPointer<UInt8>, active: UnsafeMutablePointer<cmark_llist>?, firstLine: Int, budget: Int, part: Part?) {
            (self.source, self.active, self.firstLine, self.budget, self.part) = (source, active, firstLine, budget, part)
        }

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
                var start = line(Int32(reported)), startsAlone = true
                if let paragraph = orphanParagraph {
                    orphanParagraph = nil
                    startsAlone = false
                    blocks[paragraph].startLine = start
                    start = max(start, line(cmark_node_get_end_line(node) - Self.childCount(node)))
                } else if reported == 0 {
                    orphanParagraph = blocks.count
                    start = blocks.last?.startLine ?? firstLine
                }

                if let end = part?.endLine, start == end {
                    part!.reachedEnd = startsAlone
                    return
                }

                guard var text = render(node, from: start) else { break }
                var heading: HeadingSlugs.Heading?
                if type == CMARK_NODE_HEADING {
                    let (title, shown) = Self.plainText(node)
                    heading = part == nil ? slugs.heading(titled: title) : part!.heading(titled: title)
                    if !shown.isEmpty { outline.append(OutlineHeading(level: Int(cmark_node_get_heading_level(node)), title: shown, line: start, anchor: heading?.id)) }
                    if let heading { text = HeadingSlugs.addID(heading.id, to: text) }
                } else if type == CMARK_NODE_BLOCK_QUOTE {
                    text = Alert.convert(text)
                } else if type == CMARK_NODE_HTML_BLOCK {
                    html.scan(text, block: blocks.count)
                }
                if type != CMARK_NODE_HTML_BLOCK, html.hasOpenElement || part != nil { scanInlineHTML(node) }
                if part?.mayUseDefinitions == true, Self.hasLooseBracket(node) { part?.dependsOnRest = true }
                blocks.append(Block(html: text, startLine: start, headings: heading.map { [$0] } ?? []))
                blocks[blocks.count - 1].startsAlone = startsAlone
                // Leaves only the footnotes in the tree, so that they can be rendered together below.
                cmark_node_free(node)
            }
            if firstFootnoteLine != .max, !truncated, let notes = render(root, from: firstFootnoteLine) {
                blocks.append(Block(html: notes, startLine: .max))
            }
        }

        mutating func finish(lineCount: Int) -> [Block] {
            // Footnotes render last. Map them to their source only if they are last there too.
            if let last = blocks.last, last.startLine == .max {
                let previous = blocks.dropLast().last?.startLine ?? -1
                let start = firstFootnoteLine > previous ? firstFootnoteLine : lineCount
                blocks[blocks.count - 1].startLine = start
                if hasTasks, start != firstFootnoteLine {
                    let moved = TaskBox.move(last.html, by: firstFootnoteLine - start)
                    blocks[blocks.count - 1].hasTasksAbove = moved != last.html
                    blocks[blocks.count - 1].html = moved
                }
            }
            blocks = html.merge(blocks, hasTasks: hasTasks)
            if truncated {
                blocks.append(Block(html: cutShortNotice, startLine: blocks.last?.startLine ?? firstLine))
            }
            return blocks
        }

        private func line(_ oneBased: Int32) -> Int { firstLine + max(0, Int(oneBased) - 1) }

        private mutating func render(_ node: Node, from start: Int) -> String? {
            addTaskBoxes(in: node, from: start)
            guard let raw = cmark_render_html(node, options, active) else { return nil }
            defer { free(raw) }
            let length = strlen(raw)
            budget -= length
            guard budget >= 0 else { truncated = true; return nil }
            return String(decoding: UnsafeRawBufferPointer(start: raw, count: length), as: UTF8.self)
        }

        /// Replaces cmark's task boxes, which cannot be told from raw HTML, with ones that say where they are. Theirs
        /// also stand on a line of their own in a list with blank lines, and are ticked if "[x]" comes later in the line.
        /// Also puts emoji in blocks of HTML, which can be in the same places.
        /// Looks only at lists and what can hold them, which takes far less time than rendering them.
        private mutating func addTaskBoxes(in top: Node, from start: Int) {
            func canHoldTasks(_ node: Node) -> Bool {
                switch cmark_node_get_type(node) {
                case CMARK_NODE_LIST, CMARK_NODE_ITEM, CMARK_NODE_BLOCK_QUOTE, CMARK_NODE_DOCUMENT, CMARK_NODE_FOOTNOTE_DEFINITION: true
                default: false
                }
            }
            var node = top
            while true {
                let type = cmark_node_get_type(node)
                if type == CMARK_NODE_ITEM, cmark_node_get_syntax_extension(node) != nil || Self.startsWithBracket(node) { addTaskBox(to: node, from: start) }
                if type == CMARK_NODE_HTML_BLOCK, mayHaveEmoji { Self.addEmoji(toHTML: node) }
                if canHoldTasks(node), let child = cmark_node_first_child(node) {
                    node = child
                    continue
                }
                while node != top, cmark_node_next(node) == nil {
                    node = cmark_node_parent(node)
                }
                if node == top { return }
                node = cmark_node_next(node)
            }
        }

        private static func addEmoji(toHTML node: Node) {
            guard let s = cmark_node_get_literal(node) else { return }
            let html = UnsafeRawBufferPointer(start: s, count: strlen(s)).withMemoryRebound(to: UInt8.self, EmojiNames.replacing)
            if let html { cmark_node_set_literal(node, html) }
        }

        /// cmark sees no tasks in quotes or right after another list marker, where GitHub does, and leaves "[ ]" at the
        /// start of their text.
        static func startsWithBracket(_ item: Node) -> Bool {
            guard let paragraph = cmark_node_first_child(item), cmark_node_get_type(paragraph) == CMARK_NODE_PARAGRAPH,
                  let text = cmark_node_first_child(paragraph), cmark_node_get_type(text) == CMARK_NODE_TEXT, let s = cmark_node_get_literal(text) else { return false }
            return s[0] == 91 && s[1] != 0 && s[2] == 93 && (s[3] == 0 || s[3] == 32 || s[3] == 9)
        }

        /// Leaves cmark's box, which cannot be clicked, if the source does not have one where the item starts.
        private mutating func addTaskBox(to item: Node, from start: Int) {
            let line = line(cmark_node_get_start_line(item)), text = sourceLine(line - firstLine)
            var column = Int(cmark_node_get_start_column(item)) - 1
            while column < text.count, text[text.startIndex + column] != 91 { column += 1 }
            guard let isTicked = TaskBox.state(in: text, at: column), let box = cmark_node_new(CMARK_NODE_CUSTOM_INLINE) else { return }
            cmark_node_set_on_enter(box, TaskBox.html(line: line - start, column: column, isTicked: isTicked))
            var paragraph = cmark_node_first_child(item)
            if cmark_node_get_syntax_extension(item) == nil, let text = cmark_node_first_child(paragraph) { // cmark saw no task
                cmark_node_set_literal(text, String(cString: cmark_node_get_literal(text)).dropFirst(3).trimmingPrefix { $0 == " " || $0 == "\t" }.description)
                if part?.mayUseDefinitions == true { part?.dependsOnRest = true } // "[x]" could name one
            }
            cmark_node_set_syntax_extension(item, nil)
            if paragraph.map(cmark_node_get_type) != CMARK_NODE_PARAGRAPH { // no text yet
                paragraph = cmark_node_new(CMARK_NODE_PARAGRAPH)
                cmark_node_prepend_child(item, paragraph)
            }
            cmark_node_prepend_child(paragraph, box)
            hasTasks = true
        }

        /// Items come in the order of their lines, except for those in footnotes.
        private mutating func sourceLine(_ line: Int) -> Slice<UnsafeBufferPointer<UInt8>> {
            if line < place.line { place = (0, 0) }
            func end(from start: Int) -> Int {
                memchr(source.baseAddress! + start, 10, source.count - start).map { UnsafeRawPointer($0) - UnsafeRawPointer(source.baseAddress!) } ?? source.count
            }
            while place.line < line, place.start < source.count { place = (place.line + 1, min(end(from: place.start) + 1, source.count)) }
            return source[place.start..<end(from: place.start)]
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

        /// Brackets that did not make a link or footnote here would if they named a definition elsewhere.
        private static func hasLooseBracket(_ node: Node) -> Bool {
            guard let iterator = cmark_iter_new(node) else { return true }
            defer { cmark_iter_free(iterator) }
            while true {
                let event = cmark_iter_next(iterator)
                if event == CMARK_EVENT_DONE { return false }
                guard event == CMARK_EVENT_ENTER, let n = cmark_iter_get_node(iterator), cmark_node_get_type(n) == CMARK_NODE_TEXT,
                      let s = cmark_node_get_literal(n) else { continue }
                if strchr(s, 93) != nil || strstr(s, "[^") != nil { return true }
            }
        }

        private static func childCount(_ node: Node) -> Int32 {
            var n: Int32 = 0
            var child = cmark_node_first_child(node)
            while let c = child { n += 1; child = cmark_node_next(c) }
            return n
        }

        /// A heading's text, for its anchor and for the table of contents.
        private static func plainText(_ node: Node) -> (anchor: String, shown: String) {
            guard let iterator = cmark_iter_new(node) else { return ("", "") }
            defer { cmark_iter_free(iterator) }
            var text = "", shown = "", imageDepth = 0
            func add(_ s: String) {
                if imageDepth == 0 { text += s } // GitHub's anchors leave out alt text
                shown += s
            }
            while true {
                let event = cmark_iter_next(iterator)
                if event == CMARK_EVENT_DONE { return (text, String(shown.prefix(200)).trimmingCharacters(in: .whitespaces)) }
                guard let n = cmark_iter_get_node(iterator) else { continue }
                let type = cmark_node_get_type(n)
                if type == CMARK_NODE_IMAGE { imageDepth += event == CMARK_EVENT_ENTER ? 1 : -1 }
                guard event == CMARK_EVENT_ENTER else { continue }
                if type == CMARK_NODE_TEXT || type == CMARK_NODE_CODE, let s = cmark_node_get_literal(n) {
                    if type == CMARK_NODE_TEXT, let name = EmojiNames.name(of: n) { // "# :tada: New" is at "#tada-new"
                        if imageDepth == 0 { text += name }
                        shown += String(cString: s)
                    } else {
                        add(String(cString: s))
                    }
                } else if type == CMARK_NODE_SOFTBREAK || type == CMARK_NODE_LINEBREAK {
                    add(" ")
                } else if type == CMARK_NODE_HTML_INLINE, let s = cmark_node_get_literal(n), strncasecmp(s, "<br", 3) == 0 {
                    shown += " "
                }
            }
        }
    }
}

/// GitHub's `> [!NOTE]` callouts, which cmark leaves as plain quotes.
private enum Alert {
    private static let kinds = ["Note", "Tip", "Important", "Warning", "Caution"]

    static func isMark(_ text: String) -> Bool { kinds.contains { text.uppercased() == "[!\($0.uppercased())]" } }

    static func convert(_ html: String) -> String {
        let opening = "<blockquote>\n<p>[!"
        guard html.hasPrefix(opening) else { return html }
        for kind in kinds {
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
