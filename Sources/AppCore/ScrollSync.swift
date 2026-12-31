import MarkdownCore
import PreviewCore

/// Keeps the panes on the same source line.
///
/// The pane the user last touched leads, and scrolling reported by the other is ignored. That rules out
/// feedback loops without timers.
@MainActor final class ScrollSync {
    enum Pane { case editor, preview }

    private let editor: EditorView
    var preview: PreviewView { didSet { connect() } }
    private let shown: () -> RenderedDocument
    private(set) var leader = Pane.editor
    /// The user scrolled either pane or moved the caret.
    var onMove: () -> Void = {}
    var isEnabled = true { didSet { editorScrolled() } }

    private var isSending = false
    private var needsSend = false
    /// Set until the preview has followed a jump, which it does even if the panes do not scroll together.
    private var jumpLine: Double?
    /// Where a jump went while the page was behind the text. The update that is on its way moves the page, which then
    /// has to go there again.
    private var lineToRepeat: Double?
    /// Counts page updates, to notice one that lands while a message is on its way.
    private var updates = 0
    private var previewLine = 0.0
    private(set) var lineToRestore: Double?

    init(editor: EditorView, preview: PreviewView, shown: @escaping () -> RenderedDocument) {
        self.editor = editor
        self.preview = preview
        self.shown = shown
        editor.onUserInput = { [weak self] in self?.leader = .editor; self?.lineToRepeat = nil; self?.onMove() }
        editor.onScroll = { [weak self] in self?.editorScrolled() }
        connect()
    }

    private func connect() {
        preview.onUserInput = { [weak self] in self?.leader = .preview; self?.jumpLine = nil; self?.lineToRepeat = nil }
        preview.onScroll = { [weak self] in self?.previewScrolled(to: $0) }
    }

    /// The source line the user is looking at.
    var readingLine: Double { leader == .editor ? editor.readingLine : previewLine }

    var lineInView: Double { isEnabled || leader == .editor ? editor.lineInView : previewLine }

    /// Takes both panes to a line, even if they do not scroll together.
    func jump(to line: Int, isPageBehind: Bool = false) {
        leader = .editor
        lineToRepeat = isPageBehind ? Double(line) : nil
        editor.scroll(toSyncLine: Double(line))
        jumpLine = Double(line)
        needsSend = true
        send()
    }

    /// For a change of the text size, which moves the text in both panes. Each goes back to the line it was on.
    func keepPlace(during change: () -> Void) {
        let line = jumpLine ?? (isEnabled && leader == .editor ? editor.heldLine ?? editor.syncLine : previewLine)
        let wasSending = isSending
        isSending = true // the preview must not glide there
        change()
        isSending = wasSending
        // A page that is loading goes to its place later, and one with only the first screen has no lines yet.
        guard lineToRestore == nil, leader == .editor || !shown().blocks.isEmpty else { return }
        previewLine = line
        jumpLine = line
        needsSend = true
        send()
    }

    private func editorScrolled() {
        onMove()
        guard isEnabled, leader == .editor else { return }
        jumpLine = nil
        needsSend = true
        send()
    }

    /// The page caught up with the text, so a scroll that did not fit the old blocks can go through now.
    func previewDidUpdate() {
        updates += 1
        if let line = lineToRestore {
            lineToRestore = nil
            let document = shown()
            if let position = document.position(forLine: line) {
                Task { _ = await preview.scroll(to: position, blockCount: document.blocks.count) }
            }
        }
        if updates == 1, leader == .preview { followFirstScreen() }
        if let line = lineToRepeat {
            lineToRepeat = nil
            jumpLine = line
            needsSend = true
        }
        send()
    }

    /// The user touched the preview while it held only the first screen, which matches no source line yet. If that
    /// was a scroll the editor follows it now; after a mere click the preview still has to follow the editor.
    private func followFirstScreen() {
        let document = shown(), line = editor.syncLine
        Task {
            guard let position = await preview.position() else { return }
            if position.block > 0 || position.fraction > 0 {
                previewScrolled(to: position)
            } else if isEnabled, let position = document.position(forLine: line) {
                _ = await preview.scroll(to: position, blockCount: document.blocks.count)
            }
        }
    }

    /// A new page starts at the top; `previewDidUpdate` puts it back where it was.
    func pageWillReload() {
        guard lineToRestore == nil else { return }
        guard !shown().blocks.isEmpty else { // the first load: whichever pane is scrolled leads
            if editor.syncLine > 0 { editorScrolled() }
            return
        }
        lineToRestore = isEnabled && leader == .editor ? editor.syncLine : previewLine
    }

    /// One message at a time; anything newer replaces what is waiting.
    private func send() {
        guard isEnabled || jumpLine != nil, needsSend, !isSending, leader == .editor || jumpLine != nil else { return }
        let document = shown(), jump = jumpLine
        guard let position = document.position(forLine: jump ?? editor.heldLine ?? editor.syncLine) else { return }
        needsSend = false
        isSending = true
        let updatesBefore = updates
        Task {
            // The user may have moved to the preview since; its own scroll must not be overwritten.
            guard leader == .editor || jumpLine != nil else { return isSending = false }
            let applied = await preview.scroll(to: position, blockCount: document.blocks.count, glides: jump == nil)
            isSending = false
            // Refused while the page was changing. Retry now if the update has landed, else when it does.
            if !applied { needsSend = true } else if jumpLine == jump { jumpLine = nil }
            if applied || updates != updatesBefore { send() }
        }
    }

    private func previewScrolled(to position: BlockPosition) {
        guard lineToRestore == nil else { return } // the new page reporting its top
        guard jumpLine == nil else { return } // on its way somewhere else
        let document = shown()
        guard !document.blocks.isEmpty else { return } // only the first screen is there; see `followFirstScreen`
        previewLine = document.line(for: position)
        onMove()
        guard isEnabled, leader == .preview else { return }
        editor.glide(toSyncLine: previewLine)
    }
}
