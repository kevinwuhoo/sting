import Foundation

/// An immutable copy of the editor's text that can cross to the render queue.
///
/// `NSString` is not `Sendable`, but the only initialiser makes an immutable copy, so sharing is safe.
public struct TextSnapshot: @unchecked Sendable {
    private let string: NSString

    public init(copying source: NSString) {
        string = source.copy() as! NSString
    }

    public var utf16Count: Int { string.length }

    /// Transcodes to UTF-8 for the parser.
    ///
    /// `NSString.getBytes` stops at an unpaired surrogate, which would silently cut off the rest of the
    /// document, so this maps those to U+FFFD instead. A stray CR becomes a space, because the parser
    /// counts it as a line break and the editor does not.
    public func withUTF8<R>(_ body: (UnsafeBufferPointer<UInt8>) throws -> R) rethrows -> R {
        let count = string.length
        let units = UnsafeMutablePointer<UInt16>.allocate(capacity: count + 1)
        defer { units.deallocate() }
        string.getCharacters(units, range: NSRange(location: 0, length: count))

        let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: count * 3 + 1)
        defer { bytes.deallocate() }
        let used = Self.transcode(units, count, into: bytes)
        return try body(UnsafeBufferPointer(start: bytes, count: used))
    }

    private static func transcode(_ u: UnsafePointer<UInt16>, _ n: Int, into out: UnsafeMutablePointer<UInt8>) -> Int {
        var i = 0, o = 0
        while i < n {
            while i + 16 <= n {
                let v = UnsafeRawPointer(u + i).loadUnaligned(as: SIMD16<UInt16>.self)
                if any((v .>= 0x80) .| (v .== 13)) { break }
                UnsafeMutableRawPointer(out + o).storeBytes(of: SIMD16<UInt8>(truncatingIfNeeded: v), as: SIMD16<UInt8>.self)
                i += 16; o += 16
            }
            guard i < n else { break }
            let c = UInt32(u[i])
            i += 1
            switch c {
            case 13:
                out[o] = 32; o += 1
            case 0..<0x80:
                out[o] = UInt8(c); o += 1
            case 0x80..<0x800:
                out[o] = UInt8(0xC0 | c >> 6); out[o + 1] = UInt8(0x80 | c & 0x3F); o += 2
            case 0xD800..<0xDC00 where i < n && u[i] & 0xFC00 == 0xDC00:
                let s = 0x10000 + (c - 0xD800) << 10 + (UInt32(u[i]) - 0xDC00)
                i += 1
                out[o] = UInt8(0xF0 | s >> 18); out[o + 1] = UInt8(0x80 | s >> 12 & 0x3F)
                out[o + 2] = UInt8(0x80 | s >> 6 & 0x3F); out[o + 3] = UInt8(0x80 | s & 0x3F); o += 4
            default:
                let s = (0xD800..<0xE000).contains(c) ? 0xFFFD : c
                out[o] = UInt8(0xE0 | s >> 12); out[o + 1] = UInt8(0x80 | s >> 6 & 0x3F); out[o + 2] = UInt8(0x80 | s & 0x3F); o += 3
            }
        }
        return o
    }
}
