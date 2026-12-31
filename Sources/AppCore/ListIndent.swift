import AppKit
import SourceEditing

/// Starts the wrapped rows of a list item under its words.
///
/// It answers while TextKit lays out a row, so the text needs no attributes for it: those would end up in undo, and
/// setting them would lay out the text again.
final class SourceContainer: NSTextContainer {
    /// Because of the override below, TextKit would otherwise lay out all the text above the part on screen. It still
    /// asks for every row.
    override var isSimpleRectangularTextContainer: Bool { true }

    var lineUpListItems = false
    /// Where the line that holds a character starts.
    var lineStart: (Int) -> Int = { $0 }
    /// How wide each ASCII character is, as far as it was needed. In a monospaced font only the first counts.
    private var measured: (font: NSFont, advances: [CGFloat?])?
    /// A longer head is not worth reading for every row.
    private static let maxHead = 200

    override func lineFragmentRect(forProposedRect proposed: NSRect, at location: Int, writingDirection: NSWritingDirection, remaining: UnsafeMutablePointer<NSRect>?) -> NSRect {
        var row = super.lineFragmentRect(forProposedRect: proposed, at: location, writingDirection: writingDirection, remaining: remaining)
        guard lineUpListItems, location > 0, let text = layoutManager?.textStorage, location < text.length, text.mutableString.character(at: location - 1) != 10 else { return row }
        // Deep in a narrow pane, the words need the room more.
        let indent = min(self.indent(in: text, from: lineStart(location), to: location), (row.width / 2).rounded(.down))
        row.size.width -= indent
        if writingDirection != .rightToLeft { row.origin.x += indent }
        return row
    }

    /// The width of everything before the item's words. Zero if the line is not a list item.
    private func indent(in text: NSTextStorage, from start: Int, to end: Int) -> CGFloat {
        let count = min(end - start, Self.maxHead)
        guard count > 0 else { return 0 }
        let head = [UInt16](unsafeUninitializedCapacity: count) {
            text.mutableString.getCharacters($0.baseAddress!, range: NSRange(location: start, length: count))
            $1 = count
        }
        guard let words = ListItem.textStart(in: head), let font = text.attribute(.font, at: start, effectiveRange: nil) as? NSFont else { return 0 }
        // There is only ASCII before the words. Tabs go to the stops of the paragraph style.
        if measured?.font != font { measured = (font, Array(repeating: nil, count: font.isFixedPitch ? 1 : 128)) }
        func advance(_ c: UInt16) -> CGFloat {
            let i = Int(c) % measured!.advances.count
            if let known = measured!.advances[i] { return known }
            let width = (String(UnicodeScalar(UInt8(c & 127))) as NSString).size(withAttributes: [.font: font]).width
            measured!.advances[i] = width
            return width
        }
        lazy var stops = (text.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle ?? .default).tabStops.map(\.location)
        return head[..<words].reduce(0) { x, c in c == 9 ? stops.first { $0 > x } ?? x + advance(32) : x + advance(c) }
    }
}

extension EditorView {
    static func applyListIndent() {
        for window in NSApplication.shared.windows { (window.windowController as? DocumentWindowController)?.editor.applyListIndent() }
    }
}
