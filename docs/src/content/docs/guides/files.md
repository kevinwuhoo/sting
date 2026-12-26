---
title: Files and saving
description: Autosave, changes from other programs, and text encodings.
---

## Saving

Documents save automatically as you work. Press **⌘S** to save right away, or choose **File > Revert to Saved** to go back.

## Which files open

Sting opens Markdown and most other text files. In the **Open** window, files that macOS doesn't recognize as text are dimmed, which can include `.env` and `.rst` files.

If it says **"This doesn't look like a text file"**, the file holds something else, such as an image, or uses an encoding that Sting can't recognize.

## Changes made by other programs

If another program changes a file you have open, the new text appears by itself. You can undo it like any other edit.

If you have unsaved edits, yours stay, and a bar at the top of the window says that the file has changed. You can then:

- **Click Reload** to replace your edits with the version on disk. Undo brings your edits back.
- **Undo your edits** until none are left. The new version then appears by itself.
- **Keep working.** When you save, macOS tells you that another application changed the file and asks what to do.

## Encodings and line endings

A file keeps its text encoding and line endings when you save it. Anything unusual appears under the window's title, such as `Windows-1252` or `CRLF`.

- **Mixed line endings** are saved as whichever kind the file used most.
- **"Some characters can't be saved"** means that the file's encoding has no way to store something you typed, such as an emoji. Choose **File > Convert to UTF-8**, then save again.
