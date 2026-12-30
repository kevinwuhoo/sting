import AppKit
import TestCorpus
import Testing
@testable import AppCore

@MainActor @Suite(.serialized) struct GoToLineTests {
    init() { useOwnSettings() }

    private func press(_ command: Selector, _ h: Harness) throws {
        let field = h.controller.goToLineBar!.field, editor = try #require(field.currentEditor() as? NSTextView)
        editor.doCommand(by: command)
    }

    private func go(_ text: String, _ h: Harness) throws {
        h.controller.goToLine(nil)
        try #require(h.controller.goToLineBar?.field.currentEditor()).string = text
        try press(#selector(NSResponder.insertNewline(_:)), h)
    }

    private func isClosed(_ h: Harness) async throws { try await h.until("closed") { h.controller.goToLineBar?.isOpen == false } }

    @Test func readsLinesAndColumns() {
        for (text, line, column) in [("120", 120, 1), (" 120:7 ", 120, 7), ("0", 1, 1), ("3:0", 3, 1), ("007", 7, 1), ("99999999999999999999", .max, 1)] {
            let place = LinePlace(text)
            #expect(place?.line == line && place?.column == column, "\(text)")
        }
        for text in ["", " ", "abc", "-3", "1.5", "12a", "1:2:3", ":7", "3:", "3:x", "٣"] { #expect(LinePlace(text) == nil, "\(text)") }
    }

    @Test func goesToTheLineAndColumn() async throws {
        let long = String(repeating: "word ", count: 2_000)
        let h = try await Harness((1...400).map { $0 == 200 ? "a🙂é日b" : $0 == 300 ? long : "line \($0)" }.joined(separator: "\n") + "\n")
        defer { h.close() }
        let view = h.editor.textView
        func start(_ line: Int) -> Int { h.editor.index.start(of: line - 1) }
        for (text, location) in [("120", start(120)), ("120:3", start(120) + 2), ("200:3", start(200) + 3), ("200:5", start(200) + 5), ("7:99", start(8) - 1),
                                 ("300:9000", start(300) + 8_999), ("1", 0), ("5000", h.editor.utf16Count), ("5000:4", h.editor.utf16Count)] {
            try go(text, h)
            #expect(view.selectedRange() == NSRange(location: location, length: 0), "\(text)")
            #expect(h.controller.window!.firstResponder === view)
            try await isClosed(h)
            try await Task.sleep(for: .milliseconds(100))
            let caret = view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil), pane = h.controller.window!.convertToScreen(h.editor.convert(h.editor.contentView.frame, to: nil))
            #expect(caret.minY >= pane.minY - 1 && caret.maxY <= pane.maxY + 1, "\(text): \(caret) in \(pane)")
        }
        try go("200", h)
        try await h.until("the preview follows") { abs(h.pipeline.shown.line(for: try #require(await h.preview.position())) - 199) < 2.5 }
    }

    @Test func escapeAndNonsenseLeaveTheCaretAlone() async throws {
        let h = try await Harness(Corpus.mixed(bytes: 50_000))
        defer { h.close() }
        h.select(10, 4)
        h.scrollEditor(to: 0.5)
        let top = h.editor.contentView.bounds.minY, window = h.controller.window!
        for text in ["", "abc", "12:"] {
            try go(text, h)
            #expect(h.controller.goToLineBar!.isOpen && h.controller.goToLineBar!.field.currentEditor() != nil)
        }
        h.controller.goToLineBar!.field.currentEditor()!.string = "50"
        try press(#selector(NSResponder.cancelOperation(_:)), h)
        #expect(window.firstResponder === h.editor.textView)
        try await isClosed(h)
        #expect(h.editor.textView.selectedRange() == NSRange(location: 10, length: 4) && h.editor.contentView.bounds.minY == top)

        h.controller.goToLine(nil)
        #expect(h.controller.goToLineBar!.field.stringValue == "")
        h.controller.goToLine(nil) // again, while it is open
        try await Task.sleep(for: .milliseconds(50))
        #expect(h.controller.goToLineBar!.isOpen && h.controller.goToLineBar!.field.currentEditor() != nil)
        window.makeFirstResponder(h.editor.textView) // as a click in the text does
        try await isClosed(h)
        #expect(h.editor.textView.selectedRange() == NSRange(location: 10, length: 4))
    }

    @Test func staysInThePreview() async throws {
        let h = try await Harness(Corpus.mixed(bytes: 100_000))
        defer { h.close() }
        let item = NSMenuItem()
        item.tag = DocumentWindowController.Layout.preview.rawValue
        h.controller.changeLayout(item)
        h.controller.goToLine(nil)
        #expect(h.controller.goToLineBar?.superview === h.controller.previewPane)
        try go("600", h)
        try await isClosed(h)
        #expect(h.controller.layout == .preview && h.controller.window!.firstResponder === h.preview)
        #expect(h.editor.textView.selectedRange().location == h.editor.index.start(of: 599))
        try await h.until("the preview goes there") { abs(h.pipeline.shown.line(for: try #require(await h.preview.position())) - 599) < 2.5 }
        h.controller.goToLine(nil)
        item.tag = DocumentWindowController.Layout.editor.rawValue
        h.controller.changeLayout(item)
        try await isClosed(h)
        try go("20", h)
        #expect(h.editor.textView.selectedRange().location == h.editor.index.start(of: 19))
    }

    @Test func isInTheMenu() throws {
        let menu = MainMenu.make(recents: AppDelegate()), edit = menu.items.first { $0.title == "Edit" }!.submenu!
        let item = try #require(edit.items.first { $0.title == "Go to Line…" })
        #expect(item.keyEquivalent == "l" && item.keyEquivalentModifierMask == .command && item.action == #selector(DocumentWindowController.goToLine(_:)))
        func all(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(all) ?? []) } }
        #expect(all(menu).filter { $0.keyEquivalent == "l" && $0.keyEquivalentModifierMask == .command }.count == 1)
    }
}
