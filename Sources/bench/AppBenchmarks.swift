import AppCore
import AppKit
import MarkdownCore
import TestCorpus

/// Types into the real window and times each stage. Excludes the window server and the display itself.
@MainActor func runAppBenchmarks(_ report: Report) async throws {
    NSApplication.shared.setActivationPolicy(.accessory)
    // The first window pays for loading fonts and WebKit, which the launch benchmark covers.
    try await Session("warm up").close()

    struct Case { var name: String; var text: String; var keys: Int; var main, flush, preview, open: Double? }
    for c in [
        Case(name: "100 KB", text: Corpus.mixed(bytes: 100_000), keys: 60, main: 5, flush: 8.3, preview: 20, open: nil),
        Case(name: "1 MB", text: Corpus.mixed(bytes: 1_000_000), keys: 60, main: 5, flush: 8.3, preview: 50, open: 450),
        Case(name: "1 MB unicode", text: Corpus.mixed(bytes: 1_000_000, unicode: true), keys: 30, main: 5, flush: 8.3, preview: 50, open: nil),
        Case(name: "10 MB", text: Corpus.mixed(bytes: 10_000_000), keys: 30, main: 16.7, flush: 16.7, preview: nil, open: nil),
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
        report.add("key: until preview is laid out, \(c.name)", keys.preview, budget: c.preview)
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
    let program = URL(filePath: CommandLine.arguments[0]).deletingLastPathComponent().appending(path: "MarkdownEditor")
    let file = FileManager.default.temporaryDirectory.appending(path: "bench-\(getpid()).md")
    try Data(Corpus.mixed(bytes: 20_000).utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    var editor: [Double] = [], preview: [Double] = []
    for run in 0...10 {
        let process = Process(), pipe = Pipe()
        process.executableURL = program
        process.arguments = [file.path(percentEncoded: false)]
        process.environment = ProcessInfo.processInfo.environment.merging(["MARKDOWN_EDITOR_TRACE_LAUNCH": "1"]) { $1 }
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let limit = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: limit)
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        limit.cancel()
        let values = output.split(whereSeparator: { " =\n".contains($0) }).compactMap { Double($0) }
        guard values.count == 2 else { report.note("launch \(run) did not report: \(output)"); continue }
        if run == 0 { continue } // reads the program from disk
        editor.append(values[0])
        preview.append(values[1])
    }
    report.add("launch: window with text", editor, budget: 400)
    report.add("launch: preview ready", preview, budget: 800)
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
        while controller.pipeline!.shownGeneration != controller.pipeline!.generation {
            guard now() < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    func type(count: Int) async throws -> Keys {
        let text = controller.editor.textView, length = text.string.utf16.count
        let middle = (text.string as NSString).range(of: "\n", range: NSRange(location: length / 2, length: length - length / 2)).location - 2
        text.setSelectedRange(NSRange(location: middle, length: 0))
        text.scrollRangeToVisible(NSRange(location: middle, length: 0))
        draw()
        try await Task.sleep(for: .milliseconds(400))
        var keys = Keys()
        for i in -3..<count { // the first few warm up
            let start = now()
            pressed[controller.pipeline!.generation + 1] = start
            autoreleasepool { text.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0)) }
            let main = now() - start
            draw()
            if i >= 0 { keys.main.append(main); keys.flush.append(now() - start) }
            precondition(text.selectedRange().location == middle + i + 4, "the caret moved")
            if i == -1 { try await settle(); latencies = [] }
            try await Task.sleep(for: .milliseconds(max(1, 100 - Int(now() - start))))
        }
        try await settle()
        keys.preview = latencies
        return keys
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
