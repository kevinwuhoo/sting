import AppKit
import JavaScriptCore

/// Everything the Vim engine can ask of the app. See `VimEngine` before adding to it: only numbers, strings and booleans,
/// and nothing that reaches beyond this document's text, its pane and the pasteboard.
extension VimEngine {
    func define(in host: JSValue) {
        func add(_ name: String, _ block: Any) { host.setObject(block, forKeyedSubscript: name as NSString) }

        // The text
        add("length", { [unowned self] in mayGoOn() ? pane.length : 0 } as @convention(block) () -> Int)
        add("lineCount", { [unowned self] in mayGoOn() ? pane.lineCount : 0 } as @convention(block) () -> Int)
        add("lineStart", { [unowned self] in mayGoOn() ? pane.lineStart($0) : 0 } as @convention(block) (Int) -> Int)
        add("lineEnd", { [unowned self] in mayGoOn() ? pane.lineEnd($0) : 0 } as @convention(block) (Int) -> Int)
        add("lineAt", { [unowned self] in mayGoOn() ? pane.line(at: $0) : 0 } as @convention(block) (Int) -> Int)
        add("text", { [unowned self] in mayGoOn() ? pane.text(from: $0, to: $1) : "" } as @convention(block) (Int, Int) -> String)
        add("find", { [unowned self] in mayGoOn() ? pane.find($0, from: $1, backwards: $2, ignoresCase: $3) : -1 } as @convention(block) (String, Int, Bool, Bool) -> Int)
        add("replace", { [unowned self] in mayGoOn() && pane.replace(from: $0, to: $1, with: $2) } as @convention(block) (Int, Int, String) -> Bool)
        add("undo", { [unowned self] in mayGoOn() ? pane.undo(isRedo: $0) : "" } as @convention(block) (Bool) -> String)
        add("isReadOnly", { [unowned self] in mayGoOn() ? !pane.textView.isEditable : true } as @convention(block) () -> Bool)

        // The selection and the cursor
        add("select", { [unowned self] in if mayGoOn() { pane.willSelect([($0, $1)]) } } as @convention(block) (Int, Int) -> Void)
        add("selectMany", { [unowned self] in if mayGoOn() { pane.willSelect(VimPane.pairs($0)) } } as @convention(block) (String) -> Void)
        add("showCursor", { [unowned self] in if mayGoOn() { pane.cursor = $0 } } as @convention(block) (Int) -> Void)
        add("mode", { [unowned self] in if mayGoOn() { pane.willEnter(VimMode($0, $1)) } } as @convention(block) (String, String) -> Void)
        add("markMatches", { [unowned self] in if mayGoOn() { pane.marksMatches = $0 } } as @convention(block) (Bool) -> Void)

        // Places in the pane
        add("left", { [unowned self] in mayGoOn() ? pane.place(of: $0).x : 0 } as @convention(block) (Int) -> Double)
        add("top", { [unowned self] in mayGoOn() ? pane.place(of: $0).top : 0 } as @convention(block) (Int) -> Double)
        add("bottom", { [unowned self] in mayGoOn() ? pane.place(of: $0).bottom : 0 } as @convention(block) (Int) -> Double)
        add("offsetAt", { [unowned self] in mayGoOn() ? pane.offset(x: $0, y: $1) : 0 } as @convention(block) (Double, Double) -> Int)
        add("moveVertically", { [unowned self] in mayGoOn() ? pane.moveVertically(from: $0, by: $1, pages: $2, x: $3) : 0 } as @convention(block) (Int, Int, Bool, Double) -> Int)
        add("rowEdge", { [unowned self] in mayGoOn() ? pane.rowEdge(at: $0, isEnd: $1) : 0 } as @convention(block) (Int, Bool) -> Int)
        add("rowHeight", { [unowned self] in mayGoOn() ? pane.rowHeight : 0 } as @convention(block) () -> Double)
        add("show", { [unowned self] in if mayGoOn() { pane.willShow($0) } } as @convention(block) (Int) -> Void)
        add("scrollTo", { [unowned self] in if mayGoOn() { pane.scroll(to: $0) } } as @convention(block) (Double) -> Void)
        add("scrollTop", { [unowned self] in mayGoOn() ? pane.scrollTop : 0 } as @convention(block) () -> Double)
        add("viewHeight", { [unowned self] in mayGoOn() ? pane.viewSize.height : 0 } as @convention(block) () -> Double)
        add("viewWidth", { [unowned self] in mayGoOn() ? pane.viewSize.width : 0 } as @convention(block) () -> Double)
        add("textHeight", { [unowned self] in mayGoOn() ? pane.textHeight : 0 } as @convention(block) () -> Double)

        // The bar below the text
        add("openPrompt", { [unowned self] in if mayGoOn() { pane.line = .prompt($0, $1) } } as @convention(block) (String, String) -> Void)
        add("setPrompt", { [unowned self] in if mayGoOn() { pane.setPrompt($0) } } as @convention(block) (String) -> Void)
        add("ask", { [unowned self] in if mayGoOn() { pane.line = .question($0) } } as @convention(block) (String) -> Void)
        add("closePrompt", { [unowned self] in if mayGoOn() { pane.closeLine() } } as @convention(block) () -> Void)
        add("say", { [unowned self] in if mayGoOn() { pane.message = $0 } } as @convention(block) (String) -> Void)
        add("status", { [unowned self] in if mayGoOn() { pane.status = $0 } } as @convention(block) (String) -> Void)
        add("showKeys", { [unowned self] in if mayGoOn() { pane.pendingKeys = $0 } } as @convention(block) (String) -> Void)

        // This document and the pasteboard
        add("save", { [unowned self] in if mayGoOn() { pane.wish = .save } } as @convention(block) () -> Void)
        add("close", { [unowned self] in if mayGoOn() { pane.wish = .close } } as @convention(block) () -> Void)
        add("saveAndClose", { [unowned self] in if mayGoOn() { pane.wish = .saveAndClose } } as @convention(block) () -> Void)
        add("readClipboard", { [unowned self] in mayGoOn() ? VimPane.readClipboard() : "" } as @convention(block) () -> String)
        add("writeClipboard", { [unowned self] in if mayGoOn() { VimPane.writeClipboard($0) } } as @convention(block) (String) -> Void)

        // The engine waits a little before it marks matches, for example. The function to call stays in the script.
        add("startTimer", { [unowned self] in if mayGoOn() { pane.startTimer($0, milliseconds: $1) } } as @convention(block) (Int, Double) -> Void)
        add("stopTimer", { [unowned self] in if mayGoOn() { pane.stopTimer($0) } } as @convention(block) (Int) -> Void)
    }
}
