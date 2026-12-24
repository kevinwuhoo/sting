/// Which lines at the top of a document are YAML frontmatter rather than Markdown. The preview, the colours in
/// the source and the typing help all ask here, so they cannot disagree.
///
/// "---" also draws a line across the page, so two of them are not enough: right below the first there must be a
/// key, such as `title:`. Comments may come before the key but do not count, because `# x` is a heading too.
/// Nothing after the key is judged, or the document would jump back and forth while someone adds a line.
public enum FrontmatterRule {
    /// The closing line must be among these. Edits further down cannot make or break frontmatter.
    public static let maxLines = 500
    private static let maxKeyLength = 64

    /// Copies the start of a line, without its newline, and returns how much there was to copy.
    public typealias Reader = (_ line: Int, _ buffer: UnsafeMutableBufferPointer<UInt16>) -> Int

    /// The number of frontmatter lines, including the "---" around them, in a text of `count` lines.
    public static func lineCount(of count: Int, read: Reader) -> Int {
        withUnsafeTemporaryAllocation(of: UInt16.self, capacity: 256) { buffer in
            func start(_ line: Int, _ length: Int) -> UnsafeBufferPointer<UInt16> {
                let n = read(line, UnsafeMutableBufferPointer(rebasing: buffer[..<length]))
                return UnsafeBufferPointer(rebasing: buffer[..<n])
            }
            /// Three times the character, then only blanks. Most lines are ruled out by their first three characters.
            func isFence(_ line: Int, _ c: UInt16) -> Bool {
                let head = start(line, 3)
                guard head.count == 3, head.allSatisfy({ $0 == c }) else { return false }
                let all = start(line, buffer.count)
                return all.count < buffer.count && all[3...].allSatisfy(isBlank)
            }
            let end = min(count, maxLines)
            guard end > 2, isFence(0, 45) else { return 0 }
            var line = 1
            while line < end, start(line, 1).first == 35 { line += 1 }
            guard line < end, keyLength(start(line, buffer.count)) != nil else { return 0 }
            // YAML can also end with "...", which Jekyll and Pandoc accept.
            while line < end {
                if isFence(line, 45) || isFence(line, 46) { return line + 1 }
                line += 1
            }
            return 0
        }
    }

    /// The length of the key if the line is `key:` or `key: value`.
    public static func keyLength(_ line: UnsafeBufferPointer<UInt16>) -> Int? {
        for (i, c) in line.enumerated().prefix(maxKeyLength + 1) {
            let isLetter = (c | 32 >= 97 && c | 32 <= 122) || c == 95 || c > 127
            if i == 0, !isLetter, c != 34, c != 39 { return nil }
            if c == 58, i + 1 == line.count || isBlank(line[i + 1]) { return i }
            if c == 42 || c == 60 || c == 91 || c == 96 { return nil } // * < [ ` belong to Markdown
        }
        return nil
    }

    /// The parser reads a stray CR as a blank.
    private static func isBlank(_ c: UInt16) -> Bool { c == 32 || c == 9 || c == 13 }
}
