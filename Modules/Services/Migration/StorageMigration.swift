import Foundation

/// Moves app-internal data out of `Documents` and into Application Support, once.
///
/// Before `UIFileSharingEnabled` the two could share a directory harmlessly. Now
/// that `Documents` shows up in the Files app, anything left there is something the
/// user can delete — and `books_meta.json` is the whole bookshelf index, so deleting
/// it empties the shelf while every book file survives. See `StorageLocations` for the
/// boundary this establishes.
///
/// Must run before any store reads from disk: `BookStore.loadMeta()` and
/// `BookSourceStore.load()` both go straight to the new locations, so a launch that
/// skipped the migration would come up with an empty shelf. `yuedu_appApp.init()`
/// calls it as its first statement for that reason.
///
/// If any move fails the completion flag stays unset and the whole thing is retried
/// on the next launch. Individual `moveItem` calls are atomic, so a partial run
/// leaves every file intact at one location or the other — never truncated.
enum StorageMigration {
    private static let completedKey = "yd_app_storage_migration_v1_completed"

    /// Everything was moved out of Documents, on this launch or an earlier one.
    static var isComplete: Bool { UserDefaults.standard.bool(forKey: completedKey) }

    static var legacyBookSourcesFile: URL {
        StorageLocations.documents.appendingPathComponent("book_sources.json")
    }

    static func runIfNeeded(
        userDefaults: UserDefaults = .standard,
        fileManager: FileManager = .default
    ) {
        let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        if userDefaults.bool(forKey: completedKey) {
            // Covers imported by the first build after the migration were briefly
            // written back to Documents. Repair those records even though the
            // one-time directory migration itself is already complete.
            repairMisplacedCovers(documents: documents, fileManager: fileManager)
            return
        }

        var succeeded = true

        // Covers first: their filenames are only knowable from the *old* metadata
        // file, so this has to happen while it is still where it always was.
        succeeded = moveCovers(documents: documents, fileManager: fileManager) && succeeded

        for item in relocations(documents: documents) {
            succeeded = move(from: item.source, to: item.destination, fileManager: fileManager) && succeeded
        }

        if succeeded {
            userDefaults.set(true, forKey: completedKey)
            AppLogger.info("StorageMigration complete")
        } else {
            AppLogger.error("StorageMigration incomplete — retrying next launch")
        }
    }

    /// Everything that keeps its name and simply changes parent directory.
    private static func relocations(documents: URL) -> [(source: URL, destination: URL)] {
        [
            (documents.appendingPathComponent("books_meta.json"), StorageLocations.booksMetadataFile),
            (documents.appendingPathComponent("book_sources.json"), StorageLocations.bookSourcesFile),
            (documents.appendingPathComponent("online_cache"), StorageLocations.onlineCache),
            (documents.appendingPathComponent("reading_position"), StorageLocations.readingPosition),
            (documents.appendingPathComponent("epub_charoffsets"), StorageLocations.epubCharOffsets),
            (documents.appendingPathComponent("toc_cache"), StorageLocations.tocCache),
            (documents.appendingPathComponent("book_info_cache"), StorageLocations.bookInfoCache),
            (documents.appendingPathComponent("txt_chapter_cache"), StorageLocations.txtChapterCache),
        ]
    }

    /// Cover JPEGs sat loose in the Documents root, mixed in with the user's own book
    /// files. The only record of which loose file is a cover is `coverImagePath` on
    /// each book, so read the old metadata to find them rather than guessing by
    /// extension — a `.jpg` the user put there themselves is not ours to move.
    private static func moveCovers(documents: URL, fileManager: FileManager) -> Bool {
        let legacyMetadata = documents.appendingPathComponent("books_meta.json")
        guard let data = try? Data(contentsOf: legacyMetadata) else {
            // No legacy metadata: either a fresh install or covers already moved.
            return true
        }
        guard let books = try? JSONDecoder().decode([ReadingBook].self, from: data) else {
            AppLogger.error(
                "StorageMigration could not decode legacy books_meta.json; covers left in place"
            )
            return false
        }

        var succeeded = true
        for name in Set(books.compactMap(\.coverImagePath)) where !name.isEmpty {
            succeeded = move(
                from: documents.appendingPathComponent(name),
                to: StorageLocations.coverFile(name),
                fileManager: fileManager
            ) && succeeded
        }
        return succeeded
    }

    private static func repairMisplacedCovers(documents: URL, fileManager: FileManager) {
        let metadataURL = StorageLocations.booksMetadataFile
        guard let data = try? Data(contentsOf: metadataURL),
              let books = try? JSONDecoder().decode([ReadingBook].self, from: data) else {
            return
        }

        for name in Set(books.compactMap(\.coverImagePath)) where !name.isEmpty {
            _ = move(
                from: documents.appendingPathComponent(name),
                to: StorageLocations.coverFile(name),
                fileManager: fileManager
            )
        }
    }

    /// - Returns: `true` when there is nothing left to do for this item, whether it
    ///   moved now, moved on an earlier attempt, or never existed.
    private static func move(from source: URL, to destination: URL, fileManager: FileManager) -> Bool {
        var sourceIsDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: source.path, isDirectory: &sourceIsDirectory) else { return true }

        var destinationIsDirectory: ObjCBool = false
        let destinationExists = fileManager.fileExists(atPath: destination.path, isDirectory: &destinationIsDirectory)

        if destinationExists, sourceIsDirectory.boolValue, destinationIsDirectory.boolValue {
            // A directory at the destination does not mean this one was moved: the
            // `StorageLocations` getters create their directory on first access, and
            // `relocations` reads every one of them before the first move. Treating
            // that empty directory as "already moved" deleted every user's offline
            // chapters and reading positions instead of moving them. Merge instead —
            // whatever is already at the destination wins, the rest moves across.
            return merge(directory: source, into: destination, fileManager: fileManager)
        }

        if destinationExists {
            // An earlier run already moved this and then failed further down the list,
            // so the new location is authoritative and the source is a stale copy.
            // Removing it is what keeps Documents clean for the Files app.
            do {
                try fileManager.removeItem(at: source)
                return true
            } catch {
                AppLogger.error(
                    "StorageMigration could not remove stale \(source.lastPathComponent)",
                    error: error
                )
                return false
            }
        }

        do {
            try fileManager.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try fileManager.moveItem(at: source, to: destination)
            return true
        } catch {
            AppLogger.error(
                "StorageMigration could not move \(source.lastPathComponent)",
                error: error
            )
            return false
        }
    }

    /// Moves each entry of `source` into `destination` (recursing into directories both
    /// sides have), then removes `source` once it holds nothing that was not moved.
    private static func merge(directory source: URL, into destination: URL, fileManager: FileManager) -> Bool {
        let children: [URL]
        do {
            children = try fileManager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        } catch {
            AppLogger.error("StorageMigration could not list \(source.lastPathComponent)", error: error)
            return false
        }
        var succeeded = true
        for child in children {
            succeeded = move(
                from: child,
                to: destination.appendingPathComponent(child.lastPathComponent),
                fileManager: fileManager
            ) && succeeded
        }
        guard succeeded else { return false }
        do {
            try fileManager.removeItem(at: source)
            return true
        } catch {
            AppLogger.error("StorageMigration could not remove merged \(source.lastPathComponent)", error: error)
            return false
        }
    }
}
