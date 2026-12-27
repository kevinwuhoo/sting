import AppKit

/// What the find bar searches for. Every finder shares these through the find pasteboard.
struct FindRules: Equatable, Sendable {
    enum Match: Int { case contains, startsWith, fullWord }
    var query: String
    var ignoresCase = true
    var match = Match.contains

    /// Nil for a kind of search that can't be counted here.
    static func current(query: String) -> FindRules? {
        var rules = FindRules(query: query)
        let options = NSPasteboard(name: .find).propertyList(forType: .textFinderOptions) as? [String: Any]
        typealias Key = NSPasteboard.PasteboardType.TextFinderOptionKey
        if let ignores = options?[Key.textFinderCaseInsensitiveKey.rawValue] as? Bool { rules.ignoresCase = ignores }
        if let type = options?[Key.textFinderMatchingTypeKey.rawValue] as? Int {
            guard let match = Match(rawValue: type) else { return nil }
            rules.match = match
        }
        return rules
    }
}

/// Says "3 of 17" beside a find bar. The standard bar shows only a total, only in the source, and only until Return.
///
/// It has room of its own rather than a place in the bar, whose insides are not ours to change.
final class FindCount: NSTextField {
    struct Found: Equatable {
        /// The selected match, counted from 1. Nil if the selection is not a match, or one after the last counted.
        var index: Int?
        var total: Int
    }
    /// Counting ends after this many.
    nonisolated static let most = 1000
    static let width = 96.0, narrowestPane = 360.0

    private let find: (FindRules) async -> Found?
    /// The bar of a scroll view shows the total itself while the user types, and has a line below it.
    private let isInScrollView: Bool
    private let line = NSBox()
    private weak var bar: NSView?
    private var counting: Task<Void, Never>?

    init(isInScrollView: Bool, find: @escaping (FindRules) async -> Found?) {
        self.find = find
        self.isInScrollView = isInScrollView
        super.init(frame: .zero)
        line.boxType = .separator
        isEditable = false
        isBordered = false
        drawsBackground = false
        alignment = .center
        lineBreakMode = .byTruncatingTail
        font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        textColor = .secondaryLabelColor
        NotificationCenter.default.addObserver(self, selector: #selector(queryChanged), name: NSControl.textDidChangeNotification, object: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// Call after the bar has its place in `pane`. Takes some of the bar's width, unless the pane is narrow.
    func place(beside bar: NSView?, in pane: NSView) {
        guard let bar, pane.bounds.width >= Self.narrowestPane else { return remove() }
        bar.frame.size.width = pane.bounds.width - Self.width
        let height = ceil(intrinsicContentSize.height)
        // On the line of the search field, which is the upper one when there are two.
        let middle = Self.field(in: bar).map { pane.convert(NSPoint(x: 0, y: $0.bounds.midY), from: $0).y } ?? bar.frame.midY
        frame = NSRect(x: bar.frame.maxX, y: middle - height / 2, width: Self.width - 6, height: height)
        line.frame = NSRect(x: bar.frame.maxX, y: pane.isFlipped ? bar.frame.maxY : bar.frame.minY - 1, width: Self.width, height: 1)
        self.bar = bar
        guard superview !== pane else { return }
        pane.addSubview(self)
        if isInScrollView { pane.addSubview(line) }
        refresh()
    }

    func remove() {
        counting?.cancel()
        stringValue = ""
        removeFromSuperview()
        line.removeFromSuperview()
    }

    /// Counts again, off the main thread and once things are quiet. Costs next to nothing while there is no bar.
    func refresh(after delay: Duration = .milliseconds(150)) {
        guard superview != nil else { return }
        counting?.cancel()
        if delay > .zero { stringValue = "" } // it may be wrong by now
        counting = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, let bar, let query = Self.field(in: bar)?.stringValue else { return }
            var found: Found?
            if !query.isEmpty, let rules = FindRules.current(query: query) {
                found = await find(rules)
                // While WebKit goes to a match, the selection can be something else for a moment. This looks once more.
                if let first = found, first.index == nil, first.total > 0, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                    if !Task.isCancelled { found = await find(rules) }
                }
            }
            if !Task.isCancelled { stringValue = found.map(text) ?? "" }
        }
    }

    private func text(for found: Found) -> String {
        if found.total == 0 { return "Not found" }
        let isMore = found.total > Self.most
        let total = min(found.total, Self.most).formatted() + (isMore ? "+" : "")
        if let index = found.index, index <= Self.most { return "\(index.formatted()) of \(total)" }
        return !isInScrollView || isMore ? "\(total) found" : ""
    }

    @objc private func queryChanged(_ note: Notification) {
        if let bar, let field = note.object as? NSView, field.isDescendant(of: bar) { refresh() }
    }

    private static func field(in view: NSView) -> NSSearchField? { view as? NSSearchField ?? view.subviews.lazy.compactMap(field).first }
}

// MARK: The source

/// Finds what `NSTextFinder` finds in a text view. That can't be asked for its matches.
enum SourceMatches {
    /// At most one more than `FindCount.most`. Stops early when cancelled.
    @concurrent static func find(_ rules: FindRules, in text: String) async -> [NSRange] {
        let text = text as NSString, length = text.length, piece = 1 << 20
        // A match can be longer than the query, as "ß" and "ss" are the same.
        let slack = 4 * rules.query.utf16.count + 16
        var found: [NSRange] = [], start = 0
        while start < length, !Task.isCancelled, found.count <= FindCount.most {
            let end = min(start + piece, length)
            while start < end, !Task.isCancelled, found.count <= FindCount.most {
                let match = text.range(of: rules.query, options: rules.ignoresCase ? .caseInsensitive : [], range: NSRange(location: start, length: min(end + slack, length) - start))
                guard match.length > 0, match.location < end else { start = end; break }
                let fits = fits(match, rules.match, in: text)
                if fits { found.append(match) }
                start = fits ? match.upperBound : match.location + 1
            }
        }
        return found
    }

    private static func fits(_ match: NSRange, _ rule: FindRules.Match, in text: NSString) -> Bool {
        if rule == .contains { return true }
        let from = max(match.location - 200, 0), to = min(match.upperBound + 200, text.length)
        let around = text.substring(with: NSRange(location: from, length: to - from)) as CFString
        let words = CFStringTokenizerCreate(nil, around, CFRange(location: 0, length: to - from), kCFStringTokenizerUnitWordBoundary, nil)
        func word(at location: Int) -> CFRange {
            CFStringTokenizerGoToTokenAtIndex(words, location - from)
            return CFStringTokenizerGetCurrentTokenRange(words)
        }
        guard word(at: match.location).location == match.location - from else { return false }
        if rule == .startsWith { return true }
        let last = word(at: match.upperBound - 1)
        return last.location + last.length == match.upperBound - from
    }
}

// MARK: The preview

enum PreviewMatches {
    /// Finds what WebKit's search finds, which can't be asked for its matches either. WebKit ignores accents along with
    /// case, sees text as it is laid out, and never looks across the edges of a paragraph, cell or line break.
    /// Only the number in each block is kept.
    static let script = """
    allBlocks => {
      let key = '', counts = [], total = 0, isDone = false, run = 0;
      const field = name => { const get = Object.getOwnPropertyDescriptor(Node.prototype, name).get; return n => get.call(n); };
      const first = field('firstChild'), next = field('nextSibling'), parent = field('parentNode'); // a form's fields can shadow them
      const has = (e, name) => Element.prototype.hasAttribute.call(e, name);
      const inline = new Set('a abbr acronym b bdi bdo big cite code data del dfn em font i ins kbd label mark q rp rt ruby s samp small span strike strong sub sup time tt u var wbr'.split(' '));
      const unseen = new Set('style script title template noscript textarea select option datalist iframe object audio video canvas svg head'.split(' '));
      const letters = { ß: 'ss', æ: 'ae', œ: 'oe', ø: 'o', ł: 'l', đ: 'd', ħ: 'h', ς: 'σ', ı: 'i' };

      function fold(text, ignoresCase) {
        text = text.replace(/[\\u00a0\\u202f]/g, ' ').replace(/[\\u2018\\u2019\\u201a\\u201b\\u05f3]/g, "'").replace(/[\\u201c-\\u201f\\u05f4]/g, '"').replace(/[\\u00ad\\u200b-\\u200d\\u2060\\ufeff]/g, '');
        if (!ignoresCase || /^[\\0-\\x7f]*$/.test(text)) return ignoresCase ? text.toLowerCase() : text.normalize();
        return text.toLowerCase().normalize('NFKD').replace(/[\\u0300-\\u036f\\u0591-\\u05c7\\u064b-\\u065f\\u0670]/g, '').normalize().replace(/[ßæœøłđħςı]/g, c => letters[c]);
      }

      // The text of a block, the places in it where one letter became two, and how much comes before a point in it.
      function read(block, ignoresCase, node, offset) {
        let text = '', at = -1, takesSpace = false;
        const insides = new Set();
        const add = (data, isPre) => {
          if (!isPre) {
            data = data.replace(/[ \\t\\n\\r\\f]+/g, ' ');
            if (data[0] === ' ' && !takesSpace) data = data.slice(1);
          }
          if (!data) return;
          takesSpace = isPre || !data.endsWith(' ');
          const folded = fold(data, ignoresCase);
          if (ignoresCase && folded.length > data.normalize().length) {
            let end = text.length;
            for (const c of data.normalize()) {
              const n = fold(c, true).length;
              for (let i = 1; i < n; i++) insides.add(end + i);
              end += n;
            }
          }
          text += folded;
        };
        const breakLine = () => {
          if (text && !text.endsWith('\\n')) text = text.trimEnd() + '\\n';
          takesSpace = false;
        };
        (function visit(e, isPre) {
          let i = 0;
          for (let n = first(e); n; n = next(n), i++) {
            if (e === node && i === offset) at = text.length;
            if (n instanceof Text) {
              if (n === node) { add(n.data.slice(0, offset), isPre); at = text.length; add(n.data.slice(offset), isPre); }
              else add(n.data, isPre);
            } else if (n instanceof Element) {
              const name = Object.getOwnPropertyDescriptor(Element.prototype, 'localName').get.call(n);
              if (has(n, 'hidden') || has(n, 'popover') || name === 'dialog' && !has(n, 'open')) continue;
              const breaks = !inline.has(name);
              if (breaks) breakLine();
              if (!unseen.has(name)) visit(n, isPre || name === 'pre');
              if (breaks) breakLine();
            }
          }
        })(block, false);
        return { text, insides, at };
      }

      function starts({ text, insides }, query, match) {
        const found = [];
        let edges = null;
        if (match && text.includes(query)) {
          edges = new Set([text.length]);
          for (const s of new Intl.Segmenter(undefined, { granularity: 'word' }).segment(text)) edges.add(s.index);
        }
        for (let i = text.indexOf(query); i >= 0;) {
          const end = i + query.length;
          const fits = !insides.has(i) && !insides.has(end) && (!match || edges.has(i) && (match === 1 || edges.has(end)));
          if (fits) found.push(i);
          i = text.indexOf(query, fits ? end : i + 1);
        }
        return found;
      }

      // [the selected match or 0, how many], or null when something newer has made this pointless.
      async function count(query, ignoresCase, match, most) {
        const me = ++run, wanted = fold(query, ignoresCase);
        if (!wanted) return null;
        const newKey = [wanted, ignoresCase, match].join();
        if (key !== newKey) { forget(); key = newKey; run = me; }
        const blocks = allBlocks();
        let end = performance.now() + 8;
        while (!isDone) {
          if (counts.length === blocks.length || total > most) { isDone = true; break; }
          const n = starts(read(blocks[counts.length], ignoresCase), wanted, match).length;
          counts.push(n);
          total += n;
          if (performance.now() < end) continue;
          await new Promise(go => setTimeout(go));
          if (run !== me) return null;
          end = performance.now() + 8;
        }
        return [selected(blocks, ignoresCase, wanted, match), total];
      }
      function selected(blocks, ignoresCase, wanted, match) {
        const s = getSelection();
        if (!s.rangeCount || s.isCollapsed) return 0;
        const range = s.getRangeAt(0), bare = t => t.replace(/\\s+/g, '');
        if (bare(fold(range.toString(), ignoresCase)) !== bare(wanted)) return 0;
        let block = range.startContainer;
        while (block && !(blocks.includes(block))) block = parent(block);
        const i = blocks.indexOf(block);
        if (i < 0 || i >= counts.length) return 0;
        const here = read(block, ignoresCase, range.startContainer, range.startOffset);
        const n = starts(here, wanted, match).findIndex(x => x >= here.at && !here.text.slice(here.at, x).trim());
        if (here.at < 0 || n < 0) return 0;
        let before = 0;
        for (let k = 0; k < i; k++) before += counts[k];
        return before + n + 1;
      }
      // The page has changed.
      function forget() { key = ''; counts = []; total = 0; isDone = false; run++; }
      return { count, forget };
    }
    """
}
