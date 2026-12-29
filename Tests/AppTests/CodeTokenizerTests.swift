import Foundation
import JavaScriptCore
import Testing
@testable import AppCore
@testable import PreviewCore

/// Runs the tokenizer without a page.
@Suite(.serialized) struct CodeTokenizerTests {
    private let context: JSContext
    private let tokenize: JSValue

    init() throws {
        context = JSContext()
        context.evaluateScript(CodeTokenizer.script)
        #expect(context.exception == nil)
        tokenize = context.evaluateScript("tokenize")
    }

    /// The coloured parts, as "kind:text".
    private func parts(_ code: String, _ language: String) throws -> [String] {
        let name = try #require(CodeTokenizer.language(named: language))
        let tokens = tokenize.call(withArguments: [code, name]).forProperty("tokens").toArray()!
        #expect(context.exception == nil)
        let text = code as NSString
        return stride(from: 0, to: tokens.count, by: 3).map { i in
            let start = tokens[i] as! Int, end = tokens[i + 1] as! Int
            return "\(tokens[i + 2]):" + text.substring(with: NSRange(location: start, length: end - start))
        }
    }

    private static let samples: [(language: String, code: String, parts: [String])] = [
        ("swift", #"@State var x: Int = 0x1F // note"#, ["keyword:@State", "keyword:var", "type:Int", "constant:0x1F", "comment:// note"]),
        ("swift", #"print("a \(b["c"]) d", .default) /* a /* b */ c */"#,
         ["function:print", #"string:"a \(b["c"]) d""#, "comment:/* a /* b */ c */"]),
        ("swift", "let s = \"\"\"\n  \"hi\" // no\n  \"\"\"\nlet r = #\"a\\\"#", ["keyword:let", "string:\"\"\"\n  \"hi\" // no\n  \"\"\"", "keyword:let", "string:#\"a\\\"#"]),
        ("js", "const a = `x ${b(`y`)} z`; // it's", ["keyword:const", "string:`x ${b(`y`)} z`", "comment:// it's"]),
        ("js", #"x = a / b / c; y = /["'/]+/g.test('s')"#, [#"string:/["'/]+/g"#, "function:test", "string:'s'"]),
        ("jsx", "return <div id={1}>I don't</div>", ["keyword:return", "name:<div", "constant:1", "type:I", "name:</div"]),
        ("ts", "let m: Map<string> = null", ["keyword:let", "type:Map", "keyword:string", "constant:null"]),
        ("python", "@dec\ndef f(self): # x\n  return f'a' + '''b\n'c''' + r\"\\\"\"",
         ["function:@dec", "keyword:def", "function:f", "constant:self", "comment:# x", "keyword:return", "string:f'a'", "string:'''b\n'c'''", "string:r\"\\\"\""]),
        ("go", "func main() { s := `a\n\"` }", ["keyword:func", "function:main", "string:`a\n\"`"]),
        ("rust", "fn f<'a>(x: &'a str) { println!(\"{}\", 'x'); r#\"a\"b\"# }",
         ["keyword:fn", "type:'a", "type:'a", "keyword:str", "function:println!", "string:\"{}\"", "string:'x'", "string:r#\"a\"b\"#"]),
        ("c++", "#include <vector>\nint x = 1'000; auto s = R\"q(a)\"b)q\";",
         ["keyword:#include", "string: <vector>", "keyword:int", "constant:1", "constant:000", "keyword:auto", "string:R\"q(a)\"b)q\""]),
        ("objc", "NSString *s = @\"a\\\"b\"; @end", ["type:NSString", "string:@\"a\\\"b\"", "keyword:@end"]),
        ("c#", "var p = @\"C:\\\"; string s = $\"{x}\";", ["keyword:var", "string:@\"C:\\\"", "keyword:string", "string:$\"{x}\""]),
        ("java", "@Override public int f() { return 1.5e3f; }", ["function:@Override", "keyword:public", "keyword:int", "function:f", "keyword:return", "constant:1.5e3f"]),
        ("kotlin", "val s = \"a ${b(\"c\")} d\"", ["keyword:val", "string:\"a ${b(\"c\")} d\""]),
        ("ruby", "def ok?; @a = :sym; x <<~SQL\n  it's\nSQL\nend",
         ["keyword:def", "constant:@a", "constant::sym", "string:<<~SQL", "string:\n  it's\nSQL", "keyword:end"]),
        ("php", "<?php echo $class . 'x'; # y", ["keyword:<?php", "keyword:echo", "string:'x'", "comment:# y"]),
        ("sh", "if [ -f \"$x\" ]; then echo ${y} a#b; fi # c", ["keyword:if", "string:\"$x\"", "keyword:then", "constant:${y}", "keyword:fi", "comment:# c"]),
        ("bash", "cat <<'EOF' > f\nit's $x\nEOF\nexit 1", ["string:<<'EOF'", "string:\nit's $x\nEOF", "keyword:exit", "constant:1"]),
        ("console", "$ export A=1\nif this then\n$ exit", ["keyword:export", "constant:1", "keyword:exit"]),
        ("sql", "SELECT count(*) from t where a = 'it''s' -- x", ["keyword:SELECT", "function:count", "keyword:from", "keyword:where", "string:'it'", "string:'s'", "comment:-- x"]),
        ("json", #"{"a" : "b", "c": [1, true]}"#, [#"name:"a""#, #"string:"b""#, #"name:"c""#, "constant:1", "constant:true"]),
        ("yml", "on:\n  - name: don't # c\n    url: http://a#b\n    ok: true", ["name:on", "name:name", "comment:# c", "name:url", "name:ok", "constant:true"]),
        ("toml", "[a.b]\nkey = \"v\" # c\nn = 1", ["type:[a.b]", "name:key", "string:\"v\"", "comment:# c", "name:n", "constant:1"]),
        ("html", "<!-- x --><a href=\"y\" hidden>it's &amp;</a>", ["comment:<!-- x -->", "name:<a", "constant:href", "string:\"y\"", "constant:hidden", "name:>", "constant:&amp;", "name:</a", "name:>"]),
        ("html", "<script>let a = '<b>'</script>", ["name:<script", "name:>", "keyword:let", "string:'<b>'", "name:</script", "name:>"]),
        ("css", "body { color: #fff; }\na:hover, .b { margin: 1px }", ["name:body", "constant:color", "constant:#fff", "name:a", "function:.b", "constant:margin", "constant:1px"]),
        ("diff", "--- a/x\n@@ -1 +1 @@\n-old\n+new\n +same", ["comment:--- a/x", "function:@@ -1 +1 @@", "deleted:-old", "inserted:+new"]),
        ("dockerfile", "# x\nFROM a AS b\nRUN echo $C", ["comment:# x", "keyword:FROM", "keyword:AS", "keyword:RUN", "constant:$C"]),
        ("md", "# Hi\n- a `b` **c**\n> d", ["constant:# Hi", "type:-", "string:`b`", "type:**c**", "name:>"]),
    ]

    @Test func findsThePartsOfEachLanguage() throws {
        for sample in Self.samples {
            let found = try parts(sample.code, sample.language)
            #expect(found == sample.parts, "\(sample.language): \(sample.code)")
        }
        #expect(Set(Self.samples.compactMap { CodeTokenizer.language(named: $0.language) }) == Set(CodeTokenizer.languages.values))
    }

    @Test func knowsLanguagesByTheirUsualNamesOnly() {
        for (name, language) in ["Swift": "swift", "rust,no_run": "rust", "js{1,3}": "javascript", "C++": "c", "zsh": "shell", "yml": "yaml", "JS:app.js": "javascript"] {
            #expect(CodeTokenizer.language(named: name) == language)
            #expect(context.evaluateScript("languageNamed")!.call(withArguments: [name]).toString() == language)
        }
        for name in ["", "mermaid", "constructor", "__proto__", "swiftly", " swift"] {
            #expect(CodeTokenizer.language(named: name) == nil)
            #expect(context.evaluateScript("languageNamed")!.call(withArguments: [name]).isUndefined)
        }
        #expect(tokenize.call(withArguments: ["let a = 1", "constructor"]).forProperty("tokens").toArray()!.isEmpty)
    }

    /// Joins the samples into longer texts, cuts them anywhere, and expects the same colours as in one go.
    @Test func workCanStopAndGoOnAtAnyPoint() throws {
        let check = context.evaluateScript("""
            (text, name) => {
              const all = tokenize(text, name), want = JSON.stringify(all.tokens);
              for (let i = 1; i < all.tokens.length; i += 3) {
                if (all.tokens[i] <= all.tokens[i - 1] || all.tokens[i] > text.length || all.tokens[i + 2] < all.tokens[i]) return 'order';
              }
              const pieces = [];
              for (let at = 0; at < text.length;) { const r = tokenize(text, name, at, at + 1); if (r.end <= at) return 'stuck'; at = r.end; pieces.push(...r.tokens); }
              if (JSON.stringify(pieces) !== want) return 'pieces';
              for (const p of all.points) {
                const before = tokenize(text.slice(0, p) + 'x"\\'`*/', name).tokens, kept = [];
                for (let i = 0; i < before.length && before[i + 1] <= p; i += 3) kept.push(...before.slice(i, i + 3));
                if (JSON.stringify(kept.concat(tokenize(text, name, p).tokens)) !== want) return 'point ' + p;
              }
              return 'ok';
            }
            """)!
        for sample in Self.samples {
            let name = CodeTokenizer.language(named: sample.language)!
            let text = Self.samples.filter { CodeTokenizer.language(named: $0.language) == name }.map(\.code).joined(separator: "\n") + "\n" + sample.code
            #expect(check.call(withArguments: [text, name]).toString() == "ok", "\(name)")
            #expect(context.exception == nil)
        }
    }

    @Test func hostileCodeTakesTimeInProportionToItsLength() throws {
        // If the time grew with the square of the length, it would be seconds rather than milliseconds.
        let time = context.evaluateScript("""
            (part, name, n) => {
              tokenize(part.repeat(Math.ceil(n / part.length)).slice(0, n), name);
            }
            """)!
        // Processor time, because every suite runs at once.
        func milliseconds(_ part: String, _ name: String) -> UInt64 {
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            time.call(withArguments: [part, name, 20_000])
            return (clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1_000_000
        }
        let marks = ["\"", "'", "`", "/", "\\", "#", "$", "<", "<<A ", "<<-A\n", "<<<A\n", "{", "(", "[", "*", "/*", "*/", "\"\"\"", "'''", "r#", "r#\"", "R\"a(", "$(", "${", "\\(", "#{",
                     "<a ", "<a b='", "</", "<!--", "&a", "@", "- ", "a:", "a: ", "a=", " ", "\t", "\n", "a", "A", "1", "1e", "1.", "é", "😀", "-", "=begin\n", "**", "[a](", ".", "!", "//", "--"]
        var parts = marks + ["\"\\\"", "'\"", "\"'`", "(/[", "(/a", "(/\\", "a\n\"", "\"${", "\"$(\"", "`${`", "/*\"", "<script>", "<script></script>", "<style>a", "/**/", "a {b:c"]
        for a in marks.prefix(12) { for b in marks.prefix(12) where a != b { parts.append(a + b + " ") } }
        for name in Set(CodeTokenizer.languages.values).sorted() {
            for part in parts {
                let isFast = (1...3).contains { _ in milliseconds(part, name) < 100 }
                #expect(isFast, "\(name): \(part)")
            }
            #expect(context.exception == nil)
        }
        let long = ["\"" + String(repeating: "a", count: 200_000) + "\"", "(/" + String(repeating: "a", count: 200_000) + "/", String(repeating: "a", count: 200_000)]
        for text in long {
            _ = tokenize.call(withArguments: [text, "javascript"])
            #expect(context.exception == nil)
        }
    }
}
