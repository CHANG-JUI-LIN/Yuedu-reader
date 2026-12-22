import Foundation
import Testing
import YueduCoreText
@testable import yuedu_app

/// An online book's saved reading place moved from the legacy engine's offsets to the browser
/// engine's (`LegacyPosition`, PLAN 3-5c), the stamp that says so, and how the stamps
/// survive the three syncs and builds that do not know them.
@Suite("Legacy online position", .serialized)
@MainActor
struct LegacyOnlinePositionTests {
    typealias Text = LegacyOnlineTextTests
    static let browserText = OffsetSpace.browserText

    final class Folder {
        let url: URL
        let store: JSONFileReadingPositionStore

        init() throws {
            url = FileManager.default.temporaryDirectory
                .appendingPathComponent("LegacyPosition-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            store = JSONFileReadingPositionStore(baseURL: url)
        }

        deinit { try? FileManager.default.removeItem(at: url) }

        func record(_ bookId: String) throws -> Data {
            try Data(contentsOf: url.appendingPathComponent("\(bookId).json"))
        }

        func item(_ bookId: String) -> ReadingPositionSyncItem? {
            store.syncItems().first { $0.item.bookId == bookId }?.item
        }
    }

    static func place(_ offset: Int, spine: Int = 3) -> CoreTextReadingPosition {
        CoreTextReadingPosition(spineIndex: spine, charOffset: offset)
    }

    func plainBasic() async throws -> LegacyText {
        let settings = Text.settings(.plain)
        let rules = Text.Rules.presets.list
        let laid = try await Text().layout(try await Text.chapterHTML("plain-basic"), settings: settings, rules: rules)
        return try LegacyOnlineText.rebuilt(html: laid.html, engineText: laid.text, settings: settings, rules: rules)
    }

    // MARK: - The move

    @Test("a place maps to the next character both texts have; a chapter's start, its end and 整章翻譯 are kept apart")
    func moved() async throws {
        let legacy = try await plainBasic()
        let text = legacy.text as NSString
        let body = text.range(of: "清晨").location
        let moved = LegacyPosition.moved(Self.place(body), legacy: legacy)
        #expect(moved == Self.place(legacy.offset(forLegacy: body)))
        #expect(moved.charOffset < body, "the legacy string's title line and breaks are gone")

        #expect(LegacyPosition.moved(Self.place(0), legacy: legacy) == Self.place(0))
        let end = CoreTextReadingPosition.chapterEnd(3)
        #expect(LegacyPosition.moved(end, legacy: legacy) == end)
        var translated = Self.place(body)
        translated.translationOffset = 12
        #expect(LegacyPosition.moved(translated, legacy: legacy) == moved, "back to its paragraph in the book's text")
    }

    // MARK: - The local conversion

    @Test("a conversion is read, not saved: the record keeps its bytes, and an unread close writes nothing")
    func conversionIsLocal() async throws {
        let folder = try Folder()
        let bookId = UUID().uuidString
        await folder.store.save(Self.place(120), for: bookId)
        let before = try folder.record(bookId)
        #expect(folder.store.offsetSpace(for: bookId) == nil)

        #expect(try folder.store.convertSavedPosition(for: bookId, from: Self.place(120), to: Self.place(97),
                                                      offsetSpace: Self.browserText))
        #expect(folder.store.loadSync(for: bookId) == Self.place(97))
        #expect(folder.store.offsetSpace(for: bookId) == Self.browserText)
        #expect(folder.store.txtIndexStamp(for: bookId) == nil, "an online conversion is no TXT stamp")
        #expect(try folder.record(bookId) == before)
        #expect(try folder.store.convertSavedPosition(for: bookId, from: Self.place(120), to: Self.place(97),
                                                      offsetSpace: Self.browserText), "replayed")

        // The reader closes where it was put: nothing goes out as read now.
        await folder.store.save(Self.place(97), for: bookId, arrival: .resting, offsetSpace: Self.browserText)
        #expect(try folder.record(bookId) == before)
        #expect(folder.store.loadSync(for: bookId) == Self.place(97))

        // A page turned to replaces it, stamped.
        await folder.store.save(Self.place(150), for: bookId, arrival: .read, offsetSpace: Self.browserText)
        #expect(folder.item(bookId) == ReadingPositionSyncItem(bookId: bookId, position: Self.place(150), countsPictures: true,
                                                               offsetSpace: Self.browserText))
        #expect(folder.store.offsetSpace(for: bookId) == Self.browserText)
        #expect(!(try folder.store.convertSavedPosition(for: bookId, from: Self.place(120), to: Self.place(97),
                                                        offsetSpace: Self.browserText)), "another place is saved by now")
    }

    @Test("a TXT place's re-split and its move to the browser engine keep each other's stamp, in either order")
    func conversionsKeepEachOthersStamp() throws {
        let folder = try Folder()
        func stamped(_ offset: Int, index: String) throws -> String {
            let bookId = UUID().uuidString
            let record = #"{"spineIndex":3,"charOffset":\#(offset),"countsPictures":true,"txtIndex":"\#(index)"}"#
            try Data(record.utf8).write(to: folder.url.appendingPathComponent("\(bookId).json"))
            return bookId
        }

        // Re-split first, then moved.
        let first = try stamped(120, index: "index-a")
        let before = try folder.record(first)
        #expect(try folder.store.convertSavedPosition(for: first, from: Self.place(120), txtIndex: "index-a",
                                                      to: Self.place(110), txtIndex: "index-b"))
        #expect(try folder.store.convertSavedPosition(for: first, from: Self.place(120), txtIndex: "index-a",
                                                      to: Self.place(110), txtIndex: "index-b"), "replayed")
        #expect(folder.store.offsetSpace(for: first) == nil)
        #expect(try folder.store.convertSavedPosition(for: first, from: Self.place(110), to: Self.place(97),
                                                      offsetSpace: Self.browserText))
        #expect(try folder.store.convertSavedPosition(for: first, from: Self.place(110), to: Self.place(97),
                                                      offsetSpace: Self.browserText), "replayed")
        #expect(folder.store.loadSync(for: first) == Self.place(97))
        #expect(folder.store.txtIndexStamp(for: first) == "index-b", "the move keeps the re-split's index")
        #expect(folder.store.offsetSpace(for: first) == Self.browserText)
        #expect(try folder.record(first) == before)

        // Moved first, then re-split in the browser engine's offsets.
        let second = try stamped(120, index: "index-a")
        #expect(try folder.store.convertSavedPosition(for: second, from: Self.place(120), to: Self.place(97),
                                                      offsetSpace: Self.browserText))
        #expect(folder.store.txtIndexStamp(for: second) == "index-a", "the move keeps the record's index")
        #expect(try folder.store.convertSavedPosition(for: second, from: Self.place(97), txtIndex: "index-a",
                                                      to: Self.place(90), txtIndex: "index-b"))
        #expect(try folder.store.convertSavedPosition(for: second, from: Self.place(97), txtIndex: "index-a",
                                                      to: Self.place(90), txtIndex: "index-b"), "replayed")
        #expect(folder.store.loadSync(for: second) == Self.place(90))
        #expect(folder.store.txtIndexStamp(for: second) == "index-b")
        #expect(folder.store.offsetSpace(for: second) == Self.browserText, "the re-split keeps the move's stamp")
        #expect(!(try folder.store.convertSavedPosition(for: second, from: Self.place(97), to: Self.place(80),
                                                        offsetSpace: Self.browserText)), "moved once")
    }

    @Test("a reader closed before its chapter came leaves the legacy place unstamped")
    func closedBeforeTheChapterCame() async throws {
        let folder = try Folder()
        let bookId = UUID().uuidString
        await folder.store.save(Self.place(120), for: bookId)
        let before = try folder.record(bookId)
        await folder.store.save(Self.place(120), for: bookId, arrival: .resting, offsetSpace: Self.browserText)
        #expect(try folder.record(bookId) == before)
        #expect(folder.store.offsetSpace(for: bookId) == nil)
    }

    @Test("a TXT closed unread keeps its record, whichever of the reader's stamps it lacks")
    func unreadCloseKeepsATXTRecord() async throws {
        let folder = try Folder()
        // Saved by a build before 3.0.3 (no index), and by one before the browser engine, its
        // conversion failed: the reader rests where the record says, with stamps it has not.
        for stamp in ["", #","txtIndex":"index-a""#] {
            let bookId = UUID().uuidString
            let record = #"{"spineIndex":3,"charOffset":120,"countsPictures":true\#(stamp)}"#
            try Data(record.utf8).write(to: folder.url.appendingPathComponent("\(bookId).json"))
            TXTIndexIdentities.shared.open(bookId: bookId, stamp: "index-a")
            defer { TXTIndexIdentities.shared.close(bookId: bookId) }
            let before = try folder.record(bookId)

            await folder.store.save(Self.place(120), for: bookId, arrival: .resting, offsetSpace: Self.browserText)
            #expect(try folder.record(bookId) == before)
            #expect(folder.store.offsetSpace(for: bookId) == nil, "still to be converted")

            await folder.store.save(Self.place(150), for: bookId, arrival: .read, offsetSpace: Self.browserText)
            #expect(folder.store.loadSync(for: bookId) == Self.place(150))
            #expect(folder.store.txtIndexStamp(for: bookId) == "index-a")
            #expect(folder.store.offsetSpace(for: bookId) == Self.browserText)
        }
    }

    @Test("the saved place converts once, before the reader restores it; one that needs no text needs no layout")
    func convertSavedPosition() async throws {
        let folder = try Folder()
        let legacy = try await plainBasic()
        let body = (legacy.text as NSString).range(of: "清晨").location
        let bookId = UUID().uuidString
        await folder.store.save(Self.place(body), for: bookId)
        var laidOut = 0
        let lay: @MainActor (Int) async -> LegacyText? = { spine in
            laidOut += 1
            return spine == 3 ? legacy : nil
        }
        #expect(await LegacyPosition.convertSavedPosition(bookId: bookId, positions: folder.store, legacy: lay))
        #expect(folder.store.loadSync(for: bookId) == Self.place(legacy.offset(forLegacy: body)))
        #expect(!(await LegacyPosition.convertSavedPosition(bookId: bookId, positions: folder.store, legacy: lay)))
        #expect(laidOut == 1)

        let opening = UUID().uuidString
        await folder.store.save(Self.place(0), for: opening)
        #expect(!(await LegacyPosition.convertSavedPosition(bookId: opening, positions: folder.store, legacy: lay)))
        var translated = Self.place(0)
        translated.translationOffset = 30
        let inTranslation = UUID().uuidString
        await folder.store.save(translated, for: inTranslation)
        #expect(await LegacyPosition.convertSavedPosition(bookId: inTranslation, positions: folder.store, legacy: lay))
        #expect(folder.store.loadSync(for: inTranslation) == Self.place(0))
        #expect(laidOut == 1)

        let unlaid = UUID().uuidString
        await folder.store.save(Self.place(40, spine: 9), for: unlaid)
        #expect(!(await LegacyPosition.convertSavedPosition(bookId: unlaid, positions: folder.store, legacy: lay)))
        #expect(folder.store.offsetSpace(for: unlaid) == nil, "tried again next time")
    }

    // MARK: - Syncs

    @Test("a synced place that only lacks this device's stamps keeps them; another place replaces it")
    func applySyncKeepsStamps() async throws {
        let folder = try Folder()
        let bookId = UUID().uuidString
        await folder.store.save(Self.place(150), for: bookId, arrival: .read, offsetSpace: Self.browserText)
        let stamped = try #require(folder.item(bookId))

        let stripped = ReadingPositionSyncItem(bookId: bookId, position: Self.place(150))
        #expect(folder.store.applySyncItems([stripped]) == 0)
        #expect(folder.item(bookId) == stamped)

        let further = ReadingPositionSyncItem(bookId: bookId, position: Self.place(400))
        #expect(folder.store.applySyncItems([further]) == 1)
        #expect(folder.item(bookId) == further)
        #expect(folder.store.offsetSpace(for: bookId) == nil, "a legacy place from an older build, moved here")
    }

    @Test("stamps are kept over a synced item only where it lacks them")
    func keepsStamps() {
        let mine = ReadingPositionSyncItem(bookId: "b", position: Self.place(150), countsPictures: true,
                                           offsetSpace: Self.browserText)
        #expect(mine.keepsStamps(over: ReadingPositionSyncItem(bookId: "b", position: Self.place(150))))
        #expect(mine.keepsStamps(over: ReadingPositionSyncItem(bookId: "b", position: Self.place(150), countsPictures: true)))
        #expect(!mine.keepsStamps(over: ReadingPositionSyncItem(bookId: "b", position: Self.place(151))))
        #expect(!mine.keepsStamps(over: ReadingPositionSyncItem(bookId: "b", position: Self.place(150), textVersion: 2)))
        #expect(!mine.keepsStamps(over: ReadingPositionSyncItem(bookId: "b", position: Self.place(150), offsetSpace: 2)))
        // A TXT's, which a build before 3.0.3 writes without either stamp.
        let txt = ReadingPositionSyncItem(bookId: "b", position: Self.place(150), countsPictures: true,
                                          txtIndex: "index-a", offsetSpace: Self.browserText)
        #expect(txt.keepsStamps(over: ReadingPositionSyncItem(bookId: "b", position: Self.place(150))))
        #expect(!txt.keepsStamps(over: ReadingPositionSyncItem(bookId: "b", position: Self.place(150), txtIndex: "index-b")))
        #expect(!mine.keepsStamps(over: ReadingPositionSyncItem(bookId: "b", position: Self.place(150), txtIndex: "index-b")))
        #expect(ICloudSyncManager.syncHash(mine)
            == ICloudSyncManager.syncHash(ReadingPositionSyncItem(bookId: "b", position: Self.place(150), countsPictures: true)))
    }

    @Test("Firestore stamps count only beside the place they were written with")
    func firestoreStamps() {
        let place = Self.place(150)
        let written = SyncedReadingPosition(remote: place, textVersion: nil, txtIndex: nil, countsPictures: true,
                                            offsetSpace: Self.browserText, stampedAt: SyncedReadingPosition.stampedAt(place))
        #expect(written.countsPictures == true)
        #expect(written.offsetSpace == Self.browserText)
        // An older build saved another place over it and left the stamps standing.
        let left = SyncedReadingPosition(remote: Self.place(400), textVersion: nil, txtIndex: nil, countsPictures: true,
                                         offsetSpace: Self.browserText, stampedAt: SyncedReadingPosition.stampedAt(place))
        #expect(left.countsPictures == nil)
        #expect(left.offsetSpace == nil)
        var translated = place
        translated.translationOffset = 3
        #expect(SyncedReadingPosition.stampedAt(translated) != SyncedReadingPosition.stampedAt(place))
    }

    @Test("an older build's upload of the same place reads as no change, and the stamp stays here")
    func iCloudMergeIgnoresAStrippedStamp() async throws {
        let folder = try Folder()
        let bookId = UUID().uuidString
        await folder.store.save(Self.place(150), for: bookId, arrival: .read, offsetSpace: Self.browserText)
        let stamped = try #require(folder.item(bookId))
        var stripped = stamped
        stripped.offsetSpace = nil
        let synced = Date(timeIntervalSince1970: 1_700_000_000)
        let merge = ICloudSyncManager.resolveMerge(
            local: [stamped],
            remote: [FirestoreSyncRecord(id: bookId, value: stripped, updatedAt: synced, deleted: false)],
            shadow: [bookId: SyncShadowEntry(updatedAt: synced, hash: ICloudSyncManager.syncHash(stamped), deleted: false)],
            id: { $0.bookId }, hash: { ICloudSyncManager.syncHash($0) },
            fallbackUpdatedAt: { _ in synced }, now: synced.addingTimeInterval(60)
        )
        #expect(!merge.shouldApplyLocally)
        #expect(merge.shadow[bookId]?.hash == ICloudSyncManager.syncHash(stamped))
        #expect(merge.shadow[bookId]?.updatedAt == synced)
    }

    // MARK: - Bookmarks in a synced book

    static func book(stamped: Bool) -> ReadingBook {
        var book = ReadingBook(title: "Test", author: "Test", contentFilename: "book.txt")
        let bookmark = Bookmark(chapterIndex: 3, chapterTitle: "第1章", position: Self.place(40), length: 6, kind: .highlight,
                                excerpt: "段落的文字。", offsetSpace: stamped ? Self.browserText : nil)
        book.bookmarks = [bookmark]
        return book
    }

    @Test("a book from a build without the stamp gets this device's back, and hashes as before")
    func bookKeepsBookmarkStamps() async throws {
        let mine = Self.book(stamped: true)
        var theirs = mine
        theirs.bookmarks[0].offsetSpace = nil
        #expect(theirs.keepingBookmarkStamps(of: mine).bookmarks == mine.bookmarks)
        #expect(ICloudSyncManager.syncHash(theirs) == ICloudSyncManager.syncHash(mine))

        var moved = theirs
        let old = moved.bookmarks[0]
        moved.bookmarks[0] = Bookmark(chapterIndex: old.chapterIndex, chapterTitle: old.chapterTitle, position: Self.place(41),
                                      length: old.length, kind: old.kind, excerpt: old.excerpt, id: old.id)
        #expect(moved.keepingBookmarkStamps(of: mine).bookmarks[0].offsetSpace == nil, "another place: as it arrived")

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BookStore(metadataFileURL: directory.appendingPathComponent("books.json"))
        store.saveReadingBook(mine)
        var arrived = theirs
        arrived.currentPosition = 0.4
        let snapshot = try #require(store.snapshotForSync([arrived], expectedMutationRevision: store.mutationRevision))
        #expect(store.applySyncSnapshot(try await BookStore.encodeSyncSnapshot(snapshot)))
        let merged = try #require(store.readingBook(id: mine.id))
        #expect(merged.bookmarks[0].offsetSpace == Self.browserText)
        #expect(merged.currentPosition == 0.4)
    }

    @Test("the reader saves the places it comes to in the offset space it is given")
    func navigatorStamps() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let positions = JSONFileReadingPositionStore(baseURL: directory)
        func navigator(_ id: String, offsetSpace: Int?) -> ReaderNavigator {
            let navigator = ReaderNavigator(
                initialState: ReaderPresentationState(
                    location: .chapterStart(0), direction: .ltr, spreadMode: .singlePage,
                    viewportSize: CGSize(width: 320, height: 480),
                    appearance: ReaderAppearance(theme: .sepia, fontSize: 17, lineHeightMultiple: 1.5,
                        lineSpacing: 0, paragraphSpacing: 8, letterSpacing: 0, marginH: 0, marginV: 0,
                        footerHeight: 0, writingMode: .horizontal),
                    pagingStyle: .curl),
                positionStore: positions, bookId: id)
            navigator.offsetSpace = offsetSpace
            return navigator
        }
        let place = CoreTextReadingPosition(spineIndex: 2, charOffset: 40)
        let online = UUID().uuidString, epub = UUID().uuidString
        for (id, offsetSpace) in [(online, OffsetSpace.browserText), (epub, nil)] {
            let reader = navigator(id, offsetSpace: offsetSpace)
            reader.jump(to: place)
            await reader.flush()
            #expect(positions.loadSync(for: id) == place)
        }
        #expect(positions.offsetSpace(for: online) == OffsetSpace.browserText)
        #expect(positions.offsetSpace(for: epub) == nil)
    }
}
