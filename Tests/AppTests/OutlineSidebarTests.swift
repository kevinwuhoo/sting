import AppKit
import MarkdownCore
import TestCorpus
import Testing
@testable import AppCore

@MainActor @Suite(.serialized) struct OutlineSidebarTests {
    private static let filler = String(repeating: "Some words to read here.\n\n", count: 30)
    /// Sections A to F, with two smaller ones in B.
    private static let long = "# Title\n\n" + ["## A", "## B", "### B1", "### B2", "## C", "D\n---", "## E", "## F"].map { $0 + "\n\n" + filler }.joined()

    /// The other suites run at the same time and share the usual defaults.
    private final class MemoryDefaults: UserDefaults {
        private var values: [String: Bool] = [:]
        override func bool(forKey key: String) -> Bool { values[key] ?? false }
        override func set(_ value: Bool, forKey key: String) { values[key] = value }
    }
    init() { DocumentWindowController.defaults = MemoryDefaults() }

    private func open(_ text: String) async throws -> (Harness, OutlineSidebar) {
        let h = try await Harness(text)
        h.controller.toggleOutline(nil)
        return (h, h.controller.outline!)
    }
    private func rows(_ o: OutlineSidebar) -> [String] {
        (0..<o.list.numberOfRows).map { String(repeating: " ", count: o.list.level(forRow: $0)) + (o.list.item(atRow: $0) as! OutlineSidebar.Node).heading.title }
    }
    private func selected(_ o: OutlineSidebar) -> String? { (o.list.item(atRow: o.list.selectedRow) as? OutlineSidebar.Node)?.heading.title }
    private func row(_ title: String, _ o: OutlineSidebar) -> Int { rows(o).firstIndex { $0.trimmingCharacters(in: .whitespaces) == title } ?? -1 }
    private func layout(_ l: DocumentWindowController.Layout, _ h: Harness) {
        let item = NSMenuItem()
        item.tag = l.rawValue
        h.controller.changeLayout(item)
    }
    /// What a click or an arrow key ends up doing. Real mouse events need a running app.
    private func pick(_ title: String, _ o: OutlineSidebar) { o.list.selectRowIndexes([row(title, o)], byExtendingSelection: false) }

    @Test func isMadeWhenFirstShownAndRemembered() async throws {
        let h = try await Harness("# A\n\ntext\n")
        defer { h.close() }
        let responder = h.controller.window!.firstResponder
        #expect(h.controller.outline == nil && !h.controller.showsOutline)
        let before = (h.editor.frame.width, h.preview.frame.width)
        h.controller.toggleOutline(nil)
        #expect(h.controller.showsOutline && rows(h.controller.outline!) == ["A"])
        #expect(abs(h.editor.frame.width - h.preview.frame.width) < 3 && h.editor.frame.width < before.0)
        #expect(h.controller.window!.firstResponder === responder)

        let next = try await Harness("# B\n\n## C\n")
        defer { next.close() }
        #expect(next.controller.showsOutline)
        #expect(abs(next.editor.frame.width - next.preview.frame.width) < 3)
        try await next.until("headings") { next.controller.outline.map(rows) == ["B", " C"] }

        h.controller.toggleOutline(nil)
        #expect(!h.controller.showsOutline)
        #expect(abs(h.editor.frame.width - before.0) < 3 && abs(h.preview.frame.width - before.1) < 3)
        let last = try await Harness("# B\n")
        defer { last.close() }
        #expect(last.controller.outline == nil)
    }

    @Test func followsEditsAndKeepsWhatIsFolded() async throws {
        let (h, o) = try await open("# T\n\n## A\n\n### A1\n\n## B\n\n### B1\n\nend\n")
        defer { h.close() }
        #expect(rows(o) == ["T", " A", "  A1", " B", "  B1"])
        o.list.collapseItem(o.list.item(atRow: 1))
        #expect(rows(o) == ["T", " A", " B", "  B1"])
        func at(_ s: String) -> Int { (h.editor.text as NSString).range(of: s).location }

        h.select(at("## A\n") + 4)
        h.type("x") // only a title
        try await h.until("title") { rows(o) == ["T", " Ax", " B", "  B1"] }
        h.select(at("end"))
        h.type("Setext\n===\n\n### Z\n\n")
        try await h.until("new headings") { rows(o) == ["T", " Ax", " B", "  B1", "Setext", " Z"] }
        h.select(at("# T"), 5)
        h.type("")
        try await h.until("one less") { rows(o) == ["Ax", "B", " B1", "Setext", " Z"] }
        h.document.undoManager!.undo()
        h.editor.update(to: "# New\n\n" + h.editor.text)
        try await h.until("other programs' changes") { rows(o).first == "New" && rows(o).contains(" Ax") }
        #expect(!rows(o).contains("  A1"))
        try await h.settle()
        #expect(o.headings == h.fullRender().outline)

        h.editor.update(to: "nothing\n")
        try await h.until("empty") { !o.emptyNote.isHidden && o.list.numberOfRows == 0 }
    }

    @Test func keepsItsScrollPosition() async throws {
        let (h, o) = try await open((0..<300).map { "## H\($0)\n\ntext\n\n" }.joined())
        defer { h.close() }
        try await h.until("first highlight") { o.current != nil }
        o.contentView.scroll(to: NSPoint(x: 0, y: 3000))
        h.editor.update(to: h.editor.text + "### Last\n")
        try await h.until("new heading") { o.headings.count == 301 }
        #expect(o.contentView.bounds.minY == 3000)
    }

    @Test(arguments: [true, false]) func headingsTakeBothPanesThere(syncs: Bool) async throws {
        let (h, o) = try await open(Self.long)
        defer { h.close() }
        h.controller.sync!.isEnabled = syncs
        for title in ["C", "Title", "F", "B2", "D", "A"] {
            pick(title, o)
            let line = o.headings.first { $0.title == title }!.line
            #expect(h.editor.index.line(at: h.editor.textView.selectedRange().location) == line)
            #expect(abs(h.editor.syncLine - Double(line)) < 1)
            try await h.until("preview shows \(title)") {
                try await h.js("const r = [...document.querySelectorAll('h1,h2,h3')].find(e => e.textContent === '\(title)').getBoundingClientRect(); return r.top >= -30 && r.bottom <= innerHeight + 30") as? Bool == true
            }
            try await Task.sleep(for: .milliseconds(60))
            #expect(selected(o) == title)
        }
    }

    @Test func highlightsTheSectionInEitherPane() async throws {
        let (h, o) = try await open(Self.long)
        defer { h.close() }
        let editor = h.editor
        func want(_ line: Double) -> String? { o.headings.last { Double($0.line) <= line.rounded(.up) }?.title }
        editor.onUserInput()
        for fraction in [0.2, 0.45, 0.7, 1, 0] {
            editor.contentView.scroll(to: NSPoint(x: 0, y: fraction * (editor.textView.frame.height - editor.contentView.bounds.height)))
            try await h.until("editor at \(fraction)") { selected(o) == want(editor.syncLine) }
        }
        #expect(selected(o) == "Title")
        h.preview.onUserInput()
        for fraction in [0.3, 0.6, 1, 0] {
            _ = try await h.js("scrollTo(0, \(fraction) * (document.documentElement.scrollHeight - innerHeight))")
            try await h.until("preview at \(fraction)") {
                let p = try await h.js("return preview.position()") as! [Double]
                return selected(o) == want(h.pipeline.shown.line(for: BlockPosition(block: Int(p[0]), fraction: p[1])))
            }
        }

        // Inside a folded section its heading stands in, and the section stays folded.
        o.list.collapseItem(o.list.item(atRow: row("B", o)))
        h.controller.sync!.jump(to: o.headings.first { $0.title == "B2" }!.line)
        try await h.until("folded") { o.current?.heading.title == "B2" }
        #expect(selected(o) == "B" && row("B2", o) == -1)
        o.list.expandItem(o.list.item(atRow: row("B", o)))
        #expect(selected(o) == "B2")
    }

    @Test(arguments: [DocumentWindowController.Layout.split, .editor, .preview], [true, false])
    func foldingMovesOnlyTheSidebar(in l: DocumentWindowController.Layout, byButton: Bool) async throws {
        let (h, o) = try await open(Self.long.replacingOccurrences(of: "### B2", with: "#### B1x\n\n\(Self.filler)### B2"))
        defer { h.close() }
        layout(l, h)
        let line = o.headings.first { $0.title == "B1x" }!.line + 9
        h.select(h.editor.index.start(of: line))
        h.controller.sync!.jump(to: line)
        try await h.until("highlight") { selected(o) == "B1x" }
        func scrollY() async throws -> Double { try await h.js("return scrollY") as! Double }
        if l != .editor { try await h.until("preview") { try await scrollY() > 1000 } }
        try await Task.sleep(for: .milliseconds(150))
        // The page still swaps guessed heights for real ones, which changes its scroll offset but not what is seen.
        try await h.pageHeightIsExact(after: "jump")
        let caret = h.editor.textView.selectedRange(), y = h.editor.contentView.bounds.minY, previewY = try await scrollY()

        func fold(_ title: String, _ closes: Bool) {
            let item = o.list.item(atRow: row(title, o))
            if byButton {
                o.layoutSubtreeIfNeeded()
                let button = o.list.rowView(atRow: row(title, o), makeIfNecessary: true)!.subviews.compactMap { $0 as? NSButton }.first!
                button.sendAction(button.action, to: button.target) // performClick would stop the test process's run loop
            } else if closes { o.list.collapseItem(item) } else { o.list.expandItem(item) }
            #expect(o.list.isItemExpanded(item) == !closes)
        }
        let steps = [("B1", true, "B1"), ("B", true, "B"), ("Title", true, "Title"), ("Title", false, "B"), ("B", false, "B1"), ("B1", false, "B1x")]
        for (title, closes, standIn) in steps {
            fold(title, closes)
            try await Task.sleep(for: .milliseconds(60))
            #expect(selected(o) == standIn && o.current?.heading.title == "B1x")
            #expect(h.editor.textView.selectedRange() == caret && h.editor.contentView.bounds.minY == y)
            #expect(try await scrollY() == previewY)
        }
        o.list.collapseItem(nil, collapseChildren: true) // Option-click
        #expect(selected(o) == "Title" && h.editor.textView.selectedRange() == caret)
        o.list.expandItem(nil, expandChildren: true)
        #expect(selected(o) == "B1x" && h.editor.textView.selectedRange() == caret)
        fold("B", true)
        pick("C", o) // a real pick still works
        #expect(h.editor.index.line(at: h.editor.textView.selectedRange().location) == o.headings.first { $0.title == "C" }!.line)
    }

    @Test func keepsTheWindowAndTheSplit() async throws {
        let (h, o) = try await open(Self.long)
        defer { h.close() }
        let window = h.controller.window!, view = (window.contentViewController as! NSSplitViewController).splitView
        func widths() -> [Double] { window.layoutIfNeeded(); return [h.editor.frame.width, h.preview.frame.width] }
        func isNear(_ a: [Double], _ b: [Double]) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= 1 } }

        h.controller.toggleOutline(nil)
        view.setPosition(430, ofDividerAt: 0)
        let hidden = widths()
        for _ in 0..<5 { h.controller.toggleOutline(nil); h.controller.toggleOutline(nil) }
        #expect(isNear(widths(), hidden))
        for l in [DocumentWindowController.Layout.editor, .preview] {
            layout(l, h)
            h.controller.toggleOutline(nil)
            h.controller.toggleOutline(nil)
            layout(.split, h)
            #expect(isNear(widths(), hidden))
            layout(l, h)
            h.controller.toggleOutline(nil)
            layout(.split, h)
            let shown = widths()
            #expect(abs(shown[0] / (shown[0] + shown[1]) - hidden[0] / (hidden[0] + hidden[1])) < 0.002)
            #expect(abs(o.frame.width - OutlineSidebar.width) <= 1)
            h.controller.toggleOutline(nil)
            #expect(isNear(widths(), hidden))
        }

        window.setFrame(NSRect(x: 100, y: 100, width: 520, height: 400), display: false)
        window.layoutIfNeeded()
        let frame = window.frame, narrow = widths()
        for l in [DocumentWindowController.Layout.split, .editor, .preview, .split] {
            layout(l, h)
            h.controller.toggleOutline(nil)
            window.layoutIfNeeded()
            #expect(window.frame == frame && o.frame.width >= 140)
            layout(.split, h)
            window.layoutIfNeeded()
            #expect(window.frame == frame && h.editor.frame.width >= 180 && h.preview.frame.width >= 180)
            h.controller.toggleOutline(nil)
            #expect(window.frame == frame && isNear(widths(), narrow))
        }
    }

    @Test func shortTextFollowsTheCaret() async throws {
        let (h, o) = try await open("---\nt: x\n---\n\n# A\n\ntext\n\n# B\n\ntext\n")
        defer { h.close() }
        try await h.until("title") { selected(o) == "A" }
        pick("B", o)
        h.select((h.editor.text as NSString).length)
        h.type("y")
        try await h.settle()
        #expect(selected(o) == "B")
        h.select((h.editor.text as NSString).range(of: "text").location)
        try await h.until("back") { selected(o) == "A" }
    }

    @Test func worksWithoutThePreview() async throws {
        let (h, o) = try await open(Self.long)
        defer { h.close() }
        layout(.editor, h)
        let shown = h.pipeline.shownGeneration
        h.select(0)
        h.type("# New\n\n## Sub\n\n")
        try await h.until("new heading") { rows(o).first == "New" }
        o.list.collapseItem(o.list.item(atRow: 0))
        #expect(h.pipeline.shownGeneration == shown)
        #expect(o.headings == h.fullRender().outline)
        pick("E", o)
        #expect(abs(h.editor.syncLine - Double(o.headings.first { $0.title == "E" }!.line)) < 1)
        h.editor.textView.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(250))
        h.editor.textView.unmarkText()
        try await h.until("composed") { o.headings == h.fullRender().outline }

        h.controller.toggleOutline(nil)
        h.type("\n\n# Hidden\n\n")
        h.controller.toggleOutline(nil)
        try await h.until("shown again") { row("Hidden", o) >= 0 }
        layout(.split, h)
        #expect(o.headings == h.fullRender().outline) // not what the preview showed before
        try await h.settle()
        #expect(o.headings == h.fullRender().outline && Array(rows(o)[..<2]) == ["New", "Title"])
        layout(.preview, h)
        pick("C", o)
        try await h.until("preview jumps") {
            try await h.js("const r = [...document.querySelectorAll('h2')].find(e => e.textContent === 'C').getBoundingClientRect(); return r.top >= -30 && r.bottom <= innerHeight + 30") as? Bool == true
        }
    }

    @Test func tellsVoiceOverWhatItIs() async throws {
        let (h, o) = try await open("# A\n\n## B\n")
        defer { h.close() }
        o.layoutSubtreeIfNeeded()
        #expect(o.list.accessibilityLabel() == "Table of contents")
        let cell = o.list.view(atColumn: 0, row: 1, makeIfNecessary: true) as! NSTableCellView
        #expect(cell.textField?.accessibilityLabel() == "B, heading level 2")
        let items = h.controller.window!.toolbar!.items
        #expect(items.first?.label == "Table of Contents")
        #expect(items.first?.image?.accessibilityDescription == "Table of Contents")
    }
}
