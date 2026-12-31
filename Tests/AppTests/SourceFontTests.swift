import AppKit
import TestCorpus
import Testing
@testable import AppCore

@MainActor @Suite(.serialized) struct SourceFontTests {
    init() {
        useOwnSettings()
        DocumentWindowController.defaults = MemoryDefaults()
        TextSize.current = TextSize.actual
        SourceFont.family = nil
    }

    /// The families and sizes of all fonts that the text asks for.
    private func fonts(_ h: Harness) -> Set<String> {
        let storage = h.editor.textView.textStorage!
        var found: Set<String> = []
        storage.enumerateAttribute(.font, in: NSRange(location: 0, length: storage.length)) { font, _, _ in
            found.insert((font as? NSFont).map { "\($0.familyName ?? "") \($0.pointSize)" } ?? "none")
        }
        return found
    }

    @Test func changesEveryWindowAndIsNotAnEdit() async throws {
        let a = try await Harness("# Title\n\n" + String(repeating: "some words ", count: 60) + "\n"), b = try await Harness("")
        defer { a.close(); b.close(); SourceFont.family = nil }
        let usual = fonts(a), height = a.editor.textRect(ofLine: 2).height
        a.select(0)
        a.type("x")
        SourceFont.family = "Georgia"
        #expect(fonts(a) == ["Georgia 13.0"] && !a.editor.textView.isRichText)
        #expect(a.editor.textRect(ofLine: 2).height < height) // it wraps later, as the letters are narrower
        #expect(a.editor.textRect(ofLine: 2).maxX <= a.editor.textView.frame.width)
        b.type("typed")
        a.controller.makeTextBigger(nil)
        #expect(fonts(a) == ["Georgia 14.0"] && fonts(b) == ["Georgia 14.0"])
        a.document.undoManager!.undo()
        #expect(!a.editor.text.hasPrefix("x") && fonts(a) == ["Georgia 14.0"])
        #expect(a.editor.color(at: 2) == SyntaxTheme.colors[.heading])
        let c = try await Harness("new\n")
        #expect(fonts(c) == ["Georgia 14.0"])
        c.close()
        a.controller.makeTextActualSize(nil)
        SourceFont.family = nil
        #expect(fonts(a) == usual && a.editor.textRect(ofLine: 2).height == height)
        SourceFont.family = "No Such Font"
        #expect(fonts(a) == usual)
    }

    @Test func keepsThePlaceInALongDocument() async throws {
        let h = try await Harness(Corpus.mixed(bytes: 200_000))
        defer { h.close(); SourceFont.family = nil }
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: h.editor)
        h.scrollEditor(to: 0.4)
        try await h.panesAgree()
        let line = h.editor.syncLine
        SourceFont.family = "Helvetica Neue"
        #expect(abs(h.editor.syncLine - line) < 1.5)
        try await h.panesAgree()
        h.scrollEditor(to: 0.8)
        try await h.panesAgree()
    }

    @Test(arguments: ["Georgia", "Helvetica Neue", "Menlo"], ["- ", "12. ", "- [ ] ", "  - ", "\t- ", "> 1. [x] "]) func wrappedItemsLineUp(family: String, head: String) {
        SourceFont.family = family
        defer { SourceFont.family = nil }
        let editor = EditorView()
        editor.setFrameSize(NSSize(width: 500, height: 600))
        editor.textView.setFrameSize(NSSize(width: 500, height: 600))
        editor.load(head + String(repeating: "some words to wrap ", count: 14))
        let layout = editor.textView.layoutManager!, all = editor.textView.textContainer!
        layout.ensureLayout(for: all)
        var starts: [CGFloat] = []
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: all)) { frame, _, _, glyphs, _ in starts.append(frame.minX + layout.location(forGlyphAt: glyphs.location).x) }
        let words = layout.location(forGlyphAt: layout.glyphIndexForCharacter(at: head.utf16.count)).x
        #expect(starts.count > 2 && starts.dropFirst().allSatisfy { abs($0 - all.lineFragmentPadding - (words - all.lineFragmentPadding)) < 1 }, "\(starts) and \(words)")
    }

    @Test func theMenuListsWhatIsInstalled() throws {
        let setting = SettingsWindow().sourceFont, menu = setting.menu
        #expect(menu.itemTitles == ["System Monospaced"])
        func choose(_ index: Int) { menu.selectItem(at: index); menu.sendAction(menu.action, to: menu.target) }
        setting.menuNeedsUpdate(menu.menu!)
        let titles = menu.itemTitles, other = try #require(titles.firstIndex(of: "Other Fonts"))
        #expect(titles[1] == "Fixed Width" && menu.indexOfSelectedItem == 0)
        #expect(try #require(titles.firstIndex(of: "Menlo")) < other && #require(titles.firstIndex(of: "Georgia")) > other)
        choose(titles.firstIndex(of: "Georgia")!)
        #expect(SourceFont.family == "Georgia")
        let next = SettingsWindow().sourceFont
        #expect(next.menu.itemTitles == ["System Monospaced", "Georgia"] && next.menu.indexOfSelectedItem == 1)
        next.menuNeedsUpdate(next.menu.menu!)
        #expect(next.menu.titleOfSelectedItem == "Georgia" && next.menu.itemTitles == titles)
        choose(0)
        #expect(SourceFont.family == nil)
        SourceFont.family = "No Such Font"
        let gone = SettingsWindow().sourceFont
        gone.menuNeedsUpdate(gone.menu.menu!)
        #expect(gone.menu.titleOfSelectedItem == "No Such Font")
        SourceFont.family = nil
    }
}
