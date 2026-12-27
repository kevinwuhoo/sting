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

Images from the web are blocked until you choose **View > Load Remote Images**. The setting applies only to the document you're in, also when you print it, and it's off again the next time you open it. Images must use `https`. It also decides whether an [exported page](/guides/files/#export-as-html) shows them.

## Links

Clicking a link in the preview does one of these:

| Link to | What happens |
|---|---|
| A heading in the same document | The preview jumps to it |
| A website or email address | Opens in your browser or mail app |
| A `.md`, `.markdown`, `.mdown`, `.mkd` or `.txt` file | Opens in Sting, at the top |
| Any other file, including `.mdx` | Is shown in Finder, not opened |

Links to other files work once you've saved the document.

Point at a link to see where it goes, at the bottom left of the preview. A long address is shortened, but the end of the website's name, which says whose it is, always stays. If a website's name contains letters from other alphabets, you see its technical form, which starts with `xn--`, so that a lookalike is easier to spot.

### Link to a heading

Use the heading's text in lowercase, with hyphens for spaces and without punctuation: `[What's new?](#whats-new)`.

If several headings have the same text, add `-1` for the second one, `-2` for the third, and so on.
