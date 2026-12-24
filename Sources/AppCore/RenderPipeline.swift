import Foundation
import MarkdownCore
import os

/// Carries edits to the preview: snapshot, parse and compare off the main thread, then patch the page.
///
/// One render runs at a time and always starts from the newest text, so it paces itself to the machine and the
/// document without a fixed delay. A finished render is shown even if more typing has happened since;
/// dropping it would freeze the preview while the user types.
@MainActor public final class RenderPipeline {
    private let preview: PreviewView
    private let renderer = Renderer()
    private let source: () -> TextSnapshot?
    private let caretLine: () -> Int?
    private let log = Logger(subsystem: "MarkdownEditor", category: "preview")

    /// What the page currently holds.
    private(set) var shown = RenderedDocument.empty
    public private(set) var generation = 0
    public private(set) var shownGeneration = -1
    private var needsPage = true
    private var followsCaret = false
    private var running: Task<Void, Never>?
    private var failures = 0

    var folder: URL? { didSet { if folder != oldValue { reload() } } }
    var allowsRemoteImages = false { didSet { if allowsRemoteImages != oldValue { reload() } } }
    /// False while the preview is hidden. Edits then cost nothing here.
    var isActive = true { didSet { pump() } }
    public var onShown: (Int) -> Void = { _ in }
    /// The page is about to be replaced, which loses its scroll position.
    var onReload: () -> Void = {}

    init(preview: PreviewView, source: @escaping () -> TextSnapshot?, caretLine: @escaping () -> Int?) {
        self.preview = preview
        self.source = source
        self.caretLine = caretLine
        preview.onCrash = { [weak self] in self?.reload() }
    }

    /// The text changed. After an edit by the user the preview keeps the caret's block in view.
    func textChanged(byUser: Bool) {
        generation += 1
        if byUser { followsCaret = true }
        pump()
    }

    /// Starts over with a fresh page.
    func reload() {
        onReload()
        needsPage = true
        pump()
    }

    private func pump() {
        guard running == nil, isActive else { return }
        running = Task {
            await run()
            running = nil
        }
    }

    private func run() async {
        while isActive, needsPage || shownGeneration != generation {
            let started = ContinuousClock.now
            do {
                if needsPage {
                    needsPage = false
                    shown = .empty
                    shownGeneration = -1
                    try await preview.loadPage(folder: folder, allowsRemoteImages: allowsRemoteImages)
                    if needsPage { continue }
                }
                guard let text = source() else { return } // composing; the commit is another edit
                let target = generation
                let update = await renderer.render(text, as: GFMDialect(), replacing: shown)
                if needsPage { continue }
                if let splice = update.splice {
                    let caret = followsCaret ? caretLine().flatMap { update.document.position(forLine: Double($0)) } : nil
                    followsCaret = false
                    try await preview.apply(splice, toBlockCount: shown.blocks.count, revealing: caret)
                    if needsPage { continue }
                }
                shown = update.document
                shownGeneration = target
                failures = 0
                onShown(target)
            } catch {
                failures += 1
                log.error("Preview update failed (\(self.failures)): \(error)")
                onReload()
                needsPage = true
                guard failures < 4 else { return failures = 0 } // the next edit tries again
            }
            // Leave slow documents some rest, so that refreshing never takes over the machine.
            let cost = ContinuousClock.now - started
            if cost > .milliseconds(50) { try? await Task.sleep(for: min(cost * 2, .seconds(1))) }
        }
    }
}
