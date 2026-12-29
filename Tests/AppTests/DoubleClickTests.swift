import AppKit
import MarkdownCore
import TestCorpus
import Testing
@testable import AppCore
@testable import PreviewCore

@MainActor @Suite(.serialized) struct DoubleClickTests {
    /// Double-clicks the middle of a word in the page, by its place among the same words.
    private func doubleClick(_ h: Harness, _ word: String, at index: Int = 0, modifiers: NSEvent.ModifierFlags = []) async throws {
        try await doubleClick(h, modifiers: modifiers, at: """
            const walker = document.createTreeWalker(document.querySelector('main'), NodeFilter.SHOW_TEXT);
            let left = \(index), range = null;
            for (let n; !range && (n = walker.nextNode());) {
              for (let i = -1; (i = n.data.indexOf('\(word)', i + 1)) >= 0;) if (left-- === 0) {
                range = document.createRange(); range.setStart(n, i); range.setEnd(n, i + \(word.utf16.count)); break;
              }
            }
            const r = range.getBoundingClientRect();
            """)
    }

    private func doubleClick(_ h: Harness, modifiers: NSEvent.ModifierFlags = [], at findRect: String) async throws {
        var p = [0.0, 0]
        try await h.until("ready for clicks") { // text has a size a moment before WebKit has drawn it, and until then clicks miss it
            p = try #require(try await h.js(findRect + """

                const x = r.x + r.width / 2, y = r.y + r.height / 2;
                return r.width && document.elementFromPoint(x, y)?.closest('.block') ? [x, y] : [0, 0];
                """) as? [Double])
            return p[0] > 0
        }
        let place = h.preview.convert(NSPoint(x: p[0], y: p[1]), to: nil)
        for clicks in 1...2 {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: place, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: h.controller.window!.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
                if type == .leftMouseDown { h.preview.mouseDown(with: event) } else { h.preview.mouseUp(with: event) }
            }
        }
    }

    private func caret(_ h: Harness, isBefore rest: String) async throws {
        try await h.until("caret before \(rest.debugDescription), not \((h.editor.text as NSString).substring(from: h.editor.textView.selectedRange().location).prefix(20).debugDescription)") {
            h.editor.textView.selectedRange().length == 0 && (h.editor.text as NSString).substring(from: h.editor.textView.selectedRange().location).hasPrefix(rest)
        }
        #expect(h.controller.window!.firstResponder === h.editor.textView)
    }

    private func nothingHappens(_ h: Harness) async throws {
        try await Task.sleep(for: .milliseconds(150))
        #expect(h.editor.textView.selectedRange() == NSRange(location: 0, length: 0))
    }

    @Test func goesToTheClickedWord() async throws {
        let h = try await Harness("""
            # Title

            - milk 1
            - *milk* 2
            - [milk](milk.md) 3
            - milk 4

            | a | b |
            |---|---|
            | same | same |
            | same | same end |

            ```swift
            let same = 5
            ```

            text[^1]

            [^1]: footword

            last
            """)
        defer { h.close() }
        try await doubleClick(h, "milk", at: 3)
        try await caret(h, isBefore: "milk 4")
        try await doubleClick(h, "milk", at: 1)
        try await caret(h, isBefore: "milk* 2")
        try await doubleClick(h, "same", at: 3)
        try await caret(h, isBefore: "same end")
        try await doubleClick(h, "same", at: 4)
        try await caret(h, isBefore: "same = 5")
        try await doubleClick(h, "footword")
        try await caret(h, isBefore: "footword")
        h.type("a ")
        #expect(h.editor.text.contains("[^1]: a footword"))
        try await h.settle()
        try await doubleClick(h, "last")
        try await caret(h, isBefore: "last")
    }

    @Test func openingTheSourceShowsThePlaceInBothPanes() async throws {
        let h = try await Harness(Corpus.mixed(bytes: 60_000) + "\n\nneedle in the middle\n\n" + Corpus.mixed(bytes: 60_000, seed: 3))
        defer { h.close() }
        let item = NSMenuItem()
        item.tag = DocumentWindowController.Layout.preview.rawValue
        h.controller.changeLayout(item)
        let needle = "[...document.querySelectorAll('p')].find(p => p.textContent.startsWith('needle')).getBoundingClientRect()"
        _ = try await h.js("[...document.querySelectorAll('p')].find(p => p.textContent.startsWith('needle')).scrollIntoView({ block: 'center' })")
        try await Task.sleep(for: .milliseconds(200))
        try await doubleClick(h, "needle")
        try await caret(h, isBefore: "needle in")
        #expect(h.controller.layout == .split)
        let line = h.editor.index.line(at: h.editor.textView.selectedRange().location)
        try await h.until("both show it") {
            try await h.js("const r = \(needle); return r.top >= 0 && r.bottom <= innerHeight") as? Bool == true && h.editor.visibleLines().contains(line)
        }
    }

    @Test func scrollsOnlyWhenItHasTo() async throws {
        let h = try await Harness((0..<400).map { "word\($0) text\n\n" }.joined())
        defer { h.close() }
        try await doubleClick(h, "word5 ")
        try await caret(h, isBefore: "word5 ")
        try await Task.sleep(for: .milliseconds(200))
        #expect(h.editor.contentView.bounds.minY == 0)
        #expect(try await h.js("return scrollY") as? Double == 0)

        // Only the source moves if the panes are at different places.
        h.controller.toggleSyncScrolling(nil)
        h.editor.scroll(toSyncLine: 700)
        try await doubleClick(h, "word7 ")
        try await caret(h, isBefore: "word7 ")
        try await Task.sleep(for: .milliseconds(200))
        #expect(h.editor.visibleLines().contains(14))
        #expect(try await h.js("return scrollY") as? Double == 0)
    }

    @Test func formulasGoToTheirSource() async throws {
        let h = try await Harness("before\n\n```mermaid\nflowchart LR\n  A --> B\n```\n\nan inline $x^2$ formula\n")
        defer { h.close() }
        try await h.preview.finishDrawings()
        try await doubleClick(h, at: "const r = document.querySelector('.inline').getBoundingClientRect();")
        try await caret(h, isBefore: "x^2$ formula")
    }

    @Test func textThatIsNotInTheSourceGoesToItsLine() async throws {
        let h = try await Harness("a\n\n> [!NOTE]\n> text\n")
        defer { h.close() }
        try await doubleClick(h, "Note")
        try await caret(h, isBefore: "> [!NOTE]")
    }

    @Test func controlsKeepTheirMeaning() async throws {
        let h = try await Harness("- [ ] a\n- b [link](#x)\n\n<details><summary>more</summary>inside</details>\n")
        defer { h.close() }
        try await doubleClick(h, "link")
        try await doubleClick(h, "more")
        try await doubleClick(h, at: "const r = document.querySelector('input').getBoundingClientRect();")
        try await doubleClick(h, "b ", modifiers: .shift)
        _ = try await h.js("document.querySelector('li').dispatchEvent(new MouseEvent('dblclick', { bubbles: true }))") // not by the user
        try await nothingHappens(h)
    }

    @Test func canBeTurnedOff() async throws {
        let h = try await Harness("some text\n")
        defer { h.close(); Preference.doubleClick.isOn = true }
        Preference.doubleClick.isOn = false
        try await doubleClick(h, "text")
        try await nothingHappens(h)
        #expect(h.preview.hasSelection)
    }

    @Test func aPageThatIsBehindGoesNowhere() async throws {
        let h = try await Harness("one\n\ntwo\n")
        defer { h.close() }
        let click = try #require(DoubleClick([1, 2, 0.5, "two\n", 0, 3] as [Any]))
        #expect(h.pipeline.sourceLocation(of: click) == 5)
        h.type("x\n\n")
        #expect(h.pipeline.sourceLocation(of: click) == nil)
        #expect(DoubleClick([1, 2, 0.5, "two\n", 0, 9] as [Any])?.word == nil && DoubleClick("x") == nil)
    }

    @Test(arguments: [0, 300, 700]) func revealsTheEndOfTheText(from line: Double) async throws {
        let h = try await Harness((0..<400).map { "word\($0) text\n\n" }.joined() + "last")
        defer { h.close() }
        h.select(h.editor.utf16Count)
        h.editor.scroll(toSyncLine: line)
        h.editor.revealCaret()
        #expect(h.editor.visibleLines().contains(800))
    }
}
