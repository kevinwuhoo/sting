import Foundation
import SourceHighlighting

/// Bold, italic, struck or code text, a link or an image in one line, with where its delimiters are.
struct InlineSpan: Equatable {
    enum Kind { case strong, emphasis, strikethrough, code, link, image }
    var kind: Kind
    var open: Range<Int>, close: Range<Int>
    var all: Range<Int> { open.lowerBound..<close.upperBound }
    var content: Range<Int> { open.upperBound..<close.lowerBound }

    /// The formatting in one line from `start` on, following cmark-gfm's rules for which delimiters pair up.
    static func find(in u: Units, from start: Int) -> [InlineSpan] {
        struct Run { var range: Range<Int>, char: UInt16, count: Int, canOpen: Bool, canClose: Bool }
        var spans: [InlineSpan] = [], runs: [Run] = [], brackets: [(at: Int, runs: Int, isImage: Bool, isActive: Bool)] = []

        func runEnd(_ i: Int) -> Int { u[i...].firstIndex { $0 != u[i] } ?? u.count }
        func run(_ range: Range<Int>) -> Run {
            // Like cmark-gfm, look past tildes for what is next to the run.
            let before = u[start..<range.lowerBound].last { $0 != 126 } ?? 32, after = u[range.upperBound...].first { $0 != 126 } ?? 32
            func isSpace(_ c: UInt16) -> Bool { c.isBlank || c == 160 }
            let opens = !isSpace(after) && (!after.isPunctuation || isSpace(before) || before.isPunctuation)
            let closes = !isSpace(before) && (!before.isPunctuation || isSpace(after) || after.isPunctuation)
            let isUnderscore = u[range.lowerBound] == 95
            return Run(range: range, char: u[range.lowerBound], count: range.count,
                       canOpen: opens && (!isUnderscore || !closes || before.isPunctuation),
                       canClose: closes && (!isUnderscore || !opens || after.isPunctuation))
        }
        /// Pairs up the runs from `first` on and forgets them.
        func pair(from first: Int) {
            var c = first
            var searched: [Int: Int] = [:] // where a search found no opener, by kind of closer: later ones stop there
            while c < runs.count {
                let closer = runs[c], kind = Int(closer.char) * 3 + closer.count % 3
                guard closer.canClose, !closer.range.isEmpty else { c += 1; continue }
                guard let o = (max(first, searched[kind] ?? 0)..<c).last(where: {
                    let r = runs[$0]
                    guard r.char == closer.char, r.canOpen, !r.range.isEmpty else { return false }
                    return !((r.canClose || closer.canOpen) && (r.count + closer.count) % 3 == 0 && r.count % 3 != 0)
                }) else { searched[kind] = c; c += 1; continue }
                if closer.char == 126, runs[o].count != closer.count { // these cancel each other out
                    for i in o...c { runs[i].range = 0..<0 }
                    continue
                }
                let opener = runs[o].range, n = closer.char == 126 ? closer.count : min(opener.count, closer.range.count, 2)
                spans.append(InlineSpan(kind: closer.char == 126 ? .strikethrough : n == 2 ? .strong : .emphasis,
                                        open: opener.upperBound - n..<opener.upperBound, close: closer.range.lowerBound..<closer.range.lowerBound + n))
                runs[o].range = opener.dropLast(n)
                runs[c].range = closer.range.dropFirst(n)
                for between in o + 1..<c { runs[between].range = 0..<0 }
            }
            runs.removeSubrange(first...)
        }
        func destinationEnd(_ paren: Int) -> Int? {
            var depth = 0, i = paren
            while i < u.count {
                if u[i] == 92 { i += 2; continue }
                if u[i] == 40 { depth += 1 } else if u[i] == 41 { depth -= 1 }
                i += 1
                guard depth == 0 else { continue }
                // An address cannot contain blanks, but a title may follow it.
                let inside = u[u.trimmed(paren + 1..<i - 1)], title = inside.drop { !$0.isBlank }.first { !$0.isBlank }
                return title == nil || inside.first == 60 || [34, 39, 40].contains(title) ? i : nil
            }
            return nil
        }

        var i = start
        while i < u.count {
            switch u[i] {
            case 92: i += 2
            case 96:
                let open = runEnd(i)
                var k = open, close: Range<Int>?
                while let next = u[k...].firstIndex(of: 96), close == nil {
                    k = runEnd(next)
                    if k - next == open - i { close = next..<k }
                }
                guard let close else { i = open; continue }
                // Blanks that only keep the content's own backticks apart from ours belong to the delimiters.
                let isPadded = close.lowerBound - open > 2 && u[open] == 32 && u[close.lowerBound - 1] == 32 && (u[open + 1] == 96 || u[close.lowerBound - 2] == 96)
                spans.append(InlineSpan(kind: .code, open: i..<open + (isPadded ? 1 : 0), close: close.lowerBound - (isPadded ? 1 : 0)..<close.upperBound))
                i = close.upperBound
            case 42, 95, 126:
                let end = runEnd(i)
                if u[i] != 126 || end - i < 3 { runs.append(run(i..<end)) }
                i = end
            case 91:
                brackets.append((i, runs.count, i > start && u[i - 1] == 33, true))
                i += 1
            case 93:
                guard let open = brackets.popLast(), open.isActive, i + 1 < u.count, u[i + 1] == 40, let end = destinationEnd(i + 1) else { i += 1; continue }
                pair(from: open.runs)
                spans.append(InlineSpan(kind: open.isImage ? .image : .link, open: open.at - (open.isImage ? 1 : 0)..<open.at + 1, close: i..<end))
                if !open.isImage { for b in brackets.indices where !brackets[b].isImage { brackets[b].isActive = false } } // links do not nest
                i = end
            default: i += 1
            }
        }
        pair(from: 0)
        return spans
    }
}

extension Draft {
    struct Segment { var selection: Int, line: Int, range: Range<Int>, cell: Range<Int>? }

    /// The selected text of each line and table cell, without markers, headings' number signs and blanks at the ends.
    /// `asTyped` leaves nothing but code out, because a bracket or quote can go around anything.
    func segments(asTyped: Bool = false) -> [Segment] {
        guard selections.contains(where: { !$0.isCaret }) else { return [] }
        let blocks = blocks()
        return selections.indices.flatMap { i -> [Segment] in
            let s = selections[i]
            guard !s.isCaret else { return [] }
            return lines(s).flatMap { line -> [Segment] in
                guard index.isProse(line), asTyped ? !blocks.code.contains(line) : blocks.isText(line) else { return [] }
                let u = units(line)
                let from = max(textStart(line), line == s.start.line ? s.start.offset : 0), to = line == s.end.line ? s.end.offset : u.count
                guard from < to else { return [] }
                let cells = !asTyped && blocks.tableRows.contains(line) ? cells(line) : nil
                return (cells ?? [from..<to]).compactMap { part in
                    let range = u.trimmed(part.clamped(to: from..<to))
                    return range.isEmpty ? nil : Segment(selection: i, line: line, range: range, cell: cells == nil ? nil : part)
                }
            }
        }
    }

    /// Where a line's inline text starts.
    private func textStart(_ line: Int) -> Int {
        let u = units(line), body = head(line).body
        let end = u[body...].firstIndex { $0 != 35 } ?? u.count
        return (1...6).contains(end - body) && end < u.count && u[end].isBlank ? end : body
    }

    private func spans(_ line: Int) -> [InlineSpan] { InlineSpan.find(in: units(line), from: textStart(line)) }

    private func word(_ line: Int, at offset: Int) -> Range<Int> {
        let u = units(line)
        var a = offset, b = offset
        while a > textStart(line), u[a - 1].isWord { a -= 1 }
        while b < u.count, u[b].isWord { b += 1 }
        return a..<max(a, b)
    }

    /// Grows a range until no other formatting is cut in half, because delimiters that cross do not work.
    private func balanced(_ range: Range<Int>, _ spans: [InlineSpan], for kind: InlineSpan.Kind) -> Range<Int> {
        var range = range, grew = true
        while grew {
            grew = false
            for s in spans where s.kind != kind && s.all.overlaps(range) && !range.contains(s.all) {
                if s.content.contains(range), s.kind != .code, s.kind != .image { continue }
                range = min(range.lowerBound, s.all.lowerBound)..<max(range.upperBound, s.all.upperBound)
                grew = true
            }
        }
        return range
    }

    private static func delimiter(_ kind: InlineSpan.Kind) -> Units {
        switch kind { case .strong: Units("**"); case .emphasis: Units("*"); case .strikethrough: Units("~~"); default: Units("`") }
    }

    private func canFormat(at caret: Point) -> Bool {
        guard index.isProse(caret.line), caret.offset >= textStart(caret.line), !(head(caret.line).isRule && units(caret.line).contains(45)) else { return false }
        // An empty pair alone on its line, as in `~~|~~`, looks like the start of a code block but has to come off again.
        guard isInnerCode(caret.line) else { return true }
        let u = units(caret.line), before = u[head(caret.line).body..<caret.offset]
        return !before.isEmpty && before.elementsEqual(u[caret.offset...]) && before.allSatisfy { $0 == 126 || $0 == 96 } && (caret.line == 0 || !isInnerCode(caret.line - 1))
    }

    mutating func toggle(_ kind: InlineSpan.Kind) {
        var segments = segments()
        if selections.count == 1, selections[0].isCaret {
            let caret = selections[0].start
            guard canFormat(at: caret) else { return }
            guard let range = rangeAtCaret(kind, caret) else { return }
            segments = [Segment(selection: 0, line: caret.line, range: range, cell: nil)]
        }
        let isOn = segments.allSatisfy { isFormatted($0, kind) }
        // From the end, so that earlier segments of the same line stay where they are.
        for s in segments.reversed() {
            if isOn || !isFormatted(s, kind) { set(kind, !isOn, s) }
        }
    }

    /// Adds or removes formatting so that GFM sees exactly that change.
    ///
    /// GFM does not accept delimiters between a word and punctuation, as in `a**.**b`. There the range grows to the
    /// words around it. If nothing helps, the line stays as it is rather than showing stray stars in the preview.
    private mutating func set(_ kind: InlineSpan.Kind, _ isOn: Bool, _ s: Segment) {
        let u = units(s.line), start = textStart(s.line), selected = selections
        /// The text without delimiters, and which of it has the format.
        func appearance() -> (text: Units, offsets: [Int], isOn: [Bool]) {
            let u = units(s.line), spans = spans(s.line)
            var isMark = [Bool](repeating: false, count: u.count), isOn = isMark
            for t in spans {
                for i in t.open { isMark[i] = true }
                for i in t.close { isMark[i] = true }
                if t.kind == kind { for i in t.content { isOn[i] = true } }
            }
            let offsets = u.indices.filter { !isMark[$0] && !u[$0].isBlank }
            return (offsets.map { u[$0] }, offsets, offsets.map { isOn[$0] })
        }
        let old = appearance()
        func grown(_ range: Range<Int>, over isPart: (UInt16) -> Bool) -> Range<Int> {
            var (a, b) = (range.lowerBound, range.upperBound)
            while a > max(start, s.cell?.lowerBound ?? 0), isPart(u[a - 1]) { a -= 1 }
            while b < s.cell?.upperBound ?? u.count, isPart(u[b]) { b += 1 }
            return a..<b
        }
        let toWords = grown(s.range) { !$0.isBlank && !$0.isPunctuation }, toBlanks = grown(s.range) { !$0.isBlank }
        for range in [s.range, toWords, toBlanks] {
            var attempt = s
            attempt.range = range
            widen(s, to: range)
            let target = isOn ? add(kind, attempt) : remove(kind, attempt)
            let new = appearance()
            // Marks inside code are text, so for code the text may change.
            if kind == .code ? !isOn || new.isOn.count { $0 } >= old.offsets.count(where: target.contains)
                : new.text == old.text && zip(old.offsets, zip(old.isOn, new.isOn)).allSatisfy({ $1.1 == (target.contains($0) ? isOn : $1.0) }) { return }
            restore(s.line, to: u)
            selections = selected
        }
    }

    /// The text a caret stands for. Nil when the caret was dealt with here, because there is no word to format.
    private mutating func rangeAtCaret(_ kind: InlineSpan.Kind, _ caret: Point) -> Range<Int>? {
        if let end = spans(caret.line).first(where: { $0.kind == kind && $0.close.lowerBound == caret.offset }) { // done typing bold text
            selections[0].start.offset = end.close.upperBound
            return nil
        }
        let word = word(caret.line, at: caret.offset)
        guard word.isEmpty else { return word }
        if let marked = textOfMarks(at: caret) {
            selections[0].start.offset = min(max(caret.offset, marked.lowerBound), marked.upperBound)
            return marked
        }
        let u = units(caret.line), d = Self.delimiter(kind)
        // An empty pair. `**|**` is one for bold but not for italic, and `***|***` is one for both.
        let run = u[..<caret.offset].reversed().prefix { $0 == d[0] }.count
        if run == u[caret.offset...].prefix(while: { $0 == d[0] }).count, kind == .emphasis ? run % 2 == 1 : run >= d.count {
            replace(caret.line, caret.offset - d.count..<caret.offset + d.count, with: [])
            selections[0].start.offset = caret.offset - d.count
        } else {
            replace(caret.line, caret.offset..<caret.offset, with: d + d)
            selections[0].start.offset = caret.offset + d.count
        }
        return nil
    }

    /// The next word for a caret at opening marks, as in `*|*bold**`, and the last one for closing marks.
    private func textOfMarks(at caret: Point) -> Range<Int>? {
        var found: [(content: Range<Int>, edge: Int)] = []
        for s in spans(caret.line) {
            if s.kind == .link || s.kind == .image { // new marks would break it
                if s.all.lowerBound < caret.offset, caret.offset < s.all.upperBound, !(s.content.lowerBound...s.content.upperBound).contains(caret.offset) { return s.all }
            } else if s.open.contains(caret.offset) || s.open.contains(caret.offset - 1) {
                found.append((s.content, s.content.lowerBound))
            } else if s.close.contains(caret.offset - 1) {
                found.append((s.content, s.content.upperBound))
            }
        }
        guard let innermost = found.min(by: { $0.content.count < $1.content.count }) else { return nil }
        let word = word(caret.line, at: innermost.edge)
        return word.isEmpty ? innermost.content : word
    }

    func isFormatted(_ s: Segment, _ kind: InlineSpan.Kind) -> Bool {
        let u = units(s.line), spans = spans(s.line)
        let text = balanced(s.range, spans, for: kind).filter { i in
            !u[i].isBlank && !spans.contains { $0.open.contains(i) || $0.close.contains(i) }
        }
        return !text.isEmpty && text.allSatisfy { i in spans.contains { $0.kind == kind && $0.content.contains(i) } }
    }

    /// Selects what a command really worked on, so that applying it again reverses it.
    private mutating func widen(_ s: Segment, to range: Range<Int>) {
        guard !selections[s.selection].isCaret, range != s.range else { return }
        if selections[s.selection].start.line == s.line { selections[s.selection].start.offset = min(selections[s.selection].start.offset, range.lowerBound) }
        if selections[s.selection].end.line == s.line { selections[s.selection].end.offset = max(selections[s.selection].end.offset, range.upperBound) }
    }

    /// Joins up with the same formatting next to the range, so that `**a** b` becomes `**a b**`.
    private mutating func add(_ kind: InlineSpan.Kind, _ s: Segment) -> Range<Int> {
        let u = units(s.line), spans = spans(s.line), range = balanced(s.range, spans, for: kind)
        widen(s, to: range)
        let joined = spans.filter { t in
            guard t.kind == kind else { return false }
            if t.all.overlaps(range) { return true }
            let gap = t.all.upperBound <= range.lowerBound ? t.all.upperBound..<range.lowerBound : range.upperBound..<t.all.lowerBound
            return u[gap].allSatisfy(\.isBlank)
        }
        let from = min(range.lowerBound, joined.map(\.all.lowerBound).min() ?? .max), to = max(range.upperBound, joined.map(\.all.upperBound).max() ?? 0)
        var open = joined.first.map { Units(u[$0.open]) } ?? Self.delimiter(kind), close = open
        if kind == .code {
            let content = (from..<to).filter { i in !joined.contains { $0.open.contains(i) || $0.close.contains(i) } }.map { u[$0] }
            let longest = content.split { $0 != 96 }.map(\.count).max() ?? 0
            let pad: Units = content.first == 96 || content.last == 96 ? [32] : []
            open = Units(repeating: 96, count: longest + 1) + pad
            close = pad + Units(repeating: 96, count: longest + 1)
        }
        var edits = joined.flatMap { [($0.open, Units()), ($0.close, Units())] }
        func put(_ new: Units, at offset: Int, over old: Range<Int>?) {
            if let old, Units(u[old]) == new { edits.removeAll { $0.0 == old } } else { edits.append((offset..<offset, new)) }
        }
        put(open, at: from, over: joined.first { $0.open.lowerBound == from }?.open)
        put(close, at: to, over: joined.first { $0.close.upperBound == to }?.close)
        apply(edits, to: s.line)
        return range
    }

    /// Leaves the same formatting on what surrounds the range, so that `**a b**` becomes `**a** b`.
    private mutating func remove(_ kind: InlineSpan.Kind, _ s: Segment) -> Range<Int> {
        let u = units(s.line), spans = spans(s.line)
        var range = balanced(s.range, spans, for: kind)
        let removed = spans.filter { $0.kind == kind && $0.all.overlaps(range) }
        for inner in spans where inner.kind != kind && inner.all.overlaps(range) && removed.contains(where: { $0.content.contains(inner.all) }) {
            range = min(range.lowerBound, inner.all.lowerBound)..<max(range.upperBound, inner.all.upperBound)
        }
        widen(s, to: range)
        var edits: [(Range<Int>, Units)] = []
        for t in removed {
            let left = u.trimmed(t.content.lowerBound..<max(t.content.lowerBound, range.lowerBound))
            let right = u.trimmed(min(t.content.upperBound, range.upperBound)..<t.content.upperBound)
            edits.append(left.isEmpty ? (t.open, []) : (left.upperBound..<left.upperBound, Units(u[t.close])))
            edits.append(right.isEmpty ? (t.close, []) : (right.lowerBound..<right.lowerBound, Units(u[t.open])))
        }
        apply(edits, to: s.line)
        return range
    }

    /// Edits in the line's current offsets. Where two start together, the insertion comes first in the text.
    private mutating func apply(_ edits: [(Range<Int>, Units)], to line: Int) {
        for (range, new) in edits.sorted(by: { ($0.0.lowerBound, $0.0.upperBound) < ($1.0.lowerBound, $1.0.upperBound) }).reversed() {
            replace(line, range, with: new)
        }
    }

    /// The links that a segment touches.
    func links(_ s: Segment) -> [InlineSpan] {
        spans(s.line).filter { $0.kind == .link && ($0.all.overlaps(s.range) || ($0.open.lowerBound < s.range.lowerBound && s.range.upperBound < $0.close.upperBound)) }
    }

    mutating func toggleLink() {
        var segments = segments()
        if selections.count == 1, selections[0].isCaret {
            let caret = selections[0].start
            guard canFormat(at: caret) else { return }
            segments = [Segment(selection: 0, line: caret.line, range: word(caret.line, at: caret.offset), cell: nil)]
        }
        let removing = segments.contains { !links($0).isEmpty }
        for s in segments.reversed() {
            let u = units(s.line)
            if removing {
                for link in links(s).reversed() {
                    // A link without text still has an address worth keeping.
                    let kept = link.content.isEmpty ? link.close.lowerBound + 2..<link.close.upperBound - 1 : link.content
                    replace(s.line, kept.upperBound..<link.close.upperBound, with: [])
                    replace(s.line, link.open.lowerBound..<kept.lowerBound, with: [])
                    if segments.count == 1 {
                        let start = Point(line: s.line, offset: link.open.lowerBound), end = Point(line: s.line, offset: link.open.lowerBound + kept.count)
                        selections[s.selection] = Selection(start: start, end: end, isCaret: kept.isEmpty)
                    }
                }
                continue
            }
            let range = s.range.isEmpty ? s.range : balanced(s.range, spans(s.line), for: .link)
            let isAddress = LinkAddress(String(decoding: u[range], as: UTF16.self)) != nil
            replace(s.line, range.upperBound..<range.upperBound, with: Units(isAddress ? ")" : "]()"))
            replace(s.line, range.lowerBound..<range.lowerBound, with: Units(isAddress ? "[](" : "["))
            if segments.count == 1 {
                let caret = Point(line: s.line, offset: isAddress || range.isEmpty ? range.lowerBound + 1 : range.upperBound + 3)
                selections[s.selection] = Selection(start: caret, end: caret, isCaret: true)
            }
        }
    }
}

/// Text that is a web or mail address and nothing else.
public struct LinkAddress: Sendable {
    /// Written so that nothing in it can end the link, or the table cell around it, early.
    let destination: Units
    /// Copied without `mailto:`.
    private(set) var isPlainMail = false

    /// Also takes me@example.com, as people copy it. Not icon@2x.png, which is a file.
    public init?(pasted text: String) {
        let mail = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isPlainMail(mail) else { self.init(text); return }
        self.init("mailto:" + mail)
        isPlainMail = true
    }

    static func isPlainMail(_ text: String) -> Bool {
        text.utf16.count < 255 && text.wholeMatch(of: /[A-Za-z0-9._+'\-]+@(?![0-9]x\.)(?:[A-Za-z0-9](?:[A-Za-z0-9\-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,}/) != nil
    }

    init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines), lower = text.prefix(8).lowercased()
        guard let scheme = ["https://", "http://", "mailto:"].first(where: lower.hasPrefix), text.count > scheme.count,
              !text.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }) else { return nil }
        var depth = 0, isBalanced = true
        for c in text.utf16 where c == 40 || c == 41 {
            depth += c == 40 ? 1 : -1
            if depth < 0 { isBalanced = false }
        }
        var escapes = ["<": "%3C", ">": "%3E", "|": "%7C", "\\": "%5C"]
        if !isBalanced || depth != 0 { escapes.merge(["(": "%28", ")": "%29"]) { $1 } }
        destination = Units(text.map { escapes[String($0)] ?? String($0) }.joined())
    }
}

extension Draft {
    /// Makes the selected text a link. With an address the caret goes behind the link, without one to where the
    /// address belongs. Nil where a link makes no sense: in code, in or around another link, in a tag or a link definition.
    public func linking(to address: LinkAddress? = nil) -> TextChange? {
        guard selections.count == 1, lines(selections[0]).count == 1, // a triple click also selects the newline
              case let segments = segments(), segments.count == 1, let s = segments.first else { return nil }
        let u = units(s.line), spans = spans(s.line), before = Units(u[..<s.range.lowerBound])
        let isTaken = spans.contains {
            switch $0.kind {
            case .link: $0.all.overlaps(s.range)
            case .image: $0.all.overlaps(s.range) && !s.range.contains($0.all)
            case .code: $0.all.contains(s.range) && $0.all != s.range
            default: false
            }
        }
        let next = s.range.upperBound < u.count ? u[s.range.upperBound] : 32
        let body = head(s.line).body, text = String(decoding: u[s.range], as: UTF16.self).trimmingCharacters(in: ["<", ">"])
        let finishesLink = next == 40 || next == 91 || (next == 58 && s.range.lowerBound == body)
        guard address == nil ? !finishesLink : LinkAddress(text) == nil, address?.isPlainMail != true || !LinkAddress.isPlainMail(text), !isTaken,
              !before.ends(with: Units("=")), !before.ends(with: Units("=\"")), !before.ends(with: Units("='")),
              !(before[before.trimmed(body..<before.count)].ends(with: Units("]:")) && before[body] == 91 && before[body + 1] != 94) // [^1]: holds text
        else { return nil }

        let range = balanced(s.range, spans, for: .link)
        var draft = self
        draft.replace(s.line, range.upperBound..<range.upperBound, with: Units("](") + (address?.destination ?? []) + Units(")"))
        draft.replace(s.line, range.lowerBound..<range.lowerBound, with: Units("["))
        guard let link = draft.spans(s.line).first(where: { $0.kind == .link && $0.open.lowerBound == range.lowerBound }),
              link.content.count == range.count else { return nil } // such as a lone bracket in the text
        let caret = Point(line: s.line, offset: address == nil ? link.close.upperBound - 1 : link.close.upperBound)
        draft.selections = [Selection(start: caret, end: caret, isCaret: true)]
        return draft.change()
    }
}

private extension Collection where Element == UInt16 {
    func ends(with other: Units) -> Bool { suffix(other.count).elementsEqual(other) }
}
