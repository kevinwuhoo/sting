/// The page the preview loads once. After that only changed blocks are sent to it.
enum PreviewPage {
    static func html(nonce: String) -> String {
        """
        <!DOCTYPE html><html><head><meta charset="utf-8"><meta name="color-scheme" content="light dark">
        <style nonce="\(nonce)">\(css)</style></head><body><main></main></body></html>
        """
    }

    /// Scripts never run in the page, and nothing loads from the network unless the user allows remote images.
    static func contentSecurityPolicy(nonce: String, allowsRemoteImages: Bool) -> String {
        "default-src 'none'; style-src 'nonce-\(nonce)'; img-src \(PreviewSchemeHandler.scheme): data:\(allowsRemoteImages ? " https:" : ""); base-uri 'none'; form-action 'none'"
    }

    /// Runs in an isolated world, but shares the page's `document`, where an element's name can shadow a method.
    /// So everything needed from `document` is taken once, before any content exists, and blocks are held by
    /// reference rather than looked up.
    static let script = """
    globalThis.preview = (() => {
      const root = document.querySelector('main');
      const page = document.documentElement;
      let blocks = [], pinned = null;

      const createElement = document.createElement.bind(document);
      const createFragment = document.createDocumentFragment.bind(document);

      // Builds a block outside the page, so that unwanted parts are gone before they can act:
      // <link rel=preconnect> escapes the content policy, a few nested <use> can expand without end, and
      // autofocus would take the keyboard from the editor.
      function make(html) {
        const e = createElement('div');
        e.className = 'block';
        e.innerHTML = html;
        for (const bad of e.querySelectorAll('link, use')) Element.prototype.remove.call(bad);
        for (const x of e.querySelectorAll('[autofocus]')) Element.prototype.removeAttribute.call(x, 'autofocus');
        return e;
      }

      function splice(expected, start, removed, html, reveal) {
        if (blocks.length !== expected) return false;
        pinned = null;
        const added = html.map(make), fragment = createFragment();
        for (const e of added) fragment.append(e);
        const next = blocks[start + removed] || null;
        for (let i = start; i < start + removed; i++) blocks[i].remove();
        root.insertBefore(fragment, next);
        if (removed === 1 && added.length === 1) blocks[start] = added[0];
        else blocks = blocks.slice(0, start).concat(added, blocks.slice(start + removed));
        root.offsetHeight; // lay out now, so that the reply means the change is ready to show
        if (reveal && blocks[reveal[0]]) {
          const y = top(reveal[0], reveal[1]);
          if (y < scrollY || y > scrollY + innerHeight) scrollTo(0, y - innerHeight / 2);
        }
        return true;
      }

      // Distance from the top of the page to a point inside a block.
      function top(i, fraction) {
        if (i === 0 && fraction <= 0) return 0;
        if (i === blocks.length - 1 && fraction >= 1) return page.scrollHeight;
        const r = blocks[i].getBoundingClientRect();
        return scrollY + r.top + fraction * r.height;
      }
      const maxScroll = () => page.scrollHeight - innerHeight;

      // See EditorView.syncLine for the rule that both panes follow.
      function scrollToBlock(expected, i, fraction) {
        if (blocks.length !== expected || !blocks[i]) return false;
        pinned = [i, fraction];
        scrollTo(0, top(i, fraction) * maxScroll() / page.scrollHeight);
        return true;
      }

      function position() {
        const max = maxScroll();
        if (!blocks.length || max <= 0 || scrollY <= 0) return [0, 0];
        if (scrollY >= max - 1) return [blocks.length - 1, 1];
        const y = scrollY * page.scrollHeight / max - scrollY;
        let lo = 0, hi = blocks.length - 1;
        while (lo < hi) { const mid = (lo + hi) >> 1; if (blocks[mid].getBoundingClientRect().bottom > y) hi = mid; else lo = mid + 1; }
        const r = blocks[lo].getBoundingClientRect();
        return [lo, r.height > 0 ? Math.min(Math.max((y - r.top) / r.height, 0), 1) : 0];
      }

      // Images change the height after layout. Hold the synced position until the user scrolls here.
      const realign = () => { if (pinned && blocks[pinned[0]]) scrollToBlock(blocks.length, ...pinned); };
      root.addEventListener('load', realign, true);
      addEventListener('resize', realign);
      for (const e of ['wheel', 'mousedown', 'keydown']) addEventListener(e, () => { pinned = null; }, { passive: true });

      let queued = false;
      addEventListener('scroll', () => {
        if (queued) return;
        queued = true;
        requestAnimationFrame(() => { queued = false; webkit.messageHandlers.scrolled.postMessage(position()); });
      }, { passive: true });

      return { splice, scrollToBlock, position, html: () => blocks.map(b => b.innerHTML), clean: h => make(h).innerHTML };
    })();
    """

    private static let css = """
    :root { --text: #1f2328; --muted: #59636e; --line: #d1d9e0; --soft: #f6f8fa; --code: #818b981f; --link: #0969da; --page: #fff; }
    @media (prefers-color-scheme: dark) {
      :root { --text: #f0f6fc; --muted: #9198a1; --line: #3d444d; --soft: #151b23; --code: #656c7633; --link: #4493f8; --page: #1e1e1e; }
    }
    * { box-sizing: border-box; }
    body { margin: 0; padding: 20px 28px; background: var(--page); color: var(--text); font: 15px/1.55 -apple-system, sans-serif; overflow-wrap: break-word; }
    main { max-width: 900px; margin: 0 auto; }
    .block { display: flow-root; }
    /* Lets the text after a floated logo sit beside it. */
    .block:has(img[align=left], img[align=right], table[align=left], table[align=right]) { display: block; }
    h1, h2, h3, h4, h5, h6 { margin: 20px 0 14px; font-weight: 600; line-height: 1.25; }
    main > .block:first-child > :first-child { margin-top: 0; }
    h1 { font-size: 2em; } h2 { font-size: 1.5em; } h3 { font-size: 1.25em; } h4 { font-size: 1em; } h5 { font-size: .875em; } h6 { font-size: .85em; color: var(--muted); }
    h1, h2 { padding-bottom: .3em; border-bottom: 1px solid var(--line); }
    p, ul, ol, dl, table, pre, blockquote, details { margin: 0 0 16px; }
    ul, ol { padding-left: 2em; } li > ul, li > ol { margin-bottom: 0; } li + li { margin-top: .25em; }
    li:has(> input[type=checkbox]), li:has(> p > input[type=checkbox]) { list-style: none; }
    li > input[type=checkbox], li > p > input[type=checkbox] { margin: 0 .35em 0 -1.4em; vertical-align: middle; }
    a { color: var(--link); text-decoration: none; } a:hover { text-decoration: underline; }
    code, kbd { font: 85% ui-monospace, monospace; background: var(--code); padding: .2em .4em; border-radius: 6px; }
    kbd { border: 1px solid var(--line); }
    pre { padding: 14px 16px; overflow: auto; background: var(--soft); border-radius: 6px; line-height: 1.45; }
    pre code { padding: 0; background: none; font-size: 85%; }
    blockquote { padding: 0 1em; color: var(--muted); border-left: .25em solid var(--line); }
    blockquote > :last-child, li > :last-child { margin-bottom: 0; }
    table { display: block; width: max-content; max-width: 100%; overflow: auto; border-collapse: collapse; }
    th, td { padding: 6px 13px; border: 1px solid var(--line); } th { font-weight: 600; }
    tr:nth-child(2n) { background: var(--soft); }
    hr { height: 3px; margin: 24px 0; border: 0; background: var(--line); }
    img { max-width: 100%; }
    .footnotes { font-size: .85em; color: var(--muted); border-top: 1px solid var(--line); padding-top: 16px; }
    .alert { color: inherit; border-color: var(--accent); }
    .alert-title { margin-bottom: 4px; font-weight: 600; color: var(--accent); }
    .note { --accent: #0969da; } .tip { --accent: #1a7f37; } .important { --accent: #8250df; } .warning { --accent: #9a6700; } .caution { --accent: #cf222e; }
    @media (prefers-color-scheme: dark) {
      .note { --accent: #4493f8; } .tip { --accent: #3fb950; } .important { --accent: #ab7df8; } .warning { --accent: #d29922; } .caution { --accent: #f85149; }
    }
    .notice { padding: 10px 14px; background: var(--soft); border: 1px solid var(--line); border-radius: 6px; color: var(--muted); }
    """
}
