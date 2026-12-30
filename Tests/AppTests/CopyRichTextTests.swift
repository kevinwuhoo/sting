import AppKit
import MarkdownCore
import TestCorpus
import Testing
import WebKit
@testable import AppCore
@testable import PreviewCore

private func png(_ width: Int, _ height: Int, as type: NSBitmapImageRep.FileType = .png) -> Data {
    NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!.representation(using: type, properties: [:])!
}

/// Copies go to a clipboard of the test's own. Where the app uses the general one, that is replaced too, see `ownClipboard`.
@MainActor @Suite(.serialized) struct CopyRichTextTests {
    init() {
        useOwnSettings()
        _ = ownClipboard
        precondition(NSPasteboard.general.name != NSPasteboard.Name("Apple CFPasteboard general"))
    }

    /// Chooses the command, and gives the clipboard once it is there.
    private func copy(_ h: Harness) async throws -> (html: String, plain: String, rtf: NSAttributedString, rtfd: NSAttributedString?) {
        let board = NSPasteboard.general
        board.clearContents()
        h.controller.copyAsRichText(nil)
        #expect(!h.controller.canCopyAsRichText)
        try await h.until("copied", .seconds(20)) { h.controller.richTextCopy == nil }
        return (board.string(forType: .html) ?? "", board.string(forType: .string) ?? "", NSAttributedString(rtf: try #require(board.data(forType: .rtf)), documentAttributes: nil)!,
                board.data(forType: .rtfd).flatMap { NSAttributedString(rtfd: $0, documentAttributes: nil) })
    }

    private func select(_ h: Harness, _ script: String) async throws {
        h.controller.window!.makeFirstResponder(h.preview)
        _ = try await h.js("const s = getSelection(), $ = q => document.querySelector('main ' + q); \(script)")
        try await h.until("selected") { h.preview.hasSelection }
    }

    private static let everything = """
        # Title *one*

        Text with **bold**, *it*, ~~gone~~, `code`, <kbd>K</kbd>, a [link](https://example.com/?a=1&b=2), [there](#title-one), [file](other.md) and a note[^1]. $E_0$

        - [x] done
        - [ ] open
          1. deep

        3. three
        4. four

        > quote

        > [!NOTE]
        > Mind

        | a | b |
        |---|--:|
        | 1 | **2** |

        ```swift
        let x = "<b>"

          y
        ```

        ---

        <details><summary>More</summary>inside</details>

        [^1]: The note.
        """

    @Test func everyKindOfBlockInEveryForm() async throws {
        let h = try await Harness(Self.everything)
        defer { h.close() }
        let copy = try await copy(h)
        #expect(copy.plain == Self.everything)
        #expect(copy.rtfd == nil) // no pictures
        let font = "font-family: Consolas, Menlo, monospace"
        for part in [
            "<meta charset=\"utf-8\">", "<h1>Title <i>one</i></h1>", "<b>bold</b>, <i>it</i>, <s>gone</s>, <code style=\"\(font)\">code</code>, <code style=\"\(font)\">K</code>",
            "a <a href=\"https://example.com/?a=1&amp;b=2\">link</a>, there, file and a note<sup>1</sup>", "<code style=\"\(font)\">$E_0$</code>", "<li>☑ done</li>", "<li>☐ open\n<ol>\n<li>deep</li>",
            "<ol start=\"3\">", "border-left: 3px", "<b>Note</b>", "; text-align: right\"><b>2</b></td>", "\">let x = &quot;&lt;b&gt;&quot;\n\n  y\n</code></pre>", "<hr>", "<b>More</b>", "The note.",
        ] { #expect(copy.html.contains(part), "\(part) in \(copy.html)") }
        #expect(!copy.html.contains("↩") && !copy.html.contains("class=") && !copy.html.contains(" id="))

        let rtf = copy.rtf, s = rtf.string as NSString
        func at(_ word: String) -> [NSAttributedString.Key: Any] { rtf.attributes(at: s.range(of: word).location, effectiveRange: nil) }
        func traits(_ word: String) -> NSFontTraitMask { NSFontManager.shared.traits(of: at(word)[.font] as! NSFont) }
        #expect((at("Title")[.font] as? NSFont)?.pointSize == 24 && traits("one").contains([.boldFontMask, .italicFontMask]))
        #expect(traits("bold").contains(.boldFontMask) && at("gone")[.strikethroughStyle] as? Int == 1 && traits("code").contains(.fixedPitchFontMask))
        #expect((at("link")[.link] as? URL)?.absoluteString == "https://example.com/?a=1&b=2" && at("there")[.link] == nil && at("file")[.link] == nil)
        #expect(s.contains("let x = \"<b>\"\n\n  y\n") && s.contains("———"))
        // AppKit's reader makes lists of the bullets and numbers. Others may show them as they are.
        let source = String(decoding: try #require(NSPasteboard.general.data(forType: .rtf)), as: UTF8.self)
        for marker in ["1.", "3.", "4."] { #expect(source.contains("{\\listtext\t\(marker)\t}")) }
        #expect((at("three")[.paragraphStyle] as? NSParagraphStyle)?.textLists.first?.startingItemNumber == 3)
        #expect((at("deep")[.paragraphStyle] as? NSParagraphStyle)?.textLists.count == 2)
        #expect(((at("2")[.paragraphStyle] as? NSParagraphStyle)?.textBlocks.first as? NSTextTableBlock)?.startingColumn == 1 && (at("2")[.paragraphStyle] as? NSParagraphStyle)?.alignment == .right && traits("a\nb").contains(.boldFontMask))
    }

    @Test func partsOfTheSource() async throws {
        let text = "# Title\n\none **two** three\n\n- a\n- [b]\n\n[b]: https://x.com\n"
        let h = try await Harness(text)
        defer { h.close() }
        h.controller.window!.makeFirstResponder(h.editor.textView)
        func select(_ s: String) { h.editor.textView.setSelectedRange((text as NSString).range(of: s)) }
        select("**two** th")
        var c = try await copy(h)
        #expect(c.html.hasSuffix("<p><b>two</b> th</p>\n") && c.plain == "**two** th" && c.rtf.string == "two th\n")
        select("a\n- [b]")
        c = try await copy(h)
        #expect(c.html.contains("<li>a</li>\n<li><a href=\"https://x.com\">b</a></li>".replacing("x.com\"", with: "x.com/\"")) && c.plain == "a\n- [b]")
        h.editor.textView.selectedRanges = [NSRange(location: 2, length: 5), NSRange(location: 9, length: 3)].map { NSValue(range: $0) }
        c = try await copy(h)
        #expect(c.plain == "Title\none" && c.html.contains("<p>Title\none</p>"))
    }

    @Test func partsOfThePreview() async throws {
        let h = try await Harness("# The title\n\nxx **bold *word*** yy $a_b$ zz\n\n3. one\n4. two\n5. three\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```js\nlet a\nlet b\n```\n\nlast\n")
        defer { h.close() }
        try await h.preview.finishDrawings()
        // A word keeps its look and nothing else.
        try await select(h, "s.setBaseAndExtent($('em').firstChild, 1, $('em').firstChild, 3)")
        var c = try await copy(h)
        #expect(c.html.hasSuffix(">\n<b><i>or</i></b>".replacing("\n", with: "")) && c.plain == "***or***")
        try await select(h, "s.setBaseAndExtent($('h1').firstChild, 4, $('h1').firstChild, 9)")
        c = try await copy(h)
        #expect(c.html.hasSuffix("utf-8\">title") && c.plain == "title")
        // Whole blocks give their source, as after a triple click.
        try await select(h, "s.setBaseAndExtent($('h1').firstChild, 0, $('p'), 0)")
        c = try await copy(h)
        #expect(c.html.hasSuffix("<h1>The title</h1>\n") && c.plain == "# The title")
        try await select(h, "s.setBaseAndExtent($('p').firstChild, 0, $('ol').lastElementChild, 1)")
        c = try await copy(h)
        #expect(c.plain == "xx **bold *word*** yy $a_b$ zz\n\n3. one\n4. two\n5. three" && c.html.contains(">$a_b$</code> zz</p>"))
        // Items keep their numbers, and formulas are taken whole.
        try await select(h, "s.setBaseAndExtent($('li:nth-child(2)').firstChild, 0, $('li:nth-child(3)').firstChild, 3)")
        c = try await copy(h)
        #expect(c.html.contains("<ol start=\"4\"><li>two</li>\n<li>thr</li></ol>") && c.plain == "4. two\n5. thr")
        try await select(h, "s.setBaseAndExtent($('math *'), 0, $('.drawing').nextSibling, 2)")
        c = try await copy(h)
        #expect(c.html.contains(">$a_b$</code> z"))
        try await select(h, "s.setBaseAndExtent($('pre code').lastChild, 1, $('pre code').lastChild, 3)")
        c = try await copy(h)
        #expect(c.html.contains("<pre style="))
        try await select(h, "s.selectAllChildren($('tbody tr'))")
        c = try await copy(h)
        #expect(c.html.contains("<table style=") && !c.html.contains("<th"))
        // All of the page, whatever is around it
        try await select(h, "s.selectAllChildren(document.body)")
        c = try await copy(h)
        #expect(c.plain == h.editor.text.trimmingCharacters(in: .newlines) && !c.html.contains("Copy code"))
        // Nothing selected means everything, even if there is a selection in the other pane.
        h.select(2, 3)
        h.controller.window!.makeFirstResponder(h.preview)
        _ = try await h.js("getSelection().removeAllRanges()")
        try await h.until("nothing selected") { !h.preview.hasSelection }
        #expect(try await copy(h).plain == h.editor.text)
    }

    @Test func picturesArrive() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try png(30, 20).write(to: folder.appending(path: "a b.png"))
        try png(30, 20, as: .jpeg).write(to: folder.appending(path: "c.jpg"))
        try png(1000, 500, as: .tiff).write(to: folder.appending(path: "d.tiff"))
        try Data("<svg xmlns='http://www.w3.org/2000/svg' width='50' height='40'><rect width='50' height='40' fill='red'/></svg>".utf8).write(to: folder.appending(path: "e.svg"))
        try Data("secret".utf8).write(to: folder.appending(path: "secret.txt"))
        try Data("no image".utf8).write(to: folder.appending(path: "bad.png"))
        let file = folder.appending(path: "x.md")
        try Data("""
            ![one](a%20b.png) ![two](c.jpg) ![three](d.tiff) ![four](e.svg) ![a "&" b](secret.txt) ![bad](bad.png) ![web](https://example.com/a.png)

            <img src="a%20b.png" width="15"> <svg width="20" height="10"><rect width="9" height="9"/></svg>

            ```mermaid
            flowchart LR
              A[Start] --> B[End]
            ```
            """.utf8).write(to: file)
        let h = try await Harness(contentsOf: file)
        defer { h.close() }
        let c = try await copy(h)
        let types = c.html.matches(of: /<img src="data:image\/(\w+);base64,[\w+\/=]+" alt="([^"]*)"( width="\d+"( height="\d+")?)? style="max-width: 100%">/).map { "\($0.1) \($0.2)\($0.3 ?? "")" }
        #expect(types.count == 7 && types.prefix(6) == ["png one", "jpeg two", "png three", "png four width=\"50\" height=\"40\"", "png  width=\"15\"", "png  width=\"20\" height=\"10\""], "\(types)")
        #expect(types.last?.hasPrefix("png Diagram (flowchart): Start, End width=") == true)
        #expect(c.html.contains("a &quot;&amp;&quot; b bad web"))
        let path = folder.lastPathComponent
        for bad in [path, "file:", "mdpreview", "example.com", "c2VjcmV0"] { #expect(!c.html.contains(bad)) }

        var sizes: [NSSize] = []
        let rtfd = try #require(c.rtfd)
        rtfd.enumerateAttribute(.attachment, in: NSRange(location: 0, length: rtfd.length)) { value, _, _ in
            if let data = (value as? NSTextAttachment)?.fileWrapper?.regularFileContents, let image = NSImage(data: data) { sizes.append(NSSize(width: image.size.width.rounded(), height: image.size.height.rounded())) }
        }
        #expect(sizes.count == 7 && sizes.prefix(6) == [NSSize(width: 30, height: 20), NSSize(width: 30, height: 20), NSSize(width: 460, height: 230), NSSize(width: 50, height: 40), NSSize(width: 15, height: 10), NSSize(width: 20, height: 10)], "\(sizes)")
        // Office apps read these; Apple's reader leaves them out.
        let data = try #require(NSPasteboard.general.data(forType: .rtf)), rtf = String(decoding: data, as: UTF8.self)
        #expect(rtf.components(separatedBy: "{\\pict\\pngblip").count == 7 && rtf.components(separatedBy: "{\\pict\\jpegblip").count == 2)
        for text in [rtf, String(decoding: try #require(NSPasteboard.general.data(forType: .rtfd)), as: UTF8.self)] { #expect(!text.contains(path) && !text.contains("mdpreview")) }
        #expect(!c.rtf.string.contains("picture"))

        h.pipeline.allowsRemoteImages = true
        try await h.settle()
        let remote = try await copy(h)
        #expect(remote.html.contains("<img src=\"https://example.com/a.png\" alt=\"web\">") && remote.rtf.string.contains("bad web"))
    }

    @Test func imagesHaveALimit() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try (png(3, 3) + Data(count: RichText.maxImageSize)).write(to: folder.appending(path: "huge.png"))
        try (png(3, 3) + Data(count: RichText.maxImagesSize / 5)).write(to: folder.appending(path: "large.png"))
        func images(_ html: String) async throws -> Int {
            String(decoding: try await RichText.copy(of: [html], folder: folder, allowsRemoteImages: false).html, as: UTF8.self).components(separatedBy: "<img").count - 1
        }
        #expect(try await images("<img src=huge.png>") == 0)
        #expect(try await images("<img src=large.png>") == 1)
        #expect(try await images(String(repeating: "<img src=large.png>", count: 6)) == 0) // counted as often as it is used
    }

    @Test func pastingIntoStingGivesTheMarkdownBack() async throws {
        let h = try await Harness(Self.everything + "\n\ntab\there <!-- kept -->\n\n![x](data:image/png;base64,\(png(2, 2).base64EncodedString()))")
        defer { h.close() }
        #expect(try await copy(h).rtfd != nil)
        let other = EditorView()
        other.load("")
        other.textView.paste(nil)
        #expect(other.text == h.editor.text)
        // What another app copies afterwards is converted again.
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("<b>x</b>", forType: .html)
        NSPasteboard.general.setString("x", forType: .string)
        other.load("")
        other.textView.paste(nil)
        #expect(other.text == "**x**")
    }

    @Test func menuItem() async throws {
        let menu = try #require(MainMenu.make(recents: AppDelegate()).items.first { $0.submenu?.title == "Edit" }?.submenu)
        let item = try #require(menu.item(withTitle: "Copy as Rich Text"))
        #expect(item.keyEquivalent == "c" && item.keyEquivalentModifierMask == [.command, .control])
        let h = try await Harness("")
        defer { h.close() }
        #expect(!h.controller.validateMenuItem(item)) // nothing to copy
        h.type("some text")
        #expect(h.controller.validateMenuItem(item))
        h.select(0, 4)
        #expect(h.controller.validateMenuItem(item))
        #expect(h.editor.textView.supplementalTarget(forAction: item.action!, sender: nil) == nil)
        h.editor.textView.setMarkedText("ab", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!h.controller.validateMenuItem(item)) // an input method is composing
        h.editor.textView.unmarkText()
        for layout in DocumentWindowController.Layout.allCases {
            let choice = NSMenuItem()
            choice.tag = layout.rawValue
            h.controller.changeLayout(choice)
            #expect(h.controller.validateMenuItem(item))
            #expect(try await copy(h).plain.contains("text"))
        }
    }

    @Test func aNewerCopyWinsAndTheSpinnerWaits() async throws {
        let h = try await Harness(Corpus.mixed(bytes: 1_000_000))
        defer { h.close() }
        let board = NSPasteboard.general, window = h.controller.window!
        board.clearContents()
        h.controller.copyAsRichText(nil)
        #expect(window.titlebarAccessoryViewControllers.isEmpty)
        try await h.until("spinner", .seconds(10)) { window.titlebarAccessoryViewControllers.contains { $0 is CopyProgress } }
        board.clearContents()
        board.setString("newer", forType: .string)
        try await h.until("done", .seconds(20)) { h.controller.richTextCopy == nil }
        #expect(board.string(forType: .string) == "newer" && board.data(forType: .html) == nil)
        try await h.until("no spinner") { window.titlebarAccessoryViewControllers.isEmpty }
    }

    @Test func whatFailsLeavesTheClipboardAlone() async throws {
        let h = try await Harness("text")
        defer { h.close() }
        HTMLExport.timeout = .zero
        defer { HTMLExport.timeout = .seconds(30) }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("before", forType: .string)
        h.controller.copyAsRichText(nil)
        try await h.until("failed") { h.controller.richTextCopy == nil }
        #expect(NSPasteboard.general.string(forType: .string) == "before")
        try await h.until("message") { h.controller.window!.attachedSheet != nil }
        h.controller.window!.endSheet(h.controller.window!.attachedSheet!)
    }

    @Test func aLongDocumentLeavesTheAppFree() async throws {
        let text = TextSnapshot(copying: Corpus.mixed(bytes: 1_000_000) as NSString)
        var longest = Duration.zero, last = ContinuousClock.now
        let ticks = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2))
                longest = max(longest, .now - last)
                last = .now
            }
        }
        let start = ContinuousClock.now
        let copy = try await RichText.copy(of: text, as: GFMDialect(), folder: nil, allowsRemoteImages: false)
        let time = ContinuousClock.now - start
        ticks.cancel()
        print("1 MB: \(time), main thread busy for at most \(longest)")
        #expect(copy.html.count > 1_000_000 && copy.rtf != nil)
        #expect(time < .seconds(15) && longest < .milliseconds(500))
    }
}

/// The clipboard goes to apps that run scripts, so it has to be as safe as an exported file, by the same hostile documents.
@MainActor @Suite(.serialized) struct RichTextSecurityTests {
    private func richText(_ blocks: [String], remote: Bool = false) async throws -> RichText.Copy { try await RichText.copy(of: blocks, folder: nil, allowsRemoteImages: remote) }

    /// There is no content policy to help here.
    @Test func hostileDocumentsDoNothingOnTheClipboard() async throws {
        let server = try await Server(), hostile = ExportSecurityTests().armed(server)
        let parsed = await Renderer().render(TextSnapshot(copying: hostile.joined(separator: "\n\n") as NSString), as: GFMDialect()).blocks.map(\.html)
        for blocks in [hostile, [hostile.joined()], parsed] {
            let copy = try await richText(blocks)
            #expect(try await ExportSecurityTests().provoke("<!DOCTYPE html>" + String(decoding: copy.html, as: UTF8.self), server) == [])
            try checkLinks(in: copy)
        }
        #expect(server.connections == 0) // nor while copying
    }

    private func checkLinks(in copy: RichText.Copy) throws {
        guard let rtf = copy.rtf else { return } // nested too deeply
        let text = try #require(NSAttributedString(rtf: rtf, documentAttributes: nil))
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { link, _, _ in
            if let link { #expect("\(link)".contains(/^(https?|mailto):/), "\(link)") }
        }
        let source = String(decoding: rtf, as: UTF8.self)
        for field in source.matches(of: /\\fldinst\{(\w+)/) { #expect(field.1 == "HYPERLINK") }
        for bad in ["\\object", "INCLUDE", "file:", "mdpreview:"] where !ExportSecurityTests.hostile.joined().contains(bad) { #expect(!source.contains(bad)) }
    }

    /// As in `ExportSecurityTests`, with shorter lists. Styles are compared with those that the app writes.
    @Test func onlyKnownElementsAndStylesGetOnTheClipboard() async throws {
        var random = Corpus.Random(seed: 5)
        let pieces = ExportSecurityTests.hostile + ["<svg>", "</svg>", "<math>", "<mtext>", "<style>", "</style>", "<table>", "<tr>", "<td colspan='2\" onclick=x'>", "<td align='right;x:y'>", "</table>", "<a href=https://x.com/\"'>", "<b style='background:url(x)'>", "<p align=center dir=rtl class=x id=y>", "</p>", "<li>",
                                     "<ol start='3 onclick=x'>", "<ol start=7>", "<!--", "-->", "\"", "'", ">", "<", "\n\n", " ", "<pre>\n", "<details>", "<thead>", "<template>", "<noscript>", "<span class='math display'>", "\\", "{", "}", "\\field", "\0", "<img alt='<b>\"' src='data:image/png,\">'>", "<img width='1\" onerror=x' src=https://x.com/a.png>"]
        for part in 0..<8 {
            let texts = (0..<30).map { _ in (0..<12).map { _ in pieces.randomElement(using: &random)! }.joined() }
            let copy = try await richText(texts, remote: part.isMultiple(of: 2))
            try checkLinks(in: copy)
            // Parsed only: what WebKit makes of it, without loading anything.
            let browser = Browser()
            let bad = try await browser.view.callAsyncJavaScript("""
                const bad = [], page = new DOMParser().parseFromString(html, 'text/html');
                const tags = /^(a|b|blockquote|br|caption|code|dd|div|dl|dt|h[1-6]|hr|i|img|li|mark|ol|p|pre|s|sub|sup|table|tbody|td|tfoot|th|thead|tr|u|ul)$/;
                const names = /^(href|src|alt|width|height|style|start|colspan|rowspan|dir)$/;
                const style = /^((font-family: Consolas, Menlo, monospace|white-space: pre-wrap|background-color: #f6f8fa|padding: (10px|6px 12px)|margin-left: 0|padding-left: 12px|border-left: 3px solid #d0d7de|color: #59636e|border-collapse: collapse|border: 1px solid #d0d7de|text-align: (left|center|right)|max-width: 100%)(; |$))+$/;
                for (const e of page.body.querySelectorAll('*')) {
                  if (!tags.test(e.localName)) bad.push(e.localName);
                  for (const { name, value } of e.attributes) {
                    if (!names.test(name)) bad.push(name);
                    if (name === 'style' && !style.test(value)) bad.push(value);
                    if (name === 'href' && !/^(https?|mailto):/.test(value)) bad.push(value);
                    if (name === 'src' && !(remote ? /^(data:image\\/(png|jpeg|gif);base64,|https:)/ : /^data:image\\/(png|jpeg|gif);base64,/).test(value)) bad.push(value);
                    if (/^(width|height|start|colspan|rowspan)$/.test(name) && !/^\\d+%?$/.test(value)) bad.push(value);
                  }
                }
                return bad;
                """, arguments: ["html": String(decoding: copy.html, as: UTF8.self), "remote": part.isMultiple(of: 2)], in: nil, contentWorld: .page) as? [String]
            #expect(bad == [])
        }
    }
}
