import Combine
import CryptoKit
import FirebaseAuth
import FirebaseFirestore
import Foundation
import os
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif


@MainActor
final class FirestoreSyncManager: ObservableObject {
    static let shared = FirestoreSyncManager()

    enum SyncState: Equatable {
        case idle
        case syncing
        case synced(Date)
        case failed(String)
    }

    @Published private(set) var state: SyncState = .idle

    private let db = Firestore.firestore()
    private var cancellables = Set<AnyCancellable>()
    private var pushWorkItems: [String: Task<Void, Never>] = [:]
    private var pendingPositions: [String: SyncedReadingPosition] = [:]
    private var bookStore: BookStore?
    private var isApplyingRemote = false
    private var isSyncing = false
    private var profileUploadTask: Task<Void, Error>?

    // Collections whose local shadow must be cleared when the account changes.
    private static let shadowCollections = [
        "books", "bookSources", "replaceRules", "rssSources", "rssFolders", "rssArticleStatuses"
    ]

    /// Master switch for Firestore *data* sync (books / sources / replace rules /
    /// RSS / reading positions). It is OFF: data sync is handled by iCloud
    /// (CloudKit) manual backup/restore, which — unlike Firestore — also syncs the
    /// binary book files (EPUB/TXT content + cover images) via CKAsset. Firestore
    /// stays wired for auth + profile only. Flip this to `true` only if data sync is
    /// reworked onto Firestore + Firebase Storage (e.g. for an Android client).
    static let dataSyncEnabled = false

    private init() {
        // The auth facade publishes its restored account to GlobalSettings in
        // init. Finish that construction before observing settings; otherwise
        // schedulePush re-enters FirebaseAuthManager.shared's dispatch_once.
        _ = FirebaseAuthManager.shared
        observeSharedStores()
    }

    var statusTitle: String {
        switch state {
        case .idle:
            return localized("等待同步")
        case .syncing:
            return localized("正在同步")
        case .synced:
            return localized("已同步")
        case .failed:
            return localized("同步失敗")
        }
    }

    var lastSyncDate: Date? {
        if case .synced(let date) = state { return date }
        return UserDefaults.standard.object(forKey: "yd_firestore_last_sync_at") as? Date
    }

    func bind(bookStore: BookStore) {
        guard self.bookStore !== bookStore else { return }
        self.bookStore = bookStore

        bookStore.shelfPublisher
            .dropFirst()
            .sink { [weak self] _ in
                self?.schedulePush("books") { try await self?.pushBooks() }
            }
            .store(in: &cancellables)
    }

    /// Pull remote state, then push local changes. Coalesces concurrent callers.
    func syncAfterSignIn() async {
        guard FirebaseAuthManager.shared.isAuthenticated else { return }
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            state = .syncing
            try await pullAll()
            try await pushAll()
            markSynced()
        } catch {
            state = .failed(error.localizedDescription)
            AppLogger.sync("account sync failed: \(error.localizedDescription)", level: .error)
        }
    }

    /// Called right after an iCloud (CloudKit) restore overwrites the local files.
    /// Reloads the bound stores from disk so the bookshelf updates without a relaunch (the
    /// restore hands the sources to their store itself, `BookSourceStore.restoreLibrary`).
    /// When Firestore data sync is enabled (future Android), it also makes
    /// the restored data authoritative by clearing the shadow and force-pushing, so
    /// remote tombstones can't re-delete it. With data sync off (current default),
    /// it just refreshes the live UI — iCloud stays the single source of truth.
    func adoptRestoredLocalData() async {
        await bookStore?.reloadFromDisk()
        ReplaceRuleStore.shared.reloadFromDisk()
        AppLogger.sync("adopt: reloaded local stores from restored files", level: .notice)

        guard Self.dataSyncEnabled, FirebaseAuthManager.shared.isAuthenticated, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        resetLocalSyncState()
        do {
            state = .syncing
            try await pushAll()
            markSynced()
            AppLogger.sync("adopt: force-pushed restored data to Firestore as authoritative", level: .notice)
        } catch {
            state = .failed(error.localizedDescription)
            AppLogger.sync("adopt: force-push failed: \(error.localizedDescription)", level: .error)
        }
    }

    /// Clears the local sync bookkeeping so a different account re-syncs cleanly.
    func resetLocalSyncState() {
        pushWorkItems.values.forEach { $0.cancel() }
        pushWorkItems.removeAll()
        pendingPositions.removeAll()
        SyncShadowStore.clearAll(collections: Self.shadowCollections + ["readingPositions"])
        UserDefaults.standard.removeObject(forKey: "yd_firestore_last_sync_at")
        UserDefaults.standard.removeObject(forKey: "yd_firestore_profile_hash")
        UserDefaults.standard.removeObject(forKey: "yd_firestore_profile_created_at")
        state = .idle
    }

    // MARK: - Profile

    func upsertCurrentProfile(provider: String? = nil) async throws {
        // The debounce may be cancelled by another settings edit. Keep an
        // already-started server write serialized so an older nickname cannot
        // finish after, and overwrite, a newer successful upload.
        if let inFlight = profileUploadTask {
            try await inFlight.value
            try Task.checkCancellation()
            return try await upsertCurrentProfile(provider: provider)
        }
        let task = Task { @MainActor in
            defer { self.profileUploadTask = nil }
            try await self.uploadProfileSnapshot(provider: provider)
        }
        profileUploadTask = task
        try await task.value
    }

    private func uploadProfileSnapshot(provider: String?) async throws {
        guard let account = FirebaseAuthManager.shared.accountUser else { return }
        let uid = account.uid
        let settings = GlobalSettings.shared
        let photoURL = settings.accountPhotoURL.isEmpty ? (account.photoURL ?? "") : settings.accountPhotoURL
        let preferences = ReaderPreferences.current(settings: settings)
        let resolvedProvider = provider ?? settings.accountProvider
        let displayName = settings.accountDisplayName
        let email = settings.accountEmail
        let nameEdit = AccountDisplayNameEdits().edit(for: uid)
        let backend = AccountBackendRouter.shared.current

        // Skip the write entirely when nothing the profile cares about changed.
        let fingerprint = stableHash(ProfileFingerprint(
            displayName: displayName,
            email: email,
            provider: resolvedProvider,
            photoURL: photoURL,
            preferences: preferences
        ))
        if nameEdit?.needsUpload != true,
           UserDefaults.standard.string(forKey: "yd_firestore_profile_hash") == fingerprint {
            return
        }

        let createdAt = try await resolveProfileCreatedAt(uid: uid)
        try Task.checkCancellation()
        guard FirebaseAuthManager.shared.uid == uid else { throw AccountBackendError.notAuthenticated }
        let profile = UserProfile(
            uid: uid,
            displayName: displayName,
            email: email,
            provider: resolvedProvider,
            photoURL: photoURL.isEmpty ? nil : photoURL,
            createdAt: createdAt,
            updatedAt: Date(),
            preferences: preferences
        )
        try await backend.upsertProfile(profile)
        guard FirebaseAuthManager.shared.uid == uid else { throw AccountBackendError.notAuthenticated }
        AccountDisplayNameEdits().acknowledge(nameEdit, for: uid)
        UserDefaults.standard.set(fingerprint, forKey: "yd_firestore_profile_hash")
    }

    private func resolveProfileCreatedAt(uid: String) async throws -> Date {
        if let cached = UserDefaults.standard.object(forKey: "yd_firestore_profile_created_at") as? Date {
            return cached
        }
        let existing = try await AccountBackendRouter.shared.current.fetchProfile(uid: uid)
        guard FirebaseAuthManager.shared.uid == uid else { throw AccountBackendError.notAuthenticated }
        let createdAt = existing?.createdAt ?? Date()
        UserDefaults.standard.set(createdAt, forKey: "yd_firestore_profile_created_at")
        return createdAt
    }

    func uploadAvatar(data: Data) async throws -> URL {
        guard FirebaseAuthManager.shared.uid != nil else {
            throw AuthFlowError.missingFirebaseUser
        }
        let url = try await AccountBackendRouter.shared.current.uploadAvatar(data: data)
        GlobalSettings.shared.accountPhotoURL = url.absoluteString
        // Force the profile fingerprint to refresh on the next upsert.
        UserDefaults.standard.removeObject(forKey: "yd_firestore_profile_hash")
        return url
    }

    // MARK: - Reading position (debounced)

    /// `textVersion`: the converted text the position indexes (`ConvertedTextVersions`).
    /// `txtIndex`: the TXT chapter index it counts in (`TXTIndexIdentity`).
    /// `countsPictures`, `offsetSpace`: the file's stamps (`ReadingPositionSyncItem`).
    func scheduleReadingPositionPush(_ position: CoreTextReadingPosition, for bookId: String, textVersion: Int? = nil,
                                     txtIndex: String? = nil, countsPictures: Bool? = nil, offsetSpace: Int? = nil) {
        pendingPositions[bookId] = SyncedReadingPosition(position: position, textVersion: textVersion, txtIndex: txtIndex,
                                                         countsPictures: countsPictures, offsetSpace: offsetSpace)
        schedulePush("position-\(bookId)") { [weak self] in
            guard let self, let pending = self.pendingPositions[bookId] else { return }
            self.pendingPositions[bookId] = nil
            try self.writeReadingPosition(pending, for: bookId)
        }
    }

    /// Synchronous on purpose: Firestore queues the write locally and sends it when it can.
    /// Awaiting `setData`'s async form would wait for the server's ack, which offline never comes.
    private func writeReadingPosition(_ position: SyncedReadingPosition, for bookId: String) throws {
        guard let uid = FirebaseAuthManager.shared.uid else { return }
        let stamped = position.countsPictures != nil || position.offsetSpace != nil
        let envelope = SyncEnvelope(id: bookId, value: position.position, updatedAt: Date(), textVersion: position.textVersion,
                                    txtIndex: position.txtIndex, countsPictures: position.countsPictures,
                                    offsetSpace: position.offsetSpace,
                                    stampedAt: stamped ? SyncedReadingPosition.stampedAt(position.position) : nil)
        var payload = try Firestore.Encoder().encode(envelope)
        // A merge keeps keys the write leaves out: an unstamped position must not inherit the
        // stamp of the one it replaces, nor a place out of 整章翻譯 the translation offset of the
        // one before (`value` is merged key by key).
        payload["textVersion"] = position.textVersion.map { $0 as Any } ?? FieldValue.delete()
        payload["txtIndex"] = position.txtIndex.map { $0 as Any } ?? FieldValue.delete()
        payload["countsPictures"] = position.countsPictures.map { $0 as Any } ?? FieldValue.delete()
        payload["offsetSpace"] = position.offsetSpace.map { $0 as Any } ?? FieldValue.delete()
        payload["stampedAt"] = envelope.stampedAt.map { $0 as Any } ?? FieldValue.delete()
        if position.position.translationOffset == nil, var value = payload["value"] as? [String: Any] {
            value["translationOffset"] = FieldValue.delete()
            payload["value"] = value
        }
        userDocument(uid).collection("readingPositions").document(bookId).setData(payload, merge: true, completion: nil)
    }

    // MARK: - Account deletion

    func deleteRemoteData(uid: String) async throws {
        // Direct route only. Gateway account deletion is orchestrated by
        // `FirebaseAuthManager.deleteAccount` through POST /v1/account/delete.
        try await AccountBackendRouter.shared.firebase.deleteRemoteData(uid: uid)
    }

    // MARK: - Store observation

    private func observeSharedStores() {
        NotificationCenter.default.publisher(for: .platformAppDidBecomeActive)
            .sink { [weak self] _ in
                guard AccountDisplayNameEdits().pendingName(for: GlobalSettings.shared.accountUserIdentifier) != nil else { return }
                self?.schedulePush("profile") { try await self?.upsertCurrentProfile() }
            }
            .store(in: &cancellables)

        // After the library is read: the read is applied as a change of the published array,
        // and must not count as an edit to push.
        BookSourceStore.shared.whenLoaded { [weak self] _ in
            guard let self else { return }
            BookSourceStore.shared.sourcesPublisher
                .dropFirst()
                .sink { [weak self] _ in
                    self?.schedulePush("bookSources") { try await self?.pushBookSources() }
                }
                .store(in: &self.cancellables)
        }

        ReplaceRuleStore.shared.$rules
            .dropFirst()
            .sink { [weak self] _ in
                self?.schedulePush("replaceRules") { try await self?.pushReplaceRules() }
            }
            .store(in: &cancellables)

        RSSStore.shared.$sources
            .dropFirst()
            .sink { [weak self] _ in
                self?.schedulePush("rss") { try await self?.pushRSS() }
            }
            .store(in: &cancellables)

        RSSStore.shared.$folders
            .dropFirst()
            .sink { [weak self] _ in
                self?.schedulePush("rss") { try await self?.pushRSS() }
            }
            .store(in: &cancellables)

        observeProfileSettings()
    }

    /// Schedules a profile push when a setting the profile carries changes. It used to
    /// listen to `GlobalSettings.objectWillChange` — every setting, the brightness slider's
    /// every tick included. `withObservationTracking` reports the first change to what the
    /// closure reads, once; the handler re-arms after hopping to the main actor, where the
    /// new values are in place (the callback itself runs before the change lands).
    private func observeProfileSettings() {
        withObservationTracking {
            let settings = GlobalSettings.shared
            _ = settings.accountPhotoURL
            _ = settings.accountProvider
            _ = settings.accountDisplayName
            _ = settings.accountEmail
            _ = ReaderPreferences.current(settings: settings)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.schedulePush("profile") { try await self.upsertCurrentProfile() }
                self.observeProfileSettings()
            }
        }
    }

    private func schedulePush(_ key: String, operation: @escaping @MainActor () async throws -> Void) {
        guard FirebaseAuthManager.shared.isAuthenticated, !isApplyingRemote else { return }
        // Data sync is off (data lives in iCloud); only the account profile syncs.
        guard Self.dataSyncEnabled || key == "profile" else { return }
        pushWorkItems[key]?.cancel()
        if key == "profile", AccountDisplayNameEdits().pendingName(for: GlobalSettings.shared.accountUserIdentifier) != nil {
            state = .syncing
        }
        pushWorkItems[key] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            do {
                try await operation()
                guard !Task.isCancelled else { return }
                self?.markSynced()
            } catch {
                guard !Task.isCancelled else { return }
                self?.state = .failed(error.localizedDescription)
                AppLogger.sync("push \(key) failed: \(error.localizedDescription)", level: .error)
            }
        }
    }

    // MARK: - Pull

    private func pullAll() async throws {
        guard let uid = FirebaseAuthManager.shared.uid else { return }
        // Do not suppress local edits while a network request is in flight.
        let nameEdit = AccountDisplayNameEdits().edit(for: uid)
        let profile = try await AccountBackendRouter.shared.current.fetchProfile(uid: uid)
        guard FirebaseAuthManager.shared.uid == uid else { throw AccountBackendError.notAuthenticated }
        isApplyingRemote = true
        defer { isApplyingRemote = false }

        let userRef = userDocument(uid)
        if let profile {
            guard profile.uid == uid else { throw AccountBackendError.invalidResponse }
            GlobalSettings.shared.applyFirebaseProfile(
                profile,
                preservingDisplayName: nameEdit != AccountDisplayNameEdits().edit(for: uid)
            )
            UserDefaults.standard.set(profile.createdAt, forKey: "yd_firestore_profile_created_at")
        }

        // Data lives in iCloud; Firestore keeps only the account profile (above).
        guard Self.dataSyncEnabled else {
            AppLogger.sync("pull: data sync disabled — profile only, leaving local data (iCloud is source of truth)", level: .notice)
            return
        }

        if let store = bookStore {
            migrateBookShadowHashes(local: store.syncedBooks)
            let bookMutationRevision = store.mutationRevision
            let merged = try await pullCollection(
                ReadingBook.self,
                key: "books",
                collection: userRef.collection("books"),
                local: store.syncedBooks,
                id: { $0.id.uuidString },
                hash: { [weak self] in self?.stableHash($0.hashedForSync()) ?? "" },
                fallbackUpdatedAt: { $0.lastOpenedDate ?? $0.addedDate }
            )
            // The iCloud merge's path: encoded off the main thread, its write queued without
            // the main thread waiting behind the writes already queued.
            var applied = false
            if let snapshot = store.snapshotForSync(merged, expectedMutationRevision: bookMutationRevision) {
                let prepared = try await BookStore.encodeSyncSnapshot(snapshot)
                applied = store.applySyncSnapshot(prepared)
            }
            if !applied {
                AppLogger.sync("pull: books changed locally during the merge; keeping them for the next sync", level: .notice)
            }
        }

        if let positions = try await fetchEnvelopes(CoreTextReadingPosition.self, at: userRef.collection("readingPositions")) {
            JSONFileReadingPositionStore.replacePositionsFromSync(positions.mapValues {
                SyncedReadingPosition(remote: $0.value, textVersion: $0.textVersion, txtIndex: $0.txtIndex,
                                      countsPictures: $0.countsPictures, offsetSpace: $0.offsetSpace, stampedAt: $0.stampedAt)
            })
        }

        // On the main actor: reading `sources` before the library file is read waits there.
        let sourceSnapshot = try await BookSourceStore.shared.loadedSnapshot()
        let mergedSources = try await pullCollection(
            BookSource.self,
            key: "bookSources",
            collection: userRef.collection("bookSources"),
            local: sourceSnapshot.sources,
            id: { $0.id.uuidString },
            hash: { [weak self] in self?.stableHash($0) ?? "" },
            fallbackUpdatedAt: { Date(timeIntervalSince1970: TimeInterval(max($0.lastUpdateTime, 0)) / 1000) }
        )
        if try await !BookSourceStore.shared.replaceSourcesFromSync(
            mergedSources, expectedMutationRevision: sourceSnapshot.mutationRevision
        ) {
            AppLogger.sync("pull: sources changed locally during the merge; keeping them for the next sync", level: .notice)
        }

        let mergedRules = try await pullCollection(
            ReplaceRule.self,
            key: "replaceRules",
            collection: userRef.collection("replaceRules"),
            local: ReplaceRuleStore.shared.rules,
            id: { $0.id },
            hash: { [weak self] in self?.stableHash($0) ?? "" },
            fallbackUpdatedAt: { _ in .distantPast }
        )
        ReplaceRuleStore.shared.replaceRulesFromSync(mergedRules)

        let mergedRSSSources = try await pullCollection(
            RSSSource.self,
            key: "rssSources",
            collection: userRef.collection("rssSources"),
            local: RSSStore.shared.sources,
            id: { $0.id },
            hash: { [weak self] in self?.stableHash($0) ?? "" },
            fallbackUpdatedAt: { Date(timeIntervalSince1970: max($0.lastUpdateTime, 0)) }
        )
        let mergedRSSFolders = try await pullCollection(
            RSSFolder.self,
            key: "rssFolders",
            collection: userRef.collection("rssFolders"),
            local: RSSStore.shared.folders,
            id: { $0.id },
            hash: { [weak self] in self?.stableHash($0) ?? "" },
            fallbackUpdatedAt: { _ in .distantPast }
        )
        let mergedRSSStatuses = try await pullCollection(
            RSSArticleStatus.self,
            key: "rssArticleStatuses",
            collection: userRef.collection("rssArticleStatuses"),
            local: RSSStore.shared.firestoreArticleStatusesSnapshot,
            id: { $0.articleId },
            hash: { [weak self] in self?.stableHash($0) ?? "" },
            fallbackUpdatedAt: { $0.lastOpenedAt ?? .distantPast }
        )
        RSSStore.shared.replaceFromSync(
            sources: mergedRSSSources,
            folders: mergedRSSFolders,
            articleStatuses: mergedRSSStatuses
        )
    }

    /// Fetches a collection, merges with local using last-write-wins + tombstones,
    /// persists the resulting shadow, and returns the merged values.
    private func pullCollection<T: Codable>(
        _ type: T.Type,
        key: String,
        collection: CollectionReference,
        local: [T],
        id: (T) -> String,
        hash: (T) -> String,
        fallbackUpdatedAt: (T) -> Date
    ) async throws -> [T] {
        let remote = try await fetchRecords(T.self, at: collection)
        let shadow = SyncShadowStore.load(key)
        let result = FirestoreSyncMerge.merge(
            local: local,
            remote: remote,
            shadow: shadow,
            id: id,
            hash: hash,
            fallbackUpdatedAt: fallbackUpdatedAt
        )
        SyncShadowStore.save(key, result.shadow)
        return result.values
    }

    // MARK: - Push

    private func pushAll() async throws {
        try await upsertCurrentProfile()
        // Data lives in iCloud; don't push books/sources/rules/RSS to Firestore.
        guard Self.dataSyncEnabled else { return }
        try await pushBooks()
        try await pushBookSources()
        try await pushReplaceRules()
        try await pushRSS()
    }

    private func pushBooks() async throws {
        guard let uid = FirebaseAuthManager.shared.uid, let bookStore else { return }
        migrateBookShadowHashes(local: bookStore.syncedBooks)
        let stripped = bookStore.syncedBooks.map { $0.strippedForSync() }
        try await pushCollection(
            stripped,
            key: "books",
            collection: userDocument(uid).collection("books"),
            id: { $0.id.uuidString },
            hash: { [weak self] in self?.stableHash($0.hashedForSync()) ?? "" }
        )
    }

    private func pushBookSources() async throws {
        guard let uid = FirebaseAuthManager.shared.uid else { return }
        try await pushCollection(
            try await BookSourceStore.shared.loadedSnapshot().sources,
            key: "bookSources",
            collection: userDocument(uid).collection("bookSources"),
            id: { $0.id.uuidString },
            hash: { [weak self] in self?.stableHash($0) ?? "" }
        )
    }

    private func pushReplaceRules() async throws {
        guard let uid = FirebaseAuthManager.shared.uid else { return }
        try await pushCollection(
            ReplaceRuleStore.shared.rules,
            key: "replaceRules",
            collection: userDocument(uid).collection("replaceRules"),
            id: { $0.id },
            hash: { [weak self] in self?.stableHash($0) ?? "" }
        )
    }

    private func pushRSS() async throws {
        guard let uid = FirebaseAuthManager.shared.uid else { return }
        let userRef = userDocument(uid)
        try await pushCollection(
            RSSStore.shared.sources,
            key: "rssSources",
            collection: userRef.collection("rssSources"),
            id: { $0.id },
            hash: { [weak self] in self?.stableHash($0) ?? "" }
        )
        try await pushCollection(
            RSSStore.shared.folders,
            key: "rssFolders",
            collection: userRef.collection("rssFolders"),
            id: { $0.id },
            hash: { [weak self] in self?.stableHash($0) ?? "" }
        )
        try await pushCollection(
            RSSStore.shared.firestoreArticleStatusesSnapshot,
            key: "rssArticleStatuses",
            collection: userRef.collection("rssArticleStatuses"),
            id: { $0.articleId },
            hash: { [weak self] in self?.stableHash($0) ?? "" }
        )
    }

    /// Upserts only items whose content changed, and writes tombstones for items
    /// deleted locally. Never hard-deletes remote docs that this device hasn't seen,
    /// so concurrent additions on another device are preserved.
    private func pushCollection<T: Encodable>(
        _ values: [T],
        key: String,
        collection: CollectionReference,
        id: (T) -> String,
        hash: (T) -> String
    ) async throws {
        var shadow = SyncShadowStore.load(key)
        let localIDs = Set(values.map(id))
        var operations: [(DocumentReference, [String: Any])] = []
        let now = Date()

        for value in values {
            let docID = id(value)
            let contentHash = hash(value)
            if let entry = shadow[docID], !entry.deleted, entry.hash == contentHash {
                continue // unchanged
            }
            var payload = try Firestore.Encoder().encode(value)
            payload["updatedAt"] = Timestamp(date: now)
            payload["deleted"] = false
            operations.append((collection.document(docID), payload))
            shadow[docID] = SyncShadowEntry(updatedAt: now, hash: contentHash, deleted: false)
        }

        for (docID, entry) in shadow where !entry.deleted && !localIDs.contains(docID) {
            operations.append((collection.document(docID), ["deleted": true, "updatedAt": Timestamp(date: now)]))
            shadow[docID] = SyncShadowEntry(updatedAt: now, hash: "", deleted: true)
        }

        try await commitInChunks(operations)
        SyncShadowStore.save(key, shadow)
    }

    private func commitInChunks(_ operations: [(DocumentReference, [String: Any])]) async throws {
        guard !operations.isEmpty else { return }
        let chunkSize = 450 // Firestore batch limit is 500
        var index = 0
        while index < operations.count {
            let slice = operations[index..<min(index + chunkSize, operations.count)]
            let batch = db.batch()
            for (ref, data) in slice {
                batch.setData(data, forDocument: ref, merge: true)
            }
            try await batch.commit()
            index += chunkSize
        }
    }

    // MARK: - Fetch helpers

    private func fetchRecords<T: Codable>(_ type: T.Type, at collection: CollectionReference) async throws -> [FirestoreSyncRecord<T>] {
        let snapshot = try await collection.getDocuments()
        return snapshot.documents.map { document in
            let deleted = (document.get("deleted") as? Bool) ?? false
            let updatedAt = (document.get("updatedAt") as? Timestamp)?.dateValue() ?? .distantPast
            let value = deleted ? nil : try? document.data(as: T.self)
            return FirestoreSyncRecord(id: document.documentID, value: value, updatedAt: updatedAt, deleted: deleted)
        }
    }

    private func fetchEnvelopes<T: Codable>(_ type: T.Type, at collection: CollectionReference) async throws
        -> [String: SyncEnvelope<T>]? {
        let snapshot = try await collection.getDocuments()
        guard !snapshot.documents.isEmpty else { return nil }
        var result: [String: SyncEnvelope<T>] = [:]
        for document in snapshot.documents {
            if (document.get("deleted") as? Bool) == true { continue }
            if let envelope = try? document.data(as: SyncEnvelope<T>.self) {
                result[document.documentID] = envelope
            } else if let value = try? document.data(as: T.self) {
                result[document.documentID] = SyncEnvelope(id: document.documentID, value: value, updatedAt: .distantPast)
            }
        }
        return result
    }

    private func userDocument(_ uid: String) -> DocumentReference {
        db.collection("users").document(uid)
    }

    private func markSynced() {
        guard AccountDisplayNameEdits().pendingName(for: GlobalSettings.shared.accountUserIdentifier) == nil else {
            state = .syncing
            return
        }
        let date = Date()
        UserDefaults.standard.set(date, forKey: "yd_firestore_last_sync_at")
        state = .synced(date)
    }

    /// The books shadow, pull's and push's, rehashed once without device-local state
    /// (`BookSyncHashMigration`).
    private func migrateBookShadowHashes(local: [ReadingBook]) {
        BookSyncHashMigration.runOnce(
            shadowKey: "books",
            local: local,
            oldHash: { [weak self] in self?.stableHash(BookSyncHashMigration.legacyHashedBook($0)) ?? "" },
            newHash: { [weak self] in self?.stableHash($0.hashedForSync()) ?? "" }
        )
    }

    /// Deterministic content hash used for change detection (stable across launches).
    private func stableHash<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(value) else { return UUID().uuidString }
        return SHA256.hash(data: data).map { String($0, radix: 16, uppercase: false) }.map { $0.count == 1 ? "0" + $0 : $0 }.joined()
    }
}

private struct ProfileFingerprint: Encodable {
    var displayName: String
    var email: String
    var provider: String
    var photoURL: String
    var preferences: ReaderPreferences
}

private struct SyncEnvelope<T: Codable>: Codable {
    var id: String
    var value: T
    var updatedAt: Date
    /// A reading position's converted text version (`ConvertedTextVersions`); absent from
    /// every other envelope, and from a position that is not stamped.
    var textVersion: Int? = nil
    /// A TXT reading position's chapter index (`TXTIndexIdentity`), as `textVersion`.
    var txtIndex: String? = nil
    /// A reading position's stamps (`ReadingPositionSyncItem`), written beside the place they
    /// describe (`stampedAt`, `SyncedReadingPosition.stampedAt`): a build that does not know
    /// them overwrites the place and leaves them standing.
    var countsPictures: Bool? = nil
    var offsetSpace: Int? = nil
    var stampedAt: [Int]? = nil
}

struct FirestoreSyncRecord<Value> {
    var id: String
    var value: Value?
    var updatedAt: Date
    var deleted: Bool
}

struct SyncShadowEntry: Codable, Equatable {
    var updatedAt: Date
    var hash: String
    var deleted: Bool
}

enum FirestoreSyncMerge {
    /// Last-write-wins merge that understands tombstones in both directions.
    /// Returns the resolved values plus an updated shadow (per-id timestamp/hash/deleted).
    static func merge<Value>(
        local: [Value],
        remote: [FirestoreSyncRecord<Value>],
        shadow: [String: SyncShadowEntry],
        id: (Value) -> String,
        hash: (Value) -> String,
        fallbackUpdatedAt: (Value) -> Date
    ) -> (values: [Value], shadow: [String: SyncShadowEntry]) {
        var orderedIDs: [String] = []
        let totalCount = max(local.count, shadow.count)
        var valuesByID: [String: Value] = .init(minimumCapacity: totalCount)
        var newShadow: [String: SyncShadowEntry] = .init(minimumCapacity: max(totalCount, remote.count))

        // Carry forward tombstones we already know about (local deletions, possibly not pushed yet).
        for (sid, entry) in shadow where entry.deleted {
            newShadow[sid] = entry
        }

        // Seed with local values.
        for value in local {
            let valueID = id(value)
            orderedIDs.append(valueID)
            valuesByID[valueID] = value
            let updatedAt = shadow[valueID]?.updatedAt ?? fallbackUpdatedAt(value)
            newShadow[valueID] = SyncShadowEntry(updatedAt: updatedAt, hash: hash(value), deleted: false)
        }

        for record in remote {
            let localEntry = newShadow[record.id]

            if record.deleted {
                // Remote deletion wins unless we have a strictly newer local edit.
                if let localEntry, !localEntry.deleted, localEntry.updatedAt > record.updatedAt {
                    continue
                }
                valuesByID[record.id] = nil
                newShadow[record.id] = SyncShadowEntry(updatedAt: record.updatedAt, hash: "", deleted: true)
                continue
            }

            guard let value = record.value else { continue }

            if let localEntry {
                // We already have (or previously tombstoned) this id locally.
                if record.updatedAt >= localEntry.updatedAt {
                    if localEntry.deleted {
                        orderedIDs.append(record.id)
                    }
                    valuesByID[record.id] = value
                    newShadow[record.id] = SyncShadowEntry(updatedAt: record.updatedAt, hash: hash(value), deleted: false)
                }
            } else {
                // Brand new remote item.
                orderedIDs.append(record.id)
                valuesByID[record.id] = value
                newShadow[record.id] = SyncShadowEntry(updatedAt: record.updatedAt, hash: hash(value), deleted: false)
            }
        }

        let values = orderedIDs.compactMap { valuesByID[$0] }
        return (values, newShadow)
    }
}

/// When the user restored a backup in place of a merged collection, until a merge has taken it
/// in (`ICloudSyncManager.noteRestored`).
enum SyncRestoreDates {
    private static let prefix = "yd_sync_restored_at_"

    static func date(for collection: String, defaults: UserDefaults = .standard) -> Date? {
        defaults.object(forKey: prefix + collection) as? Date
    }

    static func set(_ date: Date?, for collection: String, defaults: UserDefaults = .standard) {
        defaults.set(date, forKey: prefix + collection)
    }
}

enum SyncShadowStore {
    private static let prefix = "yd_firestore_shadow_"

    static func load(_ collection: String, defaults: UserDefaults = .standard) -> [String: SyncShadowEntry] {
        guard let data = defaults.data(forKey: prefix + collection),
              let decoded = try? JSONDecoder().decode([String: SyncShadowEntry].self, from: data) else {
            return [:]
        }
        return decoded
    }

    static func save(_ collection: String, _ entries: [String: SyncShadowEntry], defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: prefix + collection)
    }

    /// Forgets every item the collection holds as in step, and keeps its deletions: the next
    /// merge takes what the cloud holds for new here, and no item missing here for deleted here.
    static func forgetLiveEntries(_ collection: String, defaults: UserDefaults = .standard) {
        let entries = load(collection, defaults: defaults)
        let deletions = entries.filter { $0.value.deleted }
        guard deletions.count != entries.count else { return }
        save(collection, deletions, defaults: defaults)
    }

    static func clearAll(collections: [String]) {
        for collection in collections {
            UserDefaults.standard.removeObject(forKey: prefix + collection)
        }
    }
}
