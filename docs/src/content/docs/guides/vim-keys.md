---
title: Vim keys
description: Edit the source with Vim's modes and commands, what works, and what doesn't.
---

If you know Vim, you can edit the source with its keys. If you don't, leave this off: letters then type letters, as anywhere else.

## Turn it on

Open **Sting > Settings** (**⌘,**) and check **Vim keys**. It's off at first. The change applies at once, in every window.

A line below the source then shows the mode you're in, the keys of a command you haven't finished, and messages. In normal mode the cursor is a block. You start in **normal mode**, where keys are commands: press `i` to type, and **Escape** to go back.

Only the source has Vim keys, not the preview.

## What works

- **Modes:** normal, insert, replace, and visual by character, line and block.
- **Moving around:** `h` `j` `k` `l`, words, lines, paragraphs, `f` and `t`, `%`, marks, the jump list, and `gj` and `gk` for the rows of a wrapped line.
- **Editing:** operators with motions and text objects, such as `ciw`, `di(` or `dap`, counts, registers, macros, and `.` to repeat.
- **Searching:** `/` and `?` with regular expressions, `n`, `N`, `*` and `#`. Matches stay marked until you type `:noh`. A pattern without capital letters ignores case.
- **Commands:** `:s`, `:g`, `:sort`, `:d`, `:noh`, `:registers`, `:marks` and going to a line, such as `:42`.

In insert mode, everything works as it does without Vim keys: [lists and pairs](/guides/formatting/) complete themselves, `/` opens the insert menu, and input methods for other languages work as usual.

### Save and close

| Command | What it does |
|---|---|
| `:w` | Saves the document, like **File > Save** |
| `:q` | Closes the window, like **File > Close** |
| `:wq` or `:x` | Saves, then closes the window |

They always mean this document, so `:w` takes no file name. Sting [saves as you work](/guides/files/), also when you close a window with `:q`. So there is no `:q!`; choose **File > Revert to Saved** to go back.

### Undo

`u` and **Edit > Undo** take back one change of Vim's, such as `dd`, `ciw` with the new word, or a whole macro. While you're still in insert mode, **⌘Z** takes back only the last piece you typed.

### Copy and paste

`y`, `d` and `p` use Vim's own registers, which all windows share. For the Mac's clipboard, use the register `+` or `*`: `"+y` copies and `"+p` pastes. **⌘C**, **⌘X** and **⌘V** work too, in every mode.

## Sting's own shortcuts

Shortcuts with **⌘** work in every mode, and so do the menus. Keys without **⌘** belong to Vim while the source has the keyboard, so **Control** with a letter does what it does in Vim.

**Escape** first closes the insert menu, the link suggestions or an enlarged diagram, if one is open. Press it again for normal mode. The formatting bar and the table bar close too, but Vim gets the key at once.

Select text with the mouse, and you're in visual mode.

## What doesn't work

- **Your own mappings and `.vimrc`:** there are none. `:map` and its relatives do nothing but say so.
- **Vim's own patterns, at first:** patterns are written as in JavaScript, so `(a|b)+` needs no backslashes, and `:s` takes `$1` for a group. Type `:set nopcre` for Vim's way; it lasts until you quit Sting.
- **Other files and programs:** there is no `:e`, `:r`, `:source` or `:!`. Vim commands can't reach anything but the document and the clipboard.
- **Splits, tabs and folds:** use Sting's windows and tabs.
- **HTML tags and code:** `it` and `at` don't find tags, `gc` doesn't comment, and `=` doesn't indent.
- **Other alphabets:** in normal mode the keyboard has to type Latin letters. If yours types Greek or Cyrillic, for example, switch it for commands.
- **The last line:** if the document ends with a line break, the empty line after it counts as a line. `G` goes there, and `:sort` sorts it to the top.

## Very large documents

A command that takes longer than 5 seconds stops, and nothing is changed. After half a second you can also stop it by holding **Escape**. The line below the source says so.

- **`:g`** is for up to about 2,000 matching lines. With several thousand it can be too much for one command, and then nothing is changed.
- **`:s`** can run into the 5 seconds with more than about 100,000 matches.
