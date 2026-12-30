import Foundation

/// How much there is to read.
public struct TextCount: Sendable, Equatable {
    public var words = 0
    /// As people see them: an emoji or an accented letter is one. Spaces count, line breaks do not.
    public var characters = 0

    public init(words: Int = 0, characters: Int = 0) { (self.words, self.characters) = (words, characters) }

    /// Silent reading takes about this long for adults: 238 words a minute in Brysbaert's review of 190 studies (2019).
    public static let wordsPerMinute = 240
    /// Rounded. 0 for less than one.
    public var minutes: Int { words < Self.wordsPerMinute ? 0 : (words + Self.wordsPerMinute / 2) / Self.wordsPerMinute }
}

/// Adds up text that arrives in pieces, because a word can go on after a formatting mark. Words end where blocks do.
struct TextCounter {
    private var count = TextCount()
    /// Text without spaces between its words, in lines. Kept for the end, because setting up the dictionary for every
    /// piece takes many times longer than using it.
    private var unspaced = ""
    private var block: [UInt8] = []
    private var isASCII = true

    mutating func add(_ text: UnsafeBufferPointer<UInt8>) {
        var text = text[...]
        if block.isEmpty { text = text.drop { $0 == 32 } }
        if isASCII, text.contains(where: { $0 > 127 }) { isASCII = false }
        block += text
    }

    mutating func addSpace() { if !block.isEmpty { block.append(32) } }
    mutating func addLineBreak() { if !block.isEmpty { block.append(10) } }

    mutating func endBlock() {
        while let last = block.last, last == 32 || last == 10 { block.removeLast() }
        guard !block.isEmpty else { return }
        if isASCII { countASCII() } else { countUnicode(String(decoding: block, as: UTF8.self)) }
        block.removeAll(keepingCapacity: true)
        isASCII = true
    }

    mutating func finish() -> TextCount {
        endBlock()
        guard !unspaced.isEmpty else { return count }
        let text = unspaced as CFString
        let words = CFStringTokenizerCreate(nil, text, CFRange(location: 0, length: CFStringGetLength(text)), kCFStringTokenizerUnitWord, nil)
        while !CFStringTokenizerAdvanceToNextToken(words).isEmpty { count.words += 1 }
        unspaced = ""
        return count
    }

    /// Most text, and many times faster.
    private mutating func countASCII() {
        var isInWord = false
        for c in block {
            if c != 10 { count.characters += 1 }
            if c <= 32 { isInWord = false } else if !isInWord, Self.isWord(c) { isInWord = true; count.words += 1 }
        }
    }

    /// Anything between spaces that has a letter or digit is a word, as in most word processors: "well-known" is one, a
    /// dash or an emoji none. Only text that is written without spaces needs a dictionary, which Foundation has.
    private mutating func countUnicode(_ text: String) {
        let scalars = text.unicodeScalars
        var start = scalars.startIndex, hasWord = false, needsDictionary = false
        func endWord(at end: String.Index) {
            if needsDictionary { unspaced += text[start..<end] + "\n" } else if hasWord { count.words += 1 }
        }
        for i in scalars.indices {
            let c = scalars[i]
            if c.isASCII, c.value > 32 {
                if Self.isWord(UInt8(c.value)) { hasWord = true }
            } else if c.properties.isWhitespace || c == "\u{2014}" || c == "\u{200B}" { // em dash, zero-width space
                endWord(at: i)
                (start, hasWord, needsDictionary) = (scalars.index(after: i), false, false)
            } else if Self.isWrittenWithoutSpaces(c) {
                needsDictionary = true
            } else if !hasWord, c.properties.isAlphabetic || c.properties.numericType != nil {
                hasWord = true
            }
        }
        endWord(at: scalars.endIndex)
        count.characters += text.count { $0 != "\n" }
    }

    private static func isWord(_ c: UInt8) -> Bool { (48...57).contains(c) || (97...122).contains(c | 32) }

    private static func isWrittenWithoutSpaces(_ c: Unicode.Scalar) -> Bool {
        switch c.value {
        case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, // Thai and Lao, Burmese, Khmer
             0x3005...0x3007, 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D, // Japanese
             0x2E80...0x2FDF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF: true // Chinese characters
        default: false
        }
    }

    // MARK: HTML

    /// The text of a block of raw HTML, without its tags, comments, scripts and code.
    mutating func add(html: String) {
        if let root = HTMLNode.parse(html) { add(root) } // else nested too deeply to be text
        endBlock()
    }

    private mutating func add(_ node: HTMLNode) {
        if node.isSkipped || node.name == "pre" { return endBlock() }
        if node.name == "br" { return addLineBreak() }
        if node.name.isEmpty {
            // Any amount of white space shows as one space.
            var text = ""
            for c in node.text.unicodeScalars {
                let isSpace = c.value == 32 || (9...13).contains(c.value)
                if !isSpace { text.unicodeScalars.append(c) } else if text.unicodeScalars.last != " " { text += " " }
            }
            if let last = block.last, last <= 32, text.hasPrefix(" ") { text.removeFirst() }
            return text.withUTF8 { add($0) }
        }
        let isBlock = HTMLNode.blocks.contains(node.name) || Self.cells.contains(node.name)
        if isBlock { endBlock() }
        for child in node.children { add(child) }
        if isBlock { endBlock() }
    }
    private static let cells: Set<String> = ["caption", "td", "th", "tr"]
}
