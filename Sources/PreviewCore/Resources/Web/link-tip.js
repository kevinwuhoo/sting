{
  const closest = Element.prototype.closest, read = Element.prototype.getAttribute, rects = Element.prototype.getClientRects;
  let link = null, isShown = false;
  function point(next, event) {
    if (next === link) return;
    link = next;
    const written = link && (read.call(link, 'href') ?? read.call(link, 'xlink:href'));
    if (written === null) return hide();
    let address = written;
    try { address = new URL(written, location.href).href; } catch { }
    isShown = true;
    const { clientX: x, clientY: y } = event, all = [...rects.call(link)];
    const line = all.find(r => x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) ?? new DOMRect(x, y, 0, 0);
    webkit.messageHandlers.__MESSAGE__.postMessage([address.slice(0, 4000), x, line.top, line.right - x, line.height]);
  }
  function hide() {
    if (isShown) webkit.messageHandlers.__MESSAGE__.postMessage(null);
    isShown = false;
  }
  addEventListener('mouseover', e => point(closest.call(e.target, 'a, area'), e));
  addEventListener('mouseout', e => { if (!e.relatedTarget) point(null); });
  addEventListener('scroll', hide, { capture: true, passive: true });
}
