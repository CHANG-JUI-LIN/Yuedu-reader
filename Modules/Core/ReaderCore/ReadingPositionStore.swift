import Foundation

protocol ReadingPositionStore: AnyObject, Sendable {
    func save(_ position: CoreTextReadingPosition, for bookId: String) async
    /// Saves a place saying how the reader came to it (`ReadingPositionArrival`); `save`
    /// alone is a reader resting where it was put.
    func save(_ position: CoreTextReadingPosition, for bookId: String, arrival: ReadingPositionArrival) async
    func load(for bookId: String) async -> CoreTextReadingPosition?
    func loadSync(for bookId: String) -> CoreTextReadingPosition?
    func flush(for bookId: String) async
    /// Whether the saved position was written by a build whose browser engine gives every
    /// picture one character of a chapter's source text (YueduCoreText 0.11). A position
    /// written before is moved once by `PictureOffsetMigration`.
    func countsPictures(for bookId: String) -> Bool
    /// The TXT chapter index the saved position counts in (`TXTIndexIdentity`); nil for one
    /// saved before positions were stamped, by an older build, or for a book that is not a TXT.
    func txtIndexStamp(for bookId: String) -> String?
    /// A TXT re-split moved the saved position from `original`, counted in the index stamped
    /// `originalStamp`, to `position` in the one stamped `txtIndex`. The position is read as
    /// that from here on (`loadSync`, `txtIndexStamp`) and is not saved again: a conversion
    /// is not reading, and saved it would reach the other devices as read now, over what
    /// they read since (FB-296). False when another place is saved by now: it stays.
    func convertSavedPosition(for bookId: String, from original: CoreTextReadingPosition, txtIndex originalStamp: String?,
                              to position: CoreTextReadingPosition, txtIndex: String) throws -> Bool
}

extension ReadingPositionStore {
    func save(_ position: CoreTextReadingPosition, for bookId: String, arrival: ReadingPositionArrival) async {
        await save(position, for: bookId)
    }
    func txtIndexStamp(for bookId: String) -> String? { nil }
    /// A store that holds no TXT places has none to convert.
    func convertSavedPosition(for bookId: String, from original: CoreTextReadingPosition, txtIndex originalStamp: String?,
                              to position: CoreTextReadingPosition, txtIndex: String) throws -> Bool { false }
    /// A store with no files from before 0.11 holds nothing to move.
    func countsPictures(for bookId: String) -> Bool { true }
}

final class JSONFileReadingPositionStore: ReadingPositionStore {
    private let baseURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(baseURL: URL = StorageLocations.readingPosition) {
        self.baseURL = baseURL
    }

    private func fileURL(for bookId: String) -> URL {
        baseURL.appendingPathComponent("\(bookId).json")
    }

    func save(_ position: CoreTextReadingPosition, for bookId: String) async {
        write(position, for: bookId, arrival: .resting)
    }

    func save(_ position: CoreTextReadingPosition, for bookId: String, arrival: ReadingPositionArrival) async {
        write(position, for: bookId, arrival: arrival)
    }

    private func write(_ position: CoreTextReadingPosition, for bookId: String, arrival: ReadingPositionArrival) {
        let url = fileURL(for: bookId)
        let existing: (data: Data, position: StoredPosition)?
        switch fileToReplace(at: url, bookId: bookId) {
        case .keep: return
        case .nothing: existing = nil
        case .position(let data, let position): existing = (data, position)
        }
        // A converted book's text version, from its reader (`ConvertedTextVersions`).
        let textVersion = ConvertedTextVersions.shared.version(for: bookId)
        let identities = TXTIndexIdentities.shared
        let replacesApart = identities.positionIsApart(bookId: bookId)
        if replacesApart, arrival != .chosen {
            // The saved position is another device's, in another chapter index. The place this
            // reader opened at is not reading, and its first page settles like any page: only
            // a place read to, or the start when the reader chose it, replaces it (FB-296).
            guard position.spineIndex != 0 || position.charOffset != 0 else { return }
            // Nor is that device's own place, which a session that restored it before the
            // index was known may still hold: saved again, it would go out as this index's.
            // A page turned to is reading, the same coordinates or not.
            if arrival == .resting, let stored = existing?.position,
               stored.spineIndex == position.spineIndex, stored.charOffset == position.charOffset { return }
        }
        let txtIndex = arrival == .chosen ? identities.stampForChosenChapter(of: bookId) : identities.stamp(for: bookId)
        let stored = StoredPosition(position, textVersion: textVersion, txtIndex: txtIndex)
        if arrival == .resting, !replacesApart, let txtIndex, let existing {
            let (data, saved) = existing
            // A TXT place saved again where it stands is not reading: the reader saves as it
            // closes, read or not. Written, an unstamped place would carry this device's
            // stamp and a new time, and one taken from another device because it fits this
            // index (FB-296) would go back to that device as one it cannot read; a place a
            // re-split converted (`convertSavedPosition`) would go out as read now. Either is
            // written when a place read to replaces it.
            let reading = localReading(of: data, bookId: bookId)
            if reading?.txtIndex == txtIndex, reading?.position == position { return }
            if reading == nil, saved.txtIndex == nil, saved.position == position { return }
            // A sync replaced the record while the reader stayed open, with a place another
            // device read through another index: what the open found apart no longer says so.
            // Where the reader rests is the older place, and not reading.
            if let theirs = reading?.txtIndex ?? saved.txtIndex, theirs != txtIndex { return }
        }
        do {
            try encoder.encode(stored).write(to: url, options: .atomic)
        } catch {
            // The record stands as it was, and so does what reads it: its conversion, and
            // the open's finding that it is another index's.
            AppLogger.cache("[ProgressTrace][PositionStore] save failed bookId=\(bookId): \(error)", level: .error)
            return
        }
        if replacesApart { identities.positionWasReplaced(bookId: bookId) }
        removeLocalReading(for: bookId)
        #if os(iOS)
        // Debounce the cloud push: positions save on every page turn, so writing
        // each one directly would flood Firestore.
        Task { @MainActor in
            FirestoreSyncManager.shared.scheduleReadingPositionPush(position, for: bookId, textVersion: textVersion,
                                                                    txtIndex: txtIndex)
        }
        #else
        // Sync is not on the Mac yet: the place is saved on this Mac only
        // (Technotes/MacAppPlan-2026-12-14.md).
        #endif
        AppLogger.cache("[ProgressTrace][PositionStore] save bookId=\(bookId) spine=\(position.spineIndex) charOffset=\(position.charOffset)")
    }

    func load(for bookId: String) async -> CoreTextReadingPosition? {
        loadSync(for: bookId)
    }

    func loadSync(for bookId: String) -> CoreTextReadingPosition? {
        if TXTIndexIdentities.shared.positionIsApart(bookId: bookId) {
            AppLogger.cache("[TXTIndex] position of another chapter index not restored bookId=\(bookId)", level: .notice)
            return nil
        }
        let url = fileURL(for: bookId)
        let data: Data
        switch StoredFile.readBytes(url, named: "Reading position") {
        case .missing:
            AppLogger.cache("[ProgressTrace][PositionStore] load bookId=\(bookId) result=miss")
            return nil
        case .unreadable:
            // Logged; the save that would replace it leaves it (`write`).
            return nil
        case .read(let bytes):
            data = bytes
        }
        let position: CoreTextReadingPosition
        if let local = localReading(of: data, bookId: bookId)?.position {
            position = local
        } else {
            do {
                position = try decoder.decode(CoreTextReadingPosition.self, from: data)
            } catch {
                // The save that replaces it keeps it aside first (`write`).
                AppLogger.error("Reading position could not be decoded", error: error, context: ["bookId": bookId])
                return nil
            }
        }
        AppLogger.cache("[ProgressTrace][PositionStore] load bookId=\(bookId) spine=\(position.spineIndex) charOffset=\(position.charOffset)")
        if ConvertedTextVersions.shared.version(for: bookId) != nil {
            let stamp = storedPosition(in: data, bookId: bookId)?.textVersion
            guard ConvertedTextVersions.shared.indexesReadText(stamp, bookId: bookId) else {
                // Its offsets index another text. The reader's first save replaces it at this
                // device's version: last writer wins, as across devices.
                AppLogger.cache("[ConvertedText] position of another text version not restored bookId=\(bookId) stamp=\(stamp.map(String.init) ?? "none")", level: .notice)
                return nil
            }
        }
        return position
    }

    func flush(for bookId: String) async {
    }

    func txtIndexStamp(for bookId: String) -> String? {
        guard case .read(let data) = StoredFile.readBytes(fileURL(for: bookId), named: "Reading position") else { return nil }
        if let reading = localReading(of: data, bookId: bookId) { return reading.txtIndex }
        do {
            return try decoder.decode(StoredPosition.self, from: data).txtIndex
        } catch {
            AppLogger.cache("[TXTIndex] unreadable position file bookId=\(bookId): \(error)", level: .error)
            return nil
        }
    }

    func countsPictures(for bookId: String) -> Bool {
        guard case .read(let data) = StoredFile.readBytes(fileURL(for: bookId), named: "Reading position") else { return true }
        do {
            return try decoder.decode(StoredPosition.self, from: data).countsPictures == true
        } catch {
            AppLogger.cache("[PictureOffsets] unreadable position file bookId=\(bookId): \(error)")
            return true
        }
    }

    // MARK: Re-split conversions

    /// How this device reads a saved TXT record after a re-split moved it: kept beside the
    /// record (`<book id>.txt-place.json`), never in it. The record is what syncs, so it
    /// keeps its bytes, its sync hash and its time, and a conversion is no edit to any merge.
    /// It holds for the record it was made for and no other: one a sync or a save replaced
    /// is read as it is stored.
    fileprivate struct LocalReading: Codable {
        let from: StoredPosition
        let position: CoreTextReadingPosition
        let txtIndex: String
    }

    private func localReadingURL(for bookId: String) -> URL {
        baseURL.appendingPathComponent("\(bookId).txt-place.json")
    }

    /// The conversion of the record `data` holds, when there is one and it is of that record.
    private func localReading(of data: Data, bookId: String) -> LocalReading? {
        let url = localReadingURL(for: bookId)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            let reading = try decoder.decode(LocalReading.self, from: Data(contentsOf: url))
            let saved = try decoder.decode(StoredPosition.self, from: data)
            if saved == reading.from { return reading }
            // Builds before 3.0.3 do not know the stamp: one that syncs re-encodes every
            // record without it, and the record comes back the same place, unstamped. Read as
            // another record, the conversion would be dropped and the old chapter number read
            // through the new index. Can go when no build before 3.0.3 syncs any more.
            var stripped = reading.from
            stripped.txtIndex = nil
            return reading.from.txtIndex != nil && saved == stripped ? reading : nil
        } catch {
            AppLogger.cache("[TXTIndex] unreadable position conversion bookId=\(bookId): \(error)", level: .error)
            return nil
        }
    }

    private enum FileToReplace {
        case nothing
        case position(Data, StoredPosition)
        /// A file that does not read, or does not decode and could not be kept aside.
        case keep
    }

    /// The file a write would replace, decided by each write and not by an earlier load, so
    /// that every instance, a save no load came before (a chapter picked on 作品詳情) and a
    /// position another device synced meet it alike. One that does not read is the only copy
    /// of a place: it stays. One that does not decode is kept aside first (`StoredFile`).
    private func fileToReplace(at url: URL, bookId: String) -> FileToReplace {
        switch StoredFile.readBytes(url, named: "Reading position") {
        case .missing:
            return .nothing
        case .unreadable:
            return .keep
        case .read(let data):
            if let position = storedPosition(in: data, bookId: bookId) { return .position(data, position) }
            return StoredFile.keepAside(data, of: url, named: "Reading position") ? .nothing : .keep
        }
    }

    private func storedPosition(in data: Data, bookId: String) -> StoredPosition? {
        do {
            return try decoder.decode(StoredPosition.self, from: data)
        } catch {
            AppLogger.cache("[ProgressTrace][PositionStore] unreadable position file bookId=\(bookId): \(error)", level: .error)
            return nil
        }
    }

    private func removeLocalReading(for bookId: String) {
        let url = localReadingURL(for: bookId)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            // Left behind it matches no record but the one it was made for.
            AppLogger.cache("[TXTIndex] position conversion not removed bookId=\(bookId): \(error)", level: .error)
        }
    }

    func convertSavedPosition(for bookId: String, from original: CoreTextReadingPosition, txtIndex originalStamp: String?,
                              to position: CoreTextReadingPosition, txtIndex: String) throws -> Bool {
        let url = fileURL(for: bookId)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        // Read once: the conversion is of these bytes. A sync that replaces the record at
        // any moment leaves a conversion of another record, which nothing reads.
        let data = try Data(contentsOf: url)
        let saved = try decoder.decode(StoredPosition.self, from: data)
        let reading = localReading(of: data, bookId: bookId)
        let place = reading?.position ?? saved.position
        let stamp = reading?.txtIndex ?? saved.txtIndex
        // Converted already: a commit replayed after an interruption.
        if place == position, stamp == txtIndex { return true }
        guard place == original, stamp == originalStamp else { return false }
        try encoder.encode(LocalReading(from: saved, position: position, txtIndex: txtIndex))
            .write(to: localReadingURL(for: bookId), options: .atomic)
        AppLogger.cache("[TXTIndex] saved position converted bookId=\(bookId) spine=\(position.spineIndex) charOffset=\(position.charOffset)")
        return true
    }

    /// The file: the position's own keys, which older builds decode, and the stamps they
    /// ignore — 0.11's, and a converted book's text version (`ConvertedTextVersions`). A
    /// position written through `replacePositionsFromSync` carries no 0.11 stamp: another
    /// device's build wrote it. It keeps the text version that device stamped.
    fileprivate struct StoredPosition: Codable, Equatable {
        let spineIndex: Int
        let charOffset: Int
        var translationOffset: Int?
        var countsPictures: Bool?
        var textVersion: Int?
        /// The TXT chapter index it counts in (`TXTIndexIdentity`); encoded only when present.
        var txtIndex: String?

        init(_ position: CoreTextReadingPosition, countsPictures: Bool? = true, textVersion: Int?, txtIndex: String? = nil) {
            spineIndex = position.spineIndex
            charOffset = position.charOffset
            translationOffset = position.translationOffset
            self.countsPictures = countsPictures
            self.textVersion = textVersion
            self.txtIndex = txtIndex
        }

        var position: CoreTextReadingPosition {
            CoreTextReadingPosition(spineIndex: spineIndex, charOffset: charOffset, translationOffset: translationOffset)
        }
    }

    /// Another device's positions, from Firestore. They carry no 0.11 stamp.
    static func replacePositionsFromSync(_ positions: [String: SyncedReadingPosition]) {
        JSONFileReadingPositionStore().applySyncItems(positions.map { bookId, synced in
            ReadingPositionSyncItem(bookId: bookId, position: synced.position, textVersion: synced.textVersion,
                                    txtIndex: synced.txtIndex)
        })
    }

    // MARK: Sync

    /// Every book's saved position, with when it was saved: the file's modification date, the
    /// clock iCloud merges positions by (`ICloudSyncManager`, "reading_positions_v1"). Only
    /// `<book id>.json` files, as they are stored: the folder also holds TXT re-index journals
    /// and conversions (`LocalReading`), which stay on this device.
    func syncItems() -> [(item: ReadingPositionSyncItem, savedAt: Date)] {
        syncSnapshot().items
    }

    /// `syncItems`, and whether every position file was read: one that was not is missing
    /// from the items, and a sync must not read it as deleted here.
    func syncSnapshot() -> (items: [(item: ReadingPositionSyncItem, savedAt: Date)], allRead: Bool) {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: baseURL.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return ([], true)
        } catch {
            AppLogger.cache("[PositionSync] position folder unreadable: \(error)", level: .error)
            return ([], false)
        }
        var allRead = true
        let items = names.compactMap { name -> (item: ReadingPositionSyncItem, savedAt: Date)? in
            guard name.hasSuffix(".json") else { return nil }
            let bookId = String(name.dropLast(".json".count))
            guard UUID(uuidString: bookId) != nil else { return nil }
            let url = baseURL.appendingPathComponent(name)
            do {
                let saved = try decoder.decode(StoredPosition.self, from: Data(contentsOf: url))
                let savedAt = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
                return (ReadingPositionSyncItem(bookId: bookId, saved), savedAt ?? .distantPast)
            } catch {
                AppLogger.cache("[PositionSync] unreadable position file bookId=\(bookId): \(error)", level: .error)
                allRead = false
                return nil
            }
        }
        return (items, allRead)
    }

    /// Writes the positions another device saved over this device's, as that device stamped
    /// them, and returns how many it wrote. One already saved here as it is, or one of a text
    /// version other than this device's saved position, is left: each version indexes its own
    /// text, and this device can read only its own.
    @discardableResult
    func applySyncItems(_ items: [ReadingPositionSyncItem]) -> Int {
        var written = 0
        for item in items {
            let url = fileURL(for: item.bookId)
            switch fileToReplace(at: url, bookId: item.bookId) {
            case .keep:
                // Its place may be newer than the cloud's. Its shadow entry takes the synced
                // one, so once it reads again it differs from the shadow and goes out as an
                // edit made here.
                AppLogger.cache("[PositionSync] synced position not written over a file that does not read bookId=\(item.bookId)", level: .error)
                continue
            case .nothing:
                break
            case .position(_, let saved):
                if ReadingPositionSyncItem(bookId: item.bookId, saved) == item { continue }
                if (saved.textVersion ?? ConvertedTextVersions.unstamped) != (item.textVersion ?? ConvertedTextVersions.unstamped) {
                    AppLogger.cache("[ConvertedText] synced position of another text version kept apart bookId=\(item.bookId) saved=\(saved.textVersion.map(String.init) ?? "none") synced=\(item.textVersion.map(String.init) ?? "none")", level: .notice)
                    continue
                }
            }
            // A TXT's is written whichever index it counts in: its reader decides as it opens
            // (`TXTReaderIndexMigrationService`). Left out here, the file and the merge's
            // shadow would disagree, and the next sync would upload the older place as new.
            let stored = StoredPosition(item.position, countsPictures: item.countsPictures, textVersion: item.textVersion,
                                        txtIndex: item.txtIndex)
            do {
                try encoder.encode(stored).write(to: url, options: .atomic)
                written += 1
                AppLogger.cache("[ProgressTrace][PositionStore] synced bookId=\(item.bookId) spine=\(item.spineIndex) charOffset=\(item.charOffset)")
            } catch {
                AppLogger.cache("[PositionSync] synced position not written bookId=\(item.bookId): \(error)", level: .error)
            }
        }
        return written
    }
}

/// How the reader came to the place being saved. A TXT place is only coordinates, and
/// another device's count in another index (FB-296): what the coordinates cannot tell, the
/// arrival does.
enum ReadingPositionArrival: Sendable {
    /// Where a restore or a mode switch put them, saved as the reader closes.
    case resting
    /// A page turned to, a scroll.
    case read
    /// A 目錄 entry, a link, a chapter picked on 作品詳情.
    case chosen
}

/// One book's saved text-reader position as iCloud syncs it: what its file holds, the stamps
/// included, so the device it reaches reads it as the device that saved it did. Text readers
/// restore only from this file (`ReaderNavigator.restore()`); the book record's
/// `currentPosition` is the shelf's percentage, and does not place the reader.
struct ReadingPositionSyncItem: Codable, Equatable, Sendable {
    var bookId: String
    var spineIndex: Int
    var charOffset: Int
    var translationOffset: Int?
    /// The file's 0.11 stamp (`PictureOffsetMigration`); absent from one saved unstamped,
    /// which the receiving device moves once, as the saving device would have.
    var countsPictures: Bool?
    /// A converted book's text version (`ConvertedTextVersions`).
    var textVersion: Int?
    /// A TXT's chapter index (`TXTIndexIdentity`); absent from one saved unstamped, so its
    /// item keeps its bytes and its sync hash.
    var txtIndex: String?

    init(bookId: String, position: CoreTextReadingPosition, countsPictures: Bool? = nil, textVersion: Int? = nil,
         txtIndex: String? = nil) {
        self.bookId = bookId
        spineIndex = position.spineIndex
        charOffset = position.charOffset
        translationOffset = position.translationOffset
        self.countsPictures = countsPictures
        self.textVersion = textVersion
        self.txtIndex = txtIndex
    }

    fileprivate init(bookId: String, _ saved: JSONFileReadingPositionStore.StoredPosition) {
        self.init(bookId: bookId,
                  position: CoreTextReadingPosition(spineIndex: saved.spineIndex, charOffset: saved.charOffset,
                                                    translationOffset: saved.translationOffset),
                  countsPictures: saved.countsPictures, textVersion: saved.textVersion, txtIndex: saved.txtIndex)
    }

    var position: CoreTextReadingPosition {
        CoreTextReadingPosition(spineIndex: spineIndex, charOffset: charOffset, translationOffset: translationOffset)
    }
}

/// A reading position from another device, with the converted text version it indexes
/// (nil for a book that is not converted, or one saved unstamped).
struct SyncedReadingPosition: Equatable, Sendable {
    var position: CoreTextReadingPosition
    var textVersion: Int? = nil
    /// A TXT's chapter index (`TXTIndexIdentity`).
    var txtIndex: String? = nil
}
