/// Colours the code blocks in the preview.
///
/// Only lines on or near the screen are coloured, a few at a time after the page has shown them plain. An edited
/// block is the exception: the lines in view get their colours before it is drawn, or they would flash.
///
/// The colours are spans, not CSS custom highlights. Those leave the page alone, but WebKit compares every line of
/// text that it draws with every highlighted range on the page. With 80 lines of code in view that took three times
/// as long as spans do, and it slows the text around the code too. A span only changes the colour, so heights stay as
/// they are.
enum CodeColors {
    static let css = ["comment", "keyword", "string", "constant", "function", "type", "name", "inserted", "deleted"].map {
        "pre[lang] > code > .code-\($0) { color: var(--\($0 == "inserted" ? "name" : $0)); }"
    }.joined(separator: "\n    ")

    /// Beyond the first, WebKit takes too long to lay out a block again after every change to it.
    static let maxLength = 200_000, maxLineLength = 2_000

    /// Runs in the preview's own world, once a document names a language that `CodeTokenizer` knows.
    static let script = "(() => {\n" + CodeTokenizer.script + #"""

    preview.startColors(({ createElement, createFragment, rect, coded, blocksInView }) => {
      const maxLength = \#(maxLength), maxLineLength = \#(maxLineLength), chunkLines = 25, maxChunks = 100;
      const known = new WeakMap(); // the code in a block, so that it goes away with the block

      // Code that the document has marked up itself stays as it is. WebKit makes several texts of a long one.
      function codeIn(block) {
        if (!coded.has(block)) return [];
        if (!known.has(block)) known.set(block, [...block.querySelectorAll('pre[lang] > code')].flatMap(element => {
          const language = languageNamed(element.parentNode.lang), text = element.textContent;
          if (!language || !text || text.length > maxLength || element.firstElementChild) return [];
          return [{ element, language, text, chunks: null, colored: new Set(), tokens: [], points: [], end: 0 }];
        }));
        return known.get(block);
      }

      // Spans take much more memory than text, so beyond that many coloured pieces the oldest code becomes plain again.
      const colored = new Set(); // the code that has any, oldest first
      function forget(inView, selection) {
        let count = 0;
        for (const code of colored) count += code.colored.size;
        for (const code of colored) {
          if (count <= maxChunks) return;
          if (inView.has(code) || touches(selection, code)) continue;
          count -= code.colored.size;
          colored.delete(code);
          code.element.textContent = code.text;
          Object.assign(code, { chunks: null, colored: new Set(), tokens: [], points: [], end: 0 });
        }
      }
      // Changing the text would drop the selection.
      const touches = (selection, code) => !selection.isCollapsed && selection.containsNode(code.element, true);

      // Splits long code into pieces of a few lines, which are coloured one by one.
      function split(code) {
        if (code.chunks) return;
        const { text, element } = code, starts = [0];
        let lines = 0;
        for (let i = 0; (i = text.indexOf('\n', i) + 1) > 0 && i < text.length;) if (++lines % chunkLines === 0) starts.push(i);
        code.lines = lines + 1;
        code.chunks = starts.map((start, i) => ({ start, end: starts[i + 1] ?? text.length, node: element.firstChild }));
        if (element.childNodes.length === 1 && starts.length === 1) return;
        for (const c of code.chunks) c.node = new Text(text.slice(c.start, c.end));
        element.replaceChildren(...code.chunks.map(c => c.node));
      }

      function chunksInView({ element, lines, chunks }, margin) {
        const r = rect(element), height = r.height / lines;
        if (!height) return []; // in closed <details>
        const chunk = y => Math.floor((y - r.top) / height / chunkLines);
        const first = Math.max(chunk(-margin), 0), last = Math.min(chunk(innerHeight + margin), chunks.length - 1);
        return Array.from({ length: Math.max(last - first + 1, 0) }, (_, i) => first + i);
      }

      // False if there was no time to finish. Always gets a little further.
      function color(code, index, deadline) {
        const { text, tokens } = code, chunk = code.chunks[index];
        while (code.end < chunk.end) {
          const more = tokenize(text, code.language, code.end, Math.min(code.end + 10000, chunk.end));
          for (const t of more.tokens) tokens.push(t);
          for (const p of more.points) code.points.push(p);
          code.end = more.end;
          if (code.end < chunk.end && performance.now() > deadline) return false;
        }
        let low = 0, high = tokens.length / 3;
        while (low < high) {
          const mid = (low + high) >> 1;
          if (tokens[3 * mid + 1] > chunk.start) high = mid; else low = mid + 1;
        }
        const pieces = createFragment();
        let done = chunk.start, lineStart = chunk.start, lineEnd = -1;
        for (let t = 3 * low; t < tokens.length && tokens[t] < chunk.end; t += 3) {
          const start = Math.max(tokens[t], chunk.start), end = Math.min(tokens[t + 1], chunk.end);
          while (lineEnd < start) {
            if (lineEnd >= 0) lineStart = lineEnd + 1;
            const next = text.indexOf('\n', lineStart);
            lineEnd = next < 0 ? text.length : next;
          }
          if (start - lineStart > maxLineLength) continue; // such a line may hold any number of them
          const span = createElement('span');
          span.className = 'code-' + tokens[t + 2];
          span.textContent = text.slice(start, end);
          if (start > done) pieces.append(text.slice(done, start));
          pieces.append(span);
          done = end;
        }
        if (done < chunk.end) pieces.append(text.slice(done, chunk.end));
        chunk.node.replaceWith(pieces);
        chunk.node = null;
        code.colored.add(index);
        colored.add(code);
        return true;
      }

      // An edited block is a new one. Goes on from the last line that is the same in both, so that the time does not
      // depend on how long the code is.
      function replace(removed, added) {
        const old = removed.flatMap(b => known.get(b) ?? []);
        for (const code of old) colored.delete(code);
        if (!old.some(code => code.colored.size)) return;
        const deadline = performance.now() + 4;
        added.flatMap(codeIn).forEach((code, i) => {
          const before = old[i];
          if (!before?.colored.size || before.language !== code.language) return;
          const a = before.text, b = code.text, step = 1000;
          let same = 0;
          while (same + step <= a.length && a.slice(same, same + step) === b.slice(same, same + step)) same += step;
          while (same < a.length && a[same] === b[same]) same++;
          let { tokens, points, end } = before;
          if (same < end) {
            while (points.length && points.at(-1) > same) points.pop();
            end = points.pop() ?? 0;
          }
          while (tokens.length && tokens.at(-2) > end) tokens.length -= 3;
          Object.assign(code, { tokens, points, end });
          split(code);
          const visible = chunksInView(before, 0);
          if (visible.length && visible.at(-1) === before.chunks.length - 1) visible.push(visible.at(-1) + 1); // it may have grown
          for (const index of visible) if (code.chunks[index] && !color(code, index, deadline)) return;
        });
      }

      let timer = 0, isDone = false;
      function look() { if (!isDone) timer ||= setTimeout(work, 10); }
      function work() {
        timer = 0;
        const deadline = performance.now() + 3, selection = getSelection(), inView = new Set();
        for (const margin of [0, innerHeight / 2]) {
          for (const block of blocksInView(margin)) {
            for (const code of codeIn(block)) {
              inView.add(code);
              if (touches(selection, code)) continue;
              split(code);
              for (const index of chunksInView(code, margin)) {
                if (code.colored.has(index)) continue;
                if (!color(code, index, deadline) || performance.now() > deadline) return look();
              }
            }
          }
        }
        forget(inView, selection);
      }
      // At once and for good, for a page that is printed and thrown away.
      function all(blocks) {
        clearTimeout(timer);
        isDone = true;
        for (const code of blocks.flatMap(codeIn)) {
          split(code);
          code.chunks.forEach((_, i) => { if (!code.colored.has(i)) color(code, i, Infinity); });
        }
      }
      return { look, replace, all };
    });
    })()
    """#
}
