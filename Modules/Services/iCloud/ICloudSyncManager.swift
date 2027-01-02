import CloudKit
import Combine
import CryptoKit
import Foundation
import os
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Diagnostic log for backup/restore. Watch on device via Console.app
/// (filter subsystem `com.yuedu.app`, category `iCloudSync`).

struct ICloudSyncPayloadFile: Equatable {
    let recordName: String
    let localURL: URL
    /// What the file is called where it is shown, when its file name is not that.
    var name: String? = nil
}

/// One item inside an iCloud data blob. Unlike the old plain `[T]` blob, this
/// carries per-item sync metadata (`updatedAt`, `deleted`) so two devices can
/// last-write-wins merge and propagate deletions (tombstones) instead of one
/// device's whole file overwriting the other. `value` is nil for a tombstone.
struct CloudSyncRecord<T: Codable>: Codable {
    let id: String
    let value: T?
    let updatedAt: Date
    let deleted: Bool
}

private struct CloudSyncDownload<T: Codable> {
    let records: [FirestoreSyncRecord<T>]
    let payloadHash: String?
}

private struct CloudSyncMergeResult<T> {
    let values: [T]
    let uploaded: Bool
    /// The local store holds them: they were applied, or there was nothing to apply.
    let isHeldHere: Bool
}

enum ICloudSyncPayload {
    /// `recordName` is the sync identity and is deliberately unchanged by the move of
    /// these two files out of Documents — a device on an older build syncs the same
    /// records, it just keeps them at the legacy path locally.
    static func defaultFiles(
        bookSourcesFile: URL = StorageLocations.bookSourcesFile,
        booksMetadataFile: URL = StorageLocations.booksMetadataFile,
        libraryDirectory: URL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
    ) -> [ICloudSyncPayloadFile] {
        [
            ICloudSyncPayloadFile(
                recordName: "book_sources",
                localURL: bookSourcesFile
            ),
            ICloudSyncPayloadFile(
                recordName: "books_meta",
                localURL: booksMetadataFile
            ),
            ICloudSyncPayloadFile(
                recordName: "replace_rules",
                localURL: libraryDirectory.appendingPathComponent("replace_rules.json")
            )
        ]
    }
}

enum ICloudSyncError: LocalizedError {
    case accountUnavailable(CKAccountStatus)
    case missingRemoteBackup
    case missingAsset(String)
    /// A sync blob in neither the merge format nor a plain array.
    case unreadableSyncData(String)
    /// CloudKit refused a save because the account's iCloud storage is full
    /// (`ICloudUploadThrottle`).
    case iCloudFull

    var errorDescription: String? {
        switch self {
        case .accountUnavailable(let status):
            switch status {
            case .available:
                return nil
            case .noAccount:
                return localized("此裝置尚未登入 iCloud")
            case .restricted:
                return localized("此裝置的 iCloud 使用受限")
            case .couldNotDetermine:
                return localized("無法確認 iCloud 狀態，請稍後再試")
            case .temporarilyUnavailable:
                return localized("iCloud 暫時無法使用，請稍後再試")
            @unknown default:
                return localized("iCloud 無法使用")
            }
        case .missingRemoteBackup:
            return localized("iCloud 尚未找到可還原的備份")
        case .missingAsset(let name):
            return String(format: localized("iCloud 備份檔案不完整：%@"), name)
        case .unreadableSyncData(let name):
            return String(format: localized("iCloud 上的同步資料無法讀取：%@"), name)
        case .iCloudFull:
            return localized("iCloud 儲存空間已滿，同步已暫停")
        }
    }
}

struct ICloudSyncManifest {
    let deviceId: String
    let deviceName: String
    let backupDate: Date
    let appVersion: String
}

struct ICloudSyncConflict {
    let remote: ICloudSyncManifest
    let localLastSync: Date?
}

enum ICloudSignInSyncAction: Equatable {
    case backup
    case restore
    case waitForUserChoice
}

@MainActor
final class ICloudSyncManager: ObservableObject {
    static let shared = ICloudSyncManager()

    @Published private(set) var isSyncing = false
    @Published private(set) var accountStatus: CKAccountStatus = .couldNotDetermine
    @Published var lastSyncDate: Date? {
        didSet {
            if let lastSyncDate {
                UserDefaults.standard.set(lastSyncDate, forKey: Self.lastSyncKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.lastSyncKey)
            }
        }
    }
    @Published var statusMessage = ""
    @Published var pendingConflict: ICloudSyncConflict?

    nonisolated private static let lastSyncKey = "icloud_last_sync"
    nonisolated private static let deviceIdKey = "icloud_sync_device_id"
    nonisolated private static let manifestRecordName = "sync_manifest"
    nonisolated private static let manifestRecordType = "YueduSyncManifest"
    nonisolated private static let fileRecordType = "YueduSyncFile"
    nonisolated private static let bookFileRecordType = "YueduBookFile"
    nonisolated private static let uploadedBookFilesKey = "icloud_uploaded_book_files"
    /// Fixed id of the one item in the bubble-selection record, so two devices merge the
    /// same item instead of appending duplicates. Also that record's name before the split.
    nonisolated private static let bubbleSelectionRecordID = "comment_bubble_selection"
    nonisolated private static let readerOverlayLayoutRecordID = "reader_overlay_layout"
    /// Fixed id of the one item in the header/footer layout record; also that record's name
    /// before the split. A record of its own rather than a new payload in
    /// `reader_overlay_layout`: a build that predates the bar model still syncs that one,
    /// and would fail to decode a bar layout written into it.
    nonisolated private static let readerBarLayoutRecordID = "reader_bar_layout"
    /// Fixed id of the one item in the 閱讀時螢幕常亮 record.
    nonisolated private static let readerKeepsScreenAwakeRecordID = "reader_keeps_screen_awake"
    nonisolated private static let readerBackgroundPicturePrefix = "readerbg_"
    /// The pictures the reading setup shows are file records named `readerstyle_<asset ID>`.
    nonisolated private static let readerStylePicturePrefix = "readerstyle_"

    // MARK: Merged records
    //
    // `_v2` since 2026-10-05. Devices on builds from before then — App Store 2.0.6 and
    // TestFlight up to build 113 — keep syncing the records without it, and newer builds no
    // longer share those with them. 2.0.6 hashed each item with an encoding whose key order
    // changed on every call, so on every sync it stamped all it held `now`, and its copy won
    // every conflict; and every build before then stored a merge's shadow before applying it,
    // so an apply that did not happen sent tombstones for books that had only arrived
    // (`shadowToCommit`). Shared, the records took books added on a newer device away from
    // it, put an older device's header/footer layout over its own, and kept a book it had
    // let go of twice (reported 2026-10-04). Of the old records, only the books those
    // devices add are still brought over (`adoptBooksAddedByOlderBuilds`).
    nonisolated private static let bookSourcesRecordName = "book_sources_v2"
    nonisolated private static let replaceRulesRecordName = "replace_rules_v2"
    nonisolated private static let bubbleStylesRecordName = "comment_bubble_styles_v2"
    nonisolated private static let bubbleSelectionRecordName = "comment_bubble_selection_v2"
    nonisolated private static let commentCardStylesRecordName = "comment_card_styles_v2"
    /// The saved reading backgrounds, as one merged blob; their pictures are file records
    /// named `readerbg_<hash of the file name>`.
    nonisolated private static let readerBackgroundsRecordName = "reader_backgrounds_v2"
    /// The reading setup, one item per 排版生效範圍 row as last set on a device: the rows
    /// every device wears in one record, and the layout rows in one record per kind of
    /// device, so an iPhone's layout reaches iPhones and an iPad's reaches iPads (FB-244).
    ///
    /// New names since 2026-11-22. Builds up to 3.0.2 (156) keep syncing every row through
    /// `reading_settings_v2` and the header/footer layout through `reader_bar_layout_v2`,
    /// and this build neither reads nor writes those: filtering the layout rows out of the
    /// old record would have read as this device deleting them, and tombstoned them for
    /// the builds still sharing it. What a device wore at the update is what it starts
    /// with — its rows are kept in UserDefaults as they were, each with the `editedAt` it
    /// had, and merge into the new records by that clock.
    nonisolated static func readingSettingsRecordName(
        _ partition: ReadingSettingSyncPartition, kind: ReadingLayoutDeviceKind
    ) -> String {
        switch partition {
        case .shared: return "reading_settings_v3"
        case .layout: return "reading_layout_\(kind.rawValue)_v1"
        }
    }
    nonisolated static func readingSettingsShadowKey(
        _ partition: ReadingSettingSyncPartition, kind: ReadingLayoutDeviceKind
    ) -> String {
        switch partition {
        case .shared: return "icloud_readingSettings_v3"
        case .layout: return "icloud_readingLayout_\(kind.rawValue)_v1"
        }
    }
    /// The header/footer layout is 頁首頁尾's, a layout row: one record per kind of device.
    nonisolated static func readerBarLayoutRecordName(kind: ReadingLayoutDeviceKind) -> String {
        "reader_bar_layout_\(kind.rawValue)_v1"
    }
    nonisolated static func readerBarLayoutShadowKey(kind: ReadingLayoutDeviceKind) -> String {
        "icloud_readerBarLayout_\(kind.rawValue)_v1"
    }
    /// Every record the reading setup's rows are in, for all kinds of device.
    nonisolated private static var readingSettingsRecordNames: [String] {
        [readingSettingsRecordName(.shared, kind: .phone)]
            + ReadingLayoutDeviceKind.allCases.map { readingSettingsRecordName(.layout, kind: $0) }
    }
    nonisolated private static let readerKeepsScreenAwakeRecordName = "reader_keeps_screen_awake_v2"
    nonisolated private static let booksRecordName = "books_meta_v2"
    /// Text readers' saved positions (`ReadingPositionSyncItem`), one item per book.
    nonisolated private static let readingPositionsRecordName = "reading_positions_v1"
    /// 模組: the imported modules' files, what the 模組 page sets on each module, and the
    /// subscribed repositories (2026-11-21; until then a module added on one device was on no
    /// other, and its sections of 探索 and its books there had nothing to serve them).
    nonisolated private static let ruleModulesRecordName = "rule_modules_v1"
    nonisolated private static let ruleModulePreferencesRecordName = "rule_module_preferences_v1"
    nonisolated private static let ruleModuleRepositoriesRecordName = "rule_module_repositories_v1"
    /// 探索's home and the settings that shape it (2026-11-21): each 首頁配置, which one is
    /// shown, 自動補齊's order of places, and 聚合設定.
    nonisolated private static let homeConfigurationsRecordName = "explore_home_configurations_v1"
    nonisolated private static let homeSelectionRecordName = "explore_home_selection_v1"
    nonisolated private static let homeSelectionRecordID = "explore_home_selection"
    nonisolated private static let homeOrderRecordName = "explore_home_order_v1"
    nonisolated private static let homeOrderRecordID = "explore_home_order"
    /// The home's photos: the list of them, and each picture as a file record named for its
    /// bytes, so a photo picked anew is a new record and the old one is never read as it.
    nonisolated private static let homePhotosRecordName = "explore_home_photos_v1"
    nonisolated private static let homePhotoPrefix = "homephoto_"
    nonisolated private static let metadataFillOrderRecordName = "metadata_fill_order_v1"
    nonisolated private static let metadataFillOrderRecordID = "metadata_fill_order"
    nonisolated private static let aggregationSettingsRecordName = "aggregation_settings_v1"
    /// The shelf as builds from before the split sync it.
    nonisolated private static let olderBuildsBooksRecordName = "books_meta"

    /// Every blob `sync()` merges, and every one builds before the split left in the
    /// account, by record name — `deleteRemoteData` removes each, so a new one belongs
    /// here as well. `reader_overlay_layout` is written only by builds from before the bar
    /// layout; `reader_background_choice` only by development builds of 2026-09-29, before
    /// the background joined the rest of the reading setup.
    nonisolated private static let mergedRecordNames = [
        bookSourcesRecordName, replaceRulesRecordName, bubbleStylesRecordName,
        bubbleSelectionRecordName, commentCardStylesRecordName, readerBackgroundsRecordName,
        readerKeepsScreenAwakeRecordName, booksRecordName, readingPositionsRecordName,
        ruleModulesRecordName, ruleModulePreferencesRecordName, ruleModuleRepositoriesRecordName,
        homeConfigurationsRecordName, homeSelectionRecordName, metadataFillOrderRecordName, aggregationSettingsRecordName,
        homeOrderRecordName, homePhotosRecordName,
        "book_sources", "replace_rules", "comment_bubble_styles", bubbleSelectionRecordID,
        "reader_backgrounds", "reading_settings", readerBarLayoutRecordID, olderBuildsBooksRecordName,
        "reader_background_choice", readerOverlayLayoutRecordID,
        // The reading setup and the header/footer layout as builds up to 3.0.2 (156) sync
        // them, every kind of device in one record.
        "reading_settings_v2", "reader_bar_layout_v2",
    ] + readingSettingsRecordNames + ReadingLayoutDeviceKind.allCases.map { readerBarLayoutRecordName(kind: $0) }

    // Local merge shadows (per-id updatedAt/hash/deleted) for the auto-merge sync, new with
    // the `_v2` records: the ones before them say what was in step with the old records.
    nonisolated private static let shadowBooks = "icloud_books_v2"
    nonisolated static let shadowBookSources = "icloud_bookSources_v2"
    /// The library here starts empty though nobody emptied it (`BookSourceStore.onContentsMissing`).
    /// With the synced sources still on record, the next merge would delete them on every device;
    /// without, it brings them back.
    nonisolated static func forgetSyncedBookSources() {
        forgetSyncedBookSources(in: .standard)
    }

    nonisolated static func forgetSyncedBookSources(in defaults: UserDefaults) {
        SyncShadowStore.forgetLiveEntries(shadowBookSources, defaults: defaults)
    }

    /// The user restored a backup holding these files (`BackupPayload.FileName`). What it brought
    /// back is newer than any deletion made before now, though its own date is older: without
    /// this the next merge deletes it again, here and on every device.
    nonisolated static func noteRestored(_ files: some Sequence<String>, at date: Date = Date(), in defaults: UserDefaults = .standard) {
        for file in files {
            for collection in collectionsRestored[file] ?? [] { SyncRestoreDates.set(date, for: collection, defaults: defaults) }
        }
    }

    /// The merged collections each file of a backup replaces. The settings are records always
    /// there, and an appearance or a reading setup comes in as an import, dated by it.
    nonisolated private static let collectionsRestored: [String: [String]] = [
        BackupPayload.FileName.bookSources: [shadowBookSources],
        BackupPayload.FileName.books: [shadowBooks],
        BackupPayload.FileName.replaceRules: [shadowReplaceRules],
        BackupPayload.FileName.modules: [shadowRuleModules, shadowRuleModulePreferences, shadowRuleModuleRepositories],
        BackupPayload.FileName.home: [shadowHomeConfigurations],
        BackupPayload.FileName.homePhotos: [shadowHomePhotos],
        BackupPayload.FileName.exploreSettings: [shadowAggregationSettings],
        BackupPayload.FileName.readingPositions: [shadowReadingPositions],
    ]

    nonisolated private static let shadowReplaceRules = "icloud_replaceRules_v2"
    nonisolated private static let shadowCommentBubbleStyles = "icloud_commentBubbleStyles_v2"
    nonisolated private static let shadowCommentBubbleSelection = "icloud_commentBubbleSelection_v2"
    nonisolated private static let shadowCommentCardStyles = "icloud_commentCardStyles_v2"
    nonisolated private static let shadowReaderKeepsScreenAwake = "icloud_readerKeepsScreenAwake_v2"
    nonisolated private static let shadowReaderBackgrounds = "icloud_readerBackgrounds_v2"
    nonisolated private static let shadowReadingPositions = "icloud_readingPositions_v1"
    nonisolated private static let shadowRuleModules = "icloud_ruleModules_v1"
    nonisolated private static let shadowRuleModulePreferences = "icloud_ruleModulePreferences_v1"
    nonisolated private static let shadowRuleModuleRepositories = "icloud_ruleModuleRepositories_v1"
    nonisolated private static let shadowHomeConfigurations = "icloud_homeConfigurations_v1"
    nonisolated private static let shadowHomeSelection = "icloud_homeSelection_v1"
    nonisolated private static let shadowHomeOrder = "icloud_homeOrder_v1"
    nonisolated private static let shadowHomePhotos = "icloud_homePhotos_v1"
    nonisolated private static let shadowMetadataFillOrder = "icloud_metadataFillOrder_v1"
    nonisolated private static let shadowAggregationSettings = "icloud_aggregationSettings_v1"
    /// What this device synced through `books_meta` before the split: every book it had
    /// there, and every one it deleted. Only read, to tell a book an older build added from
    /// one this device already knew (`adoptBooksAddedByOlderBuilds`).
    nonisolated private static let shadowBooksBeforeSplit = "icloud_books"
    /// `books_meta` as last looked through for books older builds added.
    nonisolated private static let olderBuildsBooksChangeTagKey = "icloud_older_builds_books_change_tag"

    /// Bound at launch so the merge sync can read/write the live bookshelf.
    /// `BookStore` is not a singleton (created in the app entry point).
    private weak var boundBookStore: BookStore?

    private enum Field {
        static let asset = "asset"
        static let appVersion = "appVersion"
        static let backupDate = "backupDate"
        static let deviceId = "deviceId"
        static let deviceName = "deviceName"
        static let filename = "filename"
        static let name = "name"
        static let updatedAt = "updatedAt"
    }

    /// Nil in a build not signed for CloudKit: its account counts as unavailable, and every sync
    /// stops there (`ensureAccountAvailable`).
    private let container: CKContainer?
    nonisolated private var database: CKDatabase {
        get throws {
            guard let container else { throw ICloudSyncError.accountUnavailable(.couldNotDetermine) }
            return container.privateCloudDatabase
        }
    }
    nonisolated private let uploadThrottle = ICloudUploadThrottle.shared

    nonisolated private static var deviceId: String {
        if let id = UserDefaults.standard.string(forKey: deviceIdKey) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: deviceIdKey)
        return id
    }

    private init() {
        container = ICloudContainer.isSignedFor ? CKContainer(identifier: ICloudContainer.identifier) : nil
        lastSyncDate = UserDefaults.standard.object(forKey: Self.lastSyncKey) as? Date
    }

    nonisolated static func signInAction(
        remoteManifest: ICloudSyncManifest?,
        hasLocalData: Bool,
        currentDeviceId: String
    ) -> ICloudSignInSyncAction {
        guard let remoteManifest else { return .backup }
        guard remoteManifest.deviceId != currentDeviceId else { return .backup }
        return hasLocalData ? .waitForUserChoice : .restore
    }

    nonisolated func refreshAccountStatus() async -> CKAccountStatus {
        let status = await fetchAccountStatus()
        await MainActor.run {
            accountStatus = status
        }
        return status
    }

    nonisolated func syncAfterSignIn() {
        Task {
            do {
                try await performSignInSync()
            } catch {
                await MainActor.run {
                    statusMessage = error.localizedDescription
                }
            }
        }
    }

    /// Bind the live bookshelf so `sync()` can merge it. Call once at app launch.
    func bind(bookStore: BookStore) {
        boundBookStore = bookStore
    }

    // MARK: - Auto + smart-merge sync

    /// Seamless, mergeable iCloud sync. Pulls the cloud copy, merges it with this
    /// device (last-write-wins per item + tombstones, reusing `FirestoreSyncMerge`),
    /// writes the result back locally and to the cloud, then syncs the book files
    /// (EPUB/cover). Safe to call automatically (launch/foreground/background) and
    /// manually; concurrent calls are coalesced (`joinOrStartSync`). Unlike the old
    /// backup/restore it never blindly overwrites either side, so no conflict prompt
    /// is needed.
    ///
    /// Returns when the passes it joined or started are done, and throws what the last of
    /// them threw. Cancelling a caller cancels the passes it waits on: the only caller that
    /// cancels is the trip to the background (`syncOnTheWayToTheBackground`), whose time
    /// is up for every caller at once.
    nonisolated func sync(reason: String = "manual") async throws {
        try await ensureAccountAvailable()
        // Only the user can free iCloud space, and nothing in CloudKit says when they have:
        // a sync they start tries again at once (`ICloudUploadThrottle`).
        if Self.userStartedSyncReasons.contains(reason) { uploadThrottle.liftQuotaHold() }
        let passes = await onMain("sync.join") { self.joinOrStartSync(reason: reason) }
        guard let passes else { return }
        try await withTaskCancellationHandler {
            try await passes.value
        } onCancel: {
            passes.cancel()
        }
    }

    /// The sync passes now running (`runSyncPasses`); nil when none is.
    @MainActor private var runningSync: Task<Void, Error>?
    /// The reason of the last call that arrived while `runningSync` ran. Such a call is
    /// answered by one more pass after the running one: that pass may already have read
    /// the shelf before the call's reason to sync existed — a page read during the
    /// foreground pass, then a trip to the background whose sync returned at once and left
    /// that page unsent until the next launch.
    @MainActor private var reasonRequestedDuringSync: String?

    /// The `sync(reason:)` reasons that come from the user's own tap in iCloud 同步.
    nonisolated static let userStartedSyncReasons: Set<String> = ["manual", "toggle-on"]

    /// The passes a `sync(reason:)` call waits on. Until 2026-10-18 a call that found a sync
    /// running returned at once — so the background trip's background task (see
    /// `syncOnTheWayToTheBackground`) would have ended while the pass it found was still
    /// uploading, and nothing it was meant to send was sent by it. Nil while a backup, a
    /// restore or the deletion of the cloud data holds `isSyncing`; none of them may overlap
    /// a sync, and a sync then is skipped as it always was.
    @MainActor private func joinOrStartSync(reason: String) -> Task<Void, Error>? {
        if let runningSync {
            reasonRequestedDuringSync = reason
            AppLogger.sync("sync(\(reason)): a sync is running; joins it, with one more pass after it", level: .notice)
            return runningSync
        }
        if isSyncing {
            AppLogger.sync("sync(\(reason)): skipped, another iCloud operation is running", level: .notice)
            return nil
        }
        isSyncing = true
        statusMessage = localized("iCloud 同步中…")
        let passes = Task { try await self.runSyncPasses(firstReason: reason) }
        runningSync = passes
        return passes
    }

    /// One pass, then one more for as long as calls arrive during the last. Clears the
    /// running state in the same main-actor turn that finds no further request, so a call
    /// either joins these passes or starts new ones — none is dropped in between.
    nonisolated private func runSyncPasses(firstReason: String) async throws {
        var reason = firstReason
        while true {
            var failure: Error?
            do {
                try await performSyncPass(reason: reason)
            } catch {
                failure = error
            }
            let stopped = Task.isCancelled || failure is CancellationError
            let next: String? = await onMain("sync.passEnd") {
                if !stopped, let requested = reasonRequestedDuringSync {
                    reasonRequestedDuringSync = nil
                    statusMessage = localized("iCloud 同步中…")
                    return requested
                }
                reasonRequestedDuringSync = nil
                runningSync = nil
                isSyncing = false
                return nil
            }
            guard let next else {
                if let failure { throw failure }
                return
            }
            reason = next
        }
    }

    /// The sync a trip to the background starts, held open by a background task.
    ///
    /// It ran in a plain task until 2026-10-18 (feedback #6: read to 15% on an iPhone, the
    /// iPad opened chapter 1). iOS suspends an app seconds after it leaves the screen, and
    /// the shelf — where reading progress travels — is step 5, after every source, rule and
    /// setting: with a large source library the pass was suspended before it got there, and
    /// the progress just read stayed on the device. The background task ends when the sync
    /// does, or when iOS takes the time back; then the sync is cancelled and stops before
    /// its next step (`performSyncPass`).
    @MainActor
    func syncOnTheWayToTheBackground() {
        let lease = ICloudSyncBackgroundTimeLease()
        lease.begin()
        // Set in the same main-actor turn as `begin()`, so the expiration handler, which iOS
        // runs on the main thread, always finds it.
        lease.work = Task {
            do {
                try await self.sync(reason: "background")
            } catch {
                AppLogger.sync("sync(background) ended: \(error.localizedDescription)", level: .notice)
            }
            lease.end()
        }
    }

    /// A main-actor hop of a sync pass, timed: a main-thread stall during one names it
    /// (`MainThreadMonitor`). Until 3.0.0 (140) most of these hops were bare, so a stall
    /// right after `iCloud sync start` read "no instrumented span" and could not say
    /// whether the sync was the cause.
    nonisolated private func onMain<T: Sendable>(
        _ stage: String,
        _ detail: String = "",
        _ body: @MainActor @Sendable () throws -> T
    ) async rethrows -> T {
        try await MainActor.run { try SourcePerfTrace.span(stage, detail, thresholdMs: 5) { try body() } }
    }

    nonisolated private func performSyncPass(reason: String) async throws {
        CrashContext.setKey("icloud_syncing", true)
        CrashContext.breadcrumb("iCloud sync start: \(reason)")
        defer { CrashContext.setKey("icloud_syncing", false) }

        AppLogger.sync("sync(\(reason)): start", level: .notice)
        do {
            // 1. Book sources (singleton store). A launch sync runs before the library file is
            // read; the snapshot waits for that read without holding the main thread.
            var changedRemote = false
            var sourceCount = 0
            var sourceError: Error?
            var sourceSnapshot: (sources: [BookSource], mutationRevision: Int, readAt: Date)?
            do {
                sourceSnapshot = try await BookSourceStore.shared.loadedSnapshot()
            } catch {
                // Left out before the merge, not refused at the apply: the merge uploads first,
                // and every source it did not see here would go up as deleted.
                sourceError = error
                AppLogger.sync("⟐ sync(\(reason)): book sources left out, their file cannot be read or written", error: error)
            }
            if let (localSources, sourceMutationRevision, sourcesReadAt) = sourceSnapshot {
                let sourceMerge = try await mergeType(
                    recordName: Self.bookSourcesRecordName,
                    shadowKey: Self.shadowBookSources,
                    local: localSources,
                    id: { $0.id.uuidString },
                    hash: { Self.stableHash($0) },
                    fallbackUpdatedAt: { Date(timeIntervalSince1970: TimeInterval(max($0.lastUpdateTime, 0)) / 1000) },
                    kept: BookSourceStore.normalized,
                    keptIsUploaded: true,
                    localReadAt: sourcesReadAt,
                    applyLocally: { merged in
                        // The network merge can outlive a user deletion. Only apply its result when
                        // the store still has the exact snapshot that was merged; otherwise the
                        // deletion remains local and the next sync can publish its tombstone.
                        // Applied, and so recorded as synced, only once they are in the file: a
                        // source on record and not in the file is, on the next launch, one
                        // deleted here.
                        do {
                            return try await BookSourceStore.shared.replaceSourcesFromSync(
                                merged,
                                expectedMutationRevision: sourceMutationRevision
                            )
                        } catch {
                            sourceError = error
                            return false
                        }
                    }
                )
                changedRemote = sourceMerge.uploaded
                sourceCount = sourceMerge.values.count
                // Before the shelf, whose books follow them. An applied merge was noted as it was
                // applied; one not applied is not what the library here follows.
                if sourceMerge.isHeldHere {
                    let mergedSources = sourceMerge.values
                    await onMain("sync.note.movedSources") {
                        BookSourceStore.shared.noteMovedIDs(of: mergedSources, expectedMutationRevision: sourceMutationRevision)
                    }
                }
            }

            // Each step starts only while the pass is wanted: when the background time runs
            // out (`syncOnTheWayToTheBackground`) it stops between steps, each of which has
            // committed its shadow only after its values were applied (`shadowToCommit`),
            // so a stop leaves what a failed upload leaves — the next sync does the rest.
            try Task.checkCancellation()
            // 2. Replace rules (singleton store).
            let (localRules, rulesRevision) = await onMain("sync.read.rules") {
                (ReplaceRuleStore.shared.rules, ReplaceRuleStore.shared.revision)
            }
            let ruleMerge = try await mergeType(
                recordName: Self.replaceRulesRecordName,
                shadowKey: Self.shadowReplaceRules,
                local: localRules,
                id: { $0.id },
                hash: { Self.stableHash($0) },
                fallbackUpdatedAt: { _ in Date.distantPast },
                applyLocally: { merged in
                    // Refused when a rule was changed, or a backup restored, during the round trip.
                    await onMain("sync.apply.rules", "count=\(merged.count)") {
                        guard ReplaceRuleStore.shared.revision == rulesRevision else { return false }
                        ReplaceRuleStore.shared.replaceRulesFromSync(merged)
                        return true
                    }
                }
            )
            changedRemote = changedRemote || ruleMerge.uploaded

            try Task.checkCancellation()
            // 3. Custom comment-bubble styles + selection (singleton settings).
            //    Styles merge per-item (last-write-wins on their stamped
            //    `updatedAt`); the selection rides as ONE always-present record
            //    whose merge clock only advances on user selection changes.
            //    "Cleared" is a value (selectedCustomStyleID nil), never an empty
            //    local array: an empty array would let mergeType's local-deletion
            //    loop tombstone the constant-id record with `now`, killing a
            //    valid newer selection picked on another device.
            let (localBubbleStyles, bubbleSelectionClock) = await onMain("sync.read.bubbleStyles") {
                let settings = GlobalSettings.shared
                return (settings.commentBubbleCustomStyles, settings.commentBubbleSelectionSyncClock)
            }
            let bubbleStyleMerge = try await mergeType(
                recordName: Self.bubbleStylesRecordName,
                shadowKey: Self.shadowCommentBubbleStyles,
                local: localBubbleStyles,
                id: { $0.id.uuidString },
                hash: { Self.stableHash($0) },
                fallbackUpdatedAt: { $0.updatedAt ?? .distantPast },
                applyLocally: { merged in
                    await onMain("sync.apply.bubbleStyles", "count=\(merged.count)") { GlobalSettings.shared.applyCommentBubbleSync(styles: merged) }
                    return true
                }
            )
            changedRemote = changedRemote || bubbleStyleMerge.uploaded
            // Snapshot the selection AFTER applying merged styles: a style
            // removed by sync may clear the local selection (invariant cleanup),
            // which must ride this same pass as the nil value.
            let localBubbleSelectionID = await onMain("sync.read.bubbleSelection") {
                GlobalSettings.shared.commentBubbleSelectedCustomStyleID
            }
            let bubbleSelection = ReaderCommentBubbleSyncSelection(
                selectedCustomStyleID: localBubbleSelectionID,
                modifiedAt: bubbleSelectionClock
            )
            let bubbleSelectionMerge = try await mergeType(
                recordName: Self.bubbleSelectionRecordName,
                shadowKey: Self.shadowCommentBubbleSelection,
                local: [bubbleSelection],
                id: { _ in Self.bubbleSelectionRecordID },
                hash: { Self.stableHash($0) },
                fallbackUpdatedAt: { $0.modifiedAt ?? .distantPast },
                applyLocally: { merged in
                    let mergedSelection = merged.first?.selectedCustomStyleID
                    await onMain("sync.apply.bubbleSelection") { GlobalSettings.shared.applyCommentBubbleSync(selection: mergedSelection) }
                    return true
                }
            )
            changedRemote = changedRemote || bubbleSelectionMerge.uploaded
            // 3a. Card templates (本章說／作者說／神評論), per template like the bubble
            //     styles. Which one each kind wears rides the reading setup (3c).
            let localCardStyles = await onMain("sync.read.cardStyles") { GlobalSettings.shared.commentCardCustomStyles }
            let cardStyleMerge = try await mergeType(
                recordName: Self.commentCardStylesRecordName,
                shadowKey: Self.shadowCommentCardStyles,
                local: localCardStyles,
                id: { $0.id.uuidString },
                hash: { Self.stableHash($0) },
                fallbackUpdatedAt: { $0.updatedAt ?? .distantPast },
                applyLocally: { merged in
                    await onMain("sync.apply.cardStyles", "count=\(merged.count)") { GlobalSettings.shared.applyCommentCardStylesSync(merged) }
                    return true
                }
            )
            changedRemote = changedRemote || cardStyleMerge.uploaded

            try Task.checkCancellation()
            // 3b. Saved reading backgrounds (singleton settings). Per background,
            //     last-write-wins on their stamped `updatedAt`, like the bubble styles;
            //     the pictures they show follow as files, under the name each background
            //     knows them by.
            let localBackgrounds = await onMain("sync.read.backgrounds") { GlobalSettings.shared.readerCustomBackgrounds }
            let backgroundMerge = try await mergeType(
                recordName: Self.readerBackgroundsRecordName,
                shadowKey: Self.shadowReaderBackgrounds,
                local: localBackgrounds,
                id: { $0.id.uuidString },
                hash: { Self.stableHash($0) },
                fallbackUpdatedAt: { $0.updatedAt ?? .distantPast },
                applyLocally: { merged in
                    await onMain("sync.apply.backgrounds", "count=\(merged.count)") { GlobalSettings.shared.applyReaderCustomBackgroundsSync(merged) }
                    return true
                }
            )
            changedRemote = changedRemote || backgroundMerge.uploaded
            let backgroundPictures = Self.readerBackgroundPicturePayloads(backgroundMerge.values)
            var uploadedPictures = 0
            for picture in backgroundPictures {
                if try await uploadBookFileIfNeeded(picture) { uploadedPictures += 1 }
            }
            changedRemote = changedRemote || uploadedPictures > 0
            if !(try await downloadMissingFiles(backgroundPictures)).isEmpty {
                // A background already worn gets its picture only now; nothing it names
                // changed, so the reader has to be told to look again.
                await onMain("sync.apply.backgroundPictures") { GlobalSettings.shared.readerBackgroundPicturesDidArrive() }
            }

            try Task.checkCancellation()
            // 3c. The reading setup: one item per 排版生效範圍 row, last-write-wins on
            //     when the row was set — so a font size set here and a line height set
            //     there both survive. After 3b, so a background it names is in the list.
            //     Each item is the snapshot taken when the row was set: switching themes
            //     changes none of them, and only a new setting reads as a local edit.
            //     Two records, merged the same way: the rows every device wears, and the
            //     layout rows of this kind of device (FB-244).
            let (localReadingSettings, layoutKind) = await onMain("sync.read.readingSettings") {
                (GlobalSettings.shared.readingSettingSyncRecords, ReadingLayoutDeviceKind.current)
            }
            var mergedReadingSettings: [ReadingSettingSyncRecord] = []
            for partition in ReadingSettingSyncPartition.allCases {
                let merge = try await mergeType(
                    recordName: Self.readingSettingsRecordName(partition, kind: layoutKind),
                    shadowKey: Self.readingSettingsShadowKey(partition, kind: layoutKind),
                    local: localReadingSettings.filter { partition.holds($0.item) },
                    id: { $0.item },
                    hash: { Self.stableHash($0) },
                    fallbackUpdatedAt: { $0.editedAt },
                    // A row this build cannot name counts as shared here (`holds`), so a
                    // layout record holding one — a newer build's new layout row — would
                    // be written back without it and the row sent to every kind of
                    // device through the shared record.
                    leavesAlone: partition == .layout
                        ? { rows in rows.contains { ReadingSettingsScopeItem(rawValue: $0.item) == nil } }
                        : nil,
                    applyLocally: { merged in
                        await onMain("sync.apply.readingSettings", "set=\(partition.rawValue) count=\(merged.count)") {
                            GlobalSettings.shared.applyReadingSettingsSync(merged, in: partition)
                        }
                        return true
                    }
                )
                changedRemote = changedRemote || merge.uploaded
                mergedReadingSettings += merge.values
            }

            try Task.checkCancellation()
            // 3d. The pictures the reading setup shows — 正則高亮's frames, 對話氣泡's skins,
            //     a chapter title's art — follow as files, as the backgrounds' do in 3b. 3c
            //     carries only the settings, which name each picture by its ID in the style
            //     asset store, so a highlight pack imported on one device painted nothing on
            //     the others and its frame editor spun forever (2026-10-15).
            //     A failure here is held until the end rather than ending the pass: these
            //     pictures are decoration, and the shelf and reading progress after them must
            //     not wait on them. On 2026-10-18 the production schema had no
            //     `YueduBookFile.name`, every upload here was refused, and no device synced its
            //     shelf or progress at all. The error still fails the sync and is shown; only
            //     the steps after it are no longer hostage to it. This stays as long as a
            //     picture-only step sits ahead of the shelf; moving 3d after step 6 would make
            //     it unnecessary.
            var stylePictureError: Error?
            do {
                let stylePictures = Self.readerStylePictureSync(
                    referencedBy: mergedReadingSettings,
                    stored: await ReaderStyleAssetStore.shared.assets()
                )
                var uploadedStylePictures = 0
                for asset in stylePictures.send {
                    let localURL = try await ReaderStyleAssetStore.shared.imageFileURL(for: asset.id)
                    let file = ICloudSyncPayloadFile(
                        recordName: Self.readerStylePictureRecordName(asset.id),
                        localURL: localURL,
                        name: asset.name
                    )
                    if try await uploadBookFileIfNeeded(file) { uploadedStylePictures += 1 }
                }
                changedRemote = changedRemote || uploadedStylePictures > 0
                try await downloadReaderStylePictures(stylePictures.fetch)
            } catch {
                AppLogger.sync("sync(\(reason)): style pictures failed, continuing with the shelf: \(error.localizedDescription)", level: .error)
                stylePictureError = error
            }

            try Task.checkCancellation()
            // 4. Reader header/footer layout (singleton setting). Same shape as
            //    the bubble selection above: ONE always-present record under a
            //    constant id, whose merge clock advances only on a real user
            //    edit — never when a sync applies a remote layout, which would
            //    make both devices claim to be newest on every pass.
            //    One record per kind of device, as the layout rows of 3c have (FB-244).
            let (localBarLayout, barLayoutClock) = await onMain("sync.read.barLayout") {
                let settings = GlobalSettings.shared
                return (settings.readerBarLayout, settings.readerBarLayoutSyncClock)
            }
            let barLayoutMerge = try await mergeType(
                recordName: Self.readerBarLayoutRecordName(kind: layoutKind),
                shadowKey: Self.readerBarLayoutShadowKey(kind: layoutKind),
                local: [
                    ReaderBarLayoutSyncRecord(
                        layout: localBarLayout,
                        modifiedAt: barLayoutClock
                    )
                ],
                id: { _ in Self.readerBarLayoutRecordID },
                hash: { Self.stableHash($0) },
                fallbackUpdatedAt: { $0.modifiedAt ?? .distantPast },
                applyLocally: { merged in
                    guard let record = merged.first else { return true }
                    return await onMain("sync.apply.barLayout") {
                        GlobalSettings.shared.applyReaderBarLayoutFromSync(
                            record.layout,
                            modifiedAt: record.modifiedAt
                        )
                    }
                }
            )
            changedRemote = changedRemote || barLayoutMerge.uploaded

            try Task.checkCancellation()
            // 4a. 閱讀時螢幕常亮 (singleton setting), shaped like the bar layout: one
            //     always-present record whose clock advances only when a user flips the
            //     switch, and a synced value brings the winner's clock with it.
            let (localKeepsScreenAwake, keepsScreenAwakeClock) = await onMain("sync.read.keepsScreenAwake") {
                let settings = GlobalSettings.shared
                return (settings.readerKeepsScreenAwake, settings.readerKeepsScreenAwakeSyncClock)
            }
            let keepsScreenAwakeMerge = try await mergeType(
                recordName: Self.readerKeepsScreenAwakeRecordName,
                shadowKey: Self.shadowReaderKeepsScreenAwake,
                local: [
                    ReaderKeepsScreenAwakeSyncRecord(
                        keepsScreenAwake: localKeepsScreenAwake,
                        modifiedAt: keepsScreenAwakeClock
                    )
                ],
                id: { _ in Self.readerKeepsScreenAwakeRecordID },
                hash: { Self.stableHash($0) },
                fallbackUpdatedAt: { $0.modifiedAt ?? .distantPast },
                applyLocally: { merged in
                    guard let record = merged.first else { return true }
                    await onMain("sync.apply.keepsScreenAwake") {
                        GlobalSettings.shared.applyReaderKeepsScreenAwakeFromSync(record)
                    }
                    return true
                }
            )
            changedRemote = changedRemote || keepsScreenAwakeMerge.uploaded

            try Task.checkCancellation()
            // 5. Bookshelf (bound store). Progress lives in each book's
            //    lastOpenedDate, so newest-wins handles reading-progress merges too.
            if let store = await boundBookStore {
                await onMain("sync.move.readBooks") { store.moveUnsyncedBooksToCurrentSources() }
                // Books added on devices still on a build from before the split. Not on the
                // way to the background, where an older build's shelf — 100 MB and more with
                // its tables of contents — has no business being downloaded. The look is
                // logged and left when it fails: the shelf here still syncs.
                if reason != "background" {
                    do {
                        try await adoptBooksAddedByOlderBuilds(into: store)
                    } catch {
                        AppLogger.sync("⟐ books from older builds not looked through: \(error.localizedDescription)", level: .error)
                    }
                }
                // Without the table of contents: each device keeps its own (`BookChapterStore`),
                // and uploading it made this blob 138 MB for a 110-book shelf, sent on every
                // trip to the background.
                // Main-thread hops of a sync are spans: a stall during one names it instead
                // of "no instrumented span" (the field's background stalls, 3.0.0 (129)).
                let (heldBooks, bookMutationRevision) = await MainActor.run {
                    SourcePerfTrace.span("sync.read.books", thresholdMs: 5) {
                        (store.syncedBooks.map { $0.withoutTableOfContents() }, store.mutationRevision)
                    }
                }
                BookSyncHashMigration.runOnce(
                    shadowKey: Self.shadowBooks,
                    local: heldBooks,
                    oldHash: { Self.stableHash(BookSyncHashMigration.legacyHashedBook($0)) },
                    newHash: { Self.syncHash($0) }
                )
                // What this device keeps for itself stays out of the upload as it stays out of
                // the hash; `snapshotForSync` puts it back on whatever the merge applies.
                let localBooks = heldBooks.map { $0.strippedForSync() }
                let bookMerge = try await mergeType(
                    recordName: Self.booksRecordName,
                    shadowKey: Self.shadowBooks,
                    local: localBooks,
                    id: { $0.id.uuidString },
                    hash: { Self.syncHash($0) },
                    fallbackUpdatedAt: { $0.lastOpenedDate ?? $0.addedDate },
                    // Not edited on the shelf before the merge: each book would pass for an edit
                    // made here, and win over one made on another device.
                    kept: { $0.map { $0.underCurrentSourceID(in: .shared) } },
                    keptIsUploaded: true,
                    applyLocally: { merged in
                        // Refused while the shelf is not the one merged: a page turn or a
                        // narrated paragraph during the round trip moves it.
                        guard let snapshot = await MainActor.run(body: {
                            SourcePerfTrace.span("sync.snapshot.books", "count=\(merged.count)", thresholdMs: 5) {
                                store.snapshotForSync(merged, expectedMutationRevision: bookMutationRevision)
                            }
                        }) else { return false }
                        let prepared = try await BookStore.encodeSyncSnapshot(snapshot)
                        return await MainActor.run {
                            SourcePerfTrace.span("sync.apply.books", "count=\(merged.count)") {
                                store.applySyncSnapshot(prepared)
                            }
                        }
                    }
                )
                changedRemote = changedRemote || bookMerge.uploaded

                try Task.checkCancellation()
                // 5b. Text readers' positions. They restore only from the position store
                //     (`ReaderNavigator.restore()`), which nothing synced since Firestore stopped
                //     carrying data: a book read to 15% on one device showed 15% on the other's
                //     shelf and opened at its first chapter (feedback #6). After the shelf, so a
                //     book new here is held before its position arrives.
                let positionMerge = try await mergeReadingPositions()
                changedRemote = changedRemote || positionMerge.uploaded
            }

            try Task.checkCancellation()
            // 5c. 模組. Outside the shelf's block: they are not the shelf's. A failure is held
            //     until the end, as the style pictures' is in 3d and for its reason — the book
            //     files after this must not wait on a module folder that cannot be read. The
            //     error still fails the sync and is shown. Unneeded once this sits after step 6.
            var moduleError: Error?
            do {
                changedRemote = try await mergeRuleModules() || changedRemote
            } catch {
                if Task.isCancelled { throw error }
                AppLogger.sync("sync(\(reason)): modules failed, continuing with the book files: \(error.localizedDescription)", level: .error)
                moduleError = error
            }

            try Task.checkCancellation()
            // 5d. 探索's home and its settings, after the modules their sections draw from.
            //     Held as 5c is, and for its reason.
            var homeError: Error?
            do {
                changedRemote = try await mergeExploreHome() || changedRemote
            } catch {
                if Task.isCancelled { throw error }
                AppLogger.sync("sync(\(reason)): the explore home failed, continuing with the book files: \(error.localizedDescription)", level: .error)
                homeError = error
            }

            try Task.checkCancellation()
            // 6. Binary book files (EPUB/TXT content + cover images).
            //    Each way is held as 5c is: a file that cannot go up (a full iCloud) must not keep
            //    the ones this device lacks from coming down.
            var bookFileError: Error?
            var uploadedBookFileCount = 0
            do {
                uploadedBookFileCount = try await uploadBookFiles()
            } catch {
                if Task.isCancelled { throw error }
                AppLogger.sync("sync(\(reason)): book files could not all be uploaded, continuing with the downloads", error: error)
                bookFileError = error
            }
            changedRemote = changedRemote || uploadedBookFileCount > 0
            try Task.checkCancellation()
            do {
                try await downloadMissingBookFiles()
            } catch {
                if Task.isCancelled { throw error }
                AppLogger.sync("sync(\(reason)): book files could not all be downloaded", error: error)
                bookFileError = bookFileError ?? error
            }
            // A cover the cloud does not have either — the other device had not uploaded it — comes
            // from the book's own address or file, as at launch. Not waited for: a source's site can
            // be slow. Not on the way to the background, whose time is the sync's.
            if reason != "background", let store = await boundBookStore {
                Task(priority: .utility) { await store.restoreCoversSyncLeftMissing() }
            }

            try Task.checkCancellation()
            // 7. Manifest + timestamp.
            let date = Date()
            if changedRemote {
                try await saveManifest(await makeManifest(date: date))
            } else {
                AppLogger.sync("sync(\(reason)): no remote changes; manifest unchanged", level: .notice)
            }
            // Everything else went through; the pass still did not, so it is reported as the
            // failure it is and the last-sync date stays where it was.
            if let sourceError { throw sourceError }
            if let stylePictureError { throw stylePictureError }
            if let moduleError { throw moduleError }
            if let homeError { throw homeError }
            if let bookFileError { throw bookFileError }
            await onMain("sync.done") {
                lastSyncDate = date
                statusMessage = localized("iCloud 同步成功")
            }
            AppLogger.sync("sync(\(reason)): done — \(sourceCount) sources, \(ruleMerge.values.count) rules, uploadedBookFiles=\(uploadedBookFileCount)", level: .notice)
        } catch {
            if Task.isCancelled {
                // Not a failure to show: iOS took the background time back, and the next
                // sync continues from what this one committed.
                await MainActor.run { statusMessage = "" }
                AppLogger.sync("sync(\(reason)): stopped, its background time ran out (\(error.localizedDescription))", level: .notice)
                throw error
            }
            await MainActor.run { statusMessage = error.localizedDescription }
            AppLogger.sync("sync(\(reason)) failed: \(error.localizedDescription)", level: .error)
            throw error
        }
    }

    /// The imported modules, then what the 模組 page sets on each, then the subscribed
    /// repositories; true when any of the three was uploaded.
    ///
    /// A module is its file byte for byte and its install record, newest `updatedAt` wins. Read
    /// from the folder, not from `RuleModuleLibrary.modules`: that leaves out a module turned
    /// off and one this app version cannot open, and the merge reads an id it synced before
    /// and no longer sees as removed here — it would take the module from every device.
    /// The settings follow the modules, so a module removed elsewhere loses its settings by
    /// that device's own record of them, not by this device editing them.
    nonisolated private func mergeRuleModules() async throws -> Bool {
        let library = await MainActor.run { RuleModuleLibrary.shared }
        let store = library.store
        let localModules = try store.syncItems()
        let moduleMerge = try await mergeType(
            recordName: Self.ruleModulesRecordName,
            shadowKey: Self.shadowRuleModules,
            local: localModules,
            id: { $0.id },
            hash: { Self.stableHash($0) },
            fallbackUpdatedAt: { $0.updatedAt },
            applyLocally: { merged in
                guard try store.applySync(merged, expecting: localModules) else { return false }
                await library.load()
                return true
            }
        )

        let localPreferences = await onMain("sync.read.modulePreferences") { library.preferenceSyncItems }
        let preferenceMerge = try await mergeType(
            recordName: Self.ruleModulePreferencesRecordName,
            shadowKey: Self.shadowRuleModulePreferences,
            local: localPreferences,
            id: { $0.id },
            hash: { Self.stableHash($0.settings) },
            fallbackUpdatedAt: { $0.editedAt ?? .distantPast },
            editedAt: { $0.editedAt },
            applyLocally: { merged in
                await onMain("sync.apply.modulePreferences", "count=\(merged.count)") {
                    guard library.preferenceSyncItems == localPreferences else { return false }
                    library.applyPreferencesFromSync(merged)
                    return true
                }
            }
        )

        let repositories = RuleModuleRepositoryStore()
        let localRepositories = try repositories.syncList()
        let repositoryMerge = try await mergeType(
            recordName: Self.ruleModuleRepositoriesRecordName,
            shadowKey: Self.shadowRuleModuleRepositories,
            local: localRepositories,
            id: { $0.url.absoluteString },
            hash: { Self.stableHash($0) },
            fallbackUpdatedAt: { _ in Date.distantPast },
            applyLocally: { merged in try repositories.applySync(merged, expecting: localRepositories) }
        )
        return moduleMerge.uploaded || preferenceMerge.uploaded || repositoryMerge.uploaded
    }

    /// 探索's home, then the settings that shape it; true when any was uploaded.
    ///
    /// - Each 首頁配置 is an item, so one made here and one made there are both kept. 預設 is
    ///   among them only once the reader has changed it (`HomeConfigurations.defaultsUntouched`).
    ///   Nothing of the home is merged before it has been made and looked at, or while its file
    ///   is read-only (`HomePageStore.syncItems`).
    /// - Which one is shown, and 自動補齊's order, are one record each, newest edit wins.
    /// - 聚合設定 is an item a setting.
    /// None has a clock of its own: an edit is stamped when a sync first sees it, and on a
    /// device's first merge the cloud's copy of the same item wins.
    nonisolated private func mergeExploreHome() async throws -> Bool {
        var uploaded = false
        let home = await MainActor.run { HomePageStore.shared }
        if let localConfigurations = try await onMain("sync.read.home", "", { try home.syncItems() }) {
            // This device's 預設 has never met the cloud's: if the cloud's takes its place, it
            // is kept as one of the reader's own.
            let defaultsNeverMerged = SyncShadowStore.load(Self.shadowHomeConfigurations)[HomeConfigurationID.defaults.rawValue] == nil
            let deviceName = await MainActor.run { PlatformApp.deviceName }
            let configurationMerge = try await mergeType(
                recordName: Self.homeConfigurationsRecordName,
                shadowKey: Self.shadowHomeConfigurations,
                local: localConfigurations,
                id: { $0.id },
                hash: { Self.stableHash($0) },
                fallbackUpdatedAt: { _ in Date.distantPast },
                leavesAlone: { !HomePageStore.canRead($0) },
                applyLocally: { merged in
                    try await onMain("sync.apply.home", "count=\(merged.count)") {
                        try home.applyFromSync(merged, expecting: localConfigurations,
                                               keepsDisplacedDefaults: defaultsNeverMerged, deviceName: deviceName)
                    }
                }
            )
            uploaded = uploaded || configurationMerge.uploaded

            // After the 首頁配置, so the one another device shows is here to be shown.
            if let selection = await onMain("sync.read.homeSelection", "", { home.syncSelection }) {
                let selectionMerge = try await mergeType(
                    recordName: Self.homeSelectionRecordName,
                    shadowKey: Self.shadowHomeSelection,
                    local: [selection],
                    id: { _ in Self.homeSelectionRecordID },
                    hash: { Self.stableHash($0) },
                    fallbackUpdatedAt: { _ in Date.distantPast },
                    applyLocally: { merged in
                        guard let record = merged.first else { return true }
                        await onMain("sync.apply.homeSelection") { home.applySelectionFromSync(record) }
                        return true
                    }
                )
                uploaded = uploaded || selectionMerge.uploaded
            }

            // The order of 首頁配置's page, after the 首頁配置 it orders. One record, always
            // there while the home syncs: an empty local list would read as the record deleted
            // here and take the order from the devices that set it (see step 3).
            let localOrder = await onMain("sync.read.homeOrder", "", { home.syncOrder })
            let orderMerge = try await mergeType(
                recordName: Self.homeOrderRecordName,
                shadowKey: Self.shadowHomeOrder,
                local: localOrder.map { [$0] } ?? [],
                id: { _ in Self.homeOrderRecordID },
                hash: { Self.stableHash($0) },
                fallbackUpdatedAt: { _ in Date.distantPast },
                applyLocally: { merged in
                    guard let record = merged.first else { return true }
                    await onMain("sync.apply.homeOrder") { home.applyOrderFromSync(record) }
                    return true
                }
            )
            uploaded = uploaded || orderMerge.uploaded

            uploaded = try await mergeHomePhotos(of: home) || uploaded
        } else {
            AppLogger.sync("merge \(Self.homeConfigurationsRecordName): the home is not made, not looked at, or read-only; left alone", level: .notice)
        }

        let fillOrder = await MainActor.run { MetadataFillOrderStore.shared }
        let localFillOrder = try await onMain("sync.read.fillOrder") { try fillOrder.syncRecord() }
        let fillOrderMerge = try await mergeType(
            recordName: Self.metadataFillOrderRecordName,
            shadowKey: Self.shadowMetadataFillOrder,
            // None until the reader sets an order, and never none again after.
            local: localFillOrder.map { [$0] } ?? [],
            id: { _ in Self.metadataFillOrderRecordID },
            hash: { Self.stableHash($0) },
            fallbackUpdatedAt: { _ in Date.distantPast },
            applyLocally: { merged in
                guard let record = merged.first else { return true }
                await onMain("sync.apply.fillOrder") { fillOrder.applyFromSync(record) }
                return true
            }
        )
        uploaded = uploaded || fillOrderMerge.uploaded

        let aggregation = await MainActor.run { AggregationSettingsStore.shared }
        if let localSettings = await onMain("sync.read.aggregation", "", { aggregation.syncItems }) {
            let settingsMerge = try await mergeType(
                recordName: Self.aggregationSettingsRecordName,
                shadowKey: Self.shadowAggregationSettings,
                local: localSettings,
                id: { $0.id },
                hash: { Self.stableHash($0) },
                fallbackUpdatedAt: { _ in Date.distantPast },
                applyLocally: { merged in
                    await onMain("sync.apply.aggregation", "count=\(merged.count)") { aggregation.applyFromSync(merged) }
                    return true
                }
            )
            uploaded = uploaded || settingsMerge.uploaded
        } else {
            AppLogger.sync("⟐ merge \(Self.aggregationSettingsRecordName): the stored settings cannot be read; left alone", level: .error)
        }
        return uploaded
    }

    /// The record a home photo's picture is kept under.
    nonisolated static func homePhotoRecordName(contentHash: String) -> String {
        homePhotoPrefix + String(contentHash.prefix(32))
    }

    /// The home's photos — each 首頁配置's and each 大圖卡片 card's — after the home they belong
    /// to; true when anything was uploaded.
    ///
    /// The list is merged a photo an item, newest wins; the pictures are file records named
    /// for their bytes. Each of this device's is sent before the list that names it, so no
    /// device reads of a picture that is not there yet.
    ///
    /// Only the photos of what the home still holds are listed (`HomePageStore.photoScope`):
    /// the home clears the others at launch, and one listed for a card this device does not
    /// have would be cleared there and read as removed here — taking it from the device that
    /// has the card. So what arrives is applied only once everything it names is on this home;
    /// until then (the home's own merge was refused this pass) it waits for the next sync.
    ///
    /// A picture replaced or removed leaves its old file record in the account, a few hundred
    /// kilobytes, until `deleteRemoteData`: no device can tell that every other has moved on.
    nonisolated private func mergeHomePhotos(of home: HomePageStore) async throws -> Bool {
        let (configurationPhotos, cardPhotos) = await MainActor.run { (home.photos, home.cardPhotos) }
        func stored(in scope: (configurations: Set<String>, cards: Set<String>)) throws -> [(item: HomePhotoSyncItem, url: URL)] {
            try configurationPhotos.storedPhotos(named: scope.configurations).map {
                (HomePhotoSyncItem(kind: .configuration, name: $0.name, contentHash: $0.contentHash), $0.url)
            } + cardPhotos.storedPhotos(named: scope.cards).map {
                (HomePhotoSyncItem(kind: .card, name: $0.name, contentHash: $0.contentHash), $0.url)
            }
        }
        guard let scope = await onMain("sync.read.homePhotoScope", "", { home.photoScope }) else { return false }
        let readAt = Date()
        let local = try stored(in: scope)
        var uploaded = false
        for photo in local {
            let file = ICloudSyncPayloadFile(recordName: Self.homePhotoRecordName(contentHash: photo.item.contentHash),
                                             localURL: photo.url)
            if try await uploadBookFileIfNeeded(file) { uploaded = true }
        }
        let localItems = local.map(\.item)
        let merge = try await mergeType(
            recordName: Self.homePhotosRecordName,
            shadowKey: Self.shadowHomePhotos,
            local: localItems,
            id: { $0.id },
            hash: { Self.stableHash($0) },
            fallbackUpdatedAt: { _ in Date.distantPast },
            localReadAt: readAt,
            applyLocally: { merged in
                guard let scope = await onMain("sync.read.homePhotoScope", "", { home.photoScope }) else { return false }
                // Changed during the round trip, or naming something this home does not hold yet.
                guard try stored(in: scope).map(\.item) == localItems,
                      merged.allSatisfy({ ($0.kind == .configuration ? scope.configurations : scope.cards).contains($0.name) })
                else { return false }
                let held = Dictionary(localItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                func replace(_ item: HomePhotoSyncItem, with data: Data?) throws {
                    switch item.kind {
                    case .configuration: try configurationPhotos.replaceStoredPhoto(named: item.name, with: data)
                    case .card: try cardPhotos.replaceStoredPhoto(named: item.name, with: data)
                    }
                }
                for item in merged where held[item.id] != item {
                    let name = Self.homePhotoRecordName(contentHash: item.contentHash)
                    let record = try await fetchRecord(CKRecord.ID(recordName: name))
                    guard let asset = record[Field.asset] as? CKAsset, let assetURL = asset.fileURL else {
                        throw ICloudSyncError.missingAsset(name)
                    }
                    let data = try Data(contentsOf: assetURL)
                    try replace(item, with: data)
                    // Held as sent, at its size: the next sync does not send it back.
                    rememberUploadedBookFileMarker("\(name):\(data.count)")
                }
                let wanted = Set(merged.map(\.id))
                for item in localItems where !wanted.contains(item.id) {
                    try replace(item, with: nil)
                }
                await onMain("sync.apply.homePhotos", "count=\(merged.count)") {
                    configurationPhotos.reloadFromDisk()
                    cardPhotos.reloadFromDisk()
                }
                return true
            }
        )
        return uploaded || merge.uploaded
    }

    /// Every saved position, merged newest-wins: each by when its file was saved here until a
    /// sync has seen it, then by the merge's own clock. All of them, not only those of books on
    /// this shelf: a position this device did not hold would be read as one it deleted, and
    /// its tombstone would take the position from the devices that read the book. One for a
    /// book not here yet waits in its file for the book.
    nonisolated private func mergeReadingPositions() async throws -> CloudSyncMergeResult<ReadingPositionSyncItem> {
        let positionStore = JSONFileReadingPositionStore()
        let saved = positionStore.syncItems()
        let savedAt = Dictionary(saved.map { ($0.item.bookId, $0.savedAt) }, uniquingKeysWith: { max($0, $1) })
        return try await mergeType(
            recordName: Self.readingPositionsRecordName,
            shadowKey: Self.shadowReadingPositions,
            local: saved.map(\.item),
            id: { $0.bookId },
            hash: { Self.syncHash($0) },
            fallbackUpdatedAt: { savedAt[$0.bookId] ?? .distantPast },
            kept: { JSONFileReadingPositionStore.held(after: $0, over: saved.map(\.item)) },
            firstMergeKeepsRemote: Self.unsyncedPositionYieldsToCloud,
            applyLocally: { merged in
                let written = positionStore.applySyncItems(merged)
                AppLogger.sync("⟐ reading positions: \(written) written from another device", level: .notice)
                return true
            }
        )
    }

    /// Downloads one cloud data blob, merges it with `local`, uploads the merged blob back,
    /// hands the merged values to `applyLocally` when they differ from `local`, and then
    /// persists the new shadow (`shadowToCommit`).
    ///
    /// - Parameter kept: what the local store keeps of a merged list (`resolveMerge`).
    /// - Parameter localReadAt: when `local` was read, which dates what was deleted or edited here
    ///   since the last sync. Dated after the download, a deletion was newer than the same item
    ///   added again during it, and took that one too.
    /// - Parameter applyLocally: puts the merged values in the local store; false when the
    ///   store would not take them — it changed during the round trip.
    nonisolated private func mergeType<T: Codable>(
        recordName: String,
        shadowKey: String,
        local: [T],
        id: @escaping (T) -> String,
        hash: @escaping (T) -> String,
        fallbackUpdatedAt: @escaping (T) -> Date,
        editedAt: ((T) -> Date?)? = nil,
        kept: ([T]) -> [T] = { $0 },
        keptIsUploaded: Bool = false,
        firstMergeKeepsRemote: ((_ local: T, _ remote: T) -> Bool)? = nil,
        leavesAlone: (([T]) -> Bool)? = nil,
        localReadAt: Date = Date(),
        applyLocally: ([T]) async throws -> Bool
    ) async throws -> CloudSyncMergeResult<T> {
        // One noted after `local` was read is the next merge's.
        let restoredAt = SyncRestoreDates.date(for: shadowKey).flatMap { $0 < localReadAt ? $0 : nil }
        let remote = try await downloadRecords(recordName, as: T.self, id: id, fallbackUpdatedAt: fallbackUpdatedAt)
        // What the cloud holds is a newer build's, which this one would write back without
        // what it cannot name (`leavesAlone`): nothing is merged, uploaded or applied until
        // this device is updated.
        if let leavesAlone, leavesAlone(remote.records.compactMap(\.value)) {
            AppLogger.sync("⟐ merge \(recordName): the cloud's is a newer build's; left alone", level: .notice)
            return CloudSyncMergeResult(values: local, uploaded: false, isHeldHere: true)
        }
        let loadedShadow = SyncShadowStore.load(shadowKey)
        let result = Self.resolveMerge(
            local: local,
            remote: remote.records,
            shadow: loadedShadow,
            id: id,
            hash: hash,
            fallbackUpdatedAt: fallbackUpdatedAt,
            editedAt: editedAt,
            kept: kept,
            keptIsUploaded: keptIsUploaded,
            firstMergeKeepsRemote: firstMergeKeepsRemote,
            restoredAt: restoredAt,
            now: localReadAt
        )
        let uploaded = try await uploadRecords(
            recordName,
            values: result.values,
            shadow: result.shadow,
            id: id,
            remotePayloadHash: remote.payloadHash
        )
        let applied = result.shouldApplyLocally ? try await applyLocally(result.values) : true
        let shadow = Self.shadowToCommit(
            previous: loadedShadow,
            merge: result,
            local: local,
            appliedLocally: applied,
            id: id,
            hash: hash
        )
        if loadedShadow != shadow {
            SyncShadowStore.save(shadowKey, shadow)
        }
        // Uploaded and recorded. One noted since is the next merge's: this one read the device
        // as it was before that restore.
        if let restoredAt, SyncRestoreDates.date(for: shadowKey) == restoredAt {
            SyncRestoreDates.set(nil, for: shadowKey)
        }
        AppLogger.sync("merge \(recordName): local=\(local.count) remote=\(remote.records.count) → \(result.values.count), uploaded=\(uploaded), applyLocally=\(result.shouldApplyLocally), applied=\(applied)", level: .notice)
        if !applied {
            AppLogger.sync("⟐ merge \(recordName): changed here during the sync, not applied; what arrived is applied by the next sync", level: .notice)
        }
        return CloudSyncMergeResult(values: result.values, uploaded: uploaded, isHeldHere: applied)
    }

    /// The shadow a merge leaves: what this device and the cloud now agree on.
    ///
    /// All of the merge's when its values were applied here, or there was nothing to apply.
    /// When they were not, only the entries whose merged state is the state the local copy
    /// already had — this device's own additions, edits and deletions, which the upload
    /// carried — and the previous entry for everything else.
    ///
    /// The whole shadow used to be stored before the values were applied (until
    /// 2026-10-05). An apply that did not happen — the shelf changed during the round trip
    /// (a page turn, a narrated paragraph, a chapter check), the upload threw, the app was
    /// suspended — left items in the shadow that had never been on this device, and the
    /// next sync read each one as deleted here: it sent a tombstone, and the device that
    /// had added the book deleted it. A remote edit went the same way: its hash went into
    /// the shadow, the unchanged local copy no longer matched it, and the next sync stamped
    /// that stale copy `now`, so it won over the edit. Left out, a remote item is new again
    /// next time, and a remote edit or deletion is newer again, and each is applied then.
    nonisolated static func shadowToCommit<T>(
        previous: [String: SyncShadowEntry],
        merge: (values: [T], shadow: [String: SyncShadowEntry], shouldApplyLocally: Bool),
        local: [T],
        appliedLocally: Bool,
        id: (T) -> String,
        hash: (T) -> String
    ) -> [String: SyncShadowEntry] {
        guard merge.shouldApplyLocally, !appliedLocally else { return merge.shadow }
        let localHashes = Dictionary(local.map { (id($0), hash($0)) }, uniquingKeysWith: { first, _ in first })
        let mergedHashes = Dictionary(merge.values.map { (id($0), hash($0)) }, uniquingKeysWith: { first, _ in first })
        var shadow = previous
        for key in Set(merge.shadow.keys).union(previous.keys) where localHashes[key] == mergedHashes[key] {
            shadow[key] = merge.shadow[key]
        }
        return shadow
    }

    // MARK: - Books from builds before the split

    /// Books added on devices still on a build from before the split, which sync
    /// `books_meta`: brought onto this shelf by the id they carry, and nothing else of that
    /// record — not its tombstones, its edits or its timestamps, which those builds get
    /// wrong (see "Merged records"). Once those devices update, the books are the same
    /// books there and here.
    ///
    /// Looked through only when the record changed since the last look: its change tag
    /// comes without the asset, which an older build's shelf, tables of contents and all,
    /// makes 100 MB and more. Read for its ids first, and in full only when it has a book
    /// this device has never known.
    ///
    /// Delete, with `olderBuildsBooksRecordName`, `shadowBooksBeforeSplit` and
    /// `olderBuildsBooksChangeTagKey`, once no build from before the split writes
    /// `books_meta`.
    nonisolated private func adoptBooksAddedByOlderBuilds(into store: BookStore) async throws {
        let recordID = fileRecordID(Self.olderBuildsBooksRecordName)
        let lastLook = UserDefaults.standard.string(forKey: Self.olderBuildsBooksChangeTagKey)
        guard let changeTag = try await fetchRecordChangeTag(recordID), changeTag != lastLook else { return }
        let record = try await fetchRecord(recordID)
        guard let asset = record[Field.asset] as? CKAsset, let url = asset.fileURL else {
            throw ICloudSyncError.missingAsset(Self.olderBuildsBooksRecordName)
        }
        let data = try Data(contentsOf: url)
        let items = try JSONDecoder().decode([CloudSyncRecord<SkippedSyncValue>].self, from: data)
        let held = await onMain("sync.read.bookIDs") { store.recordIDs }
        let known = Set(held.map(\.uuidString))
            .union(SyncShadowStore.load(Self.shadowBooksBeforeSplit).keys)
            .union(SyncShadowStore.load(Self.shadowBooks).keys)
        let added = Self.idsAddedByOlderBuilds(items.map { (id: $0.id, deleted: $0.deleted) }, known: known)
        var adopted = 0
        if !added.isEmpty {
            let books = try JSONDecoder().decode([CloudSyncRecord<ReadingBook>].self, from: data)
                .compactMap { $0.deleted ? nil : $0.value }
                .filter { added.contains($0.id.uuidString) }
            adopted = await onMain("sync.apply.olderBuildsBooks", "count=\(books.count)") { store.adoptBooksAddedByOlderBuilds(books) }
        }
        UserDefaults.standard.set(record.recordChangeTag ?? changeTag, forKey: Self.olderBuildsBooksChangeTagKey)
        AppLogger.sync("⟐ books from older builds: \(items.count) item(s) in \(Self.olderBuildsBooksRecordName), \(adopted) new here", level: .notice)
    }

    /// The books in `books_meta`, as builds from before the split sync it, that this device
    /// has never known: live there, with no record here and no entry in either of its merge
    /// shadows — so neither a book it holds nor one it deleted, before the split or since.
    nonisolated static func idsAddedByOlderBuilds(
        _ items: [(id: String, deleted: Bool)],
        known: Set<String>
    ) -> Set<String> {
        Set(items.filter { !$0.deleted && !known.contains($0.id) }.map(\.id))
    }

    /// Decodes nothing of an item: enough to read a blob's ids without building its books.
    private struct SkippedSyncValue: Codable {
        init(from decoder: Decoder) throws {}
        func encode(to encoder: Encoder) throws {}
    }

    /// A position this device never synced gives way to the cloud's when it is behind it — the
    /// mark of a reader that opened before the position arrived (FB-179). One further along is
    /// reading done here and keeps newest-wins. Fallback (disclosed): reading backwards on a new
    /// device before its first sync loses to the cloud; deletable if positions ever carry
    /// whether they were restored.
    nonisolated static func unsyncedPositionYieldsToCloud(
        _ local: ReadingPositionSyncItem, _ remote: ReadingPositionSyncItem
    ) -> Bool {
        (local.spineIndex, local.charOffset) < (remote.spineIndex, remote.charOffset)
    }

    /// Everything `mergeType` decides between the download and the upload, apart
    /// from the network so it can be tested.
    ///
    /// - Parameter kept: what the local store holds once a merged list is applied. The shadow
    ///   takes its hashes: an item the store keeps its own copy of is not one edited here.
    /// - Parameter keptIsUploaded: an item `kept` changed goes up as changed. For a store that puts
    ///   an item together from several of the merge's; uploaded as merged, the other parts would
    ///   be gone from the cloud with their own records, and the next merge would bring the item
    ///   back without them. False where `kept` only says what this device holds back.
    /// - Parameter firstMergeKeepsRemote: on this device's first merge of the blob (no shadow
    ///   at all: a fresh install, or the first sync), a local item the cloud also holds is
    ///   dropped in favour of the cloud's copy when this says so, whatever their clocks. Without
    ///   a shadow the local item's clock is only when its file was saved, and a reader opened
    ///   after a reinstall, before the positions arrived, saved chapter 1 a minute ago: newest
    ///   wins uploaded it over the place read on every device (FB-179).
    /// - Parameter restoredAt: when the user last restored a backup in place of the local store
    ///   (`noteRestored`): an item held here outlives a deletion made before it.
    nonisolated static func resolveMerge<T>(
        local allLocal: [T],
        remote: [FirestoreSyncRecord<T>],
        shadow loadedShadow: [String: SyncShadowEntry],
        id: (T) -> String,
        hash: (T) -> String,
        fallbackUpdatedAt: (T) -> Date,
        editedAt: ((T) -> Date?)? = nil,
        kept: ([T]) -> [T] = { $0 },
        keptIsUploaded: Bool = false,
        firstMergeKeepsRemote: ((_ local: T, _ remote: T) -> Bool)? = nil,
        restoredAt: Date? = nil,
        now: Date = Date()
    ) -> (values: [T], shadow: [String: SyncShadowEntry], shouldApplyLocally: Bool) {
        let localFingerprint = allLocal.map { collectionFingerprint((id: id($0), hash: hash($0))) }
        var local = allLocal
        if let firstMergeKeepsRemote, loadedShadow.isEmpty {
            var held: [String: T] = [:]
            for record in remote where !record.deleted {
                if let value = record.value { held[record.id] = value }
            }
            local.removeAll { value in
                held[id(value)].map { firstMergeKeepsRemote(value, $0) } ?? false
            }
        }
        var shadow = loadedShadow
        var localIDs = Set<String>(minimumCapacity: local.count)
        for v in local {
            localIDs.insert(id(v))
        }
        if let restoredAt {
            var deletions = shadow.filter(\.value.deleted).mapValues(\.updatedAt)
            for record in remote where record.deleted {
                deletions[record.id] = max(record.updatedAt, deletions[record.id] ?? .distantPast)
            }
            for value in local {
                guard let deletedAt = deletions[id(value)], deletedAt < restoredAt else { continue }
                shadow[id(value)] = SyncShadowEntry(updatedAt: restoredAt, hash: hash(value), deleted: false)
            }
        }
        // Local deletions: an id we synced before but no longer have locally was
        // deleted on this device → tombstone it (newer than the remote copy) so the
        // deletion propagates and the item isn't resurrected from the cloud.
        for (key, entry) in shadow where !entry.deleted && !localIDs.contains(key) {
            shadow[key] = SyncShadowEntry(updatedAt: now, hash: "", deleted: true)
        }
        // Local edits since last sync (hash changed) must advance the item's merge
        // timestamp past the last-synced one, or newest-wins would keep treating it
        // as the stale, last-synced version and let the older remote copy overwrite
        // the fresh local one.
        for value in local {
            let key = id(value)
            if let updated = updatedShadowEntry(
                existing: shadow[key],
                currentHash: hash(value),
                fallbackUpdatedAt: fallbackUpdatedAt(value),
                now: now
            ) {
                shadow[key] = updated
                continue
            }
            // An item that keeps its own edit date (`editedAt`) and was changed and put back
            // since the last sync: its hash is the synced one, so nothing above saw an edit,
            // yet its owner touched it at that date. The date is its merge timestamp, so the
            // item outlives a deletion another device made before it and yields to a value
            // another device set after it.
            if let edited = editedAt?(value), let entry = shadow[key], !entry.deleted, edited > entry.updatedAt {
                shadow[key] = SyncShadowEntry(updatedAt: edited, hash: entry.hash, deleted: false)
            }
        }
        let result = FirestoreSyncMerge.merge(
            local: local, remote: remote, shadow: shadow,
            id: id, hash: hash, fallbackUpdatedAt: fallbackUpdatedAt
        )
        // Against what the store keeps of the merge, not the merge itself. The book-source
        // store drops a second copy of a URL (`BookSourceStore.dedupedByURL`), so a merge that
        // brings another device's copy of a source this device has looked like a change, and
        // its apply rewrote the whole library — tens of megabytes — to what it already held.
        let heldValues = kept(result.values)
        let held = heldValues.map { (id: id($0), hash: hash($0)) }
        // With the merged copy's hash, a copy the store kept over it (a reading position's stamps
        // an older build dropped) looked edited at the next sync, was stamped `now` and went up
        // over the place read on another device since.
        var agreed = result.shadow
        var changed: [String: T] = [:]
        for (value, item) in zip(heldValues, held) {
            guard let entry = agreed[item.id], !entry.deleted, entry.hash != item.hash else { continue }
            agreed[item.id]?.hash = item.hash
            guard keptIsUploaded else { continue }
            changed[item.id] = value
            // Never older than what it was put together from, so the other devices take it.
            agreed[item.id]?.updatedAt = max(entry.updatedAt, fallbackUpdatedAt(value))
        }
        let values = changed.isEmpty ? result.values : result.values.map { changed[id($0)] ?? $0 }
        return (values, agreed, localFingerprint != held.map(collectionFingerprint))
    }

    /// Reads a cloud blob into sync records. Understands the current envelope
    /// format and migrates a legacy plain `[T]` backup on the fly.
    /// One cloud data blob's records — none when the record does not exist yet. A fetch that
    /// fails, a record whose asset is missing or cannot be read, and a blob in neither format
    /// all throw. Until 2026-10-05 each of them came back as an empty blob, and the sync merged
    /// "the cloud has nothing": it uploaded this device's view over the blob, and what only
    /// other devices had was gone from it until they uploaded it again.
    nonisolated private func downloadRecords<T: Codable>(
        _ recordName: String, as type: T.Type,
        id: (T) -> String, fallbackUpdatedAt: (T) -> Date
    ) async throws -> CloudSyncDownload<T> {
        let record: CKRecord
        do {
            record = try await fetchRecord(fileRecordID(recordName))
        } catch let error where isRecordNotFound(error) {
            return CloudSyncDownload(records: [], payloadHash: nil)
        } catch let error as CKError where error.code == .assetFileNotFound || error.code == .assetNotAvailable {
            // The record is there; the file it carries is not.
            AppLogger.sync("⟐ \(recordName): its file cannot be fetched (CKError \(error.code.rawValue))", level: .error)
            throw ICloudSyncError.missingAsset(recordName)
        }
        guard let asset = record[Field.asset] as? CKAsset, let url = asset.fileURL else {
            throw ICloudSyncError.missingAsset(recordName)
        }
        let data = try Data(contentsOf: url)
        let blob = try Self.decodeCloudSyncBlob(data, recordName: recordName, id: id, fallbackUpdatedAt: fallbackUpdatedAt)
        return CloudSyncDownload(records: blob.records, payloadHash: blob.payloadHash)
    }

    /// The records in one downloaded blob: the merge format, or the plain array builds from
    /// before the merge sync backed up, every item of which is live. A blob in neither is
    /// unreadable sync data, not an empty blob (see `downloadRecords`).
    nonisolated static func decodeCloudSyncBlob<T: Codable>(
        _ data: Data,
        recordName: String,
        id: (T) -> String,
        fallbackUpdatedAt: (T) -> Date
    ) throws -> (records: [FirestoreSyncRecord<T>], payloadHash: String?) {
        let decoder = JSONDecoder()
        let records: [CloudSyncRecord<T>]
        do {
            records = try decoder.decode([CloudSyncRecord<T>].self, from: data)
        } catch let mergeFormatError {
            do {
                let plain = try decoder.decode([T].self, from: data)
                return (plain.map {
                    FirestoreSyncRecord(id: id($0), value: $0, updatedAt: fallbackUpdatedAt($0), deleted: false)
                }, nil)
            } catch {
                AppLogger.sync(
                    "⟐ \(recordName): \(data.count) bytes in neither the merge format (\(mergeFormatError)) nor a plain array (\(error))",
                    level: .error
                )
                throw ICloudSyncError.unreadableSyncData(recordName)
            }
        }
        return (records.map {
            FirestoreSyncRecord(id: $0.id, value: $0.value, updatedAt: $0.updatedAt, deleted: $0.deleted)
        }, try Self.cloudSyncPayloadHash(records))
    }

    /// Writes the merged values + tombstones back to the cloud blob.
    nonisolated private func uploadRecords<T: Codable>(
        _ recordName: String,
        values: [T],
        shadow: [String: SyncShadowEntry],
        id: (T) -> String,
        remotePayloadHash: String?
    ) async throws -> Bool {
        let records = Self.cloudSyncRecords(values: values, shadow: shadow, id: id)
        let shouldUpload = try Self.shouldUploadCloudSyncRecords(records, remotePayloadHash: remotePayloadHash)
        if !shouldUpload {
            AppLogger.sync("upload \(recordName): unchanged; skipped", level: .notice)
            return false
        }
        let data = try Self.encodeCloudSyncRecords(records)
        try await uploadData(data, recordName: recordName)
        return true
    }

    /// The writer `uploadData` counts its temporary files under (`DiskWriteTally`).
    nonisolated static let uploadDiskWriteTallyName = "icloudUpload"

    /// Uploads in-memory data as the CKAsset for a file record.
    nonisolated private func uploadData(_ data: Data, recordName: String) async throws {
        // Before the record is fetched and the file written: held uploads (a full iCloud)
        // end here, as does an upload whose record cannot be fetched — not after writing
        // tens of megabytes they will never send.
        try uploadThrottle.check()
        let record = try await recordToSave(fileRecordID(recordName), type: Self.fileRecordType)
        record[Field.name] = recordName as NSString
        record[Field.updatedAt] = Date() as NSDate
        try await Self.writeAssetAndSend(data, recordName: recordName, throttle: uploadThrottle) { fileURL in
            record[Field.asset] = CKAsset(fileURL: fileURL)
            try await saveRecord(record)
        }
    }

    /// Writes `data` to the temporary file a CKAsset is sent from, and sends it with `send`.
    /// Apart from `uploadData` so a test can run it against a refusing CloudKit.
    nonisolated static func writeAssetAndSend(
        _ data: Data,
        recordName: String,
        throttle: ICloudUploadThrottle,
        send: (URL) async throws -> Void
    ) async throws {
        try throttle.check()
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("yuedu-icloud-\(recordName)-\(UUID().uuidString)")
            .appendingPathExtension("json")
        try data.write(to: tempURL, options: .atomic)
        DiskWriteTally.record(uploadDiskWriteTallyName, reason: recordName, bytes: data.count)
        defer { try? FileManager.default.removeItem(at: tempURL) }
        do {
            try await send(tempURL)
        } catch {
            let code = (error as? CKError).map { "CKError \($0.code.rawValue)" } ?? "\(error)"
            CrashContext.breadcrumb("⟐ iCloud upload \(recordName) failed after writing \(data.count) bytes: \(code)")
            throw error
        }
    }

    /// Edit detection: equal content must hash equally every time. Without
    /// `.sortedKeys` JSONEncoder writes keys in a different order on every call —
    /// the same unchanged struct encoded 200 ways in 200 tries (2026-09-23) — so
    /// every item looked edited on every sync: its shadow was stamped `now`, the
    /// local copy won over newer edits from other devices, and every merge was
    /// applied, re-rendering the reader and the shelf behind it mid-scroll
    /// (15/16.trace). Sets need a sorted encoding of their own
    /// (`BookOfflineDownloadTask.encode(to:)`); sorting keys cannot order them.
    /// A book's merge hash (`ReadingBook.hashedForSync()`).
    nonisolated static func syncHash(_ book: ReadingBook) -> String { stableHash(book.hashedForSync()) }

    /// A reading position's merge hash (`ReadingPositionSyncItem.hashedForSync`).
    nonisolated static func syncHash(_ item: ReadingPositionSyncItem) -> String { stableHash(item.hashedForSync) }

    nonisolated static func stableHash<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return UUID().uuidString }
        return stableHash(data)
    }

    nonisolated private static func collectionFingerprint(_ item: (id: String, hash: String)) -> String {
        "\(item.id):\(item.hash)"
    }

    /// Advances a single item's sync shadow from its current local state.
    /// Returns nil when nothing needs to change (new item — the merge seeds it;
    /// unchanged live item; or a tombstone whose deletion is still newer).
    /// Returns a live entry when the item was locally edited (hash changed) or
    /// re-created under a tombstoned id and its own merge clock is newer than
    /// the deletion. The bubble-selection record has a constant id, so clearing
    /// and re-picking hits the re-creation case — without the revival the
    /// tombstone timestamp would pin the record as deleted forever.
    ///
    /// A local edit is stamped `now` unless the item's own clock already runs
    /// ahead. Stamping only that clock was wrong: a book's is `lastOpenedDate`,
    /// which 換封面 / 改書名 / 改分組 never move, so the entry kept the timestamp
    /// the last sync uploaded, `merge` saw `record.updatedAt >= localEntry
    /// .updatedAt` against the identical remote stamp, and the pre-edit cloud
    /// copy overwrote the edit on the next launch. Detection time is the honest
    /// clock for "changed since the last sync".
    nonisolated static func updatedShadowEntry(
        existing: SyncShadowEntry?,
        currentHash: String,
        fallbackUpdatedAt: Date,
        now: Date = Date()
    ) -> SyncShadowEntry? {
        guard let existing else { return nil }
        if existing.deleted {
            guard fallbackUpdatedAt > existing.updatedAt else { return nil }
            return SyncShadowEntry(updatedAt: fallbackUpdatedAt, hash: currentHash, deleted: false)
        }
        guard existing.hash != currentHash else { return nil }
        return SyncShadowEntry(
            updatedAt: max(fallbackUpdatedAt, now),
            hash: currentHash,
            deleted: false
        )
    }

    /// The blob a merge uploads: one record per shadow entry, live ones carrying their merged
    /// value. Apart from `uploadRecords` so a test can run the upload decision on it.
    nonisolated static func cloudSyncRecords<T: Codable>(
        values: [T],
        shadow: [String: SyncShadowEntry],
        id: (T) -> String
    ) -> [CloudSyncRecord<T>] {
        var valuesByID: [String: T] = .init(minimumCapacity: values.count)
        for v in values {
            valuesByID[id(v)] = v
        }
        return shadow.map { sid, entry in
            CloudSyncRecord(
                id: sid,
                value: entry.deleted ? nil : valuesByID[sid],
                updatedAt: entry.updatedAt,
                deleted: entry.deleted
            )
        }
    }

    nonisolated static func encodeCloudSyncRecords<T: Codable>(_ records: [CloudSyncRecord<T>]) throws -> Data {
        let sortedRecords = records.sorted { lhs, rhs in
            if lhs.id != rhs.id { return lhs.id < rhs.id }
            if lhs.deleted != rhs.deleted { return lhs.deleted == false }
            return lhs.updatedAt < rhs.updatedAt
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(sortedRecords)
    }

    nonisolated static func cloudSyncPayloadHash<T: Codable>(_ records: [CloudSyncRecord<T>]) throws -> String {
        stableHash(try encodeCloudSyncRecords(records))
    }

    nonisolated static func shouldUploadCloudSyncRecords<T: Codable>(
        _ records: [CloudSyncRecord<T>],
        remotePayloadHash: String?
    ) throws -> Bool {
        try cloudSyncPayloadHash(records) != remotePayloadHash
    }

    nonisolated private static func stableHash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String($0, radix: 16, uppercase: false) }.map { $0.count == 1 ? "0" + $0 : $0 }.joined()
    }

    nonisolated func backup() async throws {
        try await ensureAccountAvailable()
        uploadThrottle.liftQuotaHold()
        await setSync(true, message: localized("iCloud 備份中…"))
        defer { Task { @MainActor in self.isSyncing = false } }

        let files = ICloudSyncPayload.defaultFiles()
        for file in files {
            let attrs = try? FileManager.default.attributesOfItem(atPath: file.localURL.path)
            let size = (attrs?[.size] as? NSNumber)?.intValue ?? -1
            AppLogger.sync("backup: \(file.recordName) localSize=\(size)", level: .notice)
            try await uploadFileIfExists(file)
        }

        let bookFiles = await dynamicBookFilePayloads()
        AppLogger.sync("backup: \(bookFiles.count) book file(s) to consider (content+covers)", level: .notice)
        _ = try await uploadBookFiles()

        let date = Date()
        let manifest = await makeManifest(date: date)
        try await saveManifest(manifest)

        await MainActor.run {
            lastSyncDate = date
            statusMessage = localized("iCloud 備份成功")
        }
    }

    nonisolated func restore() async throws {
        try await performRestore(skipConflictCheck: false)
    }

    /// Permanently removes everything the sync keeps in the user's private CloudKit
    /// database — every merged blob, every book file and background picture, the
    /// manifest. This device's own data stays.
    /// Used by 刪除 iCloud 上的資料 in iCloud 同步, which also turns 自動同步 off first;
    /// otherwise the next sync would upload it all again.
    ///
    /// Until 2026-09-29 nothing called this, and it missed the bubble styles, the
    /// header/footer layout and the reading backgrounds.
    nonisolated func deleteRemoteData() async throws {
        try await ensureAccountAvailable()

        await setSync(true, message: localized("正在刪除 iCloud 同步資料…"))
        defer { Task { @MainActor in self.isSyncing = false } }

        // Book files and background pictures are records of their own, named after the
        // file. The cloud's own lists name every device's, not only this one's — those
        // builds from before the split keep as well.
        var remoteBooks: [ReadingBook] = []
        for recordName in [Self.booksRecordName, Self.olderBuildsBooksRecordName] {
            remoteBooks += try await valuesNamedForDeletion(in: recordName, as: ReadingBook.self) { $0.id.uuidString }
        }
        var remoteBackgrounds: [ReaderCustomBackground] = []
        for recordName in [Self.readerBackgroundsRecordName, "reader_backgrounds"] {
            remoteBackgrounds += try await valuesNamedForDeletion(in: recordName, as: ReaderCustomBackground.self) {
                $0.id.uuidString
            }
        }
        let localBackgrounds = await MainActor.run { GlobalSettings.shared.readerCustomBackgrounds }
        // The reading setup's pictures, by the setups here and in the cloud.
        var remoteReadingSettings: [ReadingSettingSyncRecord] = []
        for recordName in Self.readingSettingsRecordNames + ["reading_settings_v2"] {
            remoteReadingSettings += try await valuesNamedForDeletion(
                in: recordName, as: ReadingSettingSyncRecord.self
            ) { $0.item }
        }
        let localReadingSettings = await MainActor.run { GlobalSettings.shared.readingSettingSyncRecords }
        let stylePictures = Self.readerStylePictureIDs(referencedBy: localReadingSettings + remoteReadingSettings)
        let files = Self.bookFilePayloads(await localBooks() + remoteBooks)
            + Self.readerBackgroundPicturePayloads(localBackgrounds + remoteBackgrounds)
        for file in files {
            try await deleteRecordIfExists(CKRecord.ID(recordName: file.recordName))
        }
        // The home's photos the cloud's list still names. One replaced or removed before is
        // named by nothing any more and stays (`mergeHomePhotos`).
        let remoteHomePhotos = try await valuesNamedForDeletion(in: Self.homePhotosRecordName, as: HomePhotoSyncItem.self) { $0.id }
        for photo in remoteHomePhotos {
            try await deleteRecordIfExists(CKRecord.ID(recordName: Self.homePhotoRecordName(contentHash: photo.contentHash)))
        }
        for id in stylePictures {
            try await deleteRecordIfExists(CKRecord.ID(recordName: Self.readerStylePictureRecordName(id)))
        }
        for name in Self.mergedRecordNames {
            try await deleteRecordIfExists(fileRecordID(name))
        }
        try await deleteRecordIfExists(CKRecord.ID(recordName: Self.manifestRecordName))
        // The markers say a file is already up there; left in place, a later sync would
        // never upload the files again. The merge shadows stay: the next sync uploads
        // this device's items anyway, and they hold its deletions, which must not be
        // undone by a device that never saw them.
        UserDefaults.standard.removeObject(forKey: Self.uploadedBookFilesKey)
        AppLogger.sync("deleteRemoteData: \(files.count) file(s), \(stylePictures.count) style picture(s), \(Self.mergedRecordNames.count) blob(s)", level: .notice)

        await MainActor.run {
            lastSyncDate = nil
            statusMessage = localized("已刪除 iCloud 上的同步資料")
        }
    }

    /// The items a blob names, for `deleteRemoteData` to find their files. A fetch that fails
    /// stops the delete: it is not done until every file it can name is gone. A blob that
    /// cannot be read — its asset missing, or in neither format — names nothing, and the
    /// delete goes on and removes it with the rest: unreadable sync data fails every sync, and
    /// the delete is the way out of it, which that same blob must not block. The files only
    /// it named stay in the account.
    nonisolated private func valuesNamedForDeletion<T: Codable>(
        in recordName: String,
        as type: T.Type,
        id: (T) -> String
    ) async throws -> [T] {
        do {
            return try await downloadRecords(
                recordName, as: type, id: id, fallbackUpdatedAt: { _ in .distantPast }
            ).records.compactMap(\.value)
        } catch let error as ICloudSyncError {
            switch error {
            case .missingAsset(let name), .unreadableSyncData(let name):
                AppLogger.sync("⟐ deleteRemoteData: \(name) unreadable; the files only it names stay in iCloud", level: .error)
                return []
            default:
                throw error
            }
        }
    }

    nonisolated func resolveConflict(keepRemote: Bool) async throws {
        await MainActor.run { pendingConflict = nil }
        if keepRemote {
            try await performRestore(skipConflictCheck: true)
        } else {
            try await backup()
        }
    }

    func statusTitle(isAppSignedIn: Bool) -> String {
        guard isAppSignedIn else { return localized("尚未開啟同步") }
        switch accountStatus {
        case .available:
            return localized("iCloud 同步已開啟")
        case .noAccount:
            return localized("請先登入 iCloud")
        case .restricted:
            return localized("iCloud 受限")
        case .couldNotDetermine:
            return localized("iCloud 狀態待確認")
        case .temporarilyUnavailable:
            return localized("iCloud 暫時無法使用")
        @unknown default:
            return localized("iCloud 狀態待確認")
        }
    }

    nonisolated private func performSignInSync() async throws {
        try await ensureAccountAvailable()
        let files = ICloudSyncPayload.defaultFiles()
        let remoteManifest = try await fetchManifestIfExists()
        switch Self.signInAction(
            remoteManifest: remoteManifest,
            hasLocalData: hasLocalSyncableData(files: files),
            currentDeviceId: Self.deviceId
        ) {
        case .restore:
            try await performRestore(skipConflictCheck: true)
        case .backup:
            try await backup()
        case .waitForUserChoice:
            guard let remoteManifest else { return }
            await MainActor.run {
                pendingConflict = ICloudSyncConflict(remote: remoteManifest, localLastSync: lastSyncDate)
                statusMessage = localized("偵測到衝突，請選擇要使用哪個版本")
            }
        }
    }

    nonisolated private func performRestore(skipConflictCheck: Bool) async throws {
        try await ensureAccountAvailable()
        await setSync(true, message: localized("iCloud 還原中…"))
        defer { Task { @MainActor in self.isSyncing = false } }

        guard let remoteManifest = try await fetchManifestIfExists() else {
            throw ICloudSyncError.missingRemoteBackup
        }

        if !skipConflictCheck,
           remoteManifest.deviceId != Self.deviceId,
           hasLocalSyncableData(files: ICloudSyncPayload.defaultFiles())
        {
            let localSync = await MainActor.run { lastSyncDate }
            AppLogger.sync("restore: conflict — remote device differs and local data exists; deferring to user choice (nothing downloaded yet)", level: .notice)
            await MainActor.run {
                pendingConflict = ICloudSyncConflict(remote: remoteManifest, localLastSync: localSync)
                statusMessage = localized("偵測到衝突，請選擇要使用哪個版本")
            }
            return
        }

        AppLogger.sync("restore: downloading default files (book_sources/books_meta/replace_rules)", level: .notice)
        for file in ICloudSyncPayload.defaultFiles() {
            try await downloadFileIfExists(file)
        }

        try await downloadMissingBookFiles()

        // Reload the in-memory stores from the just-restored files so the bookshelf
        // and sources update live. This also keeps Firestore (account sync) from
        // re-deleting the restored data via stale tombstones on the next launch.
        await FirestoreSyncManager.shared.adoptRestoredLocalData()

        // The text readers' positions, by the sync's own merge. Without them a restored shelf
        // showed 44% and the book opened at chapter 1 (FB-179). After the shelf, as in `sync`.
        let positionMerge = try await mergeReadingPositions()
        AppLogger.sync("restore: reading positions merged, uploaded=\(positionMerge.uploaded)", level: .notice)

        await MainActor.run {
            lastSyncDate = Date()
            statusMessage = localized("iCloud 還原成功")
        }
    }

    nonisolated private func ensureAccountAvailable() async throws {
        let status = await refreshAccountStatus()
        guard status == .available else {
            throw ICloudSyncError.accountUnavailable(status)
        }
    }

    nonisolated private func fetchAccountStatus() async -> CKAccountStatus {
        guard let container else { return .couldNotDetermine }
        return await withCheckedContinuation { continuation in
            container.accountStatus { status, _ in
                continuation.resume(returning: status)
            }
        }
    }

    nonisolated private func uploadFileIfExists(_ file: ICloudSyncPayloadFile) async throws {
        // The shelf file is written on `BookStore`'s queue; a save that returned may still be
        // queued.
        await BookStore.queuedWritesLanded()
        guard FileManager.default.fileExists(atPath: file.localURL.path) else { return }

        // Before the copy is written, as in `uploadData`.
        try uploadThrottle.check()
        let record = try await recordToSave(fileRecordID(file.recordName), type: Self.fileRecordType)
        let data = try Data(contentsOf: file.localURL)
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("yuedu-icloud-\(file.recordName)-\(UUID().uuidString)")
            .appendingPathExtension("json")
        try data.write(to: tempURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        record[Field.name] = file.recordName as NSString
        record[Field.filename] = file.localURL.lastPathComponent as NSString
        record[Field.updatedAt] = Date() as NSDate
        record[Field.asset] = CKAsset(fileURL: tempURL)
        try await saveRecord(record)
    }

    nonisolated private func downloadFileIfExists(_ file: ICloudSyncPayloadFile) async throws {
        let record: CKRecord
        do {
            record = try await fetchRecord(fileRecordID(file.recordName))
        } catch {
            if isRecordNotFound(error) { return }
            throw error
        }

        guard let asset = record[Field.asset] as? CKAsset,
              let assetURL = asset.fileURL else {
            throw ICloudSyncError.missingAsset(file.recordName)
        }

        let data = try Data(contentsOf: assetURL)
        if file.recordName == "book_sources" {
            let decoded = try JSONDecoder().decode([BookSource].self, from: data)
            try await BookSourceStore.shared.restoreLibrary(decoded)
            AppLogger.sync("restore: \(decoded.count) book source(s)", level: .notice)
            return
        }
        try FileManager.default.createDirectory(
            at: file.localURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: file.localURL, options: .atomic)

        AppLogger.sync("restore: downloaded \(file.recordName) bytes=\(data.count)", level: .notice)

        if file.recordName == "books_meta" {
            UserDefaults.standard.removeObject(forKey: "yd_books_meta")
        }
    }

    // MARK: - Book content files (EPUB/TXT + covers)

    /// Local content + cover files referenced by the current books_meta.json.
    /// Online books carry no local content file, but they DO have a locally
    /// downloaded cover (`<id>_cover.jpg`); sync that too, otherwise restored
    /// online books show a blank cover and never re-download it (the cover path
    /// is non-nil, so `downloadCoverIfNeeded` is skipped on the other device).
    nonisolated private func dynamicBookFilePayloads() async -> [ICloudSyncPayloadFile] {
        Self.bookFilePayloads(await localBooks())
    }

    /// The books whose files sync, as stored on this device: the shelf, and the versions kept
    /// beside its books (`BookStore.syncedBooks`). Empty before the first book is added.
    nonisolated private func localBooks() async -> [ReadingBook] {
        // The merge a pass has just applied is queued on `BookStore`'s queue, not yet on disk:
        // read before it lands, the books it brought are left out of the downloads.
        await BookStore.queuedWritesLanded()
        let url = StorageLocations.booksMetadataFile
        let readingURL = BookStore.readingMetadataFileURL(forShelf: url)
        return Self.storedBooks(at: url) + Self.storedBooks(at: readingURL).filter { $0.versionOf != nil }
    }

    nonisolated private static func storedBooks(at url: URL) -> [ReadingBook] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        do {
            return try JSONDecoder().decode([ReadingBook].self, from: Data(contentsOf: url))
        } catch {
            AppLogger.sync("\(url.lastPathComponent) unreadable; its book files are left out: \(error.localizedDescription)", level: .error)
            return []
        }
    }

    /// The content and cover file records `books` name, each once: every cover first. A cover is
    /// small and the whole shelf shows it; behind hundreds of megabytes of books, a sync cut
    /// short never got to the covers of the books after them.
    nonisolated static func bookFilePayloads(_ books: [ReadingBook]) -> [ICloudSyncPayloadFile] {
        var payloads: [ICloudSyncPayloadFile] = []
        var seen = Set<String>()

        // Content files and covers no longer share a directory: content stays in
        // Documents (the user's own files), covers moved to Application Support.
        // `recordName` still hashes the bare filename, so the relocation does not
        // change any record's sync identity.
        let files = books.flatMap { book in
            syncableFiles(for: book).map { (name: $0.name, url: $0.url, isCover: $0.name == book.coverImagePath) }
        }
        for file in files.filter(\.isCover) + files.filter({ !$0.isCover }) {
            guard !file.name.isEmpty, seen.insert(file.name).inserted else { continue }
            payloads.append(
                ICloudSyncPayloadFile(
                    recordName: "bookfile_" + shortHash(file.name),
                    localURL: file.url
                )
            )
        }
        return payloads
    }

    /// The files iCloud syncs for one book, by name and location: its content file
    /// and, for a book converted at import, the original kept beside it, both only for a
    /// syncable local book; and its cover, for every book. Another device converts its
    /// own copy from the original rather than taking this one's EPUB.
    nonisolated static func syncableFiles(for book: ReadingBook) -> [(name: String, url: URL)] {
        var files: [(name: String, url: URL)] = []
        if let content = syncableContentFilename(for: book) {
            files.append((content, StorageLocations.bookFile(content)))
            if let original = book.convertedOriginalFilename {
                files.append((original, StorageLocations.bookFile(original)))
            }
        }
        if let cover = book.coverImagePath {
            files.append((cover, StorageLocations.coverFile(cover)))
        }
        return files
    }

    nonisolated static func syncableContentFilename(for book: ReadingBook) -> String? {
        guard book.isInBookshelf || book.versionOf != nil else { return nil }
        // Automatic remote caches belong to this device and must never become
        // uploaded book files. Only the explicitly saved offline copy is durable.
        if let remote = book.remoteSource { return remote.offlineFilename }
        return (book.isOnline || book.resolvedPipelineKind == .audio) ? nil : book.contentFilename
    }

    nonisolated private func uploadBookFiles() async throws -> Int {
        let payloads = await dynamicBookFilePayloads()
        guard !payloads.isEmpty else { return 0 }
        await setSync(true, message: localized("正在同步書籍檔案…"))
        var uploaded = 0
        for file in payloads {
            if try await uploadBookFileIfNeeded(file) {
                uploaded += 1
            }
        }
        AppLogger.sync("⟐ bookfiles: \(payloads.count) candidate(s), re-uploaded \(uploaded)", level: .notice)
        return uploaded
    }

    nonisolated private func uploadBookFileIfNeeded(_ file: ICloudSyncPayloadFile) async throws -> Bool {
        guard FileManager.default.fileExists(atPath: file.localURL.path) else { return false }
        // Content files are immutable once imported, so skip anything we already
        // uploaded at the same size.
        let size = ((try? FileManager.default.attributesOfItem(atPath: file.localURL.path))?[.size] as? NSNumber)?.intValue ?? 0
        let marker = "\(file.recordName):\(size)"
        if uploadedBookFileMarkers.contains(marker) { return false }

        let record = try await recordToSave(CKRecord.ID(recordName: file.recordName), type: Self.bookFileRecordType)
        record[Field.filename] = file.localURL.lastPathComponent as NSString
        if let name = file.name { record[Field.name] = name as NSString }
        record[Field.updatedAt] = Date() as NSDate
        record[Field.asset] = CKAsset(fileURL: file.localURL)
        AppLogger.sync("⟐ diskwrite bookfile UPLOAD \(file.localURL.lastPathComponent): \(size) bytes (marker miss)", level: .notice)
        try await saveRecord(record)
        rememberUploadedBookFileMarker(marker)
        return true
    }

    nonisolated private func downloadMissingBookFiles() async throws {
        let books = await localBooks()
        let (fetched, failure) = await fetchMissingFiles(Self.bookFilePayloads(books))
        AppLogger.sync("restore: fetched \(fetched.count) book file(s)", level: .notice)
        await readArrivedPackages(fetched, of: books)
        if let failure { throw failure }
    }

    /// A copy's sidecar does not sync, so a local EPUB that arrived from another device has
    /// none: its package is read once its file is here (unified library 5d-6b, for 系列下一本's
    /// series numbers; the identifiers and language come with it). Copies that already have
    /// one are left as they are.
    nonisolated private func readArrivedPackages(_ fetched: [URL], of books: [ReadingBook]) async {
        let copies = Self.localEPUBs(arrivedAt: fetched, of: books)
        guard !copies.isEmpty, let store = await boundBookStore else { return }
        for copy in copies {
            await ImportedMetadataCapture.captureIfMissing(copy: copy, store: store)
        }
    }

    /// The local EPUB copies whose content file is among `fetched`.
    nonisolated static func localEPUBs(arrivedAt fetched: [URL], of books: [ReadingBook]) -> [ReadingBook] {
        let arrived = Set(fetched.map(\.standardizedFileURL))
        return books.filter {
            $0.source == "local_epub" && $0.remoteSource == nil
                && arrived.contains(StorageLocations.bookFile($0.contentFilename).standardizedFileURL)
        }
    }

    /// The pictures the saved reading backgrounds show — synced like the book files, and
    /// named after the file, so a device writes each under the name its background uses.
    nonisolated static func readerBackgroundPicturePayloads(
        _ backgrounds: [ReaderCustomBackground]
    ) -> [ICloudSyncPayloadFile] {
        var seen = Set<String>()
        var payloads: [ICloudSyncPayloadFile] = []
        for background in backgrounds {
            guard let fileName = background.imageFileName, !fileName.isEmpty,
                  seen.insert(fileName).inserted else { continue }
            do {
                payloads.append(ICloudSyncPayloadFile(
                    recordName: readerBackgroundPicturePrefix + shortHash(fileName),
                    localURL: try ReaderCustomBackgroundStorageManager.shared.fileURL(fileName: fileName)
                ))
            } catch {
                AppLogger.sync("reader background folder unavailable: \(error.localizedDescription)", level: .error)
            }
        }
        return payloads
    }

    nonisolated static func readerStylePictureRecordName(_ id: UUID) -> String {
        readerStylePicturePrefix + id.uuidString.lowercased()
    }

    /// Every picture the synced reading setup rows show, once each.
    nonisolated static func readerStylePictureIDs(referencedBy records: [ReadingSettingSyncRecord]) -> [UUID] {
        var seen = Set<UUID>()
        return records
            .flatMap { ReaderStyleAssetReferences.assetIDs(in: $0.values) }
            .filter { seen.insert($0).inserted }
    }

    /// Of the pictures the reading setup shows, the ones this device sends — those its style
    /// asset store has — and the ones it fetches: the rest. A picture keeps its content
    /// under its ID, as the settings know it; one replaced in 素材庫 (same ID, new picture)
    /// reaches only devices that do not have it yet.
    nonisolated static func readerStylePictureSync(
        referencedBy records: [ReadingSettingSyncRecord],
        stored: [ReaderStyleAsset]
    ) -> (send: [ReaderStyleAsset], fetch: [UUID]) {
        let referenced = readerStylePictureIDs(referencedBy: records)
        let storedByID = Dictionary(stored.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return (
            send: referenced.compactMap { storedByID[$0] },
            fetch: referenced.filter { storedByID[$0] == nil }
        )
    }

    /// Fetches the pictures the reading setup shows that this device lacks into the style
    /// asset store, under the IDs the setup names them by; its revision bump redraws the
    /// reader. One whose device has not sent it yet comes on a later sync.
    nonisolated private func downloadReaderStylePictures(_ ids: [UUID]) async throws {
        guard !ids.isEmpty else { return }
        AppLogger.sync("restore: \(ids.count) style picture(s) missing locally; fetching", level: .notice)
        for id in ids {
            let recordName = Self.readerStylePictureRecordName(id)
            let record: CKRecord
            do {
                record = try await fetchRecord(CKRecord.ID(recordName: recordName))
            } catch {
                if isRecordNotFound(error) {
                    AppLogger.sync("⟐ style picture \(recordName) not in iCloud yet", level: .notice)
                    continue
                }
                throw error
            }
            guard let asset = record[Field.asset] as? CKAsset, let assetURL = asset.fileURL else {
                AppLogger.sync("⟐ style picture \(recordName) has no file", level: .error)
                continue
            }
            // A picture that cannot be stored leaves its rule without it, as before this
            // sync; the others still arrive.
            do {
                let data = try Data(contentsOf: assetURL)
                let name = (record[Field.name] as? String) ?? id.uuidString
                try await ReaderStyleAssetStore.shared.importSyncedImage(id: id, data: data, name: name)
                // Stored re-encoded: noted as sent at its own size, so the next sync does
                // not send it back.
                let storedURL = try await ReaderStyleAssetStore.shared.imageFileURL(for: id)
                let size = try FileManager.default.attributesOfItem(atPath: storedURL.path)[.size] as? NSNumber
                rememberUploadedBookFileMarker("\(recordName):\(size?.intValue ?? 0)")
            } catch {
                AppLogger.sync("⟐ style picture \(recordName) not stored: \(error)", level: .error)
            }
        }
    }

    /// `fetchMissingFiles`, throwing what failed.
    nonisolated private func downloadMissingFiles(_ files: [ICloudSyncPayloadFile]) async throws -> [URL] {
        let (fetched, failure) = await fetchMissingFiles(files)
        if let failure { throw failure }
        return fetched
    }

    /// Whether what failed for one file is CloudKit itself being out of reach, so the files after
    /// it would fail too.
    nonisolated static func stopsFileDownloads(_ error: any Error) -> Bool {
        guard let code = (error as? CKError)?.code else { return error is CancellationError }
        switch code {
        case .networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited, .zoneBusy,
             .notAuthenticated, .accountTemporarilyUnavailable, .operationCancelled:
            return true
        default:
            return false
        }
    }

    /// Fetches each of `files` this device does not have. One that fails does not keep the others
    /// from coming: until 3.0.4 the first did, on every sync, for every file after it.
    /// - Returns: where those that arrived were written, and the first failure.
    nonisolated private func fetchMissingFiles(_ files: [ICloudSyncPayloadFile]) async -> (fetched: [URL], failure: (any Error)?) {
        let missing = files.filter { !FileManager.default.fileExists(atPath: $0.localURL.path) }
        guard !missing.isEmpty else { return ([], nil) }
        AppLogger.sync("restore: \(missing.count) file(s) missing locally; fetching", level: .notice)
        var fetched: [URL] = []
        var failure: (any Error)?
        for file in missing {
            do {
                try Task.checkCancellation()
                let record = try await fetchRecord(CKRecord.ID(recordName: file.recordName))
                guard let asset = record[Field.asset] as? CKAsset, let assetURL = asset.fileURL else { continue }
                let data = try Data(contentsOf: assetURL)
                try FileManager.default.createDirectory(
                    at: file.localURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try data.write(to: file.localURL, options: .atomic)
                // A restored cover replaces a file the shelf may have found missing.
                CoverImagePipeline.shared.invalidateBookCover(at: file.localURL)
                rememberUploadedBookFileMarker("\(file.recordName):\(data.count)")
                fetched.append(file.localURL)
            } catch {
                if isRecordNotFound(error) { continue }
                AppLogger.sync("restore: a file could not be fetched", error: error, context: ["file": file.recordName])
                failure = failure ?? error
                if Self.stopsFileDownloads(error) { break }
            }
        }
        return (fetched, failure)
    }

    nonisolated private var uploadedBookFileMarkers: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: Self.uploadedBookFilesKey) ?? [])
    }

    nonisolated private func rememberUploadedBookFileMarker(_ marker: String) {
        var markers = uploadedBookFileMarkers
        markers.insert(marker)
        UserDefaults.standard.set(Array(markers), forKey: Self.uploadedBookFilesKey)
    }

    nonisolated private static func shortHash(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8)).map { String($0, radix: 16, uppercase: false) }.map { $0.count == 1 ? "0" + $0 : $0 }.joined()
    }

    nonisolated private func saveManifest(_ manifest: ICloudSyncManifest) async throws {
        let record = try await recordToSave(CKRecord.ID(recordName: Self.manifestRecordName), type: Self.manifestRecordType)
        record[Field.deviceId] = manifest.deviceId as NSString
        record[Field.deviceName] = manifest.deviceName as NSString
        record[Field.backupDate] = manifest.backupDate as NSDate
        record[Field.appVersion] = manifest.appVersion as NSString
        try await saveRecord(record)
    }

    nonisolated private func fetchManifestIfExists() async throws -> ICloudSyncManifest? {
        do {
            let record = try await fetchRecord(CKRecord.ID(recordName: Self.manifestRecordName))
            return manifest(from: record)
        } catch {
            if isRecordNotFound(error) { return nil }
            throw error
        }
    }

    nonisolated private func manifest(from record: CKRecord) -> ICloudSyncManifest? {
        guard let deviceId = record[Field.deviceId] as? String,
              let deviceName = record[Field.deviceName] as? String,
              let backupDate = record[Field.backupDate] as? Date
        else {
            return nil
        }
        let appVersion = record[Field.appVersion] as? String ?? ""
        return ICloudSyncManifest(
            deviceId: deviceId,
            deviceName: deviceName,
            backupDate: backupDate,
            appVersion: appVersion
        )
    }

    nonisolated private func fetchRecord(_ recordID: CKRecord.ID) async throws -> CKRecord {
        let database = try database
        return try await withCheckedThrowingContinuation { continuation in
            database.fetch(withRecordID: recordID) { record, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                if let record {
                    continuation.resume(returning: record)
                } else {
                    continuation.resume(throwing: CKError(.unknownItem))
                }
            }
        }
    }

    /// A record's change tag, without its fields: an empty `desiredKeys` leaves every field
    /// behind, the asset with it, so a blob of any size costs one small round trip. Nil when
    /// there is no such record.
    nonisolated private func fetchRecordChangeTag(_ recordID: CKRecord.ID) async throws -> String? {
        try await fetchRecordWithoutFields(recordID)?.recordChangeTag
    }

    /// The record a save goes over: the stored one, fetched without its fields — the save
    /// replaces them, and an asset runs to tens of megabytes — or a new one when there is
    /// none. Any other failure is thrown.
    ///
    /// Until 3.0.0 (143) every upload fetched the whole record and dropped the fetch's error
    /// (`try?`): a fetch that failed for any reason made a new record, whose save over the
    /// stored one can only fail (`serverRecordChanged`) — after the upload had written its
    /// file, on every pass.
    nonisolated private func recordToSave(_ recordID: CKRecord.ID, type: CKRecord.RecordType) async throws -> CKRecord {
        try await fetchRecordWithoutFields(recordID) ?? CKRecord(recordType: type, recordID: recordID)
    }

    /// A record with its change tag and none of its fields; nil when there is no such record.
    nonisolated private func fetchRecordWithoutFields(_ recordID: CKRecord.ID) async throws -> CKRecord? {
        let database = try database
        return try await withCheckedThrowingContinuation { continuation in
            let operation = CKFetchRecordsOperation(recordIDs: [recordID])
            operation.desiredKeys = []
            // Both blocks run on the operation's own serial queue: the record's result
            // first, when it has one, then the operation's.
            var outcome: Result<CKRecord?, Error>?
            operation.perRecordResultBlock = { _, result in
                switch result {
                case .success(let record):
                    outcome = .success(record)
                case .failure(let error):
                    outcome = self.isRecordNotFound(error) ? .success(nil) : .failure(error)
                }
            }
            operation.fetchRecordsResultBlock = { result in
                if let outcome {
                    continuation.resume(with: outcome)
                } else if case .failure(let error) = result {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: nil)
                }
            }
            database.add(operation)
        }
    }

    nonisolated private func deleteRecordIfExists(_ recordID: CKRecord.ID) async throws {
        do {
            try await deleteRecord(recordID)
        } catch {
            if isRecordNotFound(error) { return }
            throw error
        }
    }

    nonisolated private func deleteRecord(_ recordID: CKRecord.ID) async throws {
        let database = try database
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            database.delete(withRecordID: recordID) { _, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    /// Every save the sync makes: through `uploadThrottle`, which refuses it while CloudKit
    /// has said to hold uploads (a full iCloud, a retry time) and learns from its outcome.
    nonisolated private func saveRecord(_ record: CKRecord) async throws {
        let database = try database
        try await uploadThrottle.send {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                database.save(record) { _, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: ())
                    }
                }
            }
        }
    }

    nonisolated private func fileRecordID(_ name: String) -> CKRecord.ID {
        CKRecord.ID(recordName: "sync_file_\(name)")
    }

    nonisolated private func isRecordNotFound(_ error: Error) -> Bool {
        guard let ckError = error as? CKError else { return false }
        return ckError.code == .unknownItem || ckError.code == .zoneNotFound
    }

    nonisolated private func hasLocalSyncableData(files: [ICloudSyncPayloadFile]) -> Bool {
        files.contains { file in
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.localURL.path),
                  let size = attributes[.size] as? NSNumber else {
                return false
            }
            return size.intValue > 2
        }
    }

    nonisolated private func makeManifest(date: Date) async -> ICloudSyncManifest {
        let deviceName = await MainActor.run { PlatformApp.deviceName }
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        return ICloudSyncManifest(
            deviceId: Self.deviceId,
            deviceName: deviceName,
            backupDate: date,
            appVersion: appVersion
        )
    }

    @MainActor
    private func setSync(_ syncing: Bool, message: String) {
        isSyncing = syncing
        statusMessage = message
    }
}

/// One `beginBackgroundTask` for `syncOnTheWayToTheBackground`, ended exactly once: by the
/// sync finishing, or by iOS taking the time back — which also cancels the sync, so it stops
/// at its next step instead of being suspended in the middle of one.
@MainActor
private final class ICloudSyncBackgroundTimeLease {
    private var identifier: PlatformBackgroundTask.ID = .invalid
    var work: Task<Void, Never>?

    func begin() {
        identifier = PlatformBackgroundTask.begin(withName: "iCloud sync") { [self] in
            MainActor.assumeIsolated {
                AppLogger.sync("sync(background): background time ran out; cancelling it", level: .error)
                work?.cancel()
                end()
            }
        }
        if identifier == .invalid {
            // iOS granted no background time: the sync still runs, as it did before it
            // had a lease, for as long as the app does.
            AppLogger.sync("sync(background): no background time granted", level: .notice)
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        PlatformBackgroundTask.end(identifier)
        identifier = .invalid
    }
}
