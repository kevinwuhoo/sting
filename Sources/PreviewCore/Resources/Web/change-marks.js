preview.startChanges(({ allBlocks, rect, isSkipped }) => {
  // Made here, the style sheet needs no nonce. Names in the document can shadow the members of `document`, but not of
  // its prototype.
  const sheet = new CSSStyleSheet();
  sheet.replaceSync(`__STYLE__`);
  const sheets = Object.getOwnPropertyDescriptor(Document.prototype, 'adoptedStyleSheets');
  sheets.set.call(document, [...sheets.get.call(document), sheet]);

  const names = ['changed', 'cut-above', 'cut-below'];
  let marked = [], timer = 0;

  function remove() {
    clearTimeout(timer);
    for (const b of marked) b.classList.remove(...names, 'fading');
    marked = [];
  }
  function mark(expected, ranges) {
    remove();
    const blocks = allBlocks();
    if (blocks.length !== expected || !blocks.length) return;
    const add = (block, name) => { block.classList.add(name); marked.push(block); };
    for (const [start, end] of ranges) {
      if (start < end) for (let i = start; i < end; i++) add(blocks[i], 'changed');
      else if (start < blocks.length) add(blocks[start], 'cut-above');
      else add(blocks[blocks.length - 1], 'cut-below');
    }
  }
  function fade() {
    for (const b of marked) b.classList.add('fading');
    timer = setTimeout(remove, __FADING__ * 1000);
  }
  // A copy of whole blocks takes their elements along.
  for (const e of ['copy', 'dragstart']) addEventListener(e, remove, true);

  // Looks inside a group only if it is laid out. One that is not is out of view as a whole.
  function y([i, fraction]) {
    const block = allBlocks()[i], group = block.parentNode;
    if (isSkipped(group)) return rect(group).top < 0 ? -Infinity : Infinity;
    const r = rect(block);
    return r.top + fraction * r.height;
  }
  function firstInView(expected, places) {
    if (allBlocks().length !== expected) return null;
    return places.findIndex(([a, from, b, to]) => {
      const isPlace = a === b && from === to, top = y([a, from]);
      // The last 16 px are the margin of a block.
      return top < innerHeight && (isPlace ? top >= 0 : y([b, to]) > 16);
    });
  }
  return { mark, fade, remove, firstInView };
});
