globalThis.preview = (() => {
  const root = document.querySelector('main');
  const page = document.documentElement, head = document.head, styles = [...document.querySelectorAll('style')];
  let blocks = [], pinned = null, pinnedY = 0;

  const createElement = document.createElement.bind(document);
  const createFragment = document.createDocumentFragment.bind(document);
  const createMath = document.createElementNS.bind(document, 'http://www.w3.org/1998/Math/MathML');
  const isHidden = Object.getOwnPropertyDescriptor(Document.prototype, 'hidden').get.bind(document);

  // Builds a block outside the page, so that unwanted parts are gone before they can act:
  // <link rel=preconnect> escapes the content policy, a few nested <use> can expand without end, and
  // autofocus would take the keyboard from the editor.
  function make(html) {
    const e = createElement('div');
    e.className = 'block';
    e.innerHTML = html;
    if (html.includes('<pre lang="')) noteCode(e);
    for (const bad of e.querySelectorAll('link, use')) Element.prototype.remove.call(bad);
    for (const x of e.querySelectorAll('[autofocus]')) Element.prototype.removeAttribute.call(x, 'autofocus');
    if (html.includes('__TASK_ATTRIBUTE__')) e.querySelectorAll('[__TASK_ATTRIBUTE__]').forEach(addTask);
    if (e.querySelector('img[align=left], img[align=right], table[align=left], table[align=right]')) e.className = 'block beside';
    // These can draw far outside their block, above or below.
    else if (e.querySelector('svg, math, dialog, textarea, [popover]') || /\p{M}{4}/u.test(e.textContent)) e.className = 'block loose';
    if (/lang="m|class="math/.test(html)) findDrawings(e);
    return e;
  }

  // The boxes that the parser made, and where each is in the source. See TaskBox.swift.
  const tasks = new WeakMap();
  function addTask(box) {
    tasks.set(box, box.getAttribute('__TASK_ATTRIBUTE__'));
    box.removeAttribute('__TASK_ATTRIBUTE__');
    const around = [...box.parentNode.childNodes], text = around.slice(around.indexOf(box) + 1);
    const end = text.findIndex(n => n instanceof Element && Element.prototype.matches.call(n, 'ul, ol, p, pre, blockquote, table, hr'));
    box.ariaLabel = text.slice(0, end < 0 ? text.length : end).map(n => n.textContent).join('').trim().slice(0, 200) || 'Task';
  }

  // The box ticks itself at once. If the source could not be changed, it goes back.
  const waiting = new WeakSet();
  root.addEventListener('click', async e => {
    const box = e.target;
    if (!tasks.has(box)) {
      // Other boxes are only part of the text, and a label around a task must not pass clicks on to it.
      if (box instanceof HTMLInputElement && box.type === 'checkbox' || e.composedPath().some(n => n instanceof HTMLLabelElement && tasks.has(n.control))) e.preventDefault();
      return;
    }
    const block = blocks.findIndex(b => b.contains(box));
    if (!e.isTrusted || waiting.has(box) || block < 0) return e.preventDefault();
    waiting.add(box);
    const checked = box.checked;
    const changed = await webkit.messageHandlers.toggled.postMessage([tasks.get(box), block, blocks.length]).catch(() => false);
    if (changed) box.toggleAttribute('checked', checked);
    box.checked = box.hasAttribute('checked');
    waiting.delete(box);
  }, true);

  __DOUBLE_CLICK__

  // See CodeColors.swift. That script is sent only when a document first names a language it knows.
  let colors = null, unknown = [];
  const coded = new WeakSet(), languages = new Set();
  function noteCode(block) {
    coded.add(block);
    if (colors) return;
    for (const pre of block.querySelectorAll('pre[lang]')) {
      const name = pre.lang.slice(0, 40);
      if (!languages.has(name)) unknown.push(name);
      languages.add(name);
    }
  }
  function colorCode() {
    if (colors) return colors.look();
    if (unknown.length) webkit.messageHandlers.languages.postMessage(unknown);
    unknown = [];
  }
  // Blocks on the screen, and those up to a distance from it that are laid out anyway.
  function blocksInView(margin) {
    const found = [], middle = blockAt(0);
    for (const step of [1, -1]) {
      let group = null;
      for (let i = step > 0 ? middle : middle - 1; blocks[i]; i += step) {
        if (blocks[i].parentNode !== group && isSkipped(group = blocks[i].parentNode)) break;
        const r = rect(blocks[i]);
        if (r.top > innerHeight + margin || r.bottom < -margin) break;
        found.push(blocks[i]);
      }
    }
    return found;
  }

  // The page holds its blocks in plain groups. A change then lays out the blocks of one group and the list of
  // groups, rather than every block in the document.
  const groupSize = 64;
  function makeGroup() {
    const group = createElement('div');
    resized.observe(group);
    return group;
  }
  function insert(added, next) {
    let group = next ? next.parentNode : root.lastChild || root.appendChild(makeGroup());
    const fragment = createFragment();
    fragment.append(...added);
    group.insertBefore(fragment, next);
    unmeasured.add(group);
    if (group.childElementCount <= 2 * groupSize) return;
    const all = [...group.children], first = group;
    for (let i = groupSize; i < all.length; i += groupSize) {
      const rest = makeGroup();
      rest.append(...all.slice(i, i + groupSize));
      group.after(rest);
      guessHeight(rest);
      unmeasured.add(rest);
      group = rest;
    }
    guessHeight(first);
  }

  // WebKit lays out only the groups near the visible part, which saves most of the time and memory of a long
  // document. For the others it uses the height set here: a guess at first, then the real height, measured
  // before scrolling to a group and otherwise a few groups at a time once nothing else is going on.
  const unmeasured = new Set();
  const guessHeight = group => { group.style.containIntrinsicBlockSize = 40 * group.childElementCount + group.textContent.length / 2 + 'px'; };
  const isSkipped = group => !group.firstChild.checkVisibility({ contentVisibilityAuto: true });
  const rect = e => e.getBoundingClientRect();

  // Whatever leaves a group that WebKit may skip is cut off. The style sheet gives such groups room up to the
  // edges of the window and 20 px above and below. One that is wider still, or that a float from an earlier
  // group makes narrower, becomes a plain one for good. WebKit reports a new size before it draws the group.
  // One pixel more or less is only rounding, because the text size makes widths fractional.
  function loosen(groups) {
    const bad = groups.filter(g => !g.className && (g.scrollWidth > g.clientWidth + 1 || g.offsetWidth < root.clientWidth - 1));
    for (const g of bad) g.className = 'loose';
    return bad.length > 0;
  }
  const resized = new ResizeObserver(entries => { if (loosen(entries.map(e => e.target))) realign(); });

  function measure(groups) {
    const skipped = groups.filter(isSkipped);
    for (const g of skipped) g.style.contentVisibility = 'visible';
    const heights = groups.map(g => rect(g).height - 2 * parseFloat(getComputedStyle(g).paddingTop)); // plain groups have none
    loosen(groups);
    groups.forEach((g, i) => { g.style.containIntrinsicBlockSize = heights[i] + 'px'; unmeasured.delete(g); });
    for (const g of skipped) g.style.contentVisibility = '';
    return skipped;
  }

  let timer = 0;
  function measureLater(delay = 200) {
    clearTimeout(timer);
    if (unmeasured.size) timer = setTimeout(measureSome, delay);
  }
  function measureSome() {
    unpinIfScrolled(); // the event for that may still be on its way
    const inView = blocks[blockAt(0)], y = rect(inView).top, end = performance.now() + 6;
    do {
      const skipped = measure([...unmeasured].slice(0, 4));
      // WebKit would keep the layout, and with it the memory. Hiding a group for a moment frees it.
      for (const g of skipped) g.style.display = 'none';
      root.offsetHeight;
      for (const g of skipped) g.style.display = '';
    } while (unmeasured.size && performance.now() < end);
    if (glide) shiftGlide(rect(inView).top - y);
    else if (pinned) realign();
    else {
      scrollBy(0, rect(inView).top - y);
      if (scrollY > 0) report(); // the position depends on the height of the page too
    }
    measureLater(10);
  }
  function remeasure(groups) {
    for (const g of groups) unmeasured.add(g);
    measureLater();
  }

  function splice(expected, start, removed, html, reveal) {
    if (blocks.length !== expected) return false;
    if (glide) { unpinIfScrolled(); finishGlide(); } // its target is one of the old blocks
    pinned = null;
    undrawn = [];
    const added = html.map(make);
    if (colors && removed) colors.replace(blocks.slice(start, start + removed), added);
    if (undrawn.length) takeDrawings(blocks.slice(start, start + removed), undrawn, removed ? 250 : 0);
    // Before the old ones go, because WebKit lays out a group that is new to the page twice.
    if (added.length) insert(added, blocks[start] || null);
    for (let i = start; i < start + removed; i++) {
      const group = blocks[i].parentNode;
      blocks[i].remove();
      unmeasured.add(group);
      if (!group.firstChild) { group.remove(); unmeasured.delete(group); }
    }
    if (removed === 1 && added.length === 1) blocks[start] = added[0];
    else blocks = blocks.slice(0, start).concat(added, blocks.slice(start + removed));
    diagramZoom.check();
    matches.forget();
    root.offsetHeight; // lay out now, so that the reply means the change is ready to show
    if (added.length) loosen([added[0].parentNode]); // its size may be the same as before
    measureLater();
    // An edit can cut a selection short, which is not the user selecting something.
    if (selected.length && selectionChanged() && !selected.length) reportSelection();
    colorCode();
    if (reveal && blocks[reveal[0]]) {
      const y = top(reveal[0], reveal[1]);
      if (y < scrollY || y > scrollY + innerHeight) scrollTo(0, y - innerHeight / 2);
    }
    return true;
  }

  // Waits until what is in the page has been drawn. A page hidden behind other windows never draws.
  const drawn = () => isHidden() ? null : new Promise(done => { requestAnimationFrame(done); setTimeout(done, 100); });

  // Distance from the top of the page to a point inside a block.
  function top(i, fraction) {
    if (i === 0 && fraction <= 0) return 0;
    if (i === blocks.length - 1 && fraction >= 1) return page.scrollHeight;
    const group = blocks[i].parentNode;
    const near = [group.previousSibling, group.nextSibling].filter(g => unmeasured.has(g));
    measure([group, ...near].filter(isSkipped)); // the others are laid out, and a huge block takes long to measure
    const r = rect(blocks[i]);
    return scrollY + r.top + fraction * r.height;
  }
  const maxScroll = () => page.scrollHeight - innerHeight;

  // See EditorView.syncLine for the rule that both panes follow.
  function scrollToBlock(expected, i, fraction, glides = false) {
    if (blocks.length !== expected || !blocks[i]) return false;
    pinned = [i, fraction];
    if (!glides || isHidden()) finishGlide();
    else if (!glide) {
      glide = { y: scrollY, speed: 0, time: performance.now() };
      page.style.overflowAnchor = 'none'; // WebKit would move the page when heights change, which looks like the user
      pinnedY = scrollY; // or it would seem that the user has scrolled since
      requestAnimationFrame(glideOn);
    }
    return true;
  }
  function pinnedTarget() {
    const y = top(...pinned); // may change the height of the page
    return y * maxScroll() / page.scrollHeight;
  }
  function moveTo(y) {
    scrollTo(0, y);
    pinnedY = scrollY;
  }

  // See Glide.swift. Looks the target up in every frame, because heights may change on the way.
  let glide = null;
  function glideOn(time) {
    if (!glide) return;
    unpinIfScrolled(); // the event for that may still be on its way
    if (!pinned || !blocks[pinned[0]]) { pinned = null; return finishGlide(); }
    let target;
    shiftGlide(shiftOfView(() => { target = pinnedTarget(); }));
    const k = __GLIDE_STIFFNESS__, limit = innerHeight;
    const seconds = Math.min(Math.max(time - glide.time, 0) / 1000, 0.05);
    const gap = Math.min(Math.max(glide.y - target, -limit), limit);
    const push = (glide.speed + k * gap) * seconds, decay = Math.exp(-k * seconds);
    glide.y = target + (gap + push) * decay;
    glide.speed = (glide.speed - k * push) * decay;
    glide.time = Math.max(time, glide.time);
    if (Math.abs(glide.y - target) < 0.5 && Math.abs(glide.speed) < 10) return finishGlide();
    moveTo(glide.y);
    requestAnimationFrame(glideOn);
  }
  // How far the text in view moves while something else changes heights.
  function shiftOfView(change) {
    const inView = blocks[blockAt(0)], y = rect(inView).top;
    change();
    return rect(inView).top - y;
  }
  function shiftGlide(distance) {
    if (Math.abs(distance) < 1) return;
    glide.y += distance;
    moveTo(glide.y);
  }
  function finishGlide() {
    glide = null;
    page.style.overflowAnchor = '';
    if (pinned && blocks[pinned[0]]) moveTo(pinnedTarget());
  }

  // The block at a distance from the top of the window. Looks inside a group only when the answer is there.
  function blockAt(y) {
    let lo = 0, hi = blocks.length - 1;
    while (lo < hi) {
      const mid = (lo + hi) >> 1, group = rect(blocks[mid].parentNode);
      const bottom = group.bottom <= y || group.top > y ? group.bottom : rect(blocks[mid]).bottom;
      if (bottom > y) hi = mid; else lo = mid + 1;
    }
    return lo;
  }

  function position() {
    const max = maxScroll();
    if (!blocks.length || max <= 0 || scrollY <= 0) return [0, 0];
    if (scrollY >= max - 1) return [blocks.length - 1, 1];
    const y = scrollY * page.scrollHeight / max - scrollY;
    const i = blockAt(y), r = rect(blocks[i]);
    return [i, r.height > 0 ? Math.min(Math.max((y - r.top) / r.height, 0), 1) : 0];
  }

  // Images change the height after layout. Hold the synced position until the user scrolls here.
  const unpinIfScrolled = () => { if (Math.abs(scrollY - pinnedY) > 1) pinned = null; };
  const realign = () => { if (pinned && !glide) finishGlide(); };
  // Only what the user could allow. WebKit reports these while it loads the images, so nothing has to look for them.
  let toldOfBlocked = false;
  document.addEventListener('securitypolicyviolation', e => {
    if (toldOfBlocked || !e.isTrusted || e.effectiveDirective !== 'img-src' || !e.blockedURI.startsWith('https:')) return;
    toldOfBlocked = true;
    webkit.messageHandlers.blocked.postMessage(null);
  });
  root.addEventListener('load', e => { remeasure([...root.children].filter(g => g.contains(e.target))); realign(); }, true);
  root.addEventListener('toggle', e => {
    remeasure([...root.children].filter(g => g.contains(e.target)));
    if (selected.length) showMatch(); // Find opens the <details> around a match, but too late to scroll there
    colorCode();
  }, true);
  // The theme and the user's own CSS, which come after the page's own style.
  function restyle(sheets) {
    for (const old of styles.splice(1)) old.remove();
    for (const text of sheets) {
      const style = createElement('style');
      style.nonce = styles[0].nonce;
      style.textContent = text;
      head.append(style);
      styles.push(style);
    }
    remeasure(root.children);
    realign();
    colorCode();
  }

  root.addEventListener('contentvisibilityautostatechange', colorCode, true); // a new group is skipped until WebKit has drawn once
  addEventListener('resize', () => { remeasure(root.children); realign(); colorCode(); });
  for (const e of ['wheel', 'mousedown', 'keydown']) addEventListener(e, () => { pinned = null; measureLater(); }, { passive: true });

  // Diagrams and formulas. The app draws them after the text is on screen (see Drawings.swift), nearest first, and
  // only once typing pauses. Until then, one that is being edited shows its last drawing. A place for one is
  // { kind, source, plain, box, shown, failed, isDone }: `plain` is the source as an element, `shown` the drawing.
  const diagramZoom = (__DIAGRAM_ZOOM__)(root, createElement);
  let undrawn = [], drawTimer = 0, drawing = null, quietUntil = 0;
  const places = new WeakMap(), sources = new WeakMap(); // by block; only for blocks that have any
  const isDark = matchMedia('(prefers-color-scheme: dark)');

  function findDrawings(e) {
    const found = [...e.querySelectorAll('pre[lang=mermaid], pre[lang=math], span.math')].filter(x => !x.querySelector('span.math'));
    if (!found.length) return;
    sources.set(e, e.innerHTML);
    places.set(e, found.map(plain => {
      const isBlock = plain.localName === 'pre';
      const kind = plain.lang === 'mermaid' ? 'diagram' : isBlock || plain.classList.contains('display') ? 'display' : 'inline';
      const box = createElement(isBlock ? 'div' : 'span');
      box.className = 'drawing ' + kind;
      plain.replaceWith(box);
      box.append(plain);
      return { kind, source: plain.textContent, plain, box };
    }));
    undrawn = undrawn.concat(places.get(e));
  }

  // Moves drawings from blocks that are about to go to those that replace them. Moving them keeps images loaded.
  function takeDrawings(oldBlocks, added, delay) {
    const old = oldBlocks.flatMap(b => places.get(b) ?? []), done = new Map();
    const key = p => p.kind + p.source;
    for (const p of old) if (p.isDone) done.has(key(p)) ? done.get(key(p)).push(p) : done.set(key(p), [p]);
    const taken = new Set();
    const left = added.filter(p => {
      const same = done.get(key(p))?.pop();
      if (!same) return true;
      taken.add(same);
      p.box.replaceWith(same.box);
      Object.assign(p, same);
      return false;
    });
    const spare = old.filter(p => !taken.has(p));
    if (left.length === spare.length) left.forEach((p, i) => {
      if (p.kind !== spare[i].kind || !(spare[i].shown || spare[i].failed)) return;
      p.shown = spare[i].shown;
      p.failed = spare[i].failed;
      fill(p);
    });
    if (left.length) drawLater(delay);
  }

  function fill(p) {
    p.box.classList.toggle('drawn', !!p.shown);
    if (p.shown) return p.box.replaceChildren(p.shown);
    p.box.replaceChildren(p.plain);
    if (!p.failed) return;
    const note = createElement('small');
    note.textContent = p.failed;
    p.box.append(note);
  }

  function drawLater(delay) {
    quietUntil = performance.now() + delay;
    clearTimeout(drawTimer);
    drawTimer = setTimeout(draw, delay);
  }
  function draw() { return drawing ??= drawAll().finally(() => { drawing = null; }); }
  async function drawAll() {
    await drawn();
    // A few at first, then more at a time, because the page is laid out after each round.
    for (let count = 24; performance.now() >= quietUntil; count = Math.min(count * 2, 400)) {
      const some = nextToDraw(count), dark = isDark.matches;
      if (!some.length) return;
      const made = await webkit.messageHandlers.draw.postMessage(some.map(p => [p.kind, p.source, dark])).catch(() => []);
      const ready = await Promise.all(some.map((p, i) => receive(p, made[i] ?? {})));
      keepPlace(() => some.forEach((p, i) => {
        if (p.kind === 'diagram' && dark !== isDark.matches) return; // drawn again
        [p.shown, p.failed] = ready[i];
        p.isDone = true;
        fill(p);
      }));
      diagramZoom.check();
      matches.forget();
      remeasure([...root.children].filter(g => some.some(p => g.contains(p.box))));
    }
  }
  // From the block at the top of the window down, then from the start.
  function nextToDraw(count) {
    const some = [], from = blocks.length ? blockAt(0) : 0;
    for (let i = 0; i < blocks.length; i++) {
      for (const p of places.get(blocks[(from + i) % blocks.length]) ?? []) if (!p.isDone && some.push(p) === count) return some;
    }
    return some;
  }
  async function allDrawn() {
    do {
      quietUntil = 0;
      await draw();
    } while (nextToDraw(1).length);
  }
  isDark.addEventListener('change', () => {
    for (const b of blocks) for (const p of places.get(b) ?? []) if (p.kind === 'diagram') p.isDone = false;
    if (blocks.some(b => places.has(b))) drawLater(0);
  });

  // [element, null] or [null, why not]. As an image, a diagram can run no scripts, load nothing and style nothing.
  async function receive(p, made) {
    try {
      if (made.svg) {
        const image = createElement('img');
        image.alt = made.label;
        image.width = Math.ceil(made.width);
        image.height = Math.ceil(made.height);
        image.src = 'data:image/svg+xml,' + encodeURIComponent(made.svg);
        await image.decode();
        diagramZoom.add(image);
        return [image, null];
      }
      if (made.math) return [copyMath(new DOMParser().parseFromString(made.math, 'text/xml').documentElement), null];
    } catch { }
    return [null, made.error || 'Can’t be drawn'];
  }

  // Builds a formula from what is known to be harmless in it. Styles are set one by one, because the content policy
  // rejects style attributes. Whatever it draws outside its box is cut off by the style sheet.
  const mathTags = new Set('math mrow mi mn mo ms mtext mspace mfrac msqrt mroot msub msup msubsup munder mover munderover mmultiscripts mprescripts none mtable mtr mtd mstyle mpadded mphantom menclose'.split(' '));
  const mathAttributes = new Set('display displaystyle scriptlevel mathvariant stretchy fence separator form lspace rspace symmetric minsize maxsize largeop movablelimits accent accentunder width height depth voffset linethickness notation mathcolor mathbackground mathsize columnalign rowspacing columnspacing'.split(' '));
  const mathStyles = /^(color|width|height|padding.*|border.*|margin-left|text-align|math-depth|font-weight|font-style|position|display|justify-content|left|right|bottom|transform)$/;
  function copyMath(from) {
    const to = createMath(from.localName);
    for (const { name, value } of from.attributes) {
      if (mathAttributes.has(name)) to.setAttribute(name, value);
      else if (name === 'class') to.setAttribute('class', value.split(' ').filter(c => /^(tml|wbk)-|^(upstrike|downstrike|sout)$/.test(c)).join(' '));
      else if (name === 'style') for (const part of value.split(';')) {
        const [property, ...rest] = part.split(':');
        if (mathStyles.test(property) && !/[(]|fixed/.test(rest.join(':').replace('scaleX(', ''))) to.style.setProperty(property, rest.join(':'));
      }
    }
    for (const child of from.childNodes) {
      if (child.nodeType === 3) to.append(child.data);
      else if (mathTags.has(child.localName)) to.append(copyMath(child));
    }
    return to;
  }

  // Changes heights without moving the text in view.
  function keepPlace(change) {
    if (!blocks.length) return change();
    unpinIfScrolled();
    const distance = shiftOfView(change);
    if (glide) shiftGlide(distance);
    else if (pinned) realign();
    else if (distance) scrollBy(0, distance);
  }

  __LINK_TIP__

  let queued = false;
  function report() {
    if (queued) return;
    queued = true;
    requestAnimationFrame(() => { queued = false; webkit.messageHandlers.scrolled.postMessage(position()); });
  }
  addEventListener('scroll', () => {
    unpinIfScrolled(); // by the scrollbar, which sends no mouse events
    report();
    colorCode();
  }, { passive: true });

  // Tells the app when the user or Find selects text. Selecting a match may also scroll to it.
  let selected = [];
  function selectionChanged() {
    const s = getSelection(), old = selected;
    selected = s.isCollapsed ? [] : [s.anchorNode, s.anchorOffset, s.focusNode, s.focusOffset];
    return selected.length !== old.length || selected.some((x, i) => x !== old[i]);
  }
  const reportSelection = () => webkit.messageHandlers.scrolled.postMessage(selected.length > 0);
  addEventListener('selectionchange', () => {
    if (!selectionChanged()) return;
    reportSelection();
    if (!selected.length) return;
    pinned = null;
    showMatch();
  }, true);
  // Find scrolls by the stated heights, so it can miss while those are guesses. Whatever the user selects by hand
  // is at least partly in view, so this leaves it alone.
  function showMatch() {
    const group = [...root.children].find(g => g.contains(selected[0]));
    if (!group) return;
    measure([group, group.previousSibling, group.nextSibling].filter(g => unmeasured.has(g) && isSkipped(g)));
    const r = getSelection().getRangeAt(0).getBoundingClientRect();
    if (r.height > 0 && (r.bottom <= 0 || r.top >= innerHeight)) scrollBy(0, r.top - innerHeight / 2);
  }

  __COPY_BUTTON__

  const matches = (__FIND_MATCHES__)(() => blocks);
  const asWritten = b => sources.get(b) ?? b.innerHTML; // before anything was drawn
  return {
    splice, restyle, drawn, countMatches: matches.count, scrollToBlock, position, allDrawn, closeZoom: diagramZoom.close, html: () => blocks.map(asWritten), clean: h => asWritten(make(h)),
    startColors: start => { if (!colors) { colors = start({ createElement, createFragment, rect, coded, blocksInView }); colors.look(); } },
    colorAll: () => colors?.all(blocks), // for paper
    inside: () => ({ root, blocks, places, createElement, createFragment }), // for selection.js
  };
})();
