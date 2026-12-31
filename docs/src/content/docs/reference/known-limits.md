---
title: Known limits
description: Where Sting slows down or behaves unexpectedly.
---

- **Very long lines:** typing slows down in a single line of several hundred KB, such as an image stored in the document as text.
- **Very large tables:** a 1 MB table can take half a second or more to refresh in the preview. Typing stays fast.
- **Quotes inside lists:** typing help, including the `/` menu, doesn't always recognize them.
- **Printed tables:** when a table continues on the next page, its header row isn't repeated there.
- **Moving lines:** HTML blocks are not kept together, so a line can end up inside one. A code block that starts on the same line as its list marker may not move along with its item.
- **Double-clicking in the preview:** text that is written differently in the source, such as the title of a callout, takes you to about the right line, not to the word.
- **Link suggestions:** in a folder with more than 5,000 items some may be missing, and headings are not listed for files over 5 MB.
- **Very large folders:** Quick Open and Find in Folder stop at 50,000 files or after looking at 500,000 items, and say so. The list shows the first 10,000 items of a single folder.
- **Find in Folder:** it stops after 2,000 lines, lists at most 100 lines of one file, and skips files over 5 MB and files that are only in iCloud.
- **Hidden files in a folder:** the list leaves out hidden files, `node_modules`, `build` and `dist`. It doesn't read `.gitignore`. To open such a file, choose it in Finder.
- **Wrapped list items:** an item that starts right after another list marker, such as `- - a`, lines up with the second marker.
- **Pasting formatted text:** it works from apps that also copy a web page, as browsers and most office apps do. Others give plain text. Images in the text are kept only if they have a web address. An image copied on its own [is saved as a file](/guides/images-and-links/#paste-or-drop-an-image).
- **Copy as Rich Text:** formulas are copied as their source, and code has no colors. In a very long document (several MB), apps that take only RTF get the Markdown instead.
- **Vim keys:** some commands of Vim are missing, and those that change a very large document can stop without changing it. See [Vim keys](/guides/vim-keys/#what-doesnt-work).
- **Dropping images:** only files from Finder can be dropped on the source, not images from a browser or another app.
- **Your own CSS:** it can't load fonts, images or other style sheets, and nesting deeper than 50 levels is ignored. If the file is missing when Sting starts, choose it again or restart Sting once it is back.
- **Source font:** in a font whose letters differ in width, the columns of a table don't line up in the source.
- **Coming back after a while:** to save memory, Sting lets go of the preview of a tab you haven't looked at, or a window you have left in the Dock, for 10 minutes. When you return, the preview loads again at the same place. Text you had selected in the preview isn't selected any more, sections you had opened or closed there are back to how the document has them, and an enlarged diagram is closed. The source, with its selection and undo, isn't affected.
