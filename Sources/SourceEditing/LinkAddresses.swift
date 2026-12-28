import Foundation
import SourceHighlighting

extension Draft {
    /// The address of an inline link or image with the caret in it. Offsets are in the line.
    public struct Address {
        public var paren: Int, caret: Int, isImage: Bool
        /// Where the address ends, and the link itself. Nil while it has no closing parenthesis.
        var end: Int?, linkEnd: Int?
    }

    /// Nil in code, frontmatter and HTML, like the other typing help.
    public func address() -> Address? {
        guard let address = addressAtCaret() else { return nil }
        let line = selections[0].start.line, own = head(line)
        guard !isInnerCode(line), !blocks().html.contains(line),
              !InlineSpan.find(in: units(line), from: own.body).contains(where: { $0.kind == .code && $0.all.contains(address.paren) }) else { return nil }
        let item = own.marker == nil ? itemColumn(above: line, depth: own.depth, column: own.column) : own.column
        return own.column < item + 4 || continuesParagraph(line, above: line - 1) ? address : nil // or it is indented code
    }

    /// The same without a look at what is around it, which cannot change while the caret stays in the address.
    public func addressAtCaret() -> Address? {
        guard selections.count == 1, let s = selections.first, s.isCaret, index.isProse(s.start.line) else { return nil }
        let u = units(s.start.line), caret = s.start.offset
        func isEscaped(_ i: Int) -> Bool { !u[..<i].reversed().prefix { $0 == 92 }.count.isMultiple(of: 2) }
        /// The brackets that are still open before `end`, from the inside out.
        func openers(_ open: UInt16, _ close: UInt16, before end: Int) -> [Int] {
            var depth = 0, found: [Int] = []
            for i in (max(0, end - 1_000)..<end).reversed() where (u[i] == open || u[i] == close) && !isEscaped(i) {
                if u[i] == close { depth += 1 } else if depth > 0 { depth -= 1 } else { found.append(i) }
            }
            return found
        }
        let parens = openers(40, 41, before: caret)
        guard let inside = parens.firstIndex(where: { $0 > 0 && u[$0 - 1] == 93 && !isEscaped($0 - 1) }), let bracket = openers(91, 93, before: parens[inside] - 1).first else { return nil }
        let paren = parens[inside]
        var address = Address(paren: paren, caret: caret, isImage: bracket > 0 && u[bracket - 1] == 33 && !isEscaped(bracket - 1))

        var end = caret, depth = inside // the address can hold parentheses itself
        while end < u.count, !u[end].isBlank, u[end] != 41 || depth > 0 {
            if u[end] == 92 { end += 1 } else if u[end] == 40 { depth += 1 } else if u[end] == 41 { depth -= 1 }
            end += 1
        }
        // A title may follow.
        if end < u.count, let rest = String(decoding: u[end...], as: UTF16.self).prefixMatch(of: /(?:[ \t]+(?:"[^"]*"|'[^']*'))?[ \t]*\)/) {
            (address.end, address.linkEnd) = (end, end + rest.output.utf16.count)
        }
        return address
    }

    /// Puts another address in its place. The caret goes behind the link, or to the end of a folder's path, where more can follow.
    public func linking(to address: String, isFolder: Bool) -> TextChange? {
        guard let old = addressAtCaret() else { return nil }
        let line = selections[0].start.line, isFinished = !isFolder, new = Units(address), end = old.end ?? old.caret
        var draft = self
        draft.replace(line, old.paren + 1..<end, with: new + (isFinished && old.linkEnd == nil ? [41] : []))
        let addressEnd = old.paren + 1 + new.count, caret = Point(line: line, offset: isFinished ? addressEnd + (old.linkEnd.map { $0 - end } ?? 1) : addressEnd)
        draft.selections = [Selection(start: caret, end: caret, isCaret: true)]
        return draft.change(movesCaret: true)
    }
}
