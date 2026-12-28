import AppKit

/// A strip above the preview, shown once per window when the page has left out images from the web.
final class ImageNotice: NSVisualEffectView {
    static let message = "Images from the web are not shown."
    static let height = 30.0
    let loadButton = NSButton(title: "Load Images", target: nil, action: nil)
    let closeButton = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")!, target: nil, action: nil)
    private let onLoad: () -> Void, onClose: () -> Void

    init(onLoad: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.onLoad = onLoad
        self.onClose = onClose
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: Self.height))
        material = .headerView
        blendingMode = .withinWindow

        let label = NSTextField(labelWithString: Self.message)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = Self.message
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.init(1), for: .horizontal)
        loadButton.controlSize = .small
        loadButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        loadButton.toolTip = "The websites that hold them can then tell that you opened the document."
        loadButton.target = self
        loadButton.action = #selector(load)
        closeButton.isBordered = false
        closeButton.toolTip = "Close"
        closeButton.target = self
        closeButton.action = #selector(close)

        let row = NSStackView(views: [label, loadButton, closeButton])
        row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 10)
        addSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        let line = NSBox(frame: NSRect(x: 0, y: 0, width: bounds.width, height: 1))
        line.boxType = .separator
        line.autoresizingMask = [.width, .maxYMargin]
        addSubview(line)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func load() { onLoad() }
    @objc private func close() { onClose() }
}
