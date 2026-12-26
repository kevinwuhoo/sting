import AppKit

/// A standard segmented control that paints itself: a grey track with a raised pill under the selected button. In a
/// toolbar the system's own drawing marks the selected button only faintly, and none of its styles change that.
/// Clicks, keyboard, accessibility and the dimming in background windows are the system's.
final class LayoutControl: NSSegmentedControl, NSViewToolTipOwner {
    /// For the toolbar, which draws glass around a control it is handed directly, bordered or not.
    func boxed() -> NSView {
        let box = NSView()
        box.addSubview(self)
        box.translatesAutoresizingMaskIntoConstraints = false
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: box.leadingAnchor), topAnchor.constraint(equalTo: box.topAnchor), bottomAnchor.constraint(equalTo: box.bottomAnchor),
            trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -4), // as far from the edge as from the top
        ])
        return box
    }

    private func frame(ofSegment i: Int) -> NSRect {
        let width = bounds.width / CGFloat(segmentCount)
        return NSRect(x: bounds.minX + width * CGFloat(i), y: bounds.minY, width: width, height: bounds.height)
    }

    /// One for each button.
    private(set) var toolTipTags: [NSView.ToolTipTag] = []

    /// The system places the tooltips as part of its own drawing, so without that they never show.
    override func layout() {
        super.layout()
        removeAllToolTips()
        toolTipTags = (0..<segmentCount).map { addToolTip(frame(ofSegment: $0), owner: self, userData: nil) }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData: UnsafeMutableRawPointer?) -> String {
        toolTipTags.firstIndex(of: tag).flatMap(toolTip(forSegment:)) ?? ""
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        NSColor(white: isDark ? 1 : 0, alpha: isDark ? 0.1 : 0.11).setFill()
        capsule(bounds).fill()

        for i in 0..<segmentCount {
            let segment = frame(ofSegment: i)
            if i == selectedSegment {
                NSGraphicsContext.saveGraphicsState()
                let shadow = NSShadow()
                shadow.shadowColor = .black.withAlphaComponent(0.25)
                shadow.shadowBlurRadius = 2
                shadow.shadowOffset = NSSize(width: 0, height: -0.5)
                shadow.set()
                (isDark ? NSColor(white: 0.42, alpha: 1) : .white).setFill()
                capsule(segment.insetBy(dx: 2, dy: 2)).fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            guard let image = image(forSegment: i) else { continue }
            let color = NSColor(white: isDark ? 1 : 0, alpha: i == selectedSegment ? 1 : 0.7)
            let size = image.size
            image.withSymbolConfiguration(.init(paletteColors: [color]))?
                .draw(in: NSRect(x: segment.midX - size.width / 2, y: segment.midY - size.height / 2, width: size.width, height: size.height),
                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    private func capsule(_ rect: NSRect) -> NSBezierPath { NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2) }
}
