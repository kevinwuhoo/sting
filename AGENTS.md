# Notes for agents

Sting - A Markdown Editor is a native macOS app. [README.md](README.md) explains how it is built and why. The app itself is just called "Sting".

## Speed comes first

The goal is to be the fastest Markdown editor on the Mac. After a change that could affect launch, typing, rendering or scrolling, run `scripts/bench.sh`, which fails if anything is over budget. Do not raise a budget to make it pass without asking Kevin.

## Code from others

Sting opens untrusted documents, so check code for security problems before you copy it in or add a dependency.

- **Pin it:** note the exact version or commit, where it comes from and its SHA-256, as `VERSIONS.txt` does in `Sources/AppCore/Resources/Vim`. A test should compare the hash.
- **Check who made it:** the licence, the maintainers, and known advisories.
- **Read what it can reach** before you run it: network, files, processes, and code that it makes at run time.
- **Give it no more than it needs.** Prefer a way to run it that has no access to anything else. The Vim engine runs in a JavaScript context that gets only the functions in `VimHost.swift`, and `VimBoundaryTests` holds it to that list.

## Keep the user guide up to date

The user guide is a Starlight site in `docs/`; its pages are in `docs/src/content/docs/`. When you add, change or remove something that users can see or do, update the guide in the same change if it needs it. Internal changes need no update.

- **What usually matters:** menus, shortcuts, settings, typing behaviour, supported Markdown, file handling and known limits.
- **Shortcuts** go in `reference/keyboard-shortcuts.md` as well as the page about the feature.
- **Clips and pictures** of the app are filmed by `scripts/guide-clips.sh`. Make the ones that show your change again; a new setting changes `settings`.
- **New pages** also need an entry in the sidebar in `docs/astro.config.mjs`.
- **Check it** with `npm install` (first time) and `npm run build` in `docs/`.

Write for people who use the app, not for developers, and check each statement against the code.

## A build for Kevin to try

Tests only imitate hands. Before Kevin merges changes that users can see or do, offer him a test build and a document that walks him through them. Make one whenever he asks.

- **Combine the branches** in a worktree of their own, on a branch that is never pushed: `origin/main`, then each open branch. Fix the conflicts there and leave the pull requests as they are. Note what only the combination needed, because the branch that is merged second needs it too.
- **Check the combination** with `scripts/test.sh` and `scripts/bench.sh`. Then try what two of the changes do together, such as a lock in a folder window: no branch has a test for that.
- **Build it** with `scripts/build-app.sh`. The app is `build/Sting.app` in that worktree, which Git ignores. It replaces no other copy and has no updates, but it shares its settings with every copy of Sting on the Mac.
- **Write the document** in a folder of its own under `build/`, with every file its steps need beside it: a long document, pictures to drag, a folder to open, a file for a terminal command to change. Keep a copy of the folder, so that it can be put back.
- **Open it** in the background: `open -g -a "$PWD/build/Sting.app" "$PWD/build/try/Try the changes.md"`. Look for a running copy first, with `pgrep -lf 'Sting.app/Contents'`, because `open` would hand the document to that one. Ask before you quit it, or add `-n` to start the test build beside it and say that two are running.

The document has a section for each change:

- **What it adds,** in a sentence, with a link to its pull request.
- **Numbered steps that happen in the document itself** where they can: the words to select, the line to type on, the box to click. Say what should happen after each.
- **What you could not check.** Real drags, real paper, other apps and VoiceOver are what he is there for.

It starts with a table of what is in the build, and ends with what to put back. Whatever reaches beyond the app is his to click, such as the default app for Markdown files or the Trash: say what it changes and how to go back.

When he reports back, fix each thing in its own branch, build again, and ask before you restart the copy he has open.

## Private notes

If there is an `AGENTS.local.md` next to this file, read it too. In a Git worktree, look in the main checkout. It holds one person's own notes, so Git ignores it; carry on without it if it is not there.
