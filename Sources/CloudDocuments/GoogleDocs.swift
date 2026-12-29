import Foundation

/// Google Drive turns a Google Doc into Markdown and back. It has no way to change only part of one through Markdown, so
/// saving replaces all of it.
public struct GoogleDocs: CloudService {
    public static let name = "Google Docs"
    private static let documentType = "application/vnd.google-apps.document"
    /// Drive's limit for an upload in one request.
    static let uploadLimit = 5_000_000

    /// Gives a token that works now.
    private let token: @Sendable () async throws -> String
    private let transport: Transport

    public init(transport: Transport = .network, token: @escaping @Sendable () async throws -> String) {
        (self.token, self.transport) = (token, transport)
    }

    public func load(_ id: String) async throws -> CloudPage {
        async let about = call("GET", "drive/v3/files/\(id)?fields=name,mimeType,webViewLink")
        async let content = call("GET", "drive/v3/files/\(id)/export?mimeType=text/markdown")
        let (file, markdown) = try await (Self.object(about), content)
        guard file["mimeType"] as? String == Self.documentType, let text = String(validating: markdown, as: UTF8.self) else {
            throw CloudError.unexpectedAnswer(Self.name)
        }
        return CloudPage(id: id, title: file["name"] as? String ?? "Untitled", text: text.replacing("\r\n", with: "\n"), address: Self.address(of: file))
    }

    public func create(title: String, text: String) async throws -> CloudPage {
        let file = try Self.object(try await upload(text, about: ["name": title, "mimeType": Self.documentType], "POST", "files"))
        guard let id = file["id"] as? String else { throw CloudError.unexpectedAnswer(Self.name) }
        return CloudPage(id: id, title: title, text: text, address: Self.address(of: file))
    }

    public func save(_ text: String, to id: String, over current: String) async throws {
        guard text != current else { return }
        _ = try await upload(text, about: ["mimeType": Self.documentType], "PATCH", "files/\(id)")
    }

    // MARK: Requests

    private func upload(_ text: String, about: [String: String], _ method: String, _ path: String) async throws -> Data {
        let boundary = "sting-\(UUID().uuidString)"
        var body = Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
        body += try JSONSerialization.data(withJSONObject: about, options: .sortedKeys)
        body += Data("\r\n--\(boundary)\r\nContent-Type: text/markdown; charset=UTF-8\r\n\r\n\(text)\r\n--\(boundary)--".utf8)
        guard body.count <= Self.uploadLimit else { throw CloudError.tooLarge(Self.name) }
        return try await call(method, "upload/drive/v3/\(path)?uploadType=multipart&fields=id,webViewLink", body, "multipart/related; boundary=\(boundary)")
    }

    private func call(_ method: String, _ path: String, _ body: Data? = nil, _ type: String = "") async throws -> Data {
        let request = URLRequest(method, URL(string: "https://www.googleapis.com/" + path)!, token: try await token(), body: body, type: type)
        let (data, response) = try await transport.answer(to: request)
        guard response.statusCode == 200 else {
            if response.statusCode == 401 { throw CloudError.notConnected(Self.name) }
            let error = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? [String: Any]
            throw CloudError.refused(error?["message"] as? String ?? "Google answered with error \(response.statusCode).", status: response.statusCode)
        }
        return data
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CloudError.unexpectedAnswer(name) }
        return object
    }

    private static func address(of file: [String: Any]) -> URL? {
        (file["webViewLink"] as? String).flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
    }
}
