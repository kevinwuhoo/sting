import Foundation
import Testing
@testable import MarkdownCore

@Suite struct SourcePlaceTests {
    /// The clicked word is in ‹›, and the caret should be at the ¦.
    @Test(arguments: [
        ("one ‹two› three", "one ¦two three"),
        ("a bold ‹word› b", "a **bold ¦word** b"),
        ("‹bold› b", "**¦bo**ld b"),
        ("a a ‹a› a", "a a ¦a a"),
        ("sting ‹sting› x", "[sting](https://sting.app/sting) ¦sting x"),
        ("‹logo› x", "![logo](logo.png) <b title=\"logo\">¦logo</b> x"),
        ("see ‹text› and text", "see [¦text][text] and text"),
        ("a[i](b) = ‹b›", "```c\na[i](b) = ¦b\n```"),
        ("swift ‹build›", "```swift\nswift ¦build\n```"),
        ("‹swift› build", "```swift\n¦swift build\n```"),
        ("A B x y x ‹y› x y", "| A | B |\n|---|---|\n| x | y |\n| x | ¦y |\n| x | y |"),
        ("milk tea milk ‹tea›", "- milk\n- *tea*\n- milk\n- *¦tea*"),
        ("日本 ‹日本›", "**日本** ¦日本"),
        ("🎉 x ‹é›", "🎉 x ¦é"),
        ("end‹›", "*end*¦"),
        ("one ‹›two", "one **¦two**"),
    ])
    func findsTheClickedWord(shown: String, source: String) throws {
        let parts = shown.split(separator: "‹", omittingEmptySubsequences: false), rest = parts[1].split(separator: "›", omittingEmptySubsequences: false)
        let start = parts[0].utf16.count, word = start..<start + rest[0].utf16.count
        let place = try #require(source.firstIndex(of: "¦"))
        #expect(SourcePlace.find(word, in: shown.filter { !"‹›".contains($0) }, source: source.filter { $0 != "¦" }) == source[..<place].utf16.count)
    }

    @Test func saysWhenItCannotTell() {
        #expect(SourcePlace.find(0..<4, in: "Note text", source: "> [!NOTE]\n> text") == nil)
        #expect(SourcePlace.find(0..<0, in: "", source: "abc") == nil)
        #expect(SourcePlace.find(0..<0, in: "…", source: "") == nil)
    }

    @Test(arguments: ["<a", "](", "![", "<!--"]) func marksThatNeverCloseTakeNoTime(mark: String) {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) // other suites run at the same time
        _ = SourcePlace.find(0..<1, in: "a", source: String(repeating: mark, count: 50_000))
        #expect(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start < 5_000_000_000) // it was 20 seconds
    }
}
