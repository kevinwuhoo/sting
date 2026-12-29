import CloudDocuments
import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import CloudDocuments

/// Answers in order, and remembers what was asked.
final class FakeServer: Sendable {
    struct Request: Sendable { var method: String, url: String, headers: [String: String], body: Data
        var json: NSDictionary? { try? JSONSerialization.jsonObject(with: body) as? NSDictionary }
    }
    private let state = Mutex<(answers: [String: [(Int, String)]], requests: [Request])>(([:], []))
    var requests: [Request] { state.withLock { $0.requests } }

    /// The last answer for an address is given again and again.
    func answer(_ path: String, _ body: String, status: Int = 200) { state.withLock { $0.answers[path, default: []].append((status, body)) } }

    var transport: Transport {
        Transport { [self] request in
            let url = request.url!
            let (status, body) = state.withLock { state in
                state.requests.append(Request(method: request.httpMethod!, url: url.absoluteString, headers: request.allHTTPHeaderFields ?? [:], body: request.httpBody ?? Data()))
                let key = "\(request.httpMethod!) \(url.path())"
                let answers = state.answers[key] ?? []
                if answers.count > 1 { state.answers[key]!.removeFirst() }
                return answers.first ?? (404, #"{"message":"no answer for \#(key)"}"#)
            }
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Retry-After": "0"])!)
        }
    }
}

@Suite struct CloudDocumentsTests {
    // MARK: Edits

    @Test func editsMentionOnlyWhatChanged() {
        let old = "# Title\n\none\n\ntwo\n\nthree\n"
        #expect(TextEdit.edits(from: old, to: old).isEmpty)
        #expect(TextEdit.edits(from: old, to: "# Title\n\none\n\n2\n\nthree\n") == [TextEdit(old: "two", new: "2")])
        #expect(TextEdit.edits(from: old, to: "# New\n\none\n\ntwo\n\n3\n") == [TextEdit(old: "# Title", new: "# New"), TextEdit(old: "three", new: "3")])
    }

    @Test func editsAreUniqueInRepeatedText() {
        let old = "a\n\nx\n\nb\n\nx\n\nc\n", new = "a\n\nx\n\nb\n\ny\n\nc\n"
        let edits = TextEdit.edits(from: old, to: new)
        #expect(edits.count == 1 && edits[0].old != "x")
        #expect(TextEdit.apply(edits, to: old) == new)
    }

    @Test func randomEditsGiveTheNewText() {
        var random = Seeded(state: 7)
        for round in 0..<3000 {
            let words = ["a", "b", "", "x x", "- i", "é👩‍👩‍👧"]
            var lines = (0..<Int.random(in: 1...14, using: &random)).map { _ in words.randomElement(using: &random)! }
            let old = lines.joined(separator: "\n") + (Bool.random(using: &random) ? "\n" : "")
            for _ in 0..<Int.random(in: 1...4, using: &random) {
                let i = Int.random(in: 0...lines.count, using: &random)
                switch Int.random(in: 0..<3, using: &random) {
                case 0: lines.insert(words.randomElement(using: &random)!, at: i)
                case 1 where i < lines.count: lines.remove(at: i)
                case 2 where i < lines.count: lines[i] = words.randomElement(using: &random)!
                default: break
                }
            }
            let new = lines.joined(separator: "\n") + (Bool.random(using: &random) ? "\n" : "")
            guard !old.allSatisfy(\.isWhitespace) else { continue } // Notion gets the whole text then
            #expect(TextEdit.apply(TextEdit.edits(from: old, to: new), to: old) == new, "round \(round): \(old.debugDescription) → \(new.debugDescription)")
        }
    }

    @Test func aLongRewrittenTextTakesOneEdit() {
        let old = (0..<4000).map { "line \($0)\n" }.joined(), new = (0..<4000).map { "other \($0)\n" }.joined()
        let start = ContinuousClock.now
        #expect(TextEdit.edits(from: old, to: new).count == 1)
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state ^ (state >> 29) }
    }

    // MARK: Addresses

    @Test func signedAddressesDoNotCountAsChanges() {
        func page(_ key: String) -> String { "a\n\n![cat](https://files.example/1/cat.png?X-Amz-Date=\(key)&X-Amz-Signature=\(key))\n" }
        #expect(SignedAddresses.areSame(page("1"), page("2") + "\n"))
        #expect(!SignedAddresses.areSame(page("1"), page("2").replacing("cat.png", with: "dog.png")))
        #expect(!SignedAddresses.areSame("[a](https://a.example/?q=1)", "[a](https://a.example/?q=2)"))
        #expect(SignedAddresses.renew("b " + page("1"), from: page("2")) == "b " + page("2"))
    }

    // MARK: Notion

    private let id = "0123456789abcdef0123456789abcdef"

    @Test func notionLoadsAPage() async throws {
        let server = FakeServer()
        server.answer("GET /v1/pages/\(id)", #"{"object":"page","id":"x","url":"https://www.notion.so/x","properties":{"Name":{"type":"title","title":[{"plain_text":"My "},{"plain_text":"page"}]}}}"#)
        server.answer("GET /v1/pages/\(id)/markdown", ##"{"object":"page_markdown","markdown":"# Hi\n","truncated":false,"unknown_block_ids":[]}"##)
        let page = try await Notion(token: "secret", transport: server.transport).load(id)
        #expect(page == CloudPage(id: id, title: "My page", text: "# Hi\n", address: URL(string: "https://www.notion.so/x")))
        #expect(server.requests.allSatisfy { $0.headers["Authorization"] == "Bearer secret" && $0.headers["Notion-Version"] == "2026-12-01" })
    }

    @Test func notionDoesNotOpenPartOfAPage() async {
        let server = FakeServer()
        server.answer("GET /v1/pages/\(id)", "{}")
        server.answer("GET /v1/pages/\(id)/markdown", #"{"markdown":"part","truncated":true}"#)
        await #expect(throws: CloudError.incomplete) { try await Notion(token: "t", transport: server.transport).load(id) }
    }

    @Test func notionSavesOnlyWhatChangedWithCurrentAddresses() async throws {
        let server = FakeServer()
        server.answer("PATCH /v1/pages/\(id)/markdown", "{}")
        let notion = Notion(token: "t", transport: server.transport)
        let image = "![](https://f.example/a.png?X-Amz-Date="
        try await notion.save("one!\n\n\(image)old)\n", to: id, over: "one\n\n\(image)new)\n")
        #expect(server.requests.first?.json == ["type": "update_content", "update_content": ["content_updates": [["old_str": "one", "new_str": "one!"]]]])
        try await notion.save("\(image)old)\n", to: id, over: "\(image)new)\n")
        #expect(server.requests.count == 1) // nothing to say
        try await notion.save("first\n", to: id, over: "")
        #expect(server.requests.last?.json == ["type": "replace_content", "replace_content": ["new_str": "first\n"]])
    }

    @Test func notionKeepsWhatMarkdownCannotShow() async {
        let server = FakeServer()
        let current = "a\n<unknown url=\"u\" alt=\"form\" />\n"
        await #expect(throws: CloudError.removesHiddenContent) { try await Notion(token: "t", transport: server.transport).save("a\n", to: id, over: current) }
        #expect(server.requests.isEmpty)
    }

    @Test func notionCreatesAndSearches() async throws {
        let server = FakeServer()
        server.answer("POST /v1/pages", #"{"id":"new","url":"javascript:alert(1)"}"#)
        server.answer("POST /v1/search", #"{"results":[{"object":"page","id":"a","in_trash":true},{"object":"page","id":"b","last_edited_time":"2026-12-01T10:00:00.000Z","properties":{"t":{"type":"title","title":[]}}}]}"#)
        let notion = Notion(token: "t", transport: server.transport)
        #expect(try await notion.create(title: "T", text: "x").address == nil) // only web pages are opened
        #expect(server.requests[0].json == ["markdown": "x", "properties": ["title": ["title": [["text": ["content": "T"]]]]]])
        let found = try await notion.search("")
        #expect(found.map(\.id) == ["b"] && found[0].title == "Untitled" && found[0].edited != nil)
    }

    @Test func servicesReportErrorsAndWaitWhenBusy() async throws {
        let server = FakeServer()
        server.answer("POST /v1/search", "{}", status: 429)
        server.answer("POST /v1/search", #"{"results":[]}"#)
        server.answer("POST /v1/search", #"{"message":"No."}"#, status: 403)
        server.answer("POST /v1/search", "{}", status: 401)
        let notion = Notion(token: "t", transport: server.transport)
        #expect(try await notion.search("a").isEmpty)
        await #expect(throws: CloudError.refused("No.", status: 403)) { try await notion.search("a") }
        await #expect(throws: CloudError.notConnected("Notion")) { try await notion.search("a") }
    }

    @Test(arguments: [
        ("https://www.notion.so/team/My-page-0123456789abcdef0123456789abcdef?pvs=4", true),
        ("https://app.notion.com/p/01234567-89ab-cdef-0123-456789abcdef", true),
        ("https://www.notion.so/ffffffffffffffffffffffffffffffff?v=1&p=0123456789abcdef0123456789abcdef", true),
        ("0123456789ABCDEF0123456789ABCDEF", true),
        ("https://notion.so.example.com/0123456789abcdef0123456789abcdef", false),
        ("meeting notes", false),
    ]) func pageLinks(link: String, isPage: Bool) { #expect(Notion.pageID(in: link) == (isPage ? id : nil)) }

    // MARK: Google

    @Test func googleDocsLoadsCreatesAndReplaces() async throws {
        let server = FakeServer()
        server.answer("GET /drive/v3/files/d", #"{"name":"Doc","mimeType":"application/vnd.google-apps.document","webViewLink":"https://docs.google.com/d"}"#)
        server.answer("GET /drive/v3/files/d/export", "# Hi\r\n")
        server.answer("POST /upload/drive/v3/files", #"{"id":"d"}"#)
        server.answer("PATCH /upload/drive/v3/files/d", #"{"id":"d"}"#)
        let google = GoogleDocs(transport: server.transport) { "token" }
        #expect(try await google.load("d") == CloudPage(id: "d", title: "Doc", text: "# Hi\n", address: URL(string: "https://docs.google.com/d")))
        #expect(try await google.create(title: "T", text: "é").id == "d")
        try await google.save("new", to: "d", over: "old")
        for (request, about) in zip(server.requests.suffix(2), [#"{"mimeType":"application\/vnd.google-apps.document","name":"T"}"#, #"{"mimeType":"application\/vnd.google-apps.document"}"#]) {
            let type = try #require(request.headers["Content-Type"]), boundary = type.replacing("multipart/related; boundary=", with: "")
            let text = request.method == "POST" ? "é" : "new"
            #expect(String(decoding: request.body, as: UTF8.self) == "--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n\(about)\r\n--\(boundary)\r\nContent-Type: text/markdown; charset=UTF-8\r\n\r\n\(text)\r\n--\(boundary)--")
        }
        await #expect(throws: CloudError.tooLarge("Google Docs")) { try await google.save(String(repeating: "a", count: 5_000_000), to: "d", over: "") }
    }

    @Test func signInUsesPKCEAndChecksTheAnswer() async throws {
        let server = FakeServer()
        server.answer("POST /token", #"{"access_token":"a","expires_in":3599,"refresh_token":"r"}"#)
        server.answer("POST /token", #"{"access_token":"b","expires_in":3599}"#)
        server.answer("POST /token", #"{"error":"invalid_grant"}"#, status: 400)
        let google = GoogleSignIn(client: .init(id: "me", secret: "s&s"), transport: server.transport)
        let visit = google.visit(redirect: "http://127.0.0.1:5", picking: true)
        let query = Dictionary(uniqueKeysWithValues: URLComponents(url: visit.address, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
        #expect(query["scope"] == "https://www.googleapis.com/auth/drive.file" && query["trigger_onepick"] == "true" && query["code_challenge_method"] == "S256")
        let hash = Data(SHA256.hash(data: Data(visit.verifier.utf8))).base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
        #expect(query["code_challenge"] == hash && visit.verifier.count == 43)

        #expect(google.answer(in: "/?code=c&state=wrong", to: visit) == nil)
        #expect(google.answer(in: "/favicon.ico", to: visit) == nil)
        #expect(google.answer(in: "/?error=access_denied&state=\(visit.state)", to: visit) == .declined)
        #expect(google.answer(in: "/?state=\(visit.state)&code=4%2Fc&picked_file_ids=a_1,b-2,..%2Fx", to: visit) == .granted(code: "4/c", picked: ["a_1", "b-2"]))

        let access = try await google.access(for: "4/c", from: visit)
        #expect(String(decoding: server.requests[0].body, as: UTF8.self) == "client_id=me&client_secret=s%26s&code=4%2Fc&code_verifier=\(visit.verifier)&grant_type=authorization_code&redirect_uri=http%3A%2F%2F127.0.0.1%3A5")
        let renewed = try await google.renewed(access)
        #expect(renewed.token == "b" && renewed.refreshToken == "r")
        await #expect(throws: CloudError.notConnected("Google Docs")) { try await google.renewed(access) }
    }

    @Test func theBrowserCanAnswerOnThisMac() async throws {
        let session = URLSession(configuration: .ephemeral)
        let path = try await LocalAnswer().wait { address in
            _ = Task {
                let (_, first) = try await session.data(from: URL(string: address + "/favicon.ico")!)
                #expect((first as? HTTPURLResponse)?.statusCode == 404)
                let (page, _) = try await session.data(from: URL(string: address + "/?code=1")!)
                #expect(String(decoding: page, as: UTF8.self).contains("go back to Sting"))
            }
        } read: { $0.contains("code") ? $0 : nil }
        #expect(path == "/?code=1")
    }

    @Test func waitingForTheBrowserCanBeCancelled() async throws {
        let waiting = Task { try await LocalAnswer().wait { _ in } read: { $0 } }
        try await Task.sleep(for: .milliseconds(100))
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
    }

    // MARK: Working copies

    @Test func workingCopiesAreFoundAgain() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "sting-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let page = CloudPage(id: "../../x-1", title: "a/b: c", text: "sent")
        let copy = try WorkingCopy(of: page, kind: .notion, stored: "stored", mayReplaceAll: false, in: root)
        #expect(copy.file.standardizedFileURL == root.appending(path: "Notion/x-1/a-b- c.md").standardizedFileURL)
        #expect(try String(contentsOf: copy.file, encoding: .utf8) == "stored")
        #expect(WorkingCopy(at: copy.file, in: root)?.link == copy.link)
        #expect(WorkingCopy(of: .notion, id: "../../x-1", in: root)?.link == copy.link)
        #expect(WorkingCopy(of: .googleDocs, id: "../../x-1", in: root) == nil)
        #expect(WorkingCopy(at: root.appending(path: "other.md"), in: root) == nil)
        #expect(WorkingCopy.fileName(for: "...") == "Untitled")
        #expect(WorkingCopy.fileName(for: String(repeating: "👩‍👩‍👧", count: 100)).utf8.count <= 200)
    }
}
