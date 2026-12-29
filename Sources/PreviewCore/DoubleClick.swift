import MarkdownCore
import WebKit

/// A double-click in the preview, which puts the caret at the same place in the source.
package struct DoubleClick {
    package var block: Int, blockCount: Int
    /// How far down the block.
    package var fraction: Double
    /// The block's text, and the clicked word in it. Nil for a click beside the text.
    package var text: String, word: Range<Int>?

    static let messageName = "doubleClicked"

    init?(_ message: Any) {
        guard let m = message as? [Any], m.count == 6, let block = m[0] as? Int, let count = m[1] as? Int, let fraction = m[2] as? Double,
              let text = m[3] as? String, let start = m[4] as? Int, let end = m[5] as? Int else { return nil }
        (self.block, blockCount, self.fraction, self.text) = (block, count, fraction, text)
        word = start >= 0 && start <= end && end <= text.utf16.count ? start..<end : nil
    }

    /// Part of `PreviewPage.script`. WebKit has selected the word by the time this runs.
    static let script = WebFile.text(PackageResources.double_click_js, ["MESSAGE": messageName])
}
