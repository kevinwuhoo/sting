import Foundation

/// Notion's API for pages as Markdown. The token is a personal access token, which the user makes and which can do what
/// they can do. Notion's sign-in for apps needs a secret that an app cannot keep, so it would take a server.
public struct Notion: CloudService {
    public static let name = "Notion"
    public static let tokenPage = URL(string: "https://www.notion.so/developers/tokens")!

    private let token: String
    private let transport: Transport

    public init(token: String, transport: Transport = .network) { (self.token, self.transport) = (token, transport) }

    public struct Found: Sendable, Equatable {
        public var id: String, title: String
        public var edited: Date?
    }

    /// Pages with these words in their title, or the ones edited last.
    public func search(_ words: String) async throws -> [Found] {
        var body: [String: Any] = ["filter": ["property": "object", "value": "page"], "page_size": 50]
        if words.isEmpty { body["sort"] = ["timestamp": "last_edited_time", "direction": "descending"] } else { body["query"] = words }
        let answer = try await call("POST", "search", body)
        guard let results = answer["results"] as? [[String: Any]] else { throw CloudError.unexpectedAnswer(Self.name) }
        return results.compactMap { page in
            guard page["object"] as? String == "page", page["in_trash"] as? Bool != true, let id = page["id"] as? String else { return nil }
            let edited = (page["last_edited_time"] as? String).flatMap { try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
            return Found(id: id, title: Self.title(of: page), edited: edited)
        }
    }

    public func load(_ id: String) async throws -> CloudPage {
        async let page = call("GET", "pages/\(id)")
        async let content = call("GET", "pages/\(id)/markdown")
        let (properties, markdown) = try await (page, content)
        guard let text = markdown["markdown"] as? String else { throw CloudError.unexpectedAnswer(Self.name) }
        guard markdown["truncated"] as? Bool != true else { throw CloudError.incomplete }
        return CloudPage(id: id, title: Self.title(of: properties), text: text, address: Self.address(of: properties))
    }

    /// In the private pages of the user, who can move it from there.
    public func create(title: String, text: String) async throws -> CloudPage {
        var body: [String: Any] = ["properties": ["title": ["title": [["text": ["content": title]]]]]]
        if !text.isEmpty { body["markdown"] = text }
        let page = try await call("POST", "pages", body)
        guard let id = page["id"] as? String else { throw CloudError.unexpectedAnswer(Self.name) }
        return CloudPage(id: id, title: title, text: text, address: Self.address(of: page))
    }

    public func save(_ text: String, to id: String, over current: String) async throws {
        let text = SignedAddresses.renew(text, from: current)
        let edits = TextEdit.edits(from: current, to: text)
        guard !edits.isEmpty else { return }
        // Notion itself refuses to delete pages inside this one, because `allow_deleting_content` is left out.
        guard Self.placeholders(in: current).isSubset(of: Self.placeholders(in: text)) else { throw CloudError.removesHiddenContent }
        // There is nothing to find in an empty page.
        let body: [String: Any] = current.allSatisfy(\.isWhitespace)
            ? ["type": "replace_content", "replace_content": ["new_str": text]]
            : ["type": "update_content", "update_content": ["content_updates": edits.map { ["old_str": $0.old, "new_str": $0.new] }]]
        _ = try await call("PATCH", "pages/\(id)/markdown", body)
    }

    private static func placeholders(in text: String) -> Set<Substring> {
        Set(text.split(separator: "\n").map { $0.drop(while: \.isWhitespace) }.filter { $0.hasPrefix("<unknown") })
    }

    /// The page that a link leads to, or an ID on its own.
    public static func pageID(in link: String) -> String? {
        let link = link.trimmingCharacters(in: .whitespacesAndNewlines)
        var path = link
        if link.contains("://") {
            guard let url = URLComponents(string: link), let host = url.host?.lowercased(),
                  ["notion.so", "notion.com", "notion.site"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return nil }
            // A page opened over a database is in `p`.
            path = url.queryItems?.first { $0.name == "p" }?.value ?? url.path
        }
        let id = path.replacing("-", with: "").suffix(32).lowercased()
        guard id.count == 32, id.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return id
    }

    // MARK: Requests

    private func call(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        var request = URLRequest(method, URL(string: "https://api.notion.com/v1/" + path)!, token: token,
                                 body: try body.map { try JSONSerialization.data(withJSONObject: $0) })
        request.setValue("2026-12-01", forHTTPHeaderField: "Notion-Version")
        let (data, response) = try await transport.answer(to: request)
        let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard response.statusCode == 200 else {
            if response.statusCode == 401 { throw CloudError.notConnected(Self.name) }
            if response.statusCode == 413 { throw CloudError.tooLarge(Self.name) }
            throw CloudError.refused(answer?["message"] as? String ?? "Notion answered with error \(response.statusCode).", status: response.statusCode)
        }
        guard let answer else { throw CloudError.unexpectedAnswer(Self.name) }
        return answer
    }

    private static func title(of page: [String: Any]) -> String {
        let properties = page["properties"] as? [String: [String: Any]] ?? [:]
        let parts = properties.values.first { $0["type"] as? String == "title" }?["title"] as? [[String: Any]] ?? []
        let title = parts.compactMap { $0["plain_text"] as? String }.joined()
        return title.isEmpty ? "Untitled" : title
    }

    /// Opened when the user asks for it, so it has to be a web page.
    private static func address(of page: [String: Any]) -> URL? {
        (page["url"] as? String).flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
    }
}
