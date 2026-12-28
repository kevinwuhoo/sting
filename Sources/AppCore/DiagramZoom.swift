/// Shows one diagram enlarged over the preview. Part of the preview's page, but not of an exported or printed one.
enum DiagramZoom {
    /// Sent with whether a diagram is enlarged now.
    static let messageName = "zoomed"

    /// The dialog is made when it is needed and lies outside the document, so it changes no heights and moves nothing.
    /// It holds a copy of the diagram's image, which stays an image.
    static let script = """
    (root, createElement) => {
      const diagrams = new WeakSet();
      let open = null; // { image, end }, where `image` is the one in the document

      // Images in the document can look the same, so only those that were drawn here count.
      function add(image) {
        diagrams.add(image);
        image.tabIndex = 0;
        image.role = 'button';
        image.title = 'Click to enlarge';
      }
      // Closes when the diagram is redrawn or removed.
      function check() { if (open && !open.image.isConnected) open.end(); }

      root.addEventListener('click', e => { if (e.isTrusted && diagrams.has(e.target)) { e.preventDefault(); show(e.target); } });
      root.addEventListener('keydown', e => {
        if (!e.isTrusted || !diagrams.has(e.target) || e.key !== 'Enter' && e.key !== ' ') return;
        e.preventDefault();
        show(e.target);
      });

      function show(image) {
        if (open) return;
        const dialog = createElement('dialog'), copy = image.cloneNode(), button = createElement('button');
        const width = +image.getAttribute('width'), height = +image.getAttribute('height');
        dialog.id = 'zoom';
        dialog.ariaLabel = 'Enlarged diagram';
        for (const name of ['role', 'tabindex', 'title']) copy.removeAttribute(name);
        copy.draggable = false;
        button.ariaLabel = button.title = 'Close';
        button.addEventListener('click', () => dialog.close());
        dialog.append(copy, button);
        root.parentNode.append(dialog);

        // The size, and how far the middle of the diagram is from the middle of the window.
        let scale = 1, x = 0, y = 0, isFitted = true;
        const middle = () => [dialog.clientWidth / 2, dialog.clientHeight / 2];
        const fitting = () => Math.min((dialog.clientWidth - 48) / width, (dialog.clientHeight - 48) / height, 3);
        function place() {
          const [w, h] = middle(), keep = 40; // so that it can't be lost outside the window
          const farX = Math.max(w + scale * width / 2 - keep, 0), farY = Math.max(h + scale * height / 2 - keep, 0);
          x = Math.min(Math.max(x, -farX), farX);
          y = Math.min(Math.max(y, -farY), farY);
          // A new size rather than a transform, so that lines and text stay sharp.
          copy.style.width = scale * width + 'px';
          copy.style.height = scale * height + 'px';
          copy.style.left = w + x - scale * width / 2 + 'px';
          copy.style.top = h + y - scale * height / 2 + 'px';
        }
        function fit() {
          isFitted = true;
          scale = Math.max(fitting(), 0.01);
          x = y = 0;
          place();
        }
        // The point at (px, py) stays where it is.
        function zoom(factor, px = middle()[0], py = middle()[1]) {
          const [w, h] = middle(), to = Math.min(Math.max(scale * factor, Math.min(fitting(), 1) / 2), 4), k = to / scale;
          isFitted = false;
          x = px - w - (px - w - x) * k;
          y = py - h - (py - h - y) * k;
          scale = to;
          place();
        }

        const during = new AbortController(), on = (type, act) => dialog.addEventListener(type, act, { passive: false });
        // The page behind must not take any of this as the user scrolling it.
        const mine = act => e => { e.stopPropagation(); act(e); };
        on('wheel', mine(e => {
          e.preventDefault();
          const lines = e.deltaMode ? 16 : 1;
          zoom(Math.exp(-Math.min(Math.max(e.deltaY * lines, -60), 60) * 0.005), e.clientX, e.clientY);
        }));
        let pinched = 1;
        on('gesturestart', mine(e => { e.preventDefault(); pinched = 1; }));
        on('gesturechange', mine(e => { e.preventDefault(); zoom(e.scale / pinched, e.clientX, e.clientY); pinched = e.scale; }));
        on('gestureend', mine(e => e.preventDefault()));

        let from = null, hasMoved = false;
        on('mousedown', mine(e => {
          if (e.target === button) return;
          e.preventDefault(); // or it would select the image
          hasMoved = false;
          if (e.button === 0 && !e.ctrlKey) from = [e.clientX - x, e.clientY - y, e.clientX, e.clientY];
        }));
        // On the window, for a drag that leaves the dialog.
        addEventListener('mousemove', e => {
          if (!from) return;
          if (!hasMoved && Math.hypot(e.clientX - from[2], e.clientY - from[3]) < 3) return;
          hasMoved = true;
          isFitted = false;
          dialog.classList.add('moving');
          [x, y] = [e.clientX - from[0], e.clientY - from[1]];
          place();
        }, { signal: during.signal });
        addEventListener('mouseup', () => { from = null; dialog.classList.remove('moving'); }, { signal: during.signal });
        // Not the second click of the double-click that opened it.
        on('click', mine(e => { if (e.target === dialog && !hasMoved && e.detail < 2) dialog.close(); }));

        const moves = { ArrowLeft: [60, 0], ArrowRight: [-60, 0], ArrowUp: [0, 60], ArrowDown: [0, -60] };
        on('keydown', mine(e => {
          if (e.metaKey || e.ctrlKey || e.altKey) return;
          if (e.key === '+' || e.key === '=') zoom(1.25);
          else if (e.key === '-') zoom(0.8);
          else if (e.key === '0') fit();
          else if (moves[e.key]) { isFitted = false; x += moves[e.key][0]; y += moves[e.key][1]; place(); }
          else return; // Escape and Return are the dialog's own
          e.preventDefault();
        }));
        addEventListener('resize', () => isFitted ? fit() : place(), { signal: during.signal });
        // Without close(), which gives the focus back to the page and so takes the keyboard from the source.
        const end = () => {
          during.abort();
          dialog.remove();
          open = null;
          webkit.messageHandlers.\(messageName).postMessage(false);
        };
        dialog.addEventListener('close', end);
        open = { image, end };
        dialog.showModal();
        webkit.messageHandlers.\(messageName).postMessage(true);
        fit();
      }
      return { add, check, close: () => open?.end() };
    }
    """

    static let css = """

    .diagram.drawn > img { cursor: zoom-in; }
    body > #zoom:modal { position: fixed; inset: 0; width: 100%; height: 100%; max-width: none; max-height: none; margin: 0; padding: 0; border: 0; outline: 0; overflow: hidden; background: var(--page); cursor: zoom-out; }
    body > #zoom:modal > img { position: absolute; max-width: none; cursor: grab; }
    body > #zoom:modal.moving, body > #zoom:modal.moving > img { cursor: grabbing; }
    body > #zoom:modal > button { position: absolute; top: 12px; right: 12px; width: 28px; height: 28px; padding: 0; border: 1px solid var(--line); border-radius: 50%; background: var(--soft); color: var(--text); font: 13px/1 system-ui; cursor: default; }
    body > #zoom:modal > button::before { content: "✕"; } /* text that Find does not see */
    """
}
