import Foundation

/// A list item's bullet or number, with the character that ends the number.
enum ListMarker: Equatable {
    case bullet(UInt16)
    case number(Int, UInt16)

    var units: Units {
        switch self { case .bullet(let c): [c]; case .number(let n, let end): Units(String(n).utf16) + [end] }
    }
    /// GFM allows nine digits.
    var next: ListMarker { if case .number(let n, let end) = self { .number(min(n + 1, 999_999_999), end) } else { self } }
    /// A nested list must start at 1: GFM reads any other number below a line of text as more text.
    var first: ListMarker { if case .number(_, let end) = self { .number(1, end) } else { self } }
}

/// Quote marks, indentation, list marker and task box, read the way GFM does.
/// Offsets count UTF-16 units. Columns count from the end of the quote marks, with tab stops every 4.
struct LineHead {
    private(set) var depth = 0
    /// The end of the quote marks.
    private(set) var quote = 0
    /// The end of the indentation.
    private(set) var indent = 0
    private(set) var column = 0
    private(set) var marker: ListMarker?
    private(set) var markerEnd = 0
    /// The end of the blanks between the marker and the text or task box.
    private(set) var gapEnd = 0
    /// Where text must start to be inside this list item.
    private(set) var contentColumn = 0
    private(set) var isTask = false
    /// Where the text starts, after all of the above.
    private(set) var body = 0
    private(set) var isBlank = false
    /// Not a paragraph line, so it cannot continue the paragraph above.
    private(set) var startsBlock = false
    private(set) var isRule = false

    /// Reads at most `depth` quote marks. Any more count as text.
    init(_ u: Units, depth limit: Int = .max) {
        var i = 0
        while depth < limit {
            var j = i
            while j < min(i + 3, u.count), u[j] == 32 { j += 1 }
            guard j < u.count, u[j] == 62 else { break }
            i = j + 1
            if i < u.count, u[i] == 32 { i += 1 }
            depth += 1
        }
        quote = i
        while i < u.count, u[i].isBlank { column = u[i].column(after: column); i += 1 }
        indent = i
        (markerEnd, gapEnd, body, contentColumn) = (i, i, i, column)
        guard i < u.count else { isBlank = true; return }

        let c = u[i]
        isRule = [42, 45, 95].contains(c) && u[i...].allSatisfy { $0 == c || $0.isBlank } && u[i...].count { $0 == c } > 2
        startsBlock = isRule || c == 35 || c == 62 || u[i...].starts(with: [96, 96, 96]) || u[i...].starts(with: [126, 126, 126])
        guard !isRule else { return }

        var end = i, found: ListMarker?
        if [42, 43, 45].contains(c) {
            (end, found) = (i + 1, .bullet(c))
        } else {
            while end < u.count, u[end] >= 48, u[end] <= 57 { end += 1 }
            guard (1...9).contains(end - i), end < u.count, u[end] == 46 || u[end] == 41 else { return }
            found = .number(Int(String(decoding: u[i..<end], as: UTF16.self))!, u[end])
            end += 1
        }
        guard end == u.count || u[end].isBlank else { return }
        marker = found
        markerEnd = end
        let afterMarker = column + end - i
        var next = afterMarker
        body = end
        while body < u.count, u[body].isBlank { next = u[body].column(after: next); body += 1 }
        contentColumn = next
        if body == u.count {
            contentColumn = afterMarker + 1
        } else if next - afterMarker > 4 { // the text is indented code
            contentColumn = afterMarker + 1
            body = end + 1
        }
        gapEnd = body
        if body + 2 < u.count, u[body] == 91, u[body + 2] == 93, u[body + 1].isBlank || u[body + 1] | 32 == 120, body + 3 == u.count || u[body + 3].isBlank {
            isTask = true
            body += 3
            if body < u.count { body += 1 }
        }
    }
}

public enum ListItem {
    /// Where the text of a list item starts in its first line, after the marker and task box. Nil if the line starts no item.
    public static func textStart(in line: [UInt16]) -> Int? {
        let head = LineHead(line)
        return head.marker == nil ? nil : head.body
    }
}

extension UInt16 {
    var isBlank: Bool { self == 32 || self == 9 }
    fileprivate func column(after column: Int) -> Int { self == 9 ? (column / 4 + 1) * 4 : column + 1 }
    /// A letter or digit. Halves of emoji count as neither.
    var isWord: Bool { Unicode.Scalar(self).map(CharacterSet.alphanumerics.contains) ?? false }
    var isPunctuation: Bool { Unicode.Scalar(self).map { (33..<127).contains(self) && !isWord || CharacterSet.punctuationCharacters.contains($0) } ?? false }
}

extension Units {
    init(_ s: String) { self = Units(s.utf16) }
    func replacing(_ range: Range<Int>, with new: Units) -> Units { var copy = self; copy.replaceSubrange(range, with: new); return copy }
    /// The range without blanks at either end.
    func trimmed(_ range: Range<Int>) -> Range<Int> {
        var (a, b) = (range.lowerBound, Swift.max(range.lowerBound, range.upperBound))
        while a < b, self[a].isBlank { a += 1 }
        while a < b, self[b - 1].isBlank { b -= 1 }
        return a..<b
    }
}
