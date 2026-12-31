---
title: Keyboard shortcuts
description: Sting's menu shortcuts, and the keys that help while you type.
---

## File

| Action | Shortcut |
|---|---|
| New | ⌘N |
| Open | ⌘O |
| Quick Open | ⇧⌘O |
| Quick Open, in a window with a folder and no text selected | ⌘K |
| Close | ⌘W |
| Save | ⌘S |
| Duplicate | ⇧⌘S |
| Lock Document | ⌃⌘L |
| Page Setup | ⇧⌘P |
| Print | ⌘P |

## Edit

| Action | Shortcut |
|---|---|
| Undo | ⌘Z |
| Redo | ⇧⌘Z |
| Cut | ⌘X |
| Copy | ⌘C |
| Copy as Rich Text | ⌃⌘C |
| Paste | ⌘V |
| Paste as Plain Text | ⌥⇧⌘V |
| Select All | ⌘A |
| Move Line Up | ⌃⌘↑ |
| Move Line Down | ⌃⌘↓ |
| Find | ⌘F |
| Find and Replace, in the source only | ⌥⌘F |
| Find Next | ⌘G |
| Find Previous | ⇧⌘G |
| Use Selection for Find | ⌘E |
| Go to Line | ⌘L |
| Find in Folder | ⇧⌘F |

The Find shortcuts work in the pane you're in, the source or the preview. In the find bar, **Return** and **⇧Return** go to the next and previous match, and **Escape** closes the bar. In the Go to Line field, **Return** goes to the line and **Escape** closes the field.

## Format

| Action | Shortcut |
|---|---|
| Bold | ⌘B |
| Italic | ⌘I |
| Inline Code | ⌥⌘C |
| Strikethrough | ⌥⌘X |
| Link. In a window with a folder, only with text selected. | ⌘K |
| Heading 1 | ⌥⌘1 |
| Heading 2 | ⌥⌘2 |
| Heading 3 | ⌥⌘3 |
| Body | ⌥⌘0 |
| Bulleted List | ⌥⌘4 |
| Numbered List | ⌥⌘5 |
| Task List | ⌥⌘6 |
| Quote | `⌘'` |
| Code Block | ⌥⇧⌘C |

Use the same shortcut again to take a format off. In a code block, only the Code Block shortcut works, and it turns the block back into ordinary text. Headings 4 to 6, callouts and table commands have no shortcut, but they're in the **Format** menu.

## While typing

These work in the source pane, but not in frontmatter. In code blocks, only the keys under [Code blocks](#code-blocks) work.

### Lists and quotes

| Key | What it does |
|---|---|
| Return | Continues the list or quote. On an empty item, moves out one level or ends the list. |
| Tab | Nests a list item and everything inside it |
| Shift-Tab | Moves a list item back out |

### Tables

| Key | What it does |
|---|---|
| Tab | Goes to the next cell. In the last cell, adds a row. |
| Shift-Tab | Goes to the previous cell |
| Return | Goes to the cell below. In the last row, adds a row. |
| Return in an empty last row | Removes that row and leaves the table |
| Escape | Hides the table bar until the cursor leaves the table |

### Code blocks

| Key | What it does |
|---|---|
| Tab | Moves the cursor to the next indentation step |
| Tab with text selected | Indents every line the selection touches |
| Shift-Tab | Moves the line, or every selected line, back one step |

### Brackets, quotes and marks

| Key | What it does |
|---|---|
| `*` `_` `` ` `` `~` `(` `"` with text selected | Wraps the selection |
| `[` with text selected | Makes a link and puts the cursor where the address goes |
| `[` `(` `` ` `` `"` with nothing selected | Also adds the closing half |
| Delete between an empty pair | Removes both halves |
| ⌘V of an address over selected text | Turns the text into a link, if it is an email address or a web address that starts with `https://` or `http://` |

### The / menu

| Key | What it does |
|---|---|
| `/` at the start of an empty line, list item or quote | Opens the menu |
| ↑ and ↓ | Choose an item |
| Return or Tab | Inserts it |
| Escape | Closes the menu and keeps the slash |

### Link suggestions

| Key | What it does |
|---|---|
| `#` in the address of a link | Lists the headings in the document, or in the file before the `#` |
| `(` after `[text]` or `![description]`, or `/` in the address | Lists files and folders |
| ↑ and ↓ | Choose an item |
| Return or Tab | Inserts it |
| Escape | Closes the list |

### Emoji names

| Key | What it does |
|---|---|
| `:` and at least two letters | Lists the emoji whose names match |
| ↑ and ↓ | Choose an emoji |
| Return or Tab | Inserts its name |
| Escape | Closes the list |

## Vim keys

With [Vim keys](/guides/vim-keys/) on, keys without ⌘ are Vim's while the source has the keyboard. These are Sting's own meanings:

| Key | What it does |
|---|---|
| `:w` | Saves the document |
| `:q` | Closes the window |
| `:wq` or `:x` | Saves, then closes the window |
| `"+y` and `"+p` | Copy to and paste from the clipboard |
| Escape | Closes an open menu, or else goes to normal mode |

## View

With ⌥ added, ⌘1 to ⌘3 make headings instead of changing the layout, and ⌘0 turns a heading back into body text.

| Action | Shortcut |
|---|---|
| Editor | ⌘1 |
| Split | ⌘2 |
| Preview | ⌘3 |
| Table of Contents | ⌃⌘S |
| Files, in a window with a folder | ⇧⌘E |
| Actual Size | ⌘0 |
| Make Text Bigger | ⌘+ |
| Make Text Smaller | ⌘- |
| Enter Full Screen | ⌃⌘F |

### The list of files

| Key | What it does |
|---|---|
| ↑ and ↓ | Select a file or folder |
| ← and → | Close and open a folder |
| Return | Shows the selected file |
| ⌘Return | Opens it in a new tab |
| ⌘Delete | Moves it to the Trash |
| Escape | Goes back to the text |

In the results of [Find in Folder](/guides/folders/#find-in-folder), the same keys work, except ⌘Delete. Press ↓ in the search field to go to them.

### Checkboxes and diagrams in the preview

| Key | What it does |
|---|---|
| Option-Tab, or Tab if Keyboard navigation is on in System Settings | Goes to the next checkbox, diagram or link |
| Space | Ticks or clears the checkbox |
| Space or Return on a diagram | Enlarges it |
| + and - in an enlarged diagram | Zoom in and out |
| 0 | Shows the whole diagram |
| Arrow keys | Move around |
| Escape | Goes back to the text |

## App and window

| Action | Shortcut |
|---|---|
| Settings | `⌘,` |
| Minimize | ⌘M |
| Hide Sting | ⌘H |
| Hide Others | ⌥⌘H |
| Quit | ⌘Q |
| Sting Help | ⌘? |

macOS may use ⌘? to open the **Help** menu instead. Choose **Sting Help** there to open this guide.
