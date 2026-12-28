import Foundation

/// What other apps put on the clipboard, as Markdown. Nil where plain text does as well.
///
/// `HTMLReader` turns HTML into `Part`s and `MarkdownWriter` writes those.
public struct PastedMarkdown: Equatable, Sendable {
    public enum Edge: Sendable { case text, list, other }

    public let text: String
    /// What it starts and ends with, which decides how it joins the text around it.
    public let first: Edge, last: Edge
    /// A piece of a paragraph, not a block of its own.
    public let isInline: Bool
    private let parts: [Part]

    /// More than this would keep the app waiting. It is pasted as plain text.
    private static let maxBytes = 2_000_000

    public init?(html: String) {
        guard html.utf8.count <= Self.maxBytes, let root = HTMLNode.parse(html), !HTMLReader.isCode(root) else { return nil }
        var reader = HTMLReader()
        reader.add(root, .init())
        reader.flush()
        guard !reader.isTooLarge else { return nil }
        // A single row or column of a spreadsheet makes no table, however its cells look.
        if let table = HTMLReader.onlyTable(in: root), !table.contains(HTMLNode.blocks.subtracting(["div", "p"])), !reader.parts.contains(where: \.isTable) { return nil }
        self.init(reader.parts)
    }

    /// Rows and columns from a spreadsheet that gives no HTML. Nil when the text may well be something else.
    public init?(tabSeparated text: String) {
        guard text.utf8.count <= Self.maxBytes, let rows = Self.rows(text), rows.count > 1, let count = rows.first?.count, count > 1,
              rows.allSatisfy({ $0.count == count && !$0.allSatisfy(\.isEmpty) }), rows.dropFirst().allSatisfy({ !$0[0].isEmpty }), // else code
              !rows.contains(where: { row in ["{", "}", ";"].contains { row.last!.hasSuffix($0) } }) else { return nil }
        self.init([.table(rows.map { $0.map { cell in
            Run.tidy(cell.split(separator: "\n", omittingEmptySubsequences: false).flatMap { [Run(text: String($0)), .lineBreak] })
        } }, Array(repeating: .none, count: count))])
    }

    private init?(_ parts: [Part]) {
        guard let first = parts.first, let last = parts.last, !parts.allSatisfy(\.isPlain) else { return nil }
        let writer = MarkdownWriter()
        text = writer.lines(parts).joined(separator: "\n")
        if writer.isTooLarge { return nil }
        (self.first, self.last) = (first.edge, last.edge)
        isInline = parts.count == 1 && first.edge == .text
        self.parts = parts
    }

    /// Whether an image is all there is, as when one is copied in a browser.
    public static func isImage(html: String) -> Bool {
        func count(_ node: HTMLNode) -> Int? { // nil for text
            if node.name.isEmpty { return node.isBlank ? 0 : nil }
            return node.isSkipped ? 0 : node.children.reduce(node.name == "img" ? 1 : 0) { sum, child in sum.flatMap { sum in count(child).map { sum + $0 } } }
        }
        return HTMLNode.parse(html).flatMap(count) == 1
    }

    /// An image's description, with a backslash only where it would read differently.
    public static func description(_ text: String, inCell isInCell: Bool) -> String {
        let address = "https://a", image = Run(text: text, kind: .image(address)), writer = MarkdownWriter()
        return String((isInCell ? writer.cell([image]) : writer.lines([.paragraph([image])]).joined()).dropFirst(2).dropLast(address.count + 3))
    }

    /// For the cell of a table, which is a single line.
    public var cell: String { MarkdownWriter().cell(Part.lines(parts)) }

    /// A cell with a tab, a newline or a quote in it stands in quotes, where a quote is doubled.
    private static func rows(_ text: String) -> [[String]]? {
        guard text.utf8.contains(9) else { return nil }
        let u = Array(text.replacing("\r\n", with: "\n").replacing("\r", with: "\n").utf8)
        var rows: [[String]] = [[]], i = 0
        while true {
            var cell: [UInt8] = [], end = i
            if i < u.count, u[i] == 34 {
                end += 1
                while end < u.count, u[end] != 34 || (end + 1 < u.count && u[end + 1] == 34) {
                    cell.append(u[end])
                    end += u[end] == 34 ? 2 : 1
                }
                end += 1
            }
            if end == i || end > u.count || (end < u.count && u[end] != 9 && u[end] != 10) { // no quotes around it
                end = u[i...].firstIndex { $0 == 9 || $0 == 10 } ?? u.count
                cell = Array(u[i..<end])
            }
            rows[rows.count - 1].append(String(decoding: cell, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            if end >= u.count { return rows }
            i = end + 1
            if u[end] == 10 {
                if i == u.count { return rows }
                rows.append([])
            }
        }
    }
}

// MARK: - What is in the text

/// A stretch of text with one format.
struct Run: Equatable {
    enum Kind: Equatable { case text, lineBreak, image(String) }
    struct Format: Equatable {
        var bold = false, italic = false, strike = false
        var link: String?

        func common(with other: Format) -> Format {
            Format(bold: bold && other.bold, italic: italic && other.italic, strike: strike && other.strike, link: link == other.link ? link : nil)
        }
    }

    /// Of an image, its description.
    var text = ""
    var kind = Kind.text
    var isCode = false
    var format = Format()
    /// An address that links to itself, which needs no marks.
    var isAddress = false

    static let lineBreak = Run(kind: .lineBreak)
    var isPlain: Bool { kind == .lineBreak || (kind == .text && !isCode && format == Format()) }

    /// Browsers and cmark treat spaces the same way: any number is one, and none at the edges.
    /// They also move out of the formatting, because marks must touch the text.
    static func tidy(_ runs: [Run]) -> [Run] {
        var tidy: [Run] = [], hasSpace = false
        func add(_ run: Run) {
            if let last = tidy.last, last.kind == .text, run.kind == .text, last.isCode == run.isCode, last.format == run.format, !last.isAddress, !run.isAddress {
                tidy[tidy.count - 1].text += run.text
            } else {
                tidy.append(run)
            }
        }
        for var run in runs {
            guard run.kind == .text else {
                if hasSpace, run.kind != .lineBreak, let last = tidy.last, last.kind != .lineBreak { add(Run(text: " ", format: last.format.common(with: run.format))) }
                hasSpace = false
                tidy.append(run)
                continue
            }
            let isSpace = { (c: Unicode.Scalar) in c.value <= 32 || c.value == 0xA0 }
            let scalars = run.text.unicodeScalars
            if let first = scalars.first, isSpace(first) { hasSpace = true }
            let words = scalars.split(whereSeparator: isSpace).map { String(String.UnicodeScalarView($0.filter { $0.value != 0x200B && $0.value != 0xFEFF })) }.filter { !$0.isEmpty }
            guard !words.isEmpty else { continue }
            run.text = words.joined(separator: " ")
            if let link = run.format.link, !run.isCode, isAddress(run.text, of: link) { (run.format.link, run.isAddress) = (nil, true) }
            if hasSpace, let last = tidy.last, last.kind != .lineBreak { add(Run(text: " ", format: last.format.common(with: run.format))) }
            add(run)
            hasSpace = isSpace(scalars.last!)
        }
        while tidy.last?.kind == .lineBreak { tidy.removeLast() }
        tidy.removeFirst(tidy.prefix { $0.kind == .lineBreak }.count)
        for i in tidy.indices where tidy[i].kind == .lineBreak && tidy[i - 1].kind != .lineBreak && tidy[i + 1].kind != .lineBreak {
            tidy[i].format = tidy[i - 1].format.common(with: tidy[i + 1].format)
        }
        return tidy
    }

    private static func isAddress(_ text: String, of link: String) -> Bool {
        let prefix = text.contains("://") ? "" : text.hasPrefix("www.") ? "http://" : text.contains("@") ? "mailto:" : nil
        guard let prefix, let full = HTMLReader.address(prefix + text) else { return false }
        return comparable(full) == comparable(link) || comparable(full + "/") == comparable(link)
    }

    private static func comparable(_ address: String) -> String { address.removingPercentEncoding ?? address }

    /// For telling whether two texts look the same to the reader.
    static func comparable(_ runs: [Run]) -> [Run] {
        var same: [Run] = []
        for var run in runs {
            run.isAddress = false
            run.format.link = run.format.link.map(comparable)
            if case .image(let address) = run.kind { run.kind = .image(comparable(address)) }
            if run.kind == .lineBreak { run.format = Format() }
            if let last = same.last, last.kind == .text, run.kind == .text, last.isCode == run.isCode, last.format == run.format { same[same.count - 1].text += run.text } else { same.append(run) }
        }
        return same
    }

    /// Headings and the cells of a table's head are bold anyway.
    static func withoutBold(_ runs: [Run]) -> [Run] {
        guard runs.allSatisfy({ $0.format.bold || $0.kind != .text || $0.text == " " }) else { return runs }
        return tidy(runs.map { var run = $0; run.format.bold = false; return run })
    }
}

indirect enum Part: Equatable, Sendable {
    struct Item: Equatable, Sendable { var isTicked: Bool?; var parts: [Part] }

    case paragraph([Run])
    case heading(Int, [Run])
    case code(String, language: String)
    case quote([Part])
    case list(start: Int?, [Item])
    case table([[[Run]]], [Table.Alignment])
    case rule

    var isPlain: Bool { if case .paragraph(let runs) = self { runs.allSatisfy(\.isPlain) } else { false } }
    var isTable: Bool { if case .table = self { true } else { false } }
    var edge: PastedMarkdown.Edge { switch self { case .paragraph: .text; case .list: .list; default: .other } }

    /// For a table cell, which has room for text only.
    var runs: [Run] {
        switch self {
        case .paragraph(let runs), .heading(_, let runs): runs
        case .code(let text, _): text.split(separator: "\n").flatMap { [Run(text: String($0), isCode: true), .lineBreak] }
        case .quote(let parts): Self.lines(parts)
        case .list(_, let items): Self.lines(items.flatMap(\.parts))
        case .table(let rows, _): rows.flatMap { $0.flatMap { $0 + [Run(text: " ")] } + [.lineBreak] }
        case .rule: []
        }
    }

    /// Each on a line of its own, without empty ones.
    static func lines(_ parts: [Part]) -> [Run] { Run.tidy(parts.flatMap { part in let runs = Run.tidy(part.runs); return runs.isEmpty ? [] : runs + [.lineBreak] }) }
}

// MARK: - From HTML

struct HTMLReader {
    struct Context {
        var format = Run.Format()
        var isCode = false
        /// Newlines in the source count.
        var keepsLines = false
    }

    private(set) var parts: [Part] = []
    private(set) var isTooLarge = false
    private var runs: [Run] = []
    /// A checkbox came before any text.
    private var isTicked: Bool?

    /// Ends the paragraph. Two line breaks in a row do so as well.
    mutating func flush() {
        for paragraph in Run.tidy(runs).paragraphs { parts.append(.paragraph(paragraph)) }
        runs = []
    }

    /// The parts of an element on their own.
    private mutating func read(_ nodes: [HTMLNode], _ context: Context) -> HTMLReader {
        var reader = HTMLReader()
        for node in nodes { reader.add(node, context) }
        reader.flush()
        if reader.isTooLarge { isTooLarge = true }
        return reader
    }

    mutating func add(_ node: HTMLNode, _ outer: Context) {
        if node.name.isEmpty {
            guard outer.keepsLines, !outer.isCode else { runs.append(Run(text: node.text, isCode: outer.isCode, format: outer.format)); return }
            for (i, line) in node.text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if i > 0 { runs.append(.lineBreak) }
                runs.append(Run(text: String(line), format: outer.format))
            }
            return
        }
        guard !node.isSkipped else { return }
        let css = node.css, context = Self.context(of: node, in: outer)
        func addAll(_ reader: inout HTMLReader) { for child in node.children { reader.add(child, context) } }

        switch node.name {
        case "br": runs.append(.lineBreak)
        case "img": addImage(node, context)
        case "input": if node.attributes["type"] == "checkbox" { tick(node.attributes["checked"] != nil) }
        case "annotation", "rp": break // the source of a formula, and the brackets around pronunciations
        case "h1", "h2", "h3", "h4", "h5", "h6":
            flush()
            let text = read(node.children.filter { !Self.isAnchor($0) }, context).parts.flatMap { $0.runs + [Run(text: " ")] }
            let runs = Run.withoutBold(Run.tidy(text.map { $0.kind == .lineBreak ? Run(text: " ") : $0 }))
            if !runs.isEmpty { parts.append(.heading(Int(node.name.dropFirst())!, runs)) }
        case "blockquote":
            flush()
            let inner = read(node.children, context).parts
            if !inner.isEmpty { parts.append(.quote(inner)) }
        case "ul", "ol", "menu", "dir":
            flush()
            // Slack puts nested lists next to each other.
            Self.nest(list(node, context), level: min(node.attributes["data-indent"].flatMap(Int.init) ?? 0, 20), to: &parts) // or a page could nest them without end
        case "li":
            flush()
            Self.nest(.list(start: nil, [item(node, context)]), level: 0, to: &parts)
        case "pre":
            flush()
            let code = Self.source(node).trimmingCharacters(in: .newlines)
            if !code.isEmpty { parts.append(.code(code, language: Self.language(node))) }
        case "hr":
            flush()
            parts.append(.rule)
        case "table":
            flush()
            addTable(node, context)
        default:
            // Word writes list items as paragraphs, with the marker as text.
            if let place = css["mso-list"], let level = place.firstMatch(of: /level([0-9])/).flatMap({ Int($0.1) }) {
                flush()
                let marker = Self.wordMarker(node) ?? ""
                let start = marker.contains(/^\(?[0-9a-z]+[.)]/.ignoresCase()) ? Int(marker.filter(\.isNumber)) ?? 1 : nil
                let inner = read(node.children, context)
                if !inner.parts.isEmpty { Self.nest(.list(start: start, [.init(isTicked: inner.isTicked, parts: inner.parts)]), level: level - 1, to: &parts, joins: true) }
            } else if css["mso-list"] == "ignore" {
                return
            } else if HTMLNode.blocks.contains(node.name) || css["display"] == "block" {
                flush()
                addAll(&self)
                flush()
            } else {
                addAll(&self)
            }
        }
    }

    // MARK: Text

    private static func context(of node: HTMLNode, in outer: Context) -> Context {
        var c = outer
        switch node.name {
        case "b", "strong": c.format.bold = true
        case "i", "em", "cite", "dfn", "var": c.format.italic = true
        case "s", "strike", "del": c.format.strike = true
        case "code", "tt", "samp": c.isCode = true
        case "a": c.format.link = node.attributes["href"].flatMap { address($0) }
        default: break
        }
        guard !node.css.isEmpty else { return c }
        // Google Docs has <b style="font-weight:normal"> around everything.
        if let weight = node.css["font-weight"], !c.isCode {
            if let number = Double(weight) { c.format.bold = number >= 600 } else if weight == "bold" { c.format.bold = true } else if weight == "normal" { c.format.bold = false } else if weight == "inherit" { c.format.bold = outer.format.bold }
        }
        if let style = node.css["font-style"], !c.isCode {
            if style.hasPrefix("italic") { c.format.italic = true } else if style == "normal" { c.format.italic = false } else if style == "inherit" { c.format.italic = outer.format.italic }
        }
        if ["text-decoration", "text-decoration-line"].contains(where: { node.css[$0]?.contains("line-through") == true }) { c.format.strike = true }
        if let keeps = keepsLines(node) { c.keepsLines = keeps }
        return c
    }

    private static func keepsLines(_ node: HTMLNode) -> Bool? {
        if let collapse = node.css["white-space-collapse"] { return collapse.hasPrefix("preserve") || collapse == "break-spaces" }
        return node.css["white-space"].map { $0.hasPrefix("pre") || $0.hasPrefix("break-spaces") }
    }

    private mutating func addImage(_ node: HTMLNode, _ context: Context) {
        let alt = node.attributes["alt"] ?? ""
        if node.attributes["data-stringify-emoji"] != nil || node.attributes["class"]?.contains("emoji") == true || (alt.count == 1 && alt.unicodeScalars.first!.value > 0x2000) {
            runs.append(Run(text: alt, format: context.format))
        } else if let source = node.attributes["src"].flatMap({ Self.address($0, schemes: ["https://", "http://"]) }), node.attributes["width"] != "1" {
            runs.append(Run(text: alt.split(whereSeparator: \.isWhitespace).joined(separator: " "), kind: .image(source), format: context.format))
        }
    }

    /// Written so that nothing in it can end the link early. Nil for anything that is not an ordinary address, such as
    /// `javascript:`, and for one relative to a page that is no longer there.
    static func address(_ text: String, schemes: [String] = ["https://", "http://", "mailto:", "tel:"]) -> String? {
        // Browsers ignore these characters, and with them a scheme could hide.
        let text = String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.value >= 32 })).trimmingCharacters(in: .whitespaces)
        let start = text.prefix(8).lowercased()
        guard let scheme = schemes.first(where: start.hasPrefix), text.count > scheme.count else { return nil }
        var depth = 0, isBalanced = true
        for c in text.utf8 where c == 40 || c == 41 {
            depth += c == 40 ? 1 : -1
            if depth < 0 { isBalanced = false }
        }
        var escapes: [Character: String] = [" ": "%20", "\u{A0}": "%C2%A0", "<": "%3C", ">": "%3E", "|": "%7C", "\\": "%5C", "\"": "%22", "`": "%60"]
        if !isBalanced || depth != 0 { escapes.merge(["(": "%28", ")": "%29"]) { $1 } }
        return text.map { escapes[$0] ?? String($0) }.joined()
    }

    /// The link to itself that many sites put into a heading.
    private static func isAnchor(_ node: HTMLNode) -> Bool {
        node.name == "a" && ["#", "¶", "§", "🔗"].contains(plain(node).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func plain(_ node: HTMLNode) -> String { node.name.isEmpty ? node.text : node.children.map(plain).joined() }

    // MARK: Lists

    private mutating func tick(_ isTicked: Bool) {
        if self.isTicked == nil, parts.isEmpty, Run.tidy(runs).isEmpty { self.isTicked = isTicked }
    }

    private mutating func item(_ node: HTMLNode, _ context: Context) -> Part.Item {
        let inner = read(node.children, context)
        // Google Docs has no <input>.
        let isTicked = node.attributes["role"] == "checkbox" ? node.attributes["aria-checked"] == "true" : inner.isTicked
        return .init(isTicked: isTicked, parts: inner.parts)
    }

    private mutating func list(_ node: HTMLNode, _ context: Context) -> Part {
        var items: [Part.Item] = []
        func add(_ parts: [Part]) {
            if parts.isEmpty { return }
            // Google Docs and Word nest lists right inside lists.
            if items.isEmpty { items.append(.init(parts: parts)) } else { items[items.count - 1].parts += parts }
        }
        for child in node.children where !child.isSkipped && !child.isBlank {
            if child.name == "li" { items.append(item(child, Self.context(of: child, in: context))) } else { add(read([child], context).parts) }
        }
        return .list(start: node.name == "ol" ? node.attributes["start"].flatMap(Int.init) ?? 1 : nil, items)
    }

    /// Adds the list to the last item of the one above, `level` lists deep.
    private static func nest(_ list: Part, level: Int, to parts: inout [Part], joins: Bool = false) {
        guard case .list(let start, var new) = list else { return }
        new.removeAll { $0.parts.isEmpty } // a lone "-" below text would make it a heading
        if new.isEmpty { return }
        let list = Part.list(start: start, new)
        guard case .list(let lastStart, var items)? = parts.last, level > 0 || (joins && (start == nil) == (lastStart == nil)) else { parts.append(list); return }
        parts.removeLast() // so that nothing is copied
        if level > 0 { nest(list, level: level - 1, to: &items[items.count - 1].parts, joins: joins) } else { items += new }
        parts.append(.list(start: lastStart, items))
    }

    private static func wordMarker(_ node: HTMLNode) -> String? {
        if node.css["mso-list"] == "ignore" { return plain(node).trimmingCharacters(in: .whitespacesAndNewlines) }
        return node.children.lazy.compactMap(wordMarker).first
    }

    // MARK: Code

    private static func source(_ node: HTMLNode) -> String {
        if node.name.isEmpty { return node.text.replacing("\r\n", with: "\n").replacing("\u{A0}", with: " ") }
        if node.isSkipped { return "" }
        if node.name == "br" { return "\n" }
        var text = ""
        for child in node.children {
            let isLine = HTMLNode.blocks.contains(child.name)
            if isLine, !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
            text += source(child)
            if isLine, !text.hasSuffix("\n") { text += "\n" }
        }
        return text
    }

    private static func language(_ node: HTMLNode) -> String {
        let names = ([node] + node.children).compactMap { $0.attributes["class"] }.joined(separator: " ")
        return names.firstMatch(of: /(?:^|\s)(?:lang(?:uage)?-|highlight-source-)([A-Za-z0-9+#_\-]+)/).map { String($0.1) } ?? ""
    }

    /// Whether this is code from an editor or a single code block. The colours are lost anyway, and the text is right as it is.
    static func isCode(_ root: HTMLNode) -> Bool {
        var hasText = false
        func isCode(_ node: HTMLNode, _ outer: Bool) -> Bool {
            if node.name.isEmpty {
                if node.isBlank { return true }
                hasText = true
                return outer
            }
            if node.isSkipped { return true }
            if node.name == "img" { return outer }
            var inner = outer || node.name == "pre"
            if !inner, keepsLines(node) == true {
                let wraps = node.css["white-space"].map { $0 != "pre" } ?? (node.css["text-wrap-mode"] ?? node.css["text-wrap"] != "nowrap")
                inner = !wraps || node.css["font-family"]?.contains(/mono|menlo|monaco|consolas|courier/) == true
            }
            return node.children.allSatisfy { isCode($0, inner) }
        }
        return isCode(root, false) && hasText
    }

    // MARK: Tables

    /// The table that is all there is.
    static func onlyTable(in node: HTMLNode) -> HTMLNode? {
        let children = node.children.filter { !$0.isSkipped && !$0.isBlank }
        guard children.count == 1 else { return nil }
        return children[0].name == "table" ? children[0] : onlyTable(in: children[0])
    }

    private mutating func addTable(_ table: HTMLNode, _ context: Context) {
        func rows(in node: HTMLNode) -> [HTMLNode] { node.children.flatMap { $0.isSkipped ? [] : $0.name == "tr" ? [$0] : ["thead", "tbody", "tfoot"].contains($0.name) ? rows(in: $0) : [] } }
        let lines = rows(in: table).map { $0.children.filter { ($0.name == "td" || $0.name == "th") && !$0.isSkipped } }
        for caption in table.children where caption.name == "caption" { parts += read([caption], context).parts }

        // Old pages and mail use tables to put things next to each other.
        let isData = lines.count > 1 && lines.contains { $0.count > 1 } && !table.contains(["table", "h1", "h2", "h3", "h4", "h5", "h6"])
        guard isData else {
            for cell in lines.joined() { parts += read(cell.children, Self.context(of: cell, in: context)).parts }
            return
        }

        var cells: [[[Run]]] = [], alignments: [[Table.Alignment?]] = [], below: [Int: Int] = [:], total = 0
        for (i, line) in lines.enumerated() {
            var row: [[Run]] = [], sides: [Table.Alignment?] = []
            func skipTaken() {
                while let left = below[row.count], left > 0 { below[row.count] = left - 1; row.append([]); sides.append(nil) }
            }
            for cell in line {
                skipTaken()
                func span(_ name: String) -> Int { min(max(cell.attributes[name].flatMap(Int.init) ?? 1, 1), 1_000) }
                let runs = Part.lines(read(cell.children, Self.context(of: cell, in: context)).parts)
                for j in 0..<span("colspan") {
                    if span("rowspan") > 1 { below[row.count] = span("rowspan") - 1 }
                    row.append(j > 0 ? [] : i == 0 ? Run.withoutBold(runs) : runs)
                    sides.append(j > 0 || runs.isEmpty ? nil : Self.alignment(cell))
                }
                guard row.count <= 200_000 else { isTooLarge = true; return }
            }
            skipTaken()
            total += row.count
            guard total <= 200_000 else { isTooLarge = true; return }
            cells.append(row)
            alignments.append(sides)
        }
        let count = cells.map(\.count).max()!
        guard count * cells.count <= 200_000 else { isTooLarge = true; return }
        for i in cells.indices { cells[i] += Array(repeating: [], count: count - cells[i].count) }
        parts.append(.table(cells, (0..<count).map { column in
            // The head is often centered when the rest is not.
            let sides = Set(alignments.dropFirst().compactMap { column < $0.count ? $0[column] : nil })
            return sides.count == 1 ? sides.first! : .none
        }))
    }

    private static func alignment(_ cell: HTMLNode) -> Table.Alignment {
        switch cell.css["text-align"] ?? cell.attributes["align"]?.lowercased() { case "right", "end": .right; case "center": .center; default: .none }
    }
}

private extension Array where Element == Run {
    /// Split where there are two or more line breaks. A single one stays.
    var paragraphs: [[Run]] {
        var pieces: [[Run]] = [[]], breaks = 0
        for run in self {
            if run.kind == .lineBreak { breaks += 1; if breaks == 1 { pieces[pieces.count - 1].append(run) }; continue }
            if breaks > 1 { pieces[pieces.count - 1].removeLast(); pieces.append([]) }
            breaks = 0
            pieces[pieces.count - 1].append(run)
        }
        return pieces.filter { !$0.isEmpty }
    }
}
