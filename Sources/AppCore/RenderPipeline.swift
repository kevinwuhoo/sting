import Foundation
import MarkdownCore
import os
import PreviewCore

/// Carries edits to the preview, off the main thread except for copying text.
///
/// An edit first renders only the blocks it touches and patches those into the page. A full render then follows
/// once typing pauses, or at once if the edit may affect the rest of the document. The full render is the
/// authority: whatever the page shows is compared with it and corrected.
///
/// At most one full render and one page update run at a time, always from the newest text, so the pipeline paces
/// itself to the machine and the document.
@MainActor public final class RenderPipeline {
    private struct FullRender { var document: RenderedDocument; var generation: Int }

    /// A new one has no page yet, so call `reload` as well.
    var preview: PreviewView { didSet { connect() } }
    private weak var editor: EditorView?
    private let renderer = Renderer()
    /// Separate, so that an edited block never waits for a full render.
    private let blockRenderer = Renderer()
    private let log = Logger(subsystem: "Sting", category: "preview")

    /// What the page currently holds.
    private(set) var shown = RenderedDocument.empty
    public private(set) var generation = 0
    public private(set) var shownGeneration = -1
    /// The newest text that a full render has covered.
    public private(set) var confirmedGeneration = -1
    /// The edits between the text behind `shown` and the current one, and since the last full render started.
    private var editsSinceShown: LineChange?
    private var editsSinceFullRender: LineChange?

    private var isRenderingAll = false
    private var finishedRender: FullRender?
    /// The first generation of the current dialect. A full render of an earlier one was made with the old dialect.
    private var dialectGeneration = 0
    /// The newest text whose edits could not be rendered by themselves.
    private var declinedGeneration = -1
    private var lastEdit = ContinuousClock.now
    private var restEnd = ContinuousClock.now
    private var timer: Task<Void, any Error>?

    private var needsPage = true
    private var followsCaret = false
    private var isRunning = false
    /// The page is being brought in line with a full render, so `shown` may be out of date.
    private var isShowingRender = false
    private var failures = 0

    /// A new one starts over with a fresh page, because edited blocks may only be added to what the same dialect made.
    var dialect: any Dialect {
        didSet {
            generation += 1
            dialectGeneration = generation
            reload()
        }
    }
    var folder: URL? { didSet { if folder != oldValue { reload() } } }
    var allowsRemoteImages = false { didSet { if allowsRemoteImages != oldValue { reload() } } }
    /// False while the preview is hidden. Edits then cost nothing here.
    var isActive = true { didSet { pump() } }
    /// The preview has yet to show the text as it is now, and is going to.
    var isBehind: Bool { isActive && confirmedGeneration != generation }
    public var onShown: (Int) -> Void = { _ in }
    /// The page is about to be replaced, which loses its scroll position.
    var onReload: () -> Void = {}
    /// The line that a page which was replaced goes back to.
    var lineToRestore: () -> Double? = { nil }

    init(preview: PreviewView, editor: EditorView, dialect: any Dialect) {
        self.dialect = dialect
        self.preview = preview
        self.editor = editor
        connect()
    }

    private func connect() {
        preview.onCrash = { [weak self] in self?.reload() }
        preview.onFirstScreen = LaunchTrace.firstScreenWasDrawn
        preview.onToggleTask = { [weak self] in self?.toggleTask($0, inBlock: $1, of: $2) ?? false }
    }

    /// The text changed. After an edit by the user the preview keeps the caret's block in view.
    func textChanged(byUser: Bool) {
        generation += 1
        lastEdit = .now
        if byUser { followsCaret = true }
        pump()
    }

    /// Starts over with a fresh page.
    func reload() {
        onReload()
        needsPage = true
        pump()
    }

    /// Another document has taken over the preview. Whatever is still on its way must not get into that one's page.
    private var isRetired = false
    func retire() {
        isRetired = true
        isActive = false
        timer?.cancel()
    }

    /// Whether the page shows the current text and nothing is on its way there. While inactive the text may be newer.
    var isIdle: Bool { !isRunning && !isRenderingAll && (!isActive || confirmedGeneration == generation) }

    private func pump() {
        guard !isRunning, isActive else { return }
        isRunning = true
        // WebKit takes long to start, so ask for the page at once. Rendering an edit waits until the key is handled.
        if needsPage { Task.immediate { await run() } } else { Task { await run() } }
    }

    private func run() async {
        defer { isRunning = false }
        while isActive {
            let started = ContinuousClock.now
            do {
                if needsPage {
                    try await loadPage()
                    continue // no rest before the first content
                } else if let render = finishedRender {
                    finishedRender = nil
                    try await show(render)
                } else if try await !showEditedBlocks() {
                    return renderAllWhenDue()
                }
            } catch {
                guard !isRetired else { return }
                failures += 1
                log.error("Preview update failed (\(self.failures)): \(error)")
                onReload()
                needsPage = true
                guard failures < 4 else { return failures = 0 } // the next edit tries again
            }
            if let rest = Self.rest(after: started) { try? await Task.sleep(for: rest) }
        }
    }

    /// Leave slow documents some rest, so that refreshing never takes over the machine.
    private static func rest(after start: ContinuousClock.Instant) -> Duration? {
        let cost = ContinuousClock.now - start
        return cost > .milliseconds(50) ? min(cost, .seconds(1)) : nil
    }

    private func loadPage() async throws {
        needsPage = false
        shown = .empty
        shownGeneration = -1
        confirmedGeneration = -1
        try await preview.loadPage(folder: folder, allowsRemoteImages: allowsRemoteImages)
    }

    private func collectEdits() {
        guard let edit = editor?.takeEdits() else { return }
        editsSinceShown = editsSinceShown?.followed(by: edit) ?? edit
        editsSinceFullRender = editsSinceFullRender?.followed(by: edit) ?? edit
    }

    // MARK: Edited blocks

    /// False if there is nothing to show, or only a full render can show it.
    private func showEditedBlocks() async throws -> Bool {
        guard shownGeneration >= 0, shownGeneration != generation, declinedGeneration != generation,
              editor?.isComposing == false else { return false }
        collectEdits()
        let target = generation
        if let edits = editsSinceShown {
            guard let patch = await patch(for: edits, in: shown) else {
                declinedGeneration = target
                return true
            }
            let count = shown.blocks.count
            // Before the page, so that the patch happens in place rather than in a copy of a long document.
            // The page handles messages in order, so a scroll sent from here on finds the new blocks.
            shown.apply(patch)
            editsSinceShown = nil
            if let splice = patch.splice { try await update(splice, from: count, to: shown) }
        }
        didShow(target)
        return true
    }

    private func patch(for edits: LineChange, in document: RenderedDocument) async -> BlockPatch? {
        guard let region = document.region(for: edits), let text = editor?.snapshot(ofLines: region.sourceLines) else { return nil }
        return await blockRenderer.render(text, for: region, in: document, as: dialect)
    }

    // MARK: Full renders

    private func renderAllWhenDue() {
        guard !isRenderingAll, confirmedGeneration != generation else { return }
        // Edits that are on screen already can wait for a pause in typing.
        let due = shownGeneration == generation ? max(restEnd, lastEdit + .milliseconds(200)) : restEnd
        timer?.cancel()
        guard due <= .now else {
            timer = Task {
                try await Task.sleep(until: due)
                pump()
            }
            return
        }
        guard let text = editor?.snapshot() else { return } // composing; the commit is another edit
        collectEdits()
        editsSinceFullRender = nil
        isRenderingAll = true
        let target = generation, dialect = dialect
        Task {
            let started = ContinuousClock.now
            let document = await renderer.render(text, as: dialect)
            if let rest = Self.rest(after: started) { restEnd = .now + min(rest * 2, .seconds(1)) }
            isRenderingAll = false
            finishedRender = FullRender(document: document, generation: target)
            pump()
        }
    }

    /// Shows a full render even if more typing has happened since; dropping it would freeze the preview while the
    /// user types. Newer edits are added to it if possible.
    private func show(_ render: FullRender) async throws {
        guard render.generation >= dialectGeneration else { return } // another one follows
        isShowingRender = true
        defer { isShowingRender = false }
        var document = render.document, target = render.generation
        if editor?.isComposing == false {
            collectEdits()
            let current = generation
            if let edits = editsSinceFullRender {
                if let patch = await patch(for: edits, in: document) {
                    document.apply(patch)
                    editsSinceFullRender = nil
                    target = current
                }
            } else {
                target = current
            }
        }
        // Never go back to older text. Another full render follows.
        guard target >= shownGeneration else { return }

        let count = shown.blocks.count
        if let splice = await renderer.splice(from: shown, to: document) { try await update(splice, from: count, to: document) }
        guard !needsPage else { return }
        shown = document
        editsSinceShown = editsSinceFullRender
        confirmedGeneration = render.generation
        didShow(target)
        editor?.finishCheckingFonts()
    }

    // MARK: Clicks

    private func showsCurrentText(inBlocks count: Int) -> Bool {
        isActive && !needsPage && !isShowingRender && shownGeneration == generation && count == shown.blocks.count
    }

    /// Changes the box in the source, if the page shows exactly the current text. The page has ticked it already, so
    /// nothing is left to render, and the box keeps the keyboard focus. The full render that follows checks the result.
    private func toggleTask(_ note: String, inBlock block: Int, of count: Int) -> Bool {
        guard showsCurrentText(inBlocks: count),
              let task = shown.task(note, inBlock: block), editor?.toggleTask(task) == true else { return false }
        collectEdits()
        editsSinceShown = nil
        shown.toggle(task)
        didShow(generation)
        return true
    }

    /// The source of whole blocks. Nil if the page is behind the text, or their lines cannot be told.
    func source(of part: PreviewView.Part) -> String? {
        guard showsCurrentText(inBlocks: part.blockCount), !part.blocks.isEmpty, let editor, !editor.isComposing else { return nil }
        let lines = part.blocks.map(shown.sourceLines(ofBlock:))
        guard lines.allSatisfy({ !$0.isEmpty }) else { return nil } // footnotes, which may be anywhere
        let start = editor.index.start(of: lines.first!.lowerBound), end = editor.index.start(of: lines.last!.upperBound)
        return editor.text(in: NSRange(location: start, length: end - start)).trimmingCharacters(in: .newlines)
    }

    /// Where in the source a double-click was. Nil if the page is behind the text, or the place cannot be told.
    func sourceLocation(of click: DoubleClick) -> Int? {
        guard showsCurrentText(inBlocks: click.blockCount), shown.blocks.indices.contains(click.block), let editor, !editor.isComposing else { return nil }
        // Footnotes that render far from their source have no lines of their own, so look everywhere.
        let own = shown.sourceLines(ofBlock: click.block), lines = own.isEmpty ? 0..<editor.lineCount : own
        let start = editor.index.start(of: lines.lowerBound), end = editor.index.start(of: lines.upperBound)
        let source = editor.text(in: NSRange(location: start, length: end - start))
        if let word = click.word, let offset = SourcePlace.find(word, in: click.text, source: source) { return start + offset }
        guard !own.isEmpty else { return nil }
        // Else the line at that height, leaving out the empty ones below the block.
        var last = own.upperBound - 1
        while last > own.lowerBound, editor.index.contentEnd(of: last) == editor.index.start(of: last) { last -= 1 }
        return editor.index.start(of: min(own.lowerBound + Int(max(click.fraction, 0) * Double(last - own.lowerBound + 1)), last))
    }

    // MARK: The page

    private func update(_ splice: BlockSplice, from count: Int, to document: RenderedDocument) async throws {
        let caret = followsCaret ? editor?.visibleCaretLine.flatMap { document.position(forLine: Double($0)) } : nil
        followsCaret = false
        // A document that opens or comes back further down stays hidden until it is there.
        let opening = preview.alphaValue == 0 ? (lineToRestore() ?? editor?.heldLine).flatMap { $0 > 0 ? document.position(forLine: $0) : nil } : nil
        guard !isRetired else { throw CancellationError() }
        try await preview.apply(splice, toBlockCount: count, revealing: caret, openingAt: opening)
    }

    private func didShow(_ target: Int) {
        guard !needsPage else { return }
        shownGeneration = target
        failures = 0
        onShown(target)
    }
}
