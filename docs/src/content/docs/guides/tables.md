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

To stop showing them, turn off **Format > Show + Buttons at Tables**.

## Change rows and columns

Put the cursor in a table, and a bar with every table command floats above it. Point at a button to see its name. You can:

- turn the header row on or off
- align a column left, center or right
- insert a row above or below, move it up or down, or delete it
- insert a column to the left or right, move it left or right, or delete it
- delete the whole table

The buttons work on the row and column that the cursor is in. A lit button is on, and a dimmed one can't be used there.

To change several rows or columns at once, select across them first. The delete buttons then remove all of them.

The same commands are in **Format > Table** and in the menu you get by right-clicking a cell.

### When the bar appears

- **It would cover the table:** at the top of a document the bar goes below the table instead. In a table that fills the pane it stays at the edge, away from the row you're in.
- **You select text inside one cell with the mouse:** the [formatting bar](/guides/formatting/#formatting-bar) takes its place.
- **It's in the way:** press **Escape** to hide it until the cursor leaves the table. To stop showing it, turn off **Format > Show Table Bar**.
- **The table is very large:** the bar doesn't appear for tables of more than about 2,000 rows, or fewer if the rows are very long. Use the menus instead.

### Moving, aligning and headers

- **Moving:** the same cells stay selected, so you can choose the command again to move them further.
- **Aligning:** this changes the whole column. A tick shows the current alignment, and choosing that alignment again removes it.
- **Header row:** if your first row isn't a header, untick **Header Row**. The row moves down and becomes an ordinary one. An empty row stays in its place, because Markdown tables always have a header row. Tick it again to turn the first row back into the header.
- **Moving and deleting the header:** it always stays first. You can't move or delete it, or add a row above it, even as part of a larger selection.
- **Last remaining column:** you can't delete it. Use **Delete Table** instead.

## How columns line up

Sting pads the source so that the bars line up, and adds any missing bars at the ends of rows. This happens when you move with **Tab** or **Return**, use a table command or click a **+** button, but not while you type in a cell. The preview looks the same either way.

Tables wider than 120 characters or longer than 2,000 rows aren't lined up, but the keys and commands still work in them. Chinese, Japanese and Korean text and emoji line up only roughly.

Each move or command is a single step to undo, including any lining up.

## If Tab and Return don't work in a table

Check that **Format > Complete Lists and Pairs While Typing** is on. It also controls these keys in tables. The table bar, the menus and the **+** buttons work either way.
