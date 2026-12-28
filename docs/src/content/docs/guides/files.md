---
title: Files and saving
description: Autosave, printing, PDF and HTML export, changes from other programs, and text encodings.
---

## Saving

Documents save automatically as you work. Press **⌘S** to save right away, or choose **File > Revert to Saved** to go back.

## Pick up where you left off

When you open a file again, the cursor and both panes are where they were when you closed it or quit Sting. If another program has changed the file since, Sting looks nearby for the lines you were at. If the text that was in view is gone, the file opens at the top.

Sting remembers this for the last 100 files. To always start at the top, turn off **Reopen files where you left off** in **Sting > Settings** (**⌘,**). That also deletes what Sting has remembered.

## Print or export as PDF

Press **⌘P** to print, or choose **File > Export as PDF…** to save a PDF. Links in the PDF can be clicked.

You get the document as the preview shows it, with your latest edits, whichever layout you're in. A few things are different on paper:

- **Colors** are always the light ones, even in Dark Mode.
- **Long lines of code** continue on the next line, and tables that are too wide are made smaller.
- **Collapsible sections** are open.
- **Images from the web** are included only if you turned on **View > Load Remote Images**.

To change the paper size or orientation for both, choose **File > Page Setup…**. Sting forgets the choice when you close the document.

## Export as HTML

Choose **File > Export as HTML…** to save the document as a web page. It's a single file that looks like the preview, in light or dark to suit the reader's system, and it opens in any browser, even offline. It includes your latest edits, whichever layout you're in. Your document doesn't change.

The page's title is the `title:` in the [frontmatter](/guides/writing-markdown/#frontmatter), or else the first heading, or else the file's name.

- **Diagrams and formulas** are part of the file. Diagrams have a light and a dark version.
- **Images on your Mac** are copied into the file, so check that you want to share them. An image that is missing, larger than 20 MB, or would take all images together above 100 MB is replaced by its description. HEIC and TIFF images appear in Safari but not in most other browsers.
- **Images from the web** are never downloaded or copied. If **View > Load Remote Images** is on, the page links to them, and the reader's browser loads them from their website when online, which lets that website know. If it's off, only their descriptions appear.
- **Links to other files** stay as you wrote them, so they work only if those files are in the same place relative to the page.
- **Scripts, forms, videos and embedded pages** are left out, so a document you got from someone else is safe to export and open.
- **SVG drawings** written into the document become images, so links and text in them can't be clicked or selected.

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
