---
title: Why Sting
description: Why Sting exists, and how its speed compares with other editors.
---

Now that AI writes much of the code, a developer's day is spent less on code and more on Markdown: plans, notes, reviews and documentation. Sting exists to make reading and editing Markdown feel instant.

**The goal is to be the fastest Markdown editor on the Mac.** That's why Sting is a native app, why it starts with the text and adds the preview a moment later, and why new features aren't allowed to slow down typing.

## How fast it is

The preview is where the difference shows. This is the time from pressing a key to seeing the change in the live preview:

| Editor | 20 KB file | 1 MB file |
|---|---|---|
| **Sting** | **about 20 ms** | **about 18 ms** |
| Obsidian | 33 ms | 68 ms |
| MiaoYan | 191 ms | 763 ms |
| Zed | 245 ms | 563 ms |
| VS Code | 324 ms | 428 ms |

Opening a 20 KB file:

| Editor | Text appears | Preview appears |
|---|---|---|
| **Sting** | **0.25 s** | 0.5–0.6 s |
| Zed | 0.45 s | 0.45 s |
| Obsidian | 0.56 s | 0.56 s |
| TextEdit | 0.56 s | No preview |
| MiaoYan | 0.92 s | 0.97 s |
| VS Code | 1.1 s | 3.4 s |

Sting isn't ahead everywhere. Zed and Obsidian show the preview about as soon when a file opens, some editors put typed text in the source just as quickly, and TextEdit uses less memory.

## How this was measured

These are medians of six runs per editor, measured in real windows on 24 December 2026, on an Apple M5 Pro with macOS 27.2.1. The app has gained features since then. Opening a file for the first time after a restart, scrolling, and files larger than 1 MB weren't compared.

You can repeat the comparison with `scripts/compare/compare.py`. The project's README explains how it works.
