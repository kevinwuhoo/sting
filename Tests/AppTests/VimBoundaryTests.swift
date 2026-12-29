import AppKit
import CryptoKit
import JavaScriptCore
import Testing
@testable import AppCore

/// The Vim engine is code that others wrote. These hold it to the version that was read and checked, and to the few
/// functions it needs. If one fails, do not just change the list: see AGENTS.md, and `VERSIONS.txt` next to the engine.
@Suite struct VimFilesTests {
    private static let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../..").standardized

    @Test(arguments: [
        ("Sources/AppCore/Resources/Vim/vim.js", "763dddb9adae610a3aa6aa518c7d2081e62ee1b11cdfaf4592e8f81719539722"),
        ("Sources/AppCore/Resources/Vim/codemirror-vim-LICENSE.txt", "aa8f65819a471c1a25fb3c0816c5a75e45f009b7899d292ee3cc70d9dbdd8f7e"),
        ("Tests/AppTests/Resources/vim_test.js", "b767986fd26bca38bb78f9ccc46cdc7020beb07f641a7a8b1b1c7f47217ccf44"),
    ]) func isTheFileThatWasChecked(path: String, hash: String) throws {
        let data = try Data(contentsOf: Self.root.appending(path: path))
        #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == hash)
        let notes = try String(contentsOf: Self.root.appending(path: "Sources/AppCore/Resources/Vim/VERSIONS.txt"), encoding: .utf8)
        #expect(notes.contains(hash))
    }

    /// What is in the program is the same file, and it gets no other change than losing its `export`.
    @Test func theProgramHasTheSameFile() throws {
        let file = try String(contentsOf: Self.root.appending(path: "Sources/AppCore/Resources/Vim/vim.js"), encoding: .utf8)
        #expect(VimFile.engine == file && file.components(separatedBy: "export ").count == 2 && file.contains("export function initVim("))
    }

    @Test func theAppShipsTheLicence() throws {
        #expect(try String(contentsOf: Self.root.appending(path: "scripts/build-app.sh"), encoding: .utf8).contains("codemirror-vim-LICENSE.txt"))
    }
}

@MainActor @Suite struct VimBoundaryTests {
    /// Every name that the scripts add to JavaScript's own.
    private static let globals: Set = ["window", "document", "navigator", "setTimeout", "clearTimeout", "initVim"]
    private static let hostFunctions: Set = [
        "length", "lineCount", "lineStart", "lineEnd", "lineAt", "text", "find", "replace", "undo", "isReadOnly",
        "select", "selectMany", "showCursor", "mode", "markMatches",
        "left", "top", "bottom", "offsetAt", "moveVertically", "rowEdge", "rowHeight", "show", "scrollTo", "scrollTop", "viewHeight", "viewWidth", "textHeight",
        "openPrompt", "setPrompt", "ask", "closePrompt", "say", "status", "showKeys",
        "save", "close", "saveAndClose", "readClipboard", "writeClipboard", "startTimer", "stopTimer",
    ]

    private func names(_ context: JSContext, _ object: String = "globalThis") -> Set<String> {
        Set(context.evaluateScript("Object.getOwnPropertyNames(\(object))")!.toArray() as! [String])
    }

    @Test func theContextHasNothingButTheListedNames() {
        let t = VimTyper("one two\n"), engine = VimEngine.shared
        defer { t.close() }
        t.keys("dw:s/two/three/<CR>u/o<CR>")
        #expect(names(engine.context).subtracting(names(JSContext())) == Self.globals)
        // The stand-ins for a browser are plain objects of the adapter's.
        #expect(names(engine.context, "navigator") == ["platform", "clipboard"] && names(engine.context, "document") == ["createElement", "createTextNode"])
        #expect(engine.context.evaluateScript("window === globalThis")!.toBool())
        for name in ["host", "app", "CodeMirror", "Vim", "fetch", "XMLHttpRequest", "WebSocket", "require", "process", "importScripts"] {
            #expect(engine.context.evaluateScript("typeof \(name)")!.toString() == "undefined", "\(name)")
        }
    }

    @Test func theHostHasOnlyTheListedFunctions() {
        let engine = VimEngine(), host = JSValue(newObjectIn: engine.context)!
        engine.define(in: host)
        engine.context.setObject(host, forKeyedSubscript: "testedHost" as NSString)
        #expect(names(engine.context, "testedHost") == Self.hostFunctions)
        #expect(engine.context.evaluateScript("Object.values(testedHost).every(f => typeof f === 'function')")!.toBool())
    }

    /// Calls each of them with too little and with nonsense. The answers are plain values, and nothing ends the app.
    @Test func theHostAnswersWithPlainValues() {
        let engine = VimEngine(), t = VimTyper("one\ntwo\n", engine: engine), host = JSValue(newObjectIn: engine.context)!
        defer { t.close() }
        VimPane.pasteboard = .withUniqueName()
        engine.define(in: host)
        engine.context.setObject(host, forKeyedSubscript: "testedHost" as NSString)
        t.keys("l")
        for arguments in ["", "-5, -5, -5, -5", "1e9, 1e9, 1e9, 1e9", "NaN, Infinity, -Infinity, {}", "'x', 'x', 'x', 'x'", "undefined, null, [], () => 1"] {
            engine.visitor = t.pane
            let kinds = engine.context.evaluateScript("[...new Set(Object.keys(testedHost).map(name => { const a = testedHost[name](\(arguments)); return a === null ? 'null' : typeof a; }))].sort().join()")!.toString()!
            engine.visitor = nil
            #expect(Set(kinds.split(separator: ",")).isSubset(of: ["boolean", "number", "string", "undefined"]), "\(kinds) for \(arguments)")
            t.pane.wish = nil
            t.pane.takeBack()
        }
        #expect(t.text == "one\ntwo\n")
    }

    /// Commands that would reach other files or programs, or read a configuration.
    @Test(arguments: ["e x.md", "e!", "r x.md", "!ls", "r !ls", "source x.vim", "w other.md", "wq other.md", "sav x.md", "map a b", "imap a b", "nnoremap a b", "unmap a", "colorscheme x", "cd /", "sh", "make"])
    func thereAreNoCommandsThatReachOut(command: String) {
        let t = VimTyper("one\ntwo\n")
        defer { t.close() }
        t.keys(":").keys(command.replacing("<", with: "<lt>")).keys("<CR>")
        #expect(t.text == "one\ntwo\n" && t.pane.wish == nil && !t.pane.message.isEmpty, "\(t.pane.message)")
        t.keys("ax<Esc>")
        #expect(t.text == "oxne\ntwo\n")
    }

    @Test func offMeansThatNothingExists() {
        let t = VimTyper("one\n")
        t.keys("x")
        #expect(VimEngine.made != nil && t.editor.bottomBar != nil)
        Preference.vimKeys.isOn = false
        t.view.applyVimKeys()
        VimEngine.discard()
        #expect(VimEngine.made == nil && t.view.vim == nil && t.editor.bottomBar == nil && !t.view.overlays.contains { $0 is VimPane })
        let plain = EditorView()
        #expect(plain.textView.vim == nil && VimEngine.made == nil)
        Preference.vimKeys.isOn = true
    }
}
