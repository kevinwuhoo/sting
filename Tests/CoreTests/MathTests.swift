import Foundation
import Testing
@testable import MarkdownCore

private func html(_ s: String) -> String {
    TextSnapshot(copying: s as NSString).withUTF8(GFMDialect().render).blocks.map(\.html).joined()
}

/// The formulas in a text, as the page finds them.
private func formulas(_ s: String) -> [String] {
    html(s).matches(of: /<span class="math( display)?"><code>([^<]*)<\/code><\/span>/).map { ($0.1 == nil ? "" : "display ") + $0.2 }
}

@Suite struct MathTests {
    @Test(arguments: [
        ("$x$", "x"), ("a $x_1 * y_1$, b", "x_1 * y_1"), ("($x$)", "x"), ("**$a_1$** _$b$_", "a_1 b"), ("$a$-$b$", "a b"),
        ("$`a_1 $", ""), ("$`x_1`$", "x_1"), ("$` x `$", " x "), ("$`\\$4`$", "\\$4"), ("$\\$4$", "\\$4"),
        ("$a\\\\b$", "a\\\\b"), ("$a\nb$", "a\nb"), ("$x$\u{3002}\u{5F0F}$y$", "x y"),
        ("$$x$$", "display x"), ("$$\na_1 \\\\\nb_1\n$$", "display \na_1 \\\\\nb_1\n"), ("a\n$$ x $$\nb", "display  x "), ("a $$x$$ b", "display x"),
        ("$$\\text{$a$}$$", "display \\text{$a$}"), ("> $$\n> x\n> $$", "display \nx\n"), ("- $x$", "x"), ("| $a_1$ |\n|---|\n| $b$ |", "a_1 b"),
        ("[see $x$](y)", "x"), ("$f[x](y)$", "f[x](y)"), ("$a<b$ $c>d$", "a&lt;b c&gt;d"),
    ])
    func finds(text: String, want: String) { #expect(formulas(text).joined(separator: " ") == want, "\(text)") }

    /// Nothing here is math, so everything must read as it did without it.
    @Test(arguments: [
        "$5 and $10", "It costs $5, or $10-$20.", "US$5, A$", "$ x $", "$x $", "$ x$", "$", "$$", "$$$", "$$$x$$$", "a $$ b $$",
        "a$x$", "$x$y", "`$x$`", "``a $x$ b``", "$5 or `6$`", "    $x$", "```\n$x$\n```", "$HOME/$USER", "$$x$", "$x$$",
        "[a](b$c$d)", "[$5](http://a.b/?x=$)", "<http://a.b/$x$>", "http://a.b/$x$", "$5 at http://a.b/x$", "<b title=\"$x$\">c</b>", "$5 <b title=\"x$\">c</b>",
        "<div>\n$x$\n</div>", "$a\n\nb$", "[r]\n\n[r]: /$x$", "![$](a$.png)",
    ])
    func leavesAlone(text: String) {
        #expect(formulas(text).isEmpty)
        // `¤` is no more special to cmark than `$` was.
        #expect(html(text).replacing("$", with: "") == html(text.replacing("$", with: "\u{E000}")).replacing("\u{E000}", with: "").replacing("%EE%80%80", with: ""))
    }

    @Test func formulasAreEscaped() {
        #expect(html("\\$x$ \\$y\\$") == "<p>$x$ $y$</p>\n")
        #expect(html("$</code><img src=x onerror=a>&$").contains("<code>&lt;/code&gt;&lt;img src=x onerror=a&gt;&amp;</code>"))
        #expect(html("![$x$](a.png)").contains("alt=\"x\""))
    }

    @Test func headingsKeepTheSourceOfAFormula() {
        let document = TextSnapshot(copying: "# Energy $E_0$" as NSString).withUTF8(GFMDialect().render)
        #expect(document.outline.map(\.title) == ["Energy E_0"])
        #expect(document.blocks[0].html.hasPrefix("<h1 id=\"energy-e_0\">"))
    }

    @Test(arguments: ["$5 ", "$a ", "$`a ", "$$a ", "$$$ ", "$x](y$ ", "\\$", "$$a $b "]) func manyDollarsTakeNoLonger(piece: String) {
        let text = TextSnapshot(copying: String(repeating: piece, count: 200_000) as NSString)
        let start = ContinuousClock.now
        _ = text.withUTF8(GFMDialect().render)
        #expect(ContinuousClock.now - start < .seconds(15)) // 0.4 s alone, but every suite runs at once; looking further would take minutes
    }
}
