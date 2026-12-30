---
title: Folders
description: Open a folder to see its files in the sidebar, open one by a few letters of its name, and search them all.
---

Notes and documentation often fill a whole folder. Open the folder instead of a single file, and its files are listed beside the text.

## Open a folder

Choose **File > Open…** (**⌘O**), select the folder and click **Open**. You can also drop a folder on Sting's icon in the Dock. Folders you've opened are in **File > Open Recent**.

The window starts with the folder's `README` or `index` file. If there is neither, it starts with an empty document, which the first file you choose replaces.

A folder has a window of its own, with its name under the title. When you quit and Sting reopens your windows, the folder comes back too, if macOS is set to reopen windows.

## The sidebar

The buttons at the top of the sidebar switch between three lists:

| List | Shortcut |
|---|---|
| **Files** in the folder | ⇧⌘E |
| **Table of Contents** of the document | ⌃⌘S |
| **Find in Folder** | ⇧⌘F |

The button in the toolbar hides the sidebar and brings it back.

The list of files shows Markdown and `.txt` files, and all folders. It follows changes that other programs make. Some things are left out:

- **Hidden files and folders**, such as those whose name starts with a dot
- **Folders that programs fill**: `node_modules`, `build` and `dist`
- **Links to other folders**, and links to files outside the folder

## Choose a file

Click a file to show it in the window. The one you're in is in bold. Hold **⌘** while you click to open the file in a new tab.

Sting saves the file you were in before it shows the next one, but you can't undo your earlier edits when you come back to it. If it can't be saved, it stays where it is and the other file opens in a new tab. That happens with a new document that has no file yet, for example, or if another program has changed the file too.

A file that is already open in another tab or window comes to the front there. A link to another file in the folder opens in a new tab.

With the keyboard, press **⇧⌘E** to go to the list. The arrow keys move through it and open and close folders, **Return** shows the selected file, **⌘Return** opens it in a new tab, and **Escape** goes back to the text.

## Create, rename and remove files

Control-click a file or folder in the list, or the empty space below:

- **New File** and **New Folder** create one there and let you type its name.
- **Rename…** changes the name. If you leave out the ending, such as `.md`, a file keeps the one it had. An open document stays open under its new name.
- **Move to Trash** saves and closes the file if it's open, then moves it to the Trash. With the keyboard, press **⌘Delete** in the list. To get a file back, use **Put Back** in the Trash. The folders you have open in the list stay open.
- **Reveal in Finder** shows where it is on your Mac.

To move a file to another folder, use Finder or **File > Move To…**.

## Quick Open

Press **⌘K** or **⇧⌘O**, or choose **File > Quick Open…**, and type a few letters of a file's name. They don't have to be next to each other: `gdset` finds `guides/settings.mdx`. Names that match come before folders that do. Press **Return** to show the file or **⌘Return** to open it in a new tab.

**⌘K** opens Quick Open when no text is selected. With text selected in the source, it [makes a link](/guides/formatting/#links), as in every window. To add an empty link, or to link the word the cursor is in without selecting it, choose **Format > Link**.

In a window without a folder, Quick Open lists your recent documents and **⌘K** is only for links.

## Find in Folder

Press **⇧⌘F**, or choose **Edit > Find in Folder…**, and type what you're looking for. Sting searches the text of every file in the list, including those in subfolders you haven't opened, and shows each line that matches under the name of its file. Click a line to go there. The results stay while you look at one after the other.

- **Aa** matches capital letters exactly.
- **Return** in the search field searches again, after files have changed.
- **⌘G** goes on to the next match within the file.

Edits you haven't saved yet are searched too. Very large folders have [limits](/reference/known-limits/).
