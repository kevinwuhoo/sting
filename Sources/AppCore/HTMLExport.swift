import CryptoKit
import Foundation
import MarkdownCore
import WebKit

/// Makes one HTML file of a document, which looks like the preview and needs nothing else.
///
/// Documents are untrusted, and in a browser nothing holds them back as the preview does. So the file gets only what
/// is on the lists in `script`. WebKit parses each block as in the preview, into a document that is never shown and
/// loads and runs nothing, and `write` goes through the elements and writes them out once.
///
/// A browser may build other elements from the file than those it was written from, which is how filters are often
/// tricked. It does not matter here, because the file is safe tag by tag, wherever the tags end up:
/// - Every "<" from the document's text and attributes is escaped, so all tags are ones that `write` made.
/// - None of them makes a browser read what follows as anything but tags and text, as <style> or <title> would.
/// - Every name comes from a list, and each attribute on it is harmless on any element, or an address that was checked.
///
/// The content policy in the file is a second line of defence.
@MainActor enum HTMLExport {
    struct Failure: LocalizedError {
        var errorDescription: String? { "The document couldn’t be exported." }
        var recoverySuggestion: String? { "It may be too large or too complex. Try again, or export a part of it." }
    }

    /// In bytes, before they are encoded. An image counts as often as it is used.
    nonisolated static let maxImageSize = 20_000_000, maxImagesSize = 100_000_000
    static var timeout = Duration.seconds(30)

    static func page(for text: TextSnapshot, as dialect: any Dialect, named name: String, folder: URL?, allowsRemoteImages: Bool) async throws -> Data {
        let blocks = await Renderer().render(text, as: dialect).blocks.map(\.html)
        return try await page(of: blocks, named: name, folder: folder, allowsRemoteImages: allowsRemoteImages)
    }

    /// The blocks need not be ones that the parser would make.
    static func page(of blocks: [String], named name: String, folder: URL?, allowsRemoteImages: Bool) async throws -> Data {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        let files = PreviewSchemeHandler()
        files.folder = folder

        let wanted = try await call(view, script + "\nreturn exporter.read(blocks, page, hasFolder, remote);", [
            "blocks": blocks, "page": files.pageURL.absoluteString, "hasFolder": folder != nil, "remote": allowsRemoteImages,
        ])
        try await draw(in: view)
        let images = await load(wanted)
        let written = try await call(view, "return exporter.write(images, name);", ["images": images.map(\.address), "name": name])
        guard written.count == 3 else { throw Failure() }
        return await assemble(title: written[0], body: written[1], mathCSS: written[2], images: images.map(\.data), allowsRemoteImages: allowsRemoteImages)
    }

    @concurrent static func write(_ page: Data, to url: URL) async throws { try page.write(to: url, options: .atomic) }

    /// Does not wait for a script that hangs. Its process ends with the view.
    private static func call(_ view: WKWebView, _ script: String, _ arguments: [String: Any]) async throws -> [String] {
        try await withCheckedThrowingContinuation { continuation in
            var waiting: CheckedContinuation<[String], any Error>? = continuation
            func finish(_ result: Result<[String], any Error>) {
                waiting?.resume(with: result)
                waiting = nil
            }
            let timer = Task {
                try await Task.sleep(for: timeout)
                finish(.failure(Failure()))
            }
            view.callAsyncJavaScript(script, arguments: arguments, in: nil, in: world) { result in
                timer.cancel()
                finish(((try? result.get()) as? [String]).map(Result.success) ?? .failure(Failure()))
            }
        }
    }
    private static let world = WKContentWorld.world(name: "export")

    // MARK: Diagrams and formulas

    /// Puts drawings in place of their sources, before anything is written, so that `write` checks them like the rest.
    private static func draw(in view: WKWebView) async throws {
        let found = try await call(view, "return exporter.toDraw();", [:]) // kind and source in turn
        guard !found.isEmpty else { return }
        let requests = stride(from: 0, to: found.count - 1, by: 2).flatMap { i -> [Drawings.Request] in
            guard let kind = Drawings.Request.Kind(rawValue: found[i]) else { return [] }
            let light = Drawings.Request(kind: kind, source: found[i + 1])
            var dark = light
            dark.dark = true
            return kind == .diagram ? [light, dark] : [light]
        }
        let patience = Drawings.Patience()
        var made: [Drawings.Drawing] = []
        // In parts, as there is a time limit for each.
        while made.count < requests.count { made += await Drawings.shared.draw(Array(requests[made.count...].prefix(100)), patience: patience) }
        _ = try await call(view, "return exporter.place(made);", ["made": made])
    }

    // MARK: Images

    private struct Image { var address: String; var data: Data }

    /// The local images that can go into the file, by the preview's rules.
    @concurrent private static func load(_ wanted: [String]) async -> [Image] {
        var uses: [String: Int] = [:], order: [String] = []
        for address in wanted {
            if uses[address] == nil { order.append(address) }
            uses[address, default: 0] += 1
        }
        var images: [Image] = [], room = maxImagesSize
        for address in order {
            let count = uses[address]!
            guard let path = URL(string: address)?.path(percentEncoded: false),
                  let image = await PreviewSchemeHandler.image(at: path, maxBytes: min(maxImageSize, room / count)) else { continue }
            room -= image.data.count * count
            images.append(Image(address: address, data: Data("data:\(image.type);base64,".utf8) + image.data.base64EncodedData()))
        }
        return images
    }

    // MARK: The file

    private nonisolated static let css = PreviewPage.css.replacing(/\s*\/\*.*?\*\//, with: "")

    @concurrent private static func assemble(title: String, body: String, mathCSS: String, images: [Data], allowsRemoteImages: Bool) async -> Data {
        let css = css + mathCSS
        let hash = Data(SHA256.hash(data: Data(css.utf8))).base64EncodedString()
        var page = Data("""
            <!DOCTYPE html>
            <html>
            <head>
            <meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'sha256-\(hash)'; img-src data:\(allowsRemoteImages ? " https:" : ""); base-uri 'none'; form-action 'none'">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <meta name="color-scheme" content="light dark">
            <title>\(title)</title>
            <style>\(css)</style>
            </head>
            <body>
            <main><div>

            """.utf8)
        var body = body
        body.makeContiguousUTF8()
        // Every other piece is the number of an image.
        for (i, piece) in body.utf8.split(separator: 0, omittingEmptySubsequences: false).enumerated() {
            if i.isMultiple(of: 2) { page.append(contentsOf: piece) } else if let n = Int(Substring(piece)) { page.append(images[n]) }
        }
        page.append(Data("</div></main>\n</body>\n</html>\n".utf8))
        return page
    }

    /// `read` parses the blocks and returns the addresses of the local images. `write` gets those that could be loaded,
    /// and returns the title and the content, both as HTML. "\0", which no HTML holds, marks where an image belongs.
    private static let script = "globalThis.exporter = (() => {\n" + CodeTokenizer.script + #"""

    // A document's names can shadow the members of its own forms, but not those of the prototypes.
    const getter = (type, name) => { const get = Object.getOwnPropertyDescriptor(type.prototype, name).get; return e => get.call(e); };
    const firstChild = getter(Node, 'firstChild'), nextSibling = getter(Node, 'nextSibling'), nodeType = getter(Node, 'nodeType');
    const parentNode = getter(Node, 'parentNode'), textContent = getter(Node, 'textContent');
    const localName = getter(Element, 'localName'), namespace = getter(Element, 'namespaceURI');
    const attribute = (e, name) => Element.prototype.getAttribute.call(e, name);
    const attributeNames = e => Element.prototype.getAttributeNames.call(e);
    const children = e => { const all = []; for (let c = firstChild(e); c; c = nextSibling(c)) all.push(c); return all; };

    const table = lists => new Map(Object.entries(lists).flatMap(([names, attributes]) => names.split(' ').map(n => [n, new Set(attributes.split(' '))])));
    const everywhere = new Set('class id title lang dir hidden align role'.split(' '));
    const html = table({
      'abbr address article aside b bdi bdo big center cite code dd dfn dl dt em figcaption figure footer h1 h2 h3 h4 h5 h6 header hgroup i kbd main mark nav p picture pre rp rt ruby s samp section small span strike strong sub summary sup tt u var div br wbr': 'clear width',
      a: 'name', blockquote: '', details: 'open name', 'del ins time': 'datetime', font: 'color face size', hr: 'color noshade size width',
      ol: 'reversed start type', ul: 'type', li: 'type value',
      table: 'bgcolor border cellpadding cellspacing frame rules summary width', caption: '', 'thead tbody tfoot tr': 'bgcolor valign',
      'td th': 'abbr bgcolor colspan headers height nowrap rowspan scope valign width', 'col colgroup': 'span valign width',
    });
    const empty = new Set(['br', 'hr', 'wbr', 'col']);
    // What the preview does not show as text. Of any other unknown element only its content is kept.
    const left = new Set('applet audio canvas datalist dialog embed frameset head iframe link map meta meter noembed noframes param plaintext progress script select style template textarea title video xmp'.split(' '));
    // <annotation-xml>, <maction> and links are not on this list on purpose.
    const math = new Map('math menclose merror mfrac mi mmultiscripts mn mo mover mpadded mphantom mprescripts mroot mrow ms mspace msqrt mstyle msub msubsup msup mtable mtd mtext mtr munder munderover none semantics annotation'
      .split(' ').map(n => [n, new Set('accent accentunder alttext columnalign columnlines columnspacing columnspan depth display displaystyle encoding fence form frame height largeop linethickness lspace mathbackground mathcolor mathsize mathvariant maxsize minsize movablelimits notation rowalign rowlines rowspacing rowspan rspace scriptlevel separator stretchy symmetric voffset width'.split(' '))]));
    const shapes = new Set('svg g defs title desc path rect circle ellipse line polyline polygon text tspan linearGradient radialGradient stop clipPath mask pattern marker'.split(' '));
    const shapeAttributes = new Set(('id x y x1 y1 x2 y2 dx dy cx cy r rx ry fx fy d points width height viewBox preserveAspectRatio transform offset rotate textLength lengthAdjust pathLength '
      + 'gradientUnits gradientTransform spreadMethod clipPathUnits maskUnits maskContentUnits patternUnits patternContentUnits patternTransform markerUnits markerWidth markerHeight refX refY orient '
      + 'fill fill-opacity fill-rule stroke stroke-width stroke-opacity stroke-linecap stroke-linejoin stroke-dasharray stroke-dashoffset stroke-miterlimit color opacity stop-color stop-opacity clip-path clip-rule mask '
      + 'marker-start marker-mid marker-end display visibility overflow vector-effect paint-order font-family font-size font-weight font-style text-anchor dominant-baseline alignment-baseline baseline-shift letter-spacing word-spacing text-decoration').split(' '));

    const entities = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', '\u00a0': '&nbsp;', '\r': '&#13;' };
    const escape = text => text.toWellFormed().replace(/[\0-\x08\x0b\x0e-\x1f]/g, '').replace(/[&<>"\u00a0\r]/g, c => entities[c]);
    const attributes = (e, allowed, everywhere) => attributeNames(e)
      .filter(n => allowed.has(n) || everywhere?.has(n) || /^aria-[a-z]+$/.test(n)).map(n => ` ${n}="${escape(attribute(e, n))}"`).join('');

    // MARK: Addresses

    let page, hasFolder, remote, wanted = [], images = null, end = 0;

    // Where an image may come from, or null. A local one is noted by `read`, and is there for `write` if it could be loaded.
    function image(address) {
      let url;
      try { url = new URL(address, page); } catch { return null; }
      if (/^data:image\/[\w.+-]+[;,]/i.test(url.href)) return escape(url.href.replace(/ /g, '%20'));
      if (url.protocol === 'https:') return remote ? escape(url.href) : null;
      if (!hasFolder || url.protocol !== page.protocol || url.host !== page.host) return null;
      url.search = url.hash = '';
      if (!images) wanted.push(url.href);
      return images?.has(url.href) ? `\0${images.get(url.href)}\0` : null;
    }
    // An image of several sizes, or for screens of several kinds. Reads the list as a browser does, except for sizes in
    // parentheses, which no browser knows. Word by word, as a pattern for it all could take very long.
    function imageSet(text) {
      const found = [], words = text.match(/[^ \t\n\f\r]+/g) ?? [];
      for (let i = 0; i < words.length;) {
        let from = 0;
        while (words[i][from] === ',') from++;
        let address = words[i++].slice(from), size = '';
        if (!address) continue;
        if (address.endsWith(',')) while (address.endsWith(',')) address = address.slice(0, -1);
        else while (i < words.length) {
          const [part, ...next] = words[i].split(/,(.*)/s);
          size ||= part;
          if (!next.length) { i++; continue; }
          if (next[0]) words[i] = next[0]; else i++;
          break;
        }
        const place = image(address);
        if (place && /^(?:[\d.]+[wx])?$/.test(size)) found.push(place.replace(/,$/, '%2C') + (size && ' ' + size));
      }
      return found.join(', ');
    }

    // A browser reads a relative address from a file differently: "\\host" and "//host" are other computers there.
    function link(address) {
      const text = address.replace(/[\0-\x1f\x7f]/g, '').trim(); // before judging it, because `escape` leaves these out
      if (text.startsWith('#')) return text;
      let url;
      try { url = new URL(text, 'https://document.invalid/'); } catch { return null; }
      if (url.host !== 'document.invalid') return ['http:', 'https:', 'mailto:'].includes(url.protocol) ? url.href : null;
      return /^[^/?#]*:/.test(text) ? null : text;
    }

    // MARK: Elements

    const contents = e => children(e).map(write).join('');
    function write(node) {
      if (nodeType(node) === Node.TEXT_NODE) return escape(textContent(node));
      if (nodeType(node) !== Node.ELEMENT_NODE) return '';
      if (performance.now() > end) throw new Error('This takes too long.');
      const name = localName(node);
      if (namespace(node) === 'http://www.w3.org/1998/Math/MathML') {
        if (name === 'annotation-xml') return '';
        return math.has(name) ? `<${name}${attributes(node, math.get(name), everywhere)}>${contents(node)}</${name}>` : contents(node);
      }
      if (namespace(node) === 'http://www.w3.org/2000/svg') return name === 'svg' ? drawing(node) : '';
      if (left.has(name) || attribute(node, 'popover') !== null) return '';
      if (name === 'img') return picture(node, false);
      if (name === 'picture') return pictureOfSeveral(node);
      if (name === 'input') return checkbox(node);
      if (!html.has(name)) return contents(node);
      let start = `<${name}${attributes(node, html.get(name), everywhere)}`;
      if (name === 'a') {
        const to = link(attribute(node, 'href') ?? '');
        if (attribute(node, 'href') !== null && to !== null) start += ` href="${escape(to)}"`;
      }
      if (empty.has(name)) return start + '>';
      const first = firstChild(node);
      if (name === 'pre' && first && nodeType(first) === Node.TEXT_NODE && textContent(first).startsWith('\n')) start += '>\n'; // a browser skips the first
      else start += '>';
      return start + (name === 'code' && colored(node) || contents(node)) + `</${name}>`;
    }

    const checkbox = e => (attribute(e, 'type') ?? '').toLowerCase() !== 'checkbox' ? ''
      : `<input type="checkbox"${attributes(e, new Set(['checked']), everywhere)} disabled>`;

    const imageAttributes = new Set('alt border height hspace sizes vspace width'.split(' '));
    // Its alt text if there is nothing to show.
    function picture(e, hasSources) {
      const src = image(attribute(e, 'src') ?? ''), srcset = imageSet(attribute(e, 'srcset') ?? '');
      if (!src && !srcset && !hasSources) return escape(attribute(e, 'alt') ?? '');
      return `<img${src ? ` src="${src}"` : ''}${srcset && ` srcset="${srcset}"`}${attributes(e, imageAttributes, everywhere)}>`;
    }
    function pictureOfSeveral(e) {
      let sources = '';
      return `<picture${attributes(e, new Set(), everywhere)}>` + children(e).map(c => {
        const name = nodeType(c) === Node.ELEMENT_NODE && localName(c);
        if (name === 'img') return picture(c, sources !== '');
        if (name !== 'source') return write(c);
        const srcset = imageSet(attribute(c, 'srcset') ?? '');
        if (!srcset) return '';
        const source = `<source srcset="${srcset}"${attributes(c, new Set(['height', 'media', 'sizes', 'type', 'width']))}>`;
        sources += source;
        return source;
      }).join('') + '</picture>';
    }

    // A drawing in the page could hold links and scripts. As an image it can do nothing, and still looks the same.
    function drawing(svg) {
      const shape = e => {
        if (nodeType(e) === Node.TEXT_NODE) return escape(textContent(e)).replaceAll('&nbsp;', '\u00a0');
        if (nodeType(e) !== Node.ELEMENT_NODE) return '';
        if (performance.now() > end) throw new Error('This takes too long.');
        const name = localName(e);
        if (name === 'a' || name === 'switch') return children(e).map(shape).join('');
        if (!shapes.has(name)) return '';
        const list = attributeNames(e).filter(n => shapeAttributes.has(n)).map(n => [n, attribute(e, n)])
          .filter(([, value]) => !/\\|url\((?!["']?#[^()]*\)$)/i.test(value.trim()));
        if (e === svg) { // the font is the page's, which an image does not get
          list.push(['xmlns', 'http://www.w3.org/2000/svg']);
          for (const [n, value] of [['font-family', '-apple-system, system-ui, sans-serif'], ['font-size', '15']]) if (!list.some(([o]) => o === n)) list.push([n, value]);
        }
        return `<${name}${list.map(([n, value]) => ` ${n}="${escape(value).replaceAll('&nbsp;', '\u00a0')}"`).join('')}>${children(e).map(shape).join('')}</${name}>`;
      };
      const title = children(svg).find(c => nodeType(c) === Node.ELEMENT_NODE && localName(c) === 'title');
      const alt = attribute(svg, 'aria-label') ?? (title ? textContent(title).trim() : '');
      return `<img src="data:image/svg+xml,${encodeURIComponent(shape(svg))}" alt="${escape(alt)}"${attributes(svg, new Set(['height', 'width']))}>`;
    }

    // MARK: Code

    // As in CodeColors.swift, with the same limits. Code whose turn comes after a few seconds stays plain.
    let colorsEnd = 0;
    function colored(element) {
      const pre = parentNode(element), lang = localName(pre) === 'pre' && attribute(pre, 'lang');
      const language = lang && languageNamed(lang);
      if (!language || children(element).some(c => nodeType(c) === Node.ELEMENT_NODE)) return null;
      const text = textContent(element);
      if (text.length > \#(CodeColors.maxLength)) return null;
      let out = '', done = 0, lineStart = 0, lineEnd = -1;
      for (let from = 0; from < text.length;) {
        if (performance.now() > colorsEnd) return null;
        const { tokens, end } = tokenize(text, language, from, from + 10000);
        for (let t = 0; t < tokens.length; t += 3) {
          while (lineEnd < tokens[t]) {
            if (lineEnd >= 0) lineStart = lineEnd + 1;
            const next = text.indexOf('\n', lineStart);
            lineEnd = next < 0 ? text.length : next;
          }
          if (tokens[t] - lineStart > \#(CodeColors.maxLineLength)) continue;
          out += escape(text.slice(done, tokens[t])) + `<span class="code-${tokens[t + 2]}">${escape(text.slice(tokens[t], tokens[t + 1]))}</span>`;
          done = tokens[t + 1];
        }
        from = end;
      }
      return out + escape(text.slice(done));
    }

    // MARK: Diagrams and formulas

    // A diagram becomes an image, or two, for light and dark. The content policy allows no style attributes, so the
    // styles in formulas become rules in the page's style sheet. Those are the ones that the preview allows too.
    const drawings = [], rules = new Map();
    const mathStyles = /^(color|width|height|padding[a-z-]*|border[a-z-]*|margin-left|text-align|math-depth|font-weight|font-style|position|display|justify-content|left|right|bottom|transform)$/;
    const mathValue = /^(?!fixed$)(?:[\w.%+# -]+|scaleX\([\d.-]+\))$/;
    function formula(from, inert) {
      const math = inert.importNode(from, true);
      // A numbered one is as wide as the page. The preview's rule for it looks at the style attribute.
      if (math.querySelector(':scope > mtable[style*="width:100%"], :scope > mtable[style*="width: 100%"]')) math.setAttribute('class', 'math-numbered');
      for (const e of [math, ...math.querySelectorAll('[style]')]) {
        const style = (attribute(e, 'style') ?? '').split(';').map(part => part.split(':').map(x => x.trim()))
          .filter(([name, value, more]) => more === undefined && mathStyles.test(name) && mathValue.test(value ?? '')).map(d => d.join(': ')).join('; ');
        if (!style) continue;
        if (!rules.has(style)) rules.set(style, 'math-' + rules.size);
        e.setAttribute('class', `${attribute(e, 'class') ?? ''} ${rules.get(style)}`.trim());
      }
      return math;
    }
    // Chrome does not center what is in a wide <math>, so that is only as wide as the formula, unless it has a number.
    const centered = '\n.display.drawn > math { min-width: 0; margin: 0 auto; }\n.display.drawn > math.math-numbered { width: 100%; }';
    function drawn({ kind, place }, light, dark) {
      const inert = place.ownerDocument, box = inert.createElement(localName(place) === 'pre' ? 'div' : 'span');
      box.className = `drawing ${kind} drawn`;
      const address = svg => 'data:image/svg+xml,' + encodeURIComponent(svg);
      if (light?.svg) {
        const several = inert.createElement('picture'), image = inert.createElement('img');
        if (dark?.svg) {
          const source = inert.createElement('source');
          source.setAttribute('srcset', address(dark.svg));
          source.setAttribute('media', '(prefers-color-scheme: dark)');
          several.append(source);
        }
        for (const [name, value] of [['src', address(light.svg)], ['alt', light.label], ['width', Math.ceil(light.width)], ['height', Math.ceil(light.height)]]) image.setAttribute(name, value);
        several.append(image);
        box.append(several);
      } else if (light?.math) {
        const root = new DOMParser().parseFromString(light.math, 'text/xml').documentElement;
        if (localName(root) !== 'math') return;
        box.append(formula(root, inert));
      } else return; // the source stays
      place.replaceWith(box);
    }

    // MARK: The document

    // From the frontmatter if it has one, as the preview shows it: as a table, or as it is written.
    function frontmatterTitle(block) {
      for (const row of block.querySelectorAll('table.frontmatter tr')) {
        if (row.cells.length === 2 && textContent(row.cells[0]) === 'title' && !row.querySelector('li')) return textContent(row.cells[1]);
      }
      const yaml = block.querySelector('pre.frontmatter');
      const [, value, below] = (yaml && /^title:[ \t]+(.*)\n((?:[ \t]+.*\n)*)/m.exec(textContent(yaml))) ?? [];
      if (!value) return '';
      if (/^[>|][-+\d]*[ \t]*(?:#.*)?$/.test(value)) return below;
      const [, double, single] = /^(?:"((?:[^"\\]|\\.)*)"|'((?:[^']|'')*)')/.exec(value) ?? [];
      return double?.replace(/\\(["\\\/])/g, '$1') ?? single?.replaceAll("''", "'") ?? (/^[\[{&*!|>%@`#]/.test(value) ? '' : value.replace(/[ \t]#.*/, ''));
    }
    const plain = text => text.replace(/\s+/g, ' ').trim();
    const headingTitle = h => plain(textContent(h)) || plain([...h.querySelectorAll('img')].map(i => i.alt).join(' '));

    let blocks = [], title = '';
    return {
      read(all, address, ...options) {
        page = new URL(address);
        [hasFolder, remote] = options;
        const inert = document.implementation.createHTMLDocument('');
        blocks = all.map(html => {
          const block = inert.createElement('div');
          block.innerHTML = html;
          return block;
        });
        for (const block of blocks) for (const e of block.querySelectorAll('img, picture > source')) {
          if (localName(e) === 'img') image(attribute(e, 'src') ?? '');
          imageSet(attribute(e, 'srcset') ?? '');
        }
        for (const block of blocks) for (const place of block.querySelectorAll('pre[lang=mermaid], pre[lang=math], span.math')) {
          if (place.querySelector('span.math')) continue;
          const isBlock = localName(place) === 'pre';
          drawings.push({ place, kind: attribute(place, 'lang') === 'mermaid' ? 'diagram' : isBlock || place.classList.contains('display') ? 'display' : 'inline' });
        }
        // Now, while formulas in headings are still text.
        title = blocks.length ? plain(frontmatterTitle(blocks[0])) : '';
        for (const block of blocks) for (const h of title ? [] : block.querySelectorAll('h1, h2, h3, h4, h5, h6')) title ||= headingTitle(h);
        return wanted;
      },
      toDraw: () => drawings.flatMap(d => [d.kind, textContent(d.place)]),
      // In the order of `toDraw`, with two for each diagram: light, then dark.
      place(made) {
        let i = 0;
        for (const d of drawings) drawn(d, made[i++], d.kind === 'diagram' ? made[i++] : null);
        return [];
      },
      write(available, name) {
        images = new Map(available.map((address, i) => [address, i]));
        end = performance.now() + 20000;
        colorsEnd = performance.now() + 3000;
        const beside = 'img[align=left], img[align=right], table[align=left], table[align=right]'; // as in the preview
        const body = blocks.map(b => `<div class="block${b.querySelector(beside) ? ' beside' : ''}">${contents(b)}</div>\n`).join('');
        return [escape([...(title || name)].slice(0, 200).join('')), body, [...rules].map(([style, name]) => `\n.drawn .${name} { ${style}; }`).join('') + (drawings.length ? centered : '')];
      },
    };
    })();
    """#
}
