import AppKit
import MarkdownCore
import SourceHighlighting
import Testing
@testable import AppCore
@testable import SourceEditing

/// Text without a view. `‹›` is a selection and `|` cannot be the caret here, so that is `^`, unless there is a selection.
private struct Page {
    var text: String, selection: NSRange

    init(_ marked: String) {
        let s = marked as NSString, a = s.range(of: "‹"), b = s.range(of: "›"), caret = a.length > 0 ? NSRange() : s.range(of: "^")
        text = marked.filter { !(a.length > 0 ? "‹›" : "^").contains($0) }
        selection = caret.length > 0 ? NSRange(location: caret.location, length: 0) : a.length > 0 ? NSRange(location: a.location, length: b.location - a.location - 1) : NSRange(location: 0, length: 0)
    }
    var draft: Draft {
        let s = text as NSString
        var index = LineIndex()
        index.rebuild(length: s.length) { s.getCharacters($2, range: NSRange(location: $0, length: $1)) }
        return Draft(s, index, selections: [selection])
    }
    /// False when there is nothing to do.
    @discardableResult mutating func edit(_ command: (Draft) -> TextChange?) -> Bool {
        guard let change = command(draft) else { return false }
        let s = NSMutableString(string: text)
        for e in change.edits.reversed() { s.replaceCharacters(in: e.range, with: e.text) }
        (text, selection) = (s as String, change.selections[0])
        return true
    }
    var marked: String {
        let s = NSMutableString(string: text)
        if selection.length == 0 { s.insert("^", at: selection.location) } else { s.insert("›", at: selection.upperBound); s.insert("‹", at: selection.location) }
        return s as String
    }
    /// The tables on the rendered page, by row, with the alignment of each head cell in front.
    var tables: [[[String]]] {
        let html = TextSnapshot(copying: text as NSString).withUTF8(GFMDialect().render).blocks.map(\.html).joined()
        return html.matches(of: #/<table[^>]*>(.*?)</table>/#.dotMatchesNewlines()).map { table in
            table.output.1.matches(of: #/<tr[^>]*>(.*?)</tr>/#.dotMatchesNewlines()).map { row in
                row.output.1.matches(of: #/<t[hd]([^>]*)>(.*?)</t[hd]>/#.dotMatchesNewlines()).map { cell in
                    (cell.output.1.firstMatch(of: #/left|center|right/#).map { String($0.output.prefix(1)) + ":" } ?? "") + cell.output.2
                }
            }
        }
    }
}

@Suite struct TableTests {
    @Test(arguments: [
        // Tab goes on by one cell and lines the columns up.
        ("| a^ | b |\n|---|---|\n| long one | d |", "⇥", "| a        | ‹b›   |\n| -------- | --- |\n| long one | d   |"),
        ("| a | b^ |\n|---|---|\n| c | d |", "⇥", "| a   | b   |\n| --- | --- |\n| ‹c›   | d   |"),
        ("| a | b |\n|---|--^-|\n| c | d |", "⇥", "| a   | b   |\n| --- | --- |\n| ‹c›   | d   |"),
        ("| a | b |\n|---|---|\n| c | ‹d› |", "⇥", "| a   | b   |\n| --- | --- |\n| c   | d   |\n| ^    |     |"),
        ("| a | b |\n|---|---|\n| ‹c› | d |", "⇤", "| a   | ‹b›   |\n| --- | --- |\n| c   | d   |"),
        ("| ‹a› | b |\n|---|---|", "⇤", "| ‹a›   | b   |\n| --- | --- |"),
        // Return goes down, adds a row, and leaves from an empty one.
        ("| a | b^ |\n|---|---|\n| c | d |", "⏎", "| a   | b   |\n| --- | --- |\n| c   | ‹d›   |"),
        ("| a | b |\n|---|---|^", "⏎", "| a   | b   |\n| --- | --- |\n|     | ^    |"),
        ("| a |\n|---|\n| b |^\n\nc", "⏎⏎", "| a   |\n| --- |\n| b   |\n\n^\n\nc"),
        ("> | a |\n> |---|\n> | b^ |", "⏎⏎", "> | a   |\n> | --- |\n> | b   |\n>\n> ^"),
        // In quotes and lists, without outer bars, with rows of other lengths.
        ("- | a^ | b |\n  |---|---|\n  | c |", "⇥", "- | a   | ‹b›   |\n  | --- | --- |\n  | c   |     |"),
        ("> - a\n>\n>   | b^ |\n>   |---|", "⇥", "> - a\n>\n>   | b   |\n>   | --- |\n>   | ^    |"),
        ("a | b\n---|:-:\nc^ | d | e", "⇥", "| a   |  b  |\n| --- | :-: |\n| c   |  ‹d›  | e |"),
        ("text\n| a^ | b |\n|--:|:--|", "⇥", "text\n|   a | ‹b›   |\n| --: | :-- |"),
        // Bars in text, wide characters.
        ("| `a\\|b`^ | c |\n|---|---|", "⇥", "| `a\\|b` | ‹c›   |\n| ------ | --- |"),
        ("| 日本語^ | é |\n|---|---|\n| abcd | 👍🏽 |", "⇥", "| 日本語 | ‹é›   |\n| ------ | --- |\n| abcd   | 👍🏽  |"),
        // What ends a table without an empty line.
        ("See[^1].\n\n| ‹a› | b |\n|---|---|\n| c | d |\n[^1]: Note", "⇥", "See[^1].\n\n| a   | ‹b›   |\n| --- | --- |\n| c   | d   |\n[^1]: Note"),
        ("| a^ | b |\n|---|---|\n<img src=\"x.png\">", "⇥", "| a   | ‹b›   |\n| --- | --- |\n<img src=\"x.png\">"), ("| a^ | b |\n|---|---|\n      c", "⇥", "| a   | ‹b›   |\n| --- | --- |\n      c"),
        ("| a^ | b |\n|---|---|\n|C:\\\\| x |", "⇥", "| a       | ‹b›   |\n| ------- | --- |\n| C:\\\\| x |     |"),
        // Not in a table.
        ("- item\n| a^ | b |\n|---|---|", "⇥", nil), ("> text\n| a^ | b |\n|---|---|", "⇥", nil), ("# a^ | b\n--- | ---", "⇥", nil), ("- - a^ | b\n    ---|---", "⇥", nil),
        ("^| a |\n|---|", "⏎", nil), ("a^ | b", "⇥", nil), ("```\n| a^ |\n|---|\n```", "⇥", nil), ("^- | a |\n  |---|", "⇥", nil), ("| a |\n|---|\n\nb^", "⏎", nil),
        ("<div>\n| a^ |\n|---|", "⇥", nil), ("| a |\n|---|\n- b^", "⇥", nil), ("    | a^ |\n    |---|", "⇥", nil), ("| a^ | b |\n|---|", "⇥", nil),
    ] as [(String, String, String?)]) func keysMoveBetweenCells(from: String, keys: String, want: String?) {
        var page = Page(from), worked = true
        for key in keys { worked = page.edit { key == "⏎" ? $0.cellBelow() : $0.nextCell(backward: key == "⇤") } && worked }
        #expect(worked == (want != nil))
        if let want { #expect(page.marked == want) }
    }

    private static let table = "x\n\n| a | b | c |\n|---|:-:|---|\n| d | e^ | f |\n| g | h | i |\n\ny"

    @Test(arguments: [
        (TableCommand.insertRowAbove, "a b c/. . ./d e f/g h i"), (.insertRowBelow, "a b c/d e f/. . ./g h i"), (.insertColumnLeft, "a . b c/d . e f/g . h i"),
        (.insertColumnRight, "a b . c/d e . f/g h . i"), (.moveRowDown, "a b c/g h i/d e f"), (.moveColumnLeft, "b a c/e d f/h g i"), (.moveColumnRight, "a c b/d f e/g i h"),
        (.deleteRow, "a b c/g h i"), (.deleteColumn, "a c/d f/g i"), (.alignRight, "a b c/d e f/g h i"), (.moveRowUp, nil),
    ] as [(TableCommand, String?)]) func commandsChangeRowsAndColumns(command: TableCommand, want: String?) {
        var page = Page(Self.table)
        #expect(page.draft.tableCommands()?.commands.contains(command) == (want != nil))
        #expect(page.edit { $0.applying(command) } == (want != nil))
        guard let want else { return }
        let cells = page.tables[0].map { $0.map { let t = $0.replacing(#/^[lcr]:/#, with: ""); return t.isEmpty ? "." : t }.joined(separator: " ") }.joined(separator: "/")
        #expect(cells == want)
        #expect(page.text.hasPrefix("x\n\n| ") && page.text.hasSuffix(" |\n\ny"))
        let e = page.tables[0].joined().first { $0.hasSuffix("b") }
        if command != .deleteColumn { #expect(e == (command == .alignRight ? "r:b" : "c:b")) }
        if [.moveRowDown, .moveColumnLeft, .moveColumnRight, .alignRight].contains(command) { #expect(page.marked.contains("e^")) }
    }

    @Test(arguments: [
        ("| a |\n|---|\n| ‹b |\n| c› |\n| d |", TableCommand.deleteRow, "| a   |\n| --- |\n| ‹d›   |"), ("| a |\n|---|\n‹| b |\n›| c |", .deleteRow, "| a   |\n| --- |\n| ‹c›   |"),
        ("| a |\n|---|\n| b |\n‹| c |\n›", .deleteRow, "| a   |\n| --- |\n| ‹b›   |\n"), ("| ‹a | b› | c |\n|---|---|---|", .deleteColumn, "| ‹c›   |\n| --- |"), ("| a | b |\n|---|---|\n| c^ |", .deleteRow, "| ‹a›   | b   |\n| --- | --- |"),
        ("| a^ |\n|:-:|", .alignCenter, "| a^   |\n| --- |"), ("- | a^ |\n  |---|\nb", .insertRowBelow, "- | a   |\n  | --- |\n  | ^    |\nb"),
        // The first row stops being the header, and becomes it again.
        ("| a^ | b |\n|---|:-:|\n| c |", .headerRow, "|     |     |\n| --- | :-: |\n| a^   |  b  |\n| c   |     |"),
        ("|     |     |\n| --- | :-: |\n| a^   |  b  |\n| c   |     |", .headerRow, "| a^   |  b  |\n| --- | :-: |\n| c   |     |"),
        ("| a |\n|---|\n| ‹b |\n| c› |", .headerRow, "|     |\n| --- |\n| a   |\n| ‹b   |\n| c›   |"), ("| ^ |\n|---|\n| b |", .headerRow, "| ‹b›   |\n| --- |"),
        ("> - | a^ |\n>   |---|\ny", .headerRow, "> - |     |\n>   | --- |\n>   | a^   |\ny"), ("|  |\n|---|\n| b^ |\n\ny", .headerRow, "| b^   |\n| --- |\n\ny"),
    ]) func commandsOnSelectionsAndEdges(from: String, command: TableCommand, want: String) {
        var page = Page(from)
        page.edit { $0.applying(command) }
        #expect(page.marked == want)
    }

    @Test func offersOnlyWhatIsPossible() {
        func missing(_ s: String) -> Set<TableCommand>? { Page(s).draft.tableCommands().map { Set(TableCommand.allCases).subtracting($0.commands) } }
        #expect(missing("a^") == nil)
        #expect(missing("| a |\n|---|\n| b |\n\nc ^") == nil)
        #expect(missing("| a^ |\n|---|") == [.insertRowAbove, .deleteRow, .moveRowUp, .moveRowDown, .deleteColumn, .moveColumnLeft, .moveColumnRight])
        #expect(missing("| a | b | c |\n|---|---|---|\n| d | ^ | f |\n| g |") == [.moveRowUp])
        #expect(missing("| a | b |\n|---|---|\n| ‹d | e |\n| g | h› |") == [.moveRowUp, .moveRowDown, .deleteColumn, .moveColumnLeft, .moveColumnRight])
        #expect(missing("|  |\n|---|\n| ^ |\n| a |")?.contains(.headerRow) == true)
        #expect(Page("| a | b^ |\n|---|:-:|").draft.activeAlignment() == .alignCenter)
        // The header is a matter of the first row, or of the one below an empty header.
        for (text, isTop) in [("| a^ |\n|---|\n| b |", true), ("| a |\n|--^-|\n| b |", true), ("| a |\n|---|\n| b^ |", false), ("|  |\n|---|\n| b^ |\n| c |", true), ("|  |\n|---|\n| b |\n| c^ |", false), ("a^", false)] {
            #expect(Page(text).draft.isAtTopOfTable() == isTop, "\(text)")
        }
    }

    @Test func wideTablesKeepTheirShape() {
        let long = String(repeating: "word ", count: 30) + "end"
        var page = Page("| a^ | b |\n|---|---|\n|c|\(long)|")
        page.edit { $0.nextCell(backward: false) }
        #expect(page.marked == "| a | ‹b› |\n|---|---|\n|c|\(long)|")
        page.edit { $0.applying(.alignRight) }
        #expect(page.marked == "| a | ‹b› |\n| --- | --: |\n|c|\(long)|")
        page.edit { $0.applying(.insertRowBelow) }
        #expect(page.marked == "| a | b |\n| --- | --: |\n|  | ^ |\n|c|\(long)|")
        page.edit { $0.applying(.insertColumnRight) }
        #expect(page.tables[0].map(\.count) == [3, 3, 3] && page.tables[0][2][1] == "r:" + long)
    }

    /// Random commands on random tables: the page must show exactly the table that a plain model of it gives.
    @Test(arguments: 0..<8) func randomCommandsMatchTheModel(seed: Int) {
        struct Random: RandomNumberGenerator { var state: UInt64; mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state ^ (state >> 31) } }
        var random = Random(state: UInt64(seed) &* 7919 &+ (ProcessInfo.processInfo.environment["SEED"].flatMap { UInt64($0) } ?? 1))
        let words = ["", "a", "b c", "日本", "`x\\|y`", "**d**", "👍", "long words here", "\\\\", "é", "1.", "- e", "#", ">"]
        let marks = [("", "---"), ("l:", ":--"), ("c:", ":-:"), ("r:", "-:")]
        var tried = 0
        for _ in 0..<150 {
            var columns = Int.random(in: 1...4, using: &random)
            var cells = (0..<Int.random(in: 1...4, using: &random)).map { _ in (0..<columns).map { _ in words.randomElement(using: &random)! } }
            var aligned = (0..<columns).map { _ in Int.random(in: 0..<4, using: &random) }
            let (first, rest) = [("", ""), ("> ", "> "), ("- ", "  "), ("1. ", "   "), ("> - ", ">   ")].randomElement(using: &random)!, space = Bool.random(using: &random) ? " " : ""
            func row(_ c: [String]) -> String { "|" + c.map { space + $0 + " |" }.joined() }
            var lines = [row(cells[0]), "|" + aligned.map { marks[$0].1 + "|" }.joined()] + cells.dropFirst().map(row)
            lines = lines.enumerated().map { ($0 == 0 ? first : rest) + $1 }
            var page = Page("before\n\n" + lines.joined(separator: "\n") + "\n\nafter")
            var r = Int.random(in: 0..<cells.count, using: &random), c = Int.random(in: 0..<columns, using: &random)
            // Tab there from the start of the table.
            page.selection.location = 8 + first.utf16.count + 1
            for _ in 0..<(r * columns + c) { page.edit { $0.nextCell(backward: false) } }
            for _ in 0..<8 {
                let command = TableCommand.allCases.randomElement(using: &random)!, before = page.marked
                guard page.edit({ $0.applying(command) }) else { continue }
                switch command {
                case .headerRow:
                    if cells[0].contains(where: { !$0.isEmpty }) { cells.insert(Array(repeating: "", count: columns), at: 0); r += 1 } else { cells.removeFirst(); r = max(r - 1, 0) }
                case .insertRowAbove: cells.insert(Array(repeating: "", count: columns), at: r)
                case .insertRowBelow: r += 1; cells.insert(Array(repeating: "", count: columns), at: r)
                case .insertColumnLeft, .insertColumnRight:
                    if command == .insertColumnRight { c += 1 }
                    for i in cells.indices { cells[i].insert("", at: c) }
                    aligned.insert(0, at: c); columns += 1
                case .moveRowUp: cells.swapAt(r, r - 1); r -= 1
                case .moveRowDown: cells.swapAt(r, r + 1); r += 1
                case .moveColumnLeft, .moveColumnRight:
                    let to = c + (command == .moveColumnLeft ? -1 : 1)
                    for i in cells.indices { cells[i].swapAt(c, to) }
                    aligned.swapAt(c, to); c = to
                case .alignLeft, .alignCenter, .alignRight:
                    let new = command.rawValue - TableCommand.alignLeft.rawValue + 1
                    aligned[c] = aligned[c] == new ? 0 : new
                case .deleteRow: cells.remove(at: r); r = min(r, cells.count - 1)
                case .deleteColumn: for i in cells.indices { cells[i].remove(at: c) }; aligned.remove(at: c); columns -= 1; c = min(c, columns - 1)
                }
                tried += 1
                let want = Page("| " + (0..<columns).map { cells[0][$0] + " |" }.joined() + "\n|" + aligned.map { marks[$0].1 + "|" }.joined() + cells.dropFirst().map { "\n| " + $0.map { $0 + " |" }.joined() }.joined())
                var cell = page // the whole cell, from wherever the caret is in it
                cell.edit { $0.nextCell(backward: false) }; cell.edit { $0.nextCell(backward: true) }
                let ok = page.tables == want.tables && page.text.hasPrefix("before\n\n\(first)|") && page.text.hasSuffix("|\n\nafter")
                    && (cell.text as NSString).substring(with: cell.selection) == cells[r][c]
                #expect(ok, "\(command) on\n\(before)\ngave\n\(page.marked)")
                if !ok { return }
            }
        }
        #expect(tried > 500)
    }
}
