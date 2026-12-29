import AppKit
import MarkdownCore
import WebKit

/// The preview's page made ready for paper: the same document, styles and rules, in a web view of its own. The pane on
/// screen stays as it is. It lays out only what is in view, may be hidden, and may be dark.
@MainActor enum PrintPage {
    static let margin = 54.0
    /// WebKit fits this many of the page's pixels into a point.
    static let pixelsPerPoint = 1.25

    /// Nothing scrolls on paper, so everything has to fit its width.
    private static let css = """
    body { padding: 0; font-size: 14px; }
    /* 1 px, or a border at the edge is lost. */
    body > main > div { content-visibility: visible !important; position: static !important; margin: 0 !important; padding: 0 1px !important; }
    p, li, dd { orphans: 2; widows: 2; }
    pre { overflow: visible; white-space: pre-wrap; overflow-wrap: anywhere; }
    table { display: table; width: auto; overflow: visible; }
    img, svg, video { max-width: 100%; break-inside: avoid; }
    /* A box that needs this much of the page, but takes no room. */
    .keep::before { content: ""; display: block; height: var(--keep); margin-bottom: calc(-1 * var(--keep)); break-inside: avoid; }
    table.rows, table.rows > * { display: block; }
    table.rows tr { display: grid; grid-template-columns: var(--columns); margin-top: -1px; break-inside: avoid; }
    table.rows :is(th, td) { align-content: center; border-left-width: 0; }
    table.rows :is(th, td):first-child { border-left-width: 1px; }
    img { max-height: 95vh; object-fit: contain; }
    .drawn { break-inside: avoid; }
    """

    static func load(_ text: TextSnapshot, as dialect: any Dialect, folder: URL?, allowsRemoteImages: Bool, paper: NSSize) async throws -> PreviewView {
        let document = await Renderer().render(text, as: dialect)
        let view = PreviewView()
        // As on paper, so that what the script measures is right. Printing is blank without a size.
        view.frame.size = NSSize(width: (paper.width - 2 * margin) * pixelsPerPoint, height: (paper.height - 2 * margin) * pixelsPerPoint)
        view.appearance = NSAppearance(named: .aqua)
        view.pageZoom = 1
        view.configuration.preferences.shouldPrintBackgrounds = true
        try await view.loadPage(folder: folder, allowsRemoteImages: allowsRemoteImages, extraStyle: css)
        if let all = BlockSplice(from: [], to: document.blocks) { try await view.apply(all, toBlockCount: 0, revealing: nil) }
        if document.blocks.contains(where: { $0.html.contains("<pre lang=\"") }) { try await view.colorAllCode() }
        try await view.finishDrawings()
        try await view.call(script)
        return view
    }

    /// Finishes the page: everything open and loaded, nothing wider than the paper, and page breaks in good places.
    /// Names in the document can shadow the members of `document`, but not of its prototype.
    private static let script = """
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
      if (/\\S{25}/.test(c.textContent)) c.style.overflowWrap = 'anywhere';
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
    """
}
