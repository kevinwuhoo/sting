---
title: Getting started
description: Build Markdown Editor and open your first document.
---

Markdown Editor shows your Markdown source on the left and a live preview on the right.

## Requirements

- macOS 26 or later. It has only been tested on macOS 27 so far.
- Xcode 27, to build the app.

## Build the app

From the root of the repository, run:

```bash
scripts/build-app.sh
```

This creates `build/Markdown Editor.app`, signed for use on your own Mac. Drag it to your Applications folder if you want to keep it there.

## Open a document

- Press **⌘N** for a new document, or **⌘O** to open one.
- Recent documents are under **File > Open Recent**.

Start typing on the left, and the preview follows as you write.

## Next steps

- [Change the layout and find text](/guides/editing/)
- [See which Markdown is supported](/guides/writing-markdown/)
