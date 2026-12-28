import AppKit
import SourceEditing

extension SourceTextView {
    @objc func moveLineUp(_ sender: Any?) { moveLines(down: false) }
    @objc func moveLineDown(_ sender: Any?) { moveLines(down: true) }

    func canMoveLines(down: Bool) -> Bool { isEditable && !hasMarkedText() && draft?.movingLines(down: down) != nil }

    private func moveLines(down: Bool) {
        guard edit({ $0.movingLines(down: down) }) else { return }
        let moved = selectedRange()
        scrollRangeToVisible(NSRange(location: down ? max(moved.location, moved.upperBound - 1) : moved.location, length: 0))
    }
}
