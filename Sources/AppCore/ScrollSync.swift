import MarkdownCore

/// Keeps the panes on the same source line.
///
/// The pane the user last touched leads, and scrolling reported by the other is ignored. That rules out
/// feedback loops without timers.
@MainActor final class ScrollSync {
    enum Pane { case editor, preview }

    private let editor: EditorView
    private let preview: PreviewView
    private let shown: () -> RenderedDocument
    private(set) var leader = Pane.editor
    var isEnabled = true { didSet { editorScrolled() } }

    private var isSending = false
    private var needsSend = false
    /// Counts page updates, to notice one that lands while a message is on its way.
    private var updates = 0
    private var previewLine = 0.0
    private var lineToRestore: Double?

    init(editor: EditorView, preview: PreviewView, shown: @escaping () -> RenderedDocument) {
        self.editor = editor
        self.preview = preview
        self.shown = shown
        editor.onUserInput = { [weak self] in self?.leader = .editor }
        preview.onUserInput = { [weak self] in self?.leader = .preview }
        editor.onScroll = { [weak self] in self?.editorScrolled() }
        preview.onScroll = { [weak self] in self?.previewScrolled(to: $0) }
    }

    private func editorScrolled() {
        guard isEnabled, leader == .editor else { return }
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
        send()
    }

    /// A new page starts at the top; `previewDidUpdate` puts it back where it was.
    func pageWillReload() {
        guard lineToRestore == nil else { return }
        lineToRestore = isEnabled && leader == .editor ? editor.syncLine : previewLine
    }

    /// One message at a time; anything newer replaces what is waiting.
    private func send() {
        guard needsSend, !isSending, leader == .editor else { return }
        let document = shown()
        guard let position = document.position(forLine: editor.syncLine) else { return }
        needsSend = false
        isSending = true
        let updatesBefore = updates
        Task {
            let applied = await preview.scroll(to: position, blockCount: document.blocks.count)
            isSending = false
            // Refused while the page was changing. Retry now if the update has landed, else when it does.
            if !applied { needsSend = true }
            if applied || updates != updatesBefore { send() }
        }
    }

    private func previewScrolled(to position: BlockPosition) {
        guard lineToRestore == nil else { return } // the new page reporting its top
        previewLine = shown().line(for: position)
        guard isEnabled, leader == .preview else { return }
        editor.scroll(toSyncLine: previewLine)
    }
}
