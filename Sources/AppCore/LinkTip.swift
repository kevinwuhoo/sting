import AppKit

/// Shows where the link under the pointer goes, in a tooltip above it.
///
/// It is not in the page, so that no document can draw one of its own over it, and it takes no clicks.
final class LinkTip: NSView {
    nonisolated static let messageName = "pointed"

    /// Part of `PreviewPage.script`. Sends the address of a link when the pointer enters it, and null when it leaves.
    nonisolated static let script = """
    {
      const closest = Element.prototype.closest, read = Element.prototype.getAttribute, rects = Element.prototype.getClientRects;
      let link = null, isShown = false;
      function point(next, event) {
        if (next === link) return;
        link = next;
        const written = link && (read.call(link, 'href') ?? read.call(link, 'xlink:href'));
        if (written === null) return hide();
        let address = written;
        try { address = new URL(written, location.href).href; } catch { }
        isShown = true;
        const { clientX: x, clientY: y } = event, all = [...rects.call(link)];
        const line = all.find(r => x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) ?? new DOMRect(x, y, 0, 0);
        webkit.messageHandlers.\(messageName).postMessage([address.slice(0, 4000), x, line.top, line.right - x, line.height]);
      }
      function hide() {
        if (isShown) webkit.messageHandlers.\(messageName).postMessage(null);
        isShown = false;
      }
      addEventListener('mouseover', e => point(closest.call(e.target, 'a, area'), e));
      addEventListener('mouseout', e => { if (!e.relatedTarget) point(null); });
      addEventListener('scroll', hide, { capture: true, passive: true });
    }
    """

    private let label = NSTextField(wrappingLabelWithString: "")
    var text: String { label.stringValue }
    private var waiting: Task<Void, Never>?
    private static let most = NSSize(width: 460, height: 3) // the height in lines

    init() {
        super.init(frame: .zero)
        label.font = .toolTipsFont(ofSize: 12)
        label.lineBreakMode = .byCharWrapping // an address has no spaces
        label.isSelectable = false
        addSubview(label)
        isHidden = true
        wantsLayer = true
        shadow = NSShadow()
        shadow!.shadowColor = .black.withAlphaComponent(0.25)
        shadow!.shadowBlurRadius = 5
        shadow!.shadowOffset = NSSize(width: 0, height: -1.5)
        setAccessibilityElement(false) // VoiceOver reads the address of a link itself
        label.setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// After a moment, so that nothing flashes while the pointer only passes. From link to link it moves at once.
    func show(_ text: String, at link: NSRect, in room: NSRect) {
        waiting?.cancel()
        guard isHidden else { return place(text, at: link, in: room) }
        waiting = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
            self?.place(text, at: link, in: room)
        }
    }

    func hide() {
        waiting?.cancel()
        isHidden = true
    }

    /// `link` is the part of the link right of the pointer, on the pointer's line. The tip goes above it, because the
    /// pointer, and the page's own tooltip if the link has a title, are below.
    func place(_ text: String, at link: NSRect, in room: NSRect) {
        let width = min(Self.most.width, room.width - 32), font = label.font!
        let height = ceil(NSLayoutManager().defaultLineHeight(for: font)) * Self.most.height + 2
        label.stringValue = Self.shortened(text) { measured($0, in: width).height <= height }
        let size = measured(label.stringValue, in: width)
        label.frame = NSRect(origin: NSPoint(x: 8, y: 5), size: size)
        frame.size = NSSize(width: size.width + 16, height: size.height + 10)
        let above = link.maxY + 5
        frame.origin = NSPoint(x: max(min(link.minX - 8, room.maxX - 8 - frame.width), room.minX + 8),
                               y: above + frame.height <= room.maxY ? above : max(link.minY - 24 - frame.height, room.minY)) // clear of the pointer
        isHidden = false
        needsDisplay = true
    }

    private func measured(_ text: String, in width: CGFloat) -> NSSize {
        let cell = label.cell!.copy() as! NSTextFieldCell
        cell.stringValue = text
        let size = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000))
        return NSSize(width: ceil(size.width), height: ceil(size.height))
    }

    /// Of a website's address this shortens the path, and only then the start of the site's name. The end of the name
    /// says whose it is.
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

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        NSColor.windowBackgroundColor.setFill()
        shape.fill()
        NSColor.separatorColor.setStroke()
        shape.stroke()
    }
}

extension LinkTip {
    /// The address and its place, from the script's message.
    static func read(_ message: Any, zoom: CGFloat, folder: URL?) -> (address: String, place: NSRect)? {
        guard let parts = message as? [Any], parts.count == 5, let address = parts[0] as? String, let n = (Array(parts[1...]) as? [Double])?.map({ $0 * zoom }) else { return nil }
        return (readable(address, folder: folder), NSRect(x: n[0], y: n[1], width: n[2], height: n[3]))
    }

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
