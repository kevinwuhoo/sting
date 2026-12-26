---
title: Images and links
description: How the preview handles images and links.
---

The preview treats every document as untrusted, so a file you downloaded can't run scripts or contact a website just because you opened it.

## Local images

Images on your Mac appear in the preview. Paths are relative to the document's folder:

```md
![A sketch of the layout](images/sketch.png)
```

Save a new document first. Until then it has no folder, so local images can't be found.

## Remote images

Images from the web are blocked until you choose **View > Load Remote Images**. The setting applies to that window only. Images must use `https`.

## Links

Clicking a link in the preview does one of these:

| Link to | What happens |
|---|---|
| A heading in the same document | The preview jumps to it |
| A website or email address | Opens in your browser or mail app |
| A `.md`, `.markdown`, `.mdown`, `.mkd` or `.txt` file | Opens in Markdown Editor |
| Any other file | Is shown in Finder, not opened |

To link to a heading, use its text in lowercase with hyphens for spaces: `[Limits](#known-limits)`.
