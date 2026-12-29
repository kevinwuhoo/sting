import AppKit
import Testing
@testable import AppCore
@testable import PreviewCore

/// The count is ours and the search is the system's, so most of these compare the two.
@MainActor @Suite(.serialized) struct FindCountTests {
    init() {
        _ = ownFindPasteboard
        precondition(NSPasteboard(name: .find).name != .find)
        NSPasteboard(name: .find).clearContents()
    }

    enum Pane: CaseIterable { case source, preview }

    /// One pane's find bar, driven as a user would.
    @MainActor struct Finder {
        let h: Harness, pane: Pane
        init(_ h: Harness, _ pane: Pane) {
            (self.h, self.pane) = (h, pane)
            perform(.showFindInterface)
        }
        func perform(_ action: NSTextFinder.Action) {
            let item = NSMenuItem()
            item.tag = action.rawValue
            if pane == .source { h.editor.textView.performFindPanelAction(item) } else { h.controller.previewPane.performFindPanelAction(item) }
        }
        var bar: FindBar? { pane == .source ? h.editor.findBar : h.controller.previewPane.findBar }
        var label: String { bar?.countLabel.stringValue ?? "" }
        func field() throws -> NSSearchField { try #require(bar).field }
        func editor() throws -> NSTextView {
            if try field().currentEditor() == nil { h.controller.window!.makeFirstResponder(try field()) }
            return try #require(try field().currentEditor() as? NSTextView)
        }
        func type(_ text: String) throws {
            let editor = try editor()
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        func pressReturn() async throws {
            try editor().doCommand(by: #selector(NSResponder.insertNewline(_:)))
        }
        /// Chooses from the menu in the search field.
        func choose(ignoresCase: Bool, _ match: String) throws {
            func pick(_ item: NSMenuItem?) throws { let item = try #require(item); NSApp.sendAction(try #require(item.action), to: item.target, from: item) }
            let items = try #require(try field().searchMenuTemplate?.items)
            if (items[0].state == .on) != ignoresCase { try pick(items[0]) }
            if pane == .source { try pick(items.first { $0.title == match }) }
        }
        /// Where the selection is.
        func place() async throws -> String {
            if pane == .source { return "\(h.editor.textView.selectedRange())" }
            return try #require(try await h.js("""
                const s = getSelection();
                if (!s.rangeCount || s.isCollapsed) return '';
                const r = document.createRange();
                r.setStart(document.querySelector('main'), 0);
                r.setEnd(s.getRangeAt(0).startContainer, s.getRangeAt(0).startOffset);
                return r.toString().length + ' ' + s.getRangeAt(0).toString();
                """) as? String)
        }
        func shows(_ text: String) async throws {
            do { try await h.until("label") { label == text } } catch { Issue.record("\(pane): wanted '\(text)', got '\(label)'") }
        }

        /// Goes through all matches with Return, back to the first. The count must agree at every step.
        func goAround(_ step: String) async throws -> Int {
            func go() async throws {
                try await pressReturn()
                await bar?.finish()
                if pane == .preview { try await Task.sleep(for: .milliseconds(30)) } // the page tells of its selection a little later
                await bar?.finish()
            }
            try await go()
            var places: [String] = [], labels: [String] = []
            for _ in 0..<200 {
                let place = try await place()
                if place.isEmpty || places.first == place { break }
                if pane == .preview { try await h.until("a count at \(step), \(place), label '\(label)'") { label.contains(" of ") && label != labels.last } }
                places.append(place)
                labels.append(label)
                try await go()
            }
            #expect(places.count < 200)
            let n = places.count, first = labels.first.flatMap { Int($0.prefix { $0 != " " }) } ?? 1
            #expect(labels == (0..<n).map { "\((first - 1 + $0) % n + 1) of \(n)" }, "\(pane) \(step) \(places)")
            return n
        }
    }

    private static let words = "foo foo_bar foobar barfoo foo-bar foo's 'foo' FOO foo1 1foo föo fooBar x.foo 漢字foo éfoo fooé (foo) foo2"

    @Test(arguments: Pane.allCases) func followsTheOptionsOfTheBar(pane: Pane) async throws {
        let h = try await Harness(Self.words)
        defer { h.close() }
        let find = Finder(h, pane)
        for (ignoresCase, match, count) in [(true, "Contains", 17), (false, "Contains", 16), (true, "Starts With", 13), (true, "Full Word", 6), (false, "Full Word", 5), (true, "Contains", 17)] {
            if pane == .preview, match != "Contains" { continue } // the bar does not offer it there
            try find.choose(ignoresCase: ignoresCase, match)
            try find.type("foo")
            let found = try await find.goAround("\(match) \(ignoresCase)")
            // In the preview "föo" counts as well while case is ignored.
            #expect(found == count + (pane == .preview && ignoresCase ? 1 : 0), "\(pane) \(match) \(ignoresCase): \(found)")
        }
    }

    @Test func findsWhatTheSystemFindsInTheSource() async throws {
        Harness.startApp()
        final class Client: NSObject, NSTextFinderClient {
            let string: String
            var selectedRanges: [NSValue] = []
            let firstSelectedRange = NSRange(), isSelectable = true, allowsMultipleSelection = true
            init(_ string: String) { self.string = string }
        }
        let text = "résumé resume\u{301} Resume aaaaa AaA e\u{301} é e straße STRASSE ss ß \u{fb01} fi don't don\u{2019}t a b a\u{a0}b a\tb a  b a\nb 漢字 字字 -x a-x --x 👍 👍🏽 I İ ı i "
        for query in ["resume", "aa", "e", "é", "strasse", "ß", "fi", "don't", "a b", "字", "-x", "👍", "i", "a ", "zebra"] {
            let pasteboard = NSPasteboard(name: .find)
            pasteboard.clearContents()
            pasteboard.setString(query, forType: .string)
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            let client = Client(text), finder = NSTextFinder()
            finder.client = client
            finder.performAction(.selectAll)
            #expect(await SourceMatches.find(FindRules(query: query), in: text) == client.selectedRanges.map(\.rangeValue), "\(query)")
        }
        // Across the edges of the pieces that are searched.
        let long = String(repeating: "x", count: (1 << 20) - 3) + "needle" + String(repeating: "y", count: 1 << 20) + "needle"
        #expect(await SourceMatches.find(FindRules(query: "needle"), in: long).map(\.location) == [(1 << 20) - 3, (2 << 20) + 3])
    }

    /// Most places are decided without the system's tokenizer. Those must agree with it.
    @Test func knowsTheEdgesOfWords() {
        let words = (Self.words + " a.a a,a 1.a 1.1 a:a a;a a-a a/a a*a* `a` a_a _a_ a\u{a0}a a\ta\na aé éa a\u{301} \u{301}a a漢 漢a 漢 a a👍a a 👍 a@a a's a\u{2019}s 'a' \"a\" #a a1 1a \u{200d}a a\u{200d} a  a\n\n1 א\"א ") as NSString
        let tokenizer = CFStringTokenizerCreate(nil, words, CFRange(location: 0, length: words.length), kCFStringTokenizerUnitWordBoundary, nil)
        var decided = 0
        for i in 0..<words.length {
            guard let isEdge = SourceMatches.isEdge(at: i, in: words) else { continue }
            decided += 1
            CFStringTokenizerGoToTokenAtIndex(tokenizer, i)
            #expect(isEdge == (CFStringTokenizerGetCurrentTokenRange(tokenizer).location == i), "\(i): \(words.substring(with: NSRange(location: max(i - 2, 0), length: min(4, words.length - max(i - 2, 0)))).debugDescription)")
        }
        #expect(decided > words.length / 2)
    }

    /// Text that is split, hidden, folded or spaced in all the ways that a page can have.
    @Test func findsWhatWebKitFindsInThePreview() async throws {
        let h = try await Harness("""
            # Nee*dle* and a needle

            A nee
            dle, a `needle`, a **need**le[^1] and Néedle, NEEDLE needleneedle.

            - needle
              - two needle
            - [ ] task needle

            | needle | b |
            |---|---|
            | nee | dle |
            | x needle | needle |

            ```
            needle  in   code
            nee
            ```

            <details><summary>More needle</summary>

            A hidden needle

            </details>

            <div hidden>needle</div>

            two  words, two
            words, **two** words, `two words`, two&nbsp;words, “two words”

            Stra&szlig;e STRASSE it’s it's ﬁne fine ½ 1/2 x<br>y x y

            > quote needle<br>needle

            <form><input name="firstChild"><input name="nextSibling">needle</form>

            [^1]: A note with a needle
            """)
        defer { h.close() }
        let find = Finder(h, .preview)
        for query in ["needle", "nee", "two words", "strasse", "it's", "it’s", "fine", "x y", "needle in code", "\"two words\"", "e", "s"] {
            try find.type(query)
            let found = try await find.goAround(query)
            #expect(found > 0 || query == "needle in code", "\(query)")
        }
    }

    @Test(arguments: Pane.allCases) func followsEditsAndTyping(pane: Pane) async throws {
        let h = try await Harness("One needle\n\ntwo needle\n\nthree needle\n")
        defer { h.close() }
        let find = Finder(h, pane)
        try find.type("needle")
        try await find.shows("1 of 3")
        try await find.pressReturn()
        try await find.shows("2 of 3")
        try find.type("zebra")
        try await find.shows("Not found")
        try find.type("")
        try await find.shows("")
        try find.type("needle")
        find.perform(.nextMatch)
        try await h.until("a match") { find.label.hasSuffix(" of 3") }
        h.select(0)
        h.type("needle\n\n")
        if pane == .preview { try await h.until("four") { find.label.hasSuffix(" of 4") || find.label == "4 found" } }
        find.perform(.nextMatch)
        try await h.until("a match of four") { find.label.hasSuffix(" of 4") }
    }

    @Test func hasRoomBesideTheBar() async throws {
        let h = try await Harness("One needle")
        defer { h.close() }
        let window = h.controller.window!
        #expect(h.editor.findBar == nil && h.controller.previewPane.findBar == nil, "nothing is made before Find is used")
        for pane in Pane.allCases {
            let find = Finder(h, pane), view: NSView = pane == .source ? h.editor : h.controller.previewPane
            try find.type("needle")
            try await find.shows("1 of 1")
            let bar = try #require(find.bar)
            for replaces in pane == .source ? [false, true] : [false] {
                if replaces { find.perform(.showReplaceInterface) }
                for width in [1000.0, 1300, 700, 500, 1000] {
                    window.setContentSize(NSSize(width: width, height: 600))
                    window.layoutIfNeeded()
                    #expect(bar.isOpaque && bar.frame.minX == 0 && bar.frame.width == view.bounds.width, "\(pane) \(width)")
                    let seen = bar.subviews.filter { !$0.isHidden }
                    for (i, one) in seen.enumerated() {
                        #expect(bar.bounds.contains(one.frame) && one.frame.width > 10, "\(pane) \(width) \(one)")
                        for other in seen[(i + 1)...] { #expect(!one.frame.intersects(other.frame), "\(pane) \(width) \(one) \(other)") }
                    }
                    #expect(bar.countLabel.isHidden == (view.bounds.width < 380))
                    if replaces { #expect(bar.replacement.frame.minX == bar.field.frame.minX && bar.replacement.frame.width == bar.field.frame.width) }
                }
            }
            find.perform(.hideFindInterface)
            window.layoutIfNeeded()
            #expect(!(pane == .source ? h.editor.isFindBarVisible : h.controller.previewPane.isFindBarVisible) && find.label.isEmpty, "\(pane)")
        }
    }

    @Test func hugeDocumentsAreCappedAndNeverWaitedFor() async throws {
        let h = try await Harness(String(repeating: "Some words with a needle in them.\n\n", count: 60_000) + "zebra")
        defer { h.close() }
        for pane in Pane.allCases {
            let find = Finder(h, pane)
            try find.type("needle")
            try await find.pressReturn()
            try await h.until("capped in \(pane), not \(find.label)") { find.label.hasSuffix(" of 1,000+") }
            // All of the text has to be read for this one, and a newer search must not wait for it.
            try find.type("zebra")
            try await Task.sleep(for: .milliseconds(170))
            let start = ContinuousClock.now
            try find.type("needle")
            try await find.pressReturn()
            try await h.until("the newer one in \(pane)") { find.label.contains("1,000+") }
            #expect(ContinuousClock.now - start < .seconds(1), "\(pane)")
            try find.type("zebra")
            try await find.pressReturn()
            try await h.until("the only one in \(pane), not \(find.label)") { find.label == "1 of 1" }
        }
    }

    @Test func replacesOneAndAll() async throws {
        let text = "a cat, a Cat\n\nconcat cat\n"
        let h = try await Harness(text)
        defer { h.close() }
        let find = Finder(h, .source)
        find.perform(.showReplaceInterface)
        let bar = try #require(find.bar)
        #expect(bar.isReplacing)
        try find.type("cat")
        try await find.shows("1 of 4")
        bar.replacement.stringValue = "cat dog"
        // performClick would stop the test process's run loop.
        func press(_ title: String) throws {
            let button = try #require(bar.subviews.compactMap { $0 as? NSButton }.first { $0.title == title })
            #expect(button.isEnabled && !button.isHidden)
            button.sendAction(button.action, to: button.target)
        }
        try press("Replace")
        try await h.until("one replaced") { h.editor.text == "a cat dog, a Cat\n\nconcat cat\n" && find.label == "2 of 4" }
        #expect(h.editor.textView.selectedRange() == NSRange(location: 13, length: 3), "the next one, not the new text")
        h.document.undoManager!.undo()
        #expect(h.editor.text == text)

        bar.replacement.stringValue = "[x]("
        try press("All")
        try await find.shows("4 replaced")
        #expect(h.editor.text == "a [x](, a [x](\n\ncon[x]( [x](\n")
        try await h.settle()
        #expect(try await h.pageMatchesText())
        h.document.undoManager!.undo()
        #expect(h.editor.text == text)
        h.document.undoManager!.redo()
        #expect(h.editor.text != text)
    }

    @Test func marksWhatIsInViewAndCleansUp() async throws {
        let h = try await Harness(String(repeating: "a needle here\n", count: 3000))
        defer { h.close() }
        let find = Finder(h, .source), layout = h.editor.textView.layoutManager!
        func isMarked(_ line: Int, _ offset: Int = 3) -> Bool { layout.temporaryAttribute(.backgroundColor, atCharacterIndex: line * 14 + offset, effectiveRange: nil) != nil }
        try find.type("needle")
        await find.bar!.finish()
        try await h.until("marked") { h.editor.window!.displayIfNeeded(); return isMarked(0) && isMarked(5) }
        #expect(!isMarked(5, 0) && !isMarked(2500))
        // Drawn, because AppKit has its own idea of a selection without the keyboard.
        func yellow(at location: Int) throws -> CGFloat {
            let view = h.editor.textView, manager = view.layoutManager!
            let glyphs = manager.glyphRange(forCharacterRange: NSRange(location: location, length: 1), actualCharacterRange: nil)
            let rect = manager.boundingRect(forGlyphRange: glyphs, in: view.textContainer!).offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            let image = try #require(view.bitmapImageRepForCachingDisplay(in: rect))
            view.cacheDisplay(in: rect, to: image)
            let corner = try #require(image.colorAt(x: 1, y: 1)?.usingColorSpace(.sRGB))
            return corner.greenComponent - corner.blueComponent
        }
        #expect(try yellow(at: 2) > 0.5 && yellow(at: 16) < 0.5 && yellow(at: 16) > 0.05)
        #expect(h.editor.color(at: 3) == .black && h.editor.color(at: 14 + 3) != .black, "only the one it is at")
        find.perform(.previousMatch)
        try await find.shows("1,000+ found")
        try await h.until("the last one") { h.editor.window!.displayIfNeeded(); return h.editor.textView.selectedRange().location == 2999 * 14 + 2 && isMarked(2995) }
        #expect(h.editor.visibleLines().contains(2999))
        find.perform(.nextMatch)
        try await find.shows("1 of 1,000+")
        #expect(h.editor.color(at: 0) == nil || isMarked(0), "syntax colours are another attribute")
        // Escape gives the keyboard back, with the match selected.
        try find.editor().doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(!h.editor.isFindBarVisible && h.controller.window!.firstResponder === h.editor.textView && h.editor.textView.selectedRange().length == 6)
        h.editor.window!.displayIfNeeded()
        #expect(![0, 5, 2995].contains { isMarked($0) })
        #expect(h.editor.textView.selectedTextAttributes[.backgroundColor] as? NSColor != .findHighlightColor)
        #expect(h.editor.color(at: 3) != .black)
    }

    /// Through the menu's way: up from the field that has the keyboard.
    @Test func menuCommandsWorkFromTheField() async throws {
        let h = try await Harness("needle needle needle")
        defer { h.close() }
        for pane in Pane.allCases {
            let find = Finder(h, pane)
            try find.type("needle")
            try await find.shows("1 of 3")
            let editor = try find.editor()
            #expect(h.controller.window!.firstResponder === editor)
            func item(_ action: NSTextFinder.Action) -> NSMenuItem {
                let item = NSMenuItem(title: "", action: #selector(NSTextView.performFindPanelAction(_:)), keyEquivalent: "")
                item.tag = action.rawValue
                return item
            }
            #expect(editor.validateMenuItem(item(.nextMatch)) && editor.validateMenuItem(item(.showReplaceInterface)) == (pane == .source))
            editor.performFindPanelAction(item(.nextMatch))
            try await find.shows("2 of 3")
        }
    }
}
