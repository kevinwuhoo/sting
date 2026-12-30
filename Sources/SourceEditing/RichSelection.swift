import Foundation
import SourceHighlighting

/// The Markdown to render for a part of a text, so that the part looks as it does in the whole.
///
/// It is what is selected and no more. Only marks that decide what the selection is are taken along: those before it
/// on its first line if it goes on to other lines, and the opening fence of code. So a word in a heading is a word, and
/// two list items are a list wherever in the first one the selection starts.
public struct RichSelection: Equatable, Sendable {
    /// Any frontmatter. What `definitions` finds has to go below it.
    var front = ""
    var body: String

    public init(_ text: NSString, _ index: LineIndex, range: NSRange) {
        let first = index.line(at: range.location), start = index.start(of: first), offset = range.location - start
        let last = index.line(at: max(range.upperBound - 1, range.location))
        func selected(from: Int) -> String { from < range.upperBound ? text.substring(with: NSRange(location: from, length: range.upperBound - from)) : "" }
        if range.location == 0 {
            let end = min(index.start(of: index.frontmatterLineCount), range.upperBound)
            (front, body) = (text.substring(to: end), selected(from: end))
            return
        }
        let draft = Draft(text, index, selections: [])

        // In a code block of its own, which the colours of the source know as well
        if index.isFenced(first) {
            var open = first
            while open > 0, index.isFenced(open) { open -= 1 }
            // Starting at the closing fence, there is no code left.
            let isClosing = first + 1 == index.count || !index.isFenced(first + 1)
            if isClosing, first < last, draft.head(first).startsBlock { body = selected(from: index.start(of: first + 1)); return }
            body = Self.outdented(String(decoding: draft.units(open), as: UTF16.self) + "\n" + selected(from: range.location))
            return
        }
        // Or in one inside a quote or list. The whole line, as the code would end without the marks before it.
        let inner = first < index.frontmatterLineCount ? (code: [:], fences: []) : draft.readCode(first...first)
        if inner.code[first] != nil {
            if let fence = inner.fences.last(where: { $0.open <= first && first <= $0.last }) {
                let opening = fence.open < first ? String(decoding: draft.units(fence.open), as: UTF16.self) + "\n" : ""
                body = Self.outdented(opening + selected(from: start))
            } else {
                body = selected(from: start) // the indentation makes it code
            }
            return
        }
        let head = draft.head(first)
        // The number signs of a heading count as its text there.
        let units = draft.units(first), signs = units[head.body...].prefix { $0 == 35 }.count
        let marks = signs > 0 ? units[(head.body + signs)...].prefix { $0.isBlank }.count + head.body + signs : head.body
        let takesMarks = offset <= head.indent && head.quote == 0 || (first < last && offset <= marks)
        body = Self.outdented(selected(from: takesMarks ? start : range.location))
        // A rule at its start could pass for frontmatter.
        if body.hasPrefix("---") { body = "\n" + body }
    }

    /// Several pieces, as from a rectangular selection. Each is as it is.
    public init(pieces: [String]) { body = "\n" + pieces.joined(separator: "\n") }

    /// Items of a nested list would be code without the list around them.
    private static func outdented(_ text: String) -> String {
        let blanks = Units(text.utf16.prefix { $0.isBlank })
        guard !blanks.isEmpty else { return text }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            let shared = zip(line.utf16, blanks).prefix { $0 == $1 }.count
            return String(line.dropFirst(shared))
        }.joined(separator: "\n")
    }

    /// The Markdown, with the addresses of links that `text` defines elsewhere, as in `[a]: https://example.com`. Goes
    /// through all of the text, so not on the main thread.
    public func markdown(in text: String) -> String {
        guard body.utf8.contains(93), text.utf8.count > front.utf8.count + body.utf8.count else { return front + body }
        let definitions = text.matches(of: /^ {0,3}\[[^\[\]\n^][^\[\]\n]*\]:[ \t]*[^ \t\n].*$/.anchorsMatchLineEndings()).map { String($0.output) }
        guard !definitions.isEmpty else { return front + body }
        return front + definitions.joined(separator: "\n") + "\n\n" + body
    }
}
