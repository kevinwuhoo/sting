import Foundation

public enum LineEnding: String, Sendable, CaseIterable {
    case lf = "\n", crlf = "\r\n", cr = "\r"
    public var name: String { switch self { case .lf: "LF"; case .crlf: "CRLF"; case .cr: "CR" } }
}

public enum TextEncoding: Sendable, CaseIterable {
    case utf8, utf16LittleEndian, utf16BigEndian, windows1252, latin1

    var foundation: String.Encoding {
        switch self {
        case .utf8: .utf8
        case .utf16LittleEndian: .utf16LittleEndian
        case .utf16BigEndian: .utf16BigEndian
        case .windows1252: .windowsCP1252
        case .latin1: .isoLatin1
        }
    }

    var bom: [UInt8] {
        switch self {
        case .utf8: [0xEF, 0xBB, 0xBF]
        case .utf16LittleEndian: [0xFF, 0xFE]
        case .utf16BigEndian: [0xFE, 0xFF]
        case .windows1252, .latin1: []
        }
    }

    public var name: String {
        switch self {
        case .utf8: "UTF-8"
        case .utf16LittleEndian, .utf16BigEndian: "UTF-16"
        case .windows1252: "Windows-1252"
        case .latin1: "Latin-1"
        }
    }
}

/// How a file was stored, so that saving changes only what the user changed.
public struct FileFormat: Sendable, Equatable {
    public var encoding = TextEncoding.utf8
    public var hasBOM = false
    public var lineEnding = LineEnding.lf
    /// The file mixed line endings. Saving settles on `lineEnding`, the most common one.
    public var hadMixedLineEndings = false

    public init() {}
}

/// Text with LF line endings in memory, plus the format to write it back in.
public struct TextFile: Sendable, Equatable {
    public var text: String
    public var format: FileFormat

    public init(text: String, format: FileFormat = FileFormat()) {
        self.text = text
        self.format = format
    }

    public enum Failure: LocalizedError, Equatable {
        case notText
        case unencodable(TextEncoding)

        public var errorDescription: String? {
            switch self {
            case .notText: "This doesn’t look like a text file."
            case .unencodable(let encoding): "Some characters can’t be saved as \(encoding.name)."
            }
        }

        public var recoverySuggestion: String? {
            switch self {
            case .notText: nil
            case .unencodable: "Choose File > Convert to UTF-8, then save again."
            }
        }
    }

    public init(decoding data: Data) throws {
        var format = FileFormat()
        var decoded: String?
        if let encoding = [TextEncoding.utf8, .utf16LittleEndian, .utf16BigEndian].first(where: { data.starts(with: $0.bom) }) {
            format.encoding = encoding
            format.hasBOM = true
            decoded = String(bytes: data.dropFirst(encoding.bom.count), encoding: encoding.foundation)
        } else if !data.contains(0) { // binary, or UTF-16 without a BOM, which would pass for UTF-8
            decoded = String(validating: data, as: UTF8.self)
            if decoded == nil {
                // Both read any legacy file back byte for byte.
                for encoding in [TextEncoding.windows1252, .latin1] {
                    format.encoding = encoding
                    if let s = String(bytes: data, encoding: encoding.foundation), s.data(using: encoding.foundation) == data {
                        decoded = s
                        break
                    }
                }
            }
        }
        guard var text = decoded else { throw Failure.notText }

        let endings = Self.countLineEndings(text)
        if endings.crlf + endings.cr > 0 {
            let most = max(endings.lf, endings.crlf, endings.cr)
            format.lineEnding = endings.lf == most ? .lf : endings.crlf == most ? .crlf : .cr
            format.hadMixedLineEndings = [endings.lf, endings.crlf, endings.cr].count { $0 > 0 } > 1
            text = Self.normalizingLineEndings(text)
        }
        self.init(text: text, format: format)
    }

    public func encoded() throws -> Data {
        var body = text
        if format.lineEnding != .lf { body = body.replacingOccurrences(of: "\n", with: format.lineEnding.rawValue) }
        // Foundation would add its own BOM for .utf16, but not for the explicit-endian encodings used here.
        guard let bytes = body.data(using: format.encoding.foundation, allowLossyConversion: false) else {
            throw Failure.unencodable(format.encoding)
        }
        return format.hasBOM ? Data(format.encoding.bom) + bytes : bytes
    }

    /// CRLF and lone CR become LF.
    public static func normalizingLineEndings(_ s: String) -> String {
        guard s.utf8.contains(13) else { return s }
        var s = s
        return s.withUTF8 { src in
            String(unsafeUninitializedCapacity: src.count) { out in
                var o = 0, i = 0
                while i < src.count {
                    var c = src[i]
                    if c == 13 {
                        c = 10
                        if i + 1 < src.count, src[i + 1] == 10 { i += 1 }
                    }
                    out[o] = c
                    o += 1; i += 1
                }
                return o
            }
        }
    }

    private static func countLineEndings(_ s: String) -> (lf: Int, crlf: Int, cr: Int) {
        var s = s
        return s.withUTF8 { b in
            var lf = 0, crlf = 0, cr = 0
            for i in b.indices {
                if b[i] == 10 {
                    if i > 0, b[i - 1] == 13 { crlf += 1; cr -= 1 } else { lf += 1 }
                } else if b[i] == 13 {
                    cr += 1
                }
            }
            return (lf, crlf, cr)
        }
    }
}
