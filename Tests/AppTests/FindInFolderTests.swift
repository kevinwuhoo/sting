import AppKit
import Testing
@testable import AppCore
@testable import PreviewCore

@MainActor @Suite(.serialized) struct FindInFolderTests {
    private func rules(_ query: String, ignoresCase: Bool = true) -> FindRules { FindRules(query: query, ignoresCase: ignoresCase, match: .contains) }

    @Test func findsLinesAndWhereTheMatchIs() {
        let text = "one\n\n  Two two\nthree two\r\n" + String(repeating: "x", count: 50) + "two" + String(repeating: "y", count: 500)
        let lines = FolderSearch.lines(rules("two"), in: text.replacingOccurrences(of: "\r\n", with: "\n"))
        #expect(lines.map(\.number) == [2, 3, 4])
        #expect(lines.map(\.match) == [NSRange(location: 2, length: 3), NSRange(location: 6, length: 3), NSRange(location: 50, length: 3)])
        for line in lines { #expect((line.text as NSString).substring(with: line.shown).lowercased() == "two") }
        #expect(lines[0].text == "Two two" && lines[2].text.hasPrefix("…xx") && lines[2].text.count == 201)
        // In a narrow sidebar the match has to be near the start of what is shown.
        let far = FolderSearch.lines(rules("two"), in: "See the [setup guide](guides/setup.md) before you two.")
        #expect(far.first?.text == "…before you two." && far.first?.shown == NSRange(location: 12, length: 3))
        #expect(FolderSearch.lines(rules("two"), in: "Install, then two with care").first?.text == "Install, then two with care")
        #expect(FolderSearch.lines(rules("two", ignoresCase: false), in: "Two\ntwo").map(\.number) == [1])
        #expect(FolderSearch.lines(rules("a"), in: String(repeating: "a\n", count: 500)).count == FolderSearch.mostLinesInFile)
        #expect(FolderSearch.lines(rules("👩‍👩‍👧"), in: "x 👩‍👩‍👧").first?.shown.length == 8)
        #expect(FolderSearch.lines(rules("b"), in: "a\nb").map(\.number) == [1])
        #expect(FolderSearch.lines(rules("a\nb"), in: "a\nb").count == 1)
    }

    @Test func skipsWhatIsNotTextAndStopsInTime() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for i in 0..<30 { try Data("needle \(i)\n".utf8).write(to: folder.appending(path: "\(i).md")) }
        try Data([0, 1, 2] + Array("needle".utf8)).write(to: folder.appending(path: "binary.txt"))
        try Data(count: FolderSearch.largestFile + 1).write(to: folder.appending(path: "large.md"))
        try Data([0x6E, 0x65, 0x65, 0x64, 0x6C, 0x65, 0xE9]).write(to: folder.appending(path: "latin.md"))
        let files = try #require(await FolderListing.files(in: folder.path)).paths
        var found: [String] = []
        let all = await FolderSearch.run(rules("needle"), in: files, of: folder.path, edited: ["3.md": "nothing"]) { found += $0.map(\.path) }
        #expect(all == .init(files: 30, lines: 30, isCut: false, skipped: 1))
        #expect(found.count == 30 && found.contains("latin.md") && !found.contains("binary.txt") && !found.contains("3.md"))
        let few = await FolderSearch.run(rules("needle"), in: files, of: folder.path, most: 5) { _ in }
        #expect(few.isCut && few.lines == 5)

        // Cancelled at the first result, it goes no further.
        var batches = 0
        let many = (0..<200).flatMap { _ in files }
        let search = Task { await FolderSearch.run(rules("needle"), in: many, of: folder.path, most: .max) { _ in batches += 1; withUnsafeCurrentTask { $0?.cancel() } } }
        let cut = await search.value
        #expect(batches == 1 && cut.files < 200 * 30)
    }

    @Test func resultsOpenAtTheirLine() async throws {
        let long = (0..<300).map { "Line \($0)" }.joined(separator: "\n\n") + "\n\nThe Needle is here\n"
        let f = try await FolderHarness(["a.md": "needle", "sub/long.md": long, "none.md": "nothing"])
        defer { f.close() }
        await f.show("a.md")
        f.type("no ")
        try await f.until("edited") { f.document?.isDocumentEdited == true }
        f.controller.findInFolder(nil)
        let find = try #require(f.folder.find)
        #expect(f.folder.pane == .find && f.files.isHidden && !find.isHidden)

        func search(_ text: String) { find.field.stringValue = text; find.search() }
        search("no nee") // only in the edited text
        try await f.until("the edit") { find.status.stringValue == "1 line in 1 file" }
        search("nee")
        search("needle")
        try await f.until("both") { find.status.stringValue == "2 lines in 2 files" }
        #expect(find.results.map(\.path) == ["a.md", "sub/long.md"] && find.list.numberOfRows == 4)
        #expect(FindRules.sharedQuery == "needle") // for Find Next
        find.matchCase.state = .on
        find.search()
        try await f.until("with case") { find.status.stringValue == "1 line in 1 file" }
        find.matchCase.state = .off
        find.search()
        try await f.until("both again") { find.results.count == 2 }

        let line = try #require(find.results.last?.lines.first)
        find.pick(line, inNewTab: false)
        try await f.until("the match") { f.shown == "long.md" && f.controller.editor.textView.selectedRange().length == 6 }
        let editor = f.controller.editor
        #expect(editor.text(in: editor.textView.selectedRange()) == "Needle" && editor.syncLine > 250)
        try await f.settle()
        try await f.until("the preview too") { (await f.controller.preview?.position()).map { $0.block > 200 } == true }
        #expect(editor.syncLine > 250 && find.results.count == 2) // both stay
        #expect(f.onDisk("a.md") == "no needle")

        search("missing")
        try await f.until("nothing") { find.status.stringValue == "Not found" && find.list.numberOfRows == 0 }
        search("")
        #expect(find.status.stringValue.isEmpty)
    }

    @Test func saysWhatWasLeftOut() {
        #expect(FindInFolder.text(for: .init(files: 1, lines: 2_000, isCut: true, skipped: 2), isFolderCut: false) == "2,000 lines in 1 file. There are more.\n2 files skipped: over 5 MB or only in iCloud")
        #expect(FindInFolder.text(for: .init(), isFolderCut: true) == "Not found. The folder is very large, so not all files were searched.")
    }
}
