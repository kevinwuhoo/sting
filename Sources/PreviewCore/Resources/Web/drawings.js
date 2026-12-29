globalThis.workers = {};
globalThis.load = (library, code) => {
  const own = `;(${library === 'mermaid' ? diagrams : formulas})();`;
  const url = URL.createObjectURL(new Blob([code, own], { type: 'text/javascript' }));
  workers[library] = new Worker(url);
  return ask(library).then(() => { URL.revokeObjectURL(url); return true; });
};
// One question at a time. Without one, it answers once the library is there.
const ask = (library, ...question) => new Promise((done, fail) => {
  workers[library].onmessage = e => 'error' in e.data ? fail(e.data.error) : done(e.data);
  workers[library].onerror = () => fail('Can’t be drawn right now');
  workers[library].postMessage(question);
});

// These two run in the workers.
function formulas() {
  onmessage = ({ data: [source, displayMode] }) => {
    try {
      postMessage({ math: source === undefined ? '' : temml.renderToString(source, { displayMode, throwOnError: true, xml: true, trust: false, maxSize: [50, 600], macros: {} }) });
    } catch (e) { postMessage({ error: String(e?.message ?? e) }); }
  };
}
function diagrams() {
  const config = {
    startOnLoad: false, securityLevel: 'strict', htmlLabels: false, imageLabels: false,
    secure: ['secure', 'securityLevel', 'startOnLoad', 'maxTextSize', 'maxEdges', 'htmlLabels', 'imageLabels', 'themeCSS'],
  };
  onmessage = async ({ data: [source, dark] }) => {
    try {
      if (source === undefined) return postMessage({});
      const { svg, width, height, diagramType } = await mermaid.render('diagram', source, { config: { ...config, theme: dark ? 'dark' : 'default' } });
      postMessage({ svg, width, height, diagramType });
    } catch (e) { postMessage({ error: String(e?.message ?? e) }); }
  };
}

globalThis.draw = async items => {
  const made = [];
  for (const [kind, source, dark] of items) {
    try { made.push(kind === 'diagram' ? await diagram(source, dark) : await formula(source, kind === 'display')); }
    catch (e) { made.push({ error: reason(e) }); }
  }
  return made;
};

// One short line. The source is shown beside it.
function reason(e) {
  const text = String(e?.message ?? e).split('\n')[0].replace(/\p{M}/gu, '');
  if (text.startsWith('No diagram type detected')) return 'Unknown kind of diagram';
  const short = text.replace(/ at (position \d+|end of input): .*/, '').trim();
  return short.length > 160 ? short.slice(0, 160) + '…' : short;
}

// What is slow to lay out or paint is tried here first, and what is too large never gets to the preview.
async function formula(source, isDisplay) {
  if (source.length > 20000) throw 'This formula is too long';
  const { math } = await ask('temml', source.trim(), isDisplay);
  const trial = document.createElement('div');
  trial.innerHTML = math;
  if (trial.querySelectorAll('*').length > 10000 || trial.querySelector(':scope' + ' > *'.repeat(200))) throw 'This formula is too complex';
  document.body.append(trial);
  trial.offsetHeight;
  trial.remove();
  return { math };
}

async function diagram(source, dark) {
  const { svg, width, height, diagramType } = await ask('mermaid', source, dark);
  if (!(width > 0 && height > 0)) throw 'This diagram is empty';
  if (width > 30000 || height > 30000 || svg.length > 3e6) throw 'This diagram is too large';
  const root = new DOMParser().parseFromString(svg, 'image/svg+xml').documentElement;
  root.setAttribute('width', width);
  root.setAttribute('height', height);
  const drawing = new XMLSerializer().serializeToString(root);
  const image = new Image(width, height);
  image.src = 'data:image/svg+xml,' + encodeURIComponent(drawing);
  await image.decode();
  const canvas = document.createElement('canvas');
  canvas.width = Math.min(width, 2000);
  canvas.height = Math.min(height, 2000);
  const context = canvas.getContext('2d');
  context.drawImage(image, 0, 0, canvas.width, canvas.height);
  context.getImageData(0, 0, 1, 1); // waits for the drawing
  // Read aloud by VoiceOver: the author's description, or else the words in the diagram.
  const words = list => [...list].map(e => e.textContent.trim()).filter(Boolean);
  const own = words([...root.children].filter(e => e.localName === 'title' || e.localName === 'desc'));
  const label = own.length ? own.join('. ') : `Diagram (${root.getAttribute('aria-roledescription') || diagramType}): ` + words(root.querySelectorAll('text')).join(', ');
  return { svg: drawing, width: String(width), height: String(height), label: label.slice(0, 500) };
}
return true;
