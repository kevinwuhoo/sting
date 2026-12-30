import AppKit
import MarkdownCore

/// Counts the words of a document, and of what is selected in its source. Exists only while the count is shown.
///
/// It reads the text by itself rather than adding up what the preview renders: this way the rendering that follows a
/// key pays nothing for it, and it works the same without a preview. It counts away from the main thread, one text at
/// a time, and only copies the text here once typing pauses.
///
/// The preview comes first. Two parses of a long text at the same time hold each other up, by a third at 10 MB, so the
/// count waits until the preview has caught up.
@MainActor final class WordCount {
    private let editor: EditorView
    private let isPreviewBehind: () -> Bool
    private let onChange: () -> Void
    private(set) var document: TextCount?
    /// Nil while nothing is selected.
    private(set) var selection: TextCount?

    // Separate, so that a selection does not wait for a long document.
    private let documentRenderer = Renderer(), selectionRenderer = Renderer()
    private var documentTask: Task<Void, Never>?, selectionTask: Task<Void, Never>?
    private var textVersion = 0, selectionVersion = 0
    private var isStopped = false

    var dialect: any Dialect { didSet { textChanged() } }
    /// False while the source is hidden.
    var countsSelection: Bool { didSet { if countsSelection != oldValue { selectionChanged() } } }

    init(of editor: EditorView, dialect: any Dialect, countsSelection: Bool, isPreviewBehind: @escaping () -> Bool, onChange: @escaping () -> Void) {
        (self.editor, self.dialect, self.countsSelection, self.isPreviewBehind, self.onChange) = (editor, dialect, countsSelection, isPreviewBehind, onChange)
        textChanged()
    }

    func stop() { isStopped = true }

    /// Called for every key, so it only makes sure that a count will follow.
    func textChanged() {
        textVersion += 1
        selectionChanged()
        guard documentTask == nil else { return } // it notices the change
        documentTask = Task {
            defer { documentTask = nil }
            while !isStopped {
                let version = textVersion
                if document != nil {
                    try? await Task.sleep(for: .milliseconds(300))
                    guard version == textVersion else { continue }
                }
                // Not for ever: a preview that cannot catch up must not keep the count away.
                for _ in 0..<40 where isPreviewBehind() && version == textVersion && !isStopped { try? await Task.sleep(for: .milliseconds(50)) }
                guard version == textVersion else { continue }
                guard !isStopped, let text = editor.snapshot() else { return } // composing; the commit is another edit
                let count = await documentRenderer.count(text, as: dialect)
                guard !isStopped else { return }
                document = count
                onChange()
                if version == textVersion { return }
            }
        }
    }

    /// More than this waits for a pause, because copying and counting it takes a while.
    private static let longSelection = 20_000

    func selectionChanged() {
        selectionVersion += 1
        guard countsSelection, !editor.selectedParts.isEmpty else {
            if selection != nil { selection = nil; onChange() }
            return
        }
        guard selectionTask == nil else { return } // it notices the change
        selectionTask = Task {
            defer { selectionTask = nil }
            while !isStopped, countsSelection {
                let version = selectionVersion, parts = editor.selectedParts
                if parts.isEmpty { return }
                if parts.reduce(0, { $0 + $1.length }) > Self.longSelection {
                    try? await Task.sleep(for: .milliseconds(200))
                    guard version == selectionVersion else { continue }
                }
                let count = await selectionRenderer.count(editor.snapshot(of: parts), isFromTop: parts[0].location == 0, as: dialect)
                guard !isStopped, countsSelection, !editor.selectedParts.isEmpty else { return }
                selection = count
                onChange()
                if version == selectionVersion { return }
                try? await Task.sleep(for: .milliseconds(50)) // the keyboard can change it faster than anyone can read
            }
        }
    }

    // MARK: What it says

    /// Nil until the first count is done.
    var summary: String? { selection.map { "Selected: " + Self.describe($0) } ?? document.map { Self.describe($0) } }

    /// The most useful first, because a narrow window cuts off the end.
    static func describe(_ count: TextCount, locale: Locale = .autoupdatingCurrent) -> String {
        func number(_ n: Int, _ unit: String) -> String { "\(n.formatted(.number.locale(locale))) \(unit)\(n == 1 ? "" : "s")" }
        let time = count.minutes == 0 ? "less than 1 min" : "\(count.minutes.formatted(.number.locale(locale))) min"
        return ([number(count.words, "word")] + (count.words > 0 ? [time + " read"] : []) + [number(count.characters, "character")]).joined(separator: " · ")
    }
}
