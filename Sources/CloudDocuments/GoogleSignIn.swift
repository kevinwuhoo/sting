import CryptoKit
import Foundation

/// Signing in to Google from an app without a server: the browser asks, and answers to an address on this Mac.
///
/// The access is for `drive.file` only: documents made by Sting, and those the user picks in Google's own window. So
/// Google asks for no security assessment, and Sting cannot see the rest of the Drive.
public struct GoogleSignIn: Sendable {
    /// Identifies the app. Google gives desktop apps a "secret" too, which by its own documentation is not one.
    public struct Client: Sendable {
        public var id: String, secret: String?
        public init(id: String, secret: String?) { (self.id, self.secret) = (id, secret) }
    }

    public struct Access: Codable, Sendable, Equatable {
        public var token: String
        public var expires: Date
        public var refreshToken: String
    }

    static let scope = "https://www.googleapis.com/auth/drive.file"
    private let client: Client
    private let transport: Transport

    public init(client: Client, transport: Transport = .network) { (self.client, self.transport) = (client, transport) }

    /// One visit to the browser. Only an answer that knows `state` belongs to it, and only this app knows `verifier`.
    public struct Visit: Sendable {
        public let address: URL
        let state: String, verifier: String, redirect: String
    }

    /// `picking` also has the user choose documents.
    public func visit(redirect: String, picking: Bool) -> Visit {
        let state = Self.random(), verifier = Self.random()
        var url = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        var query = ["client_id": client.id, "redirect_uri": redirect, "response_type": "code", "scope": Self.scope, "state": state,
                     "code_challenge": Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))), "code_challenge_method": "S256",
                     "access_type": "offline", "prompt": "consent"]
        if picking {
            query["trigger_onepick"] = "true"
            query["mimetypes"] = "application/vnd.google-apps.document"
        }
        url.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return Visit(address: url.url!, state: state, verifier: verifier, redirect: redirect)
    }

    public enum Answer: Equatable, Sendable {
        case granted(code: String, picked: [String])
        case declined
    }

    /// Nil for a request that did not come from this visit, such as the browser asking for an icon.
    public func answer(in path: String, to visit: Visit) -> Answer? {
        let items = URLComponents(string: path)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == visit.state else { return nil }
        guard let code = value("code") else { return .declined }
        let picked = value("picked_file_ids")?.split(separator: ",").map(String.init) ?? []
        return .granted(code: code, picked: picked.filter { $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) } })
    }

    public func access(for code: String, from visit: Visit) async throws -> Access {
        try await token(["grant_type": "authorization_code", "code": code, "code_verifier": visit.verifier, "redirect_uri": visit.redirect], keeping: nil)
    }

    public func renewed(_ access: Access) async throws -> Access {
        try await token(["grant_type": "refresh_token", "refresh_token": access.refreshToken], keeping: access.refreshToken)
    }

    private func token(_ fields: [String: String], keeping refreshToken: String?) async throws -> Access {
        var fields = fields
        fields["client_id"] = client.id
        fields["client_secret"] = client.secret
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        request.httpBody = Data(fields.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: unreserved)!)" }.joined(separator: "&").utf8)
        let (data, response) = try await transport.answer(to: request)
        let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard response.statusCode == 200 else {
            if answer?["error"] as? String == "invalid_grant" { throw CloudError.notConnected(GoogleDocs.name) }
            throw CloudError.refused(answer?["error_description"] as? String ?? "Google answered with error \(response.statusCode).", status: response.statusCode)
        }
        guard let token = answer?["access_token"] as? String, let seconds = answer?["expires_in"] as? Double,
              let refreshToken = answer?["refresh_token"] as? String ?? refreshToken else { throw CloudError.unexpectedAnswer(GoogleDocs.name) }
        return Access(token: token, expires: Date(timeIntervalSinceNow: seconds), refreshToken: refreshToken)
    }

    private static func random() -> String { base64URL(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }) }
    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
    }
}
