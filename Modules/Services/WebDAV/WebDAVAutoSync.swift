import Foundation
import UIKit

/// WebDAV 自動同步 (feedback #217): the manual 備份到雲端 / 從雲端還原 of `WebDAVManager`,
/// run by the app itself.
///
/// - Coming to the foreground (and at launch), a backup another device made after this
///   device last synced is restored.
/// - Going to the background, this device's data is backed up, in background time.
///
/// WebDAV holds one whole-file backup, not mergeable records as iCloud does, so a restore
/// replaces what is here and a backup replaces what is there. Neither runs over changes the
/// other side has not seen: `hasUnsentChanges` is set on every trip to the background and
/// cleared only by a backup that went through, and a backup first checks that no other
/// device has backed up since this one last synced. When both sides changed, auto sync
/// stops (`isPausedByConflict`) and raises `WebDAVManager.pendingConflict`, which
/// `WebDAVSyncView` asks the person to resolve; nothing is overwritten until they do.
@MainActor
final class WebDAVAutoSync {

    static let shared = WebDAVAutoSync()

    private let manager: WebDAVManager
    private let defaults: UserDefaults
    /// The pass in flight; a second trigger while one runs is dropped, not queued.
    private var running: Task<Void, Never>?
    /// True at launch and after each trip to the background: the next `.active` looks at
    /// the server. A return from `.inactive` alone (Control Center, a system alert) does not.
    private var needsPull = true

    private static let unsentChangesKey = "webdav_auto_unsent_changes"
    private static let pausedKey = "webdav_auto_paused_conflict"

    init(manager: WebDAVManager = .shared, defaults: UserDefaults = .standard) {
        self.manager = manager
        self.defaults = defaults
    }

    // MARK: State

    private var isEnabled: Bool {
        GlobalSettings.shared.webDAVAutoSync && !manager.serverUrl.isEmpty
    }

    /// This device may hold changes the server does not have.
    private(set) var hasUnsentChanges: Bool {
        get { defaults.bool(forKey: Self.unsentChangesKey) }
        set { defaults.set(newValue, forKey: Self.unsentChangesKey) }
    }

    /// Both sides changed; auto sync waits for the person's choice. Kept across launches.
    var isPausedByConflict: Bool {
        defaults.bool(forKey: Self.pausedKey)
    }

    private func setPaused(_ paused: Bool) {
        defaults.set(paused, forKey: Self.pausedKey)
    }

    // MARK: App lifecycle

    /// The scene became active. Restores a newer backup from another device, once per
    /// launch or return from the background.
    func sceneBecameActive() {
        guard needsPull else { return }
        needsPull = false
        guard isEnabled else { return }
        start(reason: "foreground") { [self] in await pullIfNewer() }
    }

    /// The scene reached the background. Backs this device up, in background time.
    func sceneEnteredBackground() {
        needsPull = true
        guard isEnabled else { return }
        // Whatever happened in the foreground may not be on the server yet.
        hasUnsentChanges = true
        guard !isPausedByConflict else {
            AppLogger.sync("webdav auto: paused by a conflict; no backup", level: .notice)
            return
        }
        let lease = WebDAVBackgroundTimeLease()
        lease.begin()
        let started = start(reason: "background") { [self] in
            await pushIfSafe()
            lease.end()
        }
        if started {
            lease.work = running
        } else {
            lease.end()
        }
    }

    /// The 自動同步 toggle was turned on: what is here counts as unsent until it reaches the
    /// server, so a backup from another device raises a conflict instead of replacing it.
    func autoSyncTurnedOn() {
        hasUnsentChanges = true
        guard isEnabled else { return }
        start(reason: "toggle-on") { [self] in
            await pullIfNewer()
            guard !isPausedByConflict else { return }
            await pushIfSafe()
        }
    }

    // MARK: Manual actions in WebDAVSyncView

    /// A manual 備份到雲端 went through: the server has this device's data.
    func noteManualBackup() {
        hasUnsentChanges = false
        setPaused(false)
    }

    /// A manual 從雲端還原 went through: this device has the server's data.
    func noteManualRestore() {
        hasUnsentChanges = false
        setPaused(false)
    }

    /// The person chose a side in the conflict dialog. Keeping the cloud restores it; keeping
    /// this device's data uploads it when auto sync is on, so the server stops disagreeing.
    func resolveConflict(keepRemote: Bool) async throws {
        try await manager.resolveConflict(keepRemote: keepRemote)
        if keepRemote {
            hasUnsentChanges = false
            setPaused(false)
            return
        }
        setPaused(false)
        guard isEnabled else { return }
        try await manager.backup()
        hasUnsentChanges = false
    }

    // MARK: Passes

    /// Starts `body` unless a pass or a manual action is already running.
    @discardableResult
    private func start(reason: String, _ body: @escaping @MainActor @Sendable () async -> Void) -> Bool {
        guard running == nil, !manager.isSyncing else {
            AppLogger.sync("webdav auto(\(reason)): another sync is running; skipped", level: .notice)
            return false
        }
        AppLogger.sync("webdav auto(\(reason)): start", level: .notice)
        running = Task { [self] in
            await body()
            running = nil
        }
        return true
    }

    /// The server's backup, when another device made it after this device last synced.
    private func newerRemoteBackup() async throws -> SyncManifest? {
        guard let remote = try await manager.remoteManifest() else { return nil }
        guard remote.deviceId != WebDAVManager.currentDeviceId else { return nil }
        if let last = manager.lastSyncDate, remote.backupDate <= last { return nil }
        return remote
    }

    private func pullIfNewer() async {
        do {
            // Taken before the server is asked: a source added from here on is on no backup.
            let sourcesRevision = BookSourceStore.shared.mutationRevision
            // Only a restore the user asks for replaces a file that cannot be read.
            guard await BookSourceStore.shared.readIfNeeded() else {
                throw BookSourceStore.ImportError.libraryUnreadable
            }
            guard let remote = try await newerRemoteBackup() else {
                AppLogger.sync("webdav auto: nothing newer on the server", level: .notice)
                return
            }
            if hasUnsentChanges || isPausedByConflict {
                raiseConflict(remote)
                return
            }
            do {
                try await manager.restoreAcceptingRemote(sourcesRevision: sourcesRevision)
            } catch is BookSourceStore.ChangedDuringRestore {
                hasUnsentChanges = true
                raiseConflict(remote)
                return
            }
            AppLogger.sync("webdav auto: restored the backup from \(remote.deviceName)", level: .notice)
        } catch {
            if Task.isCancelled { return }
            AppLogger.sync("webdav auto: pull failed: \(error.localizedDescription)", level: .error)
            manager.statusMessage = String(format: localized("自動同步失敗：%@"), error.localizedDescription)
        }
    }

    private func pushIfSafe() async {
        do {
            // A failed look leaves the backup undone: uploading blind could replace a newer
            // backup another device made while this one could not reach the server.
            if let remote = try await newerRemoteBackup() {
                raiseConflict(remote)
                return
            }
            try Task.checkCancellation()
            try await manager.backup()
            hasUnsentChanges = false
        } catch {
            if Task.isCancelled { return }
            AppLogger.sync("webdav auto: backup failed: \(error.localizedDescription)", level: .error)
            manager.statusMessage = String(format: localized("自動同步失敗：%@"), error.localizedDescription)
        }
    }

    private func raiseConflict(_ remote: SyncManifest) {
        AppLogger.sync("webdav auto: both sides changed (server from \(remote.deviceName)); paused", level: .notice)
        setPaused(true)
        manager.pendingConflict = SyncConflict(remote: remote, localLastSync: manager.lastSyncDate)
        manager.statusMessage = localized("自動同步已暫停：雲端與本機都有變更，請選擇要保留的版本")
    }
}

/// Background time for the backup on the way to the background, ended when it finishes; the
/// backup is cancelled when iOS takes the time back. Mirrors `ICloudSyncBackgroundTimeLease`.
@MainActor
private final class WebDAVBackgroundTimeLease {
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    var work: Task<Void, Never>?

    func begin() {
        identifier = UIApplication.shared.beginBackgroundTask(withName: "WebDAV auto sync") { [self] in
            MainActor.assumeIsolated {
                AppLogger.sync("webdav auto(background): background time ran out; cancelling", level: .error)
                work?.cancel()
                end()
            }
        }
        if identifier == .invalid {
            AppLogger.sync("webdav auto(background): no background time granted", level: .notice)
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
