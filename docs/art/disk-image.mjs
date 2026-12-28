// Draws the picture in the disk image's window from dusk.svg. scripts/dmg-template.py explains how to use it.
// The positions match scripts/dmg-template.py: icons at (180, 180) and (480, 180) in a window of 660 x 420.
import { readFileSync } from 'node:fs';
import sharp from 'sharp';

const width = 660;
const height = 420;
const scale = 1.05; // units of the drawing per point
const left = 176 - 480 * scale; // the sun rises behind the Applications folder
const top = 4;

let scene = readFileSync(`${import.meta.dirname}/dusk.svg`, 'utf8');
// Without the sword and its ink, because the app's icon already shows them.
const from = scene.indexOf('<path fill="url(#shadow)"');
const to = scene.indexOf('<path fill="url(#near)"');
if (from < 0 || to < from) throw new Error('dusk.svg has changed: the sword was not found.');
scene = scene.slice(0, from) + scene.slice(to);
scene = scene.replace(/<path fill="#59c4ee"[^>]*>/, ''); // the ink's light on the ground
scene = scene.replace(/viewBox="[^"]*" width="\d+" height="\d+"/, `viewBox="${left} ${top} ${width * scale} ${height * scale}" width="${width}" height="${height}"`);

// Pale clouds behind the names, which Finder writes in black over a picture, in Dark Mode too. Their undersides are darker, to stand out against the sun.
const cloud = (x) => `<g transform="translate(${x} 266)">
	<path d="M-158 12C-128 11 -112 7 -96 1C-84 -4 -74 -3 -64 -8C-50 -15 -34 -13 -22 -14.500C-4 -18 16 -13 30 -14C48 -15 58 -9 72 -7C88 -5 100 1 114 5C128 9 142 10 160 11C124 14 92 13 60 14.500C24 15.500 -10 13 -46 14.500C-84 15.500 -120 13 -158 12Z" fill="#d9788a"/>
	<path d="M-140 9C-122 8 -110 5 -96 1C-84 -4 -74 -3 -64 -8C-50 -15 -34 -13 -22 -14.500C-4 -18 16 -13 30 -14C48 -15 58 -9 72 -7C88 -5 100 1 114 5C124 7.500 134 8.500 142 9.500C112 10.500 88 8.500 60 10.500C24 11.500 -10 9 -46 10.500C-84 11.500 -110 9.500 -140 9Z" fill="#ffe3cf"/>
	<path d="M-96 1C-84 -4 -74 -3 -64 -8C-50 -15 -34 -13 -22 -14.500C-4 -18 16 -13 30 -14C48 -15 58 -9 72 -7C84 -5.500 94 -2 104 2C92 -1 82 -4 70 -5C56 -7 46 -12.500 30 -11.800C14 -11 -4 -15.500 -22 -12.200C-36 -10.500 -48 -12 -62 -6C-74 -1 -84 -2 -96 1Z" fill="#fff8ee"/>
</g>`;
// A stroke of the sword's ink leads from the app to the folder.
const overlay = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${width} ${height}" width="${width}" height="${height}">
	<defs>
		<linearGradient id="ink" gradientUnits="userSpaceOnUse" x1="272" y1="0" x2="388" y2="0"><stop offset="0" stop-color="#2a5fe8"/><stop offset="1" stop-color="#19b4ff"/></linearGradient>
	</defs>
	${cloud(180)}${cloud(480)}
	<path d="M272 188C292 171 311 170 331 176C348 181 360 181 374 175.500C370 170 366.500 166 362.500 162.500C361 158.500 365 156.500 368 158.500C377 163.500 384 169 389.500 175.500C391 177.500 390.500 179.500 389 181C383 188 377.500 194 371 199.500C367.500 201.500 364 198.500 366 195C369 191 371.500 187.500 373.500 184C359 189.500 345 189.500 328 184C310 178.500 293 178 272 188Z" fill="url(#ink)"/>
	<path d="M292 177.500C306 172.500 318 175 331 179C346 183.500 360 183 374 178.500" fill="none" stroke="#c9f7ff" stroke-width="1.500" stroke-linecap="round" opacity="0.9"/>
</svg>`;

// Twice the size, for Retina screens. The density tells Finder so.
const draw = (svg) => sharp(Buffer.from(svg), { density: 144, unlimited: true }).png().toBuffer();
const out = `${import.meta.dirname}/../../build/disk-image-background.png`;
const info = await sharp(await draw(scene))
	.composite([{ input: await draw(overlay) }])
	.removeAlpha()
	.withMetadata({ density: 144 })
	.png({ palette: false, compressionLevel: 9 })
	.toFile(out);
console.log(`${info.width} x ${info.height}, ${Math.round(info.size / 1024)} KB`);
