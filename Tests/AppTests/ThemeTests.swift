import AppKit
import MarkdownCore
import TestCorpus
import Testing
import WebKit
@testable import AppCore
@testable import PreviewCore

@MainActor @Suite(.serialized) struct ThemeTests {
    init() {
        useOwnSettings()
        DocumentWindowController.defaults = MemoryDefaults()
        TextSize.current = TextSize.actual
        PreviewLook.theme = .github
        StyleFile.current = nil
    }

    private func css(_ h: Harness, _ selector: String, _ property: String) async throws -> String {
        try await h.js("return getComputedStyle(document.querySelector('\(selector)')).getPropertyValue('\(property)')") as? String ?? "nothing"
    }
    /// Chooses the file as the Settings window does.
    private func use(_ file: URL) throws { StyleFile.current = try StyleFile(file) }
    private func previewLine(_ h: Harness) async throws -> Double { h.pipeline.shown.line(for: try #require(await h.preview.position())) }

    private static let everything = """
        ---
        title: Everything
        ---

        # Title

        Text with `code`, a [link](https://example.com) and $x^2$.[^1]

        > quote

        > [!NOTE]
        > note

        > [!TIP]
        > tip

        > [!IMPORTANT]
        > important

        > [!WARNING]
        > warning

        > [!CAUTION]
        > caution

        - [ ] task

        | a | b |
        |---|---|
        | 1 | 2 |

        ```swift
        let a = 1 // comment
        ```

        [^1]: Note.
        """

    /// Text has to stand out from what is behind it, by the 4.5:1 of the accessibility guidelines.
    @Test(arguments: PreviewStyle.Theme.allCases, [Appearance.light, .dark]) func stylesThePageAndCanBeRead(theme: PreviewStyle.Theme, appearance: Appearance) async throws {
        Appearance.current = appearance
        PreviewLook.theme = theme
        let h = try await Harness(Self.everything)
        defer { h.close(); Appearance.current = .system }
        try await h.until("dark or light") { try await h.js("return matchMedia('(prefers-color-scheme: dark)').matches") as? Bool == (appearance == .dark) }
        try await h.until("code colours") { try await h.js("return !!document.querySelector('.code-keyword')") as? Bool == true }
        try await h.until("the formula") { try await h.js("return !!document.querySelector('.inline.drawn math')") as? Bool == true }
        // What the guide tells people to use in their own CSS.
        for selector in ["body > main > div", ".frontmatter", ".alert.note > .alert-title", ".tip", ".important", ".warning", ".caution", ".footnotes", ".inline", "pre[lang=swift]", ".code-keyword", ".code-comment"] {
            #expect(try await h.js("return !!document.querySelector('\(selector)')") as? Bool == true, "\(selector)")
        }
        let sizes: [PreviewStyle.Theme: String] = [.github: "15px", .book: "17px", .compact: "13px"]
        #expect(try await css(h, "body", "font-size") == sizes[theme])
        #expect(try await css(h, "body", "font-family").hasPrefix("ui-serif") == (theme == .book))
        #expect(try await h.js("return document.querySelectorAll('head > style').length") as? Int == (theme == .github ? 1 : 2)) // no more than needed
        let weak = try await h.js("""
            const canvas = new OffscreenCanvas(1, 1).getContext('2d', { willReadFrequently: true });
            function mix(...colors) {
              for (const c of colors) { canvas.fillStyle = c; canvas.fillRect(0, 0, 1, 1); }
              return [...canvas.getImageData(0, 0, 1, 1).data].slice(0, 3);
            }
            const light = c => c.map(x => (x /= 255) <= 0.04045 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4).reduce((sum, x, i) => sum + x * [0.2126, 0.7152, 0.0722][i], 0);
            const names = ['--text', '--muted', '--link', '--comment', '--keyword', '--string', '--constant', '--function', '--type', '--name', '--deleted'];
            const root = getComputedStyle(document.documentElement), value = n => root.getPropertyValue(n), page = value('--page');
            const pairs = names.map(n => [n, value(n), [page, value('--soft')]]).concat([['inline code', value('--text'), [page, value('--code')]]],
              ['--text', '--muted', '--link'].map(n => [n + ' on the page', value(n), [page]]),
              [...document.querySelectorAll('.alert-title')].map(t => [t.textContent, getComputedStyle(t).color, [page]]));
            return pairs.map(([name, color, behind]) => {
              const [a, b] = [light(mix(...behind, color)), light(mix(...behind))].sort((a, b) => b - a);
              return [name, (a + 0.05) / (b + 0.05)];
            }).filter(([, ratio]) => ratio < 4.5).map(p => p.join(' '));
            """) as? [String]
        #expect(weak == [])
    }

    @Test func theMenuChangesEveryWindowAndIsRemembered() async throws {
        let a = try await Harness("# Title\n\ntext\n"), b = try await Harness("text\n"), settings = SettingsWindow()
        defer { a.close(); b.close() }
        func choose(_ title: String) {
            settings.look.themeMenu.selectItem(withTitle: title)
            settings.look.themeMenu.sendAction(settings.look.themeMenu.action, to: settings.look.themeMenu.target)
        }
        b.controller.changeLayout(NSMenuItem()) // to the editor alone, which hides the preview
        #expect(settings.look.themeMenu.titleOfSelectedItem == "GitHub")
        let generation = a.pipeline.generation
        choose("Book")
        for h in [a, b] { try await h.until("Book") { try await css(h, "body", "font-size") == "17px" } }
        #expect(a.pipeline.generation == generation && a.pipeline.shownGeneration == generation) // nothing was rendered again
        #expect(SettingsWindow().look.themeMenu.titleOfSelectedItem == "Book")
        let c = try await Harness("text\n")
        #expect(try await css(c, "body", "font-size") == "17px")
        c.close()
        choose("GitHub")
        for h in [a, b] { try await h.until("GitHub") { try await css(h, "body", "font-size") == "15px" } }
        #expect(try await a.pageMatchesText())
        for theme in PreviewStyle.Theme.allCases { PreviewLook.theme = theme } // faster than the page
        a.pipeline.reload()
        PreviewLook.theme = .book // while it loads
        try await a.settle()
        try await a.until("the last one") { try await css(a, "body", "font-size") == "17px" }
    }

    /// Also when the theme changes while the window is put away and its preview has no page.
    @Test func aPreviewThatWasMadeAgainHasTheLook() async throws {
        let file = try temporaryFolder().appending(path: "own.css"), limit = WindowAbsence.limit
        try Data("p { color: rgb(1, 2, 3) }".utf8).write(to: file)
        try use(file)
        PreviewLook.theme = .book
        WindowAbsence.limit = .milliseconds(300)
        defer { WindowAbsence.limit = limit; StyleFile.current = nil }
        let f = try await FolderHarness(["a.md": "text", "b.md": "other", "c.md": "more"])
        defer { f.close() }
        func look() async throws -> String? {
            try await f.controller.preview!.call("const s = getComputedStyle(document.querySelector('p')); return document.querySelector('p').textContent + ' ' + s.fontSize + ' ' + s.color") as? String
        }
        func settle() async throws {
            f.controller.preview!.keepRenderingWhenHidden()
            try await f.settle()
        }
        await f.show("a.md")
        try await settle()
        try await f.until("the look") { try await look() == "text 17px rgb(1, 2, 3)" }
        await f.show("b.md") // in the same preview
        try await settle()
        #expect(try await look() == "other 17px rgb(1, 2, 3)")

        let old = f.controller.preview
        await f.show("c.md", inNewTab: true)
        try await f.until("freed") { f.controller.isPreviewFreed }
        #expect(f.controller.preview !== old)
        PreviewLook.theme = .compact
        f.controller.window!.tabGroup!.selectedWindow = f.controller.window
        try await settle()
        #expect(try await look() == "other 13px rgb(1, 2, 3)")
    }

    @Test(arguments: [PreviewStyle.Theme.book, .compact]) func panesScrollTogetherAndKeepTheirPlace(theme: PreviewStyle.Theme) async throws {
        let h = try await Harness(Corpus.mixed(bytes: 200_000))
        defer { h.close() }
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: h.editor) // the user drags the scroller
        h.scrollEditor(to: 0.4)
        try await h.panesAgree()
        let line = h.editor.syncLine
        PreviewLook.theme = theme
        try await h.until("the theme") { try await css(h, "body", "font-size") != "15px" }
        try await h.pageHeightIsExact(after: "the theme")
        #expect(abs(h.editor.syncLine - line) < 0.5)
        #expect(try await abs(previewLine(h) - line) < 2.5)
        #expect(try await h.js("return document.querySelectorAll('main > .loose').length") as? Int == 0)
        #expect(try await h.js("return [...document.querySelector('main').children].some(g => !g.firstChild.checkVisibility({ contentVisibilityAuto: true }))") as? Bool == true)
        for (fraction, size) in [(0.7, 18.0), (0.2, 11), (0.5, 13)] {
            h.scrollEditor(to: fraction)
            try await h.panesAgree()
            TextSize.change(to: size)
            try await h.until("the size") { try await abs(h.js("return innerWidth") as! Double - h.preview.frame.width / TextSize.zoom) < 2 }
            try await h.panesAgree()
        }
        h.preview.onUserInput()
        for fraction in [0.3, 1, 0.6] {
            _ = try await h.js("scrollTo(0, \(fraction) * document.documentElement.scrollHeight)")
            try await h.until("the source follows to \(fraction)") {
                if fraction == 1 { return h.editor.syncLine == Double(h.editor.lineCount) }
                return try await abs(previewLine(h) - h.editor.syncLine) < 2.5 && h.editor.syncLine > 1
            }
        }
    }

    @Test(arguments: PreviewStyle.Theme.allCases) func everythingFitsOnPaper(theme: PreviewStyle.Theme) async throws {
        let text = Self.everything + "\n\n```\n" + String(repeating: "long ", count: 90) + "\n```\n\n|" + String(repeating: " wide |", count: 40) + "\n|" + String(repeating: "-|", count: 40)
            + "\n\n| a | b |\n|---|---|\n" + String(repeating: "| some | words |\n", count: 200)
        let page = try await PrintPage.load(TextSnapshot(copying: text as NSString), as: GFMDialect(), folder: nil, allowsRemoteImages: false, style: PreviewStyle(theme: theme), paper: NSSize(width: 612, height: 792))
        let found = try await page.call("""
            const wide = [...document.querySelectorAll('main *')].filter(e => !e.closest('math') && e.getBoundingClientRect().right > innerWidth + 1).map(e => e.outerHTML.slice(0, 80));
            const body = getComputedStyle(document.body);
            return [body.backgroundColor, body.fontSize, document.querySelectorAll('table.rows').length, ...wide].join();
            """) as? String
        #expect(found == "rgb(255, 255, 255),14px,1")
    }

    // MARK: The user's own CSS

    @Test func ownCSSComesLastEverywhereAndFollowsTheFile() async throws {
        let folder = try temporaryFolder(), file = folder.appending(path: "my own.css")
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("body { font-size: 19px } p::before { content: 'ADDED ' } @media print { p::after { content: ' PAPER' } }".utf8).write(to: file)
        PreviewLook.theme = .book
        let h = try await Harness("text\n")
        defer { h.close() }
        try use(file)
        try await h.until("the file") { try await css(h, "body", "font-size") == "19px" }
        #expect(try await css(h, "body", "font-family").hasPrefix("ui-serif")) // the theme is still there

        #expect(try await h.document.pdf().string?.contains("ADDED text PAPER") == true)
        let print = try await PrintPage.load(TextSnapshot(copying: "text"), as: GFMDialect(), folder: nil, allowsRemoteImages: false, style: PreviewLook.loaded(), paper: NSSize(width: 612, height: 792))
        #expect(try await print.call("const s = getComputedStyle(document.body); return [s.fontSize, s.fontFamily.split(',')[0], s.backgroundColor].join()") as? String == "19px,ui-serif,rgb(255, 255, 255)")
        let page = folder.appending(path: "a.html")
        try await h.document.exportHTML(to: page)
        let html = try String(contentsOf: page, encoding: .utf8)
        let places = ["font: 15px", "ui-serif", "font-size: 19px"].map { html.range(of: $0)?.lowerBound }
        #expect(places.allSatisfy { $0 != nil } && places[0]! < places[1]! && places[1]! < places[2]!)

        try Data("body { font-size: 23px }".utf8).write(to: file, options: .atomic) // as most editors do
        try await h.until("the replaced file") { try await css(h, "body", "font-size") == "23px" }
        try Data("body { font-size: 21px }".utf8).write(to: file)
        try await h.until("the changed file") { try await css(h, "body", "font-size") == "21px" }

        // Renamed while Sting is not running. The file is no longer the one that was chosen, as an editor has replaced it since.
        try FileManager.default.moveItem(at: file, to: folder.appending(path: "renamed.css"))
        StyleFile.current = StyleFile.saved() // as the next launch does
        #expect(StyleFile.current?.name == "my own.css" && StyleFile.current?.isRead == false)
        #expect(await PreviewLook.loaded().own?.text == "body { font-size: 21px }")
        #expect(StyleFile.current?.name == "renamed.css" && StyleFile.saved()?.name == "renamed.css")
        let next = try await Harness("text\n")
        defer { next.close() }
        #expect(try await css(next, "body", "font-size") == "21px")
        StyleFile.current = nil
        try await h.until("no file") { try await css(h, "body", "font-size") == "17px" }
        #expect(StyleFile.saved() == nil)
    }

    @Test func theExampleInTheGuideWorks() async throws {
        let guide = try String(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../docs/src/content/docs/guides/themes.md"), encoding: .utf8)
        let examples = guide.split(separator: "```css\n").dropFirst().map { OwnCSS(String($0.split(separator: "```")[0])) }
        try #require(examples.count == 2 && examples.allSatisfy { !$0.isShortened })
        let page = PreviewView()
        page.setFrameSize(NSSize(width: 1400, height: 600))
        page.appearance = NSAppearance(named: .aqua)
        page.style = PreviewStyle(own: examples[1])
        try await page.loadPage(folder: nil, allowsRemoteImages: false)
        let blocks = await Renderer().render(TextSnapshot(copying: "# Title\n\n[link](a.md)"), as: GFMDialect()).blocks
        try await page.apply(#require(BlockSplice(from: [], to: blocks)), toBlockCount: 0, revealing: nil)
        #expect(try await page.call("const s = q => getComputedStyle(document.querySelector(q)); return [s('a').color, s('h1').textAlign, s('body > main > div').paddingLeft].join()") as? String == "rgb(10, 125, 90),center,150px")

        // The short one changes the headings' colour. The rest of the theme stays.
        let title = "const s = getComputedStyle(document.querySelector('h1')); return [s.color, s.fontSize, s.borderBottomWidth, getComputedStyle(document.querySelector('a')).color].join()"
        page.style = PreviewStyle()
        try await page.loadPage(folder: nil, allowsRemoteImages: false)
        try await page.apply(#require(BlockSplice(from: [], to: blocks)), toBlockCount: 0, revealing: nil)
        #expect(try await page.call(title) as? String == "rgb(31, 35, 40),30px,1px,rgb(9, 105, 218)")
        page.style = PreviewStyle(own: examples[0])
        try await page.loadPage(folder: nil, allowsRemoteImages: false)
        try await page.apply(#require(BlockSplice(from: [], to: blocks)), toBlockCount: 0, revealing: nil)
        #expect(try await page.call(title) as? String == "rgb(179, 84, 30),30px,1px,rgb(9, 105, 218)")
    }

    /// Exported files hold no more than they need, and their policy lets the browser use both style sheets.
    @Test func exportedPagesHaveTheLook() async throws {
        let style = PreviewStyle(theme: .compact, own: OwnCSS("p { color: rgb(1, 2, 3) }"))
        let data = try await HTMLExport.page(for: TextSnapshot(copying: "text"), as: GFMDialect(), named: "a", folder: nil, allowsRemoteImages: false, style: style)
        let view = WKWebView() // as a browser would show it
        view.loadHTMLString(String(decoding: data, as: UTF8.self), baseURL: nil)
        let deadline = ContinuousClock.now + .seconds(4)
        var found: String?
        while found != "13px rgb(1, 2, 3)", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            found = try? await view.callAsyncJavaScript("const p = getComputedStyle(document.querySelector('p')); return p.fontSize + ' ' + p.color", contentWorld: .page) as? String
        }
        #expect(found == "13px rgb(1, 2, 3)")
    }

    @Test func filesThatCannotBeUsed() async throws {
        let folder = try temporaryFolder(), settings = SettingsWindow()
        defer { try? FileManager.default.removeItem(at: folder) }
        let h = try await Harness("# Title\n\ntext\n")
        defer { h.close() }
        func check(_ name: String, _ data: Data, _ note: String, _ size: String, prepare: (URL) throws -> Void = { _ in }) async throws {
            let file = folder.appending(path: name)
            try data.write(to: file)
            let stored = try StyleFile(file)
            try prepare(file)
            StyleFile.current = stored
            try await h.until("\(name) was read") { stored.isRead }
            #expect(note.isEmpty ? settings.look.note.stringValue.isEmpty : settings.look.note.stringValue.contains(note), "\(name)")
            #expect(settings.look.fileMenu.titleOfSelectedItem == name)
            try await h.until("the page with \(name)") { try await css(h, "p", "font-size") == size }
            h.select(h.editor.utf16Count)
            h.type("more ")
            try await h.settle()
            #expect(try await h.pageMatchesText(), "\(name)")
        }
        let good = Data("p { font-size: 20px }".utf8), bad = "can’t be used"
        try await check("good.css", good, "", "20px")
        try await check("missing.css", good, bad, "15px") { try FileManager.default.removeItem(at: $0) }
        try await check("locked.css", good, bad, "15px") { try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: $0.path(percentEncoded: false)) }
        try await check("huge.css", good + Data(repeating: 32, count: StyleFile.maxSize), bad, "15px")
        try await check("picture.css", Data([0x89, 0x50, 0xFF, 0xFE, 0]), bad, "15px")
        try await check("empty.css", Data(), "", "15px")
        try await check("broken.css", Data("}}} p { color: ; font-size: 20px } @media { h1 { content: \"".utf8), "", "15px")
        try await check("later.css", Data("h1 { color: } p { font-size: 20px; margin: 3px 4".utf8), "", "20px")
        try await check("deep.css", good + Data(String(repeating: "a{", count: 400_000).utf8), "are ignored", "20px")
        try await check("loads.css", Data("@import 'a.css'; p { font-size: 20px; background: url(a.png) }".utf8), "are ignored", "20px")
        StyleFile.current = nil
    }

    @Test func theSettingsShowTheFileAndClearIt() async throws {
        let folder = try temporaryFolder(), file = folder.appending(path: "None")
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("@import 'x';".utf8).write(to: file)
        let settings = SettingsWindow(), look = settings.look!
        try await Task.sleep(for: .milliseconds(500)) // the row about the default app finds its lines, which changes the height once
        let height = settings.frame.height
        #expect(look.fileMenu.itemTitles == ["None", "", "Choose File…"] && look.fileMenu.indexOfSelectedItem == 0)
        look.use(file)
        #expect(look.fileMenu.itemTitles == ["None", "None", "", "Choose File…"] && look.fileMenu.indexOfSelectedItem == 1)
        _ = await PreviewLook.loaded()
        #expect(!look.note.stringValue.isEmpty && settings.frame.height > height && settings.contentView!.bounds.contains(look.note.convert(look.note.bounds, to: nil)))
        look.fileMenu.selectItem(at: 0)
        look.fileMenu.sendAction(look.fileMenu.action, to: look.fileMenu.target)
        #expect(StyleFile.current == nil && look.fileMenu.numberOfItems == 3 && settings.frame.height == height)
    }
}
