---
title: Notion pages
description: Open, edit and create Notion pages in Sting, and what happens to them when you save.
---

You can edit the pages of your Notion workspace in Sting, and create new ones. Everything is in **File > Notion**.

## Connect to Notion

The first time you choose one of the commands, Sting asks for a personal access token:

1. Click **Get a Token…**. Notion's website opens.
2. Make a new token there and copy it. Notion shows it only once.
3. Paste it into Sting and click **Connect**.

With the token, Sting can open and change every page that you can. It's kept in your Mac's keychain and sent only to Notion. Notion's tokens expire, after a year at most. When yours does, choose **File > Notion > Disconnect**, then connect again with a new one.

Some workspaces don't let every member make tokens. If you can't, ask an owner of the workspace.

## Open or create a page

- **Open Page…** lists the pages edited last. Type to search the titles, or paste a link to a page.
- **New Page…** asks for a title and makes an empty page among your private pages. You can move it in Notion.
- **Send a Copy to Notion…** makes a page from the document in front, and opens it. The document itself stays as it is.
- **Show in Browser** opens the page in front on Notion's website.

## Save to Notion

Press **⌘S** to send your edits. The window's subtitle says **Edited, ⌘S to send** while there are some that Notion doesn't have.

:::caution
Closing the window doesn't send your edits. They're saved on your Mac, and are there when you open the page again.
:::

Sting sends only the lines you changed, so the rest of the page keeps its comments, colors and other formatting.

Notion writes some Markdown differently, and leaves out what it doesn't have, such as footnotes. After sending, Sting shows the page as Notion stored it. **⌘Z** brings back what you had written.

## When a page changes in Notion

Sting looks for changes when you open a page, and again when you send your edits. It doesn't show them while you're editing.

If the page has changed in Notion since, Sting asks before sending:

- **Use Version from Notion** shows that version instead. **⌘Z** brings yours back.
- **Send Mine** makes the page like yours, which undoes the changes made in Notion.

## What's different from a file

- **Notion's own blocks**, such as callouts, toggles and columns, appear as tags like `<callout>`. Keep the tags as they are, and edit the text between them.
- **Lines that start with `<unknown`** stand for something that Markdown can't hold. Sting doesn't send an edit that removes one.
- **Subpages** can't be deleted from Sting. Notion refuses the edit.
- **Images** can't be pasted or dropped into a page. Add them in Notion.
- **The title** isn't part of the text. Change it in Notion.
- **Very large pages** don't open, because Notion sends only part of them.

## Disconnect

Choose **File > Notion > Disconnect** to delete the token from your keychain. To make it useless everywhere, delete it on Notion's website too.

Pages you've opened stay on your Mac, in the folder `Library/Application Support/Sting/Online Documents` in your home folder. Delete that folder to remove them, along with any edits you haven't sent.
