import AppKit

/// Where the user was in a file when it was closed. It holds no text: a line is known by its number and a hash of what
/// it said, so that it can be found again if another program has moved it.
struct ResumePosition: Equatable {
    struct Anchor: Equatable {
        /// A line with text on it, because every empty line looks the same.
        var line: Int
        var hash: Int
        /// From the start of that line to the place itself, in thousandths of a line.
        var distance: Int
    }
    /// The line at the sync point of both panes; see `EditorView.syncLine`.
    var view: Anchor
    var caret: Anchor
    var column: Int

    /// Nothing worth keeping: a file opens like this anyway.
    var isStart: Bool { view.line == 0 && view.distance == 0 && caret.line == 0 && caret.distance == 0 && column == 0 }

    // MARK: Storing

    private static let key = "resumePositions"
    static let limit = 100

    /// By path: when it was stored, then the numbers above.
    @MainActor private static var stored: [String: [Int]] { SourceTextView.defaults.dictionary(forKey: key) as? [String: [Int]] ?? [:] }
    private static func path(_ file: URL) -> String { file.resolvingSymlinksInPath().path(percentEncoded: false) }

    @MainActor static func of(_ file: URL) -> ResumePosition? {
        guard Preference.resume.isOn, let n = stored[path(file)], n.count == 8, n.allSatisfy({ $0 >= 0 }) else { return nil }
        return ResumePosition(view: Anchor(line: n[1], hash: n[2], distance: n[3]), caret: Anchor(line: n[4], hash: n[5], distance: n[6]), column: n[7])
    }

    @MainActor func store(for file: URL) {
        guard Preference.resume.isOn else { return }
        var all = Self.stored
        let path = Self.path(file), wasStored = all.removeValue(forKey: path) != nil
        if isStart {
            guard wasStored else { return }
        } else {
            let newest = all.values.compactMap(\.first).max() ?? 0
            while all.count >= Self.limit, let oldest = all.min(by: { $0.value.first ?? 0 < $1.value.first ?? 0 }) { all[oldest.key] = nil }
            all[path] = [max(newest + 1, Int(Date().timeIntervalSince1970)), view.line, view.hash, view.distance, caret.line, caret.hash, caret.distance, column]
        }
        SourceTextView.defaults.set(all, forKey: Self.key)
    }

    @MainActor static func forgetAll() { SourceTextView.defaults.removeObject(forKey: key) }
}

extension EditorView {
    /// AppKit may open a file scrolled past the empty strip above the text. That is still the top.
    var lineInView: Double { heldLine ?? (contentView.bounds.minY <= textView.textContainerInset.height ? 0 : syncLine) }

    func resumePosition(viewing line: Double) -> ResumePosition {
        let caret = textView.selectedRange().location, caretLine = index.line(at: caret)
        return ResumePosition(view: anchor(at: line), caret: anchor(at: Double(caretLine)), column: caret - index.start(of: caretLine))
    }

    /// Does nothing if the text that was in view is gone.
    func resume(at position: ResumePosition) {
        guard let line = self.line(of: position.view) else { return }
        // Without the line it was on, the caret goes to the text in view.
        let found = self.line(of: position.caret), caretLine = min(Int(found ?? line), index.count - 1)
        var caret = min(index.start(of: caretLine) + (found == nil ? 0 : position.column), index.contentEnd(of: caretLine))
        if caret < utf16Count { caret = textView.textStorage!.mutableString.rangeOfComposedCharacterSequence(at: caret).location }
        textView.setSelectedRange(NSRange(location: caret, length: 0))
        if line > 0 { scroll(toSyncLine: line) } // last, because moving the caret lets go of the line
    }

    /// Where a column of a line is. Columns count characters as people see them, from 1, and stop at the line's end.
    func location(ofLine line: Int, column: Int) -> Int {
        let start = index.start(of: line), text = text(in: NSRange(location: start, length: index.contentEnd(of: line) - start))
        return start + text.prefix(max(column, 1) - 1).utf16.count
    }

    private func anchor(at line: Double) -> ResumePosition.Anchor {
        let last = min(max(Int(line), 0), index.count - 1) // the very end is past the last line
        var i = last
        while i > 0, last - i < 100, index.contentEnd(of: i) == index.start(of: i) { i -= 1 }
        return .init(line: i, hash: hash(ofLine: i), distance: Int(((line - Double(i)) * 1000).rounded()))
    }

    private func line(of anchor: ResumePosition.Anchor) -> Double? {
        if anchor.line == 0, anchor.distance == 0 { return 0 } // the top stays the top
        for distance in 0...500 {
            for i in distance == 0 ? [anchor.line] : [anchor.line - distance, anchor.line + distance]
            where i >= 0 && i < index.count && hash(ofLine: i) == anchor.hash {
                return min(Double(i) + Double(anchor.distance) / 1000, Double(index.count))
            }
        }
        return nil
    }

    /// FNV-1a, because Swift's own hashes differ from one launch to the next. Never negative.
    private func hash(ofLine line: Int) -> Int {
        let start = index.start(of: line), length = index.contentEnd(of: line) - start
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        withUnsafeTemporaryAllocation(of: UInt16.self, capacity: max(length, 1)) { buffer in
            textView.textStorage!.mutableString.getCharacters(buffer.baseAddress!, range: NSRange(location: start, length: length))
            for unit in buffer[..<length] { hash = (hash ^ UInt64(unit)) &* 0x100_0000_01b3 }
        }
        return Int(hash >> 1)
    }
}
