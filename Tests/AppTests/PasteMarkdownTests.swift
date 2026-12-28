import AppKit
import MarkdownCore
import ObjectiveC
import Testing
@testable import AppCore

/// The clipboard belongs to the user, and the commands always use it. So in this process it is a private one.
@MainActor private let ownClipboard: Void = {
    let own = NSPasteboard.withUniqueName()
    let replacement: @convention(block) (AnyObject) -> NSPasteboard = { _ in own }
    method_setImplementation(class_getClassMethod(NSPasteboard.self, NSSelectorFromString("generalPasteboard"))!, imp_implementationWithBlock(replacement))
}()

private let bold = "a <b>b</b>", list = "<ul><li>x<ul><li>y</ul><li>z</ul>", table = "<table><tr><th>A<th>B<tr><td>1<td>2</table>", two = "<p>x</p><p><b>y</b></p>"

@MainActor @Suite(.serialized) struct PasteMarkdownTests {
    init() {
        useOwnSettings()
        _ = ownClipboard
        precondition(NSPasteboard.general.name != NSPasteboard.Name("Apple CFPasteboard general"))
    }

    /// `|` is the caret and `‹›` a selection.
    private func editor(_ marked: String) -> EditorView {
        let view = EditorView(), plain = marked.replacing(#/[|‹›]/#, with: "") as NSString, text = marked as NSString
        view.load(plain as String)
        let caret = text.range(of: "|").location, start = text.range(of: "‹").location
        view.textView.setSelectedRange(caret != NSNotFound ? NSRange(location: caret, length: 0) : NSRange(location: start, length: text.range(of: "›").location - start - 1))
        return view
    }

    private func marked(_ view: EditorView) -> String {
        let s = NSMutableString(string: view.text), r = view.textView.selectedRange()
        s.insert(r.length == 0 ? "|" : "‹›", at: r.location)
        return s as String
    }

    private func copy(html: String? = nil, _ text: String?) {
        NSPasteboard.general.clearContents()
        if let html { NSPasteboard.general.setString(html, forType: .html) }
        if let text { NSPasteboard.general.setString(text, forType: .string) }
    }

    @Test(arguments: [
        ("|", bold, "a **b**|"), ("x |y", bold, "x a **b**|y"), ("x ‹y› z", bold, "x a **b**| z"), ("# |", bold, "# a **b**|"),
        // Quotes and lists go on
        ("> |", two, "> x\n>\n> **y**|"), (">|", two, ">x\n>\n> **y**|"), ("- |", two, "- x\n\n  **y**|"), ("- a|", two, "- ax\n\n  **y**|"), ("10. [ ] a |\n11. b", two, "10. [ ] a x\n\n    **y**|\n11. b"), ("- a\n  |", two, "- a\n  x\n\n  **y**|"),
        ("> - |", two, "> - x\n>\n>   **y**|"), ("> a\n> |", list, "> a\n> \n> - x\n>   - y\n> - z|"),
        // A list takes the place of an empty item
        ("- |", list, "- x\n  - y\n- z|"), ("- a\n  - |", list, "- a\n  - x\n    - y\n  - z|"), ("> 1. [ ] |", list, "> - x\n>   - y\n> - z|"), ("- a\n|\n- b", list, "- a\n- x\n  - y\n- z|\n- b"), ("- a|", list, "- a\n\n  - x\n    - y\n  - z|"),
        // Blocks stand apart from the text around them
        ("a|b", table, "a\n\n| A   | B   |\n| --- | --- |\n| 1   | 2   ||\n\nb"), ("a\n|\nb", table, "a\n\n| A   | B   |\n| --- | --- |\n| 1   | 2   ||\n\nb"), ("|a", two, "x\n\n**y**|\n\na"),
        ("a\n\n|\n\nb", "<h2>T</h2>", "a\n\n## T|\n\nb"), ("> |a", "<h2>T</h2>", "> ## T|\n>\n> a"), ("|- a", list, "- x\n  - y\n- z|\n\n- a"), ("‹a\nb›", table, "| A   | B   |\n| --- | --- |\n| 1   | 2   ||"),
        ("| a | b |\n|---|---|\n| ‹c› | d |", bold, "| a | b |\n|---|---|\n| a **b**^ | d |"),
    ])
    func pastes(before: String, html: String, after: String) throws {
        // The bars of a table are not the caret.
        let isInTable = before.hasPrefix("| a"), e = isInTable ? EditorView() : editor(before)
        if isInTable {
            e.load("| a | b |\n|---|---|\n| c | d |")
            e.textView.setSelectedRange(NSRange(location: 22, length: 1))
        }
        copy(html: html, "plain")
        e.textView.paste(nil)
        if isInTable { #expect(e.text == after.replacing("^", with: "")) } else { #expect(marked(e) == after) }
    }

    @Test(arguments: [
        ("```\n|\n```", bold), ("> ```\n> |\n> ```", bold), ("a\n\n    |b", bold), ("---\nt: |\n---\n", bold), ("`a|`", bold), ("`a\nb|`", bold), ("> [a](u\n> \"|\")", bold), ("$a|$", bold), ("$$\n|\n$$", bold), ("$$\na|\n$$", bold), ("```math\n|\n```", two),
        ("[a](|)", bold), ("<div>|", bold), ("<div>\n|\n</div>", bold), ("<div>\na|\n</div>", bold),
        ("|", "a"), ("|", "<pre><b>a</b></pre>"), ("|", ""),
    ])
    func pastesPlainText(before: String, html: String) {
        let e = editor(before)
        copy(html: html, "p\tq\n1\t2")
        e.textView.paste(nil)
        #expect(marked(e) == before.replacing("|", with: "p\tq\n1\t2|"))
    }

    /// Pastes over "c", and what comes after it stays where it is.
    @Test(arguments: [
        (table, "p", "A B<br>1 2"), (two, "p", "x<br>**y**"), ("<b>a|b</b>", "p", "**a\\|b**"), (list, "p", "x<br>y<br>z"), ("a<br><b>b</b>", "p", "a<br>**b**"), ("<h2>T</h2><pre>a|b\nc</pre>", "p", "T<br>`a\\|b`<br>`c`"),
        (nil, "x\n\n  y\r\n", "x<br>y"), ("<p>x</p><p>y</p>", "x\n\ny", "x<br>y"), ("<pre>a || b\nc</pre>", "a || b\nc", "a \\|\\| b<br>c"), (nil, "a \\| b\nc", "a \\| b<br>c"), (nil, "A\tB\n1\t2", "A B<br>1 2"), (nil, "x\n", "x"),
        // One line, and whole rows, are pasted as they are.
        (nil, "x|y", "x|y"), (nil, "| 1 | 2 |\n| 3 | 4 |", "| 1 | 2 |\n| 3 | 4 |"), (nil, "\n", "\n"),
    ] as [(String?, String, String)])
    func tableCellsStayOneLine(html: String?, plain: String, cell: String) {
        let text = "| a | b |\n|---|---|\n| c | d |", e = EditorView()
        e.load(text)
        e.textView.setSelectedRange(NSRange(location: 22, length: 1))
        copy(html: html, plain)
        e.textView.paste(nil)
        #expect(e.text == text.replacing("c", with: cell))
        #expect(e.textView.selectedRange() == NSRange(location: 22 + cell.utf16.count, length: 0))
    }

    @Test func besideTheCellsTextIsPastedAsItIs() {
        let text = "| a | b |\n|---|---|\n| c | d |"
        // Before the first bar, in the dashes, after the last bar, and over two cells
        for range in [NSRange(location: 20, length: 0), NSRange(location: 13, length: 0), NSRange(location: 29, length: 0), NSRange(location: 22, length: 5)] {
            let e = EditorView()
            e.load(text)
            e.textView.setSelectedRange(range)
            copy("x\ny")
            e.textView.paste(nil)
            #expect(e.text == (text as NSString).replacingCharacters(in: range, with: "x\ny"))
        }
        // The command for plain text and the setting leave everything alone, too.
        for isCommand in [true, false] {
            let e = EditorView()
            e.load(text)
            e.textView.setSelectedRange(NSRange(location: 22, length: 1))
            copy(html: two, "x\ny")
            Preference.markdownPaste.isOn = isCommand
            defer { Preference.markdownPaste.isOn = true }
            if isCommand { e.textView.pasteAsPlainText(nil) } else { e.textView.paste(nil) }
            #expect(e.text == text.replacing("c", with: "x\ny"))
        }
    }

    @Test func spreadsheetWithoutHTML() {
        let e = editor("|")
        copy("A\tB\n1\t2\n")
        e.textView.paste(nil)
        #expect(e.text == "| A   | B   |\n| --- | --- |\n| 1   | 2   |")
    }

    @Test func addressesComeFirst() {
        let link = "<a href='https://x.com/a'>Title</a>"
        for (before, after) in [("‹a›", "[a](https://x.com/a)|"), ("|", "https://x.com/a|")] {
            let e = editor(before)
            copy(html: link, "https://x.com/a")
            e.textView.paste(nil)
            #expect(marked(e) == after)
        }
        let e = editor("‹a›")
        copy(html: link, "Title")
        e.textView.paste(nil)
        #expect(marked(e) == "[Title](https://x.com/a)|")
    }

    @Test func isOneUndoStep() async throws {
        let h = try await Harness("> ab")
        defer { h.close() }
        h.select(3)
        copy(html: table, "p")
        h.editor.textView.paste(nil)
        #expect(h.editor.text.hasPrefix("> a\n>\n> | A ") && h.editor.text.hasSuffix("\n>\n> b"))
        try await h.settle()
        #expect(try await h.js("return document.querySelectorAll('blockquote td').length") as? Int == 2)
        h.editor.textView.undoManager?.undo()
        #expect(h.editor.text == "> ab" && h.editor.textView.undoManager?.canUndo == false)
    }

    @Test func plainTextCommandAndSetting() throws {
        let menu = try #require(MainMenu.make(recents: AppDelegate()).items.first { $0.submenu?.title == "Edit" }?.submenu)
        let item = try #require(menu.item(withTitle: "Paste as Plain Text"))
        #expect(item.keyEquivalent == "v" && item.keyEquivalentModifierMask == [.command, .option, .shift])
        for text in ["p\tq\r\n1\t2", "https://x.com"] {
            let e = editor("‹a›")
            copy(html: bold, text)
            #expect(e.textView.validateMenuItem(item))
            _ = e.textView.perform(item.action, with: nil)
            #expect(e.text == text.replacing("\r\n", with: "\n"))
        }
        Preference.markdownPaste.isOn = false
        defer { Preference.markdownPaste.isOn = true }
        let e = editor("|")
        copy(html: bold, "p")
        e.textView.paste(nil)
        #expect(e.text == "p")
    }

    /// Tabs in the source must survive being cut and pasted back.
    @Test func ownTextIsPastedAsItIs() {
        let e = editor("‹a\tb\n1\t2›")
        e.textView.cut(nil)
        #expect(e.text == "")
        e.textView.paste(nil)
        #expect(e.text == "a\tb\n1\t2")
    }

    @Test func severalSelectionsWorkAsBefore() {
        let e = editor("|ab\nab")
        e.textView.selectedRanges = [0, 3].map { NSValue(range: NSRange(location: $0, length: 1)) }
        copy(html: bold, "x")
        e.textView.paste(nil)
        #expect(!e.text.contains("**") && e.text.contains("x"))
    }
}
