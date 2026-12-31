import Foundation

/// The files that the user locked in Sting, so that they are locked when they are opened again. The files themselves
/// are left alone, because other programs should go on writing them.
@MainActor enum LockedFiles {
    private static let key = "lockedFiles"
    /// Far more than anyone locks by hand. The oldest go first.
    static let limit = 1000

    /// By path, with a number that is higher for those locked later. Nil until something is locked.
    private static var stored: [String: Int]? { SourceTextView.defaults.dictionary(forKey: key) as? [String: Int] }

    static func contains(_ file: URL) -> Bool { stored?[ResumePosition.path(file)] != nil }

    static func set(_ isLocked: Bool, for file: URL) {
        var all = stored ?? [:]
        let path = ResumePosition.path(file)
        guard isLocked != (all[path] != nil) else { return }
        if isLocked {
            while all.count >= limit, let oldest = all.min(by: { $0.value < $1.value }) { all[oldest.key] = nil }
            all[path] = (all.values.max() ?? 0) + 1
        } else {
            all[path] = nil
        }
        if all.isEmpty { SourceTextView.defaults.removeObject(forKey: key) } else { SourceTextView.defaults.set(all, forKey: key) }
    }
}

/// Undo and redo do nothing while the document is locked, whichever view or menu asks. The steps stay for later: the
/// text view would refuse the change, and the step would be lost.
final class LockableUndoManager: UndoManager {
    var isLocked = false

    override var canUndo: Bool { !isLocked && super.canUndo }
    override var canRedo: Bool { !isLocked && super.canRedo }
    override func undo() { if !isLocked { super.undo() } }
    override func redo() { if !isLocked { super.redo() } }
    override func undoNestedGroup() { if !isLocked { super.undoNestedGroup() } }
}
