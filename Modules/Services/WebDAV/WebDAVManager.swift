import Foundation
import Combine
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import os

/// Diagnostic log for WebDAV backup/restore. Watch on device via Console.app
/// (filter subsystem `com.yuedu.app`, category `webdav`). Every HTTP call logs
/// its method, path, and either the status code or the URLError code, so a
/// transport-layer failure (-1005 etc.) is diagnosable without guessing.

// MARK: - WebDAV Error Types

enum WebDAVError: LocalizedError {
    case invalidURL
    case authenticationFailed
    case connectionFailed(Int)
    case noData
    case fileNotFound

    var errorDescription: String? {
        switch self {
        case .invalidURL:           return "伺服器網址格式無效"
        case .authenticationFailed: return "認證失敗，請確認帳號和密碼"
        case .connectionFailed(let code): return "連線失敗（HTTP \(code)）"
        case .noData:               return "伺服器未返回資料"
        case .fileNotFound:         return "雲端找不到備份檔案"
        }
    }
}

// MARK: - Sync Manifest (uploaded to /yuedu/manifest.json with each backup)

struct SyncManifest: Codable {
    var deviceId: String
    var deviceName: String
    var backupDate: Date
    var appVersion: String
}

// MARK: - Conflict Info

struct SyncConflict {
    let remote: SyncManifest
    /// Nil when this device has never synced (auto sync turned on over existing data).
    let localLastSync: Date?
}

// MARK: - WebDAV Manager

@MainActor
final class WebDAVManager: @MainActor ObservableObject {

    static let shared = WebDAVManager()

    // MARK: Settings (persisted to UserDefaults)

    @Published var serverUrl: String {
        didSet { UserDefaults.standard.set(serverUrl, forKey: "webdav_url") }
    }
    @Published var username: String {
        didSet { UserDefaults.standard.set(username, forKey: "webdav_username") }
    }
    @Published var password: String {
        didSet { UserDefaults.standard.set(password, forKey: "webdav_password") }
    }

    // MARK: State

    @Published var isSyncing: Bool = false
    @Published var lastSyncDate: Date? {
        didSet {
            if let date = lastSyncDate {
                UserDefaults.standard.set(date, forKey: "webdav_last_sync")
            }
        }
    }
    @Published var statusMessage: String = ""
    /// Non-nil when a cross-device conflict is detected; the view observes and shows a selection dialog.
    @Published var pendingConflict: SyncConflict?

    // MARK: Private

    /// This device's ID as the manifest records it; `WebDAVAutoSync` tells its own backups apart by it.
    nonisolated static var currentDeviceId: String { deviceId }

    /// Unique per-device ID, shared with the local backup's manifest (`BackupPayload.deviceId`).
    nonisolated private static var deviceId: String { BackupPayload.deviceId }

    /// Bound at launch so a restore can reload the live bookshelf without
    /// requiring an app restart. Mirrors `ICloudSyncManager.bind(bookStore:)`.
    private(set) weak var boundBookStore: BookStore?

    /// Dedicated session for WebDAV. `URLSession.shared` reuses pooled
    /// connections aggressively and surfaces a dropped keep-alive connection as
    /// `URLError.networkConnectionLost` (-1005) — common against jianguoyun and
    /// other WebDAV servers that close idle connections fast. A dedicated
    /// session with `waitsForConnectivity` plus the one-shot transport retry in
    /// `send(_:)` mirrors OkHttp's `retryOnConnectionFailure(true)` (see legado
    /// `HttpHelper.kt`), which is what keeps legado's WebDAV client stable
    /// against the same servers.
    nonisolated private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 300
        config.httpShouldUsePipelining = false
        return URLSession.trusting(config)
    }()

    // MARK: Initialization

    private init() {
        serverUrl    = UserDefaults.standard.string(forKey: "webdav_url") ?? ""
        username     = UserDefaults.standard.string(forKey: "webdav_username") ?? ""
        password     = UserDefaults.standard.string(forKey: "webdav_password") ?? ""
        lastSyncDate = UserDefaults.standard.object(forKey: "webdav_last_sync") as? Date
    }

    /// Bind the live bookshelf so `restore()` can refresh it in place. Call once
    /// at app launch (mirrors the iCloud/Firestore bind in `yuedu_appApp`).
    func bind(bookStore: BookStore) {
        boundBookStore = bookStore
    }

    // MARK: - Transport

    /// Executes a WebDAV request on the dedicated session, retrying **once** on
    /// transient connection-level failures (`networkConnectionLost`, `timedOut`).
    /// This is NOT a fallback for a failing primary path and does NOT retry
    /// business status codes (401/404/5xx are returned as-is). It handles real
    /// TCP keep-alive drops that happen when a server closes an idle connection
    /// that the session has just reused — the same class of failure OkHttp's
    /// `retryOnConnectionFailure(true)` recovers from. Safe to delete once the
    /// WebDAV server in use stops dropping idle keep-alive connections.
    nonisolated private func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await Self.session.data(for: request)
        } catch {
            guard Self.isTransientConnectionError(error) else { throw error }
            AppLogger.sync("retry \(request.httpMethod ?? "GET") \(request.url?.path ?? "") after transient \(String(describing: (error as? URLError)?.code))", level: .notice)
            return try await Self.session.data(for: request)
        }
    }

    nonisolated private static func isTransientConnectionError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        return urlError.code == .networkConnectionLost || urlError.code == .timedOut
    }

    // MARK: - Authentication

    nonisolated private static func authHeader(username: String, password: String) -> String {
        let credentials = "\(username):\(password)"
        let encoded = Data(credentials.utf8).base64EncodedString()
        return "Basic \(encoded)"
    }

    // MARK: - Public Interface

    /// Test WebDAV connection; returns whether successful.
    nonisolated func testConnection() async -> Bool {
        do {
            return try await propfind(path: "/")
        } catch {
            return false
        }
    }

    /// Back up this device's data to WebDAV: the files `BackupPayload` makes, each under
    /// `/yuedu/<name>`, the same files a local backup zips. A file not made yet is skipped; one
    /// that exists and cannot be read aborts the backup, so it never reports a false success.
    ///
    /// The reading setup and the customised look stay out (`includesCustomization: false`):
    /// with their pictures and fonts they run to tens of megabytes, sent on every automatic sync.
    nonisolated func backup() async throws {
        await setSync(true, message: "備份中…")
        defer { Task { @MainActor in self.isSyncing = false } }

        try? await mkcol(path: "/yuedu/")

        let files = try await BackupPayload.collect(includesCustomization: false)
        for name in BackupPayload.FileName.restorable {
            guard let data = files[name] else { continue }
            try await put(data: data, path: Self.remotePath(name))
        }
        // The manifest last: it is what tells another device that a complete, newer backup is there.
        if let manifest = files[BackupPayload.FileName.manifest] {
            try await put(data: manifest, path: Self.remotePath(BackupPayload.FileName.manifest))
        }

        await MainActor.run {
            self.lastSyncDate = Date()
            self.statusMessage = "備份成功"
        }
    }

    nonisolated private static func remotePath(_ name: String) -> String {
        "/yuedu/" + name
    }

    /// Only explicit shelf records, the versions kept beside them (`ReadingBook.versionOf`) and
    /// durable metadata leave this device. The books only read and automatic cache pointers are
    /// never backup data.
    ///
    /// - Parameter readingData: the records off the shelf, where the versions are.
    nonisolated static func bookshelfBackupData(from data: Data, readingData: Data? = nil) throws -> Data {
        let decoder = JSONDecoder()
        let books = try decoder.decode([ReadingBook].self, from: data)
            + (readingData.map { try decoder.decode([ReadingBook].self, from: $0) } ?? [])
        return try JSONEncoder().encode(books.filter { $0.isInBookshelf || $0.versionOf != nil }.map { $0.strippedForSync() })
    }

    /// Download backup from WebDAV and overwrite local data (includes conflict detection).
    /// If a cross-device conflict is detected, sets `pendingConflict` and returns early;
    /// the UI decides whether to proceed.
    nonisolated func restore() async throws {
        try await performRestore(skipConflictCheck: false)
    }

    /// Called after user confirmation: forcefully overwrite local data with the cloud backup.
    nonisolated func resolveConflict(keepRemote: Bool) async throws {
        await MainActor.run { pendingConflict = nil }
        if keepRemote {
            try await performRestore(skipConflictCheck: true)
        }
        // keepRemote == false: keep local, do nothing
    }

    /// The manifest of the backup on the server, or nil when there is none yet. A manifest
    /// that does not decode is thrown, not read as "no backup".
    nonisolated func remoteManifest() async throws -> SyncManifest? {
        guard let data = try await getIfPresent(path: "/yuedu/manifest.json") else { return nil }
        return try JSONDecoder().decode(SyncManifest.self, from: data)
    }

    /// Restore without the cross-device conflict check, for `WebDAVAutoSync`, which has
    /// already compared the server's backup with this device's state. Throws
    /// `LocalEdits.WouldBeLost` when the backup would replace what the reader changed after
    /// `start`.
    nonisolated func restoreAcceptingRemote(unlessEditedSince start: LocalEdits) async throws {
        try await performRestore(skipConflictCheck: true, unlessEditedSince: start)
    }

    // MARK: - Private Restore Implementation

    nonisolated private func performRestore(skipConflictCheck: Bool, unlessEditedSince start: LocalEdits? = nil) async throws {
        await setSync(true, message: "還原中…")
        defer { Task { @MainActor in self.isSyncing = false } }

        // ── Conflict Detection ──────────────────────────────────────────────────────
        if !skipConflictCheck {
            // No manifest is a backup from before the check. Any other failure (the
            // connection, the sign-in, a manifest that does not decode) is thrown: restoring
            // without the check could put an older device's backup over this one's data.
            if let remote = try await remoteManifest() {
                let isOtherDevice = remote.deviceId != Self.deviceId
                // Local has synced before → cloud may be an older backup from another device,
                // potentially overwriting newer local data.
                if isOtherDevice, let localSync = await MainActor.run(body: { self.lastSyncDate }) {
                    await MainActor.run {
                        self.pendingConflict = SyncConflict(remote: remote, localLastSync: localSync)
                        self.statusMessage = "偵測到衝突，請選擇要使用哪個版本"
                    }
                    return
                }
            }
        }

        // ── Perform Restore ─────────────────────────────────────────────────────────
        // Every file `BackupPayload` knows, applied as a local backup is. A backup from an older
        // build lacks the later files, which is all "not found" means here; any other failure
        // (the connection, the sign-in, a file that does not decode) is thrown and shown, not
        // read as "nothing to restore".
        var files: [String: Data] = [:]
        for name in BackupPayload.FileName.restorable {
            files[name] = try await getIfPresent(path: Self.remotePath(name))
        }
        let bookStore = await MainActor.run { boundBookStore }
        try await BackupPayload.apply(files, bookStore: bookStore, unlessEditedSince: start)

        await MainActor.run {
            self.lastSyncDate = Date()
            self.statusMessage = "還原成功"
        }
    }

    // MARK: - Private HTTP Methods

    /// PROPFIND: Check if path exists (HTTP 200 or 207).
    nonisolated private func propfind(path: String) async throws -> Bool {
        var request = try await makeRequest(path: path)
        request.httpMethod = "PROPFIND"
        request.setValue("0", forHTTPHeaderField: "Depth")
        request.setValue("application/xml", forHTTPHeaderField: "Content-Type")

        do {
            let (_, response) = try await send(request)
            guard let http = response as? HTTPURLResponse else { return false }
            AppLogger.sync("PROPFIND \(path) → \(http.statusCode)", level: .notice)
            return http.statusCode == 200 || http.statusCode == 207
        } catch {
            AppLogger.sync("PROPFIND \(path) failed: \(String(describing: (error as? URLError)?.code)) \(error.localizedDescription)", level: .error)
            throw error
        }
    }

    /// MKCOL: Create directory (ignore 405 = already exists).
    nonisolated private func mkcol(path: String) async throws {
        var request = try await makeRequest(path: path)
        request.httpMethod = "MKCOL"

        do {
            let (_, response) = try await send(request)
            guard let http = response as? HTTPURLResponse else { return }
            AppLogger.sync("MKCOL \(path) → \(http.statusCode)", level: .notice)
            if http.statusCode != 201 && http.statusCode != 405 && http.statusCode != 200 {
                throw WebDAVError.connectionFailed(http.statusCode)
            }
        } catch let error as WebDAVError {
            throw error
        } catch {
            AppLogger.sync("MKCOL \(path) failed: \(String(describing: (error as? URLError)?.code)) \(error.localizedDescription)", level: .error)
            throw error
        }
    }

    /// PUT: Upload data to the specified path.
    nonisolated private func put(data: Data, path: String) async throws {
        var request = try await makeRequest(path: path)
        request.httpMethod = "PUT"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.httpBody = data

        do {
            let (_, response) = try await send(request)
            guard let http = response as? HTTPURLResponse else { return }
            AppLogger.sync("PUT \(path) \(data.count)B → \(http.statusCode)", level: .notice)
            if http.statusCode == 401 { throw WebDAVError.authenticationFailed }
            if !(200...299).contains(http.statusCode) {
                throw WebDAVError.connectionFailed(http.statusCode)
            }
        } catch let error as WebDAVError {
            throw error
        } catch {
            AppLogger.sync("PUT \(path) \(data.count)B failed: \(String(describing: (error as? URLError)?.code)) \(error.localizedDescription)", level: .error)
            throw error
        }
    }

    /// GET: Download data from the specified path.
    nonisolated private func get(path: String) async throws -> Data {
        var request = try await makeRequest(path: path)
        request.httpMethod = "GET"

        do {
            let (data, response) = try await send(request)
            guard let http = response as? HTTPURLResponse else { throw WebDAVError.noData }
            AppLogger.sync("GET \(path) → \(http.statusCode) \(data.count)B", level: .notice)
            if http.statusCode == 401 { throw WebDAVError.authenticationFailed }
            if http.statusCode == 404 { throw WebDAVError.fileNotFound }
            if !(200...299).contains(http.statusCode) {
                throw WebDAVError.connectionFailed(http.statusCode)
            }
            return data
        } catch let error as WebDAVError {
            throw error
        } catch {
            AppLogger.sync("GET \(path) failed: \(String(describing: (error as? URLError)?.code)) \(error.localizedDescription)", level: .error)
            throw error
        }
    }

    /// The file at `path`, or nil when the server has none.
    nonisolated private func getIfPresent(path: String) async throws -> Data? {
        do {
            return try await get(path: path)
        } catch WebDAVError.fileNotFound {
            return nil
        }
    }

    // MARK: - Utilities

    /// Reads the settings on the main actor that owns them; the request is still built here,
    /// off the main thread, as before.
    nonisolated private func makeRequest(path: String) async throws -> URLRequest {
        let (serverUrl, username, password) = await MainActor.run { (self.serverUrl, self.username, self.password) }
        let base = serverUrl.hasSuffix("/") ? String(serverUrl.dropLast()) : serverUrl
        guard !base.isEmpty, let url = URL(string: base + path) else {
            throw WebDAVError.invalidURL
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue(Self.authHeader(username: username, password: password), forHTTPHeaderField: "Authorization")
        return request
    }

    @MainActor
    private func setSync(_ syncing: Bool, message: String) {
        isSyncing = syncing
        statusMessage = message
    }
}
