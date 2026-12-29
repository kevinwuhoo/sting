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
    static let script = WebFile.text(PackageResources.code_tokenizer_js, [
        "LANGUAGES": languages.sorted { $0.key < $1.key }.map { "['\($0.key)','\($0.value)']" }.joined(separator: ","),
    ])
}
