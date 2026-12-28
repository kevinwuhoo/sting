# Sting - A Markdown Editor

A small, fast, native macOS editor for GitHub Flavored Markdown: highlighted source on the left, live preview on the right, scrolling together.

**Why it exists:** now that AI writes the code, most of the work left is reading and editing Markdown. Sting aims to be the fastest editor for that, so speed is a feature: every change has to stay within the budgets that `scripts/bench.sh` checks. The [speed comparison](docs/src/content/docs/reference/speed.mdx) shows how it compares with Zed, VS Code, Obsidian and others.

The user guide is in [docs/](docs/README.md).

Built for macOS 26 or later, but tested only on macOS 27 so far. Building needs Xcode 27. The only package it depends on is [swift-cmark](https://github.com/swiftlang/swift-cmark), GitHub's own parser. [Mermaid](https://mermaid.js.org) and [Temml](https://temml.org), which draw diagrams and formulas, are included as files in `Sources/AppCore/Resources/Drawing`; `VERSIONS.txt` there says where they come from.

```bash
scripts/build-app.sh   # builds "build/Sting.app"
scripts/test.sh        # runs every test suite in parallel
scripts/bench.sh       # release benchmarks; fails if anything is over budget
```

## How it works

An edit takes this path:

1. `EditorView` updates its line index and colours only the visible lines. The key is on screen before any rendering starts.
2. `RenderPipeline` parses just the blocks around the edit on a background queue, and the web view patches them into the page.
3. When typing pauses, it copies the text (about 1 ms per MB) and parses the whole document. Any block that differs from the page is patched too.

An edit that could change other parts of the document, such as an opened code fence, a footnote or a repeated heading, skips step 2 and goes straight to step 3.

One full render runs at a time, always from the newest text, so slow documents refresh less often instead of falling behind. When a long document opens, its first screen is shown before the rest is sent.

| Module | Job |
|---|---|
| `Frontmatter` | Decides which lines at the top are YAML |
| `MarkdownCore` | Text to HTML blocks with source lines. New dialects conform to `Dialect`. |
| `SourceHighlighting` | Incremental line index and tokenizer for the source pane |
| `DocumentIO` | Reads and writes files without changing encoding, BOM or line endings |
| `AppCore` | Windows, editor, preview, scroll sync, documents |
| `bench` | Benchmarks and their budgets |

## Typing help

- **Return** continues a list, task list or quote. On an empty item it moves out one level or ends the list, adding a blank line because GFM would otherwise read the next text as part of the last item.
- **Tab and Shift-Tab** nest list items and everything inside them. An item takes on the marker and number of the list it joins.
- **`*` `_` `` ` `` `~` `[` `(` `"`** wrap a selection. Without one, brackets, backticks and quotes also insert their closing half. `*`, `_` and `~` do not, because before a word they are often meant literally: `~5`, `*.md`, `_id`, `**kwargs`.
- **Links:** `[` over selected text gives `[text](|)` with the caret where the address goes, and pasting a web or mail address over selected text links it. A mail address gets the `mailto:` it needs. In code or inside another link, both do the ordinary thing, and pasting an address over an address replaces it.
- **The Format menu** toggles bold, links, headings, lists, quotes, GitHub's callouts and code blocks. GFM rejects marks between a word and punctuation, so there the formatting grows to the whole word. Task items cannot hold headings, so a heading and a task box replace each other.
- **A formatting bar** appears over text selected with the mouse. Text and the six headings are in its menu, everything else is a button, and pressing a lit button takes the format off. It takes two rows where the pane is narrow. Format > Show Formatting Bar on Selection turns it off. Escape, typing or scrolling away hides it. It is a subview of the text view, so it cannot take the keyboard.
- **`/`** at the start of an empty line, list item or quote opens a menu of what can go there: headings, lists, tables, code blocks, quotes, callouts, dividers, images and collapsible sections. Typing filters it, the arrow keys, Return, Tab and the mouse choose, and Escape leaves the slash as text. Empty lines are added where GFM would otherwise mix the new block with the text around it. After other text a slash is just a slash. Format > Show Insert Menu After Typing / turns it off.
- **Tables:** Tab and Shift-Tab move between cells, and Return moves down. Both add a row at the end; Return in an empty last row removes it and leaves the table. Every move lines the columns up, unless the table is wider than 120 characters or longer than 2,000 rows. Right-click a cell, or use Format > Table, to insert, move, delete and align rows and columns. The + buttons that appear over a table add a row or column at its end; Format > Show + Buttons at Tables turns them off.

None of this applies in code blocks or frontmatter. Format > Complete Lists and Pairs While Typing turns off all but the menus and the bar. Numbers below a new item are not updated: GFM only looks at a list's first number, and leaving them alone keeps edits small.

The text changes are pure functions in `MarkdownEdits.swift`, `TypingAssistance.swift`, `InsertMenu.swift` and `TableEdits.swift`.

## Frontmatter

YAML between two `---` lines at the top of a file is shown above the text: as a table if it has only simple keys, values and lists, otherwise as it is written. To change it, edit the source.

`---` also draws a line across the page, so the first line below it must be a key such as `title:`, after any comments. Otherwise everything is rendered as Markdown. The block may end with `...` instead. An empty block is just two lines, and TOML between `+++` is ordinary text. `FrontmatterRule.swift` holds the rule for the preview, the source colours and the typing help.

## Table of contents

View > Table of Contents (⌃⌘S) lists the headings beside the text. Picking one takes both panes and the caret there; the keyboard stays with the text. The highlight follows the pane being scrolled. Folding a section moves nothing but the list: while the heading being read is folded away, the one above it is highlighted instead.

The parser notes each heading as it renders, so the list needs no parsing of its own and updates with the edited block. In the Editor layout nothing is rendered, so there an open list renders the text in the background when typing pauses. Headings inside quotes, lists and raw HTML tags are not listed.

## Text size

View > Make Text Bigger (⌘+), Make Text Smaller (⌘-) and Actual Size (⌘0) change the source font and the zoom of the preview together, in all windows. `TextSize.swift` has the steps. It is not an edit, but undo keeps old text with its old font, so `EditorView` gives restored text the current one.

## Choices worth knowing

- **The full parse is the authority.** Parsing only the edited blocks is what makes the preview quick, and `LocalEdit.swift` holds the rules for when that is safe. A test makes random edits and compares both results.
- **TextKit 1, not 2.** TextKit 2 estimates off-screen heights, which made scroll sync land on the wrong line.
- **Task boxes in the preview can be clicked.** The parser notes where each box is in the source, under an attribute name that a document cannot guess, so raw HTML cannot pass for a task. A click changes one character, and only if the page shows the current text and the box is still there. The page ticks the box itself, so nothing is rendered or replaced.
- **Documents are untrusted.** Scripts never run in the preview, and remote images stay off until you choose View > Load Remote Images. Local images work.
- **Diagrams and formulas are drawn elsewhere.** `Drawings.swift` runs Mermaid and Temml in a hidden web view, made when a document first needs one, without network access and with a time limit. The preview gets diagrams as images and formulas as MathML, a moment after the text. `MathSyntax.swift` finds the formulas while cmark parses, before it can read `_` or `*` in them as Markdown.
- **An exported page has to be safe by itself.** A browser runs scripts and filters nothing, so File > Export as HTML writes only elements, attributes and addresses that are on a list. WebKit parses the text in a page that is never shown, and `HTMLExport.swift` explains why the result stays safe however a browser reads it. The page's styles are the preview's, without those for scrolling. Local images go into the file; nothing is downloaded.
- **Changes made by other programs appear live**, unless you have unsaved edits. Then a bar offers to reload, and undo brings your edits back.
- **Printing uses a page of its own.** The preview lays out only what is near the visible part, may be hidden and may be dark. So printing and PDF export load the same page, with the same rules, into a temporary web view and add the styles in `PrintPage.swift`. It also keeps headings with their text and table rows in one piece, which WebKit does not do by itself.
- **The pane that follows glides.** The same lines have different heights in the two panes, so an exact follower lurches at every heading and code block. It trails by about an eighth of a second instead; jumps from the table of contents are immediate. `Glide.swift` explains the motion, and `scripts/bench.sh scroll` measures how even it is.
- **Code gets its colours after it is shown.** Rendering knows nothing of them. The page colours only the code blocks near the visible part, a few lines at a time, and an edited block before it is drawn, so that its colours do not flash. The script for this is sent when a document first names a language it knows. `CodeTokenizer.swift` holds the languages: a small tokenizer of our own that needs no page, never guesses a language, and takes time in proportion to the text. `CodeColors.swift` explains why the colours are spans rather than CSS highlights.
- **The preview lays out only what is near the visible part.** Blocks sit in groups with stated heights, which the page measures before it scrolls to a group and otherwise when idle, so scroll sync and the scrollbar stay exact. A group whose content reaches outside it is always laid out, because WebKit would cut that content off.
- **Find in the preview is the system's.** `NSTextFinder` provides the bar and WebKit the search, so there is no search code to maintain. The page only corrects the scroll position when a match lies where nothing has been measured yet.

## Comparing editors

```bash
scripts/build-app.sh
scripts/compare/compare.py --quick              # does everything work? A few minutes
scripts/compare/compare.py                      # 20 KB and 1 MB, launch and typing
scripts/compare/compare.py --sizes 10MB --editors ours,zed --measure cold,type
scripts/compare/test_compare.py                 # tests that need no window
```

This measures Sting, Zed, VS Code, Obsidian, MarkText, TextEdit, Clearly, MarkEdit and MiaoYan in real windows, leaving out any that it does not find. None has to be installed: an app may be in `build/compare/apps` instead. MarkText formats text where it is typed, so it has one pane. Clearly shows either text or preview, so each is measured by itself; MarkEdit has no preview without an extension. **It takes keyboard focus**, so leave the Mac alone. It waits until you have not typed for 8 seconds, quits the editor it is testing if you press a key, and stops after three interruptions. Your terminal needs Screen Recording and Accessibility permission; the editors need none.

- **Method.** Each round runs every combination once, in a random order from a printed seed (`--seed` repeats it). Results are medians with a 95% interval; overlapping intervals are a tie, and fewer than 6 runs get no verdict. Typing counts each session once, because keys within a session are not independent.
- **Over the limit.** A pane that does not show the document 12 seconds after launch (30 above 2 MB), or a key that does not show within 15 seconds, counts as slower than any time. After such a key that pane is not timed again in the session, so its remaining keys count the same; the other pane goes on. A typing session in which the editor shows no window in time, or hangs, counts as slow throughout. Runs that failed for another reason, such as a crash, are left out. Every editor is brought to the front at launch, as Finder would do. Every run compares the preview with its picture from the checked window, so an empty or missing pane never counts as ready. The summary lists all these cases.
- **Memory** is read a fixed time after launch and includes helper processes.
- **Results** go to `build/compare/<time>`: raw data in `results.jsonl`, `summary.md`, and pictures of every window. Look at the pictures before trusting a number.
- **Profiles** are throwaway. Zed, VS Code, Obsidian and MarkText get their own data folder, though macOS may still save small window settings under their names, and Zed always adds to its log in `~/Library/Logs/Zed`. The others run as copies with their own bundle id, because they have no such option. A downloaded editor that you have never opened yourself is left out, because macOS has not checked it yet. So is an editor you have open, unless it runs as a copy.
- **`--measure cold`** first drops the app's own files from the page cache, which needs no admin rights, and checks that they are gone. Shared macOS frameworks such as WebKit stay cached, which favours the apps that use them, including this one. Only a restart gives a true cold start, and this tool does not imitate one.

## Known limits

The guide lists only the limits that people are likely to meet. This is the longer working list, with what a fix would take.

**Easy (hours)**

- A task right after another list marker, such as `- - [ ] a`, shows no checkbox, though GitHub shows one. `GFMDialect` works around this cmark-gfm behaviour only inside quotes; dropping the `quotes > 0` condition passed the tests in a trial.
- The formatting bar does not appear when the selected lines hold more than 10,000 characters. Reading the formats of 100,000 took under 3 ms, so the cap can go up.
- Typing help looks at most 1,000 lines up for the start of a code block in a quote, or of one that starts on its list marker's line, so further down it takes code for text. A cap of 10,000 should cost about 1 ms; run `scripts/bench.sh`.

**Moderate (days)**

- The Format menu works line by line. Bold on part of a span that continues on the next line leaves stray marks. `InlineSpan` would have to look at whole paragraphs. This is the only limit here that damages text, so it comes first.
- Typing help misses a quote on its list marker's line, and one indented four or more spaces inside a list. `/` opens no menu there, and Return can start a list item instead of continuing the quote. Table tools fail after two list markers for the same reason. The cause is `LineHead`, which all typing help depends on.
- Formulas have no chemistry (`\ce`), and do not share the commands they define. Sharing would make each drawing depend on the ones before it.
- Emoji names such as `:smile:` stay as text. GitHub draws them, but they are not in the GFM specification.

**Hard**

- Printed tables do not repeat their header row on the next page. Sting would have to work out the page breaks itself.
- Typing in a line of several hundred KB (minified JSON, inline images) is slow, because TextKit lays out the whole line again.
- A single huge block, such as a 1 MB table, takes half a second or more to refresh in the preview, because whole blocks are replaced. Typing stays fast.
- Find in the preview ignores accents, and its options apply only on Return. WebKit offers no setting for accents.

**By design**

- Caps on the size and time of previews, exports, code colours, diagrams and formulas keep the app responsive. Where one hides something, the text is shown instead.
- A text that opens with `---`, then a line such as `Note: this`, and has another `---` within 500 lines is taken for frontmatter. Judging the later lines would make the page jump while typing.
- Table columns count Chinese, Japanese and Korean characters and emoji as two columns, which their fonts only roughly keep to.
- An empty line, or one that starts like a list, quote or heading, breaks a formula between `$$` lines, as on GitHub.

## License

Sting is under the [MIT license](LICENSE). The copies of Mermaid and Temml in `Sources/AppCore/Resources/Drawing` keep their own licenses, which are in the same folder.
