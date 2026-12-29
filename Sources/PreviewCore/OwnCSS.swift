import Foundation

/// A style sheet of the user's own, made safe to use beside a document. This is the only way for one into a page.
///
/// A style sheet can send a document away: a selector looks for something in it, and the rule loads an address that says
/// what was found. The page's content policy stops that only while remote images are blocked. Once the user allows them
/// for a document, it lets the page's style sheets load images too. So nothing here may name an address, except of
/// images that are written into the style sheet (`data:`).
///
/// This does not search for what is dangerous, which escapes and comments can hide. It reads the text piece by piece, as
/// CSS says, and writes each piece again in a form that can be read in one way only:
/// - Functions and at-rules come from lists. `url()` stays with an image inside, and nothing else on the lists takes an
///   address, not even as a string or through a variable, as `image-set()` would.
/// - Anything else gets the name `blocked`, which CSS does not know, so WebKit skips that declaration or rule.
/// - "</" never comes out, so an exported page can hold the result in a <style> element.
package struct OwnCSS: Equatable, Sendable {
    package let text: String
    /// Whether some of it was left out.
    package let isShortened: Bool

    /// Deeper nesting than this could be too much for WebKit's parser. What follows is left out.
    static let maxDepth = 50

    package init(_ source: String) {
        var writer = Writer(source)
        writer.run()
        text = String(decoding: writer.out, as: UTF8.self)
        isShortened = writer.isShortened
    }

    private static let functions = Set("""
        var env attr counter counters calc min max clamp round mod rem abs sign sin cos tan asin acos atan atan2 pow sqrt hypot log exp \
        rgb rgba hsl hsla hwb lab lch oklab oklch color color-mix light-dark contrast-color \
        linear-gradient radial-gradient conic-gradient repeating-linear-gradient repeating-radial-gradient repeating-conic-gradient \
        matrix matrix3d perspective rotate rotate3d rotatex rotatey rotatez scale scale3d scalex scaley scalez skew skewx skewy \
        translate translate3d translatex translatey translatez cubic-bezier steps linear \
        blur brightness contrast drop-shadow grayscale hue-rotate invert opacity saturate sepia \
        circle ellipse inset polygon path rect xywh shape ray minmax repeat fit-content \
        stylistic styleset character-variant swash ornaments annotation \
        not is where has nth-child nth-last-child nth-of-type nth-last-of-type lang dir highlight and or selector style
        """.split(separator: " ").map(String.init))
    private static let rules = Set("media supports container layer scope starting-style keyframes -webkit-keyframes page property counter-style charset"
        .split(separator: " ").map(String.init))

    /// Works on bytes. In CSS every byte that is not ASCII is part of a name or a string.
    private struct Writer {
        private let source: [UInt8]
        private var i = 0
        private var depth = 0
        private(set) var out: [UInt8] = []
        private(set) var isShortened = false

        init(_ text: String) {
            let bytes = Array(text.utf8)
            source = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? Array(bytes.dropFirst(3)) : bytes // a byte order mark
            out.reserveCapacity(source.count)
        }

        private func at(_ i: Int) -> UInt8? { i < source.count ? source[i] : nil }

        private mutating func block(_ replacement: String) {
            out += Array(replacement.utf8)
            isShortened = true
        }

        mutating func run() {
            while let c = at(i) {
                switch c {
                case _ where Self.isSpace(c):
                    out.append(c == Self.tab || c == Self.space ? Self.space : Self.newline)
                    i += 1
                case UInt8(ascii: "/") where at(i + 1) == UInt8(ascii: "*"):
                    i += 2
                    while i < source.count, !(source[i] == UInt8(ascii: "*") && at(i + 1) == UInt8(ascii: "/")) { i += 1 }
                    i = min(i + 2, source.count)
                    out += Array("/**/".utf8) // still parts what is around it
                case UInt8(ascii: "\""), UInt8(ascii: "'"):
                    if let text = string() { write(string: text) } else { block("blocked()") }
                case UInt8(ascii: "@"):
                    i += 1
                    guard let name = name() else { out.append(c); continue }
                    if OwnCSS.rules.contains(name.key) { out.append(c); out += name.written } else { block("@blocked") }
                case _ where startsName(i):
                    let name = name()!
                    guard at(i) == UInt8(ascii: "(") else { out += name.written; continue }
                    if name.key == "url" {
                        address()
                    } else if OwnCSS.functions.contains(name.key) {
                        out += name.written // the bracket is next
                    } else {
                        block("blocked")
                    }
                case UInt8(ascii: "("), UInt8(ascii: "["), UInt8(ascii: "{"):
                    depth += 1
                    guard depth <= OwnCSS.maxDepth else { return isShortened = true }
                    out.append(c)
                    i += 1
                case UInt8(ascii: ")"), UInt8(ascii: "]"), UInt8(ascii: "}"):
                    depth = max(depth - 1, 0)
                    out.append(c)
                    i += 1
                case UInt8(ascii: "<"): // also "<!--", which CSS ignores
                    out.append(c)
                    i += 1
                    if at(i) != UInt8(ascii: "=") { out.append(Self.space) }
                case UInt8(ascii: "\\"): // before the end of a line, where it is no escape
                    block("blocked()")
                    i += 1
                default:
                    out.append(c < 0x20 || c == 0x7F ? Self.space : c)
                    i += 1
                }
            }
        }

        // MARK: Pieces

        private static let space = UInt8(ascii: " "), tab = UInt8(ascii: "\t"), newline = UInt8(ascii: "\n")
        private static func isNewline(_ c: UInt8) -> Bool { c == 10 || c == 12 || c == 13 }
        private static func isSpace(_ c: UInt8) -> Bool { c == space || c == tab || isNewline(c) }
        private static func isName(_ c: UInt8) -> Bool {
            switch c {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "-"), UInt8(ascii: "_"), 0x80...: true
            default: false
            }
        }

        private func startsEscape(_ i: Int) -> Bool { at(i) == UInt8(ascii: "\\") && at(i + 1).map { !Self.isNewline($0) } == true }
        private func startsName(_ i: Int) -> Bool { startsEscape(i) || at(i).map(Self.isName) == true }

        /// What the escape at `i` stands for.
        private mutating func escape() -> [UInt8] {
            i += 1
            var value: UInt32 = 0, digits = 0
            while digits < 6, let c = at(i), let digit = Character(UnicodeScalar(c)).hexDigitValue, c < 0x80 {
                value = value * 16 + UInt32(digit)
                digits += 1
                i += 1
            }
            if digits == 0 { // the character itself, which may be of several bytes
                let start = i
                i += 1
                while let c = at(i), c & 0xC0 == 0x80 { i += 1 }
                return Array(source[start..<i])
            }
            if at(i) == 13, at(i + 1) == 10 { i += 2 } else if at(i).map(Self.isSpace) == true { i += 1 }
            return Array(String(Character(value == 0 ? "\u{FFFD}" : UnicodeScalar(value) ?? "\u{FFFD}")).utf8)
        }

        /// As a number, which looks the same to every reader.
        private static func written(_ character: [UInt8]) -> [UInt8] {
            Array(String(decoding: character, as: UTF8.self).unicodeScalars.map { "\\" + String($0.value, radix: 16) + " " }.joined().utf8)
        }

        /// Also numbers with their units, which need no telling apart. `key` is what it says, in small letters.
        private mutating func name() -> (key: String, written: [UInt8])? {
            guard startsName(i) else { return nil }
            var plain: [UInt8] = [], written: [UInt8] = []
            while let c = at(i) {
                if startsEscape(i) {
                    let character = escape()
                    plain += character
                    written += Self.written(character)
                } else if Self.isName(c) {
                    plain.append(c)
                    written.append(c)
                    i += 1
                } else { break }
            }
            return (String(decoding: plain, as: UTF8.self).lowercased(), written)
        }

        /// Nil if the line ends before the string does.
        private mutating func string() -> [UInt8]? {
            let quote = source[i]
            var text: [UInt8] = []
            i += 1
            while let c = at(i) {
                if c == quote { i += 1; return text }
                if Self.isNewline(c) { return nil }
                if startsEscape(i) {
                    text += escape()
                } else if c == UInt8(ascii: "\\") { // goes on in the next line, or the text ends here
                    i += at(i + 1) == 13 && at(i + 2) == 10 ? 3 : 2
                } else {
                    text.append(c)
                    i += 1
                }
            }
            i = min(i, source.count)
            return text
        }

        private mutating func write(string: [UInt8]) {
            out.append(UInt8(ascii: "\""))
            for c in string {
                if c < 0x20 || c == 0x7F || c == UInt8(ascii: "\"") || c == UInt8(ascii: "\\") || c == UInt8(ascii: "<") { out += Self.written([c]) } else { out.append(c) }
            }
            out.append(UInt8(ascii: "\""))
        }

        /// From the bracket after `url`.
        private mutating func address() {
            i += 1
            skipSpace()
            var text: [UInt8] = [], isGood = true
            if at(i) == UInt8(ascii: "\"") || at(i) == UInt8(ascii: "'") {
                if let string = string() { text = string } else { isGood = false }
                skipSpace()
                isGood = isGood && (at(i) == nil || at(i) == UInt8(ascii: ")")) // anything more is for loading it
            } else {
                while let c = at(i), c != UInt8(ascii: ")"), !Self.isSpace(c) {
                    if startsEscape(i) { text += escape(); continue }
                    if [UInt8(ascii: "\""), UInt8(ascii: "'"), UInt8(ascii: "("), UInt8(ascii: "\\")].contains(c) || c < 0x20 || c == 0x7F { isGood = false }
                    text.append(c)
                    i += 1
                }
                skipSpace()
                isGood = isGood && (at(i) == nil || at(i) == UInt8(ascii: ")"))
            }
            while let c = at(i), c != UInt8(ascii: ")") { if startsEscape(i) { _ = escape() } else { i += 1 } }
            i = min(i + 1, source.count)
            let image = Array("data:image/".utf8)
            guard isGood, text.count > image.count, String(decoding: text.prefix(image.count), as: UTF8.self).lowercased() == "data:image/" else { return block("blocked()") }
            out += Array("url(".utf8)
            write(string: text)
            out.append(UInt8(ascii: ")"))
        }

        private mutating func skipSpace() { while at(i).map(Self.isSpace) == true { i += 1 } }
    }
}
