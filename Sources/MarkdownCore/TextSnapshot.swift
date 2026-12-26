import Foundation

/// An immutable copy of the editor's text that can cross to the render queue.
///
/// `NSString` is not `Sendable`, but the only initialiser makes an immutable copy, so sharing is safe.
public struct TextSnapshot: @unchecked Sendable {
    private let string: NSString

    public init(copying source: NSString) {
        string = source.copy() as! NSString
    }

    public init(copying source: NSString, range: NSRange) {
        string = source.substring(with: range) as NSString
    }

    public var utf16Count: Int { string.length }

    /// Transcodes to UTF-8 for the parser. The bytes are always valid UTF-8.
    ///
    /// `NSString.getBytes` stops at an unpaired surrogate, which would silently cut off the rest of the
    /// document, so this puts U+FFFD there and goes on. A stray CR becomes a space, because the parser
    /// counts it as a line break and the editor does not.
    public func withUTF8<R>(_ body: (UnsafeBufferPointer<UInt8>) throws -> R) rethrows -> R {
        var rest = NSRange(location: 0, length: string.length)
        let capacity = rest.length * 3 + 1
        let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { bytes.deallocate() }
        var count = 0
        while rest.length > 0 {
            var used = 0, unread = NSRange()
            string.getBytes(bytes + count, maxLength: capacity - count, usedLength: &used,
                            encoding: NSUTF8StringEncoding, options: [], range: rest, remaining: &unread)
            count += used
            if unread.length > 0 {
                for byte in "\u{FFFD}".utf8 { bytes[count] = byte; count += 1 }
                unread = NSRange(location: unread.location + 1, length: unread.length - 1)
            }
            rest = unread
        }
        var from = 0
        while let cr = memchr(bytes + from, 13, count - from) {
            cr.storeBytes(of: 32, as: UInt8.self)
            from = cr - UnsafeMutableRawPointer(bytes) + 1
        }
        return try body(UnsafeBufferPointer(start: bytes, count: count))
    }
}
