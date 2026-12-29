import AppKit

/// Where text is in the pane, for `gj`, Control-D, `zz` and the like. In the text view's coordinates.
extension VimPane {
    private var layout: NSLayoutManager { textView.layoutManager! }
    private var container: NSTextContainer { textView.textContainer! }
    private var origin: NSPoint { textView.textContainerOrigin }

    var rowHeight: Double { layout.defaultLineHeight(for: SyntaxTheme.base[.font] as! NSFont) + (SyntaxTheme.base[.paragraphStyle] as! NSParagraphStyle).lineSpacing }

    /// The rectangle of the row that holds a character, in the container's coordinates, and its characters.
    private func row(at offset: Int) -> (rect: NSRect, characters: NSRange) {
        settle()
        let count = length
        if count == 0 || offset >= count && text(from: count - 1, to: count) == "\n" {
            layout.ensureLayout(forCharacterRange: NSRange(location: max(0, count - 1), length: min(1, count)))
            let last = layout.extraLineFragmentRect
            return (last.height > 0 ? last : NSRect(x: 0, y: 0, width: container.size.width, height: rowHeight), NSRange(location: count, length: 0))
        }
        var glyphs = NSRange()
        let rect = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: min(offset, count - 1)), effectiveRange: &glyphs)
        return (rect, layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
    }

    func place(of offset: Int) -> (x: Double, top: Double, bottom: Double) {
        let offset = clamp(offset), (rect, characters) = row(at: offset)
        var x = rect.minX + container.lineFragmentPadding
        if characters.length > 0 {
            let glyph = layout.glyphIndexForCharacter(at: min(offset, length - 1))
            x = offset < length ? rect.minX + layout.location(forGlyphAt: glyph).x : layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).maxX
        }
        return (x + origin.x, rect.minY + origin.y, rect.maxY + origin.y)
    }

    func offset(x: Double, y: Double) -> Int {
        settle()
        guard length > 0 else { return 0 }
        let point = NSPoint(x: x - origin.x, y: max(0, y - origin.y)), last = layout.extraLineFragmentRect
        if point.y >= layout.usedRect(for: container).maxY || last.height > 0 && point.y >= last.minY { return length }
        var part: CGFloat = 0
        let found = layout.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: &part)
        guard part > 0.5, found < length, text(from: found, to: found + 1) != "\n" else { return found }
        let next = textView.textStorage!.mutableString.rangeOfComposedCharacterSequence(at: found).upperBound
        return next < length && next == row(at: found).characters.upperBound ? found : next // after it comes the next row
    }

    /// Goes up or down by rows as they are on screen, near `x` if that is not negative.
    func moveVertically(from offset: Int, by amount: Int, pages: Bool, x: Double) -> Int {
        let x = x >= 0 ? x : place(of: offset).x
        if pages {
            let middle = row(at: clamp(offset)).rect.midY + origin.y
            return self.offset(x: x, y: max(origin.y, middle + Double(amount) * viewSize.height))
        }
        var at = clamp(offset)
        for _ in 0..<min(abs(amount), length + 1) {
            let characters = row(at: at).characters
            if amount > 0 {
                let endsText = characters.upperBound >= length && text(from: length - 1, to: length) != "\n"
                if characters.length == 0 || endsText { return length }
                at = characters.upperBound
            } else {
                if characters.location == 0 { return 0 }
                at = characters.location - 1
            }
        }
        return self.offset(x: x, y: row(at: at).rect.midY + origin.y)
    }

    func rowEdge(at offset: Int, isEnd: Bool) -> Int {
        let characters = row(at: clamp(offset)).characters, end = characters.upperBound
        guard isEnd else { return characters.location }
        return end == length && (end == 0 || text(from: end - 1, to: end) != "\n") ? end : max(characters.location, end - 1)
    }

    // MARK: Scrolling

    var viewSize: NSSize { editor?.contentView.bounds.size ?? .zero }

    /// A short text is laid out whole, so that the view is exactly as high as it. For a long one TextKit's estimate has to do.
    private func settleHeight() {
        settle()
        scrollToShown()
        guard length < 100_000 else { return }
        layout.ensureLayout(for: container)
        if textView.frame.height < layout.usedRect(for: container).maxY + 2 * textView.textContainerInset.height { textView.sizeToFit() }
    }
    /// Scrolls as little as it takes to see a row. One that is far away goes to the middle.
    func reveal(_ offset: Int) {
        settleHeight()
        guard let view = editor?.contentView.bounds else { return }
        var (_, top, bottom) = place(of: offset)
        if bottom > textView.frame.height { // the text view does not know yet that it is this high
            textView.scrollRangeToVisible(NSRange(location: clamp(offset), length: 0))
            (_, top, bottom) = place(of: offset)
        }
        if top >= view.minY - 1, bottom <= view.maxY + 1 { return }
        let isFar = top < view.minY - view.height / 2 || bottom > view.maxY + view.height / 2
        scroll(to: isFar ? (top + bottom - view.height) / 2 : top < view.minY ? (offset == 0 ? 0 : top) : bottom - view.height)
    }

    var scrollTop: Double {
        settleHeight()
        return editor.map { $0.contentView.bounds.minY } ?? 0
    }
    var textHeight: Double {
        settleHeight()
        return textView.frame.height
    }
    func scroll(to y: Double) {
        guard let editor, y.isFinite else { return }
        settleHeight()
        let end = max(0, textView.frame.height - viewSize.height)
        editor.contentView.scroll(to: NSPoint(x: editor.contentView.bounds.minX, y: min(max(0, y), end)))
        editor.reflectScrolledClipView(editor.contentView)
    }
}
