import Foundation
import Network

/// Listens on this Mac for the browser to come back from a sign-in. Other computers cannot reach it.
public final class LocalAnswer: Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "sign-in")

    public init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    deinit { listener.cancel() }

    /// `prepare` gets the address to come back to and opens the browser. `read` gets the path of each request until it
    /// makes something of one. Stops when the task is cancelled.
    public func wait<T: Sendable>(prepare: @escaping @Sendable (String) -> Void, read: @escaping @Sendable (String) -> T?) async throws -> T {
        let (answers, answer) = AsyncThrowingStream.makeStream(of: T.self)
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            Self.receive(from: connection, after: Data()) { path in
                let result = path.flatMap(read)
                Self.reply(to: connection, isKnown: result != nil) { if let result { answer.yield(result) } }
            }
        }
        listener.stateUpdateHandler = { [listener] state in
            switch state {
            case .ready: if let port = listener.port { prepare("http://127.0.0.1:\(port.rawValue)") }
            case .failed(let error): answer.finish(throwing: error)
            case .cancelled: answer.finish()
            default: break
            }
        }
        listener.start(queue: queue)
        defer { listener.cancel() }
        for try await result in answers { return result }
        throw CancellationError()
    }

    /// The path in the first line of the request, once the whole head is there.
    private static func receive(from connection: NWConnection, after start: Data, then: @escaping @Sendable (String?) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, isComplete, error in
            let head = start + (data ?? Data())
            if head.range(of: Data("\r\n\r\n".utf8)) != nil {
                let words = String(decoding: head, as: UTF8.self).prefix { $0 != "\r\n" }.split(separator: " ")
                then(words.count == 3 && words[0] == "GET" ? String(words[1]) : nil)
            } else if isComplete || error != nil || head.count > 65_536 {
                connection.cancel()
            } else {
                receive(from: connection, after: head, then: then)
            }
        }
    }

    private static func reply(to connection: NWConnection, isKnown: Bool, then: @escaping @Sendable () -> Void) {
        let page = isKnown ? "<!doctype html><meta charset=utf-8><title>Sting</title><body style='font: 17px system-ui; margin: 4em; color-scheme: light dark'>You can close this page and go back to Sting." : ""
        let head = "HTTP/1.1 \(isKnown ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(page.utf8.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
        connection.send(content: Data((head + page).utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            then()
            connection.cancel()
        })
    }
}
