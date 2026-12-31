# Sting - A Markdown Editor

A small, fast, native macOS editor for GitHub Flavored Markdown: highlighted source on the left, live preview on the right, scrolling together.

![Sting with Markdown source on the left and its preview on the right](docs/src/assets/app-light.png)

**Why it exists:** now that AI writes the code, most of the work left is reading and editing Markdown. Sting aims to be the fastest editor for that, so speed is a feature: every change has to stay within the budgets that `scripts/bench.sh` checks. The [speed comparison](https://sting.kevinformatics.com/reference/speed/) shows how it compares with Zed, VS Code, Obsidian and others.

The [user guide](https://sting.kevinformatics.com) is built from [docs/](docs/README.md).

## Install

**[Download Sting](https://github.com/kevinwuhoo/sting/releases/latest/download/Sting.dmg)**, open the file, and drag Sting to Applications. It needs a Mac with Apple silicon and macOS 26 or later, and keeps itself up to date.

## Build it yourself

Run `scripts/build-app.sh`. It creates `build/Sting.app`, signed for use on your own Mac, which you can drag to Applications. An app you build does not update itself.

Built for macOS 26 or later, but tested only on macOS 27 so far. Building needs Xcode 27. The only package it depends on is [swift-cmark](https://github.com/swiftlang/swift-cmark), the Swift project's copy of GitHub's parser. [Mermaid](https://mermaid.js.org) and [Temml](https://temml.org), which draw diagrams and formulas, are included as files in `Sources/PreviewCore/Resources/Drawing`; `VERSIONS.txt` there says where they come from. So is the Vim engine of CodeMirror, [codemirror-vim](https://github.com/replit/codemirror-vim), in `Sources/AppCore/Resources/Vim`. Released apps also contain [Sparkle](https://sparkle-project.org), which updates them; `scripts/sparkle.sh` downloads it when a release is built.

```bash
scripts/build-app.sh   # builds "build/Sting.app"
scripts/test.sh        # runs every test suite in parallel
scripts/bench.sh       # release benchmarks; fails if anything is over budget
scripts/release.sh     # publishes a version; GitHub runs it, see "Releasing"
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
| `SourceEditing` | Typing help, formatting and table commands, as pure functions on the text |
| `PreviewCore` | Shows, prints and exports a document: the page with its scripts and styles, diagrams, formulas, code colours |
| `AppCore` | Windows, menus, settings, editor, scroll sync, documents, and what connects the editor to the preview |
| `Sting` | The app itself, which only starts `AppCore` |
| `ToolRequest` | The arguments of the `sting` command, and what it and the app send each other |
| `StingTool` | The `sting` command, which is in the app at `Contents/Helpers/sting` |
| `TestCorpus` | Makes the documents that tests and benchmarks use |
| `bench` | Benchmarks and their budgets |

## Choices worth knowing

What the app does for its users is in the [user guide](https://sting.kevinformatics.com). These are the choices behind it.

- **The preview knows nothing of the editor.** `PreviewCore` cannot see `AppCore`, so something else could show or export a document without an editor. It reads no settings either: `AppCore` hands it the zoom, what to search for and what to do on a click. `RenderPipeline` and `ScrollSync`, which join the two panes, are in `AppCore`.
- **The preview's scripts and styles are files, but the app does not read them.** They are in `Sources/PreviewCore/Resources/Web`, and SwiftPM compiles them into the program, so launch does not wait for the disk. The Swift code that loads a script says what it is for and fills in its values, such as `__MESSAGE__`. A test checks the syntax of every script.
- **Typing help is pure functions.** Return, Tab, the Format menu, the formatting bar, the menu behind `/` and the table tools all go through `Draft` in `SourceEditing`, which knows nothing about views: text, line index and selections in, edits for one undo step out. Numbers below a new list item are not updated, because GFM only looks at a list's first number, and leaving them alone keeps edits small. The bars and the menu are subviews of the text view, so they cannot take the keyboard. The table bar works out what it can do 0.2 seconds after the last key, so typing does not pay for it.
- **Pasting asks the parser.** The clipboard's HTML is only read: nothing in it runs or loads. `MarkdownWriter.swift` escapes text only where the parser would otherwise read it differently.
- **One rule decides what frontmatter is.** `FrontmatterRule.swift` holds it for the preview, the source colours and the typing help.
- **The table of contents needs no parsing of its own.** The parser notes each heading as it renders, so the list updates with the edited block. In the Editor layout nothing is rendered, so there an open list renders the text in the background when typing pauses. Folding a section moves nothing but the list: while the heading being read is folded away, the one above it is highlighted instead.
- **The word count reads the text by itself.** Adding up counts while rendering would have made every render pay for them, and the Editor layout renders nothing. So `WordCount.swift` waits for a pause and parses the text again in the background, which takes most text about as long as rendering it, and only while the count is shown. It lets the preview catch up first, because two parses of a long text at once hold each other up. `TextCount.swift` decides what a word is. The window's subtitle shows it, because that needs no room or layout of our own.
- **A folder window shows one document at a time.** Choosing a file saves the document, closes it and hands its window to the new one, which goes on with the same editor, web view and WebKit process. So fifty files in a row cost no more than one. A document that cannot be saved stays, and the file opens in a tab. `WindowFolder.swift` holds what makes a window a folder window; a window with a single file has none of it.
- **Folders are read as little as possible.** `FolderListing.swift` reads a folder when it is opened in the list, one stream of file system events covers the whole tree, and Quick Open and Find in Folder go through it level by level up to a limit. The list ignores a few folder names rather than `.gitignore`, which also names private notes that people want to read.
- **Text size is not an edit.** The source font and the zoom of the preview change together, in all windows, and `TextSize.swift` has the steps. Undo keeps old text with its old font, so `EditorView` gives restored text the current one.
- **The full parse is the authority.** Parsing only the edited blocks is what makes the preview quick, and `LocalEdit.swift` holds the rules for when that is safe. A test makes random edits and compares both results.
- **The document knows its dialect.** `MarkdownDocument.defaultDialect` is the one place that decides it, options included. The preview, the table of contents, link suggestions, printing and export are handed the document's own, so none of them can disagree. A linked file is read as it would be if it were opened. A change of dialect starts the preview over, because edited blocks can only be added to what the same dialect made.
- **The text view draws the line numbers itself**, with the rows they belong to, so they cost a few microseconds per drawing and cannot lag behind the text. An `NSRulerView` would have to follow every frame. The gutter has room for four digits from the start and never shrinks while a document is open, so the text does not jump when lines come and go. `LineNumbers.swift` has the details. `STING_LINE_NUMBERS=1 scripts/bench.sh` measures with them on, against the same budgets.
- **TextKit 1, not 2.** TextKit 2 estimates off-screen heights, which made scroll sync land on the wrong line.
- **Task boxes in the preview can be clicked.** The parser notes where each box is in the source, under an attribute name that a document cannot guess, so raw HTML cannot pass for a task. A click changes one character, and only if the page shows the current text and the box is still there. The page ticks the box itself, so nothing is rendered or replaced.
- **Documents are untrusted.** Scripts never run in the preview, and remote images stay off until you allow them, in the View menu or in the notice that says so. Local images work.
- **The user's own CSS is written again before a page gets it.** A selector can look for something in a document, and its rule can load an address that tells what it found. The page's content policy allows that once remote images are on. So `OwnCSS.swift` reads the file piece by piece and writes it again with only the functions and at-rules on a list, none of which can name an address. Searching for bad pieces instead would miss what escapes hide. Tests watch a real local server while such style sheets load. Themes and the user's CSS are `<style>` elements after the page's own, so the usual look has nothing added, and a change replaces only them.
- **Emoji names cost only their colons.** `EmojiNames.swift` adds them to cmark, which calls it at each colon in text and never for code, tags or addresses. The names are one sorted constant string, searched in place, so nothing is built or loaded. `scripts/emoji-names.py` makes it from GitHub's own list and says where that comes from.
- **Diagrams and formulas are drawn elsewhere.** `Drawings.swift` runs Mermaid and Temml in a hidden web view, made when a document first needs one, without network access and with a time limit. The preview gets diagrams as images and formulas as MathML, a moment after the text. `MathSyntax.swift` finds the formulas while cmark parses, before it can read `_` or `*` in them as Markdown.
- **An exported page has to be safe by itself.** A browser runs scripts and filters nothing, so File > Export as HTML writes only elements, attributes and addresses that are on a list. WebKit parses the text in a page that is never shown, and `HTMLExport.swift` explains why the result stays safe however a browser reads it. The page's styles are the preview's, without those for scrolling. Local images go into the file; nothing is downloaded.
- **Rich text is an export for the clipboard.** Edit > Copy as Rich Text parses the document as the HTML export does and writes it with shorter lists of its own in `rich-text.js`: plain elements, and only styles that the app itself wrote. `AttributedText.swift` makes RTF and RTFD from that HTML, off the main thread, because AppKit's own HTML reader needs the main thread and loads what a page asks for. The plain text is the Markdown. Nothing of this is loaded before the command is chosen.
- **Files reopen where they were left.** Closing a file or quitting stores its path, line numbers and a hash of those lines, never text, for the last 100 files. The source is scrolled before the window is first drawn, and the preview stays hidden until it is at the same line, so for such a file it does without the early first screen. AppKit's own window restoration would put back stale offsets, so the source pane ignores it.
- **A pane that is not shown costs nothing.** A window that opens in the Editor layout starts no web view until the preview is needed, and in the Preview layout the source gets its colours when it is first drawn.
- **The lock is Sting's own.** File > Lock Document makes the source view refuse edits, whatever they come from, and `DocumentLock.swift` does the same for undo. The file's permissions stay as they are, so a reload still gets through. Whatever notices an attempt to edit, for the notice that offers to unlock, is there only while the document is locked, so typing in others does not pay for it.
- **Changes made by other programs appear live**, unless you have unsaved edits. Then a bar offers to reload, and undo brings your edits back.
- **Vim keys are CodeMirror's.** `vim.js` runs unchanged in JavaScriptCore, and `vim-adapter.js` makes the source pane look like a CodeMirror editor to it. The adapter is the security boundary: the scripts get the functions in `VimHost.swift`, which take and return numbers, strings and booleans, and nothing else. While the setting is off, nothing of this exists. In insert mode the text view types by itself and `VimPane` notes what was typed; the engine hears of it before the next key that it needs to know about. A test types random keys and compares this with telling it at once. A command that takes over 5 seconds, or fails, is taken back whole. JavaScriptCore compiles JavaScript to machine code only in a program that has the `allow-jit` entitlement. Sting has none, and neither have the tests and benchmarks, so they run the engine at the speed of a released app.
- **One change of Vim's can be several undo groups.** `ciw`, a word and Escape are separate events, and AppKit closes a group after each. Keeping one open would stop the document from being marked as edited. So each group notes whether it goes on with the one before, and undo goes on as long as they do. `VimUndo.swift` has the details.
- **Printing uses a page of its own.** The preview lays out only what is near the visible part, may be hidden and may be dark. So printing and PDF export load the same page, with the same rules, into a temporary web view and add the styles in `print.css`. It also keeps headings with their text and table rows in one piece, which WebKit does not do by itself. WebKit ignores AppKit's page headers and footers and the margin boxes of CSS, so `PageNumbers.swift` draws the page numbers in a method that AppKit calls for every page of any view it prints.
- **The pane that follows glides.** The same lines have different heights in the two panes, so an exact follower lurches at every heading and code block. It trails by about an eighth of a second instead; jumps from the table of contents are immediate. `Glide.swift` explains the motion, which the page repeats in `preview.js`, and `scripts/bench.sh scroll` measures how even it is.
- **Code gets its colours after it is shown.** Rendering knows nothing of them. The page colours only the code blocks near the visible part, a few lines at a time, and an edited block before it is drawn, so that its colours do not flash. The script for this is sent when a document first names a language it knows. `CodeTokenizer.swift` holds the names of the languages and `code-tokenizer.js` their rules: a small tokenizer of our own that needs no page, never guesses a language, and takes time in proportion to the text. `CodeColors.swift` explains why the colours are spans rather than CSS highlights.
- **The preview lays out only what is near the visible part.** Blocks sit in groups with stated heights, which the page measures before it scrolls to a group and otherwise when idle, so scroll sync and the scrollbar stay exact. A group whose content reaches outside it is always laid out, because WebKit would cut that content off.
- **A window that is put away gives up its preview.** Each preview has a WebKit process of its own, which is most of what an open document takes. After ten minutes as a tab behind another one, or in the Dock, its web view is replaced with a new one, which has no process until it loads something. An empty page in the old view would keep more than half of the memory. When the window returns, the preview loads as after a crash, but stays hidden until it is at its old place. A window that is merely covered, or behind a locked screen, keeps its preview. `WindowAbsence.swift` tells the difference.
- **The `sting` command sends an ordinary Apple event.** It is the one with which Finder opens files, with an extra parameter for lines, piped text and waiting. Launch Services starts the app if needed, and drops events of any other kind. A URL scheme would let web pages open local files, so there is none. `ToolRequests.swift` notices the parameter and otherwise leaves the event to AppKit. Any program of the same user can send such an event, so a request can do nothing that opening a file could not: it opens documents, moves the caret, and writes one byte to a pipe that the user owns.
- **A waiting `sting` reads from a named pipe.** It makes the pipe in a new folder that only the user can enter. The app holds the other end until the documents are closed, and the system closes it if the app crashes, which ends the wait too.
- **Both panes have the same find bar.** `FindBar.swift` replaces AppKit's, which shows only a total, lets the text show through beside it, and does not line up its rows. `SourceFind.swift` searches the source; WebKit searches the preview. WebKit does not tell how many matches there are, so `find-matches.js` counts them by the same rules, and tests compare the two. The page only corrects the scroll position when a match lies where nothing has been measured yet.

## Releasing

```bash
git tag 1.1.0 && git push origin 1.1.0
```

GitHub then runs `scripts/release.sh`, which builds, signs, notarizes and publishes that version, and afterwards publishes the user guide from the same tag. The tag has to be on `main`. The version comes from the tag, and the build number, which updates go by, is the number of commits. Releases are for Apple silicon only.

The app is published as `Sting.dmg`, for new users and for updates alike. The name has no version in it, because the website links to `releases/latest/download/Sting.dmg`. `scripts/make-dmg.sh` copies the app into `Resources/disk-image-template.dmg`, which holds the window's picture and layout; `scripts/dmg-template.py` explains how to change them. It is a disk image because an app opened in the Downloads folder runs from a read-only copy, where Sparkle cannot update it, and because people see where to drag it.

Installed copies read `appcast.xml` from the latest GitHub release, so the repository has to be public. Drafts and prereleases do not count as the latest.

**Sparkle is loaded, not linked.** `Updater.swift` loads it five seconds after launch, or when one of its menu items is chosen, so launch does not pay for it. An app built without `--release` has no Sparkle and no update menu items.

**Setup, once.** The GitHub environment `release` accepts only version tags and holds these secrets:

| Secret | What it is |
|---|---|
| `CERTIFICATE` | The `Developer ID Application` certificate with its key, exported as `.p12`, in Base64 |
| `CERTIFICATE_PASSWORD` | The password of that file |
| `NOTARY_KEY`, `NOTARY_KEY_ID`, `NOTARY_ISSUER` | An App Store Connect team API key (the text of the `.p8` file), its ID and the issuer ID |
| `SPARKLE_KEY` | The private key that signs updates: `"$(scripts/sparkle.sh)/bin/generate_keys" --account sting -x file` |

The guide needs no secrets. It is on GitHub Pages, with GitHub Actions as the source, and the environment `github-pages` accepts `main` and version tags.

Keep a backup of the Sparkle key. Its public half is `update_key` in `scripts/build-app.sh`.

To release from a Mac instead, have the certificate and the Sparkle key in the keychain, run `xcrun notarytool store-credentials sting` once, and then `scripts/release.sh 1.1.0` with the tag checked out. `--dry-run` stops before notarizing, and `--no-publish` stops before publishing.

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

- Typing help looks at most 1,000 lines up for the start of a code block in a quote, or of one that starts on its list marker's line, so further down it takes code for text. A cap of 10,000 should cost about 1 ms; run `scripts/bench.sh`.

**Moderate (days)**

- Typing help misses a quote on its list marker's line, and one indented four or more spaces inside a list. `/` opens no menu there, and Return can start a list item instead of continuing the quote. Table tools fail after two list markers for the same reason. The cause is `LineHead`, which all typing help depends on.
- Formulas have no chemistry (`\ce`), and do not share the commands they define. Sharing would make each drawing depend on the ones before it.
- Only image files can be dropped on the source. Apps that drag an image itself give an address or a promise of a file, which may need a download. Reading the image data where there is any would also need a mark for where it will go, because `NSTextView` shows none for it.

**Hard**

- Printed tables do not repeat their header row on the next page. Sting would have to work out the page breaks itself.
- Typing in a line of several hundred KB (minified JSON, inline images) is slow, because TextKit lays out the whole line again.
- A single huge block, such as a 1 MB table, takes half a second or more to refresh in the preview, because whole blocks are replaced. Typing stays fast.
- Find in the preview ignores accents. WebKit offers no setting for accents.

**By design**

- Vim keys have no mappings and no `.vimrc`, and `it`, `at` and `=` do nothing useful, because the engine leaves HTML and indentation to CodeMirror. `VimSuiteTests` lists every test of the engine's own that fails here, and why.
- Vim commands need a layout that types Latin letters. The engine can translate others (`langmap`), but nothing sets that up.
- In Vim's normal mode, `r` and `f` take no emoji or other character of two UTF-16 units, because the engine would take half of it.
- A search pattern in Vim that would take forever, such as `(a+)+$` on a long run of `a`, is given up by JavaScriptCore after about a second and counts as not found. The app waits that long each time it tries: once while you type the pattern, and twice at Return.
- Caps on the size and time of previews, exports, code colours, diagrams and formulas keep the app responsive. Where one hides something, the text is shown instead.
- A text that opens with `---`, then a line such as `Note: this`, and has another `---` within 500 lines is taken for frontmatter. Judging the later lines would make the page jump while typing.
- Bold, italic, strikethrough, inline code and links leave a paragraph alone when it goes on for more than 1,000 lines above or below the selection, and the bar dims their buttons. Without the rest of the paragraph, nobody can tell which marks belong together.
- The same commands change nothing where GFM would show their marks as text, which takes unusual text, such as taking the strikethrough off only the `a` in `~~a ~~b~~ c~~`.
- Table columns count Chinese, Japanese and Korean characters and emoji as two columns, which their fonts only roughly keep to.
- An empty line, or one that starts like a list, quote or heading, breaks a formula between `$$` lines, as on GitHub.

## License

Sting is under the [MIT license](LICENSE). The copies of Mermaid and Temml in `Sources/PreviewCore/Resources/Drawing` keep their own licenses, which are in the same folder. So does the Vim engine in `Sources/AppCore/Resources/Vim`, whose license is copied into the app. swift-cmark keeps its own too, in the `COPYING` file of its repository; `scripts/build-app.sh` puts a copy into the app. The emoji names come from [gemoji](https://github.com/github/gemoji), whose license is in `Resources/gemoji-LICENSE.txt` and in the app. A released app contains Sparkle's license in the same way.
