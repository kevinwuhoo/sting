import AppKit

/// What someone types to go somewhere: `120`, or `120:7` for a column too. Both count from 1.
struct LinePlace: Equatable {
    var line: Int
    var column = 1

    init?(_ text: String) {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        let numbers = parts.map { part -> Int? in
            guard !part.isEmpty, part.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return max(Int(part) ?? .max, 1) // too large a number is past the end
        }
        guard (1...2).contains(numbers.count), let line = numbers[0] else { return nil }
        self.line = line
        guard numbers.count == 2 else { return }
        guard let column = numbers[1] else { return nil }
        self.column = column
    }
}

/// The small bar of Edit > Go to Line. It lies over a pane, not in the text like the other floating bars: it takes the
/// keyboard, stays where it is when the text scrolls, and is of use over the preview too.
final class GoToLineBar: FloatingBar, NSTextFieldDelegate {
    let field = NSTextField()
    private let onGo: (LinePlace) -> Void
    private weak var pane: NSView?
    /// Gets the keyboard back.
    private weak var reader: NSView?
    var isOpen: Bool { superview != nil }

    init(onGo: @escaping (LinePlace) -> Void) {
        self.onGo = onGo
        super.init(label: "Go to line")
        setAccessibilityRole(.group)
        let label = NSTextField(labelWithString: "Go to line")
        field.placeholderString = "120 or 120:7"
        field.bezelStyle = .roundedBezel
        field.delegate = self
        field.setAccessibilityLabel("Go to line")
        field.setAccessibilityHelp("Type a line, or a line and a column with a colon between them")
        (field.cell as? NSTextFieldCell)?.isScrollable = true
        let height = 38.0
        label.sizeToFit()
        field.setFrameSize(NSSize(width: 96, height: field.intrinsicContentSize.height))
        label.setFrameOrigin(NSPoint(x: 10, y: ((height - label.frame.height) / 2).rounded()))
        field.setFrameOrigin(NSPoint(x: label.frame.maxX + 6, y: ((height - field.frame.height) / 2).rounded()))
        addSubview(label)
        addSubview(field)
        setFrameSize(NSSize(width: field.frame.maxX + 10, height: height))
    }

    /// At the top right of `area`, where lines are least likely to reach.
    func open(over pane: NSView, area: NSRect, reader: NSView) {
        (self.pane, self.reader) = (pane, reader)
        if !isOpen { field.stringValue = "" }
        if superview !== pane { pane.addSubview(self) }
        setFrameOrigin(NSPoint(x: max(area.minX + 4, area.maxX - frame.width - 20), y: pane.isFlipped ? area.minY + 8 : area.maxY - frame.height - 8))
        autoresizingMask = [.minXMargin, pane.isFlipped ? .maxYMargin : .minYMargin]
        window?.makeFirstResponder(field) // selects what is there
    }

    /// The keyboard goes back to the pane, and that ends the bar; see `controlTextDidEndEditing`.
    func close() { window?.makeFirstResponder(reader) }

    /// Also when the user clicks somewhere else. Not while the keyboard is still changing hands.
    func controlTextDidEndEditing(_ note: Notification) {
        DispatchQueue.main.async { [weak self] in
            if let self, field.currentEditor() == nil { removeFromSuperview() }
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(cancelOperation(_:)): close()
        case #selector(insertNewline(_:)):
            guard let place = LinePlace(field.stringValue) else {
                NSSound.beep()
                textView.selectAll(nil)
                break
            }
            close()
            onGo(place)
        default: return false
        }
        return true
    }
}

extension DocumentWindowController {
    @objc func goToLine(_ sender: Any?) {
        let bar = goToLineBar ?? GoToLineBar { [weak self] in self?.go(to: $0) }
        goToLineBar = bar
        if layout == .preview, let preview {
            bar.open(over: previewPane, area: preview.frame, reader: preview)
        } else {
            bar.open(over: editor, area: editor.contentView.frame, reader: editor.textView)
        }
    }

    /// Both panes go there, as from the table of contents. In the Preview layout the caret waits there for the source.
    func go(to place: LinePlace) {
        let line = min(place.line, editor.lineCount) - 1
        jump(toLine: line, caret: editor.location(ofLine: line, column: place.column))
        if layout != .preview { editor.showCaretAfterJump() }
    }
}
