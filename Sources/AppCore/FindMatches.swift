import AppKit

/// What Find looks for. All windows, and other apps, share it through the find pasteboard.
struct FindRules: Equatable, Sendable {
    enum Match: Int { case contains, startsWith, fullWord }
    var query: String
    var ignoresCase = true
    var match = Match.contains

    private static var pasteboard: NSPasteboard { NSPasteboard(name: .find) }
    private typealias Key = NSPasteboard.PasteboardType.TextFinderOptionKey

    static var sharedQuery: String { pasteboard.string(forType: .string) ?? "" }

    /// With the shared options, whatever they were last used for.
    init(query: String = Self.sharedQuery) {
        self.query = query
        let options = Self.pasteboard.propertyList(forType: .textFinderOptions) as? [String: Any]
        if let ignores = options?[Key.textFinderCaseInsensitiveKey.rawValue] as? Bool { ignoresCase = ignores }
        if let type = options?[Key.textFinderMatchingTypeKey.rawValue] as? Int { match = Match(rawValue: type) ?? .contains }
    }

    static let selectionWasShared = Notification.Name("StingFindSelectionWasShared")
    static let optionsWereChosen = Notification.Name("StingFindOptionsWereChosen")

    /// For Use Selection for Find. Bars that are open take it on.
    static func share(selection: String) {
        guard !selection.isEmpty else { return }
        FindRules(query: selection).share()
        NotificationCenter.default.post(name: selectionWasShared, object: nil)
    }

    func share() {
        let pasteboard = Self.pasteboard
        guard self != FindRules() else { return }
        pasteboard.declareTypes([.string, .textFinderOptions], owner: nil)
        pasteboard.setString(query, forType: .string)
        pasteboard.setPropertyList([Key.textFinderCaseInsensitiveKey.rawValue: ignoresCase, Key.textFinderMatchingTypeKey.rawValue: match.rawValue], forType: .textFinderOptions)
    }
}

/// Which match is selected, of how many.
struct FindCount: Equatable, Sendable {
    /// Counting ends after this many.
    static let most = 1000
    /// Counted from 1. Nil if the selection is not a match, or one after the last counted.
    var index: Int?
    var total: Int

    var text: String {
        if total == 0 { return "Not found" }
        let all = min(total, Self.most).formatted() + (total > Self.most ? "+" : "")
        if let index, index <= Self.most { return "\(index.formatted()) of \(all)" }
        return "\(all) found"
    }
}

// MARK: The source

/// Finds the same as `NSTextFinder` would.
enum SourceMatches {
    /// Off the main thread. Stops early when cancelled.
    @concurrent static func find(_ rules: FindRules, in text: String, most: Int = FindCount.most + 1) async -> [NSRange] {
        find(rules, in: text as NSString, range: NSRange(location: 0, length: text.utf16.count), most: most)
    }

    @concurrent static func find(_ rules: FindRules, in text: String, range: NSRange, most: Int) async -> [NSRange] {
        find(rules, in: text as NSString, range: range, most: most)
    }

    /// The last match that ends at `end` or before. Searches from the start of a line, so that in "aaaa" it finds the
    /// same as a search from the start of the text.
    @concurrent static func last(_ rules: FindRules, in text: String, before end: Int) async -> NSRange? {
        let text = text as NSString
        var end = end, length = 10_000
        while end > 0, !Task.isCancelled {
            let start = text.lineRange(for: NSRange(location: max(end - length, 0), length: 0)).location
            let found = find(rules, in: text, range: NSRange(location: start, length: end - start), most: .max)
            if let match = found.last(where: { $0.upperBound <= end }) { return match }
            (end, length) = (start == 0 ? 0 : min(start + rules.query.utf16.count, end - 1), length * 2)
        }
        return nil
    }

    /// Matches that start in `range`. Gives up after looking at `tries` places.
    static func find(_ rules: FindRules, in text: NSString, range: NSRange, most: Int, tries: Int = .max) -> [NSRange] {
        let length = text.length, last = range.upperBound, piece = 1 << 20
        // A match can be longer than the query, as "ß" and "ss" are the same.
        let slack = 4 * rules.query.utf16.count + 16
        var found: [NSRange] = [], start = range.location, tries = tries
        while start < last, !Task.isCancelled, found.count < most {
            let end = min(start + piece, last)
            while start < end, !Task.isCancelled, found.count < most {
                guard tries > 0 else { return found }
                tries -= 1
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
        let starts = isEdge(at: match.location, in: text), ends = rule == .startsWith ? true : isEdge(at: match.upperBound, in: text)
        if starts == false || ends == false { return false }
        if starts == true, ends == true { return true }
        let from = max(match.location - 200, 0), to = min(match.upperBound + 200, text.length)
        let around = text.substring(with: NSRange(location: from, length: to - from)) as CFString
        let words = CFStringTokenizerCreate(nil, around, CFRange(location: 0, length: to - from), kCFStringTokenizerUnitWordBoundary, nil)
        func word(at location: Int) -> CFRange {
            CFStringTokenizerGoToTokenAtIndex(words, location - from)
            return CFStringTokenizerGetCurrentTokenRange(words)
        }
        guard starts == true || word(at: match.location).location == match.location - from else { return false }
        if ends == true { return true }
        let last = word(at: match.upperBound - 1)
        return last.location + last.length == match.upperBound - from
    }

    /// Whether a word begins or ends here. Nil where only a tokenizer can tell, which takes a thousand times as long.
    static func isEdge(at location: Int, in text: NSString) -> Bool? {
        guard location > 0, location < text.length else { return true }
        func isLetter(_ c: unichar) -> Bool { (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) }
        func isGap(_ c: unichar) -> Bool { c == 32 || c == 10 || c == 9 }
        let before = text.character(at: location - 1), after = text.character(at: location)
        if isLetter(before), isLetter(after) { return false }
        return isLetter(before) && isGap(after) || isGap(before) && isLetter(after) ? true : nil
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

      function starts({ text, insides }, query) {
        const found = [];
        for (let i = text.indexOf(query); i >= 0;) {
          const end = i + query.length;
          const fits = !insides.has(i) && !insides.has(end);
          if (fits) found.push(i);
          i = text.indexOf(query, fits ? end : i + 1);
        }
        return found;
      }

      // [the selected match or 0, how many], or null when something newer has made this pointless.
      async function count(query, ignoresCase, most) {
        const me = ++run, wanted = fold(query, ignoresCase);
        if (!wanted) return null;
        const newKey = [wanted, ignoresCase].join();
        if (key !== newKey) { forget(); key = newKey; run = me; }
        const blocks = allBlocks();
        let end = performance.now() + 8;
        while (!isDone) {
          if (counts.length === blocks.length || total > most) { isDone = true; break; }
          const n = starts(read(blocks[counts.length], ignoresCase), wanted).length;
          counts.push(n);
          total += n;
          if (performance.now() < end) continue;
          await new Promise(go => setTimeout(go));
          if (run !== me) return null;
          end = performance.now() + 8;
        }
        return [selected(blocks, ignoresCase, wanted), total];
      }
      function selected(blocks, ignoresCase, wanted) {
        const s = getSelection();
        if (!s.rangeCount || s.isCollapsed) return 0;
        const range = s.getRangeAt(0), bare = t => t.replace(/\\s+/g, '');
        if (bare(fold(range.toString(), ignoresCase)) !== bare(wanted)) return 0;
        let block = range.startContainer;
        while (block && !(blocks.includes(block))) block = parent(block);
        const i = blocks.indexOf(block);
        if (i < 0 || i >= counts.length) return 0;
        const here = read(block, ignoresCase, range.startContainer, range.startOffset);
        const n = starts(here, wanted).findIndex(x => x >= here.at && !here.text.slice(here.at, x).trim());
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
