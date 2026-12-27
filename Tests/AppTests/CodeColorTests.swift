import AppKit
import TestCorpus
import Testing
@testable import AppCore

@MainActor @Suite(.serialized) struct CodeColorTests {
    private static let count = "return document.querySelectorAll('pre > code > span').length"

    private func fence(_ language: String, _ code: String) -> String { "```\(language)\n\(code)\n```\n\n" }
    private func lines(_ n: Int) -> String { (0..<n).map { "let value\($0) = \"text\" // note" }.joined(separator: "\n") }

    /// The colours of some text, as the page draws them.
    private func color(_ h: Harness, of text: String) async throws -> String? {
        try await h.js("""
            const span = [...document.querySelectorAll('pre > code > span')].find(s => s.textContent === '\(text)');
            return span ? span.className + ' ' + getComputedStyle(span).color : null;
            """) as? String
    }
    private func isLoaded(_ h: Harness) async throws -> Bool {
        // Only a page that has the script calls the function it would start with.
        try await h.js("let started = false; preview.startColors(() => { started = true; return { look() {}, replace() {} }; }); return !started") as? Bool == true
    }

    @Test func colorsKnownLanguagesInBothAppearances() async throws {
        let h = try await Harness("- " + fence("swift", "  let a = 1").trimmingCharacters(in: .newlines).replacingOccurrences(of: "\n```", with: "\n  ```")
            + "\n\n" + fence("mermaid", "return 'plain'") + fence("", "return 'plain'") + fence("js", "return `é😀`"))
        defer { h.close() }
        h.controller.window!.appearance = NSAppearance(named: .aqua)
        try await h.until("light colours") { try await color(h, of: "let") == "code-keyword rgb(207, 34, 46)" }
        try await h.until("second block") { try await color(h, of: "`é😀`") == "code-string rgb(10, 48, 105)" }
        #expect(try await h.js("return document.querySelectorAll('pre[lang=mermaid] span, pre:not([lang]) span').length") as? Int == 0)
        #expect(try await h.pageMatchesText())
        h.controller.window!.appearance = NSAppearance(named: .darkAqua)
        try await h.until("dark colours") { try await color(h, of: "let") == "code-keyword rgb(255, 123, 114)" }
    }

    @Test func colorsAreReadable() async throws {
        let h = try await Harness(fence("swift", "let a = 1"))
        defer { h.close() }
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            h.controller.window!.appearance = NSAppearance(named: name)
            try await h.until("appearance") { try await h.js("return matchMedia('(prefers-color-scheme: dark)').matches") as? Bool == (name == .darkAqua) }
            let worst = try await h.js("""
                const e = document.createElement('span');
                document.querySelector('pre > code').append(e);
                const light = c => c.match(/\\d+/g).slice(0, 3).map(v => (v /= 255) <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4)
                  .reduce((sum, v, i) => sum + v * [0.2126, 0.7152, 0.0722][i], 0.05);
                const back = light(getComputedStyle(document.querySelector('pre')).backgroundColor);
                const all = ['comment', 'keyword', 'string', 'constant', 'function', 'type', 'name', 'inserted', 'deleted'].map(k => {
                  e.className = 'code-' + k;
                  const c = light(getComputedStyle(e).color);
                  return Math.max(c, back) / Math.min(c, back);
                });
                e.remove();
                return Math.min(...all);
                """) as? Double
            #expect(try #require(worst) >= 4.5)
        }
    }

    @Test func plainDocumentsNeverLoadTheScript() async throws {
        let h = try await Harness("text `code`\n\n" + fence("", "let a") + fence("mermaid", "graph") + fence("constructor", "x"))
        defer { h.close() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await !isLoaded(h))
        let other = try await Harness("text\n\n")
        defer { other.close() }
        other.type(fence("Swift", "let a = 1"))
        try await other.until("coloured") { try await color(other, of: "let") != nil }
        #expect(try await isLoaded(other))
    }

    /// Reads the page in the same step as each update, before anything can be drawn.
    @Test func colorsStayWhileTypingInCode() async throws {
        let h = try await Harness("text\n\n" + fence("swift", lines(12)) + "end\n")
        defer { h.close() }
        try await h.until("coloured") { try await h.js(Self.count) as? Int == 36 }
        _ = try await h.js("""
            globalThis.fewest = 1e9;
            const splice = preview.splice;
            preview.splice = (...a) => { const r = splice(...a); fewest = Math.min(fewest, document.querySelectorAll('pre > code > span').length); return r; };
            """)
        h.select((h.editor.text as NSString).range(of: "value5").location)
        for key in ["x", "y", "\n", "\"", "é"] {
            h.type(key)
            try await h.settle()
        }
        #expect(try await h.js("return fewest") as? Int ?? 0 >= 33)
        #expect(try await h.pageMatchesText())
        h.document.undoManager!.undo()
        try await h.settle()
        #expect(try await h.pageMatchesText())
        // Another language, then none.
        h.select((h.editor.text as NSString).range(of: "swift").location, 5)
        h.type("text")
        try await h.settle()
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await h.js(Self.count) as? Int == 0)
    }

    @Test func aCommentOpenedAboveChangesTheRest() async throws {
        let h = try await Harness(fence("swift", lines(60)))
        defer { h.close() }
        try await h.until("coloured") { try await color(h, of: "let") != nil }
        h.select((h.editor.text as NSString).range(of: "let value1 ").location)
        h.type("/* ")
        try await h.settle()
        #expect(try await h.js("return document.querySelectorAll('.code-keyword').length") as? Int == 1)
        h.type("*/ ")
        try await h.until("coloured again") { try await h.js("return document.querySelectorAll('.code-keyword').length") as? Int ?? 0 > 20 }
        #expect(try await h.pageMatchesText())
    }

    @Test func onlyCodeNearTheScreenIsColored() async throws {
        let h = try await Harness(String(repeating: fence("swift", lines(10)), count: 600))
        defer { h.close() }
        try await h.until("coloured") { try await color(h, of: "let") != nil }
        try await Task.sleep(for: .milliseconds(400))
        let few = try #require(try await h.js(Self.count) as? Int)
        #expect(few > 60 && few < 1500)
        try await h.pageHeightIsExact(after: "colouring")
        h.scrollEditor(to: 0.5)
        try await h.until("coloured in the middle") {
            try await h.js("""
                const inView = [...document.querySelectorAll('pre')].filter(p => { const r = p.getBoundingClientRect(); return r.bottom > 0 && r.top < innerHeight; });
                return scrollY > 5000 && inView.length > 0 && inView.every(p => p.querySelector('span'));
                """) as? Bool == true
        }
        try await h.pageHeightIsExact(after: "scrolling")
        #expect(try await h.pageMatchesText())
    }

    @Test func theOldestColorsAreGivenUp() async throws {
        let h = try await Harness(String(repeating: fence("swift", lines(100)), count: 60))
        defer { h.close() }
        try await h.until("coloured") { try await color(h, of: "let") != nil }
        _ = try await h.js("for (let y = 0; y < document.documentElement.scrollHeight; y += 600) { scrollTo(0, y); await new Promise(r => setTimeout(r, 15)); }")
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await h.js("return [document.querySelector('pre').querySelector('span') === null, [...document.querySelectorAll('pre')].at(-1).querySelector('span') !== null]") as? [Bool] == [true, true])
        #expect(try await h.pageMatchesText())
        _ = try await h.js("scrollTo(0, 0)")
        try await h.until("coloured again") { try await h.js("return document.querySelector('pre').querySelector('span') !== null") as? Bool == true }
    }

    /// Long code is coloured in pieces, and very long code not at all.
    @Test func longCodeIsColoredWhereItIsVisible() async throws {
        let h = try await Harness(fence("swift", "/* open\n" + lines(400) + "\n*/\n" + lines(3000)))
        defer { h.close() }
        try await h.until("comment") { try await h.js("return document.querySelector('.code-comment')?.textContent.startsWith('/* open')") as? Bool == true }
        h.scrollEditor(to: 0.6)
        try await h.until("coloured far down") {
            try await h.js("return [...document.querySelectorAll('.code-keyword')].some(s => { const r = s.getBoundingClientRect(); return r.top > 0 && r.top < innerHeight; })") as? Bool == true
        }
        #expect(try await h.js(Self.count) as? Int ?? .max < 2000)
        #expect(try await h.pageMatchesText())
        h.select((h.editor.text as NSString).range(of: "value1800 ").location)
        h.type("x")
        try await h.settle()
        #expect(try await h.pageMatchesText())
        #expect(try await h.js("return document.querySelectorAll('.code-keyword').length") as? Int ?? 0 > 20)
        try await h.pageHeightIsExact(after: "colouring long code")

        let huge = try await Harness(fence("swift", lines(9000)))
        defer { huge.close() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await huge.js(Self.count) as? Int == 0)
    }

    @Test func documentsCannotBreakOrAbuseIt() async throws {
        let shadows = ["createElement", "createTextNode", "getSelection", "createDocumentFragment"].map { "<form name=\"\($0)\"></form>" }.joined()
        let h = try await Harness("""
            \(shadows)

            <pre lang="swift"><code>let <b id="mine">x</b> = 1</code></pre>

            <pre lang="swift"><code><form name="firstChild"></form></code></pre>

            <pre lang="swift"></pre>

            """ + fence("swift", "let s = \"</code><img src=x onerror=alert(1)><script>\"") + fence("js", String(repeating: "a\"'`(/[", count: 20_000)) + fence("json", String(repeating: "[1,", count: 30_000)))
        defer { h.close() }
        try await h.until("coloured") { try await color(h, of: "let") != nil }
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await h.js("return document.getElementById('mine').parentNode.textContent") as? String == "let x = 1")
        #expect(try await h.js("return document.querySelectorAll('pre img, pre script').length") as? Int == 0)
        #expect(try await h.js(Self.count) as? Int ?? .max < 5000) // of a line without end only the start
        #expect(try await h.pageMatchesText())
        h.type("still works\n\n")
        try await h.settle()
        #expect(try await h.pageMatchesText())
    }

    @Test func selectedCodeKeepsItsSelection() async throws {
        let h = try await Harness(fence("swift", "let a = 1") + String(repeating: "text\n\n", count: 100) + fence("swift", "return 2"))
        defer { h.close() }
        try await h.until("coloured") { try await color(h, of: "let") != nil }
        #expect(try await color(h, of: "return") == nil)
        _ = try await h.js("getSelection().selectAllChildren([...document.querySelectorAll('code')].at(-1)); scrollTo(0, 1e6)")
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await h.js("return getSelection().toString().trim()") as? String == "return 2")
        #expect(try await color(h, of: "return") == nil)
        _ = try await h.js("getSelection().empty(); scrollBy(0, -20)")
        try await h.until("coloured later") { try await color(h, of: "return") != nil }
    }
}
