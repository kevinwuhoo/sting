// MARK: Rich text

// See RichText.swift. Part of export.js, and as safe for the same reasons, with shorter lists: other apps keep little
// more than plain elements, and need the few styles that matter on the elements themselves. Every style is one of
// those written here, never one from the document, and no class, id or address on the user's Mac gets out.
const codeFont = 'font-family: Consolas, Menlo, monospace', lineColor = '#d0d7de';
const renamed = new Map(Object.entries({
  'b strong': 'b', 'i em cite dfn var': 'i', 'u ins': 'u', 's del strike': 's', 'code kbd samp tt': 'code',
  'address article aside center details div figcaption figure footer header hgroup main nav section summary': 'div',
}).flatMap(([names, to]) => names.split(' ').map(n => [n, to]))
  .concat('a blockquote br caption dd dl dt h1 h2 h3 h4 h5 h6 hr li mark ol p pre sub sup table tbody td tfoot th thead tr ul'.split(' ').map(n => [n, n])));
const richStyles = {
  code: codeFont, pre: `${codeFont}; white-space: pre-wrap; background-color: #f6f8fa; padding: 10px`,
  blockquote: `margin-left: 0; padding-left: 12px; border-left: 3px solid ${lineColor}; color: #59636e`,
  table: 'border-collapse: collapse', th: `border: 1px solid ${lineColor}; padding: 6px 12px`, td: `border: 1px solid ${lineColor}; padding: 6px 12px`,
};

const richContents = e => children(e).map(rich).join('');
function rich(node) {
  if (nodeType(node) === Node.TEXT_NODE) return escape(textContent(node));
  if (nodeType(node) !== Node.ELEMENT_NODE) return '';
  if (performance.now() > end) throw new Error('This takes too long.');
  const name = localName(node), classes = (attribute(node, 'class') ?? '').split(' ');
  if (namespace(node) === 'http://www.w3.org/2000/svg') return name === 'svg' ? richPicture(node, ...asImage(node)) : '';
  // Few apps can show formulas, so they get the source.
  if (namespace(node) === 'http://www.w3.org/1998/Math/MathML') return `<code style="${codeFont}">${escape(attribute(node, 'alttext') ?? textContent(node))}</code>`;
  if (name === 'span' && classes.includes('math')) {
    const mark = classes.includes('display') ? '$$' : '$';
    return `<code style="${codeFont}">${escape(mark + textContent(node) + mark)}</code>`;
  }
  if (left.has(name) || attribute(node, 'popover') !== null || attribute(node, 'hidden') !== null) return '';
  if (name === 'img') return richPicture(node, attribute(node, 'src') ?? '', attribute(node, 'alt') ?? '');
  if (name === 'input') return (attribute(node, 'type') ?? '').toLowerCase() !== 'checkbox' ? '' : attribute(node, 'checked') !== null ? '☑' : '☐';
  if (name === 'a' && classes.includes('footnote-backref')) return ''; // leads nowhere
  // Markdown has no table without a header, so an empty one stands for none.
  if (name === 'thead' && !textContent(node).trim() && !Element.prototype.querySelector.call(node, 'img, input, svg')) return '';
  const to = renamed.get(name);
  if (!to) return richContents(node);

  let start = '<' + to;
  const number = (attribute(node, to === 'ol' ? 'start' : 'colspan') ?? ''), rows = attribute(node, 'rowspan') ?? '';
  if (to === 'ol' && /^\d{1,9}$/.test(number)) start += ` start="${number}"`;
  if (to === 'td' || to === 'th') {
    if (/^\d{1,3}$/.test(number)) start += ` colspan="${number}"`;
    if (/^\d{1,3}$/.test(rows)) start += ` rowspan="${rows}"`;
  }
  if (to === 'a') {
    // Only what leads to the same place from anywhere.
    const address = link(attribute(node, 'href') ?? '');
    if (!/^(https?|mailto):/.test(address ?? '')) return richContents(node);
    start += ` href="${escape(address)}"`;
  }
  const direction = (attribute(node, 'dir') ?? '').toLowerCase(), align = name === 'center' ? name : (attribute(node, 'align') ?? '').toLowerCase();
  if (['ltr', 'rtl', 'auto'].includes(direction)) start += ` dir="${direction}"`;
  let style = to in richStyles ? richStyles[to] : '';
  if (to !== 'table' && ['left', 'center', 'right'].includes(align)) style += `${style && '; '}text-align: ${align}`;
  if (style) start += ` style="${style}"`;
  if (empty.has(to)) return start + '>';
  let inside = richContents(node);
  if (name === 'summary' || classes.includes('alert-title')) inside = `<b>${inside}</b>`;
  return start + (to === 'pre' && inside.startsWith('\n') ? '>\n' : '>') + inside + `</${to}>`;
}

// The app puts the image between its marks, which no HTML holds: "\0", number, "\0", size, "\0", description, "\0".
// Without the image, the description stays. Only one from the web is written here, if the document may load those.
const pictures = new Map();
function richPicture(e, address, alt) {
  const size = ['width', 'height'].filter(n => /^\d{1,5}%?$/.test(attribute(e, n) ?? '')).map(n => ` ${n}="${attribute(e, n)}"`).join('');
  let url;
  try { url = new URL(address, page); } catch { return escape(alt); }
  if (url.protocol === 'https:' && remote) return `<img src="${escape(url.href)}" alt="${escape(alt)}"${size}>`;
  const isLocal = hasFolder && url.protocol === page.protocol && url.host === page.host;
  if (isLocal) url.search = url.hash = '';
  else if (!/^data:image\/[\w.+-]+[;,]/i.test(url.href)) return escape(alt);
  if (!pictures.has(url.href)) pictures.set(url.href, pictures.size);
  return `\0${pictures.get(url.href)}\0${size}\0${escape(alt)}\0`;
}

// SVG as PNG, which every app takes, at twice its size for sharp text. Gives "width height base64" for each, or "".
async function paint(addresses) {
  const made = [];
  for (const address of addresses) {
    try {
      const image = new Image(), canvas = document.createElement('canvas');
      image.src = address;
      await image.decode();
      const { naturalWidth: width, naturalHeight: height } = image, scale = Math.min(2, 4000 / width, 4000 / height);
      canvas.width = Math.max(1, Math.round(width * scale));
      canvas.height = Math.max(1, Math.round(height * scale));
      canvas.getContext('2d').drawImage(image, 0, 0, canvas.width, canvas.height);
      made.push([Math.round(width), Math.round(height), canvas.toDataURL('image/png').split(',')[1]].join(' '));
    } catch { made.push(''); }
  }
  return made;
}
