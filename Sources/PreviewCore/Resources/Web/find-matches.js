allBlocks => {
  let key = '', counts = [], total = 0, isDone = false, run = 0;
  const field = name => { const get = Object.getOwnPropertyDescriptor(Node.prototype, name).get; return n => get.call(n); };
  const first = field('firstChild'), next = field('nextSibling'), parent = field('parentNode'); // a form's fields can shadow them
  const has = (e, name) => Element.prototype.hasAttribute.call(e, name);
  const inline = new Set('a abbr acronym b bdi bdo big cite code data del dfn em font i ins kbd label mark q rp rt ruby s samp small span strike strong sub sup time tt u var wbr'.split(' '));
  const unseen = new Set('style script title template noscript textarea select option datalist iframe object audio video canvas svg head'.split(' '));
  const letters = { ß: 'ss', æ: 'ae', œ: 'oe', ø: 'o', ł: 'l', đ: 'd', ħ: 'h', ς: 'σ', ı: 'i' };

  function fold(text, ignoresCase) {
    text = text.replace(/[\u00a0\u202f]/g, ' ').replace(/[\u2018\u2019\u201a\u201b\u05f3]/g, "'").replace(/[\u201c-\u201f\u05f4]/g, '"').replace(/[\u00ad\u200b-\u200d\u2060\ufeff]/g, '');
    if (!ignoresCase || /^[\0-\x7f]*$/.test(text)) return ignoresCase ? text.toLowerCase() : text.normalize();
    return text.toLowerCase().normalize('NFKD').replace(/[\u0300-\u036f\u0591-\u05c7\u064b-\u065f\u0670]/g, '').normalize().replace(/[ßæœøłđħςı]/g, c => letters[c]);
  }

  // The text of a block, the places in it where one letter became two, and how much comes before a point in it.
  function read(block, ignoresCase, node, offset) {
    let text = '', at = -1, takesSpace = false;
    const insides = new Set();
    const add = (data, isPre) => {
      if (!isPre) {
        data = data.replace(/[ \t\n\r\f]+/g, ' ');
        if (data[0] === ' ' && !takesSpace) data = data.slice(1);
      }
      if (!data) return;
      takesSpace = isPre || !data.endsWith(' ');
      const folded = fold(data, ignoresCase);
      if (ignoresCase && folded.length > data.normalize().length) {
        let end = text.length;
        for (const c of data.normalize()) {
          const n = fold(c, true).length;
          for (let i = 1; i < n; i++) insides.add(end + i);
          end += n;
        }
      }
      text += folded;
    };
    const breakLine = () => {
      if (text && !text.endsWith('\n')) text = text.trimEnd() + '\n';
      takesSpace = false;
    };
    (function visit(e, isPre) {
      let i = 0;
      for (let n = first(e); n; n = next(n), i++) {
        if (e === node && i === offset) at = text.length;
        if (n instanceof Text) {
          if (n === node) { add(n.data.slice(0, offset), isPre); at = text.length; add(n.data.slice(offset), isPre); }
          else add(n.data, isPre);
        } else if (n instanceof Element) {
          const name = Object.getOwnPropertyDescriptor(Element.prototype, 'localName').get.call(n);
          if (has(n, 'hidden') || has(n, 'popover') || name === 'dialog' && !has(n, 'open')) continue;
          const breaks = !inline.has(name);
          if (breaks) breakLine();
          if (!unseen.has(name)) visit(n, isPre || name === 'pre');
          if (breaks) breakLine();
        }
      }
    })(block, false);
    return { text, insides, at };
  }

  function starts({ text, insides }, query) {
    const found = [];
    for (let i = text.indexOf(query); i >= 0;) {
      const end = i + query.length;
      const fits = !insides.has(i) && !insides.has(end);
      if (fits) found.push(i);
      i = text.indexOf(query, fits ? end : i + 1);
    }
    return found;
  }

  // [the selected match or 0, how many], or null when something newer has made this pointless.
  async function count(query, ignoresCase, most) {
    const me = ++run, wanted = fold(query, ignoresCase);
    if (!wanted) return null;
    const newKey = [wanted, ignoresCase].join();
    if (key !== newKey) { forget(); key = newKey; run = me; }
    const blocks = allBlocks();
    let end = performance.now() + 8;
    while (!isDone) {
      if (counts.length === blocks.length || total > most) { isDone = true; break; }
      const n = starts(read(blocks[counts.length], ignoresCase), wanted).length;
      counts.push(n);
      total += n;
      if (performance.now() < end) continue;
      await new Promise(go => setTimeout(go));
      if (run !== me) return null;
      end = performance.now() + 8;
    }
    return [selected(blocks, ignoresCase, wanted), total];
  }
  function selected(blocks, ignoresCase, wanted) {
    const s = getSelection();
    if (!s.rangeCount || s.isCollapsed) return 0;
    const range = s.getRangeAt(0), bare = t => t.replace(/\s+/g, '');
    if (bare(fold(range.toString(), ignoresCase)) !== bare(wanted)) return 0;
    let block = range.startContainer;
    while (block && !(blocks.includes(block))) block = parent(block);
    const i = blocks.indexOf(block);
    if (i < 0 || i >= counts.length) return 0;
    const here = read(block, ignoresCase, range.startContainer, range.startOffset);
    const n = starts(here, wanted).findIndex(x => x >= here.at && !here.text.slice(here.at, x).trim());
    if (here.at < 0 || n < 0) return 0;
    let before = 0;
    for (let k = 0; k < i; k++) before += counts[k];
    return before + n + 1;
  }
  // The page has changed.
  function forget() { key = ''; counts = []; total = 0; isDone = false; run++; }
  return { count, forget };
}
