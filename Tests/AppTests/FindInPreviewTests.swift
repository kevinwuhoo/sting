import AppKit
import ObjectiveC
import Testing
@testable import AppCore

/// The find pasteboard belongs to the user, and `NSTextFinder` offers no way to use another. So in this process its
/// name leads to a private one.
@MainActor let ownFindPasteboard: Void = {
    let selector = NSSelectorFromString("pasteboardWithName:")
    let method = class_getClassMethod(NSPasteboard.self, selector)!
    typealias Function = @convention(c) (AnyObject, Selector, NSString) -> NSPasteboard
    let original = unsafeBitCast(method_getImplementation(method), to: Function.self)
    let own = "sting-tests-\(UUID().uuidString)" as NSString
    let replacement: @convention(block) (AnyObject, NSString) -> NSPasteboard = { me, name in
        original(me, selector, name as String == NSPasteboard.Name.find.rawValue ? own : name)
    }
    method_setImplementation(method, imp_implementationWithBlock(replacement))
}()

@MainActor @Suite(.serialized) struct FindInPreviewTests {
    init() {
        _ = ownFindPasteboard
        precondition(findPasteboard.name != .find)
        findPasteboard.clearContents()
    }

    private var findPasteboard: NSPasteboard { NSPasteboard(name: .find) }

    /// "needle" is in paragraphs 500, 1500 and 2500, and in a closed <details> near the end.
    private static let long = (0..<3000).map { "Paragraph \($0) of the text\($0 % 1000 == 500 ? " with a Néedle" : "")\n\n" }.joined()
        + "<details><summary>More</summary>\n\nA hidden needle\n\n</details>\n\n" + String(repeating: "tail\n\n", count: 100)

    // MARK: Driving it

    /// Sends a menu item of Edit > Find along the responder chain, as the menu does. False if it is disabled.
    @discardableResult private func perform(_ action: NSTextFinder.Action, in h: Harness) -> Bool {
        let item = NSMenuItem(title: "", action: #selector(NSTextView.performFindPanelAction(_:)), keyEquivalent: "")
        item.tag = action.rawValue
        var responder = h.controller.window!.firstResponder
        while let r = responder, !r.responds(to: item.action!) { responder = r.nextResponder }
        guard let target = responder, (target as? NSMenuItemValidation)?.validateMenuItem(item) == true else { return false }
        return target.tryToPerform(item.action!, with: item)
    }

    /// The text being edited in the find bar.
    private func field(_ h: Harness) throws -> NSTextView {
        let editor = try #require(h.controller.window!.firstResponder as? NSTextView)
        try #require(editor.isDescendant(of: try #require(h.controller.previewPane.findBarView)))
        return editor
    }

    private func search(_ text: String, in h: Harness) throws {
        let field = try field(h)
        field.selectAll(nil)
        field.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// The block with the selected text if that is in view, else -1.
    private func match(_ h: Harness) async throws -> (text: String, block: Int) {
        let found = try await h.js("""
            const s = getSelection();
            if (s.isCollapsed) return ['', -1];
            const r = s.getRangeAt(0).getBoundingClientRect();
            const all = [...document.querySelectorAll('main > div > .block')];
            return [s.toString(), r.height > 0 && r.top >= 0 && r.bottom <= innerHeight ? all.findIndex(b => b.contains(s.anchorNode)) : -1];
            """) as! [Any]
        return (found[0] as! String, found[1] as! Int)
    }

    private func expectMatch(_ h: Harness, _ block: Int, _ text: String = "needle", _ step: String = "", at location: SourceLocation = #_sourceLocation) async throws {
        do {
            try await h.until("match") { let m = try await match(h); return m.block == block && fold(m.text) == text }
        } catch is Harness.Timeout {
            Issue.record("\(step): wanted \(text) in \(block), got \(try await match(h))", sourceLocation: location)
        }
    }

    private func fold(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    private func focusPreview(_ h: Harness) { h.controller.window!.makeFirstResponder(h.preview) }

    /// As if another app had searched for it. Finders look at the pasteboard when the app becomes active.
    private func searchElsewhere(for text: String) {
        findPasteboard.clearContents()
        findPasteboard.setString(text, forType: .string)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
    }

    // MARK: Tests

    @Test func findsMatchesFarAwayAndWrapsAround() async throws {
        let h = try await Harness(Self.long)
        defer { h.close() }
        focusPreview(h)
        #expect(h.controller.previewPane.finder == nil, "nothing is made before Find is used")
        #expect(perform(.showFindInterface, in: h))
        // At once, before the page has measured its blocks.
        try search("needle", in: h)
        try await expectMatch(h, 500, "needle", "typing")
        let field = try field(h)
        for block in [1500, 2500] {
            field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            try await expectMatch(h, block, "needle", "Return")
            try await h.until("the source follows to \(block)") { abs(h.editor.syncLine - Double(2 * block)) < 40 }
            #expect(h.controller.sync!.leader == .preview)
        }
        #expect(perform(.nextMatch, in: h))
        try await expectMatch(h, 3000, "needle", "inside <details>")
        #expect(perform(.nextMatch, in: h))
        try await expectMatch(h, 500, "needle", "around the end")
        #expect(perform(.previousMatch, in: h))
        try await expectMatch(h, 3000, "needle", "around the start")
        #expect(perform(.previousMatch, in: h))
        try await expectMatch(h, 2500, "needle", "back")
        #expect(try self.field(h) === field, "the keyboard stays in the field")
        try await h.pageHeightIsExact(after: "searching")
    }

    @Test func typingKeepsTheMatchAndFollowsTheText() async throws {
        let h = try await Harness((0..<300).map { "Paragraph \($0)\n\n" }.joined())
        defer { h.close() }
        focusPreview(h)
        perform(.showFindInterface, in: h)
        for (text, block) in [("p", 0), ("para", 0), ("paragraph 2", 2), ("paragraph 25", 25), ("paragraph 251", 251)] {
            try search(text, in: h)
            try await expectMatch(h, block, text)
        }
        for text in ["zebra", ""] {
            try search("paragraph 7", in: h)
            try await h.until("a match") { try await match(h).text == "Paragraph 7" }
            try search(text, in: h)
            try await h.until("no match for '\(text)'") { try await match(h).text.isEmpty }
            perform(.nextMatch, in: h)
            #expect(try field(h).string == text)
        }
        // The finder asks the keyboard itself whether Shift is down.
        let method = class_getClassMethod(NSEvent.self, NSSelectorFromString("modifierFlags"))!
        let original = method_getImplementation(method)
        defer { method_setImplementation(method, original) }
        try search("paragraph 25", in: h)
        try await expectMatch(h, 25, "paragraph 25")
        for (modifiers, block) in [([], 250), ([], 251), (.shift, 250), (.shift, 25)] as [(NSEvent.ModifierFlags, Int)] {
            let held: @convention(block) (AnyObject) -> UInt = { _ in modifiers.rawValue }
            method_setImplementation(method, imp_implementationWithBlock(held))
            try field(h).doCommand(by: #selector(NSResponder.insertNewline(_:)))
            try await expectMatch(h, block, "paragraph 25", "\(modifiers)")
        }
        // Several keys before the page can answer.
        for text in ["p", "paragraph 1", "paragraph 19", "paragraph 199"] { try search(text, in: h) }
        try await expectMatch(h, 199, "paragraph 199")
        #expect(findPasteboard.string(forType: .string) == "paragraph 199")
    }

    @Test func barSitsAboveThePreviewAndGivesTheFocusBack() async throws {
        let h = try await Harness("One needle")
        defer { h.close() }
        let pane = h.controller.previewPane, window = h.controller.window!
        focusPreview(h)
        perform(.showFindInterface, in: h)
        let bar = try #require(pane.findBarView)
        for width in [1000.0, 800] {
            window.setContentSize(NSSize(width: width, height: 600))
            window.layoutIfNeeded()
            #expect(bar.frame.height > 0 && bar.frame.maxY == pane.bounds.height && bar.frame.width == pane.bounds.width - FindCount.width) // where the count is
            #expect(h.preview.frame == NSRect(x: 0, y: 0, width: pane.bounds.width, height: bar.frame.minY))
        }
        try field(h).doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(!pane.isFindBarVisible && bar.superview == nil && h.preview.frame == pane.bounds)
        #expect(window.firstResponder === h.preview)

        // The commands go on without the bar.
        searchElsewhere(for: "needle")
        #expect(perform(.nextMatch, in: h))
        try await expectMatch(h, 0)
        #expect(!pane.isFindBarVisible)
    }

    @Test func menuItemsAreEnabledOnlyWhenTheyDoSomething() async throws {
        let h = try await Harness("One needle\n\nTwo") { h in
            focusPreview(h)
            #expect(!perform(.showFindInterface, in: h), "there is nothing to search yet")
        }
        defer { h.close() }
        let pane = h.controller.previewPane, window = h.controller.window!
        func enabled() -> [NSTextFinder.Action] {
            let menu = MainMenu.make(recents: NSApp.delegate as? NSMenuDelegate ?? NoRecents()).items.first { $0.submenu?.title == "Edit" }?.submenu
            let items = menu?.items.first { $0.title == "Find" }?.submenu?.items ?? []
            #expect(items.count == 5)
            let target: any NSMenuItemValidation = window.firstResponder === h.preview ? pane : h.controller
            return items.filter { target.validateMenuItem($0) }.map { NSTextFinder.Action(rawValue: $0.tag)! }
        }
        focusPreview(h)
        #expect(enabled() == [.showFindInterface])
        #expect(!perform(.showReplaceInterface, in: h) && pane.finder == nil)
        searchElsewhere(for: "needle")
        #expect(enabled() == [.showFindInterface, .nextMatch, .previousMatch])
        _ = try await h.js("getSelection().selectAllChildren(document.querySelector('p'))")
        try await h.until("selection noticed") { h.preview.hasSelection }
        #expect(enabled() == [.showFindInterface, .nextMatch, .previousMatch, .setSearchString])
        _ = try await h.js("getSelection().removeAllRanges()")
        try await h.until("selection gone") { !h.preview.hasSelection }

        // With the focus in neither pane, Find works where there is only the preview.
        window.makeFirstResponder(nil)
        #expect(enabled().isEmpty)
        let previewOnly = NSMenuItem()
        previewOnly.tag = DocumentWindowController.Layout.preview.rawValue
        h.controller.changeLayout(previewOnly)
        #expect(window.firstResponder === h.preview)
        window.makeFirstResponder(nil)
        #expect(enabled() == [.showFindInterface, .nextMatch, .previousMatch])
        #expect(perform(.showFindInterface, in: h) && pane.isFindBarVisible)
    }
    private final class NoRecents: NSObject, NSMenuDelegate {}

    @Test func searchesForTheSelection() async throws {
        let h = try await Harness("First needle here\n\nSecond\n\nneedle\n\nFirst needle here\n")
        defer { h.close() }
        focusPreview(h)
        searchElsewhere(for: "something else")
        for (script, text, next) in [
            ("const t = document.querySelector('p').firstChild; getSelection().setBaseAndExtent(t, 6, t, 12)", "needle", 2),
            ("getSelection().selectAllChildren(document.querySelector('p'))", "First needle here", 3),
        ] {
            _ = try await h.js("getSelection().removeAllRanges()")
            try await h.until("no selection") { !h.preview.hasSelection }
            _ = try await h.js(script)
            try await h.until("selection noticed") { h.preview.hasSelection }
            #expect(perform(.setSearchString, in: h))
            try await h.until("'\(text)' on the pasteboard") { findPasteboard.string(forType: .string) == text }
            perform(.nextMatch, in: h)
            try await expectMatch(h, next, text.lowercased())
        }
        #expect(h.controller.previewPane.findBarView == nil, "the bar stays closed")

        // Selected, then scrolled far out of view.
        let long = try await Harness(Self.long)
        defer { long.close() }
        _ = try await long.js("const t = document.querySelectorAll('p')[1].firstChild; getSelection().setBaseAndExtent(t, 0, t, 9)")
        try await long.until("selection noticed") { long.preview.hasSelection }
        _ = try await long.js("scrollTo(0, 50000)")
        try await Task.sleep(for: .milliseconds(100))
        focusPreview(long)
        #expect(perform(.setSearchString, in: long))
        try await h.until("the text out of view") { findPasteboard.string(forType: .string) == "Paragraph" }

        // From one pane to the other, with the bar closed and open.
        for (word, block) in [("Second", 1), ("here", 0)] {
            h.controller.window!.makeFirstResponder(h.editor.textView)
            let range = (h.editor.text as NSString).range(of: word)
            h.select(range.location, range.length)
            #expect(perform(.setSearchString, in: h))
            focusPreview(h)
            _ = try await h.js("getSelection().removeAllRanges()")
            perform(.nextMatch, in: h)
            try await expectMatch(h, block, word.lowercased())
            perform(.showFindInterface, in: h)
            #expect(try field(h).string == word)
        }
    }

    @Test func searchGoesOnWhileTheTextChanges() async throws {
        let h = try await Harness(Self.long)
        defer { h.close() }
        focusPreview(h)
        perform(.showFindInterface, in: h)
        try search("needle", in: h)
        try await expectMatch(h, 500)
        try await h.until("the preview leads") { h.controller.sync!.leader == .preview }

        // An edit in the source that removes the match and adds two others.
        h.controller.window!.makeFirstResponder(h.editor.textView)
        let match = (h.editor.text as NSString).range(of: "Néedle")
        h.select(match.location, match.length)
        h.editor.onUserInput()
        h.type("thread\n\nneedle\n\nneedle")
        try await h.settle()
        try await Task.sleep(for: .milliseconds(50))
        #expect(h.controller.sync!.leader == .editor, "an edit is not a move in the preview")
        focusPreview(h)
        perform(.showFindInterface, in: h)
        for block in [501, 502, 1502, 2502, 3002, 501] {
            perform(.nextMatch, in: h)
            try await expectMatch(h, block)
        }
        _ = try await h.js("document.querySelector('details').open = false") // Find opened it
        #expect(try await h.pageMatchesText())
    }

    @Test func survivesReloadsCrashesAndLayouts() async throws {
        let h = try await Harness(Self.long)
        defer { h.close() }
        focusPreview(h)
        perform(.showFindInterface, in: h)
        try search("needle", in: h)
        try await expectMatch(h, 500)
        for step in ["remote images", "crash"] {
            if step == "crash" { h.preview.onCrash() } else { h.pipeline.allowsRemoteImages = true }
            #expect(!h.preview.hasSelection || step == "crash")
            try await Task.sleep(for: .milliseconds(20))
            try await h.settle()
            #expect(h.controller.previewPane.isFindBarVisible)
            perform(.nextMatch, in: h)
            try await h.until("a match after \(step)") { try await match(h).block >= 0 }
            try search("paragraph 77", in: h)
            try await h.until("typing after \(step)") { try await match(h).text == "Paragraph 77" }
            try search("needle", in: h)
            try await h.until("back") { try await match(h).text == "Néedle" }
        }
        let item = NSMenuItem()
        for layout in [DocumentWindowController.Layout.editor, .preview, .split] {
            item.tag = layout.rawValue
            h.controller.changeLayout(item)
            h.controller.window!.layoutIfNeeded()
            #expect(h.controller.window!.firstResponder === (layout == .preview ? h.preview : h.editor.textView))
        }
        focusPreview(h)
        try await h.settle()
        let bar = try #require(h.controller.previewPane.findBarView)
        #expect(abs(bar.frame.width + FindCount.width - h.controller.previewPane.bounds.width) < 0.01)
        #expect(perform(.nextMatch, in: h))
        try await h.until("a match after switching") { let m = try await match(h); return fold(m.text) == "needle" && m.block >= 0 }
    }

    @Test func closesWhileSearching() async throws {
        weak var pane: PreviewPane?
        for _ in 0..<3 {
            let h = try await Harness(Self.long)
            pane = h.controller.previewPane
            focusPreview(h)
            perform(.showFindInterface, in: h)
            try search("needle", in: h)
            perform(.nextMatch, in: h)
            h.close()
            #expect(pane?.finder == nil)
        }
        try await Task.sleep(for: .milliseconds(300)) // an answer that comes too late must not crash
    }

    /// Names in the document can shadow what the page's script uses.
    @Test func hostileNamesDoNotBreakIt() async throws {
        let names = ["getSelection", "getRangeAt", "contains", "open", "scrollBy", "innerHeight", "webkit", "selected"]
        let html = names.map { "<img name=\"\($0)\" id=\"\($0)\"><form name=\"\($0)\"><input name=\"\($0)\"></form>" }.joined()
        let h = try await Harness(html + "\n\n" + Self.long)
        defer { h.close() }
        focusPreview(h)
        perform(.showFindInterface, in: h)
        try search("hidden needle", in: h)
        try await expectMatch(h, 3001, "hidden needle")
        #expect(h.preview.hasSelection && h.controller.sync!.leader == .preview)
        try await h.until("the source follows") { h.editor.syncLine > 5900 }
    }
}
