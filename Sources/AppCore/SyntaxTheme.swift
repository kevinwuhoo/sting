import AppKit
import SourceHighlighting

/// Tokens differ in colour only. Other fonts would force layout, and layout is what makes typing slow.
@MainActor enum SyntaxTheme {
    /// What all of the source has. `TextSize` replaces it.
    static var base = attributes(size: TextSize.current)

    static func attributes(size: Double) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = (size * 3 / 13).rounded()
        return [.font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular), .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph]
    }

    static let colors: [TokenKind: NSColor] = [
        .heading: dynamic(light: 0x0550AE, dark: 0x79C0FF),
        .strong: dynamic(light: 0x953800, dark: 0xFFA657),
        .emphasis: dynamic(light: 0x8250DF, dark: 0xD2A8FF),
        .strikethrough: .secondaryLabelColor,
        .code: dynamic(light: 0xCF222E, dark: 0xFF7B72),
        .codeBlock: dynamic(light: 0x0A3069, dark: 0xA5D6FF),
        .fence: .secondaryLabelColor,
        .link: dynamic(light: 0x0969DA, dark: 0x58A6FF),
        .marker: dynamic(light: 0xBC4C00, dark: 0xF0883E),
        .quote: dynamic(light: 0x116329, dark: 0x7EE787),
        .frontmatter: .secondaryLabelColor,
    ]

    private static func dynamic(light: Int, dark: Int) -> NSColor {
        func color(_ hex: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
        let (l, d) = (color(light), color(dark))
        return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? d : l }
    }
}
