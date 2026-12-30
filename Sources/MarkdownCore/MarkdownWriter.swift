import Foundation

/// Writes parts of a document as Markdown.
///
/// Instead of knowing when a character needs a backslash, it asks the parser: text is written as it is, and only if
/// that would read differently are characters escaped, one kind at a time.
final class MarkdownWriter {
    /// Roughly the bytes that may still be read back. It keeps a paste from taking more than about a second.
    private var budget = 10_000_000
    var isTooLarge: Bool { budget < 0 }

    // MARK: Blocks

    func lines(_ parts: [Part], isNested: Bool = false) -> [String] {
        var lines: [String] = [], isOther = false
        for (i, part) in parts.enumerated() {
            // Two lists in a row would be one, unless their markers differ.
            if case .list(let start, _) = part, i > 0, case .list(let last, _) = parts[i - 1], (start == nil) == (last == nil) { isOther.toggle() } else { isOther = false }
            if i > 0 { lines.append("") }
            switch part {
            case .paragraph(let runs): lines += text(runs, in: .paragraph).components(separatedBy: "\n")
            case .heading(let level, let runs): lines.append(String(repeating: "#", count: level) + " " + text(runs, in: .heading(level)))
            case .code(let source, let language):
                let fence = String(repeating: "`", count: max(3, Self.longestRun(of: "`", in: source) + 1))
                lines += [fence + language] + source.components(separatedBy: "\n") + [fence]
            case .quote(let inner): lines += self.lines(inner, isNested: true).map { $0.isEmpty ? ">" : "> " + $0 }
            case .list(let start, let items): lines += list(items, start: start, isOther: isOther)
            case .table(let rows, let alignments): lines += table(rows, alignments)
            // "- ---" and "* ***" would be a single line across, and one of dashes at the top of a file starts frontmatter.
            case .rule: lines.append(isNested ? "___" : i == 0 ? "***" : "---")
            }
        }
        return lines
    }

    private func list(_ items: [Part.Item], start: Int?, isOther: Bool) -> [String] {
        /// A list right below its item's text, without an empty line.
        func isTight(_ parts: [Part]) -> Bool {
            parts.count < 2 || (parts.count == 2 && parts[0].edge == .text && { if case .list(let start, _) = parts[1] { start ?? 1 == 1 } else { false } }())
        }
        let isTight = items.allSatisfy { isTight($0.parts) }
        var lines: [String] = []
        for (i, item) in items.enumerated() {
            if i > 0, !isTight { lines.append("") }
            let marker = start.map { "\(min(max($0, 0), 999_000_000) + i)\(isOther ? ")" : ".")" } ?? (isOther ? "*" : "-")
            let box = item.isTicked.map { $0 ? "[x] " : "[ ] " } ?? "", indent = String(repeating: " ", count: marker.count + 1)
            let text = isTight ? item.parts.flatMap { self.lines([$0], isNested: true) } : self.lines(item.parts, isNested: true)
            lines.append(text.isEmpty && box.isEmpty ? marker : marker + " " + box + (text.first ?? ""))
            lines += text.dropFirst().map { $0.isEmpty ? "" : indent + $0 }
        }
        return lines
    }

    func cell(_ runs: [Run]) -> String { text(runs, in: .cell) }

    private func table(_ rows: [[[Run]]], _ alignments: [Table.Alignment]) -> [String] {
        let table = Table(top: 0, rows: rows.map { .init(cells: $0.map { Array(cell($0).utf16) }) }, alignments: alignments)
        let widths = table.widths()
        var lines = table.rows.map { String(decoding: table.written($0.cells, widths).text, as: UTF16.self) }
        lines.insert(String(decoding: table.rule(widths), as: UTF16.self), at: 1)
        return lines
    }

    private static func longestRun(of c: Character, in text: String) -> Int {
        var longest = 0, count = 0
        for other in text { count = other == c ? count + 1 : 0; longest = max(longest, count) }
        return longest
    }

    // MARK: Text

    private enum Place { case paragraph, heading(Int), cell }

    /// Kinds of characters that can be escaped on their own.
    private enum Special: CaseIterable {
        case backslash, backtick, star, underscore, bracket, angle, tilde, dollar, ampersand, bang, hash, lineStart

        init?(_ c: Character) {
            switch c {
            case "\\": self = .backslash
            case "`": self = .backtick
            case "*": self = .star
            case "_": self = .underscore
            case "[", "]": self = .bracket
            case "<": self = .angle
            case "~": self = .tilde
            case "$": self = .dollar
            case "&": self = .ampersand
            case "!": self = .bang
            case "#": self = .hash
            default: return nil
            }
        }
    }

    private func text(_ runs: [Run], in place: Place) -> String {
        guard !isTooLarge else { return "" }
        // GFM shows <script> as text, but not everything that reads Markdown does.
        let hasTag = runs.contains { !$0.isCode && $0.text.utf8.contains(60) && $0.text.contains(/<[A-Za-z\/!?]/) }
        func reads(_ text: String, as runs: [Run], in place: Place, _ escaped: Set<Special> = []) -> Bool {
            (!hasTag || escaped.contains(.angle)) && self.reads(text, as: runs, in: place)
        }
        let plain = Self.write(runs, [], in: place)
        if !Self.needsCheck(runs, plain, place) || reads(plain, as: runs, in: place) { return plain }
        // GFM takes no mark between a word and punctuation: **so:**this
        let moved = Self.withPunctuationOutside(runs), versions = moved == runs ? [runs] : [runs, moved]
        if moved != runs, case let text = Self.write(moved, [], in: place), reads(text, as: moved, in: place) { return text }
        for asHTML in [false, true] {
            for runs in versions {
                var escaped = Set(Special.allCases), best = Self.write(runs, escaped, in: place, asHTML: asHTML)
                guard reads(best, as: runs, in: place, escaped) else { continue }
                for special in Special.allCases {
                    let fewer = escaped.subtracting([special]), text = Self.write(runs, fewer, in: place, asHTML: asHTML)
                    if text == best || reads(text, as: runs, in: place, fewer) { (escaped, best) = (fewer, text) }
                }
                return best
            }
        }
        return Self.write(runs, Set(Special.allCases), in: place)
    }

    /// Most text has nothing in it that could be a mark.
    private static func needsCheck(_ runs: [Run], _ text: String, _ place: Place) -> Bool {
        guard runs.allSatisfy(\.isPlain) else { return true }
        var counts = [Int](repeating: 0, count: 128), isStart = if case .cell = place { false } else { true }
        for c in text.utf8 {
            if isStart, c < 128, (c | 32) < 97 || (c | 32) > 122 { return true }
            isStart = c == 10
            if c < 128 { counts[Int(c)] += 1 }
        }
        return "\\<&[#".utf8.contains { counts[Int($0)] > 0 } || "*_`$~".utf8.contains { counts[Int($0)] > 1 }
    }

    /// Whether the parser finds the same text and formatting in it.
    private func reads(_ text: String, as runs: [Run], in place: Place) -> Bool {
        var source = switch place {
        case .paragraph: text
        case .heading(let level): String(repeating: "#", count: level) + " " + text
        case .cell: "| a |\n| --- |\n| \(text) |"
        }
        budget -= source.utf8.count + 200 + runs.count * 100
        guard !isTooLarge else { return false }
        var dialect = GFMDialect()
        dialect.showsEmoji = false // no escaping would keep a name from becoming one, so do not try
        let html = source.withUTF8(dialect.render).blocks.map(\.html).joined()
        guard let root = HTMLNode.parse(html) else { return false }
        var reader = HTMLReader()
        func cell(_ node: HTMLNode) -> HTMLNode? { node.name == "td" ? node : node.children.lazy.compactMap(cell).first }
        if case .cell = place {
            guard let cell = cell(root) else { return false }
            for child in cell.children { reader.add(child, .init()) }
        } else {
            reader.add(root, .init())
        }
        reader.flush()
        guard reader.parts.count == 1 else { return false }
        switch (reader.parts[0], place) {
        case (.paragraph(let found), .paragraph), (.paragraph(let found), .cell): return Run.comparable(found) == Run.comparable(runs)
        case (.heading(let level, let found), .heading(let wanted)): return level == wanted && Run.comparable(found) == Run.comparable(runs)
        default: return false
        }
    }

    private enum Mark: CaseIterable {
        case link, bold, italic, strike

        func isOn(_ format: Run.Format) -> Bool {
            switch self { case .link: format.link != nil; case .bold: format.bold; case .italic: format.italic; case .strike: format.strike }
        }
        func isSame(_ a: Run.Format, _ b: Run.Format) -> Bool { isOn(a) && isOn(b) && (self != .link || a.link == b.link) }
        var tag: String { switch self { case .link: "a"; case .bold: "strong"; case .italic: "em"; case .strike: "del" } }
        var sign: String { switch self { case .link: ""; case .bold: "**"; case .italic: "*"; case .strike: "~~" } }
    }

    private static func write(_ runs: [Run], _ escaped: Set<Special>, in place: Place, asHTML: Bool = false) -> String {
        var text = "", open: [(mark: Mark, format: Run.Format)] = []
        func close() {
            let (mark, format) = open.removeLast()
            text += mark == .link ? "](\(format.link!))" : asHTML ? "</\(mark.tag)>" : mark.sign
        }
        for (i, run) in runs.enumerated() {
            while let first = open.firstIndex(where: { !$0.mark.isSame($0.format, run.format) }) { while open.count > first { close() } }
            // What lasts longest goes outside.
            let new = Mark.allCases.filter { mark in mark.isOn(run.format) && !open.contains { $0.mark == mark } }
                .map { mark in (mark: mark, length: runs[i...].prefix { mark.isSame($0.format, run.format) }.count) }.sorted { $0.length > $1.length }
            for (mark, _) in new {
                text += mark == .link ? "[" : asHTML ? "<\(mark.tag)>" : mark.sign
                open.append((mark, run.format))
            }
            let isStart = text.isEmpty || text.hasSuffix("\n")
            switch run.kind {
            case .lineBreak:
                switch place { case .paragraph: text += "\\\n"; case .heading: text += " "; case .cell: text += "<br>" }
            case .image(let address): text += "![\(escape(run.text, escaped))](\(address))"
            case .text where run.isCode: text += code(run.text)
            case .text where run.isAddress: text += run.text.contains(/[*~$\[\]\\()'`!]|(?:^|\W)_|_(?:$|\W)|[.:?,;&]$/) && !run.text.contains("<") && run.text.contains("://") ? "<\(run.text)>" : run.text
            case .text: text += escape(run.text, escaped, atStart: isStart)
            }
        }
        while !open.isEmpty { close() }
        if case .cell = place { return text.replacing("|", with: "\\|") }
        return text
    }

    private static func code(_ text: String) -> String {
        let marks = String(repeating: "`", count: longestRun(of: "`", in: text) + 1), space = text.hasPrefix("`") || text.hasSuffix("`") ? " " : ""
        return marks + space + text + space + marks
    }

    private static func escape(_ text: String, _ escaped: Set<Special>, atStart: Bool = false) -> String {
        guard !escaped.isEmpty else { return text }
        var result = ""
        var numberEnd: String.Index?
        if atStart, escaped.contains(.lineStart), let first = text.first {
            if ">-+=|:".contains(first) { result = "\\" }
            let digits = text.prefix { ("0"..."9").contains($0) }
            if !digits.isEmpty, digits.endIndex < text.endIndex, ".)".contains(text[digits.endIndex]) { numberEnd = digits.endIndex }
        }
        for i in text.indices {
            if i == numberEnd || Special(text[i]).map(escaped.contains) == true { result += "\\" }
            result.append(text[i])
        }
        return result
    }

    private static func withPunctuationOutside(_ runs: [Run]) -> [Run] {
        func isPunctuation(_ c: Character) -> Bool { c.isPunctuation || c.isSymbol }
        func isWord(_ c: Character?) -> Bool { c.map { !isPunctuation($0) && !$0.isWhitespace } ?? false }
        var moved: [Run] = []
        for (i, run) in runs.enumerated() {
            var run = run, tail: Run?
            guard run.kind == .text, !run.isCode, !run.isAddress else { moved.append(run); continue }
            /// The format of what moves to a neighbour. Nil when nothing should.
            func format(beside other: Run?) -> Run.Format? {
                guard let other, other.kind == .text, other.format.link == run.format.link, other.format != run.format else { return nil }
                let common = run.format.common(with: other.format)
                return common != run.format ? common : nil
            }
            if let next = i + 1 < runs.count ? runs[i + 1] : nil, let format = format(beside: next), isWord(next.text.first) {
                let end = String(run.text.reversed().prefix(while: isPunctuation).reversed())
                if !end.isEmpty, end.count < run.text.count { tail = Run(text: end, format: format); run.text.removeLast(end.count) }
            }
            if i > 0, let format = format(beside: runs[i - 1]), isWord(runs[i - 1].text.last) {
                let start = String(run.text.prefix(while: isPunctuation))
                if !start.isEmpty, start.count < run.text.count { moved.append(Run(text: start, format: format)); run.text.removeFirst(start.count) }
            }
            moved.append(run)
            if let tail { moved.append(tail) }
        }
        return Run.tidy(moved)
    }
}
