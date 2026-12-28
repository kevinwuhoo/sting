---
title: Formatting text
description: Format with the bar, the / menu, the Format menu or the keyboard.
---

You can type Markdown yourself or let Sting add it. These tools work in the source pane, but not inside code blocks or frontmatter. The one exception is **Code Block**, which also turns the code block you're in back into ordinary text.

## Formatting bar

Select text with the mouse and a bar appears over it. Selecting with the keyboard doesn't show it. Its menu switches between plain text and headings, and its buttons cover everything else, such as bold, links, lists and code.

A lit button means that the format is already on. Press it to take the format off. A dimmed button doesn't apply to what you've selected. For example, text in a table can be bold but can't be a heading.

To hide the bar, press **Escape** or carry on typing.

## The / menu

Type `/` at the start of an empty line, list item or quote to insert:

- Headings
- Bulleted, numbered and task lists
- [Tables](/guides/tables/)
- Code blocks, quotes and [callouts](/guides/writing-markdown/#callouts)
- Dividers, images and collapsible sections

Keep typing to narrow the list: `/todo` finds Task List. Choose with **↑** and **↓**, then press **Return** or **Tab**, or click. **Escape** closes the menu and leaves the slash as text.

Some items appear only when you type for them: headings 4 to 6, and callouts other than Note. Callouts aren't offered inside lists or quotes, where they don't work.

## Format menu and shortcuts

Everything in the bar is also in the **Format** menu. The ones worth learning first:

| Format | Shortcut |
|---|---|
| Bold | ⌘B |
| Italic | ⌘I |
| Link | ⌘K |
| Heading 1, 2 or 3 | ⌥⌘1, ⌥⌘2, ⌥⌘3 |
| Body, which turns a heading back into ordinary text | ⌥⌘0 |

Most of these work as a switch: use the same shortcut again to take the format off.

### Words and phrases

You don't need to select anything to use bold, italic, inline code or strikethrough:

- **In a word, or right after it,** the shortcut formats the whole word.
- **On an empty spot,** it adds the marks and puts the cursor between them. Type your text, then use the shortcut again to move past the closing marks.

If you select part of a word next to punctuation, the format may grow to cover the whole word. Otherwise the marks would show up as plain text in the preview.

### Whole lines

Headings, lists and quotes apply to the whole line, or to every line your selection touches. To change to a different heading level or kind of list, use the new shortcut. You don't need to remove the old one first.

A task can't also be a heading. Making a task a heading removes its checkbox, and making a heading a task removes the heading.

The bar and the shortcuts differ when you make a list item a heading, or a heading a list item. **The bar** replaces one with the other. **Shortcuts and the Format menu** keep both, giving you a heading inside a list item. In the same way, **Text** in the bar turns a heading or a list item into ordinary text, while **Body** (⌥⌘0) only removes a heading.

### Quotes, callouts and code blocks

- **Quote** on a callout turns it into a plain quote. Use it again to remove the quote.
- **A different callout** changes the kind of the whole callout.
- **Code Block** always covers whole lines. Use it again anywhere in the block to turn it back into ordinary text.

See [all keyboard shortcuts](/reference/keyboard-shortcuts/).

## Lists and quotes

- **Return** starts the next item, or the next line of a quote. On an empty item, it moves out one level or ends the list. On an empty line, it ends the quote.
- **Tab** nests an item under the one above it, along with everything inside it. **Shift-Tab** moves it back out.

If you add an item in the middle of a numbered list, the numbers below it stay the same in the source. The preview still counts correctly.

When a list item is too long for one row, its other rows start under its words. This is only how the source looks: nothing is added to the file. To start them at the left edge instead, turn off **Line up wrapped list items** in **Sting > Settings** (**⌘,**).

## Code blocks

In a code block, **Tab** moves the cursor to the next indentation step. With text selected, it indents every line the selection touches. **Shift-Tab** moves the line, or all selected lines, back one step.

Sting indents the way the block already does, with tabs or with 2 to 4 spaces, and starts with 4 spaces. The lines with the fences (`` ``` ``) don't move, and Shift-Tab never moves code out of its block.

If you select several lines of ordinary text, or a mix of text and code, **Tab** leaves them as they are.

## Brackets, quotes and marks

- With text selected, typing `*`, `_`, `` ` ``, `~`, `(` or `"` wraps the selection. `[` makes [a link](#links).
- With nothing selected, `[`, `(`, `` ` `` and `"` also add their closing half. `*`, `_` and `~` don't, because they're often meant literally, as in `~5` or `*.md`.
- Typing the closing half yourself moves past the one that's already there.
- **Delete** between an empty pair removes both halves.

## Links

Press **⌘K** to add a link:

| Where you are | What ⌘K does |
|---|---|
| On a word or selected text | Makes it a link and puts the cursor where the address goes |
| On a selected web address | Uses it as the address and puts the cursor where the text goes |
| On an empty spot | Adds an empty link and puts the cursor where the text goes |
| In a link | Removes the link and keeps its text |

There are two other ways, both starting with selected text:

- Paste an address over it. It can be a web address that starts with `https://` or `http://`, or an email address, with or without `mailto:`. It must be the only thing you copied. The text must be on one line, and not in code or another link.
- Type `[`, then type the address where the cursor lands.

While you type the address, Sting [suggests headings and files](/guides/images-and-links/#pick-a-heading-or-file).

## Paste from web pages and other apps

When you paste from a web page, Google Docs, Word or Slack, Sting turns the formatting into Markdown. It keeps headings, lists, task lists, quotes, tables, code blocks, links, images from the web, bold, italic, strikethrough and inline code. Colors, fonts and sizes are left out. In a quote or list item, the pasted text becomes part of it.

Cells copied from Google Sheets, Excel or Numbers become [a table](/guides/tables/#paste-from-a-spreadsheet).

Characters such as `*` get a backslash only where they would otherwise be read as Markdown.

The plain text is pasted instead when:

- the cursor is in code, a formula, HTML or frontmatter
- the cursor is in a table, and the text has more than one line or contains a `|`
- you copied code from an editor, or just one code block
- you copied text without formatting, or only an address
- you have more than one selection
- you copied a very large page

To paste plain text at any other time, press **⌥⇧⌘V** or choose **Edit > Paste as Plain Text**. If you don't like what a paste did, **⌘Z** undoes all of it.

## Turn off what you don't want

The bar, the `/` menu, link suggestions and the help while typing can each be turned off in **Sting > Settings** (**⌘,**). See [what each setting does](/guides/settings/).
