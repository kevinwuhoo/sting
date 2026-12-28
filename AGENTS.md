# Notes for agents

Sting - A Markdown Editor is a native macOS app. [README.md](README.md) explains how it is built and why. The app itself is just called "Sting".

## Speed comes first

The goal is to be the fastest Markdown editor on the Mac. After a change that could affect launch, typing, rendering or scrolling, run `scripts/bench.sh`, which fails if anything is over budget. Do not raise a budget to make it pass without asking Kevin.

## Keep the user guide up to date

The user guide is a Starlight site in `docs/`; its pages are in `docs/src/content/docs/`. When you add, change or remove something that users can see or do, update the guide in the same change if it needs it. Internal changes need no update.

- **What usually matters:** menus, shortcuts, settings, typing behaviour, supported Markdown, file handling and known limits.
- **Shortcuts** go in `reference/keyboard-shortcuts.md` as well as the page about the feature.
- **Clips and pictures** of the app are filmed by `scripts/guide-clips.sh`. Make the ones that show your change again; a new setting changes `settings`.
- **New pages** also need an entry in the sidebar in `docs/astro.config.mjs`.
- **Check it** with `npm install` (first time) and `npm run build` in `docs/`.

Write for people who use the app, not for developers, and check each statement against the code.

## Private notes

If there is an `AGENTS.local.md` next to this file, read it too. In a Git worktree, look in the main checkout. It holds one person's own notes, so Git ignores it; carry on without it if it is not there.
