import AppKit

/// Holds the preview, and above it the standard find bar once Find is used.
///
/// The bar and the search come from `NSTextFinder` and WebKit. Commands sent to the preview reach this view through
/// the responder chain, because `WKWebView` does not handle them itself.
final class PreviewPane: NSView, NSMenuItemValidation, @preconcurrency NSTextFinderBarContainer {
    private(set) var preview: PreviewView?
    /// Made when Find is first used.
    private(set) var finder: NSTextFinder?

    func attach(_ preview: PreviewView) {
        self.preview = preview
        preview.frame = bounds
        preview.autoresizingMask = [.width, .height]
        addSubview(preview)
        preview.onPointAtLink = { [weak self] in self?.show(link: $0) }
    }

    /// Made when the pointer is first on a link.
    private(set) var linkTip: LinkTip?

    private func show(link: (address: String, place: NSRect)?) {
        guard let link, let preview, !link.address.isEmpty else { linkTip?.hide(); return }
        let tip = linkTip ?? LinkTip()
        if linkTip == nil {
            addSubview(tip)
            linkTip = tip
        }
        tip.show(link.address, at: convert(link.place, from: preview), in: preview.frame)
    }

    /// The link may be somewhere else now.
    override func resizeSubviews(withOldSize size: NSSize) {
        linkTip?.hide()
        super.resizeSubviews(withOldSize: size)
    }

    /// The finder does not retain its client.
    func detachFinder() {
        finder?.client = nil
        finder?.findBarContainer = nil
        finder = nil
    }

    // MARK: Commands

    /// The Edit > Find items name their action in their tag.
    @objc func performFindPanelAction(_ sender: Any?) {
        guard let item = sender as? NSMenuItem, let action = NSTextFinder.Action(rawValue: item.tag), canPerform(action), let preview else { return }
        if action == .setSearchString { return searchForSelection(in: preview) }
        let finder = finder ?? makeFinder(for: preview)
        self.finder = finder
        if action != .showFindInterface { preview.onUserInput() } // the source follows
        finder.performAction(action)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action != #selector(performFindPanelAction) || NSTextFinder.Action(rawValue: item.tag).map(canPerform) == true
    }

    private func canPerform(_ action: NSTextFinder.Action) -> Bool {
        guard let preview, preview.alphaValue > 0 else { return false }
        return switch action {
        case .showFindInterface: true
        case .hideFindInterface: isFindBarVisible
        case .nextMatch, .previousMatch: NSPasteboard(name: .find).string(forType: .string)?.isEmpty == false
        case .setSearchString: preview.hasSelection
        default: false // the preview cannot be edited
        }
    }

    private func makeFinder(for preview: PreviewView) -> NSTextFinder {
        let finder = NSTextFinder()
        finder.client = preview
        finder.findBarContainer = self
        NotificationCenter.default.addObserver(self, selector: #selector(searchTextChanged), name: NSControl.textDidChangeNotification, object: nil)
        return finder
    }

    /// WebKit would hand the finder the whole page if the selection has been scrolled out of view, where nothing is laid
    /// out. So a finder over just the selected text passes it to the pasteboard and to every other finder in the app.
    private func searchForSelection(in preview: PreviewView) {
        Task {
            guard let text = await preview.selectedText(), !text.isEmpty else { return }
            let client = SelectedText(text), finder = NSTextFinder()
            finder.client = client
            finder.performAction(.setSearchString)
            withExtendedLifetime(client) {}
        }
    }

    private final class SelectedText: NSObject, NSTextFinderClient {
        let string: String
        var firstSelectedRange: NSRange { NSRange(location: 0, length: string.utf16.count) }
        init(_ string: String) { self.string = string }
    }

    // MARK: Find as you type

    /// The finder's own incremental search finds matches in a web view but does not scroll to them, so this asks
    /// WebKit instead. Return and the buttons still go through the finder, which carries on from the selected match.
    private var typed: String?
    private var isSearching = false

    @objc private func searchTextChanged(_ note: Notification) {
        guard let field = note.object as? NSTextField, let bar = findBarView, field.isDescendant(of: bar), let preview,
              (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        typed = field.stringValue
        guard !isSearching else { return } // one at a time, always for the newest text
        isSearching = true
        Task {
            defer { isSearching = false }
            while let text = typed {
                typed = nil
                await preview.selectMatch(of: text)
            }
        }
    }

    // MARK: The find bar

    var findBarView: NSView? { didSet { if findBarView !== oldValue { oldValue?.removeFromSuperview() } } }

    var isFindBarVisible = false {
        didSet {
            guard let bar = findBarView, isFindBarVisible != oldValue else { return }
            if isFindBarVisible {
                addSubview(bar)
            } else {
                bar.removeFromSuperview()
                window?.makeFirstResponder(preview) // the finder would leave it with the source
            }
            findBarViewDidChangeHeight()
        }
    }

    func findBarViewDidChangeHeight() {
        let height = isFindBarVisible ? findBarView?.frame.height ?? 0 : 0
        findBarView?.frame = NSRect(x: 0, y: bounds.height - height, width: bounds.width, height: findBarView?.frame.height ?? 0)
        findBarView?.autoresizingMask = [.width, .minYMargin]
        preview?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - height)
    }

    func contentView() -> NSView? { preview }
}
