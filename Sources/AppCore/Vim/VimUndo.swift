import AppKit

/// One replacement: `length` units at `location` took the place of `old`.
struct VimEdit { var location: Int, old: String, length: Int }

/// Several of the undo manager's groups can be one change in Vim: `ciw`, the new word, and Escape.
///
/// AppKit's groups stay as they are, one for each event, because one that stayed open while the user types would keep the
/// document from being marked as edited. Instead every group gets a mark that says whether it goes on with the change of the
/// group below it, and undo goes on as long as the marks say so.
struct UndoSteps {
    /// How many groups have been undone.
    var count = 0
    var goesOn = false
}

extension EditorView {
    /// Undoes or redoes one change of Vim's.
    func stepBack(isRedo: Bool) {
        guard let undo = documentUndoManager else { return }
        textView.breakUndoCoalescing()
        undoSteps = UndoSteps()
        defer { undoSteps = nil }
        repeat {
            undoSteps?.goesOn = false
            guard isRedo ? undo.canRedo : undo.canUndo else { return }
            if isRedo { undo.redo() } else { undo.undo() }
        } while undoSteps?.goesOn == true
    }

    /// Marks the open group. `continues` is whether it goes on with the change of the group before it, `followers` how
    /// many groups were undone together with this one and come after it.
    func markUndoGroup(continues: Bool, followers: Int = 0) {
        documentUndoManager?.registerUndo(withTarget: self) { editor in
            let isUndoing = editor.documentUndoManager?.isUndoing == true, before = editor.undoSteps?.count ?? 0
            editor.undoSteps?.goesOn = isUndoing ? continues : followers > 0
            editor.undoSteps?.count += 1
            if editor.undoSteps == nil, isUndoing { editor.textView.vim?.groupWasUndone() }
            editor.markUndoGroup(continues: continues, followers: isUndoing ? before : 0)
        }
    }

    /// Takes changes back, the last one first, and can be undone itself.
    func revert(_ edits: [VimEdit]) {
        let back = putBack(edits)
        documentUndoManager?.registerUndo(withTarget: self) { $0.revert(back) }
        textView.didChangeText()
        if let first = edits.map(\.location).min() { textView.setSelectedRange(NSRange(location: min(first, utf16Count), length: 0)) }
    }

    /// Returns what would make the changes again.
    @discardableResult func putBack(_ edits: [VimEdit]) -> [VimEdit] {
        beginBatch()
        defer { endBatch() }
        return edits.reversed().map { edit in
            let range = NSRange(location: edit.location, length: edit.length), now = text(in: range)
            replaceInBatch(range, with: edit.old)
            return VimEdit(location: edit.location, old: now, length: edit.old.utf16.count)
        }
    }
}
