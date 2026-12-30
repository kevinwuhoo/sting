import Foundation
import Testing
@testable import ToolRequest

@Suite struct ToolArgumentsTests {
    private typealias Place = ToolArguments.Place
    private func parse(_ line: String, hasInput: Bool = false, existing: Set<String> = []) throws -> ToolArguments {
        try ToolArguments(line.split(separator: " ").map(String.init), hasInput: hasInput) { existing.contains($0) }
    }

    @Test(arguments: [
        ("notes.md", [Place("notes.md")]),
        ("notes.md:42", [Place("notes.md", line: 42)]),
        ("notes.md:42:7", [Place("notes.md", line: 42, column: 7)]),
        ("+42 notes.md", [Place("notes.md", line: 42)]),
        ("+42 a.md b.md +7 c.md:9", [Place("a.md", line: 42), Place("b.md"), Place("c.md", line: 9)]),
        ("a:b.md a.md: a.md:x :42 a:1:2:3", [Place("a:b.md"), Place("a.md:"), Place("a.md:x"), Place(":42"), Place("a:1", line: 2, column: 3)]),
        ("-- -w +3", [Place("-w"), Place("+3")]),
        ("+x a.md:99999999999999999999", [Place("+x"), Place("a.md", line: .max)]),
    ] as [(String, [ToolArguments.Place])])
    func places(line: String, places: [ToolArguments.Place]) throws {
        #expect(try parse(line) == .open(places, readsInput: false, waits: false))
    }

    @Test func aFileWhoseNameEndsLikeALineWins() throws {
        #expect(try parse("a:1 b:1:2", existing: ["a:1"]) == .open([Place("a:1"), Place("b", line: 1, column: 2)], readsInput: false, waits: false))
    }

    @Test func waitingAndInput() throws {
        #expect(try parse("--wait a.md") == .open([Place("a.md")], readsInput: false, waits: true))
        #expect(try parse("a.md -w", hasInput: true) == .open([Place("a.md")], readsInput: false, waits: true)) // git's own input, for example
        #expect(try parse("", hasInput: true) == .open([], readsInput: true, waits: false))
        #expect(try parse("-w - a.md") == .open([Place("a.md")], readsInput: true, waits: true))
    }

    @Test func helpAndVersion() throws {
        #expect(try parse("-h") == .help && parse("a.md --help") == .help && parse("--version") == .version)
    }

    @Test(arguments: ["", "-x", "--waits a.md", "-w", "+42", "+1 +2 a.md", "a.md +3"]) func mistakes(line: String) {
        #expect(throws: ToolArguments.Failure.self) { try parse(line) }
    }

    @Test func theRequestSurvivesTheEvent() throws {
        let request = OpenRequest(files: [.init(path: "/a b/é.md", line: 3, column: 4), .init(path: "/new.md")], text: Data([0, 255]), pipe: "/p")
        #expect(OpenRequest(try request.event().aeDesc!) == request)
        let other = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenDocuments), targetDescriptor: nil, returnID: 0, transactionID: 0)
        #expect(OpenRequest(other.aeDesc!) == nil)
    }
}
