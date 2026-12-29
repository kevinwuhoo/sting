{
  const createShape = document.createElementNS.bind(document, 'http://www.w3.org/2000/svg');
  const elementsAt = document.elementsFromPoint.bind(document);
  const closest = Element.prototype.closest;
  const cover = createElement('div'), button = createElement('button'), icon = createShape('svg'), shape = createShape('path');
  let code = null, pointer = [0, 0], ticked = 0;

  function look(isTicked) {
    clearTimeout(ticked);
    ticked = isTicked ? setTimeout(look, 2000) : 0;
    button.ariaLabel = isTicked ? 'Copied' : 'Copy code';
    shape.setAttribute('d', isTicked ? 'M3 8.5l3.5 3.5L13 4.5' : 'M6 5.5h7.5v8.5H6zM10.5 5.5V2H3v8.5h3');
  }
  // Not diagrams and formulas, even if they are shown as text.
  function codeAround(element) {
    const pre = closest.call(element, 'pre');
    return pre && !closest.call(pre, '.drawing, .frontmatter') && pre.querySelector(':scope > code')?.textContent ? pre : null;
  }
  function show(pre) {
    if (pre === code) return;
    code = pre;
    cover.hidden = !code;
    look(false);
    moved.disconnect();
    if (code) for (const e of [root, code]) moved.observe(e); // which places it before the page is drawn
  }
  function place() {
    if (!code) return;
    if (!code.isConnected) return show(elementsAt(...pointer).map(codeAround).find(pre => pre) ?? null); // its block was edited
    const r = rect(code), s = cover.style;
    s.left = scrollX + r.left + 'px';
    s.top = scrollY + r.top + 'px';
    s.width = Math.min(r.right, page.clientWidth) - r.left + 'px'; // never makes the page wider
    s.height = r.height + 'px';
  }
  const moved = new ResizeObserver(place);

  addEventListener('mousemove', e => { pointer = [e.clientX, e.clientY]; }, { passive: true });
  addEventListener('mouseover', e => {
    pointer = [e.clientX, e.clientY];
    if (!cover.contains(e.target)) show(codeAround(e.target));
  });
  addEventListener('mouseout', e => { if (!e.relatedTarget) show(null); });
  root.addEventListener('scroll', place, { capture: true, passive: true }); // code in a wide table
  button.addEventListener('mousedown', e => e.preventDefault()); // keeps the selection
  button.addEventListener('click', async e => {
    const pre = code;
    if (!e.isTrusted || !pre?.isConnected) return;
    const copied = await webkit.messageHandlers.__MESSAGE__.postMessage(pre.innerText.replace(/\n$/, '')).catch(() => false);
    if (copied && pre === code) look(true);
  });

  cover.className = 'copy';
  cover.hidden = true;
  icon.setAttribute('viewBox', '0 0 16 16');
  icon.append(shape);
  button.append(icon);
  cover.append(button);
  document.body.append(cover);
  look(false);
}
