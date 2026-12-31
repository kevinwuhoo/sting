import AppKit

/// Vim's cursor: a block over a character, or a line below it in replace mode. In insert mode the text view shows its own.
/// VoiceOver goes by the text view's selection and does not see this.
final class VimCaret: NSView {
    struct Mark: Equatable { var rect: NSRect, isLine = false }
    var marks: [Mark] = [] { didSet { if marks != oldValue { needsDisplay = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.addObserver(self, selector: #selector(windowChanged), name: name, object: nil)
        }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func windowChanged(_ note: Notification) { if note.object as? NSWindow === window { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Only an outline while the keys go elsewhere.
    private var isActive: Bool { window?.isKeyWindow == true && window?.firstResponder === superview }

    override func draw(_ dirtyRect: NSRect) {
        let color = NSColor.controlAccentColor
        for mark in marks {
            let rect = mark.rect.offsetBy(dx: -frame.minX, dy: -frame.minY)
            if mark.isLine {
                color.setFill()
                rect.fill()
            } else if isActive {
                color.withAlphaComponent(0.5).setFill()
                rect.fill(using: .sourceOver)
            } else {
                color.setStroke()
                NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5)).stroke()
            }
        }
    }
}

extension VimPane {
    /// Whether the text view shows its own.
    private var usesPlainCaret: Bool { mode == .insert && (given?.count ?? 1) < 2 }

    func updateCaret() {
        if usesPlainCaret {
            guard caret.superview != nil else { return }
            caret.removeFromSuperview()
            textView.insertionPointColor = usualCaretColor ?? .textColor
            return textView.updateInsertionPointStateAndRestartTimer(true)
        }
        if caret.superview == nil {
            usualCaretColor = textView.insertionPointColor
            textView.insertionPointColor = .clear
            textView.addSubview(caret)
        }
        var marks: [VimCaret.Mark] = []
        if mode == .insert, let given { // the insert of a block, in all its lines that are in view
            let view = editor?.contentView.bounds ?? .infinite
            for (_, offset) in given.prefix(2000) {
                let place = place(of: offset)
                if place.bottom >= view.minY, place.top <= view.maxY { marks.append(.init(rect: NSRect(x: place.x, y: place.top, width: 1.5, height: place.bottom - place.top), isLine: true)) }
            }
        } else {
            let rect = block(at: cursor ?? textView.selectedRange().location)
            marks = [mode == .replace ? .init(rect: NSRect(x: rect.minX, y: rect.maxY - 2, width: rect.width, height: 2), isLine: true) : .init(rect: rect)]
        }
        let frame = marks.dropFirst().reduce(marks.first?.rect ?? .zero) { $0.union($1.rect) }
        if caret.frame != frame {
            caret.frame = frame
            caret.needsDisplay = true
        }
        caret.marks = marks
    }

    /// Around the character at an offset, or as wide as a space where there is none.
    private func block(at offset: Int) -> NSRect {
        let offset = clamp(offset), place = place(of: offset), layout = textView.layoutManager!
        var width = 0.0
        if offset < length, text(from: offset, to: offset + 1) != "\n" {
            let characters = textView.textStorage!.mutableString.rangeOfComposedCharacterSequence(at: offset)
            let glyphs = layout.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
            width = layout.boundingRect(forGlyphRange: glyphs, in: textView.textContainer!).width
        }
        if width < 2 || width > 400 { width = (" " as NSString).size(withAttributes: SyntaxTheme.base).width }
        return NSRect(x: place.x, y: place.top, width: width, height: place.bottom - place.top)
    }

    // MARK: Matches of the last search

    /// Marks those in view, like the ones of Find, which come first while its bar is open. Called before every drawing.
    func markMatches() {
        guard let editor, !engine.isRunning else { return }
        let layout = textView.layoutManager
        func clear() {
            if hasMarks { layout?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: length)) }
            hasMarks = false
            marked = nil
        }
        guard marksMatches, isOpen, !editor.isFindBarVisible else { return clear() }
        let lines = editor.visibleLines(), start = editor.index.start(of: lines.lowerBound)
        let range = NSRange(location: start, length: editor.index.start(of: lines.upperBound) - start)
        if let marked, marked.version == editor.version, marked.range.intersection(range) == range { return }
        // Typing leaves the marks as they are until the next command.
        if mode.typesText, let marked, marked.version != editor.version { return }
        clear()
        marked = (editor.version, range)
        guard range.length > 0, range.length < 200_000 else { return } // a very long line
        guard case .done(let found) = engine.call("matches", for: self, [range.location, range.upperBound], limit: VimEngine.searchLimit), let found = found?.toString() else { return }
        for (from, to) in Self.pairs(found) where from >= range.location && to <= range.upperBound && from < to {
            layout?.addTemporaryAttribute(.backgroundColor, value: SourceLayoutManager.mark, forCharacterRange: NSRange(location: from, length: to - from))
            hasMarks = true
        }
    }
}
