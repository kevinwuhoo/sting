import AppKit
import JavaScriptCore

/// Runs the Vim engine of CodeMirror (`vim.js`, unchanged) in a JavaScript context that can do nothing but compute.
///
/// This is a security boundary. The context gets the functions in `VimHost.swift` and no more: they take and return
/// numbers, strings and booleans, and know nothing of files, addresses, processes or settings. It never gets an object of
/// ours. `VimBoundaryTests` compares what is in there with a fixed list.
///
/// There is one for the app, made when a key first needs it, because Vim's registers, macros and last search are the same
/// in every window. Each pane has its own cursor, mode, marks and jump list.
@MainActor final class VimEngine {
    static var shared: VimEngine {
        if let made { return made }
        let engine = VimEngine()
        made = engine
        return engine
    }
    private(set) static var made: VimEngine?
    static func discard() { made = nil }

    let context = JSContext()!
    /// What the adapter returned: the functions to call, by name.
    let app: JSValue
    private var functions: [String: JSValue] = [:]

    /// Whose call is running.
    private(set) var pane: VimPane!
    private(set) var isRunning = false
    private var failure: String?
    private var started: UInt64 = 0, lastLook: UInt64 = 0
    private var isStopped = false

    /// The longest that a command may keep the app waiting, in seconds. After half a second Escape stops it as well.
    static var limit = 5.0
    /// The same for searching while the user still types what to look for.
    static let searchLimit = 0.25
    private var currentLimit = limit

    /// `allowsMappings` is for the engine's own tests.
    init(allowsMappings: Bool = false) {
        context.name = "Vim keys"
        var engine = VimFile.engine
        // JavaScriptCore runs plain scripts, which cannot export.
        engine.replaceSubrange(engine.range(of: "export function initVim(")!, with: "function initVim(")
        context.evaluateScript(engine, withSourceURL: URL(string: "vim.js"))
        let adapter = context.evaluateScript("(" + VimFile.adapter + ")", withSourceURL: URL(string: "vim-adapter.js"))!
        let host = JSValue(newObjectIn: context)!
        app = adapter.call(withArguments: [host])
        context.exceptionHandler = { [weak self] _, error in
            let message = error?.toString() ?? "?"
            MainActor.assumeIsolated { if self?.failure == nil { self?.failure = message } }
        }
        define(in: host)
        app.invokeMethod("start", withArguments: [allowsMappings])
    }

    enum Outcome { case done(JSValue?), stopped, failed(String) }

    /// For the engine's own tests, whose script changes the text without going through `call`.
    var visitor: VimPane? {
        didSet { (pane, started, isStopped) = (visitor, DispatchTime.now().uptimeNanoseconds, false) }
    }

    /// Calls a function of the adapter for a pane. The pane comes first among its arguments.
    func call(_ name: String, for pane: VimPane, _ arguments: [Any] = [], limit: Double = limit) -> Outcome {
        precondition(!isRunning, "Vim's engine was called from within a call")
        isRunning = true
        self.pane = pane
        (failure, isStopped, currentLimit) = (nil, false, limit)
        started = DispatchTime.now().uptimeNanoseconds
        lastLook = started
        defer { (isRunning, self.pane) = (false, visitor) }
        let function = functions[name] ?? {
            let function = app.forProperty(name)!
            functions[name] = function
            return function
        }()
        let result = function.call(withArguments: [pane.id] + arguments)
        if isStopped { return .stopped }
        return failure.map(Outcome.failed) ?? .done(result)
    }

    /// Every function of the host goes through here, so a command that takes too long ends at the next one it calls.
    /// JavaScriptCore itself ends runaway recursion and regular expressions.
    func mayGoOn() -> Bool {
        guard pane != nil else { return false } // only for a call from outside `call`, which nothing makes
        if !isStopped {
            let now = DispatchTime.now().uptimeNanoseconds, seconds = Double(now &- started) / 1e9
            isStopped = seconds > currentLimit
            if !isStopped, seconds > 0.5, now &- lastLook > 50_000_000 {
                lastLook = now
                isStopped = NSApplication.shared.isActive && CGEventSource.keyState(.combinedSessionState, key: 53)
            }
        }
        if isStopped { context.exception = JSValue(newErrorFromMessage: "Stopped", in: context) }
        return !isStopped
    }
}

/// The texts of the two scripts, which are part of the program.
enum VimFile {
    static let engine = String(decoding: PackageResources.vim_js, as: UTF8.self)
    static let adapter = String(decoding: PackageResources.vim_adapter_js, as: UTF8.self)
}
