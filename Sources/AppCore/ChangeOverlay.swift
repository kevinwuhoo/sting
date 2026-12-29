import AppKit

/// Marks lines that another program changed, behind nothing and in the way of nothing: clicks go through to the text.
/// `OutsideChanges` decides when. A mark is a view, so that it fades without drawing the text again.
final class ChangeOverlay: SourceOverlay {
    /// Empty ranges are places where lines were removed.
    private(set) var lines: [Range<Int>] = []
    /// By place in `lines`. Only for those that have been in view.
    private(set) var marks: [Int: NSView] = [:]

    func show(_ lines: [Range<Int>]) {
        hide()
        self.lines = lines
        place()
    }

    func hide() {
        for mark in marks.values { mark.removeFromSuperview() }
        marks = [:]
        lines = []
    }

    func fade(for seconds: Double) {
        let old = Array(marks.values)
        marks = [:]
        lines = []
        NSAnimationContext.runAnimationGroup { context in
            context.duration = seconds
            for mark in old { mark.animator().alphaValue = 0 }
        } completionHandler: {
            MainActor.assumeIsolated { for mark in old { mark.removeFromSuperview() } }
        }
    }

    override var followsLayout: Bool { !lines.isEmpty }
    override func scrolled() { if !lines.isEmpty { place() } }
    override func layoutChanged() { place(again: true) }

    /// Looks only at the lines in view, because TextKit would have to lay out the others.
    private func place(again: Bool = false) {
        guard !lines.isEmpty, let editor, !textView.isHiddenOrHasHiddenAncestor else { return }
        let visible = editor.visibleLines()
        for i in lines.indices where Self.isInView(lines[i], visible) && (again || marks[i] == nil) {
            let mark = marks[i] ?? Mark(isRemoval: lines[i].isEmpty)
            let top = editor.markEdge(aboveLine: lines[i].lowerBound)
            let height = lines[i].isEmpty ? 2 : max(editor.markEdge(aboveLine: lines[i].upperBound) - top, 2)
            mark.frame = NSRect(x: 0, y: lines[i].isEmpty ? top - 2 : top, width: textView.bounds.width, height: height)
            if marks[i] == nil { textView.addSubview(mark, positioned: .below, relativeTo: nil) } // below the bars
            marks[i] = mark
        }
    }

    static func isInView(_ lines: Range<Int>, _ visible: Range<Int>) -> Bool {
        lines.isEmpty ? visible.contains(lines.lowerBound) || visible.upperBound == lines.lowerBound : lines.overlaps(visible)
    }

    /// Only a colour of its layer, because a long one would need much memory to draw into.
    private final class Mark: NSView {
        private let color: NSColor

        init(isRemoval: Bool) {
            color = NSColor.systemGreen.withAlphaComponent(isRemoval ? 0.6 : 0.14)
            super.init(frame: .zero)
            wantsLayer = true
            autoresizingMask = .width
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() { layer?.backgroundColor = color.cgColor }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

private extension EditorView {
    /// Unlike `y(ofLine:)`, not beyond the text at the start and the end.
    func markEdge(aboveLine line: Int) -> CGFloat {
        min(max(y(ofLine: Double(line)), textView.textContainerOrigin.y), textView.frame.height - textView.textContainerInset.height)
    }
}
