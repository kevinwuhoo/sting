// What the Vim engine takes for a CodeMirror editor. Evaluates to a function that gets `host`, the functions of
// VimHost.swift, and returns the ones that VimEngine.swift calls. This is all there is between the engine and the app:
// only numbers, strings and booleans go across, `host` is not a global, and places in the text are UTF-16 offsets.
//
// `scanForBracket` and `hardWrap` come from cm_adapter.ts in the engine's repository (MIT, codemirror-vim-LICENSE.txt).
host => {
  'use strict';
  const global = globalThis;

  // MARK: The few names of a browser that the engine mentions

  const timers = new Map();
  let lastTimer = 0;
  global.window = global;
  global.setTimeout = (run, delay) => { timers.set(++lastTimer, run); host.startTimer(lastTimer, +delay || 0); return lastTimer; };
  global.clearTimeout = id => { if (timers.delete(id)) host.stopTimer(id); };
  global.navigator = { platform: 'MacIntel', clipboard: {
    writeText: text => host.writeClipboard(String(text)),
    readText: () => ({ then: use => { use(host.readClipboard()); } }), // answers at once
  } };

  // Enough of an element for the engine to describe its prompts with. Nothing shows these.
  class Element {
    constructor(tag) { this.tag = tag; this.children = []; this.style = {}; this.nodeType = 1; }
    appendChild(child) { this.children.push(child); return child; }
    setAttribute(name, value) { this[name] = value; }
    find(tag) {
      for (const child of this.children) {
        const found = child.tag === tag ? child : child.find?.(tag);
        if (found) return found;
      }
    }
    get textContent() { return this.children.map(child => child.children ? child.textContent : child.text).join(''); }
    set textContent(text) { this.children = [{ nodeType: 3, text: String(text) }]; }
  }
  global.document = { createElement: tag => new Element(tag), createTextNode: text => ({ nodeType: 3, text: String(text) }) };

  // MARK: Events

  const on = (target, type, handler) => { const all = target.handlers ??= {}; all[type] = (all[type] ?? []).concat(handler); };
  const off = (target, type, handler) => { const all = target.handlers; if (all?.[type]) all[type] = all[type].filter(h => h !== handler); };
  const fire = (handlers, ...args) => { if (handlers) for (const handler of handlers) handler(...args); };
  const signal = (target, type, ...args) => fire(target.handlers?.[type], ...args);

  function Pos(line, ch) { this.line = line; this.ch = ch; }

  class StringStream {
    constructor(string) { this.pos = this.start = 0; this.string = string; }
    eol() { return this.pos >= this.string.length; }
    sol() { return this.pos === 0; }
    peek() { return this.string.charAt(this.pos) || undefined; }
    next() { if (this.pos < this.string.length) return this.string.charAt(this.pos++); }
    eat(what) {
      const c = this.string.charAt(this.pos);
      if (c && (typeof what === 'string' ? c === what : what.test ? what.test(c) : what(c))) { this.pos++; return c; }
    }
    eatWhile(what) { const start = this.pos; while (this.eat(what)); return this.pos > start; }
    eatSpace() { return this.eatWhile(/[\s\u00a0]/); }
    skipToEnd() { this.pos = this.string.length; }
    skipTo(c) { const i = this.string.indexOf(c, this.pos); if (i > -1) { this.pos = i; return true; } }
    backUp(count) { this.pos -= count; }
    column() { return this.pos; }
    indentation() { return 0; }
    current() { return this.string.slice(this.start, this.pos); }
    match(pattern, consume, ignoresCase) {
      if (typeof pattern === 'string') {
        const text = this.string.substr(this.pos, pattern.length);
        if (ignoresCase ? text.toLowerCase() !== pattern.toLowerCase() : text !== pattern) return null;
        if (consume !== false) this.pos += pattern.length;
        return true;
      }
      const match = this.string.slice(this.pos).match(pattern);
      if (match && match.index > 0) return null;
      if (match && consume !== false) this.pos += match[0].length;
      return match;
    }
  }

  // MARK: The editor

  const wordChar = /[\p{Alphabetic}\p{Number}_]/u;

  // A place that moves along with the text around it. Its offset is null once that text is gone.
  class Marker {
    constructor(cm, offset, staysAfter) {
      this.cm = cm;
      this.id = ++cm.lastMark;
      this.offset = offset;
      this.staysAfter = staysAfter;
      cm.marks.set(this.id, this);
    }
    clear() { this.cm.marks.delete(this.id); }
    find() { return this.offset == null ? null : this.cm.posFromIndex(this.offset); }
    move(from, to, length) {
      const at = this.offset;
      if (at == null) return;
      if (at > from && at < to) this.offset = null;
      else if (at >= to && (at > from || this.staysAfter)) this.offset = at + length - (to - from);
    }
  }

  // One per source pane.
  class CodeMirror {
    constructor(id) {
      this.id = id;
      this.state = {};
      this.options = {};
      this.handlers = {};
      this.marks = new Map();
      this.lastMark = 0;
      this.curOp = null;
      this.sel = [{ a: 0, h: 0 }]; // where each selection starts and where its moving end is
      this.primary = 0;
      this.virtualSelection = null;
      this.lastEdit = 0;
      this.input = new Element('textarea'); // only for its handlers
      this.settings = { tabSize: 4, indentUnit: 4, indentWithTabs: false };
      this.version = 0;
      this.lineHandles = null;
      this.hasNewSelection = false;
      this.forget();
    }

    // The line looked at last, because most keys stay on one. Any change of the text drops it.
    forget() { this.line = -1; this.lineStart = 0; this.lineEnd = -1; this.lineText = null; this.count = -1; }
    lookAt(line) {
      if (line === this.line) return;
      this.lineStart = host.lineStart(line);
      this.lineEnd = host.lineEnd(line);
      this.lineText = null;
      this.line = line;
    }

    indexFromPos({ line, ch }) {
      if (line < 0) { line = 0; ch = 0; }
      if (line >= this.lineCount()) { line = this.lineCount() - 1; ch = Infinity; }
      this.lookAt(line);
      return Math.min(this.lineStart + Math.max(0, ch ?? Infinity), this.lineEnd);
    }
    posFromIndex(offset) {
      if (this.line === -1 || offset < this.lineStart || offset > this.lineEnd) this.lookAt(host.lineAt(offset));
      return new Pos(this.line, offset - this.lineStart);
    }
    clipPos(pos) { return this.posFromIndex(this.indexFromPos(pos)); }
    firstLine() { return 0; }
    lastLine() { return this.lineCount() - 1; }
    lineCount() { return this.count < 0 ? this.count = host.lineCount() : this.count; }
    getLine(line) {
      if (line < 0 || line >= this.lineCount()) return '';
      this.lookAt(line);
      return this.lineText ??= host.text(this.lineStart, this.lineEnd);
    }
    getRange(start, end) { return host.text(this.indexFromPos(start), this.indexFromPos(end)); }
    getValue() { return host.text(0, host.length()); }
    setValue(text) { this.replace(0, host.length(), text); this.select([{ a: 0, h: 0 }]); }

    // MARK: Selections. The text view gets them at the end of the operation.

    select(sel, primary = 0) {
      this.sel = sel;
      this.primary = primary;
      this.hasNewSelection = true;
      const op = this.curOp ??= {};
      op.cursorActivity = true;
      op.cursorActivityHandlers ??= this.handlers.cursorActivity;
      if (!op.depth && !op.isVimOp) this.finish();
    }
    getCursor(which) {
      const { a, h } = this.sel[this.primary];
      return this.posFromIndex(!which || which === 'head' ? h : which === 'anchor' ? a : which === 'start' ? Math.min(a, h) : Math.max(a, h));
    }
    setCursor(line, ch) {
      const at = this.indexFromPos(typeof line === 'object' ? line : new Pos(line, ch || 0));
      this.select([{ a: at, h: at }]);
    }
    setSelection(anchor, head) { this.setSelections([{ anchor, head: head || anchor }], 0); }
    setSelections(all, primary) {
      const sel = all.map(({ anchor, head }) => ({ a: this.indexFromPos(anchor), h: this.indexFromPos(head) }));
      const merged = this.withoutCopies(sel);
      this.select(merged, Math.min(primary || 0, merged.length - 1));
    }
    withoutCopies(sel) {
      if (sel.length < 2) return sel;
      const seen = new Set();
      return sel.filter(({ a, h }) => { const key = a + ',' + h; return !seen.has(key) && seen.add(key); })
        .sort((x, y) => Math.min(x.a, x.h) - Math.min(y.a, y.h));
    }
    listSelections() { return this.sel.map(({ a, h }) => ({ anchor: this.posFromIndex(a), head: this.posFromIndex(h) })); }
    getSelections() { return this.sel.map(({ a, h }) => a === h ? '' : host.text(Math.min(a, h), Math.max(a, h))); }
    getSelection() { return this.getSelections().join('\n'); }
    somethingSelected() { return this.sel.some(({ a, h }) => a !== h); }
    isInMultiSelectMode() { return this.sel.length > 1; }
    virtualSelectionMode() { return !!this.virtualSelection; }
    forEachSelection(act) {
      const all = this.virtualSelection = this.sel.slice();
      for (let i = 0; i < all.length; i++) {
        this.select([all[i]]);
        act();
        all[i] = this.sel[0];
      }
      this.virtualSelection = null;
      this.select(this.withoutCopies(all));
    }

    // MARK: Text

    replace(from, to, text) {
      if (from === to && !text) return;
      if (from > to) [from, to] = [to, from];
      if (text.includes('\r')) text = text.replace(/\r\n?/g, '\n'); // memory always holds LF
      if (!host.replace(from, to, text)) return; // the document may not be changed
      this.noteChange(from, to, text.length, text);
      if (!this.curOp.depth && !this.curOp.isVimOp) this.finish();
    }
    // The text has changed: through the engine, undo, or the user's typing. Without `origin` the engine may repeat it.
    noteChange(from, to, length, text, origin) {
      this.version++;
      this.forget();
      for (const mark of this.marks.values()) mark.move(from, to, length);
      const delta = length - (to - from), move = at => at < from ? at : at >= to ? at + delta : from + length;
      for (const sel of [this.sel, this.virtualSelection ?? []]) for (const s of sel) { s.a = move(s.a); s.h = move(s.h); }
      for (const handle of this.lineHandles ?? []) {
        if (handle.at == null) continue;
        const isGone = handle.at > from && handle.at < to || handle.at === 0 && from === 0 && to > 0 && length === 0;
        if (isGone) handle.at = null;
        else if (handle.at >= to && (handle.at > from || length)) handle.at += delta;
      }
      this.hasNewSelection = true;
      this.lastEdit = from + length;
      const op = this.curOp ??= {}, handlers = this.handlers.change;
      if (!handlers?.length) return;
      const change = { text: (text ?? '').split('\n'), origin };
      op.lastChange = op.lastChange ? op.lastChange.next = change : op.change = change;
      op.changeHandlers ??= handlers;
    }
    replaceRange(text, start, end) { const from = this.indexFromPos(start); this.replace(from, end ? this.indexFromPos(end) : from, text); }
    replaceSelection(text) { this.replaceSelections(this.sel.map(() => text)); }
    replaceSelections(texts) {
      this.operation(() => {
        for (let i = this.sel.length - 1; i >= 0; i--) {
          const { a, h } = this.sel[i], from = Math.min(a, h), text = texts[i] || '';
          this.replace(from, Math.max(a, h), text);
          this.sel[i] = { a: from + text.length, h: from + text.length };
        }
        this.select(this.sel, this.primary);
      });
    }
    overWriteSelection(text) {
      const length = host.length();
      for (const s of this.sel) if (s.a === s.h && s.h < length && host.text(s.h, s.h + 1) !== '\n') s.h++;
      this.replaceSelection(text);
    }
    // One step of Backspace or Delete, which leaves no half of a character.
    deleteBy(step) {
      this.operation(() => {
        const length = host.length();
        if (!this.somethingSelected()) for (const s of this.sel) {
          s.h = Math.max(0, Math.min(length, s.h + step));
          if (s.h > 0 && s.h < length && /[\udc00-\udfff]/.test(host.text(s.h, s.h + 1)) && /[\ud800-\udbff]/.test(host.text(s.h - 1, s.h))) s.h += step;
        }
        this.replaceSelection('');
      });
    }
    getLastEditEnd() { return this.posFromIndex(Math.min(this.lastEdit, host.length())); }
    setBookmark(pos, options) { return new Marker(this, this.indexFromPos(pos), !!options?.insertLeft); }
    getLineHandle(line) { const handle = { at: host.lineStart(line) }; (this.lineHandles ??= []).push(handle); return handle; }
    getLineNumber({ at }) { if (at == null) return null; const { line, ch } = this.posFromIndex(at); return ch ? null : line; }
    releaseLineHandles() { this.lineHandles = null; }

    // MARK: Operations. Handlers and the selection wait for the end of the outermost one.

    operation(act) {
      const op = this.curOp ??= {};
      op.depth = (op.depth || 0) + 1;
      try { return act(); } finally { if (this.curOp && !--this.curOp.depth) this.finish(); }
    }
    finish() {
      const op = this.curOp;
      let shows = false;
      if (op) {
        if (op.change) fire(op.changeHandlers, this, op.change);
        if (op.cursorActivity) { fire(op.cursorActivityHandlers, this); shows = op.isVimOp; }
        this.curOp = null;
      }
      this.handOver();
      if (shows) host.show(this.shownCursor());
    }
    handOver() {
      if (!this.hasNewSelection) return;
      this.hasNewSelection = false;
      if (this.sel.length === 1) host.select(this.sel[0].a, this.sel[0].h);
      else host.selectMany(this.sel.map(({ a, h }) => a + ',' + h).join(' '));
    }
    // Where the user sees the cursor. In visual mode the selection ends after it.
    shownCursor() {
      const vim = this.state.vim, { h } = this.sel[this.primary] ?? this.sel[0];
      return vim?.visualMode && vim.sel?.head ? this.indexFromPos(vim.sel.head) : h;
    }

    // MARK: Search and marks on the matches

    getSearchCursor(query, pos) { return new SearchCursor(this, query, this.indexFromPos(pos)); }
    addOverlay({ query }) { this.marked = new RegExp(query.source, query.flags.replace('g', '') + 'g'); host.markMatches(true); }
    removeOverlay() { if (this.marked) { this.marked = null; host.markMatches(false); } }

    // MARK: Places on the screen

    charCoords(pos) { const at = this.indexFromPos(pos); return { left: host.left(at), top: host.top(at), bottom: host.bottom(at) }; }
    coordsChar({ left, top }) { return this.posFromIndex(host.offsetAt(left, top)); }
    findPosV(pos, amount, unit, goal) {
      const from = this.indexFromPos(pos), length = host.length();
      const to = this.posFromIndex(host.moveVertically(from, Math.round(amount), unit === 'page', goal ?? -1));
      if (amount < 0 && !to.line && !to.ch && goal !== 0 && !pos.line && pos.ch || amount > 0 && this.indexFromPos(to) === length && to.ch !== goal && pos.line === to.line) to.hitSide = true;
      return to;
    }
    getScrollInfo() { return { left: 0, top: host.scrollTop(), height: host.textHeight(), width: host.viewWidth(), clientHeight: host.viewHeight(), clientWidth: host.viewWidth() }; }
    scrollTo(_, y) { if (y != null) host.scrollTo(y); }
    scrollIntoView(pos) {
      if (pos && this.curOp && this.state.vim?.exMode) return; // once per match of :s
      host.show(pos ? this.indexFromPos(pos) : this.shownCursor());
    }
    defaultTextHeight() { return host.rowHeight(); }
    refresh() {}

    // MARK: Editing commands

    eachSelectedLine(act) {
      this.operation(() => {
        const seen = new Set();
        for (const { anchor, head } of this.listSelections()) {
          const [first, last] = anchor.line <= head.line ? [anchor, head] : [head, anchor];
          for (let line = first.line; line <= (last.line > first.line && !last.ch ? last.line - 1 : last.line); line++) {
            if (!seen.has(line)) { seen.add(line); act(line); }
          }
        }
      });
    }
    indentMore() {
      const unit = this.settings.indentWithTabs ? '\t' : ' '.repeat(this.settings.indentUnit);
      this.eachSelectedLine(line => { if (this.getLine(line)) this.replaceRange(unit, new Pos(line, 0)); });
    }
    indentLess() {
      const unit = new RegExp('^(\t| {1,' + this.settings.indentUnit + '})');
      this.eachSelectedLine(line => { const head = unit.exec(this.getLine(line)); if (head) this.replaceRange('', new Pos(line, 0), new Pos(line, head[0].length)); });
    }
    indentLine(_, more) { if (more) this.indentMore(); else this.indentLess(); }
    execCommand(name) {
      if (CodeMirror.commands[name]) return CodeMirror.commands[name](this);
      const at = this.indexFromPos(this.getCursor());
      if (name === 'goLineLeft') this.setCursor(this.posFromIndex(host.rowEdge(at, false)));
      else if (name === 'goLineRight') this.setCursor(this.posFromIndex(host.rowEdge(at, true)));
    }
    moveH(step) { const { line, ch } = this.getCursor(); this.setCursor(line, ch + step); }
    hardWrap(options) { return hardWrap(this, options); }
    scanForBracket(pos, dir, style, config) { return scanForBracket(this, pos, dir, style, config); }
    findMatchingBracket(pos) {
      const ch = this.getLine(pos.line).charAt(pos.ch), dir = { '(': 1, '[': 1, '{': 1, ')': -1, ']': -1, '}': -1 }[ch];
      if (!dir) return { to: undefined };
      const found = scanForBracket(this, new Pos(pos.line, dir > 0 ? pos.ch + 1 : pos.ch), dir, null, { bracketRegex: '()'.includes(ch) ? /[()]/ : '[]'.includes(ch) ? /[[\]]/ : /[{}]/ });
      return { to: found ? found.pos : undefined };
    }
    getTokenTypeAt() { return ''; }
    foldCode() {}
    getMode() { return { name: this.settings.mode }; }
    getOption(name) {
      switch (name) {
        case 'firstLineNumber': return 1;
        case 'readOnly': return host.isReadOnly();
        case 'textwidth': return this.state.textwidth;
        case 'keyMap': return this.state.keyMap || 'vim';
        default: return this.settings[name];
      }
    }
    setOption(name, value) { if (name === 'keyMap' || name === 'textwidth') this.state[name] = value; else this.settings[name] = value; }
    toggleOverwrite(isOn) { this.state.overwrite = isOn; }
    getInputField() { return this.input; }
    getWrapperElement() { return this.input; }
    focus() {}
    blur() {}
    on(type, handler) { on(this, type, handler); }
    off(type, handler) { off(this, type, handler); }
    signal(type, event) { signal(this, type, event); }

    // MARK: The line for : and /, and messages

    openDialog(template, callback, options = {}) {
      this.closeMessage?.();
      this.closeMessage = null;
      const input = template.find('input'), text = template.textContent;
      if (!input) { // "recording @q", until the recording ends
        this.message = template;
        host.status(text);
        return () => { if (this.message === template) this.message = null; host.status(''); };
      }
      const prompt = { input, callback, options };
      prompt.close = value => {
        if (typeof value === 'string') { input.value = value; host.setPrompt(value); return; }
        if (this.state.dialog !== prompt) return;
        this.state.dialog = null;
        host.closePrompt();
        options.onClose?.(prompt);
      };
      input.value = options.value || '';
      this.state.dialog = prompt;
      // Without a callback it is a question that single keys answer.
      if (callback) host.openPrompt(text.charAt(0), input.value); else host.ask(text);
      return prompt.close;
    }
    openNotification(template) {
      const close = () => { if (this.message === template) { this.message = null; host.say(''); } };
      this.message = template;
      this.closeMessage = close;
      host.say(template.textContent.slice(0, 20000));
      return close;
    }
    // A key that the line itself has no use for. Letters go there first and come here as `promptChanged`.
    promptKey(name) {
      const prompt = this.state.dialog, { input, options } = prompt, event = keyEvent(name);
      event.target = input;
      if (!options.onKeyDown?.(event, input.value, prompt.close)) {
        if (name === '<CR>') { prompt.callback?.(input.value); prompt.close(); return; }
        if (name === '<Esc>') { prompt.close(); return; }
      }
      if (this.state.dialog === prompt) options.onKeyUp?.(event, input.value, prompt.close);
    }
  }

  const keyNames = { CR: 'Enter', Esc: 'Escape', BS: 'Backspace', Up: 'ArrowUp', Down: 'ArrowDown', Left: 'ArrowLeft', Right: 'ArrowRight', Del: 'Delete', Space: ' ' };
  // The browser's event for one of Vim's names, such as `<C-u>`.
  function keyEvent(name) {
    const parts = name.length > 1 && /^<((?:[CSAM]-)*)(.+)>$/.exec(name), mods = parts ? parts[1] : '', event = { isStopped: false };
    return Object.assign(event, {
      key: parts ? keyNames[parts[2]] || parts[2] : name,
      ctrlKey: mods.includes('C-'), altKey: mods.includes('A-'), metaKey: mods.includes('M-'), shiftKey: mods.includes('S-'),
      preventDefault() { event.isStopped = true; }, stopPropagation() { event.isStopped = true; },
    });
  }

  // MARK: Search
  // Plain words go to the app, which is faster. Anything else runs as a regular expression over some whole lines at a time.

  const pieceSize = 1 << 16;
  class SearchCursor {
    constructor(cm, query, at) {
      this.cm = cm;
      this.at = at;
      this.last = null;
      this.isEmpty = false;
      this.start = -1;
      const source = query.source, isPlain = /^(?:[^\\^$.*+?()[\]{}|]|\\[^\w\s])+$/.test(source) && !/[^\x00-\x7f]/.test(source);
      this.word = isPlain ? source.replace(/\\(.)/g, '$1') : null;
      this.ignoresCase = query.ignoreCase;
      this.spansLines = /\\[sWDnr]|\n|\[\^|\(\?<?[!=]/.test(source);
      if (this.word == null) this.regex = new RegExp(source, query.flags.replace('g', '') + 'g');
    }
    findNext() { return this.find(false); }
    findPrevious() { return this.find(true); }
    find(isBackward) {
      const last = this.last;
      const found = isBackward ? this.before(last ? (this.isEmpty ? last.to - 1 : last.from) : this.at)
        : this.after(last ? (this.isEmpty ? last.to + 1 : last.to) : this.at);
      this.last = found;
      this.isEmpty = !!found && found.from === found.to;
      this.fromPos = this.toPos = null;
      return found && found.match;
    }
    hit(from, match) { return { from, to: from + match[0].length, match }; }
    findWord(from, isBackward) {
      const at = host.find(this.word, from, isBackward, this.ignoresCase);
      return at < 0 ? null : this.hit(at, [host.text(at, at + this.word.length)]);
    }
    // Whole lines, from the one that holds `from`.
    load(from, size) {
      const length = host.length();
      this.start = host.lineStart(host.lineAt(from));
      this.end = host.lineEnd(host.lineAt(Math.max(from, Math.min(length, this.start + size))));
      this.text = host.text(this.start, this.end);
      this.version = this.cm.version;
    }
    after(from) {
      const length = host.length();
      if (from > length) return null;
      if (this.word != null) return this.findWord(from, false);
      let size = this.spansLines ? pieceSize * 4 : pieceSize;
      if (this.start < 0 || this.version !== this.cm.version || from < this.start || from > this.end) this.load(from, size);
      for (;;) {
        this.regex.lastIndex = from - this.start;
        const match = this.regex.exec(this.text);
        // One that comes near the end of the piece might go on after it.
        if (match && this.spansLines && this.end < length && match.index + match[0].length > this.text.length - 1000) {
          size *= 4;
          this.load(from, size);
          continue;
        }
        if (match) return this.hit(this.start + match.index, match);
        if (this.end >= length) return null;
        from = this.spansLines ? Math.max(from + 1, this.end - 1000) : this.end + 1;
        this.load(from, size);
      }
    }
    before(to) {
      if (to < 0) return null;
      if (this.word != null) return this.findWord(to, true);
      for (let end = to; ;) {
        const start = host.lineStart(host.lineAt(Math.max(0, end - pieceSize))), text = host.text(start, end);
        let best = null, match;
        this.regex.lastIndex = 0;
        while ((match = this.regex.exec(text))) {
          if (match[0].length || !best || best.index + best[0].length < match.index) best = match;
          if (!match[0].length) this.regex.lastIndex++;
        }
        if (best) { this.start = -1; return this.hit(start + best.index, best); }
        if (start === 0) return null;
        end = start - 1;
      }
    }
    from() { return this.last ? this.fromPos ??= this.cm.posFromIndex(this.last.from) : undefined; }
    to() { return this.last ? this.toPos ??= this.cm.posFromIndex(this.last.to) : undefined; }
    replace(text) {
      const last = this.last;
      if (!last) return;
      const delta = text.length - (last.to - last.from), isCurrent = this.version === this.cm.version && this.word == null;
      this.cm.replace(last.from, last.to, text);
      last.to = last.from + text.length;
      this.toPos = null;
      if (isCurrent) { this.start += delta; this.end += delta; this.version = this.cm.version; } // what follows has only moved
    }
    get match() { return this.last && this.last.match; }
  }

  // MARK: From cm_adapter.ts

  const matching = { '(': ')>', ')': '(<', '[': ']>', ']': '[<', '{': '}>', '}': '{<', '<': '>>', '>': '<<' };
  function scanForBracket(cm, where, dir, style, config) {
    const maxLength = config?.maxScanLineLength || 10000, maxLines = config?.maxScanLines || 1000, stack = [];
    const regex = config?.bracketRegex || /[(){}[\]]/;
    const endLine = dir > 0 ? Math.min(where.line + maxLines, cm.lastLine() + 1) : Math.max(cm.firstLine() - 1, where.line - maxLines);
    let lineNo;
    for (lineNo = where.line; lineNo !== endLine; lineNo += dir) {
      const line = cm.getLine(lineNo);
      if (!line || line.length > maxLength) continue;
      let pos = dir > 0 ? 0 : line.length - 1;
      const end = dir > 0 ? line.length : -1;
      if (lineNo === where.line) pos = where.ch - (dir < 0 ? 1 : 0);
      for (; pos !== end; pos += dir) {
        const ch = line.charAt(pos);
        if (!regex.test(ch)) continue;
        const match = matching[ch];
        if (match && (match.charAt(1) === '>') === (dir > 0)) stack.push(ch);
        else if (!stack.length) return { pos: new Pos(lineNo, pos), ch };
        else stack.pop();
      }
    }
    return lineNo - dir === (dir > 0 ? cm.lastLine() : cm.firstLine()) ? false : null;
  }

  function findSpace(line, max, min) {
    if (line.length < max) return;
    const before = /(?:(\s+)|(\s+)(\S+))$/.exec(line.slice(0, max)), after = /^(?:(\s+)|(\S+)(\s+))/.exec(line.slice(max));
    let start = 0, end = 0;
    if (before && !before[2]) { start = max - before[1].length; end = max; }
    if (after && !after[2]) { if (!start) start = max; end = max + after[1].length; }
    if (start) return { start, end };
    if (before && before[2] && before.index > min) return { start: before.index, end: before.index + before[2].length };
    if (after && after[2]) { start = max + after[2].length; return { start, end: start + after[3].length }; }
  }
  function hardWrap(cm, options) {
    const max = options.column || cm.getOption('textwidth') || 80, allowMerge = options.allowMerge !== false;
    let row = Math.min(options.from, options.to), endRow = Math.max(options.from, options.to);
    while (row <= endRow) {
      const line = cm.getLine(row);
      if (line.length > max) {
        const space = findSpace(line, max, 5);
        if (space) cm.replaceRange('\n' + /^\s*/.exec(line)[0], new Pos(row, space.start), new Pos(row, space.end));
        endRow++;
      } else if (allowMerge && /\S/.test(line) && row !== endRow) {
        const next = cm.getLine(row + 1);
        if (next && /\S/.test(next)) {
          const head = line.replace(/\s+$/, ''), tail = next.replace(/^\s+/, ''), merged = head + ' ' + tail, space = findSpace(merged, max, 5);
          if (space && space.start > head.length || merged.length < max) {
            cm.replaceRange(' ', new Pos(row, head.length), new Pos(row + 1, next.length - tail.length));
            row--;
            endRow--;
          } else if (head.length < line.length) cm.replaceRange('', new Pos(row, head.length), new Pos(row, line.length));
        }
      }
      row++;
    }
    return row;
  }

  // MARK: What the engine calls on the class

  // The changes come as "from,length before,length after", in the order they were made.
  function goBack(cm, isRedo) {
    const changes = host.undo(isRedo);
    if (!changes) return;
    let first = Infinity;
    for (const change of changes.split(' ')) {
      const [from, before, after] = change.split(',').map(Number);
      cm.noteChange(from, from + before, after, null, 'undo');
      first = Math.min(first, from);
    }
    cm.select([{ a: first, h: first }]);
  }
  Object.assign(CodeMirror, {
    Pos, StringStream, isMac: true, on, off, signal,
    isWordChar: c => wordChar.test(c),
    addClass() {}, rmClass() {},
    e_preventDefault: event => event.preventDefault(),
    e_stop: event => { event?.stopPropagation?.(); event?.preventDefault?.(); },
    findMatchingTag: () => null, findEnclosingTag() {},
    commands: {
      undo: cm => goBack(cm, false),
      redo: cm => goBack(cm, true),
      newlineAndIndent: cm => { const { line, ch } = cm.getCursor('start'); cm.replaceSelection('\n' + /^[ \t]*/.exec(cm.getLine(line).slice(0, ch))[0]); },
      indentAuto() {}, toggleLineComment() {},
      cursorCharLeft: cm => cm.moveH(-1),
      save: () => host.save(),
    },
    keys: {
      Left: cm => cm.moveH(-1), Right: cm => cm.moveH(1),
      Up: cm => { const { line, ch } = cm.getCursor(); cm.setCursor(line - 1, ch); }, Down: cm => { const { line, ch } = cm.getCursor(); cm.setCursor(line + 1, ch); },
      Backspace: cm => cm.deleteBy(-1), Delete: cm => cm.deleteBy(1),
    },
    lookupKey: (name, _, act) => { const run = CodeMirror.keys[name.replace(/^Arrow/, '')]; if (run) act(run); },
  });

  // MARK: What the app calls

  let Vim, usesMappings = false;
  const panes = new Map();

  // The general pasteboard. The engine keeps a copy of its own for `+`, which would not know what other apps put there.
  const clipboard = {
    lines: '', isBlock: false, insertModeChanges: [], searchQueries: [],
    setText(text = '', isLinewise = false, isBlockwise = false) { this.lines = isLinewise ? text : ''; this.isBlock = isBlockwise; this.block = text; host.writeClipboard(text); },
    pushText(text, isLinewise) { this.setText(this.toString() + (isLinewise && !this.linewise ? '\n' : '') + text, isLinewise || this.linewise); },
    pushInsertModeChanges() {}, pushSearchQuery() {}, clear() {},
    toString: () => host.readClipboard(),
    get keyBuffer() { return [this.toString()]; },
    get linewise() { return this.lines !== '' && this.lines === this.toString(); },
    get blockwise() { return this.isBlock && this.block === this.toString(); },
  };
  function shareClipboard() {
    const controller = Vim.getRegisterController(), { registers } = controller;
    registers['+'] = clipboard;
    if (!registers['*']) Vim.defineRegister('*', clipboard);
  }

  function limitExCommands() {
    const say = (cm, text) => cm.openNotification(Object.assign(new Element('div'), { textContent: text }));
    const refuse = name => cm => say(cm, ':' + name + ' is not available in Sting');
    for (const [name, prefix] of [['colorscheme', 'colo'], ['map'], ['imap', 'im'], ['nmap', 'nm'], ['vmap', 'vm'], ['omap', 'om'], ['noremap', 'no'], ['nnoremap', 'nn'],
      ['vnoremap', 'vn'], ['inoremap', 'ino'], ['onoremap', 'ono'], ['unmap'], ['mapclear', 'mapc'], ['nmapclear', 'nmapc'], ['vmapclear', 'vmapc'], ['imapclear', 'imapc'], ['omapclear', 'omapc']]) {
      if (!usesMappings) Vim.defineEx(name, prefix, refuse(name));
    }
    // No file name: these are about this document only.
    for (const [name, prefix, act] of [['write', 'w', cm => CodeMirror.commands.save(cm)], ['quit', 'q', () => host.close()], ['wq', 'wq', () => host.saveAndClose()], ['xit', 'x', () => host.saveAndClose()]]) {
      Vim.defineEx(name, prefix, (cm, params) => {
        const rest = (params.argString ?? '').trim();
        // Sting saves by itself, also on closing, so this could not keep what Vim promises.
        if (name === 'quit' && rest === '!') say(cm, 'Sting saves as you work. Choose File > Revert to Saved to go back.');
        else if (rest === '' || rest === '!') act(cm);
        else refuse(name + ' with a file name')(cm);
      });
    }
  }

  // Each window has a jump list of its own, as in Vim. The rest of the engine's state is for all of them.
  let current = null;
  function activate(cm) {
    if (current === cm) return;
    current = cm;
    const all = Vim.getVimGlobalState_();
    if (cm.jumpList) all.jumpList = cm.jumpList; else cm.jumpList = all.jumpList;
  }
  function newJumpList() {
    const before = Vim.getVimGlobalState_();
    Vim.resetVimGlobalState_(); // the only way to get one
    const after = Vim.getVimGlobalState_(), jumpList = after.jumpList;
    if (panes.size) Object.assign(after, before);
    return jumpList;
  }

  // Bit 0: the key is done with. Bit 1: insert mode waits for another key. Bit 2: typing has to come here.
  function answer(cm, isDone) {
    const vim = cm.state.vim;
    host.showCursor(cm.shownCursor());
    host.showKeys(vim.insertMode ? '' : vim.status || '');
    return (isDone ? 1 : 0) + (vim.insertMode && (vim.inputState.keyBuffer.length || vim.expectLiteralNext) ? 2 : 0)
      + (vim.insertMode && (cm.sel.length > 1 || cm.state.overwrite) ? 4 : 0);
  }
  // Minus one: it is still what this handed over.
  function takeSelection(cm, anchor, head) {
    const [first] = cm.sel;
    if (anchor < 0 || cm.sel.length === 1 && first.a === anchor && first.h === head) return;
    cm.sel = [{ a: anchor, h: head }];
    cm.primary = 0;
    cm.curOp = null;
    signal(cm, 'cursorActivity', cm);
  }

  // The engine takes text for a completed pair, `()` with the caret inside, by how far the end of the insert is after the
  // caret in its line. By the time it hears of the pair the line can be another, so this shows it only the text of the pair.
  function asItWas(cm, from, text, caret, act) {
    const vim = cm.state.vim, end = vim?.insertEnd;
    if (!end || text == null || text.length < 2) return act();
    const at = caret - from, last = text.indexOf('\n', at);
    cm.line = -2;
    cm.lineStart = from + (at > 0 ? text.lastIndexOf('\n', at - 1) + 1 : 0);
    cm.lineEnd = from + (last < 0 ? text.length : last);
    if (end.offset < cm.lineStart || end.offset > cm.lineEnd) vim.insertEnd = undefined;
    act();
    vim.insertEnd = end;
    cm.forget();
  }

  const app = {
    start(allowsMappings) {
      usesMappings = allowsMappings;
      Vim = CodeMirror.Vim = initVim(CodeMirror);
      Vim.suppressErrorLogging = true;
      shareClipboard();
      limitExCommands();
    },
    open(id) {
      const cm = new CodeMirror(id);
      cm.jumpList = newJumpList();
      shareClipboard();
      panes.set(id, cm);
      cm.on('vim-mode-change', ({ mode, subMode }) => host.mode(mode, subMode || ''));
      cm.on('vim-command-done', () => { if (cm.state.vim) cm.state.vim.status = ''; });
      Vim.enterVimMode(cm);
    },
    close(id) {
      const cm = panes.get(id);
      if (current === cm) current = null;
      if (cm?.message) Vim.getVimGlobalState_().macroModeState.exitMacroRecordMode(); // it was recording here
      panes.delete(id);
    },
    key(id, name, anchor, head) {
      const cm = panes.get(id);
      activate(cm);
      takeSelection(cm, anchor, head);
      if (cm.state.dialog) { cm.promptKey(name); return answer(cm, true); }
      const vim = cm.before = cm.state.vim;
      vim.status = (vim.status || '') + name;
      const isDone = Vim.multiSelectHandleKey(cm, name, 'user'), now = Vim.maybeInitVimState_(cm);
      if (!isDone && now.insertMode && (cm.sel.length > 1 || cm.state.overwrite)) { // the insert of a block, and replace mode
        if (name === '<BS>') {
          signal(cm.input, 'keydown', keyEvent(name));
          if (cm.state.overwrite) cm.moveH(-1); else cm.deleteBy(-1);
          return answer(cm, true);
        }
        const text = { '<CR>': '\n', '<Space>': ' ', '<Tab>': '\t' }[name] ?? name;
        if (text.length === 1 || !/^<.+>$/.test(text)) {
          if (cm.state.overwrite) cm.overWriteSelection(text); else cm.replaceSelection(text);
          return answer(cm, true);
        }
      }
      if (isDone) signal(cm, 'vim-keypress', name);
      return answer(cm, isDone);
    },
    // Edit > Undo and Redo.
    undo(id, isRedo) {
      const cm = panes.get(id);
      activate(cm);
      if (cm.state.vim.visualMode) Vim.exitVisualMode(cm, false);
      cm.operation(() => {
        goBack(cm, isRedo);
        const { line, ch } = cm.getCursor('start');
        cm.setCursor(line, Math.max(0, Math.min(ch, cm.getLine(line).length - 1)));
      });
      answer(cm, true);
    },
    // The user has selected something with the mouse.
    selected(id, anchor, head) { const cm = panes.get(id); activate(cm); takeSelection(cm, anchor, head); answer(cm, true); },
    // What the text view did by itself since the last call. 0: `text` was typed. 1: a key deleted from `from` to `to`,
    // starting at `caret`. 2: the caret has moved. 3: anything else has changed, which is not for repeating.
    // 4: `text` was typed as part of the change before.
    typed(id, kind, from, to, length, text, caret) {
      const cm = panes.get(id);
      activate(cm);
      const note = (from, to, length, text, caret, origin) => {
        cm.curOp = null;
        cm.sel = [{ a: to, h: to }];
        cm.noteChange(from, to, length, text, origin);
        cm.sel = [{ a: caret, h: caret }];
        const op = cm.curOp;
        cm.curOp = null;
        if (op.change) asItWas(cm, from, text, caret, () => fire(op.changeHandlers, cm, op.change));
        if (origin === undefined || cm.state.vim?.insertMode) signal(cm, 'cursorActivity', cm);
      };
      if (kind === 0) {
        // Letters in a row count as one change, unless the engine would take that for a pair that was completed.
        const end = cm.state.vim.insertEnd?.offset, isPair = caret !== from + text.length;
        if (isPair || text.length < 2 || end == null || end <= from) note(from, to, text.length, text, caret);
        else for (let i = 0; i < text.length; i++) note(from + i, i ? from + i : to, 1, text[i], from + i + 1);
      } else if (kind === 1) {
        for (const [name, count] of [['<BS>', caret - from], ['<Del>', to - caret]]) {
          // Two units are one character more often than not.
          for (let i = 0; i < (count === 2 ? 1 : count); i++) signal(cm.input, 'keydown', keyEvent(name));
        }
        note(from, to, 0, '', from);
      } else if (kind === 2) {
        cm.sel = [{ a: from, h: from }];
        signal(cm, 'cursorActivity', cm);
      } else if (kind === 3) {
        cm.curOp = null;
        cm.noteChange(from, to, length, null, 'app');
        cm.curOp = null;
      } else {
        cm.sel = [{ a: caret, h: caret }];
        fire(cm.handlers.change, cm, { text: text.split('\n') });
        signal(cm, 'cursorActivity', cm);
      }
      cm.hasNewSelection = false;
    },
    promptChanged(id, value) { const prompt = panes.get(id).state.dialog; if (prompt) prompt.input.value = value; },
    // After a pause in typing, because this is what searches.
    promptPaused(id) {
      const cm = panes.get(id), prompt = cm.state.dialog;
      activate(cm);
      prompt?.options.onKeyUp?.(keyEvent('x'), prompt.input.value, prompt.close);
    },
    timer(id, timer) { const run = timers.get(timer); timers.delete(timer); const cm = panes.get(id); if (cm) { activate(cm); run?.(); } },
    // The matches in some whole lines, as "from,to from,to".
    matches(id, from, to) {
      const { marked } = panes.get(id), found = [];
      if (!marked) return '';
      const text = host.text(from, to);
      marked.lastIndex = 0;
      for (let match; found.length < 2000 && (match = marked.exec(text));) {
        if (match[0]) found.push((from + match.index) + ',' + (from + match.index + match[0].length)); else marked.lastIndex++;
      }
      return found.join(' ');
    },
    // A command was stopped or failed, and the app has put the text back.
    recover(id, at) {
      const cm = panes.get(id), { before } = cm;
      cm.curOp = cm.virtualSelection = cm.lineHandles = null;
      cm.handlers.change = cm.input.handlers = undefined;
      cm.state.overwrite = false;
      const { macroModeState } = Vim.getVimGlobalState_();
      macroModeState.isPlaying = false;
      cm.state.dialog?.close();
      cm.state.vim = undefined;
      const vim = Vim.maybeInitVimState_(cm);
      if (before) vim.marks = before.marks;
      cm.sel = [{ a: at, h: at }];
      cm.primary = 0;
      cm.hasNewSelection = false;
      cm.forget();
      signal(cm, 'vim-mode-change', { mode: 'normal' });
      host.select(at, at);
      answer(cm, true);
    },
  };
  // Tests put the engine's own suite in place of the app.
  return Object.assign(app, { parts: { CodeMirror, panes, shareClipboard } });
}
