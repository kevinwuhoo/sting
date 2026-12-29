import Foundation
import SourceHighlighting

/// Bold, italic, struck or code text, a link or an image, with where its delimiters are.
struct InlineSpan: Equatable {
    /// `verbatim` is a footnote's number, an address in angle brackets, or a tag, which is all delimiter.
    enum Kind { case strong, emphasis, strikethrough, code, link, image, verbatim }
    var kind: Kind
    var open: Range<Int>, close: Range<Int>
    var all: Range<Int> { open.lowerBound..<close.upperBound }
    var content: Range<Int> { open.upperBound..<close.lowerBound }

    private static func isTag(_ text: String) -> Bool {
        text.wholeMatch(of: /<(?:\/[A-Za-z][A-Za-z0-9\-]*\s*|[A-Za-z][A-Za-z0-9\-]*(?:\s+[A-Za-z_:][A-Za-z0-9_.:\-]*(?:\s*=\s*(?:[^\s"'=<>`]+|'[^']*'|"[^"]*"))?)*\s*\/?|!--.*--)>/) != nil
    }

    /// The formatting in the text of a paragraph, following cmark-gfm's rules for which delimiters pair up. A line break counts as a blank.
    static func find(in u: Units) -> [InlineSpan] {
        struct Run { var range: Range<Int>, char: UInt16, count: Int, canOpen: Bool, canClose: Bool }
        var spans: [InlineSpan] = [], runs: [Run] = [], brackets: [(at: Int, runs: Int, isImage: Bool, isActive: Bool)] = []
        var ticks: [Int: Int] = [:], hasSearched = false

        func runEnd(_ i: Int) -> Int { u[i...].firstIndex { $0 != u[i] } ?? u.count }
        func run(_ range: Range<Int>) -> Run {
            // Like cmark-gfm, look past tildes for what is next to the run.
            let before = u[..<range.lowerBound].last { $0 != 126 } ?? 32, after = u[range.upperBound...].first { $0 != 126 } ?? 32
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
        /// The end of `(address "title")`.
        func destinationEnd(_ paren: Int) -> Int? {
            var i = paren + 1, depth = 0
            func skipBlanks() { while i < u.count, u[i].isBlank { i += 1 } }
            /// To the next one that has no backslash.
            func skip(to close: UInt16, without other: UInt16? = nil) -> Bool {
                while i < u.count, u[i] != close {
                    if u[i] == other { return false }
                    i += u[i] == 92 ? 2 : 1
                }
                i += 1
                return i <= u.count
            }
            skipBlanks()
            if i < u.count, u[i] == 60 {
                i += 1
                guard skip(to: 62, without: 60) else { return nil }
            } else {
                while i < u.count, !u[i].isBlank, u[i] != 41 || depth > 0 {
                    if u[i] == 40 { depth += 1 } else if u[i] == 41 { depth -= 1 }
                    i += u[i] == 92 && i + 1 < u.count && u[i + 1].isPunctuation ? 2 : 1
                }
            }
            let end = i
            skipBlanks()
            if i > end, i < u.count, [34, 39, 40].contains(u[i]) {
                let open = u[i]
                i += 1
                guard skip(to: open == 40 ? 41 : open, without: open == 40 ? 40 : nil) else { return nil }
                skipBlanks()
            }
            return i < u.count && u[i] == 41 ? i + 1 : nil
        }

        /// A tag or address in angle brackets. Of no more than 1,000 units, because every `<` leads here.
        func verbatim(_ i: Int) -> InlineSpan? {
            guard i + 1 < u.count, u[i + 1] == 47 || u[i + 1] == 33 || u[i + 1].isWord else { return nil }
            var end = i + 1
            while let next = u[end..<min(u.count, i + 1_000)].firstIndex(of: 62) {
                end = next + 1
                let text = String(decoding: u[i..<end], as: UTF16.self)
                if text.wholeMatch(of: /<(?:[A-Za-z][A-Za-z0-9+.\-]{1,31}:[^\s<>]*|[^\s<>@\\]+@[A-Za-z0-9.\-]+)>/) != nil { return InlineSpan(kind: .verbatim, open: i..<i + 1, close: next..<end) }
                if isTag(text) { return InlineSpan(kind: .verbatim, open: i..<end, close: end..<end) }
                if !text.hasPrefix("<!"), !text.contains(where: { $0 == "\"" || $0 == "'" }) { return nil } // only quotes can hold a >
            }
            return nil
        }

        /// The next run of as many backticks. Once a search has failed, cmark-gfm goes by where it last saw a run of each length,
        /// and so can miss some.
        func closingTicks(_ open: Int, _ count: Int) -> Range<Int>? {
            if hasSearched, ticks[count] ?? 0 <= open { return nil }
            var end = open
            while let next = u[end...].firstIndex(of: 96) {
                end = runEnd(next)
                ticks[end - next] = next
                if end - next == count { return next..<end }
            }
            hasSearched = true
            return nil
        }

        var i = 0
        while i < u.count {
            switch u[i] {
            case 92: i += 2
            case 60:
                guard let span = verbatim(i) else { i += 1; continue }
                spans.append(span)
                i = span.close.upperBound
            case 96:
                let open = runEnd(i)
                guard let close = closingTicks(open, open - i) else { i = open; continue }
                // Blanks that only keep the content's own backticks apart from ours belong to the delimiters.
                let isPadded = close.lowerBound - open > 2 && u[open] == 32 && u[close.lowerBound - 1] == 32 && (u[open + 1] == 96 || u[close.lowerBound - 2] == 96)
                spans.append(InlineSpan(kind: .code, open: i..<open + (isPadded ? 1 : 0), close: close.lowerBound - (isPadded ? 1 : 0)..<close.upperBound))
                i = close.upperBound
            case 42, 95, 126:
                let end = runEnd(i)
                if u[i] != 126 || end - i < 3 { runs.append(run(i..<end)) }
                i = end
            case 91 where i + 2 < u.count && u[i + 1] == 94: // a footnote's number
                let end = u[(i + 2)...].firstIndex { $0 == 93 || $0 == 91 || $0.isBlank } ?? i + 2
                guard end > i + 2, end < u.count, u[end] == 93, end + 1 == u.count || u[end + 1] != 40 else { fallthrough }
                spans.append(InlineSpan(kind: .verbatim, open: i..<i + 2, close: end..<end + 1))
                i = end + 1
            case 91:
                brackets.append((i, runs.count, i > 0 && u[i - 1] == 33 && !Prose.endsInBackslash(u[..<(i - 1)]), true))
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
    struct Segment { var selection: Int, line: Int, range: Range<Int> }

    /// The selected text of each line outside of code, without markers, headings' number signs and blanks at the ends.
    func segments() -> [Segment] {
        guard selections.contains(where: { !$0.isCaret }) else { return [] }
        let code = blocks().code
        return selections.indices.flatMap { i -> [Segment] in
            let s = selections[i]
            guard !s.isCaret else { return [] }
            return lines(s).compactMap { line in
                guard index.isProse(line), !code.contains(line) else { return nil }
                let u = units(line), start = heading(line).level > 0 ? heading(line).mark.upperBound : head(line).body
                let range = u.trimmed(max(start, line == s.start.line ? s.start.offset : 0)..<(line == s.end.line ? s.end.offset : u.count))
                return range.isEmpty ? nil : Segment(selection: i, line: line, range: range)
            }
        }
    }

    /// The selected text in one paragraph, heading or table cell. The range is in the paragraph's text.
    struct Passage { var selection: Int, paragraph: Paragraph, range: Range<Int> }

    func passages() -> [Passage] {
        guard selections.contains(where: { !$0.isCaret }) else { return [] }
        let blocks = blocks()
        var all: [Passage] = [], text: [Passage] = []
        for i in selections.indices where !selections[i].isCaret {
            for p in paragraphs(lines(selections[i]), blocks) {
                let prose = prose(p)
                guard let range = selected(selections[i], in: p, prose) else { continue }
                all.append(Passage(selection: i, paragraph: p, range: range))
                if range.contains(where: { !prose.units[$0].isBlank && !prose.looks[$0].contains(.mark) }) { text.append(all.last!) }
            }
        }
        return text.isEmpty ? all : text // a selection that ends among the marks of the next paragraph does not mean that one
    }

    fileprivate static func delimiter(_ kind: InlineSpan.Kind) -> Units {
        switch kind { case .strong: Units("**"); case .emphasis: Units("*"); case .strikethrough: Units("~~"); default: Units("`") }
    }

    /// The first span of some kinds that a place is inside of, and the place in the paragraph's text.
    func span(at place: Point, _ blocks: Blocks, where isWanted: (InlineSpan.Kind) -> Bool) -> (span: InlineSpan, at: Int)? {
        guard let p = paragraph(at: place, blocks), let start = p.starts.dropFirst(place.line - p.first).first else { return nil }
        let prose = prose(p), at = prose.lineStarts[place.line - p.first] + place.offset - start
        return prose.spans.first { isWanted($0.kind) && $0.all.lowerBound < at && at < $0.all.upperBound }.map { ($0, at) }
    }

    /// The paragraph around a caret where formatting makes sense, and the caret's place in its text.
    private func formattable(at caret: Point) -> (paragraph: Paragraph, caret: Int)? {
        guard index.isProse(caret.line), !(head(caret.line).isRule && units(caret.line).contains(45)) else { return nil }
        // An empty pair alone on its line, as in `~~|~~`, looks like the start of a code block but has to come off again.
        if isInnerCode(caret.line) {
            let u = units(caret.line), before = u[min(head(caret.line).body, caret.offset)..<caret.offset]
            guard !before.isEmpty, before.elementsEqual(u[caret.offset...]), before.allSatisfy({ $0 == 126 || $0 == 96 }), caret.line == 0 || !isInnerCode(caret.line - 1) else { return nil }
        }
        guard let p = paragraph(at: caret, blocks()), !p.isCut else { return nil }
        let line = caret.line - p.first
        return caret.offset < p.starts[line] ? nil : (p, prose(p).lineStarts[line] + caret.offset - p.starts[line])
    }

    /// Adds formatting to each line on its own, but takes it off or joins it up across lines.
    ///
    /// A paragraph that goes on beyond `paragraphLimit` stays as it is.
    mutating func toggle(_ kind: InlineSpan.Kind) {
        var passages = passages().filter { !$0.paragraph.isCut }
        if selections.count == 1, selections[0].isCaret {
            guard let (p, caret) = formattable(at: selections[0].start), let range = rangeAtCaret(kind, caret, p) else { return }
            passages = [Passage(selection: 0, paragraph: p, range: range)]
        }
        let isOn = passages.allSatisfy { prose($0.paragraph).isFormatted($0.range, kind) }
        // Where no more of the text can have the format, as in `**a** *`, the lines that have it lose it, or there would be no way back.
        if isOn || !set(kind, true, passages) { _ = set(kind, false, passages, wholly: isOn) }
    }

    /// Whether anything changed.
    private mutating func set(_ kind: InlineSpan.Kind, _ isOn: Bool, _ passages: [Passage], wholly: Bool = true) -> Bool {
        var hasChanged = false
        // From the end, so that earlier passages stay where they are.
        for s in passages.reversed() {
            let prose = prose(s.paragraph)
            // Another selection in the same paragraph can have moved this one.
            let range = selections[s.selection].isCaret ? s.range : selected(selections[s.selection], in: s.paragraph, prose) ?? s.range
            let ranges = !isOn && wholly ? [range] : prose.joined(prose.parts(of: range).filter { prose.isFormatted($0, kind) != isOn }, kind)
            set(kind, isOn, ranges, s)
            if self.prose(s.paragraph).units != prose.units { hasChanged = true }
        }
        return hasChanged
    }

    /// Adds or removes formatting so that GFM sees exactly that change.
    ///
    /// GFM does not accept delimiters between a word and punctuation, as in `a**.**b`. There the range grows to the
    /// words around it. If nothing helps, the text stays as it is rather than showing stray stars in the preview.
    private mutating func set(_ kind: InlineSpan.Kind, _ isOn: Bool, _ ranges: [Range<Int>], _ s: Passage) {
        guard !ranges.isEmpty else { return }
        let prose = prose(s.paragraph), u = prose.units
        if change(kind, isOn, ranges, s, prose) { return }
        guard ranges.count == 1 else { // all at once is much faster, but one that fails must not hold up the others
            set(kind, isOn, Array(ranges[(ranges.count / 2)...]), s)
            set(kind, isOn, Array(ranges[..<(ranges.count / 2)]), s)
            return
        }
        let range = prose.balanced(ranges[0], for: kind)
        func grown(over isPart: (Int) -> Bool) -> Range<Int> {
            var (a, b) = (range.lowerBound, range.upperBound)
            while a > 0, isPart(a - 1) { a -= 1 }
            while b < u.count, isPart(b) { b += 1 }
            return prose.withoutBreak(prose.withEscapes(a..<b))
        }
        // Underscores in place of stars help where stars meet, as in `**a*b***`.
        let toWords = grown { !u[$0].isBlank && !u[$0].isPunctuation }, toMarks = grown { !u[$0].isBlank && !prose.looks[$0].contains(.mark) }, toBlanks = grown { !u[$0].isBlank }
        for range in [ranges[0], toWords, toMarks, toBlanks] {
            if change(kind, isOn, [range], s, prose) { return }
            if kind == .strong || kind == .emphasis, change(kind, isOn, [range], s, prose, swapsMarks: true) { return }
        }
    }

    /// False when the preview would show anything but the change, and then nothing is done.
    private mutating func change(_ kind: InlineSpan.Kind, _ isOn: Bool, _ ranges: [Range<Int>], _ s: Passage, _ prose: Prose, swapsMarks: Bool = false) -> Bool {
        var targets: [Range<Int>] = [], edits: [Prose.Edit] = []
        for range in ranges {
            let step = isOn ? prose.adding(kind, range, swapsMarks) : prose.removing(kind, range, swapsMarks)
            targets.append(step.target)
            edits += step.edits.sorted { a, b in (a.range.lowerBound, a.range.upperBound) < (b.range.lowerBound, b.range.upperBound) }
        }
        let new = prose.edited(edits)
        guard prose.keepsLooks(in: new, except: kind, isOn, in: targets), let empty = emptied(s.paragraph, prose, new.prose) else { return false }
        for range in ranges + targets { widen(s, to: range, prose) }
        apply(edits, to: s.paragraph, prose)
        removeEmptied(empty, s.paragraph)
        return true
    }

    /// The lines that held nothing but delimiters, and would end the paragraph when they are empty.
    /// Nil when a line would turn into something else, such as a rule or the start of a code block.
    private func emptied(_ p: Paragraph, _ old: Prose, _ new: Prose) -> [Int]? {
        func breaks(_ text: ArraySlice<UInt16>, _ line: Int) -> Bool {
            guard let c = text.first, [42, 45, 61, 95, 96, 126].contains(c) else { return false }
            let bare = text.filter { !$0.isBlank }, isSame = bare.allSatisfy { $0 == c }
            return Self.startsFence(text) || (isSame && (c == 61 || c == 45) && line > 0) || (isSame && [42, 45, 95].contains(c) && bare.count > 2)
        }
        var empty: [Int] = []
        for line in p.starts.indices {
            let was = old.units[old.units.trimmed(old.text(ofLine: line))], now = new.units[new.units.trimmed(new.text(ofLine: line))]
            if breaks(now, line), !breaks(was, line) { return nil }
            guard now.isEmpty, !was.isEmpty, p.starts.count > 1 else { continue }
            if line == 0 { // then the paragraph has to start with the next line
                let next = head(p.first + 1)
                guard head(p.first).marker == nil, heading(p.first).level == 0, next.marker == nil, !next.startsBlock, next.column < 4 else { return nil }
            }
            empty.append(p.first + line)
        }
        return empty
    }

    private mutating func removeEmptied(_ lines: [Int], _ p: Paragraph) {
        for line in lines {
            let blanks = units(line)[p.starts[line - p.first]...]
            if blanks.count > 1, line > p.first { replace(line - 1, units(line - 1).count..<units(line - 1).count, with: Units(blanks)) } // they make a line break
            remove(line)
        }
    }

    /// The text a caret stands for. Nil when the caret was dealt with here, because there is no word to format.
    private mutating func rangeAtCaret(_ kind: InlineSpan.Kind, _ caret: Int, _ p: Paragraph) -> Range<Int>? {
        let prose = prose(p), u = prose.units
        if Prose.endsInBackslash(u[..<caret]) { // which would make a mark behind it text
            selections[0].start = point(caret - 1, p, prose)
            return rangeAtCaret(kind, caret - 1, p)
        }
        if let end = prose.spans.first(where: { $0.kind == kind && $0.close.lowerBound == caret }) { // done typing bold text
            selections[0].start = point(end.close.upperBound, p, prose)
            return nil
        }
        let word = prose.word(at: caret)
        guard word.isEmpty else { return word }
        if let marked = prose.textOfMarks(at: caret) {
            selections[0].start = point(min(max(caret, marked.lowerBound), marked.upperBound), p, prose)
            return marked
        }
        let d = Self.delimiter(kind), at = selections[0].start
        // An empty pair. `**|**` is one for bold but not for italic, and `***|***` is one for both.
        let run = u[..<caret].reversed().prefix { $0 == d[0] }.count
        if run == u[caret...].prefix(while: { $0 == d[0] }).count, kind == .emphasis ? run % 2 == 1 : run >= d.count {
            replace(at.line, at.offset - d.count..<at.offset + d.count, with: [])
            selections[0].start.offset = at.offset - d.count
        } else {
            replace(at.line, at.offset..<at.offset, with: d + d)
            selections[0].start.offset = at.offset + d.count
        }
        return nil
    }

    /// Selects what a command really worked on, so that applying it again reverses it.
    private mutating func widen(_ s: Passage, to range: Range<Int>, _ prose: Prose) {
        guard !selections[s.selection].isCaret else { return }
        let start = point(range.lowerBound, s.paragraph, prose), end = point(range.upperBound, s.paragraph, prose)
        if (start.line, start.offset) < (selections[s.selection].start.line, selections[s.selection].start.offset) { selections[s.selection].start = start }
        if (end.line, end.offset) > (selections[s.selection].end.line, selections[s.selection].end.offset) { selections[s.selection].end = end }
    }

    /// Makes the selected text of each paragraph one link, or takes the links in it off.
    mutating func toggleLink() {
        var passages = passages().filter { !$0.paragraph.isCut }
        if selections.count == 1, selections[0].isCaret {
            guard let (p, caret) = formattable(at: selections[0].start) else { return }
            passages = [Passage(selection: 0, paragraph: p, range: prose(p).word(at: caret))]
        }
        let removing = passages.contains { !prose($0.paragraph).links(at: $0.range).isEmpty }
        for s in passages.reversed() {
            let whole = prose(s.paragraph)
            let ranges = removing ? whole.links(at: s.range).map(\.all) : linkable(s.range, whole)
            for range in ranges.reversed() {
                let prose = prose(s.paragraph), isOnly = passages.count == 1 && ranges.count == 1
                if removing {
                    guard let link = prose.spans.first(where: { $0.kind == .link && $0.all == range }) else { continue }
                    // A link without text still has an address worth keeping.
                    let kept = link.content.isEmpty ? link.close.lowerBound + 2..<link.close.upperBound - 1 : link.content
                    let edits: [Prose.Edit] = [(link.open.lowerBound..<kept.lowerBound, []), (kept.upperBound..<link.close.upperBound, [])]
                    let new = prose.edited(edits)
                    guard link.content.isEmpty || prose.keepsLooks(in: new, except: .link, false, in: [link.content]), let empty = emptied(s.paragraph, prose, new.prose) else { continue }
                    if isOnly {
                        selections[s.selection] = Selection(start: point(kept.lowerBound, s.paragraph, prose), end: point(kept.upperBound, s.paragraph, prose), isCaret: kept.isEmpty)
                    }
                    apply(edits, to: s.paragraph, prose)
                    removeEmptied(empty, s.paragraph)
                    continue
                }
                let range = range.isEmpty ? range : prose.balanced(range, for: .link)
                let isAddress = LinkAddress(String(decoding: prose.units[range], as: UTF16.self)) != nil
                let edits: [Prose.Edit] = [(range.lowerBound..<range.lowerBound, Units(isAddress ? "[](" : "[")), (range.upperBound..<range.upperBound, Units(isAddress ? ")" : "]()"))]
                let new = prose.edited(edits)
                guard isAddress || range.isEmpty || prose.keepsLooks(in: new, except: .link, true, in: [range]) else { continue }
                apply(edits, to: s.paragraph, prose)
                if isOnly {
                    let caret = point(isAddress || range.isEmpty ? range.lowerBound + 1 : range.upperBound + 3, s.paragraph, new.prose)
                    selections[s.selection] = Selection(start: caret, end: caret, isCaret: true)
                }
            }
        }
    }
}

private extension Draft {
    /// All of the range, but line by line where a line is an address, which gets a link of its own.
    func linkable(_ range: Range<Int>, _ prose: Prose) -> [Range<Int>] {
        let parts = range.isEmpty ? [] : prose.parts(of: range)
        return parts.contains { LinkAddress(String(decoding: prose.units[$0], as: UTF16.self)) != nil } ? prose.joined(parts, .link) : [range]
    }
}

extension Prose {
    func word(at offset: Int) -> Range<Int> {
        var a = offset, b = offset
        while a > 0, units[a - 1].isWord { a -= 1 }
        while b < units.count, units[b].isWord { b += 1 }
        return a..<b
    }

    /// Grows a range until no other formatting is cut in half, because delimiters that cross do not work.
    func balanced(_ range: Range<Int>, for kind: InlineSpan.Kind) -> Range<Int> {
        var range = range, grew = true
        while grew {
            grew = false
            for s in spans where s.kind != kind && s.all.overlaps(range) && !range.contains(s.all) {
                if s.content.contains(range), s.kind != .code, s.kind != .image, s.kind != .verbatim { continue }
                range = min(range.lowerBound, s.all.lowerBound)..<max(range.upperBound, s.all.upperBound)
                grew = true
            }
        }
        return range
    }

    /// The next word for a caret at opening marks, as in `*|*bold**`, and the last one for closing marks.
    func textOfMarks(at caret: Int) -> Range<Int>? {
        var found: [(content: Range<Int>, edge: Int)] = []
        for s in spans {
            if s.kind == .link || s.kind == .image || s.kind == .verbatim { // new marks would break it
                if s.all.lowerBound < caret, caret < s.all.upperBound, s.kind == .verbatim || !(s.content.lowerBound...s.content.upperBound).contains(caret) { return s.all }
            } else if s.open.contains(caret) || s.open.contains(caret - 1) {
                found.append((s.content, s.content.lowerBound))
            } else if s.close.contains(caret - 1) {
                found.append((s.content, s.content.upperBound))
            }
        }
        guard let innermost = found.min(by: { $0.content.count < $1.content.count }) else { return nil }
        let word = word(at: innermost.edge)
        guard word.isEmpty else { return word }
        return (innermost.edge == innermost.content.lowerBound ? parts(of: innermost.content).first : parts(of: innermost.content).last) ?? innermost.content
    }

    func isFormatted(_ range: Range<Int>, _ kind: InlineSpan.Kind) -> Bool {
        let text = balanced(range, for: kind).lazy.filter { !units[$0].isBlank && !looks[$0].contains(.mark) }
        return !text.isEmpty && text.allSatisfy { looks[$0].contains(Look(kind)) }
    }

    /// The links that a range touches.
    func links(at range: Range<Int>) -> [InlineSpan] {
        spans.filter { $0.kind == .link && ($0.all.overlaps(range) || ($0.open.lowerBound < range.lowerBound && range.upperBound < $0.close.upperBound)) }.sorted { $0.open.lowerBound < $1.open.lowerBound }
    }

    /// What formatting a range covers, with the same formatting that it joins up with, so that `**a** b` becomes `**a b**`.
    /// Not across a line break.
    private func reach(_ range: Range<Int>, _ kind: InlineSpan.Kind) -> (all: Range<Int>, target: Range<Int>, joined: [InlineSpan]) {
        let target = balanced(range, for: kind)
        let joined = spans.filter { t in
            guard t.kind == kind else { return false }
            if t.all.overlaps(target) { return true }
            guard kind != .link else { return false }
            let gap = t.all.upperBound <= target.lowerBound ? t.all.upperBound..<target.lowerBound : target.upperBound..<t.all.lowerBound
            return units[gap].allSatisfy(\.isBlank) && line(at: gap.lowerBound) == line(at: gap.upperBound)
        }
        let from = min(target.lowerBound, joined.map(\.all.lowerBound).min() ?? .max), to = max(target.upperBound, joined.map(\.all.upperBound).max() ?? 0)
        return (from..<to, target, joined)
    }

    /// The ranges, but one in place of those that have to share a pair of delimiters, because other formatting goes from one to the next.
    func joined(_ ranges: [Range<Int>], _ kind: InlineSpan.Kind) -> [Range<Int>] {
        var found: [(range: Range<Int>, all: Range<Int>)] = []
        for range in ranges {
            var new = (range: range, all: reach(range, kind).all)
            while let last = found.last, last.all.upperBound > new.all.lowerBound {
                found.removeLast()
                let range = min(last.range.lowerBound, new.range.lowerBound)..<max(last.range.upperBound, new.range.upperBound)
                new = (range, reach(range, kind).all)
            }
            found.append(new)
        }
        return found.map(\.range)
    }

    /// Stars for underscores and the other way round.
    private static func swapped(_ mark: Units) -> Units { mark.map { $0 == 42 ? 95 : $0 == 95 ? 42 : $0 } }

    func adding(_ kind: InlineSpan.Kind, _ range: Range<Int>, _ swapsMarks: Bool) -> (target: Range<Int>, edits: [Edit]) {
        let u = units, (all, target, joined) = reach(range, kind)
        var open = joined.first.map { Units(u[$0.open]) } ?? Draft.delimiter(kind)
        if swapsMarks { open = Self.swapped(open) }
        var close = open
        if kind == .code {
            let content = all.filter { i in !joined.contains { $0.open.contains(i) || $0.close.contains(i) } }.map { u[$0] }
            let longest = content.split { $0 != 96 }.map(\.count).max() ?? 0
            let pad: Units = content.first == 96 || content.last == 96 ? [32] : []
            open = Units(repeating: 96, count: longest + 1) + pad
            close = pad + Units(repeating: 96, count: longest + 1)
        }
        var edits: [Edit] = joined.flatMap { [($0.open, Units()), ($0.close, Units())] }
        func put(_ new: Units, at offset: Int, over old: Range<Int>?) {
            if let old, Units(u[old]) == new { edits.removeAll { $0.range == old } } else { edits.append((offset..<offset, new)) }
        }
        put(open, at: all.lowerBound, over: joined.first { $0.open.lowerBound == all.lowerBound }?.open)
        put(close, at: all.upperBound, over: joined.first { $0.close.upperBound == all.upperBound }?.close)
        return (target, edits)
    }

    /// Leaves the same formatting on what surrounds the range, so that `**a b**` becomes `**a** b`.
    func removing(_ kind: InlineSpan.Kind, _ range: Range<Int>, _ swapsMarks: Bool) -> (target: Range<Int>, edits: [Edit]) {
        let u = units
        var range = balanced(range, for: kind)
        let removed = spans.filter { $0.kind == kind && $0.all.overlaps(range) }
        for inner in spans where inner.kind != kind && inner.all.overlaps(range) && removed.contains(where: { $0.content.contains(inner.all) }) {
            range = min(range.lowerBound, inner.all.lowerBound)..<max(range.upperBound, inner.all.upperBound)
        }
        var edits: [Edit] = []
        for t in removed {
            let left = withoutBreak(u.trimmed(t.content.lowerBound..<max(t.content.lowerBound, range.lowerBound)))
            let right = u.trimmed(min(t.content.upperBound, range.upperBound)..<t.content.upperBound)
            // Of formatting inside of the same formatting, as in `*a *b* c*`, one is enough for the rest.
            func hasOwn(_ rest: Range<Int>) -> Bool { spans.contains { $0.kind == kind && t.content.contains($0.all) && $0.all.contains(rest) && !$0.all.overlaps(range) } }
            let isInner = removed.contains { $0.content.contains(t.all) }, mark = Units(u[t.open]), new = swapsMarks ? Self.swapped(mark) : mark
            let keepsLeft = !isInner && !left.isEmpty && !hasOwn(left), keepsRight = !isInner && !right.isEmpty && !hasOwn(right)
            if !keepsLeft || new != mark { edits.append((t.open, keepsLeft ? new : [])) }
            if keepsLeft { edits.append((left.upperBound..<left.upperBound, kind == .code ? Units(u[t.close]) : new)) }
            if keepsRight { edits.append((right.lowerBound..<right.lowerBound, new)) }
            if !keepsRight || new != mark { edits.append((t.close, keepsRight ? new : [])) }
        }
        return (range, edits)
    }

    /// Whether the text looks the same after an edit but for one kind of formatting, which the targets have or have no longer.
    /// Marks inside code are text, so there the text may change.
    func keepsLooks(in new: (prose: Prose, origins: [Int]), except kind: InlineSpan.Kind, _ isOn: Bool, in targets: [Range<Int>]) -> Bool {
        var isTarget = [Bool](repeating: false, count: units.count)
        for target in targets { for i in target { isTarget[i] = true } }
        for (i, origin) in new.origins.enumerated() where !new.prose.units[i].isBlank {
            let look = new.prose.looks[i], isMark = look.contains(.mark)
            guard origin >= 0 else {
                if !isMark { return false }
                continue
            }
            if kind == .code, isTarget[origin] {
                if isOn, isMark ? !looks[origin].contains(.mark) : !look.contains(Look(.code)) { return false }
                continue
            }
            guard isMark == looks[origin].contains(.mark) else { return false }
            if isMark { continue }
            var want = looks[origin]
            if isTarget[origin] { if isOn { want.insert(Look(kind)) } else { want.remove(Look(kind)) } }
            if look != want { return false }
        }
        return true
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
    /// address belongs. The text can go on over line breaks, but not into another paragraph, item or cell.
    /// Nil where a link makes no sense: in code, in or around another link, in a tag or a link definition.
    public func linking(to address: LinkAddress? = nil) -> TextChange? {
        guard selections.count == 1, lines(selections[0]).count <= Self.paragraphLimit, case let passages = passages(), passages.count == 1, let s = passages.first, !s.paragraph.isCut,
              lines(selections[0]).allSatisfy({ s.paragraph.lines.contains($0) || head($0).isBlank }) else { return nil }
        let prose = prose(s.paragraph), u = prose.units, spans = prose.spans, before = Units(u[..<s.range.lowerBound])
        let isTaken = spans.contains {
            switch $0.kind {
            case .link: $0.all.overlaps(s.range)
            case .image, .verbatim: $0.all.overlaps(s.range) && !s.range.contains($0.all)
            case .code: $0.all.contains(s.range) && $0.all != s.range
            default: false
            }
        }
        let next = s.range.upperBound < u.count ? u[s.range.upperBound] : 32
        let text = String(decoding: u[s.range], as: UTF16.self).trimmingCharacters(in: ["<", ">"])
        let finishesLink = next == 40 || next == 91 || (next == 58 && s.range.lowerBound == 0)
        guard address == nil ? !finishesLink : LinkAddress(text) == nil, address?.isPlainMail != true || !LinkAddress.isPlainMail(text), !isTaken,
              !before.ends(with: Units("=")), !before.ends(with: Units("=\"")), !before.ends(with: Units("='")),
              !(before[before.trimmed(0..<before.count)].ends(with: Units("]:")) && before[0] == 91 && before[1] != 94) // [^1]: holds text
        else { return nil }

        let range = prose.balanced(s.range, for: .link)
        let edits: [Prose.Edit] = [(range.lowerBound..<range.lowerBound, Units("[")), (range.upperBound..<range.upperBound, Units("](") + (address?.destination ?? []) + Units(")"))]
        let new = prose.edited(edits).prose
        guard let link = new.spans.first(where: { $0.kind == .link && $0.open.lowerBound == range.lowerBound }),
              link.content.count == range.count else { return nil } // such as a lone bracket in the text
        var draft = self
        draft.apply(edits, to: s.paragraph, prose)
        let caret = point(address == nil ? link.close.upperBound - 1 : link.close.upperBound, s.paragraph, new)
        draft.selections = [Selection(start: caret, end: caret, isCaret: true)]
        return draft.change()
    }
}

private extension Collection where Element == UInt16 {
    func ends(with other: Units) -> Bool { suffix(other.count).elementsEqual(other) }
}
