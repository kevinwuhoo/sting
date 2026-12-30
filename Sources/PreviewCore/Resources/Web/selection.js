// The selected part of the page as HTML, for RichText.swift, which filters it. Null if nothing is selected.
// Also the first block, how many there are of the selected and of all, and whether those are selected from end to end.
// Sent when it is first needed, so that no page has to load it.
function selectedPart({ root, blocks, places, createElement, createFragment }) {
  const selection = getSelection();
  if (!selection.rangeCount || selection.isCollapsed) return null;
  const range = selection.getRangeAt(0).cloneRange(), text = e => e.textContent.replace(/\s+/g, '');
  if (!root.contains(range.startContainer)) range.setStart(root, 0); // as Select All does
  if (!root.contains(range.endContainer)) range.setEnd(root, root.childNodes.length);
  const boxes = new Map();
  let touched = blocks.map((b, i) => i).filter(i => range.intersectsNode(blocks[i]));
  for (const i of touched) for (const p of places.get(blocks[i]) ?? []) boxes.set(p.box, p.plain);
  // A formula is selected as a whole, because its source goes along.
  for (const box of boxes.keys()) {
    if (box.contains(range.startContainer)) range.setStartBefore(box);
    if (box.contains(range.endContainer)) range.setEndAfter(box);
  }
  // A triple click reaches to the start of the next block, without anything in it.
  while (touched.length > 1) {
    const tail = range.cloneRange();
    tail.setStart(blocks[touched.at(-1)], 0);
    const part = tail.cloneContents();
    if (text(part) || part.querySelector('img, hr, input, .drawing')) break;
    range.setEndAfter(blocks[touched.at(-2)]);
    touched.pop();
  }
  if (!touched.length) return null;

  let around = range.commonAncestorContainer;
  if (around.nodeType !== 1) around = around.parentNode;
  const drawnIn = e => [...e.querySelectorAll('.drawing')];
  const originals = drawnIn(around).filter(e => range.intersectsNode(e));
  let part = createFragment();
  part.append(range.cloneContents());
  const copies = drawnIn(part), selected = text(part); // while formulas are as they are in the blocks
  if (copies.length === originals.length) copies.forEach((copy, i) => { if (boxes.has(originals[i])) copy.replaceWith(boxes.get(originals[i]).cloneNode(true)); });

  // Without the page's own <div>s around blocks and groups of them.
  for (let level = around === root ? 2 : around.parentNode === root ? 1 : 0; level > 0; level--) {
    const inside = createFragment();
    for (const e of [...part.children]) inside.append(...e.childNodes);
    part = inside;
  }

  // What the selection is inside of. A word in a list item or heading is only text, but a whole one stays what it is.
  const inline = /^(a|b|cite|code|del|dfn|em|i|ins|kbd|mark|s|samp|strike|strong|sub|sup|tt|u|var)$/, parts = /^(li|p|h[1-6]|dt|dd|td|th|blockquote|summary)$/;
  for (let e = around; root.contains(e) && !blocks.includes(e) && e !== root; e = e.parentNode) {
    if (parts.test(e.localName) && text(e) !== selected) break;
    if (!inline.test(e.localName) && !parts.test(e.localName) && !/^(ul|ol|dl|pre|table|thead|tbody|tfoot|tr)$/.test(e.localName)) continue;
    const copy = e.cloneNode(false);
    if (e.localName === 'ol') copy.setAttribute('start', e.start + Math.max([...e.children].findIndex(item => range.intersectsNode(item)), 0));
    copy.append(part);
    part = createFragment();
    part.append(copy);
  }
  const holder = createElement('div');
  holder.append(part);
  return [holder.innerHTML, touched[0], touched.length, blocks.length, touched.map(i => text(blocks[i])).join('') === selected];
}
