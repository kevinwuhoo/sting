import Foundation
import Testing
@testable import MarkdownCore

@Suite struct ChangedLinesTests {
    private func find(_ old: String, _ new: String, isWholeText: Bool = false) -> [Range<Int>] {
        ChangedLines.find(from: old, to: new, firstLine: 0, isWholeText: isWholeText)
    }

    @Test func distantEditsAreToldApart() {
        let old = (0..<3_000).map { "Line \($0)\n\n" }.joined()
        let new = old.replacing("Line 10\n", with: "Line ten\n").replacing("Line 2900\n", with: "Line 2900\n\nMore\n")
        #expect(find(old, new) == [20..<21, 5802..<5803])
        #expect(ChangedLines.find(from: old, to: new, firstLine: 100, isWholeText: true) == [120..<121, 5902..<5903])
    }

    @Test func removalsHaveAPlaceAboveWhatFollows() {
        #expect(find("a\n\nb\n\nc\n", "a\n\nc\n") == [2..<2])
        #expect(find("a\n\nb\n", "a\n") == [1..<1])
        #expect(find("a\nb\nc\n", "b\nc\n") == [0..<0])
        #expect(find("a\n\nb\n\nc\n", "a\n\nB\n\nc\n") == [2..<3], "a replaced line is no removal")
    }

    @Test func neighboursAreOneChange() {
        #expect(find("a\n\nz\n", "a\n\nb\n\nc\n\nz\n") == [2..<5])
        #expect(find("a\n\nb\n\nc\n\nz\n", "a\n\nB\n\nC\n\nz\n") == [2..<5])
    }

    @Test func movedLinesAreChanges() {
        #expect(find("a\nb\nc\nd\ne\n", "b\nc\nd\na\ne\n") == [0..<0, 3..<4])
    }

    @Test func emptyLinesAloneAreNoChange() {
        #expect(find("a\nb\n", "a\n\n \nb\n").isEmpty)
        #expect(find("a\n\n\nb\n", "a\n\nb\n").isEmpty)
        #expect(find("a\n", "a\n").isEmpty)
    }

    @Test func nothingStandsOutInANewText() {
        #expect(find("a\n\nb\n", "c\n\nd\n", isWholeText: true).isEmpty)
        #expect(find("", "c\n", isWholeText: true).isEmpty)
        #expect(find("a\n\nb\n", "c\n\nb\n", isWholeText: true) == [0..<1])
    }

    /// Lines in another order everywhere are what a comparison takes longest for.
    @Test func largeRewritesStayQuick() {
        let lines = (0..<40_000).map { "Line \($0)\n" }
        let old = lines.joined(), new = lines.reversed().joined() + "New\n"
        let time = ContinuousClock().measure { #expect(find(old, new) == [40_000..<40_001]) }
        #expect(time < .seconds(3), "\(time)") // a debug build on a busy machine
    }

    @Test func hunksTurnOneTextIntoTheOther() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            let old = (0..<Int.random(in: 0...20, using: &random)).map { _ in Int.random(in: 0...8) }
            let new = (0..<Int.random(in: 0...20, using: &random)).map { _ in Int.random(in: 0...8) }
            var made = old
            for hunk in ChangedLines.hunks(from: old, to: new).reversed() { made.replaceSubrange(hunk.old, with: new[hunk.new]) }
            #expect(made == new, "\(old) to \(new)")
        }
    }

    private func blocks(_ text: String, _ lines: Range<Int>) -> [Range<Int>] {
        TextSnapshot(copying: text as NSString).withUTF8(GFMDialect().render).blocks(forChangedLines: [lines])
    }

    @Test func linesBelongToBlocks() {
        let text = "# Title\n\nOne\ntwo\n\n- a\n- b\n\n[x]: http://a.b\n\nEnd [x]\n"
        #expect(blocks(text, 0..<1) == [0..<1])
        #expect(blocks(text, 3..<4) == [1..<2])
        #expect(blocks(text, 2..<7) == [1..<3])
        #expect(blocks(text, 6..<7) == [2..<3])
        #expect(blocks(text, 8..<9).isEmpty, "a definition shows nothing")
        #expect(blocks(text, 5..<5) == [2..<2], "between blocks")
        #expect(blocks(text, 6..<6) == [2..<3], "inside a block")
        #expect(blocks(text, 12..<12) == [4..<4], "the end, after the empty last line")
        #expect(blocks("", 0..<0) == [0..<0])
    }
}
