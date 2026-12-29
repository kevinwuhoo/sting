import Foundation

/// The difference between two texts as pieces to find and replace. Each piece to find is in the old text exactly once.
///
/// Notion keeps whatever an edit does not mention, such as comments and colours, so the less it mentions the better.
public struct TextEdit: Equatable, Sendable {
    public var old: String
    public var new: String

    /// Notion's limit for one request.
    static let limit = 100

    public static func edits(from old: String, to new: String) -> [TextEdit] {
        guard old != new else { return [] }
        let a = lines(old), b = lines(new)
        let finder = Finder(text: old, old: a, new: b)
        let changes = changes(from: a, to: b)
        if changes.count <= limit {
            let edits = finder.edits(for: changes)
            if apply(edits, to: old) == new { return edits }
        }
        // An earlier edit can bring in the text that a later one looks for. One edit over all of them cannot.
        return finder.edits(for: [finder.join(changes[0], changes[changes.count - 1])])
    }

    /// Nil if a piece is not there exactly once at its turn.
    static func apply(_ edits: [TextEdit], to text: String) -> String? {
        var text = text
        for edit in edits {
            guard let range = text.range(of: edit.old, options: .literal), isOnlyOne(edit.old, in: text) else { return nil }
            text.replaceSubrange(range, with: edit.new)
        }
        return text
    }

    // MARK: Lines

    struct Change { var old: Range<Int>, new: Range<Int> }

    /// With their line breaks, so that joining them gives the text back.
    private static func lines(_ text: String) -> [Substring] {
        var lines: [Substring] = [], start = text.startIndex
        while let end = text[start...].firstIndex(of: "\n") {
            lines.append(text[start...end])
            start = text.index(after: end)
        }
        if start < text.endIndex { lines.append(text[start...]) }
        return lines
    }

    private static func changes(from a: [Substring], to b: [Substring]) -> [Change] {
        var start = 0, ends = (a.count, b.count)
        while start < min(a.count, b.count), a[start] == b[start] { start += 1 }
        while ends.0 > start, ends.1 > start, a[ends.0 - 1] == b[ends.1 - 1] { ends.0 -= 1; ends.1 -= 1 }
        // Comparing takes time in proportion to the size and the number of differences.
        guard (ends.0 - start) * (ends.1 - start) < 4_000_000 else { return [Change(old: start..<ends.0, new: start..<ends.1)] }

        var removed = IndexSet(), inserted = IndexSet()
        for change in b[start..<ends.1].difference(from: a[start..<ends.0]) {
            switch change {
            case .remove(let offset, _, _): removed.insert(start + offset)
            case .insert(let offset, _, _): inserted.insert(start + offset)
            }
        }
        var changes: [Change] = [], i = start, j = start
        while i < ends.0 || j < ends.1 {
            let from = (i, j)
            while removed.contains(i) { i += 1 }
            while inserted.contains(j) { j += 1 }
            if from == (i, j) { i += 1; j += 1 } else { changes.append(Change(old: from.0..<i, new: from.1..<j)) }
        }
        return changes
    }

    private static func isOnlyOne(_ piece: String, in text: String) -> Bool {
        guard let first = text.range(of: piece, options: .literal) else { return false }
        return text.range(of: piece, options: .literal, range: text.index(after: first.lowerBound)..<text.endIndex) == nil
    }

    /// Adds lines around each change until its text is unique. Lines outside the changes are the same in both texts.
    private struct Finder {
        let text: String, old: [Substring], new: [Substring]

        func edits(for changes: [Change]) -> [TextEdit] {
            var changes = changes, i = 0
            while i < changes.count {
                var step = 1
                while !isUsable(edit(changes[i])) {
                    // Between two changes both texts have the same lines, so they can be added to both sides.
                    let above = i > 0 ? changes[i - 1].old.upperBound : 0
                    let below = i + 1 < changes.count ? changes[i + 1].old.lowerBound : old.count
                    let up = min(step, changes[i].old.lowerBound - above), down = min(step, below - changes[i].old.upperBound)
                    if up + down > 0 {
                        let (o, n) = (changes[i].old, changes[i].new)
                        changes[i] = Change(old: o.lowerBound - up..<o.upperBound + down, new: n.lowerBound - up..<n.upperBound + down)
                    } else if i + 1 < changes.count {
                        changes[i] = join(changes[i], changes.remove(at: i + 1))
                    } else if i > 0 {
                        changes[i - 1] = join(changes[i - 1], changes.remove(at: i))
                        i -= 1
                    } else {
                        break // the whole text, which is unique unless it is empty
                    }
                    step *= 2
                }
                i += 1
            }
            return changes.map(edit)
        }

        func join(_ a: Change, _ b: Change) -> Change {
            Change(old: min(a.old.lowerBound, b.old.lowerBound)..<max(a.old.upperBound, b.old.upperBound),
                   new: min(a.new.lowerBound, b.new.lowerBound)..<max(a.new.upperBound, b.new.upperBound))
        }

        private func edit(_ change: Change) -> TextEdit {
            var edit = TextEdit(old: old[change.old].joined(), new: new[change.new].joined())
            if edit.old.hasSuffix("\n"), edit.new.hasSuffix("\n") { edit.old.removeLast(); edit.new.removeLast() }
            return edit
        }

        private func isUsable(_ edit: TextEdit) -> Bool {
            func isBlank(_ s: String) -> Bool { s.allSatisfy(\.isWhitespace) }
            return !isBlank(edit.old) && !isBlank(edit.new) && isOnlyOne(edit.old, in: text)
        }
    }
}
