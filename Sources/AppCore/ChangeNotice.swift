import AppKit

/// A bar below the toolbar, shown while the file on disk has changes that unsaved edits keep from appearing.
final class ChangeNotice: NSTitlebarAccessoryViewController {
    static let message = "This file was changed by another program."
    let reloadButton = NSButton(title: "Reload", target: nil, action: nil)
    private let onReload: () -> Void

    init(onReload: @escaping () -> Void) {
        self.onReload = onReload
        super.init(nibName: nil, bundle: nil)
        layoutAttribute = .bottom

        let icon = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)!)
        icon.contentTintColor = .systemYellow
        let label = NSTextField(labelWithString: Self.message + " You have unsaved edits.")
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        reloadButton.controlSize = .small
        reloadButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        reloadButton.toolTip = "Replace your edits with the file on disk. Undo brings them back."
        reloadButton.target = self
        reloadButton.action = #selector(reload)

        let row = NSStackView(views: [icon, label, reloadButton])
        row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        row.frame = NSRect(x: 0, y: 0, width: 520, height: 30)
        view = row
        fullScreenMinHeight = 30 // otherwise it hides along with the toolbar
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func reload() { onReload() }
}
