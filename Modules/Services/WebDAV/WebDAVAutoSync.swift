import Combine
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// WebDAV 自動同步 (feedback #217): the manual 備份到雲端 / 從雲端還原 of `WebDAVManager`,
/// run by the app itself.
///
/// - Coming to the foreground (and at launch), a backup another device made after this
///   device last synced is restored.
/// - Going to the background, this device's data is backed up, in background time.
///
/// WebDAV holds one whole-file backup, not mergeable records as iCloud does, so a restore
/// replaces what is here and a backup replaces what is there. Neither runs over changes the
/// other side has not seen: `hasUnsentChanges` is set as each session begins, since one can end
/// without reaching the background, and cleared only by a backup begun after it; what is
/// changed while a restore downloads is looked for as it is applied (`LocalEdits`); and a backup
/// first checks that no other device has backed up since this one last synced. When both sides
/// changed, auto sync stops (`isPausedByConflict`) and raises `WebDAVManager.pendingConflict`, which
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

    /// Counts the times the app came to the foreground, for a backup to tell whether what it sent
    /// is still all there is.
    private var sessions = 0
    private var isInForeground = false
    private var placeMoves: AnyCancellable?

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

    /// The session a backup begins after, or nil for one begun in the foreground: a change made
    /// while it uploads is not in it, even when it ends in the background.
    private var endedSession: Int? { isInForeground ? nil : sessions }

    /// A backup begun after `session` went through.
    private func noteBackup(after session: Int?) {
        guard let session, session == endedSession else { return }
        hasUnsentChanges = false
    }

    /// Listening goes on in the background after the backup made on the way there.
    private func watchPlaces() {
        guard placeMoves == nil, let store = manager.boundBookStore else { return }
        placeMoves = store.placeMoved.sink { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isInForeground, self.isEnabled, !self.hasUnsentChanges else { return }
                self.hasUnsentChanges = true
            }
        }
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
        isInForeground = true
        sessions += 1
        guard isEnabled else { return }
        // What the sessions before this one left unsent; from here on this one counts.
        let hadUnsentChanges = hasUnsentChanges
        hasUnsentChanges = true
        start(reason: "foreground") { [self] in await pullIfNewer(hadUnsentChanges: hadUnsentChanges) }
    }

    /// The scene reached the background. Backs this device up, in background time.
    func sceneEnteredBackground() {
        needsPull = true
        isInForeground = false
        watchPlaces()
        guard isEnabled else { return }
        // Also here: auto sync may have been turned on during the session.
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
            await pullIfNewer(hadUnsentChanges: true)
            guard !isPausedByConflict else { return }
            await pushIfSafe()
        }
    }

    // MARK: Manual actions in WebDAVSyncView

    /// A manual 備份到雲端 went through: the server has this device's data.
    func noteManualBackup() {
        setPaused(false)
    }

    /// A manual 從雲端還原 went through: this device has the server's data.
    func noteManualRestore() {
        setPaused(false)
    }

    /// The person chose a side in the conflict dialog. Keeping the cloud restores it; keeping
    /// this device's data uploads it when auto sync is on, so the server stops disagreeing.
    func resolveConflict(keepRemote: Bool) async throws {
        try await manager.resolveConflict(keepRemote: keepRemote)
        setPaused(false)
        guard !keepRemote, isEnabled else { return }
        let session = endedSession
        try await manager.backup()
        noteBackup(after: session)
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

    #if DEBUG
    /// Tests only: returns once no pass is running.
    func waitForPass() async { await running?.value }
    #endif

    /// The server's backup, when another device made it after this device last synced.
    private func newerRemoteBackup() async throws -> SyncManifest? {
        guard let remote = try await manager.remoteManifest() else { return nil }
        guard remote.deviceId != WebDAVManager.currentDeviceId else { return nil }
        if let last = manager.lastSyncDate, remote.backupDate <= last { return nil }
        return remote
    }

    private func pullIfNewer(hadUnsentChanges: Bool) async {
        do {
            // Taken before the server is asked: what is changed from here on is on no backup.
            var start = try LocalEdits(bookStore: manager.boundBookStore)
            // Only a restore the user asks for replaces a file that cannot be read.
            guard try await start.finishReading(stores: .shared) else {
                throw BookSourceStore.ImportError.libraryUnreadable
            }
            guard let remote = try await newerRemoteBackup() else {
                AppLogger.sync("webdav auto: nothing newer on the server", level: .notice)
                return
            }
            if hadUnsentChanges || isPausedByConflict {
                raiseConflict(remote)
                return
            }
            do {
                try await manager.restoreAcceptingRemote(unlessEditedSince: start)
            } catch is LocalEdits.WouldBeLost {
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
        let session = endedSession
        do {
            // A failed look leaves the backup undone: uploading blind could replace a newer
            // backup another device made while this one could not reach the server.
            if let remote = try await newerRemoteBackup() {
                raiseConflict(remote)
                return
            }
            try Task.checkCancellation()
            try await manager.backup()
            noteBackup(after: session)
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
    private var identifier: PlatformBackgroundTask.ID = .invalid
    var work: Task<Void, Never>?

    func begin() {
        identifier = PlatformBackgroundTask.begin(withName: "WebDAV auto sync") { [self] in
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
        PlatformBackgroundTask.end(identifier)
        identifier = .invalid
    }
}
