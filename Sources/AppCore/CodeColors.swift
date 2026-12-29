/// Colours the code blocks in the preview.
///
/// Only lines on or near the screen are coloured, a few at a time after the page has shown them plain. An edited
/// block is the exception: the lines in view get their colours before it is drawn, or they would flash.
///
/// The colours are spans, not CSS custom highlights. Those leave the page alone, but WebKit compares every line of
/// text that it draws with every highlighted range on the page. With 80 lines of code in view that took three times
/// as long as spans do, and it slows the text around the code too. A span only changes the colour, so heights stay as
/// they are.
enum CodeColors {
    /// Beyond the first, WebKit takes too long to lay out a block again after every change to it.
    static let maxLength = 200_000, maxLineLength = 2_000

    /// Runs in the preview's own world, once a document names a language that `CodeTokenizer` knows.
    static let script = WebFile.text(PackageResources.code_colors_js, [
        "CODE_TOKENIZER": CodeTokenizer.script, "MAX_LENGTH": "\(maxLength)", "MAX_LINE_LENGTH": "\(maxLineLength)",
    ])
}
