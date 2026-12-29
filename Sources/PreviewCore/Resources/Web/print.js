const root = Document.prototype.querySelector.call(document, 'main');
for (const d of root.querySelectorAll('details')) { d.removeAttribute('name'); d.open = true; }
// An image that cannot load in ten seconds is left out.
const images = [...root.querySelectorAll('img')];
for (const i of images) i.loading = 'eager';
const loaded = images.filter(i => !i.complete).map(i => new Promise(done => { i.onload = i.onerror = done; }));
await Promise.race([Promise.all(loaded), new Promise(done => setTimeout(done, 10000))]);

// Tables that are too wide lose space and break their longest words first, then shrink.
const rect = e => e.getBoundingClientRect();
const room = e => { const s = getComputedStyle(e.parentNode); return rect(e.parentNode).width - parseFloat(s.paddingLeft) - parseFloat(s.paddingRight); };
const tooWide = tables => tables.map(t => [t, room(t) / rect(t).width]).filter(([, scale]) => scale < 0.999);
const tables = [...root.querySelectorAll('table')];
let wide = tooWide(tables);
for (const [t] of wide) for (const c of t.querySelectorAll('th, td')) {
  c.style.padding = '4px 6px';
  if (/\S{25}/.test(c.textContent)) c.style.overflowWrap = 'anywhere';
}
wide = tooWide(wide.map(([t]) => t));
for (const [t, scale] of wide) {
  t.style.zoom = Math.max(scale, 0.5);
  if (scale < 0.5) t.style.overflowWrap = 'anywhere';
}
for (const [t, scale] of tooWide(wide.map(([t]) => t))) t.style.zoom = t.style.zoom * scale;

for (const f of root.querySelectorAll('.drawn:not(.diagram)')) {
  const scale = room(f) / Math.max(f.scrollWidth, rect(f).width);
  if (scale < 0.999) f.style.fontSize = `${scale * 98}%`; // zoom does nothing to formulas
}

// WebKit keeps a box in one piece, but not a table row, and not a heading with what follows.
const page = innerHeight;
const short = new Set([...root.querySelectorAll('pre, table, figure')].filter(e => rect(e).height < page / 2));
for (const e of short) e.style.breakInside = 'avoid';
const keep = new Map();
// Beyond 10,000 rows, handling each by itself would take WebKit too long.
const long = tables.filter(t => t.rows.length <= 10000 && !short.has(t) && !t.querySelector('[rowspan], [colspan], table') && [...t.rows].every(r => rect(r).height < page))
  .map(t => [t, rect(t).width / room(t), [...([...t.rows].find(r => rect(r).height) ?? t.rows[0]).cells].map(c => rect(c).width), [...t.rows].slice(0, 2).reduce((sum, r) => sum + rect(r).height, 0)]);
for (const [t, width, columns, top] of long) { // 2 px more, or rounding could break a word that just fitted
  t.classList.add('rows');
  t.style.width = `min(100%, ${width * 100}% + ${2 * columns.length}px)`;
  t.style.setProperty('--columns', columns.map(c => `minmax(0, ${c + 2}fr)`).join(' '));
  keep.set(t, top);
}
let next = 0;
const blocks = [...root.children].flatMap(group => [...group.children]).map(b => [b, rect(b).height]);
for (const [b, height] of blocks.reverse()) {
  const e = b.firstElementChild, heading = e && /^H[1-6]$/.test(e.tagName);
  const needed = heading ? height + next : keep.get(e) ?? (e && e.style.breakInside ? height : Math.min(height, 70)); // or a few lines
  if ((heading || keep.has(e)) && needed < page) {
    b.classList.add('keep');
    b.style.setProperty('--keep', needed + 'px');
  }
  next = needed;
}
