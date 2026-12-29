import AppKit
import MarkdownCore
import TestCorpus
import Testing
@testable import AppCore
@testable import SourceEditing

/// Bold and the like in text that goes on over line breaks.
@MainActor @Suite(.serialized) struct FormatAcrossLinesTests {
    /// Formatting that goes on over line breaks, and what the same command makes of it when it is used again.
    @Test(arguments: [
        ("**one\n‹two›**", Format.bold, "**one**\n‹two›", "**one**\n**‹two›**"), ("**‹one\ntwo›**", .bold, "‹one\ntwo›", "**‹one**\n**two›**"),
        ("**one\nt‹w›o\nthree**", .bold, "**one\nt**‹w›**o\nthree**", "**one\ntwo\nthree**"), ("**a b‹\nc› d**", .bold, "**a b**‹\nc› **d**", "**a b**‹\n**c› d**"),
        ("**a|\nb**", .bold, "a|\n**b**", "**a**|\n**b**"), ("~~a\n|b\nc~~", .strikethrough, "~~a~~\n|b\n~~c~~", "~~a~~\n~~|b~~\n~~c~~"), ("*a\nb|* c", .italic, "*a\nb*| c", nil),
        // Plain text gets marks on each line.
        ("‹one\ntwo›", .bold, "**‹one**\n**two›**", "‹one\ntwo›"), ("‹one  \ntwo\\\nthree›", .italic, "*‹one*  \n*two*\\\n*three›*", "‹one  \ntwo\\\nthree›"),
        // More of the same, and other formatting that is in the way.
        ("**a\nb** ‹c›", .bold, "**a\nb ‹c›**", nil), ("‹a **b\nc** d›", .bold, "**‹a b\nc d›**", "‹a b\nc d›"), ("‹a *b\nc* d›", .bold, "**‹a *b\nc* d›**", "‹a *b\nc* d›"),
        ("*a\n‹b* c›", .bold, "**‹*a\nb* c›**", "‹*a\nb* c›"), ("*a\n‹b›\nc*", .bold, "*a\n**‹b›**\nc*", "*a\n‹b›\nc*"), ("***a\n‹b›***", .italic, "‹**a\nb**›", nil),
        // Quotes, list items, and text that goes on without their marks.
        ("> **a\n> ‹b›**", .bold, "> **a**\n> ‹b›", "> **a**\n> **‹b›**"), ("- **a\n  ‹b›**\n- c", .bold, "- **a**\n  ‹b›\n- c", nil), ("> **a\n‹b›**", .bold, "> **a**\n‹b›", nil),
        ("1. x\n\n   *a\n   ‹b›*", .italic, "1. x\n\n   *a*\n   ‹b›", nil), ("- > **a\n  > ‹b›**", .bold, "- > **a**\n  > ‹b›", nil), ("- [ ] **a\n‹b›**", .bold, "- [ ] **a**\n‹b›", nil),
        ("a\n**b\n2. ‹c›**", .bold, "a\n**b\n2.** ‹c›", nil), ("**a\nb ‹c›**\n===", .bold, "**a\nb** ‹c›\n===", nil),
        ("- ‹a\n  ===\n  c›", .bold, "- **‹a**\n  ===\n  **c›**", "- ‹a\n  ===\n  c›"), ("> - ‹a\n>   --›", .italic, "> - *‹a*\n>   --›", "> - ‹a\n>   --›"),
        // Never from one paragraph, item, heading or cell to the next.
        ("**a\n\n‹b›**", .bold, "**a\n\n**‹b›****", nil), ("- **a\n- ‹b›** c", .italic, "- **a\n- *‹b›*** c", nil), ("‹a\nb\n\n# c\nd›", .bold, "**‹a**\n**b**\n\n# **c**\n**d›**", "‹a\nb\n\n# c\nd›"),
        ("| **a | ‹b›** |\n|---|---|", .italic, "| **a | *‹b›*** |\n|---|---|", nil),
        ("‹**a\nb**\n\n- **c\n  d**›", .bold, "‹a\nb\n\n- c\n  d›", nil),
        // Code, links and tags
        ("`a\nb ‹c›`", .code, "`a\nb` ‹c›", nil), ("`a\n‹b›`", .bold, "**‹`a\nb`›**", "‹`a\nb`›"), ("‹a\nb›", .code, "`‹a`\n`b›`", "‹a\nb›"), ("a\n`\n‹b›\n`", .code, "a\n‹b›", nil), ("- `\n  ‹b›`", .code, "- `\n  ‹b›`", nil),
        ("[a\n‹b›](u)", .link, "‹a\nb›", nil), ("[‹a›](u\n\"t\") b", .link, "‹a›\n b", nil), ("[a\n‹b›](u)", .bold, "[a\n**‹b›**](u)", "[a\n‹b›](u)"), ("‹[a\nb](u)›", .bold, "**‹[a\nb](u)›**", "‹[a\nb](u)›"),
        ("one p‹lain line\nand another one›", .link, "one p[lain line\nand another one](|)", "one plain line\nand another one"), ("‹a  \n**b\nc** d›", .link, "[a  \n**b\nc** d](|)", "a  \n**b\nc** d"),
        ("> ‹a\n> b›", .link, "> [a\n> b](|)", "> a\n> b"), ("- ‹a\n  b\n- c›", .link, "- [‹a\n  b]()\n- [c›]()", nil), ("‹https://a.b\nc›", .link, "[](‹https://a.b)\n[c›]()", nil), ("a\n\\![‹b›](u)", .link, "a\n\\!‹b›", nil), ("a\n<b title=\"*\">‹b* c›", .italic, "a\n<b title=\"*\">_‹b* c›_", nil), ("a[^1]\n‹b›[^1]", .bold, "a[^1]\n**‹b›**[^1]", "a[^1]\n‹b›[^1]"),
        // Not where a line would become something else
        ("`a\n``\nb` ‹c›", .code, "`a\n``\nb` ‹c›", nil), ("a\n`‹---›`", .code, "a\n`‹---›`", nil), ("a\n**‹===›**", .bold, "a\n**‹===›**", nil),
    ] as [(String, Format, String, String?)]) func formattingGoesOnOverLineBreaks(marked: String, format: Format, want: String, again: String?) {
        func check(_ e: EditorView, _ want: String) {
            let isCaret = e.textView.selectedRange().length == 0, bare = want.replacing(isCaret ? #/[|]/# : #/[‹›]/#, with: "")
            #expect(e.text == bare)
            let shown = NSMutableString(string: e.text), s = e.textView.selectedRange()
            if isCaret { shown.insert("|", at: s.location) } else { shown.insert("›", at: s.upperBound); shown.insert("‹", at: s.location) }
            #expect(!want.contains(isCaret ? "|" : "‹") || shown as String == want, "\(shown)")
        }
        let e = EditorView()
        e.load(marked.replacing(marked.contains("‹") ? #/[‹›]/# : #/[|]/#, with: ""))
        let start = (marked as NSString).range(of: marked.contains("‹") ? "‹" : "|").location, end = (marked as NSString).range(of: "›").location
        e.textView.setSelectedRange(NSRange(location: start, length: end == NSNotFound ? 0 : end - 1 - start))
        e.textView.apply(format)
        check(e, want)
        guard let again else { return }
        e.textView.apply(format)
        check(e, again)
    }

    /// Nobody can tell which marks belong together without the rest of the paragraph.
    @Test func paragraphsTooLongToReadStayAsTheyAre() {
        for (lines, isRead) in [(Draft.paragraphLimit - 5, true), (Draft.paragraphLimit * 3, false)] {
            let text = "**one\n" + String(repeating: "two three\n", count: lines) + "four** five\n\nsix", e = EditorView()
            e.load(text)
            for place in [text.utf16.count - 15, 5 + lines / 2 * 10 + 1] {
                e.textView.setSelectedRange(NSRange(location: place, length: 3))
                let now = Draft(text as NSString, e.index, selections: [e.textView.selectedRange()]).activeFormats()!
                #expect(now.available.contains(.bold) == isRead && now.formats.contains(.bold) == isRead && now.available.contains(.heading1))
                e.textView.apply(.bold)
                #expect((e.text != text) == isRead)
                e.load(text)
            }
            e.textView.setSelectedRange(NSRange(location: text.utf16.count - 3, length: 3)) // the next paragraph
            e.textView.apply(.bold)
            #expect(e.text == text.replacing("six", with: "**six**"))
        }
        let list = String(repeating: "- one\n  two\n", count: 3_000), e = EditorView()
        e.load(list)
        e.textView.setSelectedRange(NSRange(location: 6 * 5_000 + 2, length: 3))
        #expect(Draft(list as NSString, e.index, selections: [e.textView.selectedRange()]).activeFormats()!.available.contains(.bold))
    }

    @Test func severalSelectionsInOneParagraph() {
        let e = EditorView(), text = "**one two\nthree four\nfive six** seven", all = ["two", "four", "five"].map { NSValue(range: (text as NSString).range(of: $0)) }
        e.load(text)
        e.textView.setSelectedRanges(all, affinity: .downstream, stillSelecting: false)
        e.textView.apply(.bold)
        #expect(e.text == "**one** two\n**three** four\nfive **six** seven")
        #expect(e.textView.selectedRanges.map { (e.text as NSString).substring(with: $0.rangeValue) } == ["two", "four", "five"])
        e.textView.apply(.bold)
        #expect(e.text == "**one two**\n**three four**\n**five six** seven")
    }

    /// Formatting that goes on over line breaks, in every kind of block, against the preview: only what is selected changes, and
    /// the same command again takes the change back.
    @Test func formattingAcrossLinesChangesOnlyWhatIsSelected() async {
        /// What comes before the first line of a paragraph and before its other lines.
        let blocks = [("", ""), ("", ""), ("", "   "), ("> ", "> "), ("> ", ""), (">", "> "), ("- ", "  "), ("- ", ""), ("1. ", "   "), ("- [ ] ", "  "), ("> - ", ">   "), ("> - ", "> "), ("- - ", "    "),
                      ("- > ", "  > "), ("- > ", ""), ("> > ", "> "), ("- a\n\n  ", "  "), ("1. a\n   - b\n\n     ", "     "), ("> [!NOTE]\n> ", "> "), ("[^1]\n\n[^1]: ", "    "), ("a\n===\n", ""), ("# a\n", ""), ("a | b\n--- | ---\n\n", "")]
        let marks = [["**"], ["*", "_"], ["~~"], ["`", "``"], ["["]], kinds = [(Format.bold, "strong"), (.italic, "em"), (.strikethrough, "del"), (.code, "code"), (.link, "a")]
        var r = Corpus.Random(seed: UInt64(ProcessInfo.processInfo.environment["SEED"] ?? "") ?? 8), changed = 0, crossing = 0, refused = 0
        func pick<T>(_ all: [T]) -> T { all.randomElement(using: &r)! }
        /// Words with formatting nested in formatting, and a blank or line break between them.
        func inline(_ words: Range<Int>, _ depth: Int) -> String {
            if words.count > 1, depth < 4 {
                let at = Int.random(in: words.lowerBound + 1..<words.upperBound, using: &r)
                if Bool.random(using: &r) { return inline(words.lowerBound..<at, depth + 1) + pick([" ", " ", "\n", "\n", "\n", "  \n", "\\\n"]) + inline(at..<words.upperBound, depth + 1) }
            }
            let text = words.count == 1 ? pick(["", "", "", "(", "\\*"]) + "w\(words.lowerBound)x" + pick(["", "", "", ".", ")", "\\_", "", "", " *", "<br title=\"_\">", " <https://x.y/_a>"]) : words.map { "w\($0)x" }.joined(separator: pick([" ", "\n", "\n"]))
            let inside = words.count > 1 && depth < 4 ? inline(words, depth + 1) : text
            guard Int.random(in: 0..<5, using: &r) > 1 else { return inside }
            let mark = pick(pick(marks))
            return mark == "[" ? "[\(inside)](u\(pick(["", "", " \"t\"", "\n\"t\""])))" : mark + inside + mark
        }
        /// Each character that the preview shows, and the tags that it is in. A line break counts as one.
        func looks(_ text: String) -> [(text: Character, tags: [String])] {
            let html = TextSnapshot(copying: text as NSString).withUTF8(GFMDialect().render).blocks.map(\.html).joined()
            var open: [String] = [], found: [(Character, [String])] = []
            for m in html.matches(of: #/<(/?)(\w+)[^>]*>|([^<\s])/#) {
                if let c = m.output.3 { found.append((c.first!, open)); continue }
                let tag = String(m.output.2!)
                if tag == "br" || tag == "hr" { found.append(("⏎", open)) } else if ["input", "img"].contains(tag) { continue }
                else if m.output.1 == "/" { open.remove(at: open.lastIndex(of: tag)!) } else { open.append(tag) }
            }
            return found
        }
        /// The tags of each word, which every letter of it must have.
        func words(_ looks: [(text: Character, tags: [String])]) -> [String: [Set<String>]] {
            let text = String(looks.map(\.text))
            return Dictionary(text.matches(of: #/w\d+x/#).map { m in
                let at = text.distance(from: text.startIndex, to: m.range.lowerBound)
                return (String(m.output), looks[at..<at + m.output.count].map { Set($0.tags) })
            }) { a, _ in a }
        }
        func names(_ text: String) -> Set<String> { Set(text.matches(of: #/w\d+x/#).map { String($0.output) }) }
        for _ in 0..<2_000 {
            await Task.yield()
            var next = 1
            let text = (0..<pick([1, 1, 2, 3])).map { _ in
                let count = Int.random(in: 2...7, using: &r), block = pick(blocks)
                defer { next += count }
                if Int.random(in: 0..<12, using: &r) == 0 { // no line breaks in table cells
                    let cells = (0..<4).map { inline(next + $0 * 2..<next + $0 * 2 + 2, 0).replacing(#/\\?\n/#, with: " ") }
                    next += 8 - count
                    return "| \(cells[0]) | \(cells[1]) |\n|---|---|\n| \(cells[2]) | \(cells[3]) |"
                }
                return block.0.replacing("^1", with: "^\(next)") + inline(next..<next + count, 0).replacing("\n", with: "\n" + block.1)
            }.joined(separator: pick(["\n\n", "\n\n", "\n"]))
            let old = looks(text), length = text.utf16.count, a = Int.random(in: 0...length, using: &r), b = Int.random(in: 0...length, using: &r), (format, tag) = pick(kinds)
            guard a != b, !text.contains("~~~"), !text.contains("```"), // code blocks
                  format != .code || !text.contains("[^") else { continue } // a footnote is gone when its number is code
            let e = EditorView()
            e.load(text)
            e.textView.setSelectedRange(NSRange(location: min(a, b), length: abs(a - b)))
            let first = e.textView.selectedRange()
            /// Applies the format and compares. Returns whether the selected words have it now. Nil when nothing changed or no whole word is selected.
            /// Without code, its text can turn out to have formatting of its own.
            func apply() -> Bool? {
                let before = e.text, was = looks(before), wasWords = words(was)
                e.textView.apply(format)
                guard e.text != before else { return nil }
                let now = looks(e.text), nowWords = words(now), selection = e.textView.selectedRange()
                let selected = names((e.text as NSString).substring(with: selection)), rest = names((e.text as NSString).replacingCharacters(in: selection, with: " "))
                func without(_ tags: [String]) -> [String] { tags.filter { $0 != tag } }
                let isSame = format == .code || (now.map(\.text) == was.map(\.text) && zip(now, was).allSatisfy { Set(without($0.tags)) == Set(without($1.tags)) })
                let restIsSame = rest.allSatisfy { word in format == .link ? wasWords[word]?.map { $0.subtracting([tag]) } == nowWords[word]?.map { $0.subtracting([tag]) } : wasWords[word] == nowWords[word] }
                let isOn = Set(selected.flatMap { nowWords[$0] ?? [[]] }.map { $0.contains(tag) })
                #expect(isSame && restIsSame && wasWords.count == nowWords.count, "\(format) on \(first) of\n\(text)\nfrom\n\(before)\nto\n\(e.text)\n\(isSame) \(restIsSame) \(isOn)")
                let isPartly = isOn.count == 2 || isOn.first == selected.allSatisfy { wasWords[$0]?.allSatisfy { $0.contains(tag) } == true }
                if isPartly, format != .code, format != .link { refused += 1 }
                return isPartly ? nil : isOn.first
            }
            guard let isOn = apply() else { if e.text == text, (text as NSString).substring(with: first).contains(#/w\d/#) { refused += 1 }; continue }
            changed += 1
            if e.text.contains(#/(\*\*|~~|`)[^*~`]*\n[^*~`]*(\*\*|~~|`)/#) { crossing += 1 }
            let once = e.text
            guard let isOnAgain = apply(), format != .code else { continue }
            #expect(isOnAgain != isOn && (isOn || format == .link || words(looks(e.text)) == words(old)), "\(format) twice on \(first) of\n\(text)\n->\n\(once)\n->\n\(e.text)")
        }
        // Where stars meet in ways that GFM cannot tell apart, the text has to stay as it is.
        #expect(changed > 1_000 && crossing > 800 && refused < changed / 20, "\(changed) \(crossing) \(refused)")
    }
}
