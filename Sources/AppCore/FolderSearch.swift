import DocumentIO
import Foundation
import PreviewCore

/// Finds text in all files of a folder. Runs off the main thread, one file after another, and stops when its task is
/// cancelled.
enum FolderSearch {
    struct Line: Equatable, Sendable {
        /// Counted from 0.
        var number: Int
        /// The first match in the line.
        var match: NSRange
        /// The part of the line around it, and the match in that.
        var text: String, shown: NSRange
    }
    struct FileResult: Equatable, Sendable { var path: String, lines: [Line] }
    struct Summary: Equatable, Sendable {
        var files = 0, lines = 0
        /// It ended at `mostLines`.
        var isCut = false
        /// Files that were not searched, because of their size or because iCloud has them.
        var skipped = 0
    }

    static let mostLines = 2_000, mostLinesInFile = 100, largestFile = 5_000_000

    /// `edited` holds the text of open documents that differ from the disk, by path. `onFound` gets the results in the
    /// order of the files, a few at a time.
    @concurrent static func run(_ rules: FindRules, in files: [String], of root: String, edited: [String: String] = [:], most: Int = mostLines,
                                onFound: @MainActor @Sendable ([FileResult]) -> Void) async -> Summary {
        var summary = Summary(), waiting: [FileResult] = [], last = ContinuousClock.now
        for path in files {
            if Task.isCancelled { return summary }
            guard let text = edited[path] ?? text(ofFile: root + "/" + path, skipped: &summary.skipped) else { continue }
            var lines = lines(rules, in: text)
            if !lines.isEmpty {
                if summary.lines + lines.count >= most {
                    lines = Array(lines.prefix(most - summary.lines))
                    summary.isCut = true
                }
                summary.files += 1
                summary.lines += lines.count
                waiting.append(FileResult(path: path, lines: lines))
            }
            if !waiting.isEmpty, summary.isCut || ContinuousClock.now - last > .milliseconds(100) {
                let batch = waiting
                waiting = []
                last = .now
                await onFound(batch)
            }
            if summary.isCut { return summary }
        }
        if !waiting.isEmpty, !Task.isCancelled { await onFound(waiting) }
        return summary
    }

    /// Nil for a file that is not text.
    private static func text(ofFile path: String, skipped: inout Int) -> String? {
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        // Reading one that is only in iCloud would download it.
        guard info.st_size <= largestFile, info.st_flags & UInt32(SF_DATALESS) == 0 else { skipped += 1; return nil }
        return (try? Data(contentsOf: URL(filePath: path))).flatMap { try? TextFile(decoding: $0).text }
    }

    static func lines(_ rules: FindRules, in text: String) -> [Line] {
        let string = text as NSString
        let matches = SourceMatches.find(rules, in: string, range: NSRange(location: 0, length: string.length), most: 1_000)
        guard !matches.isEmpty else { return [] }
        var lines: [Line] = [], number = 0, start = 0
        for match in matches where lines.isEmpty || match.location >= start {
            // `start` is where the line after the last match begins, or the text.
            var end = string.nextLine(from: start)
            while end <= match.location, end < string.length { (number, start, end) = (number + 1, end, string.nextLine(from: end)) }
            let content = end > start && string.character(at: end - 1) == 10 ? end - 1 : end
            // About thirty characters fit in the sidebar at its usual width, and the match has to be among them. So
            // the line is shown from its start if the match is near that, and else from a word or two before the match.
            var first = start
            if match.location - start > 18 {
                first = match.location - 14
                let space = string.range(of: " ", options: .literal, range: NSRange(location: first, length: match.location - first))
                if space.length > 0 { first = space.upperBound }
            }
            let length = min(content, first + 200) - first
            var part = NSRange(location: first, length: max(length, 0))
            if part.length > 0 { part = string.rangeOfComposedCharacterSequences(for: part) }
            var shown = string.substring(with: part), offset = match.location - part.location
            if part.location > start { (shown, offset) = ("…" + shown, offset + 1) } else {
                let indent = shown.prefix { $0 == " " || $0 == "\t" }.utf16.count
                (shown, offset) = (String(shown.dropFirst(min(indent, offset))), offset - min(indent, offset))
            }
            let visible = max(min(match.length, shown.utf16.count - offset), 0)
            lines.append(Line(number: number, match: NSRange(location: match.location - start, length: match.length), text: shown, shown: NSRange(location: offset, length: visible)))
            guard lines.count < mostLinesInFile, end < string.length else { break }
            (number, start) = (number + 1, end)
        }
        return lines
    }
}

private extension NSString {
    /// Where the next line starts, or the end. Only LF ends a line, as in the editor.
    func nextLine(from location: Int) -> Int {
        let found = range(of: "\n", options: .literal, range: NSRange(location: location, length: length - location))
        return found.length > 0 ? found.upperBound : length
    }
}
