import AppKit
import Testing
@testable import AppCore

/// The count is ours and the search is the system's, so most of these compare the two.
@MainActor @Suite(.serialized) struct FindCountTests {
    init() {
        _ = ownFindPasteboard
        precondition(NSPasteboard(name: .find).name != .find)
        NSPasteboard(name: .find).clearContents()
    }

    enum Pane: CaseIterable { case source, preview }

    /// One pane's find bar, driven as a user would.
    @MainActor private struct Finder {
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
        var bar: NSView? { pane == .source ? h.editor.findBarView : h.controller.previewPane.findBarView }
        var count: FindCount? { pane == .source ? h.editor.findCount : h.controller.previewPane.findCount }
        var label: String { count?.stringValue ?? "" }
        func field() throws -> NSSearchField {
            func find(_ view: NSView) -> NSSearchField? { view as? NSSearchField ?? view.subviews.lazy.compactMap(find).first }
            return try #require(bar.flatMap(find))
        }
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
            if pane == .source { try await Task.sleep(for: .milliseconds(200)) } // the bar ignores Return while it searches
            try editor().doCommand(by: #selector(NSResponder.insertNewline(_:)))
        }
        /// Chooses from the menu in the search field.
        func choose(ignoresCase: Bool, _ match: String) throws {
            func pick(_ item: NSMenuItem?) throws { let item = try #require(item); NSApp.sendAction(try #require(item.action), to: item.target, from: item) }
            let items = try #require(try field().searchMenuTemplate?.items)
            if (items[0].state == .on) != ignoresCase { try pick(items[0]) }
            try pick(items.first { $0.title == match })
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
            try await pressReturn()
            try await Task.sleep(for: .milliseconds(60))
            var places: [String] = [], labels: [String] = []
            for _ in 0..<200 {
                let place = try await place()
                if place.isEmpty || places.first == place { break }
                try await h.until("a count at \(step), \(place), label '\(label)'") { label.contains(" of ") && label != labels.last }
                places.append(place)
                labels.append(label)
                try await pressReturn()
                // The place changes, unless there is only one.
                let deadline = ContinuousClock.now + .milliseconds(150)
                while try await self.place() == place, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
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
            if pane == .preview, match == "Full Word" { continue } // the bar does not offer it there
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
        try await find.shows(pane == .source ? "" : "1 of 3") // there the bar has the total, and nothing is selected yet
        if pane == .source { try await find.pressReturn() }
        // Return may already have gone on to the second.
        try await h.until("one of three") { find.label.hasSuffix(" of 3") }
        if pane == .source {
            let before = (h.editor.text as NSString).substring(to: h.editor.textView.selectedRange().upperBound)
            #expect(find.label == "\(before.components(separatedBy: "needle").count - 1) of 3")
        }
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
        #expect(h.editor.findCount == nil && h.controller.previewPane.findCount == nil, "nothing is made before Find is used")
        for pane in Pane.allCases {
            let find = Finder(h, pane), view: NSView = pane == .source ? h.editor : h.controller.previewPane
            try find.type("needle")
            try await find.pressReturn()
            try await find.shows("1 of 1")
            for width in [1000.0, 1300, 1000] {
                window.setContentSize(NSSize(width: width, height: 600))
                window.layoutIfNeeded()
                let bar = try #require(find.bar), count = try #require(find.count)
                #expect(bar.frame.minX == 0 && count.frame.minX == bar.frame.maxX && count.frame.maxX <= view.bounds.width && count.frame.width > 80, "\(pane) \(width)")
                #expect(abs(count.frame.midY - bar.frame.midY) < 2, "\(pane) \(width)")
            }
            window.setContentSize(NSSize(width: 600, height: 600))
            window.layoutIfNeeded()
            #expect(find.count?.superview == nil && find.bar?.frame.width == view.bounds.width, "\(pane): too narrow for both")
            window.setContentSize(NSSize(width: 1000, height: 600))
            window.layoutIfNeeded()
            try await find.shows("1 of 1")
            find.perform(.hideFindInterface)
            window.layoutIfNeeded()
            #expect(find.count?.superview == nil && find.label.isEmpty, "\(pane)")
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
}
