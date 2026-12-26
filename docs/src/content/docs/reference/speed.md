---
title: Speed comparison
description: How fast Sting opens files and updates the preview, compared with other editors.
---

## Typing

The preview is where the difference shows. This is the time from pressing a key to seeing the change in the live preview:

| Editor | 20 KB file | 1 MB file |
|---|---|---|
| **Sting** | **about 20 ms** | **about 18 ms** |
| Obsidian | 33 ms | 68 ms |
| MiaoYan | 191 ms | 763 ms |
| Zed | 245 ms | 563 ms |
| VS Code | 324 ms | 428 ms |

## Opening a file

Opening a 20 KB file:

| Editor | Text appears | Preview appears |
|---|---|---|
| **Sting** | **0.25 s** | 0.5–0.6 s |
| Zed | 0.45 s | 0.45 s |
| Obsidian | 0.56 s | 0.56 s |
| TextEdit | 0.56 s | No preview |
| MiaoYan | 0.92 s | 0.97 s |
| VS Code | 1.1 s | 3.4 s |

## Where Sting isn't ahead

With a 20 KB file, Zed and Obsidian show the preview about as soon as Sting does, and TextEdit and MiaoYan put typed text in the source just as quickly. TextEdit also uses less memory.

## How this was measured

These are medians of six runs per editor, measured in real windows on 24 December 2026, on an Apple M5 Pro with macOS 27.2.1. The app has gained features since then.

- **Zed** was measured in a separate session, so compare it with Sting rather than with the other editors.
- **Clearly and MarkEdit** were measured too, but neither showed the source and a live preview side by side, so they aren't in the tables. Both were slower than Sting to open the 20 KB file.
- **Not compared:** opening a file for the first time after a restart, scrolling, and files larger than 1 MB.

You can repeat the comparison with `scripts/compare/compare.py`. It takes over the keyboard while it runs, so leave the Mac alone until it finishes. The project's README explains how it works.
