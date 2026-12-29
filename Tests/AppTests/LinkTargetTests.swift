import AppKit
import MarkdownCore
import SourceHighlighting
import Testing
@testable import AppCore
@testable import SourceEditing

@MainActor @Suite(.serialized) struct LinkTargetTests {
    init() { useOwnSettings() }

    /// `|` is the caret.
    private func draft(_ marked: String) -> Draft {
        let e = EditorView(), caret = (marked as NSString).range(of: "|").location
        e.load(marked.replacing("|", with: "", maxReplacements: 1))
        return Draft(e.text as NSString, e.index, selections: [NSRange(location: caret, length: 0)])
    }
    private func snapshot(_ text: String) -> TextSnapshot { TextSnapshot(copying: text as NSString) }
    private func html(_ text: String) -> String { snapshot(text).withUTF8(GFMDialect().render).blocks.map(\.html).joined() }

    // MARK: Where it opens

    @Test(arguments: [
        ("[a](|)", true), ("[a](|", true), ("see [a](b|c) d", true), ("![a](|)", true), ("[![a](|)](b)", true), ("- [a](|)", true), ("> [a](#|)", true), ("# [a](|)", true), ("[a [b] c](|)", true),
        ("[a](b(c|))", true), ("one\n    [a](|)", true), ("- a\n\n  [a](|)", true), ("`x` [a](|)", true), ("<details>\n\n[a](|)", true),
        ("a (|)", false), ("](|)", false), ("[a]|()", false), ("[a](b)|", false), ("[a](b) (|)", false), ("\\[a](|)", false), ("[a\\](|)", false), ("`[a](|)`", false),
        ("```\n[a](|)\n```", false), ("- ```\n  [a](|)\n  ```", false), ("---\nt: [a](|)\n---\n", false), ("a\n\n    [a](|)", false), ("<div>\n[a](|)", false), ("`a\n[b](|) c`", false), ("`a\n\n[b](|) c`", true),
    ]) func opensOnlyInAddresses(marked: String, opens: Bool) { #expect((draft(marked).address() != nil) == opens) }

    @Test func readsWhatAnAddressAsksFor() {
        func read(_ s: String, isImage: Bool = false) -> (LinkTarget.Place, String)? { LinkTarget.Place.read(s, isImage: isImage).map { ($0.place, $0.query) } }
        for (typed, place, query) in [
            ("", .files(path: "", areImages: false), ""), ("no", .files(path: "", areImages: false), "no"), ("../a%20b/no", .files(path: "../a b/", areImages: false), "no"),
            ("#set up", .headings(path: ""), "set up"), ("#a: b/c", .headings(path: ""), "a: b/c"), ("a%20b/c.md#x", .headings(path: "a b/c.md"), "x"),
        ] as [(String, LinkTarget.Place, String)] {
            #expect(read(typed)?.0 == place && read(typed)?.1 == query, "\(typed)")
        }
        for typed in ["https:", "https://example.com/a#b", "mailto:x", "file:///etc/", "/etc/", "//example.com/", "a.png#", "a?b", "<a"] { #expect(read(typed) == nil, "\(typed)") }
        #expect(read("a/b", isImage: true)?.0 == .files(path: "a/", areImages: true))
        #expect(read("#a", isImage: true) == nil)
    }

    // MARK: What it offers

    @Test func headingAnchorsAreThoseOfThePreview() async {
        let text = "# What's new?\n\n## Setup\n\n### Setup\n\n# C++ & C\n\n# Über **uns**\n\n# 🎉\n\n> # Quoted"
        let targets = await LinkTarget.headings(of: snapshot(text), as: GFMDialect())
        #expect(targets.map(\.address) == ["#whats-new", "#setup", "#setup-1", "#c--c", "#über-uns"])
        #expect(targets.map(\.hint) == ["#", "#setup", "#setup-1", "#", "#"])
        for target in targets { #expect(html(text).contains("id=\"\(target.address.dropFirst())\"")) }
        func find(_ query: String) -> [String] { LinkTarget.matching(query, in: targets).map(\.address) }
        #expect(find("whats-n") == ["#whats-new"] && find("what's") == ["#whats-new"] && find("new") == ["#whats-new"])
        #expect(find("SET") == ["#setup", "#setup-1"] && find("setup-1") == ["#setup-1"] && find("uber uns") == ["#über-uns"])
        #expect(find("").count == 5 && find("hats").isEmpty && find("zebra").isEmpty)
    }

    @Test func listsWhatIsNextToTheDocument() async throws {
        let folder = try temporaryFolder(), files = FileManager.default
        defer { try? files.removeItem(at: folder) }
        for name in ["doc.md", "b 10.md", "b 2.MD", "plan (1).txt", ".hidden.md", "x.pdf", "p#1.png", "Cafe\u{301}.mdx"] { try Data("# In \(name)".utf8).write(to: folder.appending(path: name)) }
        for name in ["im ages", ".git", "Tool.app"] { try files.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true) }
        try Data("# One\n\n# One".utf8).write(to: folder.appending(path: "im ages/one.md"))
        try files.createSymbolicLink(at: folder.appending(path: "linked"), withDestinationURL: folder.appending(path: "im ages"))

        let links = await LinkTarget.files(at: "", in: folder, areImages: false, except: folder.appending(path: "doc.md"))
        #expect(links.map(\.address) == ["b%202.MD", "b%2010.md", "Caf\u{E9}.mdx", "plan%20%281%29.txt", "im%20ages/", "linked/"])
        #expect(links.first { $0.kind == .file && $0.title.hasPrefix("Caf") }?.address.unicodeScalars.count == 8)
        let images = await LinkTarget.files(at: "", in: folder, areImages: true)
        #expect(images.map(\.address) == ["p%231.png", "im%20ages/", "linked/"])
        #expect(await LinkTarget.files(at: "im ages/", in: folder, areImages: false).map(\.address) == ["im%20ages/one.md"])
        #expect(await LinkTarget.files(at: "im ages/../", in: folder, areImages: true).count == 3)
        #expect(await LinkTarget.files(at: "none/", in: folder, areImages: false).isEmpty)
        #expect(await LinkTarget.files(at: "", in: folder, areImages: false, limit: 2).count <= 2)
        #expect(await LinkTarget.headings(ofFile: "im ages/one.md", in: folder, as: GFMDialect()).map(\.address) == ["im%20ages/one.md#one", "im%20ages/one.md#one-1"])
        #expect(await LinkTarget.headings(ofFile: "none.md", in: folder, as: GFMDialect()).isEmpty)
        #expect(await LinkTarget.headings(ofFile: "im ages/", in: folder, as: GFMDialect()).isEmpty)
    }

    @Test func escapedAddressesSurviveMarkdown() throws {
        for name in ["a b.md", "a(b.md", "a)b.md", "a&copy;.md", "100%.md", "a`b`.md", "a\\b.md", "a|b.md", "a<b>.md", "a\"b.md", "a#b?c.md", "mailto:x.md", "a*b*_c_.md", "$a$.md", "日本 語.md", "a\u{A0}b.md", "a\nb.md"] {
            let html = html("| x |\n|---|\n| `y` [t](\(LinkTarget.escaped(name))) |")
            let href = try #require(html.firstMatch(of: /href="([^"]*)"/)?.1, "\(html)"), url = try #require(URL(string: String(href), relativeTo: URL(string: "mdpreview://doc/folder/")))
            #expect(url.path(percentEncoded: false) == "/folder/" + name && html.contains(">t</a>"))
        }
    }

    // MARK: What it writes

    @Test(arguments: [
        ("[a](|)", "[a](n.md)|"), ("[a](no|) b", "[a](n.md)| b"), ("[a](no", "[a](n.md)|"), ("[a](no| b", "[a](n.md)| b"), ("[a](n|ot.md) b", "[a](n.md)| b"),
        ("[a](n|ot.md \"T\") b", "[a](n.md \"T\")| b"), ("[a](my no|)", "[a](n.md)|"), ("([a](no|))", "([a](n.md)|)"), ("[a](x (1|))", "[a](n.md)|"), ("[a](n.md|)", "[a](n.md)|"),
    ]) func replacesOnlyTheAddress(marked: String, want: String) throws {
        let marked = marked.contains("|") ? marked : marked + "|"
        let draft = draft(marked), change = try #require(draft.linking(to: "n.md", isFolder: false))
        let text = NSMutableString(string: marked.replacing("|", with: "", maxReplacements: 1))
        for edit in change.edits.reversed() { text.replaceCharacters(in: edit.range, with: edit.text) }
        text.insert("|", at: change.selections[0].location)
        #expect(text as String == want)
    }

    // MARK: The list

    private func key(_ code: UInt16, _ characters: String, _ h: Harness) {
        h.editor.textView.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: h.controller.window!.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
    }
    private func enter(_ h: Harness) { key(36, "\r", h) }
    private func type(_ s: String, _ h: Harness) { for c in s { h.type(String(c)) } }
    private func opens(_ h: Harness) async throws { try await h.until("list") { h.editor.textView.isInsertMenuVisible } }
    private func titles(_ h: Harness) -> [String] { h.editor.textView.insertMenu?.items.map(\.title) ?? [] }

    @Test func linksToAHeadingWithTheKeyboard() async throws {
        let h = try await Harness("# Setup\n\n## Setup\n\n## Other\n\n"), view = h.editor.textView, undo = h.document.undoManager!, start = h.editor.text
        defer { h.close() }
        h.select(h.editor.utf16Count)
        type("[see](", h)
        #expect(view.typedLink == nil) // no files: it has not been saved
        type("#", h)
        #expect(h.editor.text == start + "[see](#)")
        try await opens(h)
        #expect(titles(h) == ["Setup", "Setup", "Other"] && h.controller.window!.firstResponder === view && view.visibleRect.contains(view.insertMenu!.frame))
        if let path = ProcessInfo.processInfo.environment["STING_SHOTS"], let image = h.editor.bitmapImageRepForCachingDisplay(in: h.editor.bounds) {
            h.editor.cacheDisplay(in: h.editor.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(filePath: path + "/links.png"))
        }
        type("se", h)
        #expect(titles(h) == ["Setup", "Setup"])
        key(125, "\u{F701}", h)
        try await h.until("undo group") { undo.groupingLevel == 0 }
        enter(h)
        #expect(h.editor.text == start + "[see](#setup-1)" && view.selectedRange().location == h.editor.utf16Count)
        #expect(!view.isInsertMenuVisible && view.typedLink == nil)
        try await h.until("undo group") { undo.groupingLevel == 0 }
        undo.undo()
        #expect(h.editor.text == start + "[see](#se)" && !view.isInsertMenuVisible)
        try await h.settle()
    }

    @Test func goesThroughFoldersToAHeadingInAnotherFile() async throws {
        let folder = try temporaryFolder(), file = folder.appending(path: "doc.md")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appending(path: "my notes"), withIntermediateDirectories: true)
        try Data("".utf8).write(to: file)
        try Data("# First\n\n# Last".utf8).write(to: folder.appending(path: "my notes/one.md"))
        try Data().write(to: folder.appending(path: "a.png"))
        let h = try await Harness(contentsOf: file), view = h.editor.textView
        defer { h.close() }
        type("[x](", h)
        try await opens(h)
        #expect(titles(h) == ["my notes"])
        type("not", h)
        key(48, "\t", h)
        #expect(h.editor.text == "[x](my%20notes/)" && view.selectedRange().location == 15)
        try await opens(h)
        #expect(titles(h) == ["one.md"])
        type("one.md", h)
        #expect(!view.isInsertMenuVisible) // nothing left to choose
        type("#", h)
        try await opens(h)
        #expect(titles(h) == ["First", "Last"])
        type("la", h)
        let menu = view.insertMenu!, point = menu.convert(NSPoint(x: 60, y: 15), to: nil)
        menu.mouseUp(with: NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0, windowNumber: h.controller.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        #expect(h.editor.text == "[x](my%20notes/one.md#last)" && view.selectedRange().location == h.editor.utf16Count)

        type(" ![y](", h)
        try await opens(h)
        #expect(titles(h) == ["a.png", "my notes"])
        enter(h)
        #expect(h.editor.text.hasSuffix(" ![y](a.png)"))

        h.editor.update(to: "word")
        h.select(1)
        view.apply(.link)
        try await opens(h)
        #expect(h.editor.text == "[word]()")
        try await h.settle()
    }

    @Test func staysOutOfTheWay() async throws {
        let folder = try temporaryFolder(), file = folder.appending(path: "doc.md")
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("# One\n\n".utf8).write(to: file)
        try Data().write(to: folder.appending(path: "http.md"))
        let h = try await Harness(contentsOf: file), view = h.editor.textView, window = h.controller.window!
        defer { h.close() }
        func start(_ s: String = "[x](") async throws {
            h.editor.update(to: "# One\n\n")
            h.select(7)
            type(s, h)
            try await opens(h)
        }
        for leave in [{ self.key(53, "\u{1B}", h) }, { h.select(0) }, { view.moveLeft(nil) }, { self.type(")", h) }, { window.resignKey() }, { h.editor.update(to: "zero\n\n" + h.editor.text) }, { view.selectAll(nil) }, { view.deleteBackward(nil) }] {
            try await start()
            leave()
            #expect(!view.isInsertMenuVisible && view.typedLink == nil)
        }
        try await start()
        type("http", h)
        #expect(titles(h) == ["http.md"])
        type("s:", h)
        #expect(view.typedLink == nil)
        type("//example.com/#a", h)
        #expect(view.typedLink == nil && h.editor.text == "# One\n\n[x](https://example.com/#a)")

        try await start("[x](#")
        type("one", h) // complete
        #expect(!view.isInsertMenuVisible)
        enter(h)
        #expect(h.editor.text == "# One\n\n[x](#one\n)")

        // Results that come too late.
        h.editor.update(to: "# One\n\n")
        h.select(7)
        type("[x](", h)
        let loading = try #require(view.typedLink?.loading)
        h.select(0)
        await loading.value
        #expect(!view.isInsertMenuVisible && view.typedLink == nil)

        // The input method.
        try await start("[x](#")
        view.setMarkedText("on", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!view.isInsertMenuVisible && !view.insertMenuHandles(#selector(NSResponder.insertNewline(_:))))
        view.unmarkText()
        #expect(view.isInsertMenuVisible && titles(h) == ["One"])

        Preference.linkTargets.isOn = false
        defer { Preference.linkTargets.isOn = true }
        view.closeInsertMenu()
        h.editor.update(to: "")
        type("[x](#", h)
        #expect(view.typedLink == nil && h.editor.text == "[x](#)")
        try await h.settle()
    }

    @Test func aLongListFits() async throws {
        let h = try await Harness((1...2_000).map { "# Part \($0)\n\n" }.joined() + "[x](|"), view = h.editor.textView
        defer { h.close() }
        h.select(h.editor.utf16Count)
        view.deleteBackward(nil)
        view.scrollRangeToVisible(view.selectedRange())
        type("#", h)
        try await opens(h)
        let menu = view.insertMenu!
        #expect(menu.items.count == 2_000 && menu.rows == 13 && view.visibleRect.contains(menu.frame))
        type("part 1999", h)
        #expect(titles(h) == ["Part 1999"])
        enter(h)
        #expect(h.editor.text.hasSuffix("\n\n[x](#part-1999)"))
        try await h.settle()
    }
}
