// Runs the engine's own tests (vim_test.js) against real source panes. `suite` holds functions of VimSuiteTests.swift.
(app, suite) => {
  const global = globalThis, { CodeMirror, panes, shareClipboard } = app.parts, { Vim } = CodeMirror, tests = [];
  let current = null, inKey = 0, depth = 0;

  // The tests call the editor's methods themselves, and look at the text view's state right after.
  const enter = act => {
    if (inKey || depth) return act();
    depth++;
    suite.enter();
    try { return act(); } finally { depth--; suite.leave(); }
  };

  function Fake(place, options) {
    const id = suite.make(String(options.value ?? '')), cm = current = panes.get(id);
    for (const name of ['tabSize', 'indentUnit', 'indentWithTabs', 'mode']) if (name in options) cm.settings[name] = options[name];
    if (!options.tabSize) cm.settings.tabSize = options.indentUnit || 2;
    if (!options.indentUnit) cm.settings.indentUnit = 2;
    for (const name of Object.getOwnPropertyNames(CodeMirror.prototype)) {
      const method = CodeMirror.prototype[name];
      if (name !== 'constructor') cm[name] = (...args) => enter(() => method.apply(cm, args));
    }
    const { setCursor, openNotification } = cm;
    cm.setCursor = (...args) => enter(() => { setCursor(...args); if (!inKey) cm.scrollIntoView(); });
    cm.openNotification = (...args) => cm.state.currentNotificationClose = openNotification(...args);
    cm.setSize = (width, height) => { suite.setSize(width, height || 0); cm.forget(); };
    Object.assign(cm.input, {
      remove() {},
      getBoundingClientRect: () => ({ left: 0, top: 0, right: 0, bottom: 0 }),
      querySelector: what => what === 'input' ? cm.state.dialog?.input : what === '.cm-vim-message' ? cm.message ?? null : null,
    });
    return cm;
  }
  Object.setPrototypeOf(Fake, CodeMirror);
  Fake.version = '6-native';
  const reset = Vim.resetVimGlobalState_;
  Vim.resetVimGlobalState_ = () => { reset(); shareClipboard(); };

  global.CodeMirror = Fake;
  global.document.getElementById = () => ({ style: {} });
  Object.defineProperty(global.document, 'activeElement', { get: () => current?.state.dialog?.input ?? current?.input });
  const { setTimeout } = global;
  global.setTimeout = (run, delay) => inKey || depth ? setTimeout(run, delay) : suite.later(run, delay || 0);

  // MARK: Keys, by the names that the tests use

  const modifiers = { Ctrl: 'ctrlKey', Shift: 'shiftKey', Alt: 'altKey', Option: 'altKey', Cmd: 'metaKey', Meta: 'metaKey' };
  const named = { Esc: 'Escape', Return: 'Enter', '\n': 'Enter', '\t': 'Tab', Del: 'Delete', Left: 'ArrowLeft', Right: 'ArrowRight', Up: 'ArrowUp', Down: 'ArrowDown', Space: ' ', Ins: 'Insert' };
  for (const name of ['Escape', 'Enter', 'Backspace', 'Tab', 'Delete', 'Home', 'End', 'PageUp', 'PageDown', 'Insert', 'ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown']) named[name] = name;

  function send(key, flags = {}, code = /^[a-z]$/i.test(key) ? 'Key' + key.toUpperCase() : '') {
    const event = { key, code, ctrlKey: false, altKey: false, metaKey: false, shiftKey: /^[A-Z]$/.test(key), preventDefault() {}, stopPropagation() {}, ...flags };
    const vim = current.state.vim;
    let name = Vim.vimKeyFromEvent(event, vim);
    if (!name) return;
    if (current.state.dialog && key === ' ') name = '<Space>';
    if (vim?.insertMode && !vim.expectLiteralNext && name.length === 1) name = key;
    inKey++;
    try { suite.key(name); } finally { inKey--; }
  }
  function typeKey(...keys) {
    for (const key of keys) {
      if (Array.isArray(key)) { typeKey(...key); continue; }
      if (named[key]) { send(named[key]); continue; }
      if (key.length === 1) { send(key); continue; }
      const parts = key.split('-'), last = parts.pop() || '-', flags = {};
      if (parts.length && parts.every(part => modifiers[part])) {
        for (const part of parts) flags[modifiers[part]] = true;
        send(named[last] || (flags.shiftKey && last.length === 1 ? last.toUpperCase() : last), flags);
      } else for (const c of key) typeKey(c);
    }
  }
  typeKey.optionTextInput = (letter, text) => send(text, { altKey: true, shiftKey: false }, (/\d/.test(letter) ? 'Digit' : 'Key') + letter.toUpperCase());
  typeKey.utfTextInput = (letter, text) => send(text, { shiftKey: /[A-Z]/.test(letter) }, 'Key' + letter.toUpperCase());
  typeKey.clipboard = { get $data() { return suite.clipboard(); }, set $data(text) { suite.setClipboard(text); } };
  global.typeKey = typeKey;

  vimTests(Fake, (name, run, isExpectedToFail) => { tests.push([name, run, isExpectedToFail]); });
  return async () => {
    for (const [name, run, isExpectedToFail] of tests) {
      let error = '';
      try { await run(); } catch (e) { error = String(e?.message || e) || '?'; }
      suite.end(name, error, !!isExpectedToFail);
    }
    suite.finish();
  };
}
