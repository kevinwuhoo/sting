---
title: Getting started
description: Build Sting and open your first document.
---

Sting shows your Markdown source on the left and a live preview on the right.

## Requirements

- macOS 26 or later. It has only been tested on macOS 27 so far.
- Xcode 27, to build the app.

## Build the app

Download or clone the repository, open Terminal in its folder, and run:

```bash
scripts/build-app.sh
```

This creates `build/Sting.app`, signed for use on your own Mac. Drag it to your Applications folder if you want to keep it there.

## Open a document

- Press **⌘N** for a new document, or **⌘O** to open one.
- Recent documents are under **File > Open Recent**.

More documents open as tabs in the same window. Sting opens most text files, not just Markdown, and saves new documents as `.md`.

Start typing on the left, and the preview follows as you write.

## Try it out

1. On an empty line, type `/` and choose **Heading 1**.
2. Write a title, then press **Return** twice.
3. Type `- ` and a few words, then press **Return**. Sting starts the next list item for you.
4. Select a word with the mouse, and use the bar that appears to make it bold.

## Next steps

- [Change the layout and find text](/guides/editing/)
- [Format text faster](/guides/formatting/)
- [See which Markdown is supported](/guides/writing-markdown/)
