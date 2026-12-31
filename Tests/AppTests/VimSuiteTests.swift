import AppKit
import JavaScriptCore
import Testing
@testable import AppCore

/// The tests that come with the Vim engine, about 700 of them, run on real source panes.
@MainActor @Suite struct VimSuiteTests {
    /// Those that fail, and why. Anything else that fails, or one of these that passes, is news.
    static let knownFailures: [String: String] = {
        let tokens = "needs the syntax of a programming language", tags = "`it` and `at` need an HTML parser", folding = "Sting folds nothing"
        let modes = "CodeMirror's modes do not exist here", indent = "indents by the syntax of code, which Markdown has not"
        return [
            "vim_%_seek_skip": tokens, "vim_%_skip_comment": tokens, "vim_%_skip_string": tokens, "vim_ci\" for two strings": tokens,
            "vim_gcc": tokens, "vim_=": indent, "vim_._insert_o_indent": indent, "vim_s_visual_block": indent,
            "vim_dit_open_tag": tags, "vim_dit_inside_tag": tags, "vim_dit_close_tag": tags, "vim_dat_open_tag": tags, "vim_dat_inside_tag": tags, "vim_dat_close_tag": tags,
            "vim_j_with_folding": folding, "vim_k_with_folding": folding, "vim_ex_set_filetype": modes, "vim_ex_set_filetype_null": modes,
            "vim_<C-c>copy": "copying is Command-C on a Mac",
            "vim_?_nongreedy": "of two matches that overlap, `?` goes to the later one, as Vim does",
            "vim_HML": "a jump to a place far away puts it in the middle of the view, as Vim does",
            "vim_ex_imap": "letters in insert mode never reach the engine, and the app has no mappings",
            "vim_option_key_on_mac": "maps Option-V, and the app has no mappings",
            "vim_r_visual_block": "Tab indents by the app's own width",
        ]
    }()

    @Test func theEnginesOwnTestsPass() async throws {
        let run = SuiteRun()
        defer { run.close() }
        try await run.finish()
        for (name, error) in run.failures.sorted(by: { $0.key < $1.key }) where Self.knownFailures[name] == nil { Issue.record("\(name): \(error)") }
        for name in Self.knownFailures.keys.sorted() where run.failures[name] == nil { Issue.record("\(name) passes now") }
        print("Vim's own tests: \(run.passed) passed, \(run.failures.count) failed, \(run.expected) that upstream expects to fail")
    }
}

@MainActor private final class SuiteRun {
    private let engine = VimEngine(allowsMappings: true)
    private var typer: VimTyper?
    private var isDone = false
    private(set) var passed = 0, expected = 0, failures: [String: String] = [:]

    init() {
        let pasteboard = NSPasteboard.withUniqueName()
        VimPane.pasteboard = pasteboard
        let suite = JSValue(newObjectIn: engine.context)!
        func add(_ name: String, _ block: Any) { suite.setObject(block, forKeyedSubscript: name as NSString) }
        add("make", { [unowned self] in make($0) } as @convention(block) (String) -> Int)
        add("enter", { [unowned self] in
            guard let pane = typer?.pane else { return }
            pane.tellNotes()
            engine.visitor = pane
        } as @convention(block) () -> Void)
        add("leave", { [unowned self] in
            engine.visitor = nil
            typer?.pane.apply()
        } as @convention(block) () -> Void)
        add("setSize", { [unowned self] in setSize($0, $1) } as @convention(block) (Double, Double) -> Void)
        add("key", { [unowned self] in
            typer?.key($0)
            typer?.pane.bar?.searchIfDue()
        } as @convention(block) (String) -> Void)
        add("later", { run, delay in DispatchQueue.main.asyncAfter(deadline: .now() + delay / 1000) { run.call(withArguments: []) } } as @convention(block) (JSValue, Double) -> Void)
        add("clipboard", { pasteboard.string(forType: .string) ?? "" } as @convention(block) () -> String)
        add("setClipboard", { pasteboard.clearContents(); pasteboard.setString($0, forType: .string) } as @convention(block) (String) -> Void)
        add("end", { [unowned self] name, error, mayFail in
            if error.isEmpty { passed += 1 } else if mayFail { expected += 1 } else { failures[name] = String(error.prefix(300)) }
        } as @convention(block) (String, String, Bool) -> Void)
        add("finish", { [unowned self] in isDone = true } as @convention(block) () -> Void)

        let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Resources")
        func source(_ name: String) -> String { try! String(contentsOf: folder.appending(path: name), encoding: .utf8) }
        engine.context.evaluateScript(source("vim_test.js").replacing("export function vimTests", with: "function vimTests"))
        engine.context.evaluateScript("(" + source("vim-suite.js") + ")").call(withArguments: [engine.app, suite]).call(withArguments: [])
    }

    private func make(_ text: String) -> Int {
        close()
        let new = VimTyper(text, engine: engine)
        typer = new
        new.editor.hasVerticalScroller = false
        new.pane.run("selected", [0, 0])
        return new.pane.id
    }

    /// In the tests this is the size of the text without margins.
    private func setSize(_ width: Double, _ height: Double) {
        guard let typer else { return }
        let bar = typer.pane.bar!.frame.height
        typer.window.setContentSize(NSSize(width: width + 32, height: (height > 0 ? height : 400) + bar))
        typer.editor.tile()
    }

    func close() {
        typer?.close()
        typer = nil
    }

    func finish() async throws {
        let end = ContinuousClock.now + .seconds(50)
        while !isDone {
            try #require(ContinuousClock.now < end, "after \(passed + failures.count + expected) tests")
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
