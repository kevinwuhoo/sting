import Foundation
import Testing
@testable import MarkdownCore

private func markdown(_ html: String) -> String? { PastedMarkdown(html: html)?.text }

/// Runs where the app does it, on the main thread. The HTML is what each app puts on the clipboard, shortened.
@MainActor @Suite struct PastedMarkdownTests {
    @Test func chrome() {
        let style = "color: rgb(31, 35, 40); font-family: -apple-system, &quot;Segoe UI&quot;; font-size: 16px; font-weight: 400; white-space: normal; text-decoration-thickness: initial;"
        #expect(markdown("""
            <meta charset='utf-8'><h2 style="box-sizing: border-box; font-weight: 600; \(style)">Set up<a class="headerlink" href="https://x.com/#set-up">¶</a></h2>
            <p style="\(style)">Run<span> </span><code style="font-family: monospace; white-space: break-spaces;">make</code>, <strong style="font-weight: 600;">then</strong><span>&nbsp;</span>read <a href="https://x.com/a_(b)">the <em>guide</em></a>.<br>Not <del>that</del>.</p>
            <ul style="\(style)"><li>One<ul><li>Inner</li></ul></li>
            <li>Two</li></ul><ol start="3"><li><p>a</p><p>b</p></li><li><p>c</p></li></ol>
            <blockquote><p>Said<p>twice</blockquote><pre><code class="hljs language-swift"><span class="hljs-keyword">let</span> a = "`"
            </code></pre><hr><p><img src="https://x.com/i.png" alt="A [pic]"><img src="data:image/png;base64,AAAA" alt="no"></p>
            """) == """
            ## Set up

            Run `make`, **then** read [the *guide*](https://x.com/a_(b)).\\
            Not ~~that~~.

            - One
              - Inner
            - Two

            3. a

               b

            4. c

            > Said
            >
            > twice

            ```swift
            let a = "`"
            ```

            ---

            ![A \\[pic\\]](https://x.com/i.png)
            """.replacing("A \\[pic\\]", with: "A [pic]"))
    }

    @Test func safari() {
        #expect(markdown("""
            <span style="caret-color: rgb(0, 0, 0); font-family: Helvetica; font-weight: 400; text-decoration: none; display: inline !important; float: none;">See<span class="Apple-converted-space">&nbsp;</span></span>\
            <b style="font-family: Helvetica;">this</b><span style="font-weight: 400;"><span class="Apple-converted-space">&nbsp;</span>one</span><br class="Apple-interchange-newline">
            """) == "See **this** one")
    }

    @Test func githubTasks() {
        #expect(markdown("""
            <meta charset='utf-8'><ul class="contains-task-list"><li class="task-list-item"><input type="checkbox" class="task-list-item-checkbox" checked=""><span> </span>Done</li>
            <li class="task-list-item"><input type="checkbox"> <strong>Open</strong><ol><li>First</li></ol></li></ul>
            """) == "- [x] Done\n- [ ] **Open**\n  1. First")
    }

    @Test func googleDocs() {
        #expect(markdown("""
            <meta charset='utf-8'><meta charset="utf-8"><b style="font-weight:normal;" id="docs-internal-guid-1a2b"><h1 dir="ltr" style="line-height:1.38;margin-top:20pt;"><span style="font-size:20pt;font-family:Arial,sans-serif;font-weight:400;font-style:normal;text-decoration:none;white-space:pre;white-space:pre-wrap;">Plan</span></h1>\
            <p dir="ltr"><span style="font-weight:400;font-style:normal;text-decoration:none;white-space:pre-wrap;">Some </span><span style="font-weight:700;font-style:normal;white-space:pre-wrap;">bold </span><span style="font-weight:700;font-style:italic;white-space:pre-wrap;">and italic</span><span style="font-weight:400;font-style:normal;white-space:pre-wrap;"> and </span><span style="font-weight:400;text-decoration:line-through;white-space:pre-wrap;">old</span><span style="font-weight:400;white-space:pre-wrap;"> text</span></p><br>\
            <ul style="margin-top:0;"><li dir="ltr" style="list-style-type:disc;font-weight:400;white-space:pre;" aria-level="1"><p dir="ltr" role="presentation"><span style="font-weight:400;white-space:pre-wrap;">One</span></p></li>\
            <ul><li dir="ltr" aria-level="2"><p dir="ltr" role="presentation"><a href="https://x.com/" style="text-decoration:none;"><span style="font-weight:400;text-decoration:underline;white-space:pre-wrap;">Two</span></a></p></li></ul></ul>\
            <ul><li dir="ltr" role="checkbox" aria-checked="true" aria-level="1"><img src="data:image/png;base64,iVBOR" width="17px" alt="checked" aria-roledescription="checkbox" /><p role="presentation"><span>Task</span></p></li></ul></b><br class="Apple-interchange-newline">
            """) == """
            # Plan

            Some **bold *and italic*** and ~~old~~ text

            - One
              - [Two](https://x.com/)

            * [x] Task
            """)
    }

    @Test func word() {
        func item(_ level: Int, _ marker: String, _ text: String) -> String {
            """
            <p class=MsoListParagraphCxSpFirst style='margin-left:.5in;mso-add-space:auto;text-indent:-.25in;mso-list:l0 level\(level) lfo1'><![if !supportLists]><span
            style='font-family:Symbol;mso-fareast-font-family:Symbol'><span style='mso-list:Ignore'>\(marker)<span
            style='font:7.0pt "Times New Roman"'>&nbsp;&nbsp;&nbsp; </span></span></span><![endif]>\(text)<o:p></o:p></p>

            """
        }
        #expect(markdown("""
            <html xmlns:o="urn:schemas-microsoft-com:office:office" xmlns:w="urn:schemas-microsoft-com:office:word">
            <head><meta http-equiv=Content-Type content="text/html; charset=utf-8"><meta name=Generator content="Microsoft Word 15">
            <!--[if gte mso 9]><xml><w:WordDocument><w:View>Normal</w:View></w:WordDocument></xml><![endif]-->
            <style><!-- p.MsoNormal {margin:0in; font-family:"Aptos",sans-serif;} --></style></head>
            <body lang=EN-US style='tab-interval:.5in'><!--StartFragment-->
            <h1>Caf&eacute; <span style='mso-spacerun:yes'>  </span>menu<o:p></o:p></h1>
            <p class=MsoNormal>Text over
            two <b>lines<o:p></o:p></b></p><p class=MsoNormal><o:p>&nbsp;</o:p></p>
            \(item(1, "·", "One"))\(item(2, "o", "Inner"))\(item(1, "·", "Two"))<p class=MsoNormal>Then</p>\(item(1, "1.", "First"))\(item(1, "2.", "Second"))
            <!--EndFragment--></body></html>
            """) == "# Café menu\n\nText over two **lines**\n\n- One\n  - Inner\n- Two\n\nThen\n\n1. First\n2. Second")
    }

    @Test func slack() {
        #expect(markdown("""
            <meta charset='utf-8'><b data-stringify-type="bold" style="font-weight: 700;">Status:</b><span style="font-weight: 400; display: inline !important;"><span> </span>see<span> </span></span><a target="_blank" data-stringify-link="https://x.com/a" href="https://x.com/a">https://x.com/a</a>\
            <span aria-label="Paragraph Break" class="c-mrkdwn__br" data-stringify-type="paragraph-break" style="display: block; height: 8px;"></span><span>Nice </span><img src="https://a.slack-edge.com/1f604.png" alt=":smile:" data-stringify-type="emoji" data-stringify-emoji=":smile:">\
            <ul data-stringify-type="unordered-list" data-indent="0"><li data-stringify-indent="0">a</li></ul><ul data-stringify-type="unordered-list" data-indent="1"><li data-stringify-indent="1">b</li></ul><ul data-stringify-type="unordered-list" data-indent="0"><li>c</li></ul>\
            <pre class="c-mrkdwn__pre" data-stringify-type="pre">x = 1<br>y</pre>
            """) == "**Status:** see https://x.com/a\n\nNice :smile:\n\n- a\n  - b\n\n* c\n\n```\nx = 1\ny\n```")
    }

    // MARK: Tables

    @Test func googleSheets() {
        #expect(markdown("""
            <meta charset='utf-8'><google-sheets-html-origin><style type="text/css"><!--td {border: 1px solid #cccccc;}br {mso-data-placement:same-cell;}--></style>\
            <table xmlns="http://www.w3.org/1999/xhtml" cellspacing="0" cellpadding="0" dir="ltr" border="1" data-sheets-root="1"><colgroup><col width="100"/><col width="100"/></colgroup><tbody>\
            <tr style="height:21px;"><td style="overflow:hidden;padding:2px 3px 2px 3px;vertical-align:bottom;font-weight:bold;">Item</td><td style="font-weight:bold;">Price | EUR</td></tr>\
            <tr><td>Pens</td><td style="overflow:hidden;text-align:right;">12</td></tr><tr><td>Two<br/>lines</td><td style="text-align:right;">3</td></tr><tr><td>a*b*c</td><td></td></tr></tbody></table>
            """) == """
            | Item         | Price \\| EUR |
            | ------------ | -----------: |
            | Pens         |           12 |
            | Two<br>lines |            3 |
            | a\\*b\\*c      |              |
            """)
    }

    @Test func excel() {
        #expect(markdown("""
            <html xmlns:x="urn:schemas-microsoft-com:office:excel"><head><meta name=ProgId content=Excel.Sheet><style><!--table {mso-displayed-decimal-separator:"\\.";}--></style></head><body link="#467886">
            <table border=0 cellpadding=0 cellspacing=0 width=174 style='border-collapse:collapse;width:130pt'>
            <!--StartFragment-->
             <col width=87 span=2 style='width:65pt'>
             <tr height=21 style='height:16.0pt'>
              <td height=21 class=xl65 width=87 style='height:16.0pt;width:65pt'>Name</td>
              <td width=87 style='width:65pt'>Count</td>
             </tr>
             <tr height=21 style='height:16.0pt'><td height=21>A</td><td align=right>1</td></tr>
            <![if supportMisalignedColumns]> <tr height=0 style='display:none'><td width=87></td><td width=87></td></tr><![endif]>
            <!--EndFragment--></table></body></html>
            """) == "| Name | Count |\n| ---- | ----: |\n| A    |     1 |")
    }

    @Test func cellsOverSeveralRowsAndColumns() {
        #expect(markdown("""
            <table><caption>Of <i>all</i></caption><thead><tr><th>A<th colspan=2>B<th>C</thead><tr><td rowspan=2>1<td>2<td>3<td><ul><li>x<li>y</ul><tr><td>4<td><code>a|b</code></table>
            """) == """
            Of *all*

            | A   | B   |        | C      |
            | --- | --- | ------ | ------ |
            | 1   | 2   | 3      | x<br>y |
            |     | 4   | `a\\|b` |        |
            """)
    }

    @Test func nestedListInACell() {
        #expect(markdown("<table><tr><th>A<th>B<tr><td>1<td><ul><li>x<ul><li>y</ul><li>z</ul></table>") == "| A   | B           |\n| --- | ----------- |\n| 1   | x<br>y<br>z |")
    }

    @Test func tablesThatOnlyArrangeThings() {
        #expect(markdown("<table><tr><td><h1>Logo</h1><td>Menu<tr><td><p>Dear <b>you</b><td></table>") == "# Logo\n\nMenu\n\nDear **you**")
        // One cell, row or column of a spreadsheet
        for cells in ["<tr><td><b>a</b></td></tr>", "<tr><td><b>a</b></td><td>b</td></tr>", "<tr><td><b>a</b></td></tr><tr><td>b</td></tr>"] { #expect(markdown("<meta charset='utf-8'><table>\(cells)</table>") == nil) }
    }

    @Test(arguments: [
        ("A\tB\n1\t2\n", "| A   | B   |\n| --- | --- |\n| 1   | 2   |"),
        ("\tB\r\nx\t2\r\n", "|     | B   |\n| --- | --- |\n| x   | 2   |"),
        ("A\tB\n\"a\"\"b\nc\"\t\n", "| A        | B   |\n| -------- | --- |\n| a\"b<br>c |     |"),
        ("A\tB\n\"a\" b\t$1 $2", "| A     | B     |\n| ----- | ----- |\n| \"a\" b | $1 $2 |"),
        ("A\tB", nil), ("A\nB", nil), ("A\tB\n1", nil), ("A\tB\n1\t2\t3", nil), ("a:\n\tb\n\tc", nil), ("\ta\tb\n\tc\td", nil), ("int\ta;\nchar\tb;", nil), ("a\tb\n\t\n", nil), ("", nil), ("\"a\tb\n\"c\td", "| \"a  | b   |\n| --- | --- |\n| \"c  | d   |"),
    ] as [(String, String?)])
    func tabSeparatedText(text: String, table: String?) {
        #expect(PastedMarkdown(tabSeparated: text)?.text == table)
    }

    // MARK: Plain text is better

    @Test(arguments: [
        // VS Code, JetBrains, Xcode through Cocoa, and a raw file in a browser
        "<meta charset='utf-8'><div style=\"color: #d4d4d4;background-color: #1e1e1e;font-family: Menlo, Monaco, 'Courier New', monospace;font-weight: normal;font-size: 12px;line-height: 18px;white-space: pre;\"><div><span style=\"color: #569cd6;font-weight: bold;\"># Title</span></div><br><div><span style=\"font-style: italic;\">**a**</span></div></div>",
        "<html><head><meta http-equiv=\"content-type\" content=\"text/html; charset=UTF-8\"></head><body><pre style=\"background-color:#2b2b2b;font-family:'JetBrains Mono',monospace;\"><span style=\"color:#cc7832;font-weight:bold;\">fun </span>a()</pre></body></html>",
        "<!DOCTYPE html PUBLIC \"-//W3C//DTD HTML 4.01//EN\"><html><head><style type=\"text/css\">p.p1 {margin: 0.0px; font: 12.0px Menlo} span.s1 {color: #9b2393}</style></head><body><p class=\"p1\"><span class=\"s1\"><b>let</b></span></p></body></html>".replacing("<b>let</b>", with: "let"),
        "<meta charset='utf-8'><pre style=\"word-wrap: break-word; white-space: pre-wrap;\"># Title\n\n- [a](b)</pre>",
        "<meta charset='utf-8'><span style=\"font-family: ui-monospace; white-space-collapse: preserve; text-wrap-mode: nowrap;\">a <b>b</b></span>",
        "<p>One</p><p>Two *three*</p>", "<a href=\"https://x.com/\">https://x.com</a>", "<a href=\"mailto:a@b.co\">a@b.co</a>", "<span>a</span><br>", "", "<b></b>", "<a href=\"javascript:alert(1)\">a</a>", "<",
    ])
    func addsNothing(html: String) { #expect(markdown(html) == nil) }

    // MARK: Hostile and broken input

    @Test func nothingUnsafeGetsThrough() {
        for address in ["javascript:alert(1)", " JaVaScRiPt:alert(1)", "java\nscript:alert(1)", "java&#9;script:alert(1)", "data:text/html,x", "file:///etc/passwd", "vbscript:x", "sting:x", "#a", "/a", "//x.com", "https://"] {
            #expect(markdown("<b>b</b><a href=\"\(address)\">a</a><img src=\"\(address)\" alt=x>") == "**b**a")
        }
        #expect(markdown("<b>b</b><script>alert('<b>1</b>')</script><style>a{}</style><svg><text>s</text></svg><p hidden>h<p aria-hidden=true>i<iframe src=x>f</iframe>") == "**b**")
        #expect(markdown("<b>a</b><a href='https://x.com/ a)<\"|`'>l</a>") == "**a**[l](https://x.com/%20a%29%3C%22%7C%60)")
        #expect(markdown("<b>b</b> &lt;script&gt;alert(1)&lt;/script&gt;") == "**b** \\<script>alert(1)\\</script>")
    }

    @Test func brokenHTML() {
        #expect(markdown("<b>a<i>b</b>c</i> d") == "**a*b***c d")
        #expect(markdown("<ul><li>a<li>b</ul></ul></p>c<b") == "- a\n- b\n\nc")
        #expect(markdown("<b>a</b> 1 < 2 <!-- b") == "**a** 1 < 2")
        #expect(markdown("<b>a</b><script>b") == "**a**")
        #expect(markdown("<b>a &nosuch; &#0; &#x1F600; &amp;lt;</b>") == "**a \\&nosuch; \u{FFFD} 😀 \\&lt;**")
        #expect(markdown(String(repeating: "<div>", count: 90) + "<b>a</b>") == "**a**")
        #expect(markdown(String(repeating: "<ul><li>", count: 45) + "a")?.hasSuffix("- a") == true)
        #expect(markdown(String(repeating: "<div>", count: 100_000) + "<b>a</b>") == nil)
        #expect(markdown("<b>a</b>" + String(repeating: " ", count: 2_000_000)) == nil)
        #expect(markdown("<table>" + String(repeating: "<tr><td colspan=1000>a<td>b", count: 1_000) + "</table>") == nil)
        #expect(markdown("<table><tr>" + String(repeating: "<td colspan=1000>", count: 100_000) + "<tr><td>a<td>b</table>") == nil)
        #expect(markdown(String(repeating: "<ul data-indent=99999><li>a</ul>", count: 20_000)) != nil) // no deeper than Slack goes
    }

    // MARK: Text that looks like Markdown

    @Test(arguments: [
        ("2 * 3 and a_b_c", "2 * 3 and a_b_c"), ("*a*", "\\*a\\*"), ("a_b and *c*", "a_b and \\*c\\*"), ("# a", "\\# a"), ("#1", "#1"), ("- a", "\\- a"), ("-5", "-5"), ("1. a", "1\\. a"), ("2026. a", "2026\\. a"), ("1.5 a", "1.5 a"),
        ("+ a", "\\+ a"), ("&gt; a", "\\> a"), ("---", "\\---"), ("a<br>---", "a\\\n\\---"), ("a<br>- b", "a\\\n\\- b"), ("`a`", "\\`a\\`"), ("[a](b)", "\\[a\\](b)"), ("[1]", "[1]"), ("[a]: https://b.c", "\\[a\\]: https://b.c"),
        ("Array&lt;Int&gt;", "Array\\<Int>"), ("a &lt; b &amp; c", "a < b & c"), ("&amp;amp;", "\\&amp;"), ("~~a~~", "\\~\\~a\\~\\~"), ("US$ 5 and $10", "US$ 5 and $10"), ("$a$", "\\$a\\$"), ("C:\\a\\*", "C:\\a\\\\*"), ("a | b", "a | b"),
        ("https://x.com/_a_", "https://x.com/_a_"), ("a@b.co", "a@b.co"),
    ])
    func escapesOnlyWhereNeeded(html: String, text: String) {
        #expect(markdown("<p>\(html)</p><hr>") == text + "\n\n---")
    }

    @Test(arguments: [
        ("<b>so:</b>this", "**so**:this"), ("<b>注意：</b>これ", "**注意**：これ"), ("a<i>b</i>c", "a*b*c"), ("<b> a </b>b", "**a** b"), ("a<b> </b>b<i>c</i>", "a b*c*"), ("x<b><code>a</code></b>y", "x<strong>`a`</strong>y"),
        ("<b>a</b><i>b</i>", "**a***b*"), ("<b><i>a</i></b>", "***a***"), ("<b>a<br>b</b>", "**a\\\nb**"), ("<code>``a</code>", "``` ``a ```"), ("wow!<a href='https://x.com'>a</a>", "wow\\![a](https://x.com)"),
        ("<b>a <a href='https://x.com'>b</a> c</b>", "**a [b](https://x.com) c**"), ("<a href='https://x.com'><b>a</b> b</a>", "[**a** b](https://x.com)"), ("<a href='https://x.com'><img src='https://x.com/a.png'></a>", "[![](https://x.com/a.png)](https://x.com)"),
        ("<sup><a href='https://x.com'>[1]</a></sup>", "[[1]](https://x.com)"), ("<h2><b>a</b></h2>", "## a"), ("<h2>a <b>b</b> #</h2>", "## a **b** \\#"), ("<b>1. a</b>", "**1. a**"), ("<a href='https://x.com'><h3>a</h3><p>b</p></a>", "### [a](https://x.com)\n\n[b](https://x.com)"),
        ("a<br><br><b>b</b>", "a\n\n**b**"), ("<ul><li><hr></ul>", "- ___"), ("<ul><li><pre>a\n b</pre><li>c</ul>", "- ```\n  a\n   b\n  ```\n- c"), ("<ol><li>a<ol start=3><li>b</ol></ol>", "1. a\n\n   3. b"), ("<blockquote><ul><li>a</ul></blockquote>", "> - a"),
        ("<a href='https://x.com/_a_'>https://x.com/_a_</a> <b>c</b>", "<https://x.com/_a_> **c**"),
    ])
    func formatting(html: String, text: String) { #expect(markdown(html) == text) }

    @Test func largePastesAreQuick() {
        let page = String(repeating: "<h2>Title</h2><p>Some <b>bold:</b>text with *stars* and <a href='https://x.com/a'>links</a>.</p><ul><li>a_b_c<li>2</ul>", count: 2_000)
        let sheet = "<table>" + String(repeating: "<tr><td style='text-align:right'>$1.00</td><td>a & b</td><td>text</td></tr>", count: 5_000) + "</table>"
        for html in [page, sheet, String(repeating: "<b>", count: 90) + String(repeating: "*a_[<", count: 20_000), String(repeating: "<a ", count: 300_000), String(repeating: "<script></", count: 200_000)] {
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) // other suites run at the same time
            _ = markdown(html)
            let time = Duration.nanoseconds(Int64(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start))
            #expect(time < .seconds(5), "\(html.prefix(20)) took \(time)")
        }
    }
}
