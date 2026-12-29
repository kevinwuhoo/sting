import AppKit
import MarkdownCore
import PreviewCore

/// Shows the reader what another program changed in the open file: marks the changes in both panes for a moment, and
/// goes to the first one if none of them is in view. Each window has one, made at its first reload.
///
/// Only the last reload counts. The next one replaces its marks, and an edit in Sting ends them, because the lines
/// would no longer be right.
@MainActor final class OutsideChanges: NSObject {
    /// How long marks stay before they fade.
    static var stay = Duration.seconds(4)

    private unowned let controller: DocumentWindowController
    /// Kept after the marks have faded, for going from one to the next. See `ChangedLines` for what they mean.
    private(set) var lines: [Range<Int>] = []
    /// The one that was gone to, or that was in view.
    private(set) var current: Int?
    private(set) var isMarking = false
    /// Until it is known whether the reader sees any of the changes.
    private var mayGoToFirst = false
    private var isTaking = false
    private var clock: Task<Void, Never>?
    private var waitsForWindow = false
    /// Counts what is shown, to notice that it was replaced while the page was asked something.
    private var round = 0
    /// Tests replace this, because they cannot know what the user of the Mac does.
    static var isReaderBusy: (OutsideChanges) -> Bool = { $0.isReading }

    private var editor: EditorView { controller.editor }
    /// Nil while it is hidden.
    private var pipeline: RenderPipeline? { controller.layout == .editor ? nil : controller.pipeline }

    init(in controller: DocumentWindowController) {
        self.controller = controller
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(windowVisibilityChanged), name: NSWindow.didChangeOcclusionStateNotification, object: controller.window)
    }

    /// Replaces the text by what another program wrote.
    func take(_ text: String) {
        let version = editor.version, wasMarking = isMarking
        isTaking = true
        let changes = editor.update(to: text, findingChanges: true)
        isTaking = false
        guard editor.version != version else { return } // only the encoding, for example
        forget()
        // Once, however often a program writes the file in a row.
        if !wasMarking, let window = controller.window {
            NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: ChangeNotice.message])
        }
        guard !changes.isEmpty else { return }
        lines = changes
        mayGoToFirst = true
        mark()
    }

    /// Any change of the text.
    func textChanged() { if !isTaking, !lines.isEmpty { forget() } }

    func forget() {
        clock?.cancel()
        waitsForWindow = false
        round += 1
        lines = []
        current = nil
        guard isMarking else { return }
        isMarking = false
        editor.textView.changeOverlay.hide()
        controller.preview?.removeChangeMarks()
    }

    // MARK: Marks

    private func mark() {
        round += 1
        isMarking = true
        editor.textView.changeOverlay.show(lines)
        startClock()
        if pipeline == nil { goToFirstIfNeeded() } else { previewUpdated() }
    }

    /// Comes again when the full render follows, which may have replaced marked blocks.
    func previewUpdated() {
        guard isMarking, let pipeline, pipeline.shownGeneration == pipeline.generation, let preview = controller.preview else { return }
        let document = pipeline.shown
        preview.markChanges(document.blocks(forChangedLines: lines), blockCount: document.blocks.count)
        guard mayGoToFirst else { return }
        startClock() // rendering a long document takes a while
        goToFirstIfNeeded()
    }

    private func startClock() {
        clock?.cancel()
        clock = Task { [weak self] in
            try? await Task.sleep(for: Self.stay)
            guard !Task.isCancelled, let self else { return }
            // Nobody has seen the marks of a window that is covered or minimized.
            guard editor.isWindowVisible() else { return waitsForWindow = true }
            isMarking = false
            editor.textView.changeOverlay.fade(for: ChangeMarks.fading)
            controller.preview?.fadeChangeMarks()
        }
    }

    @objc private func windowVisibilityChanged() {
        guard waitsForWindow, editor.isWindowVisible() else { return }
        waitsForWindow = false
        startClock()
    }

    // MARK: Going to changes

    private func goToFirstIfNeeded() {
        guard mayGoToFirst else { return }
        mayGoToFirst = false
        let asked = round
        Task { [weak self] in
            guard let found = await self?.firstInView(), let self, round == asked, current == nil else { return }
            if found >= 0 { current = found } else if !Self.isReaderBusy(self) { go(to: 0) }
        }
    }

    /// In either pane. -1 if there is none, and nil if the page has changed since.
    private func firstInView() async -> Int? {
        if controller.layout != .preview {
            let visible = editor.visibleLines()
            if let i = lines.firstIndex(where: { ChangeOverlay.isInView($0, visible) }) { return i }
        }
        guard let pipeline, let preview = controller.preview else { return -1 }
        let document = pipeline.shown
        let places = lines.compactMap { lines -> (BlockPosition, BlockPosition)? in
            // The empty lines below a block belong to it, and only with them does the end of the block count as its end.
            let end = lines.isEmpty ? lines.upperBound : editor.skipEmptyLines(from: lines.upperBound)
            guard let from = document.position(forLine: Double(lines.lowerBound)), let to = document.position(forLine: Double(end)) else { return nil }
            return (from, to)
        }
        return await preview.firstInView(places, blockCount: document.blocks.count)
    }

    /// Whether going elsewhere would take the text away from a reader who is scrolling, selecting or typing. Asks the
    /// system for the last events, so that nothing has to be noted at every one of them.
    private var isReading: Bool {
        guard let window = controller.window else { return false }
        func isRecent(_ type: CGEventType) -> Bool { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: type) < 2 }
        // Turning the wheel scrolls the window under the pointer, which need not be the active one.
        if isRecent(.scrollWheel), NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber { return true }
        guard window.isKeyWindow else { return false }
        return NSEvent.pressedMouseButtons != 0 || isRecent(.keyDown) || editor.isComposing || controller.preview?.isZoomed == true
            || controller.layout != .preview && editor.hasSelection || controller.layout != .editor && controller.preview?.hasSelection == true
    }

    /// Goes round at the ends, and marks all changes again.
    func step(by distance: Int) {
        guard !lines.isEmpty else { return }
        let next = current.map { $0 + distance } ?? (distance > 0 ? 0 : -1)
        mayGoToFirst = false
        mark()
        controller.preview?.closeZoom()
        go(to: (next + lines.count) % lines.count)
    }

    private func go(to change: Int) {
        current = change
        let line = lines[change].lowerBound
        if let sync = controller.sync { sync.jump(to: line, glides: true) } else { editor.approach(syncLine: Double(line)) }
    }
}

extension SourceTextView {
    var windowController: DocumentWindowController? { window?.windowController as? DocumentWindowController }
}
