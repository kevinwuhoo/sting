import AppKit

/// Shows where the link under the pointer goes, at the bottom left of the preview.
///
/// It is not in the page, so that no document can draw one of its own over it, and it takes no clicks.
final class LinkBar: NSView {
    nonisolated static let messageName = "pointed"

    /// Part of `PreviewPage.script`. Sends the address of a link when the pointer enters it, and null when it leaves.
    nonisolated static let script = """
    {
      const closest = Element.prototype.closest, read = Element.prototype.getAttribute;
      let link = null, isShown = false;
      function point(next) {
        if (next === link) return;
        link = next;
        const written = link && (read.call(link, 'href') ?? read.call(link, 'xlink:href'));
        if (written === null) return hide();
        let address = written;
        try { address = new URL(written, location.href).href; } catch { }
        isShown = true;
        webkit.messageHandlers.\(messageName).postMessage(address.slice(0, 4000));
      }
      function hide() {
        if (isShown) webkit.messageHandlers.\(messageName).postMessage(null);
        isShown = false;
      }
      addEventListener('mouseover', e => point(closest.call(e.target, 'a, area')));
      addEventListener('mouseout', e => { if (!e.relatedTarget) point(null); });
      addEventListener('scroll', hide, { capture: true, passive: true });
    }
    """

    private let label = NSTextField(labelWithString: "")
    var text: String { label.stringValue }

    init() {
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingMiddle
        addSubview(label)
        autoresizingMask = [.maxXMargin, .maxYMargin]
        isHidden = true
        setAccessibilityElement(false) // VoiceOver reads the address of a link itself
        label.setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ text: String, in width: CGFloat) {
        label.stringValue = Self.shortened(text) { ceil($0.size(withAttributes: [.font: self.label.font!]).width) + 20 <= max(width - 20, 0) }
        let size = label.intrinsicContentSize
        // The scroll bar stays free.
        frame = NSRect(x: 0, y: 0, width: min(ceil(size.width) + 16, max(width - 20, 0)), height: size.height + 8)
        label.frame = NSRect(x: 8, y: 4, width: max(bounds.width - 16, 0), height: size.height)
        isHidden = false
        needsDisplay = true
    }

    /// The label cuts out the middle of a long text. In the address of a website that could be the end of the site's
    /// name, which says whose it is. So this shortens the path instead, and then the start of the name.
    private static func shortened(_ text: String, fits: (String) -> Bool) -> String {
        guard !fits(text), let start = text.range(of: "://")?.upperBound, ["http", "https"].contains(text[..<start].dropLast(3)) else { return text }
        let end = text[start...].firstIndex { "/?#".contains($0) } ?? text.endIndex
        var site = String(text[..<start]), name = text[start..<end]
        let path = text[end...]
        while name.count > 1, !fits(site + (name.startIndex == start ? "" : "…") + name + "…" + path.suffix(4)) { name.removeFirst() }
        site += (name.startIndex == start ? "" : "…") + name
        var least = 0, most = path.count
        while least + 1 < most {
            let kept = (least + most) / 2
            if fits(site + path.prefix(kept / 2) + "…" + path.suffix(kept - kept / 2)) { least = kept } else { most = kept }
        }
        return path.isEmpty ? site : site + path.prefix(least / 2) + "…" + path.suffix(least - least / 2)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Only the corner inside the pane is round.
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: NSRect(x: -10, y: -10, width: bounds.width + 9.5, height: bounds.height + 9.5), xRadius: 5, yRadius: 5)
        NSColor.windowBackgroundColor.setFill()
        shape.fill()
        NSColor.separatorColor.setStroke()
        shape.stroke()
    }
}

extension LinkBar {
    /// An address as people read it, without a way to look like another one. `address` is as WebKit gives it: whole,
    /// with everything unusual in it encoded, and with letters from other alphabets in a site's name as "xn--".
    static func readable(_ address: String, folder: URL?) -> String {
        guard var parts = URLComponents(string: address) else { return clean(address) }
        if parts.scheme == PreviewSchemeHandler.scheme {
            guard parts.host != PreviewSchemeHandler.host else { return clean(place(parts, in: folder)) }
            parts.scheme = "https" // see PreviewView.open
        }
        if ["http", "https"].contains(parts.scheme) {
            // "https://bank.com@example.com" goes to example.com.
            (parts.user, parts.password) = (nil, nil)
            // The end of a site's name says whose it is, so that must not be what is cut out of the middle.
            if let host = parts.encodedHost, host.count > 50, let range = parts.rangeOfHost, let text = parts.string {
                return clean(decoded(text.replacingCharacters(in: range, with: "…" + host.suffix(50))))
            }
        }
        return clean(decoded(parts.string ?? address))
    }

    /// A heading, or a file as seen from the document's folder. Without a folder that is "/".
    private static func place(_ parts: URLComponents, in folder: URL?) -> String {
        var base = folder?.path(percentEncoded: false) ?? "/"
        if !base.hasSuffix("/") { base += "/" }
        let heading = parts.fragment.map { "#" + $0 } ?? ""
        if parts.path == base, !heading.isEmpty { return heading }
        let path = parts.path.hasPrefix(base) && parts.path != base ? String(parts.path.dropFirst(base.count)) : (parts.path as NSString).abbreviatingWithTildeInPath
        return path + heading
    }

    /// Shows letters of other alphabets. Anything else stays encoded, because it may have a meaning in an address.
    private static func decoded(_ address: String) -> String {
        address.replacing(/(?:%[89A-Fa-f][0-9A-Fa-f])+/) { match in
            let text = String(match.output).removingPercentEncoding
            return text.flatMap { $0.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) } ? $0 : nil } ?? String(match.output)
        }
    }

    /// Without line breaks and characters that cannot be seen, some of which turn the direction of the text around.
    private static func clean(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter {
            switch $0.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .unassigned, .privateUse: false
            default: true
            }
        }))
    }
}
