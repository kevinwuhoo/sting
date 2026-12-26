---
title: Writing Markdown
description: The Markdown that the preview supports.
---

Markdown Editor supports [GitHub Flavored Markdown](https://github.github.com/gfm/), using GitHub's own parser.

## Tables

```md
| Item  | Count |
|-------|------:|
| Pens  |    12 |
| Paper |     3 |
```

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

## Alerts

Start a quote with `[!NOTE]`, `[!TIP]`, `[!IMPORTANT]`, `[!WARNING]` or `[!CAUTION]`:

```md
> [!TIP]
> Press ⌘2 to see the source and preview side by side.
```

## Frontmatter

YAML between `---` lines at the very start of a file is treated as frontmatter, and the preview hides it:

```md
---
title: My page
---
```

## HTML

You can use HTML in a document, but scripts never run.

## MDX

You can open and edit `.mdx` files, but they are previewed as ordinary Markdown. Imports and components are not run.
