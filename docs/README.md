# User guide

The user guide for Sting, built with [Starlight](https://starlight.astro.build). Needs Node 22.23.4 or later.

```bash
npm install
npm run dev       # live site at http://localhost:4321
npm run build     # static site in dist/
npm run preview   # serves dist/, including search, which needs a build
npm run deploy    # builds, then publishes to https://sting.kevinformatics.com
```

The site is hosted on Cloudflare as static files, set up in `wrangler.jsonc`. Deploying needs `npx wrangler login` once.

Pages live in `src/content/docs/`. Use `.md` by default, so pages preview in Sting itself (links between pages work only on the site), and `.mdx` only when a page needs components. New pages also need an entry in the sidebar in `astro.config.mjs`.

The scene on the home page is `src/assets/scene/`: `dusk` for light mode and `night` for dark mode. The pictures are made from the drawings in `art/`. After changing a drawing, run `node art/render.mjs`, which needs Google Chrome and `npm install --no-save playwright-core`.
