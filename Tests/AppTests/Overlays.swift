import AppKit
import SourceEditing
@testable import AppCore

/// Short names for what floats over the source. The app itself keeps all of this in the overlays.
extension SourceTextView {
    var formatBar: FormatBar? { formatBarOverlay.bar }
    var isBarVisible: Bool { formatBarOverlay.isVisible }
    var isBarDue: Bool {
        get { formatBarOverlay.isDue }
        set { formatBarOverlay.isDue = newValue }
    }
    func selectionMade() { formatBarOverlay.selectionMade() }

    var insertMenu: InsertMenu? { insertMenuOverlay.menu }
    var isInsertMenuVisible: Bool { insertMenuOverlay.isVisible }
    var slash: InsertMenuOverlay.Slash? { insertMenuOverlay.slash }
    var typedLink: InsertMenuOverlay.TypedLink? { insertMenuOverlay.typedLink }
    func insertMenuHandles(_ command: Selector) -> Bool { insertMenuOverlay.handles(command) }

    var tableBar: TableBar? { tableBarOverlay.bar }
    var isTableBarVisible: Bool { tableBarOverlay.isVisible }
    var isTableBarDue: Bool { tableBarOverlay.isDue }
    func applyFromTableBar(_ command: TableCommand, keepsPlace: Bool) { tableBarOverlay.apply(command, keepsPlace: keepsPlace) }
    func releaseTableBar() { tableBarOverlay.release() }

    var tableButtons: [TableButton] { tableButtonsOverlay.buttons }
    func updateTableButtons(at point: NSPoint) { tableButtonsOverlay.update(at: point) }
}
