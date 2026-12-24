/// What a coloured stretch of source means. Colours are chosen by the UI.
public enum TokenKind: UInt8, CaseIterable, Sendable {
    case heading, strong, emphasis, strikethrough, code, codeBlock, fence, link, marker, quote, frontmatter
}

public struct Token: Equatable, Sendable {
    public var location: Int
    public var length: Int
    public var kind: TokenKind
}

/// What the previous lines imply about a line: nothing, frontmatter, or an open code fence.
public struct LineState: Equatable, Sendable {
    var raw: UInt16
    static let normal = LineState(raw: 0)
    static let frontmatter = LineState(raw: 1)
    /// Bit 1 marks a fence, bit 2 a tilde fence, the rest its length.
    static func fence(tilde: Bool, length: Int) -> LineState {
        LineState(raw: 2 | (tilde ? 4 : 0) | UInt16(min(length, 4000)) << 3)
    }
    var isFence: Bool { raw & 2 != 0 }
    var isTilde: Bool { raw & 4 != 0 }
    var fenceLength: Int { Int(raw >> 3) }
}

/// Tokenizes single lines of UTF-16 text. This colours source as you type; it approximates GFM and is not
/// the parser behind the preview.
enum LineScanner {
    typealias Text = UnsafePointer<UInt16>

    /// Longer lines (minified JSON, inline images) are coloured only this far, to keep typing fast.
    static let maxTokenizedLength = 10_000
    private static let maxLabelLength = 1_000

    private static func isSpace(_ c: UInt16) -> Bool { c == 32 || c == 9 }
    private static func isWord(_ c: UInt16) -> Bool {
        (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c > 127
    }

    /// The state after the line `[start, end)`, excluding its newline.
    static func state(after p: Text, _ start: Int, _ end: Int, entering state: LineState) -> LineState {
        var i = start
        while i < end, isSpace(p[i]) { i += 1 }
        guard i < end, p[i] == 96 || p[i] == 126 else { return state }
        let c = p[i]
        var j = i
        while j < end, p[j] == c { j += 1 }
        let run = j - i
        if state.isFence {
            guard (c == 126) == state.isTilde, run >= state.fenceLength else { return state }
            while j < end, isSpace(p[j]) { j += 1 }
            return j == end ? .normal : state
        }
        guard run >= 3 else { return state }
        if c == 96 { // a backtick later on the line makes it inline code
            while j < end { if p[j] == 96 { return state }; j += 1 }
        }
        return .fence(tilde: c == 126, length: run)
    }

    /// Appends the line's tokens, adding `base` to their locations.
    static func tokenize(_ p: Text, _ start: Int, _ lineEnd: Int, entering state: LineState, base: Int, into out: inout [Token]) {
        guard lineEnd > start else { return }
        func emit(_ a: Int, _ b: Int, _ kind: TokenKind) { out.append(Token(location: a + base, length: b - a, kind: kind)) }

        if state == .frontmatter { return emit(start, lineEnd, .frontmatter) }
        let after = self.state(after: p, start, lineEnd, entering: state)
        if state.isFence { return emit(start, lineEnd, after.isFence ? .codeBlock : .fence) }
        if after.isFence { return emit(start, lineEnd, .fence) }

        let end = min(lineEnd, start + maxTokenizedLength)
        var i = start
        while i < end, isSpace(p[i]) { i += 1 }
        if i < end, p[i] == 62 {
            let quote = i
            while i < end, p[i] == 62 || isSpace(p[i]) { i += 1 }
            emit(quote, i, .quote)
        }
        i = blockMarker(p, i, end, emit)

        // Once a search for a closer fails, every later one on this line fails too. Remembering that keeps
        // a line full of unmatched delimiters linear.
        var noCloser: (star: Int, underscore: Int, tilde: Int) = (.max, .max, .max)
        var noBracket = false, noParen = false

        while i < end {
            switch p[i] {
            case 92: // backslash escape
                i += 2
            case 124:
                emit(i, i + 1, .marker); i += 1
            case 96:
                let open = runEnd(p, i, end)
                if let close = closingBackticks(p, open, end, length: open - i) { emit(i, close, .code); i = close } else { i = open }
            case let c where c == 42 || c == 95 || c == 126:
                let open = runEnd(p, i, end)
                let n = min(open - i, 3)
                let known = c == 42 ? noCloser.star : c == 95 ? noCloser.underscore : noCloser.tilde
                let canOpen = open < end && !isSpace(p[open]) && !(c == 95 && i > start && isWord(p[i - 1])) && !(c == 126 && n != 2)
                guard canOpen, n < known else { i = open; continue }
                if let close = closingDelimiter(p, open, end, c, length: n) {
                    emit(i, close, c == 126 ? .strikethrough : n == 1 ? .emphasis : .strong); i = close
                } else {
                    if c == 42 { noCloser.star = n } else if c == 95 { noCloser.underscore = n } else { noCloser.tilde = n }
                    i = open
                }
            case 91 where !noBracket && !noParen:
                let limit = min(end, i + maxLabelLength)
                var k = i + 1
                while k < limit, p[k] != 93 { k += 1 }
                if k == end { noBracket = true }
                if k + 1 < limit, p[k + 1] == 40 {
                    var m = k + 2
                    while m < end, p[m] != 41 { m += 1 }
                    if m < end { emit(i, m + 1, .link); i = m + 1; continue }
                    noParen = true
                }
                i += 1
            case 104 where isURL(p, i, end) && (i == start || !isWord(p[i - 1])):
                let from = i
                while i < end, !isSpace(p[i]), p[i] != 41, p[i] != 62 { i += 1 }
                emit(from, i, .link)
            default:
                i += 1
            }
        }
    }

    /// Headings, bullets, numbers and task boxes. Returns where inline text starts.
    private static func blockMarker(_ p: Text, _ from: Int, _ end: Int, _ emit: (Int, Int, TokenKind) -> Void) -> Int {
        guard from < end else { return from }
        let c = p[from]
        var i = from
        if c == 35 {
            while i < end, p[i] == 35 { i += 1 }
            guard i - from <= 6, i == end || isSpace(p[i]) else { return from }
            emit(from, end, .heading)
            return i
        }
        if c == 45 || c == 42 || c == 43 {
            guard from + 1 < end, isSpace(p[from + 1]) else { return from }
            i += 1
        } else if c >= 48, c <= 57 {
            while i < end, p[i] >= 48, p[i] <= 57 { i += 1 }
            guard i + 1 < end, p[i] == 46 || p[i] == 41, isSpace(p[i + 1]) else { return from }
            i += 1
        } else {
            return from
        }
        emit(from, i, .marker)
        while i < end, isSpace(p[i]) { i += 1 }
        if i + 2 < end, p[i] == 91, p[i + 2] == 93, p[i + 1] == 32 || p[i + 1] | 32 == 120 {
            emit(i, i + 3, .marker)
            i += 3
        }
        return i
    }

    private static func runEnd(_ p: Text, _ i: Int, _ end: Int) -> Int {
        var j = i
        while j < end, p[j] == p[i] { j += 1 }
        return j
    }

    private static func closingBackticks(_ p: Text, _ from: Int, _ end: Int, length: Int) -> Int? {
        var k = from
        while k < end {
            guard p[k] == 96 else { k += 1; continue }
            let close = runEnd(p, k, end)
            if close - k == length { return close }
            k = close
        }
        return nil
    }

    private static func closingDelimiter(_ p: Text, _ from: Int, _ end: Int, _ c: UInt16, length: Int) -> Int? {
        var k = from
        while k < end {
            if p[k] == 92 { k += 2; continue }
            guard p[k] == c else { k += 1; continue }
            let close = runEnd(p, k, end)
            if close - k >= length, !isSpace(p[k - 1]), c != 95 || close == end || !isWord(p[close]) { return k + length }
            k = close
        }
        return nil
    }

    private static func isURL(_ p: Text, _ i: Int, _ end: Int) -> Bool {
        guard i + 8 < end, p[i + 1] == 116, p[i + 2] == 116, p[i + 3] == 112 else { return false }
        let colon = p[i + 4] == 115 ? i + 5 : i + 4
        return p[colon] == 58 && p[colon + 1] == 47 && p[colon + 2] == 47
    }
}
