# Notes for agents

Sting is a native macOS Markdown editor. [README.md](README.md) explains how it is built and why.

## Keep the user guide up to date

The user guide is a Starlight site in `docs/`; its pages are in `docs/src/content/docs/`. When you add, change or remove something that users can see or do, update the guide in the same change if it needs it. Internal changes need no update.

- **What usually matters:** menus, shortcuts, settings, typing behaviour, supported Markdown, file handling and known limits.
- **Shortcuts** go in `reference/keyboard-shortcuts.md` as well as the page about the feature.
- **New pages** also need an entry in the sidebar in `docs/astro.config.mjs`.
- **Check it** with `npm install` (first time) and `npm run build` in `docs/`.

Write for people who use the app, not for developers, and check each statement against the code.
