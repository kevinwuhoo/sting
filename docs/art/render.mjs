// Turns the drawings in this folder into the pictures in src/assets/scene.
// Pictures draw several times faster in the browser than the drawings themselves.
import { chromium } from 'playwright-core';
import { readFileSync } from 'node:fs';
import sharp from 'sharp';

const here = import.meta.dirname;
const browser = await chromium.launch({ channel: 'chrome' });
await Promise.all(
	['dusk', 'night'].map(async (name) => {
		const page = await browser.newPage({ viewport: { width: 2000, height: 900 }, deviceScaleFactor: 2 });
		const svg = readFileSync(`${here}/${name}.svg`).toString('base64');
		await page.setContent(`<body style="margin:0"><img style="display:block;width:2000px" src="data:image/svg+xml;base64,${svg}">`);
		await page.evaluate(() => document.images[0].decode());
		const png = await page.screenshot();
		const out = `${here}/../src/assets/scene/${name}`;
		await sharp(png).avif({ quality: 60, effort: 5, chromaSubsampling: '4:4:4' }).toFile(`${out}.avif`);
		await sharp(png).resize(3200).webp({ quality: 78, smartSubsample: true }).toFile(`${out}.webp`);
	}),
);
await browser.close();
