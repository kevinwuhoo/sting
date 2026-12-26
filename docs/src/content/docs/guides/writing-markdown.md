---
title: Writing Markdown
description: The Markdown that the preview supports.
---

Sting supports [GitHub Flavored Markdown](https://github.github.com/gfm/), using GitHub's own parser. For tables, see [Tables](/guides/tables/).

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

The line after the first `---` must be a key such as `title:`, or a comment followed by one. Otherwise Sting treats the lines as ordinary Markdown. To change frontmatter, edit the source.

## HTML

You can use HTML in a document, but scripts never run.

## MDX

You can open and edit `.mdx` files, but they are previewed as ordinary Markdown. Imports and components are not run.
