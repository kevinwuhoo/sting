---
title: Formatting text
description: Format with the bar, the / menu, the Format menu or the keyboard.
---

You can type Markdown yourself or let Sting add it. These tools work in the source pane, but not inside code blocks or frontmatter.

## Formatting bar

Select text with the mouse and a bar appears over it. Selecting with the keyboard doesn't show it. Its menu switches between plain text and headings, and its buttons cover everything else, such as bold, links, lists and code.

A lit button means that the format is already on. Press it to take the format off. To hide the bar, press **Escape** or carry on typing.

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
| Back to plain text | ⌥⌘0 |

Most of these work as a switch: use the same shortcut again to take the format off.

See [all keyboard shortcuts](/reference/keyboard-shortcuts/).

## Lists

- **Return** starts the next item. On an empty item, it moves out one level or ends the list.
- **Tab** and **Shift-Tab** nest an item and everything inside it, or move it back out.

If you add an item in the middle of a numbered list, the numbers below it stay the same in the source. The preview still counts correctly.

## Brackets, quotes and marks

- With text selected, typing `*`, `_`, `` ` ``, `~`, `[`, `(` or `"` wraps the selection.
- With nothing selected, `[`, `(`, `` ` `` and `"` also add their closing half.
- Typing the closing half yourself moves past the one that's already there.
- **Delete** between an empty pair removes both halves.

## Links

- Select text and paste a web or email address over it to turn the text into a link.
- Or select text and type `[`, then type the address where the cursor lands.

## Turn off what you don't want

These settings are at the bottom of the **Format** menu, and all are on at first:

| Setting | What it controls |
|---|---|
| Complete Lists and Pairs While Typing | Help with lists, brackets, quotes and links, and **Tab** and **Return** in tables |
| Show Formatting Bar on Selection | The formatting bar |
| Show Insert Menu After Typing / | The `/` menu |
| Show + Buttons at Tables | The **+** buttons |
