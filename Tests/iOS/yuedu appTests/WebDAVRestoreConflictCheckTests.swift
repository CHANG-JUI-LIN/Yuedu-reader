import Foundation
import Network
import os
import Testing
@testable import yuedu_app

/// WebDAV 還原前要比對伺服器上的備份是不是別台裝置較舊的那份。清單讀不到（連線、登入、
/// 伺服器錯誤）以前被當成「沒有清單」，跳過比對直接還原，可能拿舊備份蓋掉這台的資料。
@Suite("WebDAV restore conflict check", .serialized)
@MainActor
struct WebDAVRestoreConflictCheckTests {
    @Test("a manifest that cannot be fetched stops the restore before any file is fetched")
    func unfetchableManifestStopsTheRestore() async throws {
        let server = try await LoopbackHTTPServer { path in path == "/yuedu/manifest.json" ? 500 : 404 }
        defer { server.stop() }
        let manager = WebDAVManager.shared
        let saved = (manager.serverUrl, manager.username, manager.password)
        defer { (manager.serverUrl, manager.username, manager.password) = saved }
        manager.serverUrl = "http://127.0.0.1:\(server.port)"
        manager.username = "test"
        manager.password = "test"

        await #expect(throws: (any Error).self) { try await manager.restore() }

        #expect(server.requestedPaths == ["/yuedu/manifest.json"])
    }
}

/// Answers every GET with the status `status` gives its path, and records the paths.
private final class LoopbackHTTPServer: Sendable {
    private let listener: NWListener
    private let paths = OSAllocatedUnfairLock<[String]>(initialState: [])
    let port: UInt16

    var requestedPaths: [String] { paths.withLock { $0 } }

    init(status: @escaping @Sendable (String) -> Int) async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        let queue = DispatchQueue(label: "LoopbackHTTPServer")
        let paths = paths
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                paths.withLock { $0.append(path) }
                let response = "HTTP/1.1 \(status(path)) Status\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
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
}
