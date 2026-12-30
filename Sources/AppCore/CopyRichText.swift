import AppKit
import MarkdownCore
import PreviewCore
import SourceEditing

/// Edit > Copy as Rich Text: the selection of the pane in use, or the whole document, for apps that know no Markdown.
///
/// The plain text beside it is Markdown. It is what any other text editor or a field for code gets, and what pasting
/// into Sting gives back. What such an app makes of formatted text it takes from HTML or RTF anyway.
extension DocumentWindowController {
    /// The spinner appears after this.
    static let patience = Duration.milliseconds(500)

    @objc func copyAsRichText(_ sender: Any?) {
        guard canCopyAsRichText else { return NSSound.beep() }
        copyRichText(to: .general)
    }

    var canCopyAsRichText: Bool { richTextCopy == nil && !editor.isComposing && editor.utf16Count > 0 }

    /// Whatever is copied somewhere else before this is ready stays on the clipboard.
    func copyRichText(to board: NSPasteboard) {
        let before = board.changeCount
        let progress = Task { [weak self] in
            try await Task.sleep(for: Self.patience)
            guard let window = self?.window else { return }
            let sign = CopyProgress()
            window.addTitlebarAccessoryViewController(sign)
            defer { sign.removeFromParent() }
            try await Task.sleep(for: .seconds(600)) // until it is cancelled
        }
        richTextCopy = Task.immediate { // the text and the selection are those of this moment
            defer { richTextCopy = nil; progress.cancel() }
            do {
                let (copy, markdown) = try await makeRichText()
                guard board.changeCount == before else { return }
                let item = NSPasteboardItem()
                item.setData(copy.html, forType: .html)
                if let rtfd = copy.rtfd { item.setData(rtfd, forType: .rtfd) }
                if let rtf = copy.rtf { item.setData(rtf, forType: .rtf) }
                item.setString(markdown, forType: .string)
                board.clearContents()
                guard board.writeObjects([item]) else { throw RichText.Failure() }
                SourceTextView.noteOwnCopy(on: board)
                NSAccessibility.post(element: window ?? editor, notification: .announcementRequested, userInfo: [.announcement: "Copied"])
            } catch {
                guard let window, window.isVisible, window.attachedSheet == nil else { return NSSound.beep() }
                window.presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
            }
        }
    }

    private var isInPreview: Bool {
        if let focus = window?.firstResponder as? NSView {
            if let preview, focus.isDescendant(of: preview) { return true }
            if focus === editor.textView { return false }
        }
        return layout == .preview // the table of contents has the focus, for example
    }

    private func makeRichText() async throws -> (RichText.Copy, markdown: String) {
        // Read at once, before the user goes on.
        let folder = folder, dialect = dialect, allowsRemoteImages = pipeline?.allowsRemoteImages ?? false
        let ranges = editor.textView.selectedRanges.map(\.rangeValue).filter { $0.length > 0 }, isWhole = isInPreview || ranges.isEmpty
        let text = editor.text
        let selection: (RichSelection, String)? = isWhole ? nil : ranges.count == 1
            ? (RichSelection(text as NSString, editor.index, range: ranges[0]), editor.text(in: ranges[0]))
            : { ($0, $1) }(RichSelection(pieces: ranges.map(editor.text(in:))), ranges.map(editor.text(in:)).joined(separator: "\n"))

        if isInPreview, let preview, preview.hasSelection, let part = try await preview.selectedPart() {
            let markdown = part.isWhole ? pipeline?.source(of: part) : nil
            let copy = try await RichText.copy(of: [part.html], folder: folder, allowsRemoteImages: allowsRemoteImages)
            if let markdown { return (copy, markdown) }
            // A part of a block is written anew, by the rules for pasting.
            let words = await preview.selectedText() ?? ""
            return (copy, await Self.markdown(of: part.html) ?? words)
        }
        guard let (part, markdown) = selection else {
            return (try await RichText.copy(of: TextSnapshot(copying: text as NSString), as: dialect, folder: folder, allowsRemoteImages: allowsRemoteImages), text)
        }
        let source = await Self.source(of: part, in: text)
        return (try await RichText.copy(of: source, as: dialect, folder: folder, allowsRemoteImages: allowsRemoteImages), markdown)
    }

    @concurrent private static func source(of part: RichSelection, in text: String) async -> TextSnapshot { TextSnapshot(copying: part.markdown(in: text) as NSString) }
    @concurrent private static func markdown(of html: String) async -> String? { PastedMarkdown(html: html)?.text }
}

/// A small spinner at the right end of the title bar, for a copy that takes a while.
final class CopyProgress: NSTitlebarAccessoryViewController {
    init() {
        super.init(nibName: nil, bundle: nil)
        layoutAttribute = .trailing
        let spinner = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.toolTip = "Copying as rich text"
        spinner.setAccessibilityLabel("Copying as rich text")
        spinner.startAnimation(nil)
        let row = NSStackView(views: [spinner])
        row.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 12)
        row.frame = NSRect(x: 0, y: 0, width: 36, height: 28)
        view = row
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
}
