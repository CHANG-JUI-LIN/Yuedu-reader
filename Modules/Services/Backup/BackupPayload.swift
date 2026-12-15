import Foundation
import UIKit

/// One backup, as named files: the single format the WebDAV backup and the local one-tap
/// backup share (feedback #158, #217). WebDAV puts each file under `/yuedu/<name>`; a local
/// backup is a zip whose entries are the same names (`LocalBackupArchive`). Only the
/// transport differs, so a file means the same thing wherever it was made and either
/// restore reads the other's files.
///
/// Every file is built from, and restored through, the entry its store already offers
/// (the iCloud merge's, the 匯出閱讀設定 and 導出主題 packages), so there is one way in and
/// out of each store. What is absent from a backup is left as it is here: a backup made
/// before a file existed restores none of it.
enum BackupPayload {
    enum FileName {
        static let bookSources = "book_sources.json"
        static let books = "books.json"
        static let replaceRules = "replace_rules.json"
        static let modules = "modules.json"
        static let home = "explore_home.json"
        static let homePhotos = "explore_home_photos.json"
        static let exploreSettings = "explore_settings.json"
        /// Every book's `(spineIndex, charOffset)` (`ReadingPositionSyncItem`), added 2026-12-12.
        static let readingPositions = "reading_positions.json"
        /// The 匯出閱讀設定 package (`ReaderSettingsBundle`): the reading setup with the fonts
        /// and saved reading backgrounds it wears. Added 2026-12-12; local backups only.
        static let readerSettings = "reader_settings.yuedustyle"
        /// The 導出主題 package (`AppearanceCustomizationBundle`): themes, page backgrounds,
        /// tab icons, launch images. Added 2026-12-12; local backups only.
        static let appearance = "appearance.yuedustyle"
        static let manifest = "manifest.json"

        /// Every file a restore reads, in the order `apply` puts them in.
        static let restorable = [
            bookSources, books, replaceRules, modules, home, homePhotos, exploreSettings,
            readingPositions, appearance, readerSettings,
        ]
        static let all = restorable + [manifest]
    }

    /// Unique per-device id, made on first use. The key predates this type (WebDAV's
    /// conflict check), so a device keeps the id its earlier backups carry.
    nonisolated static var deviceId: String {
        let key = "sync_device_id"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }

    // MARK: - Collect

    /// This device's data as backup files, the manifest included.
    ///
    /// - Parameter includesCustomization: whether the reading setup and the customised look
    ///   go in, with their pictures and fonts. Tens of megabytes on a customised device, so
    ///   the WebDAV backup, which an automatic sync repeats, leaves them out.
    ///
    /// A file not made yet (no sources installed, no home) is not in the result; a file that
    /// exists and cannot be read throws, so a backup never reports success without it.
    static func collect(includesCustomization: Bool) async throws -> [String: Data] {
        var files: [String: Data] = [:]

        files[FileName.bookSources] = try contentsIfPresent(StorageLocations.bookSourcesFile)

        // After the saves already queued for the shelf have landed. Only explicit shelf
        // records leave the device (`WebDAVManager.bookshelfBackupData`).
        await BookStore.queuedWritesLanded()
        if let data = try contentsIfPresent(StorageLocations.booksMetadataFile) {
            files[FileName.books] = try WebDAVManager.bookshelfBackupData(from: data)
        }

        files[FileName.replaceRules] = try contentsIfPresent(replaceRulesFile)

        let (library, home, fillOrder, aggregation) = await MainActor.run {
            (RuleModuleLibrary.shared, HomePageStore.shared, MetadataFillOrderStore.shared, AggregationSettingsStore.shared)
        }
        files[FileName.modules] = try await WebDAVLibraryExtras.modulesData(library: library)
        files[FileName.home] = try await WebDAVLibraryExtras.homeData(home: home)
        files[FileName.homePhotos] = try await WebDAVLibraryExtras.homePhotosData(home: home)
        files[FileName.exploreSettings] = try await WebDAVLibraryExtras.settingsData(fillOrder: fillOrder, aggregation: aggregation)

        let positions = JSONFileReadingPositionStore().syncItems().map(\.item)
        files[FileName.readingPositions] = try encoder.encode(positions)

        if includesCustomization {
            files[FileName.readerSettings] = try await readerSettingsPackage()
            files[FileName.appearance] = try await appearancePackage()
        }

        files[FileName.manifest] = try encoder.encode(await manifest())
        return files
    }

    /// The manifest a backup carries: which device made it and when (WebDAV's conflict check).
    static func manifest() async -> SyncManifest {
        let deviceName = await MainActor.run { UIDevice.current.name }
        return SyncManifest(
            deviceId: deviceId,
            deviceName: deviceName,
            backupDate: Date(),
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        )
    }

    /// The bytes 匯出閱讀設定 writes, through the same snapshot and package it uses.
    private static func readerSettingsPackage() async throws -> Data {
        let inputs = await MainActor.run { ReaderSettingsExportSnapshot.make() }
        let url = try await ReaderSettingsExportFile.write(inputs, named: "reader-settings-backup-\(UUID().uuidString)")
        defer { removeTemporaryFile(url) }
        return try Data(contentsOf: url)
    }

    /// The bytes 導出主題 shares, through the same snapshot and package it uses; nil when
    /// nothing of the look has been customised.
    ///
    /// The bundle is built on the main actor, where its snapshot lives (the snapshot is not
    /// `Sendable`): that reads the look's pictures from disk there, once, for a backup the
    /// reader asked for and is watching.
    private static func appearancePackage() async throws -> Data? {
        let built: (bundle: AppearanceCustomizationBundle, assetIDs: [UUID])? = await MainActor.run {
            let snapshot = GlobalSettings.shared.appearanceCustomizationSnapshot()
            guard !snapshot.isEmpty else { return nil }
            return (AppearanceCustomizationBundle(snapshot: snapshot), snapshot.readerStyleAssetIDs)
        }
        guard let built else { return nil }
        let payload = try ReaderStylePackagePayload.encode(built.bundle, kind: .appearance, assetIDs: built.assetIDs)
        return try await ReaderStylePackage.export(payload, assetStore: .shared)
    }

    // MARK: - Apply

    /// Puts a backup's files in place of this device's, in `FileName.restorable`'s order, and
    /// reloads each store so the change shows without a relaunch.
    ///
    /// Every file is decoded before it replaces anything of its store: a file that does not
    /// decode throws and leaves that store as it was. Stores restored before it stay restored.
    ///
    /// - Parameter bookStore: the live shelf. The backup's shelf is merged into it the way the
    ///   iCloud sync merges (`BookStore.snapshotForSync`): the books only read here and what
    ///   each device keeps for itself (downloads, update badges) stay. Nil before the app has
    ///   bound one, when the file is written for the next launch to read.
    static func apply(_ files: [String: Data], bookStore: BookStore?) async throws {
        // A shelf this launch could not read takes no merge (`syncAppliesAreStored`): stopped
        // here, before any store is restored, rather than after the sources.
        if files[FileName.books] != nil, let bookStore,
           await !MainActor.run(body: { bookStore.syncAppliesAreStored }) {
            throw BackupError.shelfUnreadable
        }
        if let data = files[FileName.bookSources] {
            let sources = try JSONDecoder().decode([BookSource].self, from: data)
            try data.write(to: StorageLocations.bookSourcesFile, options: .atomic)
            await MainActor.run { BookSourceStore.shared.replaceSourcesWithRestoredFile(sources) }
        }

        if let data = files[FileName.books] {
            let books = try JSONDecoder().decode([ReadingBook].self, from: data)
            if let bookStore {
                try await restoreShelf(books, into: bookStore)
            } else {
                try data.write(to: StorageLocations.booksMetadataFile, options: .atomic)
            }
            // A legacy UserDefaults entry from before the file migration.
            UserDefaults.standard.removeObject(forKey: "yd_books_meta")
        }

        if let data = files[FileName.replaceRules] {
            _ = try JSONDecoder().decode([ReplaceRule].self, from: data)
            try data.write(to: replaceRulesFile, options: .atomic)
            await MainActor.run { ReplaceRuleStore.shared.reloadFromDisk() }
        }

        let (library, home, fillOrder, aggregation) = await MainActor.run {
            (RuleModuleLibrary.shared, HomePageStore.shared, MetadataFillOrderStore.shared, AggregationSettingsStore.shared)
        }
        if let data = files[FileName.modules] {
            try await WebDAVLibraryExtras.restoreModules(data, library: library)
        }
        // The photos are those of what the restored home holds, so only after it.
        if let data = files[FileName.home],
           try await WebDAVLibraryExtras.restoreHome(data, home: home),
           let photos = files[FileName.homePhotos] {
            try await WebDAVLibraryExtras.restoreHomePhotos(photos, home: home)
        }
        if let data = files[FileName.exploreSettings] {
            try await WebDAVLibraryExtras.restoreSettings(data, fillOrder: fillOrder, aggregation: aggregation)
        }

        // After the shelf, so the books they belong to are held.
        if let data = files[FileName.readingPositions] {
            let items = try JSONDecoder().decode([ReadingPositionSyncItem].self, from: data)
            let written = JSONFileReadingPositionStore().applySyncItems(items)
            AppLogger.sync("⟐ backup restore: \(written) reading positions written", level: .notice)
        }

        // The look first: selecting its theme can wear that theme's reading setup, which the
        // backup's own reading setup then replaces, as it was on the device that made it.
        if let data = files[FileName.appearance] {
            try await restoreAppearance(data)
        }
        if let data = files[FileName.readerSettings] {
            try await restoreReaderSettings(data)
        }
    }

    /// The backup's shelf in place of this one, through the merge the iCloud sync applies.
    /// The merge is refused when the shelf moved while it was encoded (a page turn, a
    /// narrated paragraph); it is then made again from the shelf as it is now.
    private static func restoreShelf(_ books: [ReadingBook], into store: BookStore) async throws {
        for _ in 0..<3 {
            let (snapshot, revision) = await MainActor.run { (store.snapshotForSync(books), store.mutationRevision) }
            guard let snapshot else { continue }
            let prepared = try await BookStore.encodeSyncSnapshot(snapshot)
            let (applied, stored) = await MainActor.run { (store.applySyncSnapshot(prepared), store.syncAppliesAreStored) }
            if applied { return }
            guard stored else { throw BackupError.shelfUnreadable }
            AppLogger.sync("⟐ backup restore: shelf moved during the merge (revision \(revision)); merging again", level: .notice)
        }
        throw BackupError.shelfBusy
    }

    /// Through 導入主題's own entry, as if the reader had imported the file.
    @MainActor
    private static func restoreAppearance(_ data: Data) async throws {
        try await GlobalSettings.shared.importAppearanceCustomizationPackage(from: data)
    }

    /// Through 匯入閱讀設定's own entry, which reads a package from a file.
    @MainActor
    private static func restoreReaderSettings(_ data: Data) async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("reader-settings-restore-\(UUID().uuidString).yuedustyle", isDirectory: false)
        try data.write(to: url, options: .atomic)
        defer { removeTemporaryFile(url) }
        let plan = try await ReaderSettingsImportService.loadReaderSettings(from: url)
        try ReaderSettingsImportService.apply(plan)
    }

    // MARK: - Helpers

    private static var replaceRulesFile: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("replace_rules.json")
    }

    /// The file's bytes, or nil when there is no file yet. A file that exists and cannot be
    /// read throws.
    private static func contentsIfPresent(_ url: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    static func removeTemporaryFile(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
            return
        } catch {
            AppLogger.error("⟐ backup: temporary file not removed", error: error, context: ["file": url.lastPathComponent])
        }
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

enum BackupError: LocalizedError {
    /// The picked file is not a backup this app made.
    case notABackup
    /// The shelf kept changing while a restore merged into it.
    case shelfBusy
    /// The shelf's files could not be read this launch, so the backup's shelf would not be
    /// stored. Nothing was restored.
    case shelfUnreadable
    /// The archive expands past what a backup can hold.
    case tooLarge

    var errorDescription: String? {
        switch self {
        case .notABackup: return localized("LocalBackup.Error.NotABackup")
        case .shelfBusy: return localized("LocalBackup.Error.ShelfBusy")
        case .shelfUnreadable: return localized("LocalBackup.Error.ShelfUnreadable")
        case .tooLarge: return localized("LocalBackup.Error.TooLarge")
        }
    }
}
