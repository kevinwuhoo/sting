---
title: Writing Markdown
description: The Markdown that the preview supports.
---

Sting supports [GitHub Flavored Markdown](https://github.github.com/gfm/), using GitHub's own parser.

## The basics

| To get | Type |
|---|---|
| Heading | `# Title`, or `##` to `######` for smaller ones |
| Bold | `**text**` |
| Italic | `*text*` |
| Inline code | `` `text` `` |
| Link | `[text](https://example.com)` |
| Image | `![description](picture.png)` |
| Bulleted list | `- item` |
| Numbered list | `1. item` |
| Quote | `> text` |
| Divider | `---` with an empty line above it |

Leave an empty line between paragraphs. Web addresses become links by themselves.

For tables, see [Tables](/guides/tables/). To add formatting without typing the marks, see [Formatting text](/guides/formatting/).

## Code blocks

Put three backticks on the lines above and below the code:

````md
```swift
print("Hello")
```
````

Name the language after the first backticks, as here, and the preview colors the code. The usual short names, such as `js`, `py` and `sh`, work too.

Sting colors Swift, JavaScript, TypeScript, JSX, Python, Go, Rust, C, C++, Objective-C, C#, Java, Kotlin, Ruby, PHP, shell scripts, SQL, JSON, YAML, TOML, HTML, XML, CSS, diffs, Dockerfiles and Markdown. Code in any other language, or without a name, stays plain. In a `console` block, only the lines that start with a prompt such as `$` are colored.

## Task lists

```md
- [x] Write the draft
- [ ] Send it for review
```

Click a checkbox in the preview to tick or clear it. The source changes with it, and **⌘Z** undoes it. With the keyboard, click in the preview, press **Option-Tab** until you reach a checkbox, then press **Space**. If Keyboard navigation is on in System Settings, use **Tab** instead.

A checkbox made with an HTML `<input>` tag can't be ticked.

## Strikethrough

```md
The meeting is on ~~Monday~~ Tuesday.
```

## Footnotes

```md
This needs a source.[^1]

[^1]: Here it is.
```

Footnotes always appear at the end of the preview.

## Callouts

Start a quote with `[!NOTE]`, `[!TIP]`, `[!IMPORTANT]`, `[!WARNING]` or `[!CAUTION]`, or choose **Format > Callout**:

```md
> [!TIP]
> Press ⌘2 to see the source and preview side by side.
```

Callouts don't work inside lists or other quotes.

## Frontmatter

YAML between two `---` lines at the very start of a file is frontmatter. The preview shows it above the text, as a table if it's simple:

```md
---
title: My page
tags: [draft, notes]
---
```

The line after the first `---` must be a key such as `title:`, or a comment followed by one. Otherwise Sting treats the lines as ordinary Markdown. TOML between `+++` lines isn't supported. To change frontmatter, edit the source.

## HTML

You can use HTML in a document. Scripts never run, and custom styles have no effect.

`<details>` makes a section that readers can fold:

```md
<details>
<summary>More information</summary>

This text is hidden at first.

</details>
```

## MDX

You can open and edit `.mdx` files, but they are previewed as ordinary Markdown. Imports and components are not run.

## Diagrams and math

Mermaid diagrams and math formulas aren't drawn. The preview shows them as text.
