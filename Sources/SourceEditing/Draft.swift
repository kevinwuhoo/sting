import Foundation
import SourceHighlighting

/// A line as UTF-16 units, the way the text view counts.
typealias Units = [UInt16]

/// Replacements to make as one undo step, in document order, and what to select afterwards.
public struct TextChange: Equatable, Sendable {
    public struct Edit: Equatable, Sendable { public var range: NSRange; public var text: String }
    public var edits: [Edit]
    public var selections: [NSRange]

    /// The same change with neighbouring edits made as one, because the time TextKit takes grows with the square of their number.
    public func joined(in text: NSString) -> TextChange {
        guard edits.count > 100 else { return self }
        var joined: [Edit] = [], parts: [String] = [], start = 0, end = 0
        func finish() { if !parts.isEmpty { joined.append(Edit(range: NSRange(location: start, length: end - start), text: parts.joined())) } }
        for edit in edits {
            if parts.isEmpty || edit.range.location - end > 1_000 {
                finish()
                (parts, start) = ([], edit.range.location)
            } else {
                parts.append(text.substring(with: NSRange(location: end, length: edit.range.location - end)))
            }
            parts.append(edit.text)
            end = edit.range.upperBound
        }
        finish()
        return TextChange(edits: joined, selections: selections)
    }
}

/// A working copy of the lines that a command touches. It knows nothing about views, so anything can use it.
///
/// Commands rewrite lines one after another and selections follow along. The result is the smallest edit per line.
public struct Draft {
    struct Point { var line: Int, offset: Int }
    struct Selection { var start: Point, end: Point, isCaret: Bool }

    let text: NSString
    let index: LineIndex
    var selections: [Selection] = []
    private var changed: [Int: Units] = [:]
    private var removed: Set<Int> = []

    public init(_ text: NSString, _ index: LineIndex, selections: [NSRange]) {
        self.text = text
        self.index = index
        func point(_ location: Int) -> Point {
            let line = index.line(at: location)
            return Point(line: line, offset: location - index.start(of: line))
        }
        self.selections = selections.map { Selection(start: point($0.location), end: point($0.upperBound), isCaret: $0.length == 0) }
    }

    /// The line without its newline.
    func units(_ line: Int) -> Units { changed[line] ?? original(line) }

    private func original(_ line: Int) -> Units {
        let start = index.start(of: line), count = index.contentEnd(of: line) - start
        return Units(unsafeUninitializedCapacity: count) {
            if count > 0 { text.getCharacters($0.baseAddress!, range: NSRange(location: start, length: count)) }
            $1 = count
        }
    }

    func head(_ line: Int, depth: Int = .max) -> LineHead { LineHead(units(line), depth: depth) }

    mutating func replace(_ line: Int, _ range: Range<Int>, with new: Units) {
        changed[line] = units(line).replacing(range, with: new)
        /// Text inserted exactly at a selection's edge stays outside it. A caret moves past it.
        func move(_ p: inout Point, pastInsertion: Bool) {
            guard p.line == line, p.offset > range.lowerBound || (range.isEmpty && pastInsertion && p.offset == range.lowerBound) else { return }
            p.offset = p.offset >= range.upperBound ? p.offset + new.count - range.count : min(p.offset, range.lowerBound + new.count)
        }
        for i in selections.indices {
            move(&selections[i].start, pastInsertion: true)
            move(&selections[i].end, pastInsertion: selections[i].isCaret)
        }
    }

    /// Puts a line back as it was read earlier. Selections stay where they are.
    mutating func restore(_ line: Int, to units: Units) { changed[line] = units }

    /// Takes a line out together with its newline. It can still be read.
    mutating func remove(_ line: Int) { removed.insert(line) }

    /// The lines a selection covers. One that ends at the start of a line does not cover that line.
    func lines(_ s: Selection) -> ClosedRange<Int> { s.start.line...max(s.start.line, s.end.offset == 0 ? s.end.line - 1 : s.end.line) }
    var selectedLines: [Int] { Set(selections.flatMap { Array(lines($0)) }).sorted() }

    /// Nil when nothing would change.
    func change(movesCaret: Bool = false) -> TextChange? {
        var edits: [TextChange.Edit] = [], shifts: [(line: Int, delta: Int)] = []
        var collapsed: [Int: Int] = [:] // where removed lines were, before anything moves
        for line in Set(changed.keys).union(removed).sorted() {
            if removed.contains(line) {
                guard !removed.contains(line - 1) else { continue }
                let end = (line...).first { !removed.contains($0) }!, isLast = end >= index.count
                // The last line has no newline of its own, so the one before it goes.
                let from = isLast && line > 0 ? index.contentEnd(of: line - 1) : index.start(of: line), to = isLast ? index.length : index.start(of: end)
                for l in line..<end { collapsed[l] = from }
                if to > from { edits.append(.init(range: NSRange(location: from, length: to - from), text: "")) }
                shifts.append((end - 1, from - to))
                continue
            }
            let new = changed[line]!
            let old = original(line), shorter = min(old.count, new.count)
            guard old != new else { continue }
            var prefix = 0, suffix = 0
            while prefix < shorter, old[prefix] == new[prefix] { prefix += 1 }
            while suffix < shorter - prefix, old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
            edits.append(.init(range: NSRange(location: index.start(of: line) + prefix, length: old.count - prefix - suffix),
                               text: String(decoding: new[prefix..<new.count - suffix], as: UTF16.self)))
            shifts.append((line, new.count - old.count))
        }
        guard !edits.isEmpty || movesCaret else { return nil }
        var next = 0, shift = 0
        func location(_ p: Point) -> Int { // points arrive in document order
            while next < shifts.count, shifts[next].line < p.line { shift += shifts[next].delta; next += 1 }
            // Further removed lines have not been counted yet, but the first one of a group has to come first.
            return (collapsed[p.line] ?? index.start(of: p.line) + p.offset) + shift
        }
        return TextChange(edits: edits, selections: selections.map {
            let start = location($0.start)
            return NSRange(location: start, length: $0.isCaret ? 0 : max(0, location($0.end) - start))
        })
    }
}
