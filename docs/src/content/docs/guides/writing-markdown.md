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

You can name the language, but the preview doesn't color the code.

## Task lists

```md
- [x] Write the draft
- [ ] Send it for review
```

Checkboxes in the preview can't be clicked. Edit the source to tick one.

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

## Diagrams

A code block with the language `mermaid` is drawn as a diagram:

````md
```mermaid
flowchart LR
  Draft --> Review --> Publish
```
````

[Mermaid's guide](https://mermaid.js.org/intro/syntax-reference.html) explains how to write flowcharts, sequence diagrams, Gantt charts, pie charts and more. Diagrams follow the light or dark appearance of your Mac. Links and clicks in them don't work.

VoiceOver reads the words in a diagram. To describe it yourself, add lines such as `accTitle: How we publish` and `accDescr: From draft to publication` below its first line.

## Math

Write formulas in LaTeX, as on GitHub:

| To get | Type |
|---|---|
| A formula in a sentence | `$x^2 + y^2$` |
| The same, if Markdown gets in the way | `` $`x^2 + y^2`$ `` |
| A formula on its own line | `$$x^2 + y^2$$` |

Longer formulas fit well in a code block with the language `math`:

````md
```math
\begin{aligned}
  a &= b + c \\
    &= d
\end{aligned}
```
````

Prices such as $5 and $10 stay ordinary text, because a formula can't end right after a space or right before a letter or digit. If other text turns into a formula, put a backslash before the dollar sign: `\$`. Inside a formula, `\$` is a dollar sign too.

## While you type

A diagram or formula is drawn again when you stop typing for a moment. Until then the preview keeps the last drawing. If something is wrong with it, you see what you typed and a short explanation.
