---
title: Tables
description: Create tables, move between cells, and change rows and columns.
---

To add a table, type `/table` on an empty line and press **Return**. You can edit tables in the source pane, not in the preview.

## Move between cells

| Key | What it does |
|---|---|
| Tab | Goes to the next cell |
| Shift-Tab | Goes to the previous cell |
| Return | Goes down one row |

**Tab** in the last cell and **Return** in the last row both add a new row. **Return** in an empty last row removes that row and leaves the table.

The columns in the source line up each time you move. Tables wider than 120 characters or longer than 2,000 rows are left as they are.

## Add rows and columns quickly

Point at a table and **+** buttons appear. The one below adds a row, and the one on the right adds a column. If they get in your way, turn off **Format > Show + Buttons at Tables**.

## Change rows and columns

Right-click a cell, or use **Format > Table**, to:

- insert a row above or below, or a column to the left or right
- move a row up or down, or a column left or right
- align a column left, center or right
- delete a row, a column or the whole table

To delete several rows at once, select them first.

## Write a table by hand

```md
| Item  | Count |
|-------|------:|
| Pens  |    12 |
| Paper |     3 |
```

The colon in `------:` aligns the column to the right.
