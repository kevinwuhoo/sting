import AppKit

/// Draws "3 of 12" at the foot of each page while a page is printed.
///
/// WebKit ignores AppKit's own header and footer and has no margin boxes in CSS (tried on macOS 27.3). But AppKit asks
/// the view that is printed to draw around each page, and that is a method any view may override. WebKit's view is of a
/// class we cannot name, so its subclass is made when something is first printed. Drawing on the page itself, rather
/// than on the finished PDF, keeps text and links as WebKit made them, and the print panel shows the numbers too.
package enum PageNumbers {
    /// The view of a new print operation. `NSPrintInfo.AttributeKey.headerAndFooter` then decides whether there are numbers.
    @MainActor package static func add(to view: NSView) {
        guard let original = object_getClass(view), let numbered = subclass(of: original) else { return }
        object_setClass(view, numbered)
    }

    @MainActor private static func subclass(of original: AnyClass) -> AnyClass? {
        let name = "StingNumbered" + NSStringFromClass(original)
        if let made = objc_lookUpClass(name) { return made }
        let selector = #selector(NSView.drawPageBorder(with:))
        guard let method = class_getInstanceMethod(original, selector), let made = objc_allocateClassPair(original, name, 0) else { return nil }
        // WebKit's own version is left out: it only draws headers of a private kind, which nobody sets, and it calls
        // this method a second time, on the main thread.
        let draw: @convention(block) @Sendable (NSView, NSSize) -> Void = { _, paper in PageNumbers.draw(on: paper) }
        class_addMethod(made, selector, imp_implementationWithBlock(draw), method_getTypeEncoding(method))
        objc_registerClassPair(made)
        return made
    }

    /// Runs on the thread that prints. The operation knows the page's place in the whole document, whatever part is printed.
    private static func draw(on paper: NSSize) {
        guard let operation = NSPrintOperation.current,
              operation.printInfo.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] as? Bool == true,
              let text = text(page: operation.currentPage, of: operation.pageRange) else { return }
        draw(text, on: paper, scale: operation.printInfo.scalingFactor)
    }

    static func draw(_ text: String, on paper: NSSize, scale: Double) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let line = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor(srgbRed: 0x59 / 255, green: 0x63 / 255, blue: 0x6e / 255, alpha: 1), // --muted
        ])
        let size = line.size()
        // The print panel calls its context flipped although the page's foot is at 0, which would turn the text over.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        // The page is scaled, but the paper and its margins are not.
        context.scaleBy(x: 1 / scale, y: 1 / scale)
        line.draw(at: NSPoint(x: (paper.width - size.width) / 2, y: (PrintPage.margin - size.height) / 2))
    }

    /// A single page needs no number.
    static func text(page: Int, of pages: NSRange) -> String? { pages.length > 1 ? "\(page) of \(pages.length)" : nil }
}
