/// Where every line starts and which state it starts in, kept current as the text changes.
///
/// An edit re-reads only the lines it touches, then continues only until the state matches what was stored.
public struct LineIndex: Sendable {
    /// Copies UTF-16 units `[location, location + count)` of the current text into the buffer.
    public typealias Reader = (_ location: Int, _ count: Int, _ buffer: UnsafeMutablePointer<UInt16>) -> Void

    public struct Change: Equatable, Sendable {
        /// Lines replaced, in the old numbering.
        public var replaced: Range<Int>
        /// How many lines took their place.
        public var insertedCount: Int
        /// Lines whose colours may have changed, in the new numbering. Includes the inserted ones.
        public var dirty: Range<Int>
    }

    static let maxFrontmatterLines = 500

    private(set) var starts: [Int32] = [0]
    private(set) var states: [LineState] = [.normal]
    public private(set) var length = 0
    /// Zero when the text has no closed frontmatter.
    public private(set) var frontmatterLineCount = 0

    public init() {}

    public var count: Int { starts.count }

    public func line(at offset: Int) -> Int {
        var lo = 0, hi = starts.count
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if Int(starts[mid]) <= offset { lo = mid } else { hi = mid }
        }
        return lo
    }

    public func start(of line: Int) -> Int { line < starts.count ? Int(starts[line]) : length }

    /// The line's end, excluding its newline.
    public func contentEnd(of line: Int) -> Int { line + 1 < starts.count ? Int(starts[line + 1]) - 1 : length }

    /// Whether the line holds Markdown, rather than frontmatter or a code block with its fences.
    public func isProse(_ line: Int) -> Bool {
        states[line] == .normal && (line + 1 == count || !states[line + 1].isFence)
    }

    /// Whether an open code fence above covers this line. True for the closing fence, not for the opening one.
    public func isFenced(_ line: Int) -> Bool { states[line].isFence }

    // MARK: Building

    public mutating func rebuild(length: Int, read: Reader) {
        withText(0, length, read) { rebuild(UnsafeBufferPointer($0)) }
    }

    private mutating func rebuild(_ text: UnsafeBufferPointer<UInt16>) {
        length = text.count
        starts = [0]
        starts.reserveCapacity(length / 30)
        var i = 0
        while i < length {
            while i + 16 <= length {
                let v = UnsafeRawPointer(text.baseAddress! + i).loadUnaligned(as: SIMD16<UInt16>.self)
                if any(v .== 10) { break }
                i += 16
            }
            while i < length, text[i] != 10 { i += 1 }
            if i < length { i += 1; starts.append(Int32(i)) }
        }
        frontmatterLineCount = findFrontmatter { a, n, out in
            if n > 0 { out.update(from: text.baseAddress! + a, count: n) }
        }
        states = Array(repeating: .frontmatter, count: count)
        var state = LineState.normal
        for l in frontmatterLineCount..<max(count, frontmatterLineCount) {
            states[l] = state
            if let base = text.baseAddress { state = LineScanner.state(after: base, start(of: l), contentEnd(of: l), entering: state) }
        }
    }

    // MARK: Editing

    /// Applies an edit in `NSTextStorage` terms: the new range `[location, location + newLength)` replaced
    /// text that was `delta` units shorter. `read` must return the text after the edit.
    public mutating func edit(location: Int, newLength: Int, delta: Int, read: Reader) -> Change {
        let first = line(at: location)
        let oldLast = line(at: location + newLength - delta)
        let from = start(of: first)
        let to = start(of: oldLast + 1) + delta
        let endsAtDocumentEnd = oldLast + 1 == count
        length += delta

        var newStarts: [Int32] = []
        withText(from, to - from, read) { text in
            // The final newline starts the line after the edit, which is already in the index.
            for i in text.indices where text[i] == 10 && (endsAtDocumentEnd || i + 1 < text.count) {
                newStarts.append(Int32(from + i + 1))
            }
        }
        starts.replaceSubrange(first + 1..<oldLast + 1, with: newStarts)
        states.replaceSubrange(first + 1..<oldLast + 1, with: repeatElement(.normal, count: newStarts.count))
        let last = first + newStarts.count
        if delta != 0 {
            let shift = Int32(delta)
            starts.withUnsafeMutableBufferPointer { s in
                for i in (last + 1)..<max(s.count, last + 1) { s[i] &+= shift }
            }
        }
        var change = Change(replaced: first..<oldLast + 1, insertedCount: last - first + 1, dirty: first..<last + 1)

        if first < Self.maxFrontmatterLines {
            let found = findFrontmatter(read)
            if found != frontmatterLineCount {
                // Opening or closing frontmatter reinterprets everything below it.
                rebuild(length: length, read: read)
                change.dirty = 0..<count
                return change
            }
        }
        if first < frontmatterLineCount {
            for l in first..<min(last + 1, frontmatterLineCount) { states[l] = .frontmatter }
            if last < frontmatterLineCount { return change }
        }
        change.dirty = first..<relex(from: max(first, frontmatterLineCount), through: last, read) + 1
        return change
    }

    /// Recomputes states after `first`, at least through `last` and then until they stop changing.
    /// Returns the last line whose own state changed, or `last`.
    private mutating func relex(from first: Int, through last: Int, _ read: Reader) -> Int {
        var line = first
        var changed = last
        var state = first == frontmatterLineCount ? .normal : states[first]
        states[first] = state
        var chunk = 64
        while line < count {
            let upper = min(line + chunk, count)
            chunk = min(chunk * 4, 4096)
            let from = start(of: line), to = start(of: upper)
            var settled = false
            withText(from, to - from, read) { text in
                guard let base = text.baseAddress else { return }
                while line < upper {
                    state = LineScanner.state(after: base, start(of: line) - from, contentEnd(of: line) - from, entering: state)
                    line += 1
                    guard line < count else { break }
                    if line > last, states[line] == state { settled = true; break }
                    states[line] = state
                    if line > last { changed = line }
                }
            }
            if settled || to == from { break }
        }
        return changed
    }

    private func findFrontmatter(_ read: Reader) -> Int {
        guard count > 1, contentEnd(of: 0) >= 3 else { return 0 }
        func isFence(_ l: Int) -> Bool {
            let a = start(of: l), n = contentEnd(of: l) - a
            guard n >= 3 else { return false }
            return withText(a, 3, read) { $0.allSatisfy { $0 == 45 } } && isBlank(a + 3, n - 3)
        }
        func isBlank(_ a: Int, _ n: Int) -> Bool {
            // Nothing but a fence or a blank line is short, so do not read long lines in full.
            if n > 256 { return false }
            return withText(a, n, read) { $0.allSatisfy { $0 == 32 || $0 == 9 } }
        }
        guard isFence(0), !isBlank(start(of: 1), contentEnd(of: 1) - start(of: 1)) else { return 0 }
        for l in 1..<min(count, Self.maxFrontmatterLines) where isFence(l) { return l + 1 }
        return 0
    }

    // MARK: Tokens

    /// Replaces `out` with the tokens of the given lines, in document coordinates.
    public func tokens(in lines: Range<Int>, read: Reader, into out: inout [Token]) {
        out.removeAll(keepingCapacity: true)
        guard !lines.isEmpty else { return }
        let from = start(of: lines.lowerBound)
        withText(from, start(of: lines.upperBound) - from, read) { text in
            guard let base = text.baseAddress else { return }
            for l in lines {
                LineScanner.tokenize(base, start(of: l) - from, contentEnd(of: l) - from, entering: states[l], base: from, into: &out)
            }
        }
    }

    private func withText<R>(_ location: Int, _ count: Int, _ read: Reader, _ body: (UnsafeMutableBufferPointer<UInt16>) -> R) -> R {
        withUnsafeTemporaryAllocation(of: UInt16.self, capacity: max(count, 1)) { buffer in
            if count > 0 { read(location, count, buffer.baseAddress!) }
            return body(UnsafeMutableBufferPointer(rebasing: buffer[..<max(count, 0)]))
        }
    }
}
