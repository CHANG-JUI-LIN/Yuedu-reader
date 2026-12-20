import Foundation
import UIKit

/// One owner for index publication and location migration. A prepared journal is
/// replayed only after an interrupted multi-file commit; it contains final targets,
/// not a delta, so reopening never applies the mapping twice. Remove this recovery
/// path only if bookmarks, positions and indexes acquire a shared atomic store.
@MainActor
enum TXTReaderIndexMigrationService {
    struct Result {
        let indexes: [TXTMappedChapterIndex]
        let restoredPosition: CoreTextReadingPosition?
        /// The saved position counts in another device's chapter index (`TXTIndexIdentities`):
        /// the reader opens at the book's start and leaves it saved as it is.
        var positionIsApart = false
    }

    /// The saved places that are not this index's, by what says so.
    private struct Apart {
        var position = false
        var bookmarks: Set<UUID> = []
        /// Stamped with another index, and fitting this one.
        var fitting: [UUID: Bookmark] = [:]
        /// One of them carries no stamp: nothing but the fit that failed tells it from a
        /// place of this index, so the index is not published for a later open to trust it by.
        var unstamped = false
    }

    private struct Journal: Codable {
        let version: Int
        let bookId: UUID
        let fingerprint: String
        let fileSize: Int
        let encoding: UInt
        let indexes: [TXTMappedChapterIndex]
        let originalPosition: CoreTextReadingPosition?
        let position: CoreTextReadingPosition?
        let originalBookmarks: [Bookmark]
        let bookmarks: [Bookmark]
        /// v3: the chapter rules `indexes` came from. nil in v1/v2 journals, whose indexes
        /// the hard-coded patterns built, so the next open re-splits them again.
        let rulesFingerprint: String?
        /// The index `originalPosition` counted in when the journal was written; nil for an
        /// unstamped one, and in journals from before stamps, whose positions all were.
        var originalStamp: String?
        /// The position was read through the index this one replaces, so it is this index's
        /// from here on, moved or not (`ReadingPositionStore.convertSavedPosition`). nil in
        /// journals from before conversions, which saved a position where it moved.
        var convertsPosition: Bool?
    }

    /// Journal version written now; v1 and v2 remain replayable.
    private static let journalVersion = 3

    static func complete(
        _ preparation: TXTReaderPreparation,
        store: BookStore,
        positions: any ReadingPositionStore,
        settings: ReaderRenderSettings
    ) async throws -> Result {
        let journalURL = StorageLocations.readingPosition
            .appendingPathComponent("\(preparation.bookId.uuidString).txt-reindex.json")
        // Until this open has decided, the saved places are read as they are stored: an
        // earlier open's entry would hide a position it kept apart.
        TXTIndexIdentities.shared.close(bookId: preparation.bookId.uuidString)
        if FileManager.default.fileExists(atPath: journalURL.path) {
            let journal = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: journalURL))
            guard [1, 2, journalVersion].contains(journal.version), journal.bookId == preparation.bookId,
                  journal.fingerprint == preparation.fingerprint, journal.fileSize == preparation.fileSize,
                  journal.encoding == preparation.encoding.rawValue else {
                throw TXTLocationMigration.Failure.missingSourceIdentity
            }
            // v1 targets predate ruby removal. They are still final targets for
            // ordinary TXT, but cannot be replayed as v7 offsets for marked text.
            // Keep that journal intact until its historical targets can be
            // proven and projected, rather than publishing an ambiguous offset.
            if journal.version == 1 {
                guard journal.indexes.allSatisfy({
                    !AozoraMarkupParser.parse(preparation.mappedTextFile.string(in: $0.byteRange)).hasChanges
                }) else {
                    AppLogger.error("TXT pre-ruby migration journal requires location projection",
                                    context: ["bookId": journal.bookId.uuidString])
                    throw TXTLocationMigration.Failure.missingSourceIdentity
                }
            }
            let replayed = try await commit(journal, preparation: preparation, store: store, positions: positions, url: journalURL)
            return try await opened(replayed.indexes, preparation: preparation, store: store, positions: positions,
                                    settings: settings, verifiesUnstamped: false)
        }
        guard store.readingBook(id: preparation.bookId) != nil else {
            throw TXTLocationMigration.Failure.missingSourceIdentity
        }
        if let current = preparation.cachedChapterIndexes {
            return try await opened(current, preparation: preparation, store: store, positions: positions,
                                    settings: settings, verifiesUnstamped: false)
        }
        let indexes = await Task.detached(priority: .userInitiated) {
            TXTReaderPreparationService.buildChapterIndexes(for: preparation)
        }.value
        guard let old = preparation.previousChapterIndexes else {
            // No index on this device says what the saved places count in: a new import has
            // none, and a book that arrived by sync has another device's (FB-296). Those that
            // fit this index are its own; the rest are kept apart, never renumbered.
            return try await opened(indexes, preparation: preparation, store: store, positions: positions,
                                    settings: settings, verifiesUnstamped: true)
        }
        if let unchanged = try publishIfUnchanged(indexes, preparation: preparation) {
            return try await opened(unchanged, preparation: preparation, store: store, positions: positions,
                                    settings: settings, verifiesUnstamped: false)
        }
        guard let book = store.readingBook(id: preparation.bookId) else {
            throw TXTLocationMigration.Failure.missingSourceIdentity
        }
        let bookId = preparation.bookId.uuidString
        let originalPosition = positions.loadSync(for: bookId)
        let originalStamp = positions.txtIndexStamp(for: bookId)
        let originalSpace = positions.offsetSpace(for: bookId)
        let target = TXTIndexIdentity.stamp(of: indexes, version: TXTChapterParser.indexVersion)
        let previous = TXTIndexIdentity.stamp(of: old, version: preparation.previousIndexVersion ?? TXTChapterParser.indexVersion)
        /// Only a place read through the old index moves: an unstamped one (every build before
        /// stamps saved through the index on its own device) or one stamped as it. One another
        /// device already saved through the new index stays; any other is settled in `opened`.
        func countsInOldIndex(_ stamp: String?) -> Bool { stamp == nil || stamp == previous }
        // v7 indexes (re-split because the chapter rules changed) rendered with Aozora markup
        // removed, as the current builder does; v5/v6 rendered the markup as text.
        let oldParsesAozora = preparation.previousIndexVersion == TXTChapterParser.indexVersion
        let mapping = try TXTLocationMigration(file: preparation.mappedTextFile, oldIndexes: old, newIndexes: indexes,
                                               oldParsesAozoraMarkup: oldParsesAozora)
        let oldBuilder = TXTLazyAttributedStringBuilder(mappedTextFile: preparation.mappedTextFile,
                                                       chapterIndexes: old, parsesAozoraMarkup: oldParsesAozora)
        let newBuilder = TXTLazyAttributedStringBuilder(mappedTextFile: preparation.mappedTextFile, chapterIndexes: indexes)
        var oldStrings: [Int: String] = [:]
        var newStrings: [Int: String] = [:]
        // A place saved in the browser engine's text (`OffsetSpace.browserText`) is read by that
        // text, which has always read 青空文庫 markup.
        let engineMapping = try TXTLocationMigration(file: preparation.mappedTextFile, oldIndexes: old,
                                                     newIndexes: indexes, oldParsesAozoraMarkup: true)
        let rules = ReplaceRuleStore.rules(for: "")
        let oldChapters = TXTBookChapters(mappedTextFile: preparation.mappedTextFile, chapterIndexes: old)
        let newChapters = TXTBookChapters(mappedTextFile: preparation.mappedTextFile, chapterIndexes: indexes)
        var oldEngineTexts: [Int: TXTEngineChapterText] = [:]
        var newEngineTexts: [Int: TXTEngineChapterText] = [:]

        func engineText(_ index: Int, inNewIndex: Bool) async throws -> TXTEngineChapterText {
            if let built = inNewIndex ? newEngineTexts[index] : oldEngineTexts[index] { return built }
            guard let built = try await TXTEngineChapterText.chapter(
                index, of: inNewIndex ? newChapters : oldChapters, settings: settings, rules: rules) else {
                throw TXTLocationMigration.Failure.invalidPosition
            }
            if inNewIndex { newEngineTexts[index] = built } else { oldEngineTexts[index] = built }
            return built
        }

        func newString(_ index: Int) async throws -> String {
            if let built = newStrings[index] { return built }
            let built = try await newBuilder.buildChapter(
                at: index, settings: settings, themeTextColor: .label, themeBackgroundColor: .systemBackground
            ).attributedString.string
            newStrings[index] = built
            return built
        }

        /// `inEngineText`: the place counts in the browser engine's text, not the legacy builder's,
        /// where `side` says what stands at a paragraph's boundary (`TXTEngineChapterText.Side`).
        func remap(_ position: CoreTextReadingPosition, inEngineText: Bool,
                   side: TXTEngineChapterText.Side = .start) async throws -> CoreTextReadingPosition {
            // Source identity preserves offsets when the rendering is unchanged too: the
            // same builder, or no Aozora markup for the older one to have shown.
            if let same = mapping.identicalChapter(for: position.spineIndex),
               inEngineText || oldParsesAozora || !AozoraMarkupParser.parse(
                   preparation.mappedTextFile.string(in: old[position.spineIndex].byteRange)).hasChanges {
                guard position.charOffset >= 0 else { throw TXTLocationMigration.Failure.invalidPosition }
                return .init(spineIndex: same, charOffset: position.charOffset)
            }
            guard old.indices.contains(position.spineIndex) else { throw TXTLocationMigration.Failure.invalidPosition }
            if inEngineText {
                let source = try await engineText(position.spineIndex, inNewIndex: false)
                guard position.charOffset >= 0, position.charOffset <= (source.text as NSString).length else {
                    throw TXTLocationMigration.Failure.invalidPosition
                }
                let lined = CoreTextReadingPosition(spineIndex: position.spineIndex,
                                                    charOffset: source.linedOffset(forEngineOffset: position.charOffset,
                                                                                   side: side))
                let anchor = try engineMapping.anchor(for: lined, oldRendered: source.lined)
                let target = try engineMapping.destination(for: anchor)
                let destination = try await engineText(target, inNewIndex: true)
                let mapped = try engineMapping.position(for: anchor, in: target, newRendered: destination.lined)
                return .init(spineIndex: target, charOffset: destination.engineOffset(forLinedOffset: mapped.charOffset))
            }
            if oldStrings[position.spineIndex] == nil {
                oldStrings[position.spineIndex] = try await oldBuilder.buildChapter(
                    at: position.spineIndex, settings: settings,
                    themeTextColor: .label, themeBackgroundColor: .systemBackground
                ).attributedString.string
            }
            let anchor = try mapping.anchor(for: position, oldRendered: oldStrings[position.spineIndex]!)
            let target = try mapping.destination(for: anchor)
            return try mapping.position(for: anchor, in: target, newRendered: try await newString(target))
        }

        let position: CoreTextReadingPosition?
        let movesPosition = originalPosition != nil && countsInOldIndex(originalStamp)
        if let originalPosition, movesPosition {
            position = try await remap(originalPosition, inEngineText: originalSpace == OffsetSpace.browserText)
        } else {
            position = originalPosition
        }
        var bookmarks: [Bookmark] = []
        for bookmark in book.bookmarks {
            guard countsInOldIndex(bookmark.txtIndex) else {
                bookmarks.append(bookmark)
                continue
            }
            let inEngineText = bookmark.offsetSpace == OffsetSpace.browserText
            let start = try await remap(bookmark.position, inEngineText: inEngineText)
            let (endOffset, overflow) = bookmark.position.charOffset.addingReportingOverflow(bookmark.length)
            guard !overflow else { throw TXTLocationMigration.Failure.invalidPosition }
            // A bookmark of no length ends where it starts: in the engine's text its end, read as
            // an end, would stand before a paragraph boundary its start stands after.
            var end = bookmark.length == 0 ? start : try await remap(
                .init(spineIndex: bookmark.position.spineIndex, charOffset: endOffset),
                inEngineText: inEngineText, side: .end)
            if end.spineIndex != start.spineIndex {
                // A new chapter boundary now falls inside the highlight: it keeps its start
                // and ends with its chapter, as a highlight cannot span chapters.
                let length = inEngineText
                    ? (try await engineText(start.spineIndex, inNewIndex: true).text as NSString).length
                    : (try await newString(start.spineIndex) as NSString).length
                AppLogger.cache("TXT re-split cut a highlight at its chapter end bookId=\(preparation.bookId) bookmark=\(bookmark.id)")
                end = .init(spineIndex: start.spineIndex, charOffset: length)
            }
            guard end.charOffset >= start.charOffset else { throw TXTLocationMigration.Failure.invalidPosition }
            bookmarks.append(Bookmark(
                chapterIndex: start.spineIndex, chapterTitle: indexes[start.spineIndex].title,
                position: start, length: end.charOffset - start.charOffset, kind: bookmark.kind,
                note: bookmark.note, excerpt: bookmark.excerpt, id: bookmark.id, date: bookmark.date,
                annotationStyle: bookmark.annotationStyle, annotationColor: bookmark.annotationColor,
                textVersion: bookmark.textVersion, txtIndex: target, offsetSpace: bookmark.offsetSpace
            ))
        }
        let journal = Journal(version: journalVersion, bookId: preparation.bookId, fingerprint: preparation.fingerprint,
                              fileSize: preparation.fileSize, encoding: preparation.encoding.rawValue, indexes: indexes,
                              originalPosition: originalPosition, position: position,
                              originalBookmarks: book.bookmarks, bookmarks: bookmarks,
                              rulesFingerprint: preparation.ruleSet.fingerprint,
                              originalStamp: originalStamp, convertsPosition: movesPosition)
        guard positions.loadSync(for: bookId) == originalPosition, positions.txtIndexStamp(for: bookId) == originalStamp,
              positions.offsetSpace(for: bookId) == originalSpace,
              store.readingBook(id: preparation.bookId)?.bookmarks == book.bookmarks else {
            throw TXTLocationMigration.Failure.missingSourceIdentity
        }
        try JSONEncoder().encode(journal).write(to: journalURL, options: .atomic)
        _ = try await commit(journal, preparation: preparation, store: store, positions: positions, url: journalURL)
        return try await opened(indexes, preparation: preparation, store: store, positions: positions,
                                settings: settings, verifiesUnstamped: false)
    }

    /// The last step of every open: tells which saved places are this index's, publishes the
    /// index when none was (`verifiesUnstamped`), and enters the book in `TXTIndexIdentities`,
    /// so what its reader saves from here on is stamped and what is kept apart stays unread.
    ///
    /// A place stamped with this index is its own. An unstamped one is too when the device
    /// already held an index (every build before stamps read it through that); with none
    /// (`verifiesUnstamped`), and for one stamped with another index, the place must fit.
    private static func opened(
        _ indexes: [TXTMappedChapterIndex], preparation: TXTReaderPreparation, store: BookStore,
        positions: any ReadingPositionStore, settings: ReaderRenderSettings, verifiesUnstamped: Bool
    ) async throws -> Result {
        let bookId = preparation.bookId.uuidString
        guard let book = store.readingBook(id: preparation.bookId) else {
            throw TXTLocationMigration.Failure.missingSourceIdentity
        }
        let target = TXTIndexIdentity.stamp(of: indexes, version: TXTChapterParser.indexVersion)
        let position = positions.loadSync(for: bookId)
        let apart = try await placesApart(from: indexes, target: target, position: position,
                                          positionStamp: positions.txtIndexStamp(for: bookId),
                                          positionSpace: positions.offsetSpace(for: bookId), bookmarks: book.bookmarks,
                                          preparation: preparation, settings: settings, verifiesUnstamped: verifiesUnstamped)
        if verifiesUnstamped {
            if apart.unstamped {
                // Published, the next open would find an index here and read these unstamped
                // places as its own. The index is rebuilt each open until they are gone.
                AppLogger.cache("TXT index not published: saved places of another index bookId=\(bookId) position=\(apart.position) bookmarks=\(apart.bookmarks.count)", level: .notice)
            } else {
                // Nothing moves: the journal carries the places as they are, and the commit
                // owner publishes the index.
                let journalURL = StorageLocations.readingPosition.appendingPathComponent("\(bookId).txt-reindex.json")
                let journal = Journal(version: journalVersion, bookId: preparation.bookId, fingerprint: preparation.fingerprint,
                                      fileSize: preparation.fileSize, encoding: preparation.encoding.rawValue, indexes: indexes,
                                      originalPosition: position, position: position,
                                      originalBookmarks: book.bookmarks, bookmarks: book.bookmarks,
                                      rulesFingerprint: preparation.ruleSet.fingerprint, convertsPosition: false)
                // A sync can have brought newer places while the chapters rendered. A
                // journal of the older ones would be refused by `commit` at every later open.
                guard positions.loadSync(for: bookId) == position,
                      store.readingBook(id: preparation.bookId)?.bookmarks == book.bookmarks else {
                    throw TXTLocationMigration.Failure.missingSourceIdentity
                }
                try JSONEncoder().encode(journal).write(to: journalURL, options: .atomic)
                _ = try await commit(journal, preparation: preparation, store: store, positions: positions, url: journalURL)
            }
        }
        if apart.position || !apart.bookmarks.isEmpty {
            AppLogger.cache("TXT places of another chapter index kept apart bookId=\(bookId) position=\(apart.position) bookmarks=\(apart.bookmarks.count)", level: .notice)
        }
        TXTIndexIdentities.shared.open(bookId: bookId, stamp: target, positionIsApart: apart.position,
                                       apartBookmarks: apart.bookmarks, fittingBookmarks: apart.fitting)
        return Result(indexes: indexes, restoredPosition: apart.position ? nil : position, positionIsApart: apart.position)
    }

    /// Which saved places do not count in `indexes`. Nothing but a stamp proves a place does;
    /// one without this index's stamp is taken as this index's only when it fits it:
    /// - a position, when its chapter exists and its offset is inside that chapter;
    /// - a bookmark or highlight, when also the chapter's title is the one it was saved under
    ///   and its excerpt is what stands at its offset.
    /// A position stamped with another index is apart without a look: that index is known to
    /// differ, and a position has no title or excerpt to tell which chapters still agree.
    /// A place is read in the text it counts in: the browser engine's (`OffsetSpace.browserText`)
    /// or the legacy builder's.
    private static func placesApart(
        from indexes: [TXTMappedChapterIndex], target: String, position: CoreTextReadingPosition?, positionStamp: String?,
        positionSpace: Int?, bookmarks: [Bookmark], preparation: TXTReaderPreparation, settings: ReaderRenderSettings,
        verifiesUnstamped: Bool
    ) async throws -> Apart {
        func isChecked(_ stamp: String?) -> Bool { stamp == nil ? verifiesUnstamped : stamp != target }
        var apart = Apart()
        guard (position != nil && isChecked(positionStamp)) || bookmarks.contains(where: { isChecked($0.txtIndex) }) else {
            return apart
        }
        let builder = TXTLazyAttributedStringBuilder(mappedTextFile: preparation.mappedTextFile, chapterIndexes: indexes)
        var rendered: [Int: String] = [:]
        let chapters = TXTBookChapters(mappedTextFile: preparation.mappedTextFile, chapterIndexes: indexes)
        let rules = ReplaceRuleStore.rules(for: "")
        var engineTexts: [Int: String] = [:]
        func chapter(_ index: Int, inEngineText: Bool) async throws -> String? {
            guard indexes.indices.contains(index) else { return nil }
            if inEngineText {
                if let built = engineTexts[index] { return built }
                let built = try await TXTEngineChapterText.chapter(index, of: chapters, settings: settings, rules: rules)?.text
                engineTexts[index] = built
                return built
            }
            if let built = rendered[index] { return built }
            let built = try await builder.buildChapter(
                at: index, settings: settings, themeTextColor: .label, themeBackgroundColor: .systemBackground
            ).attributedString.string
            rendered[index] = built
            return built
        }
        func fits(_ place: CoreTextReadingPosition, length: Int, inEngineText: Bool) async throws -> String? {
            guard let text = try await chapter(place.spineIndex, inEngineText: inEngineText),
                  place.charOffset >= 0, length >= 0 else { return nil }
            let (end, overflow) = place.charOffset.addingReportingOverflow(length)
            return !overflow && end <= (text as NSString).length ? text : nil
        }
        /// As a title or an excerpt compares: the page lays a heading out with other spaces
        /// than its index entry has, and an excerpt keeps a picture's U+FFFC.
        func comparable(_ text: String) -> String {
            String(text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) && $0 != "\u{FFFC}" })
        }

        if let position, isChecked(positionStamp) {
            let isApart: Bool
            if positionStamp != nil {
                isApart = true
            } else {
                isApart = try await fits(position, length: 0,
                                         inEngineText: positionSpace == OffsetSpace.browserText) == nil
            }
            apart.position = isApart
            if isApart, positionStamp == nil { apart.unstamped = true }
        }
        for bookmark in bookmarks where isChecked(bookmark.txtIndex) {
            var agrees = false
            if let text = try await fits(bookmark.position, length: bookmark.length,
                                         inEngineText: bookmark.offsetSpace == OffsetSpace.browserText),
               indexes.indices.contains(bookmark.chapterIndex),
               comparable(indexes[bookmark.chapterIndex].title) == comparable(bookmark.chapterTitle) {
                let excerpt = comparable(bookmark.excerpt)
                // Looked for where the place points, not anywhere in the chapter: the words can
                // stand at another offset here (a replace rule dropped a line before them).
                let text = text as NSString
                // An excerpt starts at a whole character (`ReaderDisplayedPosition.excerpt`).
                let offset = bookmark.position.charOffset < text.length
                    ? text.rangeOfComposedCharacterSequence(at: bookmark.position.charOffset).location
                    : bookmark.position.charOffset
                if excerpt.isEmpty {
                    agrees = true
                } else if bookmark.length > 0 {
                    // A highlight's excerpt is the words it covers; one grown by a merge
                    // keeps the excerpt of its first part.
                    agrees = comparable(text.substring(with: NSRange(location: offset, length: bookmark.length))).contains(excerpt)
                } else {
                    // A page bookmark's excerpt is how its page begins.
                    let reach = min(text.length - offset, (bookmark.excerpt as NSString).length * 2 + 64)
                    agrees = comparable(text.substring(with: NSRange(location: offset, length: reach))).hasPrefix(excerpt)
                        // The top bar's bookmark once stood at its chapter's start with the
                        // excerpt of the page it was made on, anywhere in the chapter.
                        || (offset == 0 && comparable(text as String).contains(excerpt))
                }
            }
            if agrees {
                if bookmark.txtIndex != nil { apart.fitting[bookmark.id] = bookmark }
            } else {
                apart.bookmarks.insert(bookmark.id)
                if bookmark.txtIndex == nil { apart.unstamped = true }
            }
        }
        return apart
    }

    /// The index a page outside the reader may list (作品詳情's 目錄): the published one, or
    /// the first one of a book neither read nor annotated, published as `complete` publishes
    /// it, so a position saved at one of its chapters is one the reader can open; or, for a
    /// book whose places came from another device, the one this device builds, unpublished.
    /// nil when listing needs the reader: a journal to replay, or locations to map onto a new index.
    static func indexForListing(
        _ preparation: TXTReaderPreparation,
        store: BookStore,
        positions: any ReadingPositionStore
    ) async throws -> [TXTMappedChapterIndex]? {
        guard let indexes = try await listableIndex(preparation, store: store, positions: positions) else { return nil }
        // A chapter picked from this list is saved before any reader opens (`ReadingChapterPlace`).
        // Unstamped, it would reach a device that splits the book otherwise as its own (FB-296).
        TXTIndexIdentities.shared.list(bookId: preparation.bookId.uuidString,
                                       stamp: TXTIndexIdentity.stamp(of: indexes, version: TXTChapterParser.indexVersion))
        return indexes
    }

    private static func listableIndex(
        _ preparation: TXTReaderPreparation,
        store: BookStore,
        positions: any ReadingPositionStore
    ) async throws -> [TXTMappedChapterIndex]? {
        let journalURL = StorageLocations.readingPosition
            .appendingPathComponent("\(preparation.bookId.uuidString).txt-reindex.json")
        guard !FileManager.default.fileExists(atPath: journalURL.path) else { return nil }
        if let current = preparation.cachedChapterIndexes { return current }
        if preparation.previousChapterIndexes != nil {
            let indexes = await Task.detached(priority: .userInitiated) {
                TXTReaderPreparationService.buildChapterIndexes(for: preparation)
            }.value
            // Locations need no mapping when the new rules split the book the same way.
            return try publishIfUnchanged(indexes, preparation: preparation)
        }
        guard let book = store.readingBook(id: preparation.bookId) else { return nil }
        let indexes = await Task.detached(priority: .userInitiated) {
            TXTReaderPreparationService.buildChapterIndexes(for: preparation)
        }.value
        // `loadSync` hides a position an open reader keeps apart; it is a saved place all the same.
        guard book.bookmarks.isEmpty, !TXTIndexIdentities.shared.positionIsApart(bookId: preparation.bookId.uuidString),
              positions.loadSync(for: preparation.bookId.uuidString) == nil else {
            // Places from another device (FB-296): listed from the index this device's rules
            // build, which is the one its reader opens with. Publishing waits for the reader,
            // which first tells which of those places are this index's (`opened`).
            AppLogger.cache("Work TOC lists an unpublished TXT index bookId=\(preparation.bookId) chapters=\(indexes.count)")
            return indexes
        }
        // A reader opened meanwhile owns the publication from here.
        guard !FileManager.default.fileExists(atPath: journalURL.path),
              store.readingBook(id: preparation.bookId)?.bookmarks.isEmpty == true,
              positions.loadSync(for: preparation.bookId.uuidString) == nil else { return nil }
        let journal = Journal(version: journalVersion, bookId: preparation.bookId, fingerprint: preparation.fingerprint,
                              fileSize: preparation.fileSize, encoding: preparation.encoding.rawValue, indexes: indexes,
                              originalPosition: nil, position: nil, originalBookmarks: [], bookmarks: [],
                              rulesFingerprint: preparation.ruleSet.fingerprint, convertsPosition: false)
        try JSONEncoder().encode(journal).write(to: journalURL, options: .atomic)
        return try await commit(journal, preparation: preparation, store: store, positions: positions, url: journalURL).indexes
    }

    /// Republishes an index from other chapter rules under the current ones when they split
    /// the book identically, so no saved location moves: same chapters, and (for a v7 index)
    /// the same rendering. nil when locations must be mapped through `complete`.
    private static func publishIfUnchanged(_ indexes: [TXTMappedChapterIndex],
                                           preparation: TXTReaderPreparation) throws -> [TXTMappedChapterIndex]? {
        guard preparation.previousIndexVersion == TXTChapterParser.indexVersion,
              preparation.previousChapterIndexes == indexes else { return nil }
        try TXTChapterParser.writeCachedIndexes(indexes, bookId: preparation.bookId, fileSize: preparation.fileSize,
                                               fingerprint: preparation.fingerprint, encoding: preparation.encoding,
                                               rulesFingerprint: preparation.ruleSet.fingerprint)
        AppLogger.cache("TXT index unchanged under new chapter rules bookId=\(preparation.bookId) chapters=\(indexes.count)")
        return indexes
    }

    private static func commit(_ journal: Journal, preparation: TXTReaderPreparation, store: BookStore,
                               positions: any ReadingPositionStore, url: URL) async throws -> Result {
        _ = try TXTLocationMigration(file: preparation.mappedTextFile, oldIndexes: journal.indexes, newIndexes: journal.indexes)
        try await store.commitTXTBookmarks(bookId: journal.bookId, original: journal.originalBookmarks, migrated: journal.bookmarks)
        // The position is not saved at its new place: it is read there (`convertSavedPosition`).
        // The record that syncs stays as it is, so no merge takes the conversion for reading
        // done now, and a place a sync brings at any moment is simply the one saved: it is
        // kept, and `opened` tells whose it is, as for any synced place.
        let bookId = journal.bookId.uuidString
        let stamp = TXTIndexIdentity.stamp(of: journal.indexes, version: TXTChapterParser.indexVersion)
        TXTIndexIdentities.shared.open(bookId: bookId, stamp: stamp)
        if let original = journal.originalPosition, let position = journal.position,
           journal.convertsPosition ?? (position != original) {
            if try !positions.convertSavedPosition(for: bookId, from: original, txtIndex: journal.originalStamp,
                                                   to: position, txtIndex: stamp) {
                AppLogger.cache("TXT index migration kept a position saved since bookId=\(bookId)", level: .notice)
            }
        }
        try TXTChapterParser.writeCachedIndexes(journal.indexes, bookId: journal.bookId,
                                               fileSize: preparation.fileSize, fingerprint: preparation.fingerprint,
                                               encoding: preparation.encoding, rulesFingerprint: journal.rulesFingerprint)
        try FileManager.default.removeItem(at: url)
        AppLogger.cache("TXT index migration committed bookId=\(journal.bookId) chapters=\(journal.indexes.count) bookmarks=\(journal.bookmarks.count)")
        return Result(indexes: journal.indexes, restoredPosition: journal.position)
    }
}
