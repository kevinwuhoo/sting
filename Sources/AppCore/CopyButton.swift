import AppKit
import WebKit

/// The button that copies a code block in the preview, shown while the pointer is over the block.
///
/// There is one for all blocks, and it stays outside `<main>`. So it is no part of what is searched, selected, measured,
/// printed or exported, and it does not scroll sideways with the code.
enum CopyButton {
    static let messageName = "copied"

    static let css = """

    body > .copy { position: absolute; display: flex; justify-content: end; align-items: start; pointer-events: none; }
    body > .copy[hidden] { display: none; }
    /* Sticky, so that it is in view if the top of long code is not. */
    body > .copy > button {
      position: sticky; top: 10px; margin: 10px; width: 28px; height: 28px; padding: 6px; pointer-events: auto; user-select: none; appearance: none;
      color: var(--muted); background: var(--soft); border: 1px solid var(--line); border-radius: 6px;
    }
    body > .copy > button:hover { color: var(--text); }
    body > .copy > button:active { background: var(--line); }
    body > .copy svg { display: block; width: 14px; height: 14px; fill: none; stroke: currentColor; stroke-width: 1.5; stroke-linecap: round; stroke-linejoin: round; }
    """

    /// Part of `PreviewPage.script`.
    static let script = """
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
        const copied = await webkit.messageHandlers.\(messageName).postMessage(pre.innerText.replace(/\\n$/, '')).catch(() => false);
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
    """

    final class Messages: NSObject, WKScriptMessageHandlerWithReply {
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
            guard let text = message.body as? String, let view = message.webView as? PreviewView else { return replyHandler(false, nil) }
            view.pasteboard.clearContents()
            let copied = view.pasteboard.setString(text, forType: .string)
            if copied { NSAccessibility.post(element: view.window ?? view, notification: .announcementRequested, userInfo: [.announcement: "Copied"]) }
            replyHandler(copied, nil)
        }
    }
}
