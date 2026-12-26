/// Finds the comments, strings, keywords and so on in a piece of code, for colouring it.
///
/// Written in JavaScript because the preview has the code, and must colour an edited block before it is drawn. The
/// script needs no page: anything that can run JavaScript, such as a `JSContext`, can call its `tokenize`.
enum CodeTokenizer {
    /// Every name a code block can give for its language. Others stay plain; nothing is guessed.
    private static let names = [
        "swift": "swift",
        "javascript": "javascript js jsx mjs cjs node typescript ts tsx mts cts",
        "python": "python py python3 py3",
        "go": "go golang",
        "rust": "rust rs",
        "c": "c h cpp c++ cc cxx hpp hh objective-c objectivec objc obj-c objective-c++ objc++ mm",
        "csharp": "csharp c# cs",
        "java": "java",
        "kotlin": "kotlin kt kts",
        "ruby": "ruby rb",
        "php": "php",
        "shell": "shell sh bash zsh ksh",
        "console": "console shell-session shellsession sh-session",
        "sql": "sql mysql postgres postgresql psql pgsql plpgsql sqlite tsql",
        "json": "json jsonc json5 jsonl ndjson geojson webmanifest",
        "yaml": "yaml yml",
        "toml": "toml ini",
        "markup": "html htm xhtml xml svg plist vue svelte rss xsd xslt",
        "css": "css scss less",
        "diff": "diff patch udiff",
        "dockerfile": "dockerfile docker containerfile",
        "markdown": "markdown md",
    ]
    static let languages = names.reduce(into: [String: String]()) { all, entry in
        for name in entry.value.split(separator: " ") { all[String(name)] = entry.key }
    }

    /// The language that a fence such as "```JS {1,3}" or "```rust,no_run" names. The script has the same rule.
    static func language(named name: String) -> String? {
        languages[name.prefix { !" \t{,:;".contains($0) }.lowercased()]
    }

    /// Defines `languageNamed(name)` and `tokenize(text, language, from, to)`.
    ///
    /// `tokenize` returns `tokens`, a flat list of start, end and kind, in order and without overlaps. It is a pure
    /// function. A long text can be done in pieces: it stops at the first line at or after `to` that is not inside a
    /// string or comment, and `end` says where. `points` lists all such lines it has passed. What comes before a point
    /// does not depend on what comes after it, so after an edit work can go on from the last point before the edit.
    ///
    /// Documents are untrusted, so the time must stay proportional to the length. Every step moves forward. A search
    /// that can fail is limited to a few characters, or `dead` remembers how far it is useless to try again.
    static let script = #"""
    const languageNames = new Map([\#(languages.sorted { $0.key < $1.key }.map { "['\($0.key)','\($0.value)']" }.joined(separator: ","))]);
    const languageNamed = name => languageNames.get(name.split(/[ \t{,:;]/, 1)[0].toLowerCase());

    const tokenize = (() => {
      // Something with a start and an end. `after` must match the character before it. One that is not `multi` must
      // end on its line, or else its start is an ordinary character. A `hole` such as ${…} may hold the closing mark.
      const region = (kind, open, close, more) => ({ kind, open, close, escapes: false, ...more });
      const comment = (open, more) => region('comment', open, '\n', more);
      const string = (open, more) => region('string', open, open, { escapes: true, ...more });
      const text3 = open => string(open, { multi: true });
      const apostrophe = more => string("'", { after: /\W/, ...more }); // not the one in "don't"
      // The end depends on the start. `more` gets the match.
      const matched = (chars, re, more) => ({ chars, re, more });
      const rule = (chars, re, kind, after) => ({ chars, re, kind, after });

      const slashes = comment('//'), stars = region('comment', '/*', '*/', { multi: true });
      const nested = region('comment', '/*', '*/', { multi: true, nests: true });
      const hash = comment('#', { after: /[\s;(]/ });
      const dollarHole = { hole: ['$', '{', '}'] };
      const regex = { chars: '/', regex: /\/(?![*\/])(?:[^\/\\\n\[]|\\[^\n]|\[(?:[^\]\\\n]|\\[^\n])*\])+\/[a-z]*/y };
      const variable = rule('$', /\$(?:\w+|\{[^}\n]{0,80}\}|[@*#?$!-])/y, 'constant');
      const heredoc = (re, after) => ({ chars: '<', re, after, heredoc: true });

      function language({ items = [], keywords = '', constants = '', ...rest }) {
        const words = new Map(), byChar = new Map();
        for (const w of keywords.split(' ')) words.set(w, 'keyword');
        for (const w of constants.split(' ')) words.set(w, 'constant');
        for (const item of items) {
          for (const c of item.chars ?? item.open[0]) {
            const code = c.charCodeAt(0);
            if (!byChar.has(code)) byChar.set(code, []);
            byChar.get(code).push(item);
          }
        }
        return { word: /[A-Za-z_$\u0080-\uffff][\w$\u0080-\uffff]*/y, starts: [], ...rest, words, byChar };
      }
      const code = { calls: true, types: true };
      const css = {
        items: [stars, comment('//', { after: /[\s;{}]/ }), string('"'), string("'"),
          rule('@', /@[-\w]+/y, 'keyword'), rule('!', /![a-z]+/y, 'keyword'), rule('$', /\$[-\w]+/y, 'constant'),
          rule('#', /#[\da-fA-F]{3,8}(?![-\w])/y, 'constant'), rule('.#&', /[.#&](?!\d)[-\w]*/y, 'function'),
          rule('-abcdefghijklmnopqrstuvwxyz', /[-a-z][-\w]*(?=[ \t]{0,9}:[^;{}\n]{0,200}(?:[;}\n]|$))/y, 'constant', /[\s;{]/)],
        word: /[A-Za-z_\u0080-\uffff][-\w\u0080-\uffff]*/y, calls: true,
        starts: [[/([a-z][-\w]*)(?=[ \t]{0,9}[,{>+~.:#\[ ])(?![-\w]*[ \t]{0,9}:[^;{}\n]{0,200}(?:[;}\n]|$))/y, ['name']]],
      };
      const shell = {
        items: [hash, heredoc(/<<-?[ \t]{0,9}(["']?)([A-Za-z_]\w{0,40})\1/y, /[^<\d)]/),
          region('string', "$'", "'", { escapes: true, multi: true }), string('"', { multi: true, hole: ['$', '(', ')'] }),
          region('string', "'", "'", { multi: true, after: /\W/ }), variable],
        word: /[A-Za-z_\u0080-\uffff][-\w.\/\u0080-\uffff]*/y,
        keywords: 'if then else elif fi for in do done while until case esac function select time return break continue exit local export declare typeset readonly unset shift source alias set eval exec trap',
        constants: 'true false',
      };

      const languages = {
        swift: { ...code,
          items: [slashes, nested,
            matched('#', /(#{1,8})("""|")/y, m => region('string', '', m[2] + m[1], { multi: true })),
            string('"""', { multi: true, hole: ['\\', '(', ')'] }), string('"', { hole: ['\\', '(', ')'] }),
            rule('@#', /[@#][A-Za-z]\w*/y, 'keyword')],
          keywords: 'actor any as associatedtype async await borrowing break case catch class consuming continue convenience default defer deinit didSet do dynamic each else enum extension fallthrough fileprivate final for func get guard if import in indirect infix init inout internal is isolated lazy let macro mutating nonisolated nonmutating open operator optional override package postfix precedencegroup prefix private protocol public repeat required rethrows return sending set some static struct subscript super switch throw throws try typealias unowned var weak where while willSet',
          constants: 'true false nil self Self' },
        javascript: { ...code,
          items: [slashes, stars, string('`', { multi: true, ...dollarHole }), string('"'), apostrophe(), regex,
            rule('<', /<\/[A-Za-z][\w.:-]*/y, 'name'), rule('<', /<[A-Za-z][\w.:-]*/y, 'name', /[^\w)\]]/), rule('@', /@\w+/y, 'function')],
          keywords: 'abstract as async await break case catch class const continue debugger declare default delete do else enum export extends finally for from function get if implements import in infer instanceof interface is keyof let namespace new of override private protected public readonly return satisfies set static super switch throw try type typeof unique var void while with yield any boolean never number object string symbol unknown bigint',
          constants: 'true false null undefined NaN Infinity this' },
        python: { ...code,
          items: [comment('#'),
            matched('rbufRBUF', /[rbuf]{1,2}("""|'''|"|')/iy, m => string(m[1], { multi: m[1].length > 1 })),
            text3('"""'), text3("'''"), string('"'), string("'"), rule('@', /@[\w.]+/y, 'function', /\s/)],
          keywords: 'and as assert async await break case class continue def del elif else except finally for from global if import in is lambda match nonlocal not or pass raise return try type while with yield',
          constants: 'True False None self cls' },
        go: { ...code,
          items: [slashes, stars, region('string', '`', '`', { multi: true }), string('"'), string("'")],
          keywords: 'break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var any bool byte comparable complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string uint uint8 uint16 uint32 uint64 uintptr',
          constants: 'true false nil iota' },
        rust: { ...code,
          items: [slashes, nested,
            matched('br', /b?r(#{0,16})"/y, m => region('string', '', '"' + m[1], { multi: true })), string('"', { multi: true }),
            rule("'", /'(?:[^'\\\n]|\\[^\n][^'\n]{0,10})'/y, 'string'), rule("'", /'[A-Za-z_]\w*/y, 'type'),
            rule('#', /#!?\[[^\]\n]{0,200}\]/y, 'function'),
            rule('abcdefghijklmnopqrstuvwxyz', /[a-z][a-z\d_]{0,60}!(?=[(\[{ ])/y, 'function')],
          keywords: 'as async await break const continue crate dyn else enum extern fn for if impl in let loop macro_rules match mod move mut pub ref return static struct super trait type union unsafe use where while bool char f32 f64 i8 i16 i32 i64 i128 isize str u8 u16 u32 u64 u128 usize',
          constants: 'true false self Self' },
        c: { ...code,
          items: [slashes, stars,
            matched('R', /R"([^()\s\\"]{0,16})\(/y, m => region('string', '', ')' + m[1] + '"', { multi: true })),
            region('string', '@"', '"', { escapes: true }), string('"'), apostrophe(), rule('@', /@[a-z]\w*/y, 'keyword')],
          starts: [[/([ \t]*#[ \t]*(?:include|import))([ \t]*<[^>\n]{0,200}>)/y, ['keyword', 'string']], [/([ \t]*#[ \t]*[a-z]+)/y, ['keyword']]],
          keywords: 'alignas alignof asm auto bool break case catch char char8_t char16_t char32_t class co_await co_return co_yield concept const consteval constexpr constinit const_cast continue decltype default delete do double dynamic_cast else enum explicit export extern final float for friend goto id if inline instancetype int int8_t int16_t int32_t int64_t long mutable namespace new noexcept operator override private protected public register reinterpret_cast requires restrict return short signed sizeof size_t ssize_t static static_assert static_cast struct switch template thread_local throw try typedef typeid typename uint8_t uint16_t uint32_t uint64_t union unsigned using virtual void volatile wchar_t while',
          constants: 'true false nullptr nil this self super YES NO NULL' },
        csharp: { ...code,
          items: [slashes, stars, matched('$', /\$*"""/y, () => text3('"""')), text3('"""'),
            matched('$@', /(?:\$@|@\$?)"/y, () => region('string', '', '"', { multi: true })), region('string', '$"', '"', { escapes: true }),
            string('"'), string("'")],
          starts: [[/([ \t]*#[ \t]*[a-z]+)/y, ['keyword']]],
          keywords: 'abstract as async await base bool break byte case catch char checked class const continue decimal default delegate do double dynamic else enum event explicit extern finally fixed float for foreach get global goto if implicit in init int interface internal is lock long nameof namespace new not object operator or out override params partial private protected public readonly record ref required return sbyte sealed set short sizeof stackalloc static string struct switch throw try typeof uint ulong unchecked unsafe ushort using value var virtual void volatile when where while with yield',
          constants: 'true false null this' },
        java: { ...code,
          items: [slashes, stars, text3('"""'), string('"'), string("'"), rule('@', /@[\w.]+/y, 'function')],
          keywords: 'abstract assert boolean break byte case catch char class const continue default do double else enum extends final finally float for goto if implements import instanceof int interface long native new non-sealed package permits private protected public record return sealed short static strictfp super switch synchronized throw throws transient try var void volatile while yield',
          constants: 'true false null this' },
        kotlin: { ...code,
          items: [slashes, nested, region('string', '"""', '"""', { multi: true, ...dollarHole }), string('"', dollarHole), string("'"),
            rule('@', /@[\w.:]+/y, 'function')],
          keywords: 'abstract actual annotation as break by catch class companion const constructor continue crossinline data do else enum expect external final finally for fun get if import in infix init inline inner interface internal is lateinit noinline object open operator out override package private protected public reified return sealed set super suspend tailrec throw try typealias val value var vararg when where while',
          constants: 'true false null this it' },
        ruby: { ...code,
          items: [comment('#'), heredoc(/<<[-~](["']?)([A-Za-z_]\w{0,40})\1/y),
            string('"', { multi: true, hole: ['#', '{', '}'] }), apostrophe({ multi: true }), string('`'), regex,
            rule(':', /:[A-Za-z_]\w*[?!]?/y, 'constant', /[^:\w]/), rule('@$', /(?:@{1,2}|\$)\w+/y, 'constant')],
          starts: [[/(=begin)(?=\s|$)/y, ['comment'], '\n=end']],
          word: /[A-Za-z_\u0080-\uffff][\w\u0080-\uffff]*(?:[?!](?!=))?/y,
          keywords: 'alias and attr_accessor attr_reader attr_writer begin break case class def defined? do else elsif end ensure extend for if in include loop module next not or prepend private protected public raise redo require require_relative rescue retry return super then undef unless until when while yield',
          constants: 'true false nil self' },
        php: { ...code,
          items: [rule('#', /#\[/y), comment('#'), slashes, stars, heredoc(/<<<[ \t]{0,9}(["']?)([A-Za-z_]\w{0,40})\1/y),
            rule('<?', /<\?(?:php|=)?|\?>/y, 'keyword'), string('"', { multi: true }), apostrophe({ multi: true }), rule('$', /\$\w+/y)],
          keywords: 'abstract and array as bool break callable case catch class clone const continue declare default do echo else elseif empty enddeclare endfor endforeach endif endswitch endwhile enum extends final finally float fn for foreach function global goto if implements include include_once instanceof insteadof int interface isset list match mixed namespace never new object or print private protected public readonly require require_once return static string switch throw trait try unset use var void while xor yield',
          constants: 'true false null self parent TRUE FALSE NULL' },
        shell,
        // Only what follows a prompt is a command; the rest is what it printed.
        console: { ...shell, prompt: /[$%>] /y },
        sql: { calls: true, ignoreCase: true,
          items: [comment('--'), stars, region('string', "'", "'", { multi: true }), string('"', { escapes: false }), string('`', { escapes: false })],
          keywords: 'add all alter analyze and any as asc autoincrement auto_increment begin between by cascade case check collate column commit conflict constraint create cross current cursor database declare default delete desc distinct do drop each else elsif end except exists explain fetch filter first following for foreign from full function grant group having if ignore ilike in index inner insert intersect into is isnull join key language last lateral left like limit loop materialized natural not notnull nulls of offset on only or order outer over partition plpgsql preceding primary procedure range recursive references rename replace restrict return returning returns revoke right rollback row rows schema select sequence set table temp temporary then to transaction trigger truncate union unique update using vacuum values view when where while window with without bigint bigserial binary bit blob boolean bool bytea char character date datetime decimal double float int integer interval json jsonb money numeric precision real serial smallint text time timestamp timestamptz tinyint uuid varchar varying zone',
          constants: 'true false null' },
        json: { items: [slashes, stars, string('"', { key: true }), string("'", { key: true })], constants: 'true false null NaN Infinity' },
        yaml: {
          items: [hash, string('"', { after: /[^\w]/ }), region('string', "'", "'", { after: /\W/ }), rule('&*!', /[&*!][\w!.\/-]+/y, 'type', /\s/)],
          starts: [[/([ \t]*(?:- +)*)("[^"\n]{0,200}"|'[^'\n]{0,200}'|[^\s#:'"\-&*!|>%@`\[\]{},][^:\n]{0,200}?)(?=:(?:\s|$))/y, [null, 'name']]],
          word: /[A-Za-z_\u0080-\uffff][-\w.\/:@\u0080-\uffff]*/y,
          constants: 'true false null yes no on off True False Yes No' },
        toml: {
          items: [hash, text3('"""'), region('string', "'''", "'''", { multi: true }), string('"'), region('string', "'", "'")],
          starts: [[/([ \t]*\[{1,2}[^\]\n]{0,200}\]{1,2})/y, ['type']], [/([ \t]*;[^\n]*)/y, ['comment']],
            [/([ \t]*)("[^"\n]{0,200}"|'[^'\n]{0,200}'|[\w.-]+)(?=[ \t]*=)/y, [null, 'name']]],
          constants: 'true false inf nan' },
        markup: { markup: true, items: [region('comment', '<!--', '-->', { multi: true }), region('string', '<![CDATA[', ']]>', { multi: true }),
          { chars: '<', tag: true }, rule('&', /&#?\w{1,32};/y, 'constant')] },
        css,
        diff: { starts: [[/((?:diff|index|---|\+\+\+|new file|deleted file|similarity|rename|Index:)(?= )[^\n]*)/y, ['comment']],
          [/(@@[^\n]*)/y, ['function']], [/([+>][^\n]*)/y, ['inserted']], [/([-<][^\n]*)/y, ['deleted']]], plain: true },
        dockerfile: {
          items: [string('"', { multi: true }), region('string', "'", "'", { multi: true, after: /\W/ }), variable],
          starts: [[/([ \t]*#[^\n]*)/y, ['comment']],
            [/([ \t]*(?:ADD|ARG|CMD|COPY|ENTRYPOINT|ENV|EXPOSE|FROM|HEALTHCHECK|LABEL|MAINTAINER|ONBUILD|RUN|SHELL|STOPSIGNAL|USER|VOLUME|WORKDIR))(?=\s)/iy, ['keyword']]],
          word: shell.word, keywords: 'AS as' },
        markdown: { plain: true,
          items: [region('string', '```', '```', { multi: true }), region('string', '`', '`'), region('type', '**', '**'),
            region('comment', '<!--', '-->', { multi: true }), rule('[', /\[[^\]\n]{0,100}\]\([^)\s]{0,200}\)/y, 'constant')],
          starts: [[/( {0,3}#{1,6}[ \t][^\n]*)/y, ['constant']], [/([ \t]*>)/y, ['name']], [/([ \t]*(?:[-*+]|\d{1,9}[.)]))(?=[ \t])/y, ['type']]] },
      };
      for (const name in languages) languages[name] = language(languages[name]);

      const number = /(?:0[xX][\da-fA-F_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?)[a-zA-Z%]*/y;
      const attribute = /[\s=\/]+|"[^"]*"?|'[^']*'?|[^\s"'<>=\/]+/y;
      const at = (re, text, i) => { re.lastIndex = i; return re.exec(text); };

      // The end of a region whose inside starts at i. Negative if it has none: then ~end is where the search stopped.
      function close(text, i, r) {
        const first = r.close.charCodeAt(0), n = text.length, [sign, open, shut] = r.hole ?? [];
        if (!r.escapes && !r.hole && !r.nests && r.multi) {
          const end = text.indexOf(r.close, i);
          return end < 0 ? n : end + r.close.length;
        }
        for (let depth = 0, level = 0; i < n; i++) {
          const c = text.charCodeAt(i);
          if (c === 10 && !r.multi) return ~i;
          if (sign && text[i] === sign && text[i + 1] === open) { depth++; i++; }
          else if (c === 92 && r.escapes) i++;
          else if (depth) { if (text[i] === open) depth++; else if (text[i] === shut) depth--; }
          else if (r.nests && text.startsWith(r.open, i)) { level++; i++; }
          else if (c === first && text.startsWith(r.close, i)) {
            if (!level--) return i + r.close.length;
            i += r.close.length - 1;
          }
        }
        return r.multi ? n : ~n;
      }

      return function tokenize(text, name, from = 0, to = text.length) {
        const lang = Object.hasOwn(languages, name) ? languages[name] : null, n = text.length;
        const tokens = [], points = [], dead = new Map();
        if (!lang) return { tokens, points, end: n };
        let i = from, tag = null;
        const add = (start, end, kind) => {
          if (kind && end > start) tokens.push(start, Math.min(end, n), kind);
          return end;
        };
        // A string that runs to the end of the line, or to the closing mark. Returns -1 if this is not one.
        function enter(item, start, inside, r) {
          if (r.close === '\n') {
            const end = text.indexOf('\n', inside);
            return add(start, end < 0 ? n : end, r.kind);
          }
          if (dead.get(item) > start) return -1;
          const end = close(text, inside, r);
          if (end < 0) { dead.set(item, ~end); return -1; }
          return add(start, end, r.key && at(/[ \t]{0,20}:/y, text, end) ? 'name' : r.kind);
        }
        function markup(start) {
          const head = at(/<([\/?!]?)([A-Za-z][\w:.-]*)/y, text, start);
          if (!head) return -1;
          let i = add(start, start + head[0].length, 'name'), last = '', m;
          while (i < n && (m = at(attribute, text, i))) {
            const quoted = m[0][0] === '"' || m[0][0] === "'";
            if (!/[\s=\/]/.test(m[0][0])) add(i, i + m[0].length, quoted || last.includes('=') ? 'string' : 'constant');
            last = m[0];
            i += last.length;
          }
          if (text[i] !== '>') return i;
          i = add(i, i + 1, 'name');
          const inner = { script: 'javascript', style: 'css' }[head[1] ? '' : head[2].toLowerCase()];
          if (!inner || last.endsWith('/')) return i;
          const end = at(inner === 'css' ? /<\/style/gi : /<\/script/gi, text, i)?.index ?? n;
          const found = tokenize(text.slice(i, end), inner).tokens;
          for (let t = 0; t < found.length; t += 3) add(i + found[t], i + found[t + 1], found[t + 2]);
          return end;
        }
        function startsRegex(i) {
          let j = i - 1;
          while (j >= 0 && (text[j] === ' ' || text[j] === '\t')) j--;
          return j < 0 || '(,=:[!&|?{};+-*%~^<>\n'.includes(text[j]) || /\b(?:return|case|when|if|and|or)$/.test(text.slice(Math.max(0, j - 9), j + 1));
        }
        function use(item, i) {
          if (item.after && i > 0 && !item.after.test(text[i - 1])) return -1;
          if (item.tag) return markup(i);
          if (item.open) return text.startsWith(item.open, i) ? enter(item, i, i + item.open.length, item) : -1;
          if (item.regex) {
            if (dead.get(item) > i || !startsRegex(i)) return -1;
            const m = at(item.regex, text, i);
            if (m) return add(i, i + m[0].length, 'string');
            const end = text.indexOf('\n', i);
            dead.set(item, end < 0 ? n : end);
            return -1;
          }
          const m = at(item.re, text, i);
          if (!m) return -1;
          const end = i + m[0].length;
          if (item.more) return enter(item, i, end, item.more(m));
          if (item.heredoc) tag = m[2];
          return add(i, end, item.heredoc ? 'string' : item.kind);
        }
        // The text of a heredoc starts below the line that announces it.
        function heredocEnd(i) {
          for (let j = i; (j = text.indexOf(tag, j)) >= 0; j += tag.length) {
            let k = j - 1;
            while (text[k] === ' ' || text[k] === '\t') k--;
            if (text[k] === '\n' && !/\w/.test(text[j + tag.length] ?? '')) return j + tag.length;
          }
          return n;
        }

        scan: while (i < n) {
          if (i === 0 || text.charCodeAt(i - 1) === 10) {
            if (i >= to) break;
            points.push(i);
            if (lang.prompt) {
              const m = at(lang.prompt, text, i);
              if (!m) {
                const end = text.indexOf('\n', i);
                if (text[i] === '#') add(i, end < 0 ? n : end, 'comment');
                i = end < 0 ? n : end + 1;
                continue;
              }
              i += m[0].length;
            }
            for (const [re, kinds, until] of lang.starts) {
              const m = at(re, text, i);
              if (!m) continue;
              if (until) {
                const end = text.indexOf(until, i);
                i = add(i, end < 0 ? n : end + until.length, kinds[0]);
              } else kinds.forEach((kind, k) => { i = add(i, i + m[k + 1].length, kind); });
              continue scan;
            }
          }
          const c = text.charCodeAt(i);
          if (c === 10 && tag) { i = add(i, heredocEnd(i), 'string'); tag = null; continue; }
          if (c <= 32) { i++; continue; }
          const items = lang.byChar.get(c);
          if (items) {
            let end = -1;
            for (const item of items) if ((end = use(item, i)) >= 0) break;
            if (end >= 0) { i = end; continue; }
          }
          if (lang.plain || lang.markup) { i += c === 92 ? 2 : 1; continue; }
          if (c >= 48 && c <= 57) { i = add(i, i + at(number, text, i)[0].length, 'constant'); continue; }
          const isWord = c >= 97 && c <= 122 || c >= 65 && c <= 90 || c === 95 || c === 36 || c > 127;
          const word = isWord && at(lang.word, text, i)?.[0];
          if (!word) { i += c === 92 ? 2 : 1; continue; } // an escaped quote opens nothing
          let kind = text[i - 1] === '.' ? undefined : lang.words.get(lang.ignoreCase ? word.toLowerCase() : word);
          if (!kind && lang.types && c >= 65 && c <= 90) kind = /^[A-Z][A-Z\d_]+$/.test(word) ? 'constant' : 'type';
          if (!kind && lang.calls && text[i + word.length] === '(') kind = 'function';
          i = add(i, i + word.length, kind);
        }
        return { tokens, points, end: Math.min(i, n) };
      };
    })();
    """#
}
