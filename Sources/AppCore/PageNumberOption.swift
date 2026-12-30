import AppKit

extension Preference {
    /// Not in the Settings window: it is offered where something is printed or exported.
    static let pageNumbers = Preference("Page numbers", offKey: "printsWithoutPageNumbers")
}

/// The checkbox in the print panel and in the panel of Export as PDF. Both remember the same choice.
final class PageNumberOption: NSViewController, NSPrintPanelAccessorizing {
    let button = NSButton(checkboxWithTitle: Preference.pageNumbers.title, target: nil, action: nil)

    override func loadView() {
        button.target = self
        button.action = #selector(toggle)
        button.state = Preference.pageNumbers.isOn ? .on : .off
        button.translatesAutoresizingMaskIntoConstraints = false
        view = NSView()
        view.addSubview(button)
        NSLayoutConstraint.activate([
            button.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            button.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),
            button.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            button.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 20),
        ])
        view.frame.size = view.fittingSize
    }

    /// The print panel puts its settings here, again whenever a preset changes them.
    override var representedObject: Any? {
        didSet { if isViewLoaded { button.state = showsNumbers ? .on : .off } }
    }

    /// What is printed now. The panel draws its pages again when this changes.
    @objc dynamic var showsNumbers: Bool {
        get { (representedObject as? NSPrintInfo)?.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] as? Bool ?? Preference.pageNumbers.isOn }
        set { (representedObject as? NSPrintInfo)?.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] = newValue }
    }

    func keyPathsForValuesAffectingPreview() -> Set<String> { ["showsNumbers"] }

    func localizedSummaryItems() -> [[NSPrintPanel.AccessorySummaryKey: String]] {
        [[.itemName: button.title, .itemDescription: showsNumbers ? "On" : "Off"]]
    }

    @objc private func toggle() {
        showsNumbers = button.state == .on
        Preference.pageNumbers.isOn = button.state == .on
    }
}
