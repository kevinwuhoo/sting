---
title: Tables
description: Create tables, move between cells, and change rows and columns.
---

You edit tables in the source pane. The preview shows the result but can't be edited.

## Create a table

1. On an empty line, type `/table` and press **Return**.
2. Type the first column heading, then press **Tab** to go to the next cell.
3. Keep going. **Tab** in the last cell adds a new row.
4. To finish, press **Return** in the last row. If that row has text, press **Return** once more.

You can also write a table by hand:

```md
| Item  | Count |
|-------|------:|
| Pens  |    12 |
| Paper |     3 |
```

The line of dashes separates the header row from the rest. The colon in `------:` aligns that column to the right.

Leave an empty line after a table. Otherwise, text directly below it becomes another row.

### Paste from a spreadsheet

Copy cells in Google Sheets, Excel or Numbers and paste them. The first row becomes the header row. You need at least two rows and two columns: anything smaller is pasted as plain text.

A line break inside a cell becomes `<br>`. Merged cells are split, with the text in the first one.

To paste the plain text instead, press **⌥⇧⌘V**.

When you paste several lines into a cell, they stay in that cell, with `<br>` between them.

## Move between cells

| Key | What it does |
|---|---|
| Tab | Goes to the next cell, or to the start of the next row. In the last cell of the table, adds a row. |
| Shift-Tab | Goes to the previous cell. |
| Return | Goes to the cell below. In the last row, adds a row. |
| Return in an empty last row | Removes that row and leaves the table. |

Moving to a cell selects its text, so **typing replaces what's there**. To add to it instead, press an arrow key first.

If your selection covers more than one line, **Tab** and **Return** replace the selected text instead of moving. Press **⌘Z** to get it back.

## Line breaks and bars inside a cell

- **Line break:** type `<br>`, because **Return** always moves to another cell.
- **Bar:** type `\|`, even inside inline code. A plain `|` starts a new cell.

## Add rows and columns quickly

Move the pointer over a table and square **+** buttons appear. The one below adds a row at the end, and the one on the right adds a column at the end. You can click them several times in a row.

The buttons hide while you type or scroll. The row button appears only when the end of the table is in view, and it may stay hidden if there's text directly below the table.

To stop showing them, turn off **Show + buttons at tables** in **Sting > Settings** (**⌘,**).

## Change rows and columns

Right-click a cell, or put the cursor in it and use **Format > Table**, to:

- turn the header row on or off
- insert a row above or below, or a column to the left or right
- move a row up or down, or a column left or right
- align a column left, center or right
- delete a row or a column

To change several rows or columns at once, select across them first, then right-click inside the selection. The menu shows how many it will delete, such as **Delete 3 Rows**.

### The table bar

Put the cursor in a table and a small bar floats above it. Its first three buttons align the column that the cursor is in, and the lit one shows the current alignment. The last button turns the table's header row off and on, whichever row you're in.

- **At the top of a document** the bar goes below the table. In a table that fills the pane it stays at the edge, away from the row you're in.
- **When you select text with the mouse,** the [formatting bar](/guides/formatting/#formatting-bar) takes its place.
- **To hide it,** press **Escape**. It stays away until the cursor leaves the table. To stop showing it, turn off **Show table bar** in **Sting > Settings** (**⌘,**).
- **In very large tables** it doesn't appear: those of more than about 2,000 rows, or fewer if the rows are very long. Use the menus instead.

### Moving, aligning and headers

- **Moving:** the same cells stay selected, so you can choose the command again to move them further. For rows, you can also press **⌃⌘↑** and **⌃⌘↓**.
- **Aligning:** this changes the whole column. A tick shows the current alignment. Text is on the left unless you choose otherwise, and choosing center or right again puts it back there. The header is the exception: until you choose an alignment, its text is centered.
- **Header row:** turn it off and the first row becomes an ordinary one. Turn it on again to make it the header once more. Markdown always needs a line for the header, so the source keeps an empty one at the top. The preview, printouts and exported pages leave it out, but other apps and sites, such as GitHub, may show it as an empty row.
- **Moving and deleting the header:** it always stays first. You can't move or delete it, or add a row above it, even as part of a larger selection.
- **Last remaining column:** you can't delete it. To delete the whole table, select its text and press **Delete**.

## How columns line up

Sting pads the source so that the bars line up, and adds any missing bars at the ends of rows. This happens when you move with **Tab** or **Return**, use a table command or click a **+** button, but not while you type in a cell. The preview looks the same either way.

Tables wider than 120 characters or longer than 2,000 rows aren't lined up, but the keys and commands still work in them. Chinese, Japanese and Korean text and emoji line up only roughly.

Each move or command is a single step to undo, including any lining up.

## If Tab and Return don't work in a table

Check that **Complete lists and pairs while typing** is on in **Sting > Settings** (**⌘,**). It also controls these keys in tables. The table bar, the menus and the **+** buttons work either way.
