import Foundation
import Network
import os

/// Answers every request with the status and body `respond` gives its method and path, once the
/// whole request is in, and records the paths.
final class PathHTTPServer: Sendable {
    typealias Respond = @Sendable (_ method: String, _ path: String) async -> (status: Int, body: Data)

    private let listener: NWListener
    private let paths = OSAllocatedUnfairLock<[String]>(initialState: [])
    let port: UInt16

    var requestedPaths: [String] { paths.withLock { $0 } }

    init(respond: @escaping Respond) async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        let queue = DispatchQueue(label: "PathHTTPServer")
        let paths = paths
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            Self.receive(on: connection, after: Data()) { method, path in
                paths.withLock { $0.append(path) }
                return await respond(method, path)
            }
        }
        let ready = OSAllocatedUnfairLock(initialState: false)
        port = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard ready.withLock({ let first = !$0; $0 = true; return first }) else { return }
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    guard ready.withLock({ let first = !$0; $0 = true; return first }) else { return }
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        self.listener = listener
    }

    func stop() {
        listener.cancel()
    }

    private static func receive(on connection: NWConnection, after received: Data, respond: @escaping Respond) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1_048_576) { data, _, isComplete, error in
            let request = received + (data ?? Data())
            guard let headerEnd = request.range(of: Data("\r\n\r\n".utf8)) else {
                guard !isComplete, error == nil else { return connection.cancel() }
                return receive(on: connection, after: request, respond: respond)
            }
            let header = String(decoding: request[..<headerEnd.lowerBound], as: UTF8.self)
            let length = header.split(separator: "\r\n")
                .first { $0.lowercased().hasPrefix("content-length:") }
                .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
            guard request.count - headerEnd.upperBound >= length else {
                guard !isComplete, error == nil else { return connection.cancel() }
                return receive(on: connection, after: request, respond: respond)
            }
            let parts = header.split(separator: " ", maxSplits: 2).map(String.init)
            let (method, path) = (parts.first ?? "", parts.dropFirst().first ?? "")
            Task {
                let (status, body) = await respond(method, path)
                let head = "HTTP/1.1 \(status) Status\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }
}
