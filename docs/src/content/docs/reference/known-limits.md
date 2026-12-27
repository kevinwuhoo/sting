---
title: Known limits
description: Where Sting slows down or behaves unexpectedly.
---

## Large documents

- **Very long lines:** typing gets slow inside a single line longer than about 100 KB, such as minified JSON or an image stored in the document as text.
- **Very large blocks:** a single huge block, such as a 1 MB table, can take half a second or more to refresh in the preview. Typing stays fast.
- **Very large previews:** if a document expands to about 40 MB of HTML, the preview is cut short and says so. Your text is not affected.

## Formatting and typing help

- **Formatting across lines:** the Format menu works line by line, so it doesn't recognize bold text that continues on the next line.
- **Quotes in lists:** typing help, including the `/` menu, doesn't recognize a quote on the same line as its list marker, or a quote inside a list nested two levels deep.
- **Long selections:** the formatting bar doesn't appear when the selected lines hold more than about 10,000 characters. Shortcuts still work.
- **Tables in nested lists:** the table tools don't work on a table that starts right after two list markers, such as `- - a | b`.
- **Table columns:** Chinese, Japanese and Korean text and emoji line up only roughly in the source. Tables wider than 120 characters or longer than 2,000 rows aren't lined up at all.
- **Pasting from other apps:** formatting comes across only from apps that also copy it as a web page, as browsers and most office apps do. From other apps you get plain text.
- **Pasting images:** only images with a web address are kept, as a link to that address.
- **Pasting into a table cell:** text that would need more than one line, or that contains a bar, is pasted as plain text.
- **Pasting tab-separated text:** rows from an app that copies only text become a table if they look like one. If a row after the first starts with an empty cell, they stay plain text.
- **Long code blocks in quotes or lists:** more than 1,000 lines in, typing help may treat code as ordinary text.

## Preview

- **Code colors:** Sting recognizes the common parts of each language but doesn't fully understand it, so a color can be wrong here and there. Code without a language that Sting [knows](/guides/writing-markdown/#code-blocks) stays plain, as does a code block longer than 200,000 characters. In a very long line, only about the first 2,000 characters are colored.
- **Formulas between `$$` lines:** an empty line ends the formula, and a line that starts like a list, quote or heading, such as `- b`, breaks it. Use a `math` code block instead.
- **LaTeX:** chemistry (`\ce`), links and images aren't supported in formulas. A command you define in one formula doesn't work in the others.
- **Large diagrams and formulas:** a diagram with more than 500 connections or 50,000 characters, a very long formula, and anything that takes longer than 3 seconds to draw is shown as text.
- **Math in HTML:** formulas inside HTML blocks are shown as text.
- Find ignores accents, so `resume` also finds `résumé`. In the source it doesn't. The find bar doesn't show the number of matches, and its options, such as Ignore Case, apply when you press Return, not while you type.
- Only the checkboxes of task lists can be changed there. To edit anything else, use the source.
- A task right after another list marker, such as `- - [ ] a`, is shown as text instead of a checkbox.

## Printing

- When a table continues on the next page, its header row isn't repeated there. In tables of more than 10,000 rows, a row can be split between two pages.
- Very wide tables are printed small, and some words in them may be split over two lines.
- An image from the web that takes longer than ten seconds to load is left out.

## Exported pages

- An SVG drawing written into the document becomes an image, so links and text in it can't be clicked or selected.
- Diagrams and formulas that can't be drawn appear as text, without the reason.
- In a document with a very large amount of code, some of it may have no colors.
- A document that takes longer than about 30 seconds to convert can't be exported, and Sting says so.

## Text mistaken for frontmatter

If a file opens with `---`, then a line such as `Note: this`, and has another `---` within 500 lines, everything between them is treated as frontmatter. The preview shows it, but not as Markdown. To avoid this, put a blank line after the first `---`.
