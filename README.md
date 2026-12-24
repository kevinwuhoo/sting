# Markdown Editor

A small, fast, native macOS editor for GitHub Flavored Markdown: highlighted source on the left, live preview on the right, scrolling together.

Built for macOS 26 or later, but tested only on macOS 27 so far. Building needs Xcode 27. The only dependency is [swift-cmark](https://github.com/swiftlang/swift-cmark), GitHub's own parser.

```bash
scripts/build-app.sh   # builds "build/Markdown Editor.app"
scripts/test.sh        # runs every test suite in parallel
scripts/bench.sh       # release benchmarks; fails if anything is over budget
```

## How it works

An edit takes this path:

1. `EditorView` updates its line index and colours only the visible lines. The key is on screen before any rendering starts.
2. `RenderPipeline` copies the text (about 1 ms per MB) and hands it to a background queue, which parses the whole document into HTML blocks.
3. Only the blocks that changed go to the web view, which patches them into the page.

One render runs at a time, always from the newest text, so slow documents refresh less often instead of falling behind.

| Module | Job |
|---|---|
| `MarkdownCore` | Text to HTML blocks with source lines. New dialects conform to `Dialect`. |
| `SourceHighlighting` | Incremental line index and tokenizer for the source pane |
| `DocumentIO` | Reads and writes files without changing encoding, BOM or line endings |
| `AppCore` | Windows, editor, preview, scroll sync, documents |
| `bench` | Benchmarks and their budgets |

## Choices worth knowing

- **The whole document is parsed on every edit.** It takes about 16 ms per MB in the background, which is simpler and safer than parsing incrementally.
- **TextKit 1, not 2.** TextKit 2 estimates off-screen heights, which made scroll sync land on the wrong line.
- **Documents are untrusted.** Scripts never run in the preview, and remote images stay off until you choose View > Load Remote Images. Local images work.
- **Changes made by other programs appear live**, unless you have unsaved edits.

## Known limits

- Typing inside a single line longer than about 100 KB (minified JSON, inline images) gets slow, because TextKit lays out the whole line again.
- A single huge block, such as a 1 MB table, takes a second or more to refresh in the preview. Typing stays fast.
- A file that starts with `---` and has another `---` within 500 lines is treated as having frontmatter, which the preview hides.
