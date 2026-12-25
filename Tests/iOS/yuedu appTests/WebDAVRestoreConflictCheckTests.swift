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
        let server = try await PathHTTPServer { _, path in (path == "/yuedu/manifest.json" ? 500 : 404, Data()) }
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
