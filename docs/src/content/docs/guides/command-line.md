---
title: Command line
description: Open files in Sting from a terminal, write commit messages in it, and let a coding agent hand you a file.
---

With the `sting` command you can open files from a terminal, and other programs can use Sting as their editor.

## Install the command

Choose **Sting > Install Command Line Tool…**. Sting asks your shell where it looks for commands, puts a link called `sting` in one of those folders, and tells you which one. It uses the first of these that your shell knows and that you can write to:

1. `/usr/local/bin`
2. `/opt/homebrew/bin`
3. `~/.local/bin`
4. `~/bin`

If there is none, Sting shows a command that you can paste into a terminal instead. Sting never asks for your password itself, though that command does. If another program is already called `sting`, nothing is changed.

The link leads to the tool inside the app, so it stays up to date with Sting. If you move Sting to another folder, choose the menu item again. To uninstall the command, delete the link. Choosing the menu item again shows where it is.

## Open files

```bash
sting notes.md
sting plan.md notes.md
```

Sting starts if it isn't running. Several files open as tabs. If a file doesn't exist, you get an empty document with that name, and the file is made when you start typing or save. Its folder has to exist.

The command opens files only. To open a [folder](/guides/folders/), choose **File > Open…** in Sting.

### Go to a line

```bash
sting notes.md:42
sting notes.md:42:7
sting +42 notes.md
```

The first and last open the file at line 42, and the second puts the cursor at the 7th character of that line. This also works if the file is already open. Without a line, a file opens [where you left off](/guides/files/#pick-up-where-you-left-off).

### Open the output of a command

```bash
git log | sting
```

The text opens as a new document that isn't saved anywhere yet. To open files along with it, write `-` for the text: `git log | sting - notes.md`.

## Wait until you're done

With `--wait`, or `-w`, the command returns only when you have closed the document, or quit Sting:

```bash
sting --wait notes.md
```

With several files, it waits until all of them are closed. Pressing **⌃C** in the terminal stops the waiting, and the document stays open.

The command succeeds even if you changed nothing. It fails if Sting can't open a file, or stops unexpectedly.

### Write commit messages in Sting

```bash
git config --global core.editor "sting --wait"
```

`git commit` then opens the message in Sting. Write it and close the tab with **⌘W**, and git carries on. To cancel the commit, close the tab without a message.

Many other programs use the editor named in `EDITOR`. To set it, add this line to `~/.zshrc`:

```bash
export EDITOR="sting --wait"
```

### Use it with a coding agent

An agent that can run commands can show you a file, or wait while you edit it. For example, put this in the instructions it reads, such as `AGENTS.md`:

```md
When you have written a plan, open it with `sting --wait plan.md`.
When the command returns, I have finished editing: read the file again.
```

Some agents stop a command that takes long. If yours does, leave out `--wait` and tell it when you're done. Changes that the agent makes to an open file [appear by themselves](/guides/files/#changes-made-by-other-programs).

## All options

| Option | What it does |
|---|---|
| `-w`, `--wait` | Returns only when the files are closed |
| `+42` | Opens the next file at line 42 |
| `-` | Opens the text that is piped in |
| `--` | Takes everything after it as file names |
| `-h`, `--help` | Shows a summary |
| `--version` | Shows the version of Sting |
