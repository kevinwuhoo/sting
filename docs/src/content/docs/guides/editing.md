---
title: Editing and preview
description: Switch layouts, change the text size, move around with the table of contents, sync scrolling, move lines, and find text.
---

## Choose a layout

Use the buttons in the toolbar, the **View** menu, or the keyboard:

| Layout | Shows | Shortcut |
|---|---|---|
| Editor | Source only | ⌘1 |
| Split | Source and preview | ⌘2 |
| Preview | Preview only | ⌘3 |

In Split, drag the divider to resize the panes.

Sting follows the Light or Dark appearance set for your Mac.

## Go from the preview to the source

Double-click a word in the preview to put the cursor there in the source, ready to type. If you only see the preview, Sting switches to Split first. Double-clicking a formula takes you to its source. Clicking a diagram [enlarges it](/guides/writing-markdown/) instead.

Links, checkboxes and the titles of collapsible sections keep their usual behavior. To select text in the preview by double-clicking and copy it, turn off **Double-click the preview to edit that place** in **Sting > Settings**.

## Change the text size

Press **⌘+** to make the text bigger, **⌘-** to make it smaller, and **⌘0** to go back to the normal size. The commands are also in the **View** menu.

The size applies to the source and the preview, in every window, and Sting remembers it. In the preview, images and spacing grow and shrink with the text. You stay at the same place in the document.

## Move around with the table of contents

Press **⌃⌘S**, use the button in the toolbar, or choose **View > Table of Contents** to list the document's headings beside the text. Click a heading to go there in both panes. The cursor goes there too, so you can start typing straight away.

The list highlights the section you're reading, and you can fold sections to shorten it. It works in all three layouts. Headings inside quotes, lists and HTML tags aren't listed.

If you leave the table of contents open, it's also open in documents you open later.

## Scroll both panes together

The panes scroll together, whichever one you scroll. To scroll them separately, turn off **View > Sync Scrolling**. This applies only to the document you're in, and it's on again in the next one you open. The table of contents still moves both panes.

## Move lines

In the source, press **⌃⌘↑** or **⌃⌘↓** to move the line you're on, or all the lines you've selected. Hold the keys to keep going. The commands are also in the **Edit** menu.

What belongs together moves together:

- **List items** take everything inside them along and move past the next item of the same list. If the numbers of a list count up, they still do afterwards. To move a list past other text, select the whole list.
- **Code blocks** move as a whole when you're on a line with a fence (`` ``` ``). Inside the block, lines move only within it.
- **Table rows** move below the header row. To move the table, select all of it.
- **Quotes** move as a whole when all of their lines are selected. Otherwise lines stay in their quote.

Other lines go past a list, table, quote or code block in one step, so they never end up inside it. If needed, Sting adds an empty line to keep them apart. Frontmatter never moves. When the lines can't go any further, the commands are dimmed.

## Find and replace

Press **⌘F** to find text in the pane you're working in: the source or the preview. If you only see the preview, it searches there. **⌘G** and **⇧⌘G** move between matches and start over at the other end; the arrows in the find bar do the same. To search for the selected text, press **⌘E**, then **⌘G**. **Escape** closes the find bar.

The bar shows which match you're at, such as **3 of 17**. The count stops at 1,000. A narrow pane has no room for it, and a very narrow one none for the arrows. In the source, every other match is marked too.

Click the magnifying glass for options. **Ignore Case** works in both panes. In the source you can also look only for text that a word starts with, or for full words.

In Split, the source scrolls along when you go to a match in the preview. Text inside closed collapsible sections is found too, and the section opens.

To find and replace, click in the source and press **⌥⌘F**, or click the small arrow at the left of the find bar. **Replace** changes the match you're at and goes to the next one. **All** changes every match, and one **⌘Z** brings them all back. You can't type in the preview, so you can't replace text there.

## Check spelling

Spell checking is off when you open a document. Turn it on for that document with **Edit > Check Spelling While Typing**.

Sting never corrects your spelling or turns straight quotes into curly ones.
