---
title: Images and links
description: How the preview handles images and links.
---

The preview treats every document as untrusted, so a file you downloaded can't run scripts or contact a website just because you opened it.

## Local images

Images on your Mac appear in the preview. Paths are relative to the document's folder, and `../` goes up a folder. Write a space in a path as `%20`:

```md
![A sketch of the layout](images/sketch.png)
```

Save a new document first. Until then it has no folder, so local images can't be found.

## Remote images

Images from the web are blocked at first. When a document has some, a notice above the preview says so. Click **Load Images** there, or choose **View > Load Remote Images** at any time. If you close the notice, it doesn't come back while the document is open.

The setting applies only to the document you're in, also when you print it, and it's off again the next time you open it. Images must use `https`. It also decides whether an [exported page](/guides/files/#export-as-html) shows them.

## Links

Sting suggests [headings and files](#pick-a-heading-or-file) while you type the address of a link.

Clicking a link in the preview does one of these:

| Link to | What happens |
|---|---|
| A heading in the same document | The preview jumps to it |
| A website or email address | Opens in your browser or mail app |
| A `.md`, `.markdown`, `.mdown`, `.mkd`, `.mdx` or `.txt` file | Opens in Sting, at the heading if the link names one, or else [where you left off](/guides/files/#pick-up-where-you-left-off) |
| Any other file | Is shown in Finder, not opened |

Links to other files work once you've saved the document.

Point at a link in the preview to see where it goes. A very long address is shortened, but the end of the website's name, which says whose it is, always stays. If a website's name contains letters from other alphabets, you see its technical form, which starts with `xn--`, so that a lookalike is easier to spot.

### Pick a heading or file

Type a link up to its address, and a list appears:

| Type | To choose from |
|---|---|
| `[text](#` | The headings in this document |
| `[text](` | The Markdown and text files next to this document, and folders |
| `![description](` | The images next to this document, and folders |
| `[text](notes.md#` | The headings in `notes.md` |

Keep typing to narrow the list: every word of a name counts, so `#new` finds "What's new?". Choose with **↑** and **↓**, then press **Return** or **Tab**, or click. Sting writes the address so that it also works on GitHub, for example with `%20` for a space, and moves the cursor past the link. Choosing a folder shows what's in it. To go up a folder, type `../`.

**Escape** closes the list. It also goes away when you type a web address. Files are listed once you've saved the document, and hidden files are left out.

You can turn this off in **Sting > Settings**.

### Link to a heading by hand

Use the heading's text in lowercase, with hyphens for spaces and without punctuation: `[What's new?](#whats-new)`. For a heading in another file, put it after the file's name: `[Setup](guide.md#setup)`. Both panes go to it, also if that file is already open.

If several headings have the same text, add `-1` for the second one, `-2` for the third, and so on.

If a file doesn't have the heading, it opens at the top, or stays where it is if it was already open. Links can't point to headings inside quotes and lists or, from another file, to headings written as HTML.
