{
  const closest = Element.prototype.closest;
  let pressed = [0, 0];
  addEventListener('mousedown', e => { pressed = [e.clientX, e.clientY]; }, { capture: true, passive: true });
  root.addEventListener('dblclick', e => {
    if (!e.isTrusted || e.shiftKey || e.altKey || e.ctrlKey || e.metaKey) return;
    if (Math.hypot(e.clientX - pressed[0], e.clientY - pressed[1]) > 4) return; // selecting word by word
    if (closest.call(e.target, 'a[href], area, input, button, select, textarea, summary, audio, video')) return;
    const i = blocks.findIndex(b => b.contains(e.target)), block = blocks[i];
    if (!block) return;
    const offset = (node, at) => {
      const before = new Range();
      before.setStart(block, 0);
      before.setEnd(node, at);
      return before.toString().length;
    };
    const r = rect(block), drawing = closest.call(e.target, '.drawn'), selection = getSelection();
    let text = block.textContent, start = -1, end = -1, fraction = r.height ? (e.clientY - r.top) / r.height : 0;
    if (drawing) { // its text is not that of the source, so only what comes before it can tell
      start = end = offset(drawing, 0);
      text = text.slice(0, start);
      fraction = 0;
    } else if (selection.rangeCount) {
      const word = selection.getRangeAt(0);
      if (block.contains(word.startContainer)) start = end = offset(word.startContainer, word.startOffset);
      if (start >= 0 && block.contains(word.endContainer)) end = offset(word.endContainer, word.endOffset);
    }
    webkit.messageHandlers.__MESSAGE__.postMessage([i, blocks.length, fraction, text, start, end]);
  });
}
