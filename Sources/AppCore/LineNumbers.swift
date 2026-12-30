import AppKit

/// The numbers at the left of the source, one at the first row of each line.
///
/// The text view draws them itself, together with the rows they belong to, so scrolling moves both at once and draws
/// only the rows that come into view. A view of their own, such as an `NSRulerView`, would have to follow every frame.
/// VoiceOver does not come across them, because to it they are only part of the picture.
final class LineNumbers: SourceOverlay {
    /// The part of the gutter that is there only for the numbers. Even, because the text view gives half of it to each
    /// side of the text and then moves the text over.
    private(set) var width: CGFloat = 0
    private(set) var isShown = false

    /// Room for this many digits. Four at first, so that few documents ever outgrow it. It never shrinks while a
    /// document is open: the text would jump back and forth when lines come and go around 10,000.
    private var digits = fewestDigits
    private static let fewestDigits = 4
    private static let gapToText = 14.0

    /// As of the last change that this has seen to.
    private var caretLine = 0, lineCount = 1, version = 0

    /// Wraps the text anew. The caller keeps the place; see `EditorView.applyLineNumbers`.
    func show(_ isShown: Bool) {
        self.isShown = isShown
        guard isShown else { return setWidth(0) }
        noteText()
        fit()
    }

    /// For another text or text size.
    func fit() {
        guard isShown else { return }
        digits = max(digits, Self.count(ofDigitsIn: lineCount))
        setWidth((CGFloat(digits) * numerals.advance / 2).rounded(.up) * 2)
    }

    func textLoaded() {
        guard isShown else { return }
        digits = Self.fewestDigits
        noteText()
        fit()
    }

    private func setWidth(_ width: CGFloat) {
        self.width = width
        let inset = NSSize(width: SourceTextView.margin + width / 2, height: SourceTextView.margin)
        if textView.textContainerInset != inset { textView.textContainerInset = inset }
        textView.needsDisplay = true
    }

    private static func count(ofDigitsIn number: Int) -> Int { String(number).utf8.count }

    // MARK: Changes

    private func noteText() {
        guard let editor else { return }
        (version, lineCount) = (editor.version, editor.index.count)
        caretLine = editor.index.line(at: min(textView.selectedRange().location, editor.utf16Count))
    }

    override func textChanged(byUser: Bool) { if isShown { textChanged() } }
    override func compositionChanged() { if isShown { textChanged() } }

    private func textChanged() {
        guard let editor else { return }
        let oldCount = lineCount, oldLine = caretLine
        noteText()
        if Self.count(ofDigitsIn: lineCount) > digits { return editor.widenGutter() }
        // The rows that move are drawn again anyway, but the lines below can also get other numbers where they are.
        if lineCount != oldCount {
            let seen = textView.visibleRect
            textView.setNeedsDisplay(NSRect(x: 0, y: seen.minY, width: textView.textContainerOrigin.x, height: seen.height))
        } else if caretLine != oldLine {
            redraw([oldLine, caretLine])
        }
    }

    /// In the middle of a change it does nothing, because `textChanged` is still to come.
    override func selectionChanged(byUser: Bool) {
        guard isShown, let editor, editor.version == version else { return }
        let line = editor.index.line(at: textView.selectedRange().location), old = caretLine
        guard line != old else { return }
        caretLine = line
        redraw([old, line])
    }

    private func redraw(_ lines: [Int]) {
        guard let editor else { return }
        let visible = editor.visibleLines(), height = 2 * numerals.rowHeight + SourceTextView.margin // more than one row
        for line in lines where visible.contains(line) || line == visible.upperBound { // an empty last line is not among them
            textView.setNeedsDisplay(NSRect(x: 0, y: editor.y(ofLine: Double(line)), width: textView.textContainerOrigin.x, height: height))
        }
    }

    // MARK: Drawing

    /// The numbers whose rows are in a part of the text view, and where they stand: the baseline of the row's text.
    func numbers(in area: NSRect) -> [(number: Int, baseline: CGFloat)] {
        guard let editor, let layout = textView.layoutManager, let container = textView.textContainer else { return [] }
        let index = editor.index, top = textView.textContainerOrigin.y, length = editor.utf16Count
        let glyphs = layout.glyphRange(forBoundingRect: NSRect(x: 0, y: area.minY - top, width: container.size.width, height: area.height), in: container)
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let usual = layout.defaultBaselineOffset(for: numerals.font)
        var numbers: [(number: Int, baseline: CGFloat)] = []
        if characters.length > 0 {
            for line in index.line(at: characters.location)...index.line(at: characters.upperBound - 1) {
                let start = index.start(of: line)
                guard start >= characters.location else { continue } // only later rows of this line are here
                let glyph = layout.glyphIndexForCharacter(at: start)
                // Emoji and other fonts can move the baseline of a row. The end of an empty line, and a tab, do not know it.
                let offset = layout.propertyForGlyph(at: glyph).contains(.controlCharacter) ? usual : layout.location(forGlyphAt: glyph).y
                numbers.append((line + 1, layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + offset + top))
            }
        }
        // An empty last line has no characters.
        if characters.upperBound == length, index.start(of: index.count - 1) == length {
            let row = layout.extraLineFragmentRect
            if row.height > 0, row.minY + top < area.maxY { numbers.append((index.count, row.minY + usual + top)) }
        }
        return numbers
    }

    func draw(in area: NSRect, _ context: CGContext) {
        guard area.minX < textView.textContainerOrigin.x else { return }
        let numerals = numerals, right = textView.textContainerOrigin.x + (textView.textContainer?.lineFragmentPadding ?? 0) - Self.gapToText
        var usual: (glyphs: [CGGlyph], places: [CGPoint]) = ([], []), current = usual
        for (number, baseline) in numbers(in: area) {
            var rest = number, x = right
            while rest > 0 {
                x -= numerals.advance
                let glyph = numerals.glyphs[rest % 10], place = CGPoint(x: x, y: -baseline) // the text matrix turns it over
                if number == caretLine + 1 { current.glyphs.append(glyph); current.places.append(place) } else { usual.glyphs.append(glyph); usual.places.append(place) }
                rest /= 10
            }
        }
        context.saveGState()
        let matrix = context.textMatrix
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (run, color) in [(usual, NSColor.secondaryLabelColor), (current, .labelColor)] where !run.glyphs.isEmpty {
            color.setFill()
            CTFontDrawGlyphs(numerals.font, run.glyphs, run.places, run.glyphs.count, context)
        }
        context.textMatrix = matrix
        context.restoreGState()
    }

    /// The digits of the source font, which are all equally wide. Drawing glyphs costs far less than drawing strings.
    private struct Numerals {
        let font: NSFont, glyphs: [CGGlyph], advance: CGFloat, rowHeight: CGFloat

        init(_ font: NSFont) {
            self.font = font
            var glyphs = [CGGlyph](repeating: 0, count: 10)
            CTFontGetGlyphsForCharacters(font, Array("0123456789".utf16), &glyphs, 10)
            self.glyphs = glyphs
            advance = CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, nil, 1)
            rowHeight = font.ascender - font.descender + font.leading
        }
    }
    private var made: Numerals?
    private var numerals: Numerals {
        let font = SyntaxTheme.base[.font] as! NSFont
        if let made, made.font == font { return made }
        let new = Numerals(font)
        made = new
        return new
    }
}

extension EditorView {
    static func applyLineNumbers() {
        for window in NSApplication.shared.windows { (window.windowController as? DocumentWindowController)?.editor.applyLineNumbers() }
    }
}
