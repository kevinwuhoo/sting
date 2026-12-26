# User guide

The user guide for Markdown Editor, built with [Starlight](https://starlight.astro.build). Needs Node 22.23.4 or later.

```bash
npm install
npm run dev       # live site at http://localhost:4321
npm run build     # static site in dist/
npm run preview   # serves dist/, including search, which needs a build
```

Pages live in `src/content/docs/`. Use `.md` by default, so pages preview properly in Markdown Editor itself, and `.mdx` only when a page needs components. New pages also need an entry in the sidebar in `astro.config.mjs`.
