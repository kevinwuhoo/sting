import AppKit
import ImageIO
import MarkdownCore
import UniformTypeIdentifiers

/// The HTML that `RichText` made, as RTF and RTFD.
///
/// AppKit can read HTML by itself, but it uses the old WebKit on the main thread for that and loads what the page asks
/// for. This goes through the few elements that `rich-text.js` writes, on any thread, and loads nothing.
struct AttributedText {
    private let text = NSMutableAttributedString()
    private var pictures: [(range: NSRange, picture: RichText.Picture, size: NSSize)] = []

    /// Nil if it is nested too deeply. The `src` of an image is its number.
    init?(html: String, pictures: [Int: RichText.Picture]) {
        guard let root = HTMLNode.parse(html) else { return nil }
        known = pictures
        add(root, Context())
        endParagraph(Context())
    }

    // MARK: Forms

    /// AppKit leaves pictures out of RTF, so they are put in afterwards, the way that office apps write them.
    /// TextEdit and others that know only Apple's way ignore them there, and have RTFD.
    var rtf: Data? {
        let mark = "picture" + UUID().uuidString.replacing("-", with: "") + "n" // which no document can know
        let marked = NSMutableAttributedString(attributedString: text)
        for (n, picture) in pictures.enumerated().reversed() {
            marked.removeAttribute(.attachment, range: picture.range)
            marked.replaceCharacters(in: picture.range, with: "\(mark)\(n)e")
        }
        guard let data = marked.rtf(from: NSRange(location: 0, length: marked.length)) else { return nil }
        guard !pictures.isEmpty else { return data }
        var out = Data()
        for (i, piece) in String(decoding: data, as: UTF8.self).components(separatedBy: mark).enumerated() {
            guard i > 0, let end = piece.firstIndex(of: "e"), let n = Int(piece[..<end]), pictures.indices.contains(n) else { out.append(contentsOf: piece.utf8); continue }
            out.append(Self.rtf(pictures[n].picture, pictures[n].size))
            out.append(contentsOf: piece[piece.index(after: end)...].utf8)
        }
        return out
    }

    var rtfd: Data? { pictures.isEmpty ? nil : text.rtfd(from: NSRange(location: 0, length: text.length)) }

    private static func rtf(_ picture: RichText.Picture, _ size: NSSize) -> Data {
        var data = picture.data
        if picture.type == .gif { // which RTF does not know
            guard let source = CGImageSourceCreateWithData(data as CFData, nil), let png = RichText.png(from: source, longest: max(picture.size.width, picture.size.height)) else { return Data() }
            data = png
        }
        let digits = Array("0123456789abcdef".utf8)
        // In twentieths of a point, and the original in pixels.
        var out = Data("{\\pict\\\(picture.type == .jpeg ? "jpegblip" : "pngblip")\\picw\(Int(picture.size.width))\\pich\(Int(picture.size.height))\\picwgoal\(Int(size.width * 20))\\pichgoal\(Int(size.height * 20)) ".utf8)
        out.reserveCapacity(out.count + data.count * 2 + 1)
        for byte in data { out.append(digits[Int(byte >> 4)]); out.append(digits[Int(byte & 15)]) }
        out.append(UInt8(ascii: "}"))
        return out
    }

    // MARK: Reading

    private struct Context {
        var traits: NSFontTraitMask = [], size = 12.0
        var isCode = false, isUnderlined = false, isStruck = false, isQuiet = false
        var baseline = 0
        var link: URL?
        /// Newlines count, and spaces are kept.
        var keepsLines = false
        var alignment = NSTextAlignment.natural
        var cells: [NSTextTableBlock] = []
        var lists: [NSTextList] = []
        var quotes = 0
        var spacing = 8.0
        var heading = 0

        mutating func align(as node: HTMLNode) {
            switch node.attributes["style"]?.firstMatch(of: /text-align: (\w+)/)?.1 {
            case "left": alignment = .left
            case "center": alignment = .center
            case "right": alignment = .right
            default: break
            }
        }
    }

    private let known: [Int: RichText.Picture]
    private var paragraph = NSMutableAttributedString()
    private var pending: [(range: NSRange, picture: RichText.Picture, size: NSSize)] = []
    /// The bullet or number that goes before the next paragraph.
    private var marker: String?
    /// After a list or table, which leave none below them.
    private var needsSpace = false
    private var fonts: [String: NSFont] = [:]
    /// As wide as a page has room for.
    private static let maxWidth = 460.0

    private mutating func add(_ node: HTMLNode, _ outer: Context) {
        if node.name.isEmpty { return add(node.text, outer) }
        var c = outer
        c.align(as: node)
        func addAll(_ text: inout AttributedText) { for child in node.children { text.add(child, c) } }

        switch node.name {
        case "b": c.traits.insert(.boldFontMask)
        case "i": c.traits.insert(.italicFontMask)
        case "u": c.isUnderlined = true
        case "s": c.isStruck = true
        case "code": c.isCode = true
        case "sub": c.baseline = -1
        case "sup": c.baseline = 1
        case "a": c.link = node.attributes["href"].flatMap { URL(string: $0) }
        case "br": return endParagraph(c, spacing: 0, keepsEmpty: true)
        case "img": return addPicture(node, c)
        case "hr":
            endParagraph(outer)
            c.alignment = .center
            add("———", c)
            return endParagraph(c)
        case "ul", "ol":
            endParagraph(outer)
            let list = NSTextList(markerFormat: node.name == "ol" ? .init("{decimal}.") : .disc, options: 0)
            var number = node.attributes["start"].flatMap { Int($0) } ?? 1
            list.startingItemNumber = number
            c.lists.append(list)
            for child in node.children where !child.name.isEmpty {
                marker = node.name == "ol" ? "\(number)." : "•"
                number += 1
                add(child, c)
                endParagraph(c, keepsEmpty: marker != nil)
            }
            marker = nil
            needsSpace = outer.lists.isEmpty
            return
        case "li": c.spacing = node.children.contains { $0.name == "p" } ? 8 : 2
        case "table":
            endParagraph(outer)
            return addTable(node, c)
        default: break
        }

        guard ["blockquote", "caption", "dd", "div", "dl", "dt", "h1", "h2", "h3", "h4", "h5", "h6", "p", "pre", "li"].contains(node.name) else { return addAll(&self) }
        if node.name != "li" { endParagraph(outer) }
        switch node.name {
        case "blockquote": (c.quotes, c.isQuiet) = (c.quotes + 1, true)
        case "dd": c.quotes += 1
        case "dt": c.traits.insert(.boldFontMask)
        case "pre": (c.keepsLines, c.isCode, c.spacing) = (true, true, 0)
        case let name where name.count == 2 && name.hasPrefix("h"):
            c.heading = Int(name.dropFirst())!
            c.size = [24, 18, 15, 13, 12, 11][c.heading - 1]
            c.traits.insert(.boldFontMask)
        default: break
        }
        addAll(&self)
        endParagraph(c)
        if node.name == "pre" { endPre() }
    }

    private mutating func add(_ string: String, _ c: Context) {
        if c.keepsLines {
            for (i, line) in string.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if i > 0 { endParagraph(c, keepsEmpty: true) }
                append(String(line), c)
            }
            return
        }
        // As browsers do it: any number of blanks is one space, and there are none at the start.
        let isBlank = { (s: Unicode.Scalar) in s == " " || s == "\n" || s == "\t" || s == "\r" }
        let scalars = string.unicodeScalars
        var words = scalars.split(whereSeparator: isBlank).map { String($0) }.joined(separator: " ")
        let last = paragraph.string.unicodeScalars.last
        if let first = scalars.first, isBlank(first), let last, last != " " { words = " " + words }
        if let end = scalars.last, isBlank(end), !words.isEmpty, words != " " { words += " " }
        append(words, c)
    }

    private mutating func append(_ string: String, _ c: Context) {
        guard !string.isEmpty else { return }
        paragraph.append(NSAttributedString(string: string, attributes: attributes(c)))
    }

    private mutating func font(_ c: Context) -> NSFont {
        let size = c.baseline == 0 ? c.size : c.size * 0.75, key = "\(c.isCode) \(c.traits.rawValue) \(size)"
        if let font = fonts[key] { return font }
        // By names that exist everywhere, unlike that of the system's font.
        let isBold = c.traits.contains(.boldFontMask), isItalic = c.traits.contains(.italicFontMask)
        let style = (isBold ? "Bold" : "") + (isItalic ? (c.isCode ? "Italic" : "Oblique") : "")
        let name = c.isCode ? "Menlo-" + (style.isEmpty ? "Regular" : style) : "Helvetica" + (style.isEmpty ? "" : "-" + style)
        let font = NSFont(name: name, size: c.isCode ? size - 1 : size) ?? .userFont(ofSize: size)!
        fonts[key] = font
        return font
    }

    private mutating func attributes(_ c: Context) -> [NSAttributedString.Key: Any] {
        var a: [NSAttributedString.Key: Any] = [.font: font(c)]
        if c.isUnderlined { a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if c.isStruck { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if c.baseline != 0 { a[.baselineOffset] = Double(c.baseline) * c.size / 3 }
        if c.isQuiet { a[.foregroundColor] = Self.quiet }
        if let link = c.link { a[.link] = link }
        return a
    }
    private static let quiet = NSColor(srgbRed: 0.35, green: 0.39, blue: 0.43, alpha: 1)

    // MARK: Paragraphs

    /// Nothing happens without text, unless the empty line counts.
    private mutating func endParagraph(_ c: Context, spacing: Double? = nil, keepsEmpty: Bool = false) {
        if !c.keepsLines, paragraph.length > 1, paragraph.string.hasSuffix(" ") { paragraph.deleteCharacters(in: NSRange(location: paragraph.length - 1, length: 1)) }
        let isEmpty = paragraph.length == 0 || !c.keepsLines && paragraph.string == " "
        guard !isEmpty || keepsEmpty else { return paragraph = NSMutableAttributedString() }

        let style = NSMutableParagraphStyle(), indent = Double(c.lists.count) * 36 + Double(c.quotes) * 18
        style.alignment = c.alignment
        style.textBlocks = c.cells
        style.paragraphSpacing = spacing ?? c.spacing
        style.paragraphSpacingBefore = c.heading > 0 || needsSpace ? 8 : 0
        needsSpace = false
        style.headerLevel = c.heading
        style.headIndent = indent
        style.firstLineHeadIndent = indent
        var shift = text.length
        if let marker {
            // AppKit knows a list by its text and its tabs.
            style.textLists = c.lists
            style.firstLineHeadIndent = max(indent - 36, 0)
            style.tabStops = [NSTextTab(textAlignment: .left, location: max(indent - 25, 11)), NSTextTab(textAlignment: .left, location: indent)]
            var plain = c
            (plain.link, plain.isCode, plain.isStruck, plain.isUnderlined) = (nil, false, false, false)
            let start = NSAttributedString(string: "\t\(marker)\t", attributes: attributes(plain))
            paragraph.insert(start, at: 0)
            shift += start.length
            self.marker = nil
        }
        paragraph.append(NSAttributedString(string: "\n", attributes: [.font: font(c)]))
        paragraph.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: paragraph.length))
        text.append(paragraph)
        pictures += pending.map { (NSRange(location: $0.range.location + shift, length: 1), $0.picture, $0.size) }
        pending = []
        paragraph = NSMutableAttributedString()
    }

    /// Room below a code block, whose lines are paragraphs without any.
    private mutating func endPre() {
        guard text.length > 0 else { return }
        let last = (text.string as NSString).paragraphRange(for: NSRange(location: text.length - 1, length: 0))
        guard let style = (text.attribute(.paragraphStyle, at: last.location, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
        style.paragraphSpacing = 8
        text.addAttribute(.paragraphStyle, value: style, range: last)
    }

    // MARK: Tables

    private mutating func addTable(_ node: HTMLNode, _ outer: Context) {
        var rows: [HTMLNode] = []
        for part in node.children {
            if part.name == "tr" { rows.append(part) } else if part.name == "caption" { add(part, outer) } else { rows += part.children.filter { $0.name == "tr" } }
        }
        // Where each cell goes. One that spans several rows leaves no room below it.
        var cells: [(node: HTMLNode, row: Int, column: Int, rows: Int, columns: Int)] = [], blocked: [Int: Int] = [:], width = 0
        for (r, row) in rows.enumerated() {
            var column = 0
            for cell in row.children where cell.name == "td" || cell.name == "th" {
                while blocked[column, default: 0] > r { column += 1 }
                let columns = min(max(cell.attributes["colspan"].flatMap { Int($0) } ?? 1, 1), 100), down = min(max(cell.attributes["rowspan"].flatMap { Int($0) } ?? 1, 1), rows.count - r)
                cells.append((cell, r, column, down, columns))
                for i in column..<column + columns { blocked[i] = r + down }
                column += columns
                width = max(width, column)
            }
        }
        guard !cells.isEmpty else { return }
        let table = NSTextTable(), listMarker = marker
        marker = nil
        table.numberOfColumns = width
        table.collapsesBorders = true
        for cell in cells {
            let block = NSTextTableBlock(table: table, startingRow: cell.row, rowSpan: cell.rows, startingColumn: cell.column, columnSpan: cell.columns)
            block.setBorderColor(Self.border)
            block.setWidth(1, type: .absoluteValueType, for: .border)
            block.setWidth(5, type: .absoluteValueType, for: .padding)
            var c = outer
            c.cells.append(block)
            (c.lists, c.quotes, c.spacing) = ([], 0, 0)
            c.align(as: cell.node)
            if cell.node.name == "th" { c.traits.insert(.boldFontMask) }
            let start = text.length
            add(cell.node, c)
            endParagraph(c, keepsEmpty: text.length == start) // each has to hold something
        }
        marker = listMarker
        needsSpace = true
    }
    private static let border = NSColor(srgbRed: 0.82, green: 0.84, blue: 0.87, alpha: 1)

    // MARK: Pictures

    private mutating func addPicture(_ node: HTMLNode, _ c: Context) {
        guard let picture = node.attributes["src"].flatMap({ Int($0) }).flatMap({ known[$0] }) else { return add(node.attributes["alt"] ?? "", c) } // on the web
        func stated(_ name: String) -> Double? { node.attributes[name].flatMap { Double($0) } } // not a percentage
        let ratio = picture.size.height / picture.size.width
        var size = picture.size
        if let width = stated("width"), width > 0 { size = NSSize(width: width, height: stated("height") ?? width * ratio) } else if let height = stated("height"), height > 0 { size = NSSize(width: height / ratio, height: height) }
        if size.width > Self.maxWidth { size = NSSize(width: Self.maxWidth, height: size.height * Self.maxWidth / size.width) }
        size = NSSize(width: max(size.width, 1), height: max(size.height, 1))

        // RTFD keeps no size, so the file has to say it, and need not be larger than a sharp screen can show.
        var data = picture.data, type = picture.type
        if size.width != picture.size.width || picture.needsSize, let source = CGImageSourceCreateWithData(data as CFData, nil),
           let png = RichText.png(from: source, longest: min(max(size.width, size.height) * 2, max(picture.size.width, picture.size.height) * (picture.needsSize ? 2 : 1)), width: size.width) { (data, type) = (png, .png) }
        let file = FileWrapper(regularFileWithContents: data)
        file.preferredFilename = "image." + (type.preferredFilenameExtension ?? "png")
        let attachment = NSMutableAttributedString(attachment: NSTextAttachment(fileWrapper: file))
        attachment.addAttributes(attributes(c), range: NSRange(location: 0, length: attachment.length))
        pending.append((NSRange(location: paragraph.length, length: 1), picture, size))
        paragraph.append(attachment)
    }
}
