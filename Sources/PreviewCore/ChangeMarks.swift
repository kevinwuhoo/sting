import MarkdownCore

/// Marks blocks that another program changed, for a moment. The app says which and for how long.
///
/// A mark is a class on the block's own element, never in its content, so nothing that is made from the content can hold
/// one. The script and its styles are sent when there is first something to mark, so launch does not pay for them.
package enum ChangeMarks {
    /// In seconds. The marks in the source take as long.
    package static let fading = 1.0

    static let script = WebFile.text(PackageResources.change_marks_js, [
        "STYLE": WebFile.text(PackageResources.change_marks_css, ["FADING": "\(fading)"]), "FADING": "\(fading)",
    ])
}

extension PreviewView {
    /// Replaces all marks. An empty range is a place where something was removed. Does nothing if the page holds other blocks.
    package func markChanges(_ blocks: [Range<Int>], blockCount: Int) {
        send(ChangeMarks.script + "\npreview.changes.mark(count, ranges);", ["count": blockCount, "ranges": blocks.map { [$0.lowerBound, $0.upperBound] }])
    }

    package func fadeChangeMarks() { send("preview.changes?.fade()") }
    package func removeChangeMarks() { send("preview.changes?.remove()") }

    /// The first of these stretches of the page that is at least partly in view, or -1. Nil if the page holds other blocks.
    package func firstInView(_ places: [(from: BlockPosition, to: BlockPosition)], blockCount: Int) async -> Int? {
        let numbers = places.map { [Double($0.from.block), $0.from.fraction, Double($0.to.block), $0.to.fraction] }
        return try? await call("return preview.changes?.firstInView(count, places) ?? null", ["count": blockCount, "places": numbers]) as? Int
    }
}
