import MarkdownCore
import WebKit

/// A double-click in the preview, which puts the caret at the same place in the source.
struct DoubleClick {
    var block: Int, blockCount: Int
    /// How far down the block.
    var fraction: Double
    /// The block's text, and the clicked word in it. Nil for a click beside the text.
    var text: String, word: Range<Int>?

    static let messageName = "doubleClicked"

    init?(_ message: Any) {
        guard let m = message as? [Any], m.count == 6, let block = m[0] as? Int, let count = m[1] as? Int, let fraction = m[2] as? Double,
              let text = m[3] as? String, let start = m[4] as? Int, let end = m[5] as? Int else { return nil }
        (self.block, blockCount, self.fraction, self.text) = (block, count, fraction, text)
        word = start >= 0 && start <= end && end <= text.utf16.count ? start..<end : nil
    }

    /// Part of `PreviewPage.script`. WebKit has selected the word by the time this runs.
    static let script = """
    {
      const closest = Element.prototype.closest;
      let pressed = [0, 0];
      addEventListener('mousedown', e => { pressed = [e.clientX, e.clientY]; }, { capture: true, passive: true });
      root.addEventListener('dblclick', e => {
        if (!e.isTrusted || e.shiftKey || e.altKey || e.ctrlKey || e.metaKey) return;
        if (Math.hypot(e.clientX - pressed[0], e.clientY - pressed[1]) > 4) return; // selecting word by word
        if (closest.call(e.target, 'a[href], area, input, button, select, textarea, summary, audio, video')) return;
        const i = blocks.findIndex(b => b.contains(e.target)), block = blocks[i];
        if (!block) return;
        const offset = (node, at) => {
          const before = new Range();
          before.setStart(block, 0);
          before.setEnd(node, at);
          return before.toString().length;
        };
        const r = rect(block), drawing = closest.call(e.target, '.drawn'), selection = getSelection();
        let text = block.textContent, start = -1, end = -1, fraction = r.height ? (e.clientY - r.top) / r.height : 0;
        if (drawing) { // its text is not that of the source, so only what comes before it can tell
          start = end = offset(drawing, 0);
          text = text.slice(0, start);
          fraction = 0;
        } else if (selection.rangeCount) {
          const word = selection.getRangeAt(0);
          if (block.contains(word.startContainer)) start = end = offset(word.startContainer, word.startOffset);
          if (start >= 0 && block.contains(word.endContainer)) end = offset(word.endContainer, word.endOffset);
        }
        webkit.messageHandlers.\(messageName).postMessage([i, blocks.length, fraction, text, start, end]);
      });
    }
    """
}
