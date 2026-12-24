import Foundation
import Testing
import DocumentIO

@Suite struct TextFileTests {
    private func roundTrip(_ d: Data) throws -> Data { try TextFile(decoding: d).encoded() }

    @Test func uniformFilesSurviveByteForByte() throws {
        let text = "# Tïtle 😀\n\nbody\n"
        for ending in LineEnding.allCases {
            let body = text.replacingOccurrences(of: "\n", with: ending.rawValue)
            for final in [body, body + "no newline", ""] {
                #expect(try roundTrip(Data(final.utf8)) == Data(final.utf8))
                let withBOM = Data([0xEF, 0xBB, 0xBF]) + Data(final.utf8)
                #expect(try roundTrip(withBOM) == withBOM)
                let utf16 = Data([0xFF, 0xFE]) + final.data(using: .utf16LittleEndian)!
                #expect(try roundTrip(utf16) == utf16)
                let big = Data([0xFE, 0xFF]) + final.data(using: .utf16BigEndian)!
                #expect(try roundTrip(big) == big)
            }
        }
    }

    @Test func legacyBytesSurvive() throws {
        let cp1252 = Data([0x93, 0x68, 0x69, 0x94, 0x20, 0xE9])
        let file = try TextFile(decoding: cp1252)
        #expect(file.text == "\u{201C}hi\u{201D} é")
        #expect(try file.encoded() == cp1252)
        let everyByte = Data((1...255).filter { $0 != 13 }.map(UInt8.init))
        #expect(try roundTrip(everyByte) == everyByte)
    }

    @Test func unencodableTextFailsInsteadOfLosingCharacters() throws {
        var file = try TextFile(decoding: Data([0xE9]))
        file.text += "😀"
        #expect(throws: TextFile.Failure.unencodable(.windows1252)) { try file.encoded() }
        file.format.encoding = .utf8
        #expect(try file.encoded() == Data("é😀".utf8))
    }

    @Test func binaryIsRefused() {
        #expect(throws: TextFile.Failure.notText) { try TextFile(decoding: Data([0x89, 0x50, 0, 0xFF])) }
        let utf16WithoutBOM = "a\r\nb".data(using: .utf16LittleEndian)!
        #expect(throws: TextFile.Failure.notText) { try TextFile(decoding: utf16WithoutBOM) }
    }

    @Test func mixedLineEndingsUseTheMostCommon() throws {
        let file = try TextFile(decoding: Data("a\r\nb\r\nc\nd\re".utf8))
        #expect(file.text == "a\nb\nc\nd\ne")
        #expect(file.format.lineEnding == .crlf)
        #expect(file.format.hadMixedLineEndings)
        #expect(try file.encoded() == Data("a\r\nb\r\nc\r\nd\r\ne".utf8))
        #expect(try !TextFile(decoding: Data("a\nb".utf8)).format.hadMixedLineEndings)
    }
}
