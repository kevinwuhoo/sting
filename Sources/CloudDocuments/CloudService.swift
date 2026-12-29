import Foundation

/// A document as its service has it.
public struct CloudPage: Sendable, Equatable {
    public var id: String
    public var title: String
    public var text: String
    /// Where it opens in a browser.
    public var address: URL?

    public init(id: String, title: String, text: String, address: URL? = nil) {
        (self.id, self.title, self.text, self.address) = (id, title, text, address)
    }
}

/// Somewhere documents live that is not this Mac.
public protocol CloudService: Sendable {
    func load(_ id: String) async throws -> CloudPage
    /// The text of the page that comes back is what was sent. The service may have stored it a little differently.
    func create(title: String, text: String) async throws -> CloudPage
    /// `current` is what the service has now, as `load` just gave it.
    func save(_ text: String, to id: String, over current: String) async throws
}

public enum CloudError: LocalizedError, Equatable {
    /// The access was taken back, ran out, or was never given.
    case notConnected(String)
    case tooLarge(String)
    /// Part of the page did not come along, so saving could lose it.
    case incomplete
    /// The edit would remove something that Markdown only has a placeholder for.
    case removesHiddenContent
    /// What the service said.
    case refused(String, status: Int)
    case unexpectedAnswer(String)

    public var errorDescription: String? {
        switch self {
        case .notConnected(let service): "Sting has no access to \(service)."
        case .tooLarge(let service): "This document is too large for \(service)."
        case .incomplete: "This page is too large to edit in Sting."
        case .removesHiddenContent: "This would delete something that Sting can’t show."
        case .refused(let message, _): message
        case .unexpectedAnswer(let service): "\(service) sent an answer that Sting doesn’t understand."
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .notConnected: "The access may have expired or been removed. Connect again from the File menu."
        case .tooLarge: "Your text is still on this Mac."
        case .incomplete: "Notion sent only the first part of it. Edit it in Notion, or split it into smaller pages."
        case .removesHiddenContent: "Lines that start with <unknown stand for content that Markdown can’t hold. Put them back, or delete them in Notion."
        case .refused, .unexpectedAnswer: nil
        }
    }
}

/// Sends requests. Tests put their own in its place.
public struct Transport: Sendable {
    public var send: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    public init(send: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)) { self.send = send }

    /// Keeps nothing on disk: no cookies, and no cache of anyone's documents.
    public static let network: Transport = {
        let session = URLSession(configuration: .ephemeral)
        return Transport { request in
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (data, response)
        }
    }()

    /// Waits and tries again when the service is busy. It has done nothing then, so that is safe for writing too.
    func answer(to request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        for attempt in 1... {
            let (data, response) = try await send(request)
            guard [429, 529].contains(response.statusCode), attempt < 4 else { return (data, response) }
            let seconds = response.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? Double(attempt)
            try await Task.sleep(for: .seconds(min(max(seconds, 0), 20)))
        }
        fatalError("not reached")
    }
}

extension URLRequest {
    init(_ method: String, _ url: URL, token: String, body: Data? = nil, type: String = "application/json") {
        self.init(url: url)
        httpMethod = method
        httpBody = body
        setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if body != nil { setValue(type, forHTTPHeaderField: "Content-Type") }
    }
}
