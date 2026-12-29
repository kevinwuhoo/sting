# User guide

The user guide for Sting, built with [Starlight](https://starlight.astro.build). Needs Node 22.23.4 or later.

```bash
npm install
npm run dev       # live site at http://localhost:4321
npm run build     # static site in dist/
npm run preview   # serves dist/, including search, which needs a build
```

The site, https://sting.kevinformatics.com, is hosted on GitHub Pages. Each release publishes it (`.github/workflows/guide.yml`). To publish it in between, run `gh workflow run guide.yml`, or use **Run workflow** on GitHub's Actions page. That also publishes changes to the guide for features that are not released yet.

Astro puts a hash of the content in the names of styles, scripts and pictures, so a changed file is never taken from a browser's cache. Pages themselves have fixed addresses, and GitHub lets browsers keep them for about 10 minutes.

Pages live in `src/content/docs/`. Use `.md` by default, so pages preview in Sting itself (links between pages work only on the site), and `.mdx` only when a page needs components. New pages also need an entry in the sidebar in `astro.config.mjs`.

The short clips and pictures of the app are in `src/assets/clips/`, each in light and dark, and `src/components/Clip.astro` shows them. `scripts/guide-clips.sh` films the real app, following the steps in `Tests/AppTests/GuideClips.swift`. After changing something that a clip shows, make that one again, for example with `scripts/guide-clips.sh settings`. It needs `ffmpeg` and permission to record the screen, and opens windows while it films.

The scene on the home page is `src/assets/scene/`: `dusk` for light mode and `night` for dark mode. The pictures are made from the drawings in `art/`. After changing a drawing, run `node art/render.mjs`, which needs Google Chrome and `npm install --no-save playwright-core`. The sword is the one in the app's icon; after changing that, run `python3 art/sword.py` first.
