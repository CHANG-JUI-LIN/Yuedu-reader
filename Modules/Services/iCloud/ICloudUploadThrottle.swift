import CloudKit
import Foundation
import os

/// Whether the sync may send anything to CloudKit now, and what CloudKit last said about it.
///
/// Every save goes through `send` and every temporary upload file is written only after
/// `check` passes. Until 3.0.4 nothing remembered a refusal: with a full iCloud, each
/// scene-phase change wrote the whole source library (13–34 MB) to a temporary file for its
/// CKAsset, the save failed with `quotaExceeded`, and the next pass seconds later wrote it
/// again — 11.8 GB in one process (MetricKit disk-write reports on `uploadData`, 3.0.2–3.0.3).
///
/// - A full iCloud holds every upload, for the account and not for one record: from one hour,
///   doubling up to a day while it stays full. A sync the user starts (`liftQuotaHold`) tries
///   again at once, since only the user can free space; nothing in CloudKit reports that.
/// - A refusal that names when to come back (`retryAfterSeconds` on `requestRateLimited`,
///   `serviceUnavailable`, `zoneBusy`) holds uploads until then.
/// - A save that goes through clears the hold.
///
/// Persisted, so a relaunch does not buy another full write.
final class ICloudUploadThrottle: Sendable {
    struct Hold: Codable, Equatable {
        enum Kind: String, Codable {
            case quotaExceeded
            case retryLater
        }

        var kind: Kind
        var until: Date
        /// The length of the last quota hold; the next one doubles it.
        var quotaInterval: TimeInterval
    }

    nonisolated static let firstQuotaInterval: TimeInterval = 60 * 60
    nonisolated static let longestQuotaInterval: TimeInterval = 24 * 60 * 60

    nonisolated static let shared = ICloudUploadThrottle(defaults: .standard)

    /// UserDefaults is thread-safe (Apple's documentation) but not marked `Sendable`.
    nonisolated(unsafe) private let defaults: UserDefaults
    private let key: String
    private let now: @Sendable () -> Date
    private let hold: OSAllocatedUnfairLock<Hold?>

    init(
        defaults: UserDefaults,
        key: String = "icloud_upload_hold",
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.defaults = defaults
        self.key = key
        self.now = now
        var stored: Hold?
        if let data = defaults.data(forKey: key) {
            do {
                stored = try JSONDecoder().decode(Hold.self, from: data)
            } catch {
                AppLogger.sync("⟐ upload hold unreadable, dropped: \(error)", level: .error)
            }
        }
        hold = OSAllocatedUnfairLock(initialState: stored)
    }

    /// The hold now in force; nil when uploads may go.
    var currentHold: Hold? {
        let now = now()
        return hold.withLock { hold in
            guard let current = hold, current.until > now else { return nil }
            return current
        }
    }

    /// Throws while uploads are held; call before writing anything an upload would send.
    func check() throws {
        guard let current = currentHold else { return }
        AppLogger.sync("⟐ upload held (\(current.kind.rawValue)) until \(current.until)", level: .notice)
        throw Self.error(for: current.kind)
    }

    /// One save: refused at once while held; its outcome sets or clears the hold. A refusal
    /// that holds uploads is rethrown as the `ICloudSyncError` the sync status shows.
    func send(_ save: () async throws -> Void) async throws {
        try check()
        do {
            try await save()
        } catch {
            if let kind = record(error) { throw Self.error(for: kind) }
            throw error
        }
        clear()
    }

    /// A sync the user started: the space may have been freed.
    func liftQuotaHold() {
        let changed = hold.withLock { hold -> Bool in
            guard var current = hold, current.kind == .quotaExceeded, current.until > now() else { return false }
            current.until = .distantPast
            hold = current
            return true
        }
        if changed { persist() }
    }

    private func record(_ error: Error) -> Hold.Kind? {
        guard let ckError = error as? CKError else { return nil }
        let now = now()
        let next: Hold?
        switch ckError.code {
        case .quotaExceeded:
            next = hold.withLock { hold in
                // A rate-limit hold carries the last quota interval, 0 when iCloud has not been
                // full yet: doubling that would hold nothing, and every pass would write again.
                let previous = hold?.quotaInterval ?? 0
                let interval = previous > 0
                    ? min(previous * 2, Self.longestQuotaInterval)
                    : Self.firstQuotaInterval
                let held = Hold(kind: .quotaExceeded, until: now.addingTimeInterval(interval), quotaInterval: interval)
                hold = held
                return held
            }
        case .requestRateLimited, .serviceUnavailable, .zoneBusy:
            guard let seconds = ckError.retryAfterSeconds, seconds > 0 else { return nil }
            next = hold.withLock { hold in
                let held = Hold(
                    kind: .retryLater,
                    until: now.addingTimeInterval(seconds),
                    quotaInterval: hold?.quotaInterval ?? 0
                )
                hold = held
                return held
            }
        default:
            return nil
        }
        guard let next else { return nil }
        persist()
        AppLogger.sync("⟐ upload refused (CKError \(ckError.code.rawValue)); uploads held until \(next.until)", level: .error)
        return next.kind
    }

    private func clear() {
        let changed = hold.withLock { hold -> Bool in
            guard hold != nil else { return false }
            hold = nil
            return true
        }
        if changed { persist() }
    }

    private func persist() {
        guard let current = hold.withLock({ $0 }) else {
            defaults.removeObject(forKey: key)
            return
        }
        do {
            defaults.set(try JSONEncoder().encode(current), forKey: key)
        } catch {
            AppLogger.sync("⟐ upload hold not saved: \(error)", level: .error)
        }
    }

    private static func error(for kind: Hold.Kind) -> ICloudSyncError {
        switch kind {
        case .quotaExceeded: .iCloudFull
        case .retryLater: .accountUnavailable(.temporarilyUnavailable)
        }
    }
}
