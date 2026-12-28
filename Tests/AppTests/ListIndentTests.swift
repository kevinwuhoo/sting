import AppKit
import TestCorpus
import Testing
@testable import AppCore

@MainActor @Suite(.serialized) struct ListIndentTests {
    init() { useOwnSettings(); Preference.listIndent.isOn = true }

    private static let words = String(repeating: "some words to wrap ", count: 14)

    private func editor(_ text: String, width: CGFloat = 400) -> EditorView {
        let editor = EditorView()
        editor.setFrameSize(NSSize(width: width, height: 600))
        editor.textView.setFrameSize(NSSize(width: width, height: 600))
        editor.load(text)
        return editor
    }

    private struct Row: Equatable { var text: NSRange; var frame: NSRect }
    private func rows(_ editor: EditorView) -> [Row] {
        let layout = editor.textView.layoutManager!, all = editor.textView.textContainer!
        layout.ensureLayout(for: all)
        var rows: [Row] = []
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: all)) { frame, _, _, glyphs, _ in
            rows.append(Row(text: layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil), frame: frame))
        }
        return rows
    }
    /// Where a character starts, from the left edge of the text.
    private func x(_ editor: EditorView, _ location: Int) -> CGFloat {
        let layout = editor.textView.layoutManager!, glyph = layout.glyphIndexForCharacter(at: location)
        return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minX + layout.location(forGlyphAt: glyph).x
    }

    @Test(arguments: ["- ", "* ", "12. ", "3) ", "- [ ] ", "1. [x] ", "  - ", "      - [X] ", "\t- ", "\t\t1.\t", "-   ", "> - ", "> > 1. [ ] ", ">\t- "])
    func rowsStartUnderTheWords(head: String) {
        defer { SyntaxTheme.base = SyntaxTheme.attributes(size: TextSize.actual) }
        for size in [10.0, 13, 21] {
            SyntaxTheme.base = SyntaxTheme.attributes(size: size)
            let editor = editor("# Title\n\n" + head + Self.words + "日本語 🙂 " + Self.words, width: 700)
            let rows = rows(editor), words = x(editor, 9 + head.utf16.count)
            #expect(rows.count > 5)
            for row in rows.dropFirst(3) { #expect(abs(x(editor, row.text.location) - words) < 0.6, "\(size) pt") }
        }
    }

    @Test(arguments: ["", "# ", "> ", "    ", "-", "-x ", "1.x ", "| a | "])
    func otherLinesStayAtTheEdge(head: String) {
        #expect(rows(editor(head + Self.words)).allSatisfy { $0.frame.minX == 0 })
    }

    @Test func deepItemsKeepHalfTheWidth() {
        let editor = editor(String(repeating: " ", count: 60) + "- " + Self.words + "\n- " + String(repeating: "x", count: 5000)), width = editor.textView.textContainer!.size.width
        #expect(rows(editor).allSatisfy { $0.frame.width >= width / 2 - 1 && $0.frame.maxX <= width })
    }

    /// TextKit keeps the rows it thinks an edit left alone. They must be those that a new layout gives.
    @Test func editsLeaveNoOldRows() {
        var random = Corpus.Random(seed: 5)
        let editor = editor((0..<12).map { ["- ", "", "  1. [ ] ", "> - "][$0 % 4] + Self.words }.joined(separator: "\n"))
        let undo = UndoManager()
        editor.documentUndoManager = undo
        for step in 0..<250 {
            let text = editor.text as NSString
            if step % 7 == 6, undo.canUndo { undo.undo() } else {
                let starts = (0..<editor.lineCount).map { editor.index.start(of: $0) }
                let isHead = Bool.random(using: &random)
                let at = isHead ? starts.randomElement(using: &random)! : Int.random(in: 0...text.length, using: &random)
                let new = ["- ", "  ", "\t", "x", " ", "\n", "", "", "- [ ] ", "```\n", "a few words "].randomElement(using: &random)!
                let length = min(new.isEmpty ? 3 : 0, text.length - at)
                editor.textView.insertText(new, replacementRange: NSRange(location: at, length: length))
            }
            let fresh = self.editor(editor.text)
            fresh.textView.setFrameSize(NSSize(width: editor.textView.frame.width, height: 600))
            guard rows(editor) == rows(fresh) else { Issue.record("step \(step)"); return }
        }
    }

    @Test func aLineThatBecomesAnItemIndentsAndBack() {
        let editor = editor("text\n" + Self.words + "\ntext")
        func edges() -> Set<CGFloat> { Set(rows(editor).map(\.frame.minX)) }
        #expect(edges() == [0])
        editor.textView.insertText("- ", replacementRange: NSRange(location: 5, length: 0))
        #expect(edges().count == 2)
        editor.textView.insertText("", replacementRange: NSRange(location: 5, length: 1))
        #expect(edges() == [0])
    }

    @Test func theSettingAppliesToOpenWindowsAndChangesNothingElse() async throws {
        let text = (0..<200).map { "- \($0) " + Self.words + "\n" }.joined()
        let h = try await Harness(text)
        defer { h.close(); Preference.listIndent.isOn = true }
        func indented() -> Bool { rows(h.editor).contains { $0.frame.minX > 0 } }
        #expect(indented())
        h.editor.scroll(toSyncLine: 120)
        Preference.listIndent.isOn = false
        #expect(abs(h.editor.syncLine - 120) < 1.5 && !indented())
        Preference.listIndent.isOn = true
        #expect(abs(h.editor.syncLine - 120) < 1.5 && indented())
        #expect(h.editor.text == text && h.document.undoManager?.canUndo == false && !h.document.isDocumentEdited)
    }

    /// Without this, typing in a long document is slower.
    @Test func farTextIsStillLaidOutAlone() {
        let editor = editor(String(repeating: "- item\n", count: 20_000)), layout = editor.textView.layoutManager!
        editor.scroll(toSyncLine: 15_000)
        #expect(layout.hasNonContiguousLayout && layout.firstUnlaidCharacterIndex() < 50_000)
    }

    /// Scroll sync looks up lines at the left edge, which wrapped rows do not touch.
    @Test func everyRowBelongsToItsLine() {
        let editor = editor("text\n- " + Self.words + "\n  - " + Self.words + "\ntext")
        let origin = editor.textView.textContainerOrigin.y
        for row in rows(editor) {
            #expect(Int(editor.line(atY: row.frame.midY + origin)) == editor.index.line(at: row.text.location))
        }
    }
}
