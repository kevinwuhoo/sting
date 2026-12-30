import AppKit
import PreviewCore

/// Holds the preview, and above it the find bar once Find is used, and a notice when images are blocked. WebKit does the search.
///
/// Commands sent to the preview reach this view through
/// the responder chain, because `WKWebView` does not handle them itself.
final class PreviewPane: NSView, NSMenuItemValidation, FindHost {
    private(set) var preview: PreviewView?
    var findBar: FindBar?

    /// Takes the place of the one before, if there is one.
    func attach(_ preview: PreviewView) {
        self.preview?.removeFromSuperview()
        linkTip?.hide()
        self.preview = preview
        preview.applyTextSize()
        preview.autoresizingMask = [.width, .height]
        addSubview(preview, positioned: .below, relativeTo: nil)
        findBarHeightChanged()
        preview.onPointAtLink = { [weak self] in self?.show(link: $0) }
        preview.onSelect = { [weak self] in self?.findBar?.refresh() }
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

    // MARK: Find

    private(set) var isFindBarVisible = false
    let canReplace = false, isLocked = false, drawsLineBelowFindBar = false
    var canFind: Bool { preview.map { $0.alphaValue > 0 } == true }
    var hasSelection: Bool { preview?.hasSelection == true }

    @objc func performFindPanelAction(_ sender: Any?) {
        if (sender as? NSMenuItem)?.tag != NSTextFinder.Action.setSearchString.rawValue { preview?.closeZoom() }
        performFind(sender)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool { item.action != #selector(performFindPanelAction) || canPerformFind(item) }

    func showFindBar() {
        guard let findBar, !isFindBarVisible else { return }
        isFindBarVisible = true
        addSubview(findBar)
        findBarHeightChanged()
    }

    func hideFindBar() {
        guard isFindBarVisible else { return }
        stopFinding()
        window?.makeFirstResponder(preview)
        findBar?.removeFromSuperview()
        isFindBarVisible = false
        findBarHeightChanged()
    }

    func stopFinding() { findBar?.stop() }

    func findBarHeightChanged() {
        let height = isFindBarVisible ? findBar?.fullHeight ?? 0 : 0
        if isFindBarVisible { findBar?.frame = NSRect(x: 0, y: bounds.height - height, width: bounds.width, height: height) }
        findBar?.autoresizingMask = [.width, .minYMargin]
        let top = bounds.height - height - (imageNotice == nil ? 0 : ImageNotice.height)
        imageNotice?.frame = NSRect(x: 0, y: top, width: bounds.width, height: ImageNotice.height)
        preview?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: top)
    }

    func searchChanged() {}
    func refuseEdit() {}
    func willFind() {
        preview?.closeZoom()
        preview?.onUserInput()
    }
    var documentUndoManager: UndoManager? { nil }
    func selectFirst(_ rules: FindRules?) async { await preview?.selectFirstMatch(rules) }
    func selectNext(_ rules: FindRules, backwards: Bool) async { await preview?.selectNextMatch(rules, backwards: backwards) }
    func count(_ rules: FindRules) async -> FindCount? { await preview?.countMatches(rules) }
    func shareSelection() { Task { if let text = await preview?.selectedText() { FindRules.share(selection: text) } } }
    func replaceSelected(_ rules: FindRules, with text: String) async -> Bool { false }
    func replaceAll(_ rules: FindRules, with text: String) async -> Int? { nil }

    // MARK: Blocked images

    private(set) var imageNotice: ImageNotice?
    private var mayOfferImages = true

    /// Only the first time, so that closing the notice is the end of it.
    func offerImages(onLoad: @escaping () -> Void) {
        guard mayOfferImages, let window else { return }
        mayOfferImages = false
        let notice = ImageNotice(onLoad: onLoad) { [weak self] in self?.stopOfferingImages() }
        notice.autoresizingMask = [.width, .minYMargin]
        imageNotice = notice
        addSubview(notice)
        findBarHeightChanged()
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: ImageNotice.message])
    }

    /// The preview goes on with another document, whose images have not been decided about.
    func documentWasReplaced() {
        stopOfferingImages()
        mayOfferImages = true
        linkTip?.hide()
        findBar?.stop()
    }

    func stopOfferingImages() {
        mayOfferImages = false
        guard let notice = imageNotice else { return }
        let hadFocus = (window?.firstResponder as? NSView)?.isDescendant(of: notice) == true
        imageNotice = nil
        notice.removeFromSuperview()
        if hadFocus { window?.makeFirstResponder(preview) }
        findBarHeightChanged()
    }
}
