/// Finds raw HTML elements that open in one block and close in a later one.
///
/// Markdown inside `<details>` or `<div>` reaches us as separate blocks: the opening tag, the content, the
/// closing tag. Each preview block is its own DOM element, so those must be joined or the content would land
/// outside the element. An element that is never closed is left alone rather than swallowing the document.
struct HTMLPairing {
    private var open: [(name: String, block: Int)] = []
    private var openCount: [String: Int] = [:]
    private var ranges: [ClosedRange<Int>] = []
    /// Elements opened inside the paragraph being scanned. They pair up first and never reach other blocks.
    private var inlineOpen: [String: Int]?

    /// A closing tag had nothing to close.
    private var hasStrayClose = false

    private static let void: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr",
    ]

    mutating func scan(_ html: String, block: Int) {
        inlineOpen = nil
        scanTags(html, block: block)
    }

    private mutating func scanTags(_ html: String, block: Int) {
        var html = html
        html.withUTF8 { scan($0, block: block) }
    }

    var hasOpenElement: Bool { !open.isEmpty }
    /// Nothing here could pair up with an element elsewhere in the document.
    var isSelfContained: Bool { open.isEmpty && !hasStrayClose }

    /// Call before scanning the inline HTML of each block.
    mutating func beginInline() { inlineOpen = [:] }

    mutating func scanInline(_ html: String, block: Int) {
        scanTags(html, block: block)
    }

    private mutating func scan(_ b: UnsafeBufferPointer<UInt8>, block: Int) {
        func isLetter(_ c: UInt8) -> Bool { (c | 32) >= 97 && (c | 32) <= 122 }
        func isNameByte(_ c: UInt8) -> Bool { isLetter(c) || (c >= 48 && c <= 57) || c == 45 }
        var i = 0
        while i < b.count {
            guard b[i] == 60, i + 1 < b.count else { i += 1; continue }
            if b[i + 1] == 33 { // "<!": comment or declaration
                let isComment = i + 3 < b.count && b[i + 2] == 45 && b[i + 3] == 45
                i += 2
                while i < b.count, !(b[i] == 62 && (!isComment || (b[i - 1] == 45 && b[i - 2] == 45))) { i += 1 }
                continue
            }
            let closing = b[i + 1] == 47
            let nameStart = i + (closing ? 2 : 1)
            var j = nameStart
            while j < b.count, isNameByte(b[j]) { j += 1 }
            guard j > nameStart, isLetter(b[nameStart]) else { i += 1; continue }
            let name = String(decoding: b[nameStart..<j], as: UTF8.self).lowercased()
            var quote: UInt8 = 0
            while j < b.count, quote != 0 || b[j] != 62 {
                if quote != 0 { if b[j] == quote { quote = 0 } } else if b[j] == 34 || b[j] == 39 { quote = b[j] }
                j += 1
            }
            guard j < b.count else { return }
            let selfClosing = b[j - 1] == 47
            i = j + 1
            if closing {
                if let n = inlineOpen?[name], n > 0 { inlineOpen?[name] = n - 1 } else { close(name, block: block) }
            } else if !selfClosing, !Self.void.contains(name) {
                if inlineOpen != nil { inlineOpen?[name, default: 0] += 1; continue }
                open.append((name, block))
                openCount[name, default: 0] += 1
            }
        }
    }

    private mutating func close(_ name: String, block: Int) {
        guard openCount[name, default: 0] > 0 else { hasStrayClose = true; return }
        while let top = open.popLast() {
            openCount[top.name]! -= 1
            guard top.name == name else { continue }
            if top.block != block { ranges.append(top.block...block) }
            return
        }
    }

    func merge(_ blocks: [Block], hasTasks: Bool) -> [Block] {
        guard !ranges.isEmpty else { return blocks }
        var out: [Block] = []
        out.reserveCapacity(blocks.count)
        var next = 0
        // Outer elements close last, so sorting by start and extending the end covers nesting.
        let sorted = ranges.sorted { ($0.lowerBound, $1.upperBound) < ($1.lowerBound, $0.upperBound) }
        var k = 0
        while k < sorted.count {
            let lower = sorted[k].lowerBound
            var upper = sorted[k].upperBound
            while k < sorted.count, sorted[k].lowerBound <= upper { upper = max(upper, sorted[k].upperBound); k += 1 }
            out += blocks[next..<lower]
            var merged = blocks[lower...upper]
            if hasTasks { for i in merged.indices { merged[i].html = TaskBox.move(merged[i].html, by: merged[i].startLine - blocks[lower].startLine) } }
            out.append(Block(html: merged.map(\.html).joined(), startLine: blocks[lower].startLine, headings: merged.flatMap(\.headings)))
            next = upper + 1
        }
        return out + blocks[next...]
    }
}
