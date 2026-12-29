import AppKit

/// The document as the engine sees it. Whatever it asks for is brought into range first: a mistake in a script must not end
/// the app.
extension VimPane {
    private var storage: NSTextStorage { textView.textStorage! }
    private var string: NSString { storage.mutableString }

    var length: Int { storage.length }
    var lineCount: Int { editor!.index.count }
    func clamp(_ offset: Int) -> Int { min(max(offset, 0), length) }
    func lineStart(_ line: Int) -> Int { editor!.index.start(of: min(max(line, 0), lineCount - 1)) }
    func lineEnd(_ line: Int) -> Int { editor!.index.contentEnd(of: min(max(line, 0), lineCount - 1)) }
    func line(at offset: Int) -> Int { editor!.index.line(at: clamp(offset)) }
    func text(from: Int, to: Int) -> String {
        let from = clamp(from), to = clamp(to)
        return string.substring(with: NSRange(location: min(from, to), length: abs(to - from)))
    }

    // MARK: Changing

    /// False if the text may not be changed, and then it has not.
    func replace(from: Int, to: Int, with text: String) -> Bool {
        guard let editor, textView.isEditable else {
            wasRefused = true
            return false
        }
        let from = clamp(from), range = NSRange(location: from, length: max(0, clamp(to) - from)), old = string.substring(with: range)
        if !isInBatch {
            isInBatch = true
            editor.beginBatch()
        }
        editor.replaceInBatch(range, with: text)
        edits.append(VimEdit(location: from, old: old, length: text.utf16.count))
        return true
    }

    /// Ends the batch, so that the layout can be looked at.
    func settle() {
        if isInBatch { editor?.endBatch() }
        isInBatch = false
    }

    /// Makes what the command has changed one step to undo, and tells the app.
    func commit() {
        settle()
        guard !edits.isEmpty else { return }
        let edits = edits
        self.edits = []
        textView.breakUndoCoalescing()
        textWillChange()
        editor?.documentUndoManager?.registerUndo(withTarget: editor!) { $0.revert(edits) }
        markGroup()
        textView.didChangeText()
        textView.breakUndoCoalescing()
    }

    /// After a command that was stopped or failed.
    func takeBack() {
        settle()
        guard !edits.isEmpty else { return }
        editor?.putBack(edits)
        edits = []
        textView.didChangeText()
    }

    /// Returns the changes as "from,length before,length after", in the order they were made.
    func undo(isRedo: Bool) -> String {
        guard textView.isEditable else {
            wasRefused = true
            return ""
        }
        commit() // a macro can undo what it has just done
        forgetChange()
        undone = []
        defer { undone = nil }
        editor?.stepBack(isRedo: isRedo)
        return undone!.joined(separator: " ")
    }

    // MARK: Searching

    /// Where a word is, or minus one. Forwards the first that starts at `from` or later, backwards the last that ends there
    /// or earlier. Only ASCII letters differ in case, as in the engine's regular expressions.
    func find(_ word: String, from: Int, backwards: Bool, ignoresCase: Bool) -> Int {
        func fold(_ c: UInt16) -> UInt16 { ignoresCase && c >= 65 && c <= 90 ? c + 32 : c }
        let word = word.utf16.map(fold), count = length, size = 1 << 16
        guard let first = word.first, word.count <= count else { return -1 }
        let other = ignoresCase && first >= 97 && first <= 122 ? first - 32 : first
        var buffer = [UInt16](repeating: 0, count: size + word.count)
        /// Among those that start in the range.
        func find(in starts: Range<Int>, last: Bool) -> Int? {
            let units = min(count, starts.upperBound + word.count - 1) - starts.lowerBound
            guard units >= word.count else { return nil }
            string.getCharacters(&buffer, range: NSRange(location: starts.lowerBound, length: units))
            return buffer.withUnsafeBufferPointer { text in
                word.withUnsafeBufferPointer { word in
                    var found: Int?
                    for i in 0...(units - word.count) where text[i] == first || text[i] == other {
                        var k = 1
                        while k < word.count, fold(text[i + k]) == word[k] { k += 1 }
                        guard k == word.count else { continue }
                        found = starts.lowerBound + i
                        if !last { break }
                    }
                    return found
                }
            }
        }
        if backwards {
            var end = min(clamp(from), count) - word.count + 1
            while end > 0 {
                let start = max(0, end - size)
                if let found = find(in: start..<end, last: true) { return found }
                end = start
            }
        } else {
            var start = clamp(from)
            while start < count {
                let end = min(count, start + size)
                if let found = find(in: start..<end, last: false) { return found }
                start = end
            }
        }
        return -1
    }

    // MARK: The registers + and *

    static var pasteboard = NSPasteboard.general

    static func readClipboard() -> String { (pasteboard.string(forType: .string) ?? "").replacing("\r\n", with: "\n").replacing("\r", with: "\n") }
    static func writeClipboard(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}
