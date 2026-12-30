import AppCore
import AppKit
import MarkdownCore
import TestCorpus

/// Types into the real window and times each stage. Excludes the window server and the display itself.
@MainActor func runAppBenchmarks(_ report: Report) async throws {
    NSApplication.shared.setActivationPolicy(.prohibited) // never take the keyboard from whoever is using the Mac
    // The first window pays for loading fonts and WebKit, which the launch benchmark covers.
    try await Session("warm up").close()

    struct Case { var name: String; var text: String; var keys: Int; var main, flush, preview, open: Double? }
    for c in [
        Case(name: "20 KB", text: Corpus.mixed(bytes: 20_000), keys: 60, main: 5, flush: 8.3, preview: 16.7, open: nil),
        Case(name: "100 KB", text: Corpus.mixed(bytes: 100_000), keys: 60, main: 5, flush: 8.3, preview: 16.7, open: nil),
        Case(name: "1 MB", text: Corpus.mixed(bytes: 1_000_000), keys: 60, main: 5, flush: 8.3, preview: 25, open: 450),
        Case(name: "1 MB unicode", text: Corpus.mixed(bytes: 1_000_000, unicode: true), keys: 30, main: 5, flush: 8.3, preview: 25, open: nil),
        Case(name: "10 MB", text: Corpus.mixed(bytes: 10_000_000), keys: 40, main: 16.7, flush: 16.7, preview: 250, open: nil),
        Case(name: "1 MB code block", text: Corpus.fence(bytes: 1_000_000), keys: 20, main: 5, flush: 8.3, preview: 120, open: nil),
        Case(name: "1 MB table", text: Corpus.table(bytes: 1_000_000), keys: 15, main: 8.3, flush: 16.7, preview: nil, open: nil),
    ] {
        let session = try await Session(c.text)
        report.add("open: window and text, \(c.name)", [session.editorOpen], budget: nil)
        // Includes creating the window and starting WebKit for it, not just rendering.
        report.add("open: full preview, \(c.name)", [session.previewOpen], budget: c.open)
        let keys = try await session.type(count: c.keys)
        report.add("key: insert and highlight, \(c.name)", keys.main, budget: c.main)
        report.add("copy text for rendering, \(c.name)", session.snapshot(count: 30), budget: c.main)
        report.add("key: until drawn, \(c.name)", keys.flush, budget: c.flush)
        report.add("key: until its block is laid out, \(c.name)", keys.preview, budget: c.preview)
        if ["20 KB", "1 MB", "10 MB"].contains(c.name) {
            let paragraphs = try await session.type("\n\nx", count: c.keys)
            report.add("new paragraph: until it is laid out, \(c.name)", paragraphs.preview, budget: c.preview.map { $0 * 2 })
            let fast = try await session.type(count: 90, every: 30)
            report.add("fast typing: until its block is laid out, \(c.name)", fast.preview, budget: nil)
            report.add("key: until a full render confirms it, \(c.name)", try await session.confirm(count: 12), budget: nil)
        }
        if usesVimKeys, ["1 MB", "10 MB"].contains(c.name) {
            // `x` and `dd` first: they delete what the rows above typed, so every press has something to delete.
            for command in ["x", "dd", "j", "w"] { report.add("Vim \(command): until drawn, \(c.name)", try await session.command(command, count: 40), budget: nil) }
        }
        if c.name == "1 MB" {
            report.add("scroll: jump to a line and draw, \(c.name)", session.jump(count: 100), budget: 16.7)
            report.note(String(format: "memory with 1 MB open: app %.0f MB, preview process %.0f MB", footprint(getpid()), footprint(session.webProcess)))
        }
        session.close()
        try await Task.sleep(for: .milliseconds(200))
    }
}

/// Starts the real program repeatedly.
@MainActor func runLaunchBenchmarks(_ report: Report) throws {
    let small = try launch(Corpus.mixed(bytes: 20_000), report)
    report.add("launch: window with text", small.editor, budget: 400)
    report.add("launch: preview ready", small.preview, budget: 800)
    let large = try launch(Corpus.mixed(bytes: 1_000_000), report)
    report.add("launch: window with text, 1 MB", large.editor, budget: 400)
    report.add("launch: first screen of preview, 1 MB", large.screen, budget: 500)
    report.add("launch: preview ready, 1 MB", large.preview, budget: 800)
}

@MainActor private func launch(_ text: String, _ report: Report) throws -> (editor: [Double], screen: [Double], preview: [Double]) {
    let program = URL(filePath: CommandLine.arguments[0]).deletingLastPathComponent().appending(path: "Sting")
    let file = FileManager.default.temporaryDirectory.appending(path: "bench-\(getpid()).md")
    try Data(text.utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    var editor: [Double] = [], screen: [Double] = [], preview: [Double] = []
    for run in 0...10 {
        let process = Process(), pipe = Pipe()
        process.executableURL = program
        process.arguments = [file.path(percentEncoded: false)] + lineNumbers.flatMap { ["-\($0)", "YES"] } + (usesVimKeys ? ["-usesVimKeys", "YES"] : [])
        process.environment = ProcessInfo.processInfo.environment.merging(["STING_TRACE_LAUNCH": "1"]) { $1 }
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let limit = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: limit)
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        limit.cancel()
        let values = output.split(whereSeparator: { " =\n".contains($0) }).compactMap { Double($0) }
        guard values.count == 3 else { report.note("launch \(run) did not report: \(output)"); continue }
        if run == 0 { continue } // reads the program from disk
        editor.append(values[0])
        screen.append(values[1])
        preview.append(values[2])
    }
    return (editor, screen, preview)
}

@MainActor private final class Session {
    struct Keys { var main: [Double] = [], flush: [Double] = [], preview: [Double] = [] }

    private let document = MarkdownDocument()
    private let controller: DocumentWindowController
    private var window: NSWindow { controller.window! }
    private(set) var editorOpen = 0.0, previewOpen = 0.0
    private var pressed: [Int: Double] = [:]
    private var latencies: [Double] = []

    init(_ text: String) async throws {
        let data = Data(text.utf8), start = now()
        try document.read(from: data, ofType: MarkdownDocument.typeName)
        document.makeWindowControllers()
        controller = document.windowController!
        window.setFrame(NSRect(x: 60, y: 60, width: 1200, height: 800), display: true)
        controller.showWindow(nil)
        window.orderFrontRegardless()
        draw()
        editorOpen = now() - start
        while controller.pipeline == nil { await Task.yield() }
        controller.preview!.keepRenderingWhenHidden()
        try await settle()
        previewOpen = now() - start

        let pipeline = controller.pipeline!, previous = pipeline.onShown
        pipeline.onShown = { [weak self] generation in
            previous(generation)
            guard let self else { return }
            for (g, t) in pressed where g <= generation { latencies.append(now() - t); pressed[g] = nil }
        }
    }

    private func draw() {
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
    }

    private func settle() async throws {
        let deadline = now() + 20_000
        while controller.pipeline!.confirmedGeneration != controller.pipeline!.generation {
            guard now() < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    /// Includes the pause that the full render waits for.
    func confirm(count: Int) async throws -> [Double] {
        var times: [Double] = []
        for _ in 0..<count {
            let start = now()
            controller.editor.textView.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle()
            times.append(now() - start)
        }
        return times
    }

    func type(_ key: String = "x", count: Int, every interval: Int = 100) async throws -> Keys {
        let text = controller.editor.textView, length = text.string.utf16.count
        let middle = (text.string as NSString).range(of: "\n", range: NSRange(location: length / 2, length: length - length / 2)).location - 2
        text.setSelectedRange(NSRange(location: middle, length: 0))
        text.scrollRangeToVisible(NSRange(location: middle, length: 0))
        if usesVimKeys, !isInserting { press("i") }
        isInserting = true
        draw()
        try await Task.sleep(for: .milliseconds(400))
        var keys = Keys()
        for i in -3..<count { // the first few warm up
            let start = now()
            pressed[controller.pipeline!.generation + 1] = start
            autoreleasepool {
                if sendsKeys, key.count == 1 { press(key) } else { text.insertText(key, replacementRange: NSRange(location: NSNotFound, length: 0)) }
            }
            let main = now() - start
            draw()
            if i >= 0 { keys.main.append(main); keys.flush.append(now() - start) }
            precondition(text.selectedRange().location == middle + (i + 4) * key.utf16.count, "the caret moved")
            if i == -1 { try await settle(); latencies = [] }
            try await Task.sleep(for: .milliseconds(max(1, interval - Int(now() - start))))
        }
        try await settle()
        keys.preview = latencies
        return keys
    }

    /// With Vim keys: whether they are in insert mode.
    private var isInserting = false

    private func press(_ key: String) {
        controller.editor.textView.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                                  characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: key == "\u{1b}" ? 53 : 7)!)
    }

    /// A command of Vim's in normal mode, all its keys together, as far apart as the keys above: what the app puts off
    /// after an edit has to happen in between, or every second press would be quick and the next one slow.
    /// Stops if a press does nothing, which would be quick and say nothing.
    func command(_ keys: String, count: Int, every interval: Int = 100) async throws -> [Double] {
        if isInserting { press("\u{1b}") }
        isInserting = false
        let text = controller.editor.textView
        var times: [Double] = []
        for _ in 0..<count {
            let before = [text.selectedRange().location, text.string.utf16.count]
            let start = now()
            autoreleasepool { for key in keys { press(String(key)) } }
            draw()
            times.append(now() - start)
            precondition([text.selectedRange().location, text.string.utf16.count] != before, "\(keys) did nothing")
            try await Task.sleep(for: .milliseconds(max(1, interval - Int(now() - start))))
        }
        return times
    }

    func jump(count: Int) -> [Double] {
        var random = Corpus.Random(seed: 11)
        let text = controller.editor.textView, length = text.string.utf16.count
        return (0..<count).map { _ in
            let start = now()
            autoreleasepool { text.scrollRangeToVisible(NSRange(location: Int.random(in: 0..<length, using: &random), length: 0)); draw() }
            return now() - start
        }
    }

    /// Runs on the main thread once per render, after the key is drawn.
    func snapshot(count: Int) -> [Double] {
        let text = controller.editor.textView.textStorage!.mutableString
        return (0..<count).map { _ in
            let start = now()
            autoreleasepool { _ = TextSnapshot(copying: text) }
            return now() - start
        }
    }

    var webProcess: pid_t {
        let key = "_webProcessIdentifier"
        guard let preview = controller.preview, preview.responds(to: NSSelectorFromString(key)) else { return -1 }
        return preview.value(forKey: key) as? pid_t ?? -1
    }

    func close() {
        document.updateChangeCount(.changeCleared)
        document.close()
    }
}

private func footprint(_ pid: pid_t) -> Double {
    var info = rusage_info_v4()
    let status = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    return status == 0 ? Double(info.ri_phys_footprint) / 1_048_576 : .nan
}
