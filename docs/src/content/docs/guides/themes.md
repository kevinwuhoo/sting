---
title: Themes and your own CSS
description: Change how the preview, printed pages and exported web pages look, with a theme or a style sheet of your own.
---

The preview has three themes, and you can change any of them with a CSS file of your own. Both settings are in **Sting > Settings** (**⌘,**). They apply at once, in every window. Your documents don't change.

## Choose a theme

Choose one next to **Preview theme**:

- **GitHub** looks much like a file on GitHub. This is the theme at first.
- **Book** is for reading longer texts. It has a serif font, slightly larger text and a narrower column, on warm paper.
- **Compact** shows as much as possible at once, with small text, tight spacing and wide lines.

Each has light and dark colors, and follows the [appearance](/guides/settings/#appearance) you've set.

## Use your own CSS

If you know some CSS, you can change the look with a file of your own: fonts, colors, spacing, the width of the text.

Your file is added on top of the theme you chose. It doesn't replace the theme, so write only the rules you want to change. Everything else stays as the theme has it. For example, this is a complete file, which changes the color of headings and nothing else:

```css
h1, h2, h3, h4, h5, h6 {
  color: #b3541e;
}
```

To use a file:

1. Write your rules in a text file whose name ends in `.css`.
2. In **Sting > Settings**, open the menu next to **CSS on top of theme** and choose **Choose File…**.

Your rules come after those of the theme, so yours win where both set the same thing with the same selector. If a rule seems to do nothing, the theme may have a more specific selector for that place, such as `pre code` rather than `code`. Use the same one.

When you save the file in another app, the preview changes with it.

If you rename the file or move it to another folder, Sting finds it again when it next starts. Until then it goes on using the rules it has.

To stop using the file, choose **None** in the same menu. The file itself stays where it is.

### Start from the plainest base

If you want to decide most of the look yourself, choose the **GitHub** theme. Book and Compact are made of further rules on top of it, so with GitHub there is the least to change. There is no theme without any styling: what you leave out of your file always looks as in GitHub.

### A longer example

This example makes the text wider, changes the color of links, and centers the main heading:

```css
:root {
  --link: #0a7d5a;
}

@media (prefers-color-scheme: dark) {
  :root {
    --link: #5fd3ae;
  }
}

body {
  font-family: "Avenir Next", sans-serif;
}

body > main > div {
  padding: 0 max(28px, 50% - 550px);
}

h1 {
  text-align: center;
}
```

### What you can change

Most of a document is ordinary HTML, so selectors such as `h1`, `p`, `a`, `li`, `blockquote`, `table`, `th`, `td`, `pre`, `code`, `kbd`, `hr` and `img` do what you'd expect. These are for the rest:

| Selector | What it is |
|---|---|
| `body > main > div` | Holds the text. Its left and right padding sets how wide the text is. |
| `.frontmatter` | The table of properties at the top |
| `.alert` | A callout, together with `.note`, `.tip`, `.important`, `.warning` or `.caution` |
| `.alert-title` | The title of a callout |
| `.footnotes` | The footnotes at the end |
| `.diagram` | A Mermaid diagram |
| `.inline`, `.display` | A formula in the text, or on a line of its own |
| `pre[lang="swift"]` | Code blocks in one language |

Many colors are variables, which is the easiest way to change them:

| Variable | Used for |
|---|---|
| `--text`, `--page` | The text and what is behind it |
| `--muted` | Quotes, footnotes and other quiet text |
| `--line` | Borders and rules |
| `--soft` | Behind code blocks and, in the GitHub theme, every other table row |
| `--code` | Behind code in the text |
| `--link` | Links |
| `--accent` | Set it on `.note`, `.tip` and so on, for the color of that callout |
| `--comment`, `--keyword`, `--string`, `--constant`, `--function`, `--type`, `--name`, `--deleted` | Colors in code |

If you change colors, give them for dark mode too, inside `@media (prefers-color-scheme: dark)`. To change only what is printed, use `@media print`.

### What it can't do

A style sheet can't load anything, neither from the web nor from your Mac. That way, a file you got from someone else can't tell a website what you're reading, even if you turned on **View > Load Remote Images**. So Sting ignores:

- `@import` and `@font-face`. You can use any font that is installed on your Mac by its name.
- `url()`, except for an image written into the style sheet itself, as in `url("data:image/png;base64,…")`.
- Functions and rules that Sting doesn't know.

The rest of the file still works, and the Settings window tells you if parts are ignored. The colors and fonts inside diagrams can't be changed either, because diagrams are images.

If Settings says **"This file can't be used"**, the file is missing, can't be read, is larger than 1 MB or isn't text in UTF-8. The preview then shows the theme alone.

## On paper and in exported pages

[Printed pages, PDFs](/guides/files/#print-or-export-as-pdf) and [exported web pages](/guides/files/#export-as-html) use your theme and your CSS too. A few things differ on paper:

- The colors are the light ones, and the page stays white, unless your CSS gives `body` another background.
- The text is as wide as the paper's margins allow, and themes don't change its basic size.

An exported page looks for fonts on the reader's device. If a font isn't there, the page shows another one.
