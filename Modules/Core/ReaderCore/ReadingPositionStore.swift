import Foundation

protocol ReadingPositionStore: AnyObject, Sendable {
    func save(_ position: CoreTextReadingPosition, for bookId: String) async
    /// Saves a place saying how the reader came to it (`ReadingPositionArrival`); `save`
    /// alone is a reader resting where it was put.
    func save(_ position: CoreTextReadingPosition, for bookId: String, arrival: ReadingPositionArrival) async
    /// Saves a place counted in the text `offsetSpace` names (`OffsetSpace`), nil for
    /// the legacy engine's. A place carried from another record keeps that record's
    /// (`offsetSpace(for:)`); never a reader's pipeline for an offset it did not lay out.
    func save(_ position: CoreTextReadingPosition, for bookId: String, arrival: ReadingPositionArrival,
              offsetSpace: Int?) async
    func load(for bookId: String) async -> CoreTextReadingPosition?
    func loadSync(for bookId: String) -> CoreTextReadingPosition?
    /// The chapter of the saved place, for a list of many books: read without the trace a reader's
    /// restore logs, and without judging whether its offset can be restored.
    func savedChapter(for bookId: String) -> Int?
    func flush(for bookId: String) async
    /// Whether the saved position was written by a build whose browser engine gives every
    /// picture one character of a chapter's source text (YueduCoreText 0.11). A position
    /// written before is moved once by `PictureOffsetMigration`.
    func countsPictures(for bookId: String) -> Bool
    /// The TXT chapter index the saved position counts in (`TXTIndexIdentity`); nil for one
    /// saved before positions were stamped, by an older build, or for a book that is not a TXT.
    func txtIndexStamp(for bookId: String) -> String?
    /// The text the saved place counts in (`OffsetSpace`), as `loadSync` reads it (a
    /// local conversion's, `convertSavedPosition(for:from:to:offsetSpace:)`); nil for a place
    /// the legacy engine saved, an older build's, or no place.
    func offsetSpace(for bookId: String) -> Int?
    /// A TXT re-split moved the saved position from `original`, counted in the index stamped
    /// `originalStamp`, to `position` in the one stamped `txtIndex`. The position is read as
    /// that from here on (`loadSync`, `txtIndexStamp`) and is not saved again: a conversion
    /// is not reading, and saved it would reach the other devices as read now, over what
    /// they read since (FB-296). False when another place is saved by now: it stays.
    func convertSavedPosition(for bookId: String, from original: CoreTextReadingPosition, txtIndex originalStamp: String?,
                              to position: CoreTextReadingPosition, txtIndex: String) throws -> Bool
    /// The browser engine moved a book's saved place, unstamped at `original`, to `position`
    /// in the text `offsetSpace` names; a TXT place keeps its index stamp. Read as that from here on and not saved
    /// again, as a TXT conversion. False when another place is saved by now: it stays.
    func convertSavedPosition(for bookId: String, from original: CoreTextReadingPosition,
                              to position: CoreTextReadingPosition, offsetSpace: Int) throws -> Bool
}

extension ReadingPositionStore {
    func save(_ position: CoreTextReadingPosition, for bookId: String, arrival: ReadingPositionArrival) async {
        await save(position, for: bookId)
    }
    func txtIndexStamp(for bookId: String) -> String? { nil }
    func save(_ position: CoreTextReadingPosition, for bookId: String, arrival: ReadingPositionArrival,
              offsetSpace: Int?) async {
        await save(position, for: bookId, arrival: arrival)
    }
    func offsetSpace(for bookId: String) -> Int? { nil }
    func convertSavedPosition(for bookId: String, from original: CoreTextReadingPosition,
                              to position: CoreTextReadingPosition, offsetSpace: Int) throws -> Bool { false }
    /// A store that holds no TXT places has none to convert.
    func convertSavedPosition(for bookId: String, from original: CoreTextReadingPosition, txtIndex originalStamp: String?,
                              to position: CoreTextReadingPosition, txtIndex: String) throws -> Bool { false }
    func savedChapter(for bookId: String) -> Int? { loadSync(for: bookId)?.spineIndex }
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

    func save(_ position: CoreTextReadingPosition, for bookId: String, arrival: ReadingPositionArrival,
              offsetSpace: Int?) async {
        write(position, for: bookId, arrival: arrival, offsetSpace: offsetSpace)
    }

    /// `save(_:for:arrival:)` on the calling thread, written when it returns: the Mac reader saves
    /// each page it turns to, and nothing it saved can still be waiting when the app quits.
    /// False when the file could not be written; true when it was, or when this place needs no
    /// write (`write`). Makes the store's folder when it is missing: it could not be made when the
    /// store opened (a full disk), or was removed since, and the place lands once space is back.
    /// The iOS saves do not: there a missing folder may be one `StorageMigration` has still to
    /// move in from Documents, and a place written into a new one would replace the moved one's.
    func saveNow(_ position: CoreTextReadingPosition, for bookId: String, arrival: ReadingPositionArrival) -> Bool {
        write(position, for: bookId, arrival: arrival, makesFolder: true)
    }

    @discardableResult
    private func write(_ position: CoreTextReadingPosition, for bookId: String, arrival: ReadingPositionArrival,
                       offsetSpace: Int? = nil, makesFolder: Bool = false) -> Bool {
        // A converted book's text version, from its reader (`ConvertedTextVersions`).
        let textVersion = ConvertedTextVersions.shared.version(for: bookId)
        let identities = TXTIndexIdentities.shared
        let replacesApart = identities.positionIsApart(bookId: bookId)
        if replacesApart, arrival != .chosen {
            // The saved position is another device's, in another chapter index. The place this
            // reader opened at is not reading, and its first page settles like any page: only
            // a place read to, or the start when the reader chose it, replaces it (FB-296).
            guard position.spineIndex != 0 || position.charOffset != 0 else { return true }
            // Nor is that device's own place, which a session that restored it before the
            // index was known may still hold: saved again, it would go out as this index's.
            // A page turned to is reading, the same coordinates or not.
            if arrival == .resting, let data = try? Data(contentsOf: fileURL(for: bookId)),
               let stored = try? decoder.decode(CoreTextReadingPosition.self, from: data),
               stored.spineIndex == position.spineIndex, stored.charOffset == position.charOffset { return true }
        }
        let txtIndex = arrival == .chosen ? identities.stampForChosenChapter(of: bookId) : identities.stamp(for: bookId)
        var stored = StoredPosition(position, textVersion: textVersion, txtIndex: txtIndex)
        stored.offsetSpace = offsetSpace
        let url = fileURL(for: bookId)
        if arrival == .resting, !replacesApart, txtIndex != nil || offsetSpace != nil, let data = try? Data(contentsOf: url),
           let saved = try? decoder.decode(StoredPosition.self, from: data) {
            // The reader saves as it closes, read or not, so a place saved again where the record
            // reads is not reading, and stamps are not put on it: an unstamped place would carry
            // this device's index, one taken from another device because it fits this index
            // (FB-296) would go back as one that device cannot read, and one the browser engine
            // could not convert, still in the legacy engine's offsets, would say it counts in the
            // engine's text. Nor does a converted place (`convertSavedPosition`) go out as read
            // now. A place read to replaces the record; one with these stamps already is an
            // ordinary save.
            let reading = localReading(of: data, bookId: bookId)
            let changesStamps = saved.txtIndex != txtIndex || saved.offsetSpace != offsetSpace
            if (reading?.position ?? saved.position) == position, reading != nil || changesStamps { return true }
            // A sync replaced the record while the reader stayed open, with a place another
            // device read through another index: what the open found apart no longer says so.
            // Where the reader rests is the older place, and not reading.
            if let txtIndex, let theirs = reading?.txtIndex ?? saved.txtIndex, theirs != txtIndex { return true }
        }
        do {
            if makesFolder { try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true) }
            try encoder.encode(stored).write(to: url, options: .atomic)
        } catch {
            // The record stands as it was, and so does what reads it: its conversion, and
            // the open's finding that it is another index's.
            AppLogger.cache("[ProgressTrace][PositionStore] save failed bookId=\(bookId): \(error)", level: .error)
            return false
        }
        if replacesApart { identities.positionWasReplaced(bookId: bookId) }
        removeLocalReading(for: bookId)
        #if os(iOS)
        // Debounce the cloud push: positions save on every page turn, so writing
        // each one directly would flood Firestore.
        Task { @MainActor in
            FirestoreSyncManager.shared.scheduleReadingPositionPush(position, for: bookId, textVersion: textVersion,
                                                                    txtIndex: txtIndex, countsPictures: stored.countsPictures,
                                                                    offsetSpace: offsetSpace)
        }
        #else
        // Sync is not on the Mac yet: the place is saved on this Mac only
        // (Technotes/MacAppPlan-2026-12-14.md).
        #endif
        AppLogger.cache("[ProgressTrace][PositionStore] save bookId=\(bookId) spine=\(position.spineIndex) charOffset=\(position.charOffset)")
        return true
    }

    func load(for bookId: String) async -> CoreTextReadingPosition? {
        loadSync(for: bookId)
    }

    func loadSync(for bookId: String) -> CoreTextReadingPosition? {
        do {
            return try loadChecked(for: bookId)
        } catch {
            AppLogger.cache("[ProgressTrace][PositionStore] load bookId=\(bookId) failed: \(error)", level: .error)
            return nil
        }
    }

    func savedChapter(for bookId: String) -> Int? {
        do {
            let data = try Data(contentsOf: fileURL(for: bookId))
            return try decoder.decode(CoreTextReadingPosition.self, from: data).spineIndex
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        } catch {
            AppLogger.cache("[PositionStore] saved chapter unreadable bookId=\(bookId): \(error)", level: .error)
            return nil
        }
    }

    /// The saved place, nil when there is none to restore (no file; a TXT place of another
    /// chapter index; offsets into another text version). Throws when the file is there and
    /// cannot be read or decoded: a reader that took that for "no place" would save over it.
    func loadChecked(for bookId: String) throws -> CoreTextReadingPosition? {
        if TXTIndexIdentities.shared.positionIsApart(bookId: bookId) {
            AppLogger.cache("[TXTIndex] position of another chapter index not restored bookId=\(bookId)", level: .notice)
            return nil
        }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL(for: bookId))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // Only a file that is not there is no place: `fileExists` also says false for a
            // folder this process may not search, where the file stands.
            AppLogger.cache("[ProgressTrace][PositionStore] load bookId=\(bookId) result=miss")
            return nil
        }
        let position = try localReading(of: data, bookId: bookId)?.position
            ?? decoder.decode(CoreTextReadingPosition.self, from: data)
        AppLogger.cache("[ProgressTrace][PositionStore] load bookId=\(bookId) spine=\(position.spineIndex) charOffset=\(position.charOffset)")
        if ConvertedTextVersions.shared.version(for: bookId) != nil {
            let stamp = (try? decoder.decode(StoredPosition.self, from: data))?.textVersion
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
        guard let data = try? Data(contentsOf: fileURL(for: bookId)) else { return nil }
        if let reading = localReading(of: data, bookId: bookId) { return reading.txtIndex }
        do {
            return try decoder.decode(StoredPosition.self, from: data).txtIndex
        } catch {
            AppLogger.cache("[TXTIndex] unreadable position file bookId=\(bookId): \(error)", level: .error)
            return nil
        }
    }

    func offsetSpace(for bookId: String) -> Int? {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL(for: bookId))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        } catch {
            AppLogger.cache("[OnlineOffsets] unreadable position file bookId=\(bookId): \(error)", level: .error)
            return nil
        }
        if let reading = localReading(of: data, bookId: bookId) { return reading.offsetSpace }
        do {
            return try decoder.decode(StoredPosition.self, from: data).offsetSpace
        } catch {
            AppLogger.cache("[OnlineOffsets] unreadable position file bookId=\(bookId): \(error)", level: .error)
            return nil
        }
    }

    func countsPictures(for bookId: String) -> Bool {
        guard let data = try? Data(contentsOf: fileURL(for: bookId)) else { return true }
        do {
            return try decoder.decode(StoredPosition.self, from: data).countsPictures == true
        } catch {
            AppLogger.cache("[PictureOffsets] unreadable position file bookId=\(bookId): \(error)")
            return true
        }
    }

    // MARK: Re-split conversions

    /// How this device reads a saved record after a conversion moved it — a TXT re-split
    /// (`txtIndex`), or the browser engine taking over an online, Markdown or TXT book's place from the
    /// legacy engine (`offsetSpace`): kept beside the record (`<book id>.txt-place.json`, named for
    /// the first kind), never in it. The record is what syncs, so it keeps its bytes, its sync
    /// hash and its time, and a conversion is no edit to any merge. It holds for the record it
    /// was made for and no other: one a sync or a save replaced is read as it is stored.
    fileprivate struct LocalReading: Codable {
        let from: StoredPosition
        let position: CoreTextReadingPosition
        /// The TXT chapter index the converted place counts in; nil for a book that is not a TXT.
        let txtIndex: String?
        /// The text the converted place counts in (`OffsetSpace`); nil for the legacy engine's.
        /// Each conversion keeps the other's stamp: a TXT book's place is re-split in the index
        /// and moved to the browser engine's offsets, in either order, and a conversion that
        /// dropped the other stamp would leave the place read through the wrong index or moved
        /// a second time.
        var offsetSpace: Int?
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

    func convertSavedPosition(for bookId: String, from original: CoreTextReadingPosition,
                              to position: CoreTextReadingPosition, offsetSpace: Int) throws -> Bool {
        let url = fileURL(for: bookId)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        // Read once, as a TXT conversion.
        let data = try Data(contentsOf: url)
        let saved = try decoder.decode(StoredPosition.self, from: data)
        let reading = localReading(of: data, bookId: bookId)
        let place = reading?.position ?? saved.position
        let space = reading.map(\.offsetSpace) ?? saved.offsetSpace
        let stamp = reading.map(\.txtIndex) ?? saved.txtIndex
        if place == position, space == offsetSpace { return true }
        guard place == original, space == nil else { return false }
        try encoder.encode(LocalReading(from: saved, position: position, txtIndex: stamp, offsetSpace: offsetSpace))
            .write(to: localReadingURL(for: bookId), options: .atomic)
        AppLogger.cache("[OffsetSpace] saved position converted bookId=\(bookId) spine=\(position.spineIndex) charOffset=\(original.charOffset)→\(position.charOffset)")
        return true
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
        let stamp = reading.map(\.txtIndex) ?? saved.txtIndex
        let space = reading.map(\.offsetSpace) ?? saved.offsetSpace
        // Converted already: a commit replayed after an interruption.
        if place == position, stamp == txtIndex { return true }
        guard place == original, stamp == originalStamp else { return false }
        try encoder.encode(LocalReading(from: saved, position: position, txtIndex: txtIndex, offsetSpace: space))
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
        /// The text it counts in (`OffsetSpace`); encoded only when present. Absent,
        /// an online, Markdown or TXT book's place is the legacy engine's, moved once the browser
        /// engine lays out its chapter (`LegacyPosition`).
        var offsetSpace: Int?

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

    /// Another device's positions, from Firestore, with the stamps it wrote beside them.
    static func replacePositionsFromSync(_ positions: [String: SyncedReadingPosition]) {
        JSONFileReadingPositionStore().applySyncItems(positions.map { bookId, synced in
            ReadingPositionSyncItem(bookId: bookId, position: synced.position, countsPictures: synced.countsPictures,
                                    textVersion: synced.textVersion, txtIndex: synced.txtIndex,
                                    offsetSpace: synced.offsetSpace)
        })
    }

    // MARK: Sync

    /// Every book's saved position, with when it was saved: the file's modification date, the
    /// clock iCloud merges positions by (`ICloudSyncManager`, "reading_positions_v1"). Only
    /// `<book id>.json` files, as they are stored: the folder also holds TXT re-index journals
    /// and conversions (`LocalReading`), which stay on this device.
    func syncItems() -> [(item: ReadingPositionSyncItem, savedAt: Date)] {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: baseURL.path)
        } catch {
            AppLogger.cache("[PositionSync] position folder unreadable: \(error)", level: .error)
            return []
        }
        return names.compactMap { name -> (item: ReadingPositionSyncItem, savedAt: Date)? in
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
                return nil
            }
        }
    }

    /// Writes the positions another device saved over this device's, as that device stamped
    /// them, and returns how many it wrote. One already saved here as it is, or one of a text
    /// version other than this device's saved position, is left: each version indexes its own
    /// text, and this device can read only its own.
    ///
    /// `held(after:over:)` says beforehand what it leaves: a place it keeps is one the sync must
    /// know this device kept.
    @discardableResult
    func applySyncItems(_ items: [ReadingPositionSyncItem]) -> Int {
        var written = 0
        for item in items {
            let url = fileURL(for: item.bookId)
            if FileManager.default.fileExists(atPath: url.path) {
                do {
                    let saved = try decoder.decode(StoredPosition.self, from: Data(contentsOf: url))
                    let mine = ReadingPositionSyncItem(bookId: item.bookId, saved)
                    if mine == item { continue }
                    // The same place without a stamp this device wrote: a build that does not
                    // know the stamp synced it back (an iCloud upload re-encodes every item; a
                    // Firestore write leaves out what it cannot name). Taken, the place would be
                    // read as unstamped and moved again — by its pictures (`countsPictures`),
                    // from legacy offsets (`offsetSpace`) — or read through whichever index is
                    // here (`txtIndex`). Delete once no build from before 3-5 (2026-12) syncs.
                    if mine.keepsStamps(over: item) {
                        AppLogger.cache("[PositionSync] synced position kept with its stamps bookId=\(item.bookId)")
                        continue
                    }
                    if mine.indexesAnotherText(than: item) {
                        AppLogger.cache("[ConvertedText] synced position of another text version kept apart bookId=\(item.bookId) saved=\(saved.textVersion.map(String.init) ?? "none") synced=\(item.textVersion.map(String.init) ?? "none")", level: .notice)
                        continue
                    }
                } catch {
                    AppLogger.cache("[PositionSync] unreadable position file bookId=\(item.bookId), replaced: \(error)", level: .error)
                }
            }
            // A TXT's is written whichever index it counts in: its reader decides as it opens
            // (`TXTReaderIndexMigrationService`). Left out here, the file and the merge's
            // shadow would disagree, and the next sync would upload the older place as new.
            var stored = StoredPosition(item.position, countsPictures: item.countsPictures, textVersion: item.textVersion,
                                        txtIndex: item.txtIndex)
            stored.offsetSpace = item.offsetSpace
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

    /// What a device that holds `saved` holds once `synced` are applied (`applySyncItems`).
    static func held(after synced: [ReadingPositionSyncItem],
                     over saved: [ReadingPositionSyncItem]) -> [ReadingPositionSyncItem] {
        let mine = Dictionary(saved.map { ($0.bookId, $0) }, uniquingKeysWith: { _, last in last })
        return synced.map { item in
            guard let own = mine[item.bookId], own.keepsStamps(over: item) || own.indexesAnotherText(than: item)
            else { return item }
            return own
        }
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
    /// The text the place counts in (`OffsetSpace`); absent from a legacy place.
    var offsetSpace: Int?

    init(bookId: String, position: CoreTextReadingPosition, countsPictures: Bool? = nil, textVersion: Int? = nil,
         txtIndex: String? = nil, offsetSpace: Int? = nil) {
        self.bookId = bookId
        spineIndex = position.spineIndex
        charOffset = position.charOffset
        translationOffset = position.translationOffset
        self.countsPictures = countsPictures
        self.textVersion = textVersion
        self.txtIndex = txtIndex
        self.offsetSpace = offsetSpace
    }

    fileprivate init(bookId: String, _ saved: JSONFileReadingPositionStore.StoredPosition) {
        self.init(bookId: bookId,
                  position: CoreTextReadingPosition(spineIndex: saved.spineIndex, charOffset: saved.charOffset,
                                                    translationOffset: saved.translationOffset),
                  countsPictures: saved.countsPictures, textVersion: saved.textVersion, txtIndex: saved.txtIndex,
                  offsetSpace: saved.offsetSpace)
    }

    var position: CoreTextReadingPosition {
        CoreTextReadingPosition(spineIndex: spineIndex, charOffset: charOffset, translationOffset: translationOffset)
    }

    /// Whether this item, as saved here, stays over `synced`: the same place, and every stamp
    /// `synced` lacks of those a build may not know (`countsPictures`; `txtIndex`, before 3.0.3;
    /// `offsetSpace`) one this item has, the others equal. A build before 3.0.3 drops the last
    /// two together from a TXT place.
    func keepsStamps(over synced: ReadingPositionSyncItem) -> Bool {
        guard synced.countsPictures == nil || synced.countsPictures == countsPictures,
              synced.txtIndex == nil || synced.txtIndex == txtIndex,
              synced.offsetSpace == nil || synced.offsetSpace == offsetSpace else { return false }
        var taken = synced
        taken.countsPictures = countsPictures
        taken.txtIndex = txtIndex
        taken.offsetSpace = offsetSpace
        return taken == self
    }

    /// Whether this item, as saved here, indexes another converted text than `synced`: each device
    /// keeps the place of its own.
    func indexesAnotherText(than synced: ReadingPositionSyncItem) -> Bool {
        (textVersion ?? ConvertedTextVersions.unstamped) != (synced.textVersion ?? ConvertedTextVersions.unstamped)
    }

    /// The item as the iCloud merge hashes it: without `offsetSpace`. A build that does not know
    /// the stamp uploads the item without it, and seen in the hash that would read as an edit:
    /// taken, it would be put back here (`keepsStamps(over:)`), and the item uploaded again,
    /// on every round with that build. The stamp moves with the place it describes, so an item
    /// stamped anew is one whose place changed. It still uploads.
    var hashedForSync: ReadingPositionSyncItem {
        var item = self
        item.offsetSpace = nil
        return item
    }
}

/// A reading position from another device, with the converted text version it indexes
/// (nil for a book that is not converted, or one saved unstamped).
struct SyncedReadingPosition: Equatable, Sendable {
    var position: CoreTextReadingPosition
    var textVersion: Int?
    /// A TXT's chapter index (`TXTIndexIdentity`).
    var txtIndex: String?
    /// The 0.11 stamp (`ReadingPositionSyncItem.countsPictures`).
    var countsPictures: Bool?
    /// The text the place counts in (`OffsetSpace`).
    var offsetSpace: Int?

    init(position: CoreTextReadingPosition, textVersion: Int? = nil, txtIndex: String? = nil,
         countsPictures: Bool? = nil, offsetSpace: Int? = nil) {
        self.position = position
        self.textVersion = textVersion
        self.txtIndex = txtIndex
        self.countsPictures = countsPictures
        self.offsetSpace = offsetSpace
    }

    /// The place the stamps are written beside in Firestore (`stampedAt`), to tell them from
    /// stamps a build that does not know them left standing: its merge write replaces the
    /// place and keeps every key it leaves out.
    static func stampedAt(_ position: CoreTextReadingPosition) -> [Int] {
        [position.spineIndex, position.charOffset, position.translationOffset ?? -1]
    }

    /// A Firestore position with the stamps written beside it, kept only when they were
    /// written beside this place.
    init(remote position: CoreTextReadingPosition, textVersion: Int?, txtIndex: String?, countsPictures: Bool?,
         offsetSpace: Int?, stampedAt: [Int]?) {
        let stamped = stampedAt == Self.stampedAt(position)
        self.init(position: position, textVersion: textVersion, txtIndex: txtIndex,
                  countsPictures: stamped ? countsPictures : nil, offsetSpace: stamped ? offsetSpace : nil)
    }
}
