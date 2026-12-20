import Foundation
import Testing
import YueduCoreText
import UIKit
@testable import yuedu_app

@MainActor
@Suite(.serialized)
struct TXTReaderIndexMigrationTests {
    @Test func previewAndFailedMigrationCannotPublishPositions() {
        #expect(!ReaderProgressSyncPolicy.canPublishIndexPosition(isTXT: true, indexReady: false))
        #expect(ReaderProgressSyncPolicy.canPublishIndexPosition(isTXT: true, indexReady: true))
        #expect(ReaderProgressSyncPolicy.canPublishIndexPosition(isTXT: false, indexReady: false))
    }
    private final class Positions: ReadingPositionStore, @unchecked Sendable {
        let lock = NSLock()
        var value: CoreTextReadingPosition?
        var failWrites = false
        var stamp: String?
        /// The text the place counts in (`OffsetSpace`), kept by a TXT conversion.
        var space: Int?
        var saves = 0
        init(_ position: CoreTextReadingPosition?, stamp: String? = nil) {
            value = position
            self.stamp = stamp
        }
        func save(_ position: CoreTextReadingPosition, for bookId: String) async {
            lock.withLock {
                guard !failWrites else { return }
                saves += 1
                value = position
                stamp = TXTIndexIdentities.shared.stamp(for: bookId)
            }
        }
        func txtIndexStamp(for bookId: String) -> String? { lock.withLock { stamp } }
        func offsetSpace(for bookId: String) -> Int? { lock.withLock { space } }
        func convertSavedPosition(for bookId: String, from original: CoreTextReadingPosition, txtIndex originalStamp: String?,
                                  to position: CoreTextReadingPosition, txtIndex: String) throws -> Bool {
            try lock.withLock {
                guard !failWrites else { throw TXTLocationMigration.Failure.invalidPosition }
                if value == position, stamp == txtIndex { return true }
                guard value == original, stamp == originalStamp else { return false }
                value = position
                stamp = txtIndex
                return true
            }
        }
        func load(for bookId: String) async -> CoreTextReadingPosition? { loadSync(for: bookId) }
        func loadSync(for bookId: String) -> CoreTextReadingPosition? { lock.withLock { value } }
        func flush(for bookId: String) async {}
    }

    @Test(arguments: [false, true])
    func migrationPreservesBookmarksAndReplaysInterruptedCommit(interrupt: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let text = "第1章 開始\n正文。\n第一篇：人仙篇！\n第二篇：地仙篇。\n後文。\n第2章 繼續\n正文。"
        let data = Data(text.utf8)
        let file = directory.appendingPathComponent("book.txt")
        try data.write(to: file)
        var book = ReadingBook(title: "Test", author: "Test", contentFilename: "book.txt")
        let oldPosition = CoreTextReadingPosition.chapterStart(2)
        let metadata = directory.appendingPathComponent("books.json")
        let store = BookStore(metadataFileURL: metadata)
        let positions = Positions(oldPosition)
        let ns = text as NSString
        let titles = ["第1章 開始", "第一篇：人仙篇！", "第二篇：地仙篇。", "第2章 繼續"]
        func byteOffset(_ offset: Int) -> Int { ns.substring(to: offset).utf8.count }
        let old = titles.enumerated().map { ordinal, title in
            let range = ns.range(of: title)
            let start = byteOffset(NSMaxRange(range) + 1)
            let end = ordinal + 1 < titles.count ? byteOffset(ns.range(of: titles[ordinal + 1]).location) : data.count
            return ["index": ordinal, "title": title, "lower": start, "upper": end] as [String: Any]
        }
        let cache = StorageLocations.txtChapterCache.appendingPathComponent("\(book.id.uuidString).json")
        let journal = StorageLocations.readingPosition.appendingPathComponent("\(book.id.uuidString).txt-reindex.json")
        defer {
            TXTChapterParser.deleteCachedIndexes(bookId: book.id)
            try? FileManager.default.removeItem(at: journal)
        }
        let cacheData = try JSONSerialization.data(withJSONObject: [
            "version": 5, "fileSize": data.count, "fingerprint": TXTFileReader.fileFingerprint(data: data),
            "encodingRawValue": String.Encoding.utf8.rawValue, "indexes": old
        ])
        try cacheData.write(to: cache)
        let preparation = try TXTReaderPreparationService.prepare(url: file, bookId: book.id, bookTitle: book.title)
        #expect(preparation.cachedChapterIndexes == nil)
        #expect(preparation.previousChapterIndexes?.count == 4)
        #expect(preparation.previewText.isEmpty)
        let settings = EPUBTestFixtures.renderSettings()
        let oldBuilder = TXTLazyAttributedStringBuilder(mappedTextFile: preparation.mappedTextFile,
                                                       chapterIndexes: try #require(preparation.previousChapterIndexes))
        let oldRendered = try await oldBuilder.buildChapter(at: 2, settings: settings,
                                                           themeTextColor: .label, themeBackgroundColor: .systemBackground)
        // The actual title builder prepends a spacer. A highlight of text starts
        // at its rendered range, not raw-title offset zero (the spacer itself).
        let selectedRange = (oldRendered.attributedString.string as NSString).range(of: "第二篇：地")
        #expect(selectedRange.location != NSNotFound)
        let bookmark = Bookmark(chapterIndex: 2, chapterTitle: "第二篇：地仙篇。",
                                position: .init(spineIndex: 2, charOffset: selectedRange.location),
                                length: selectedRange.length, kind: .highlight, note: "Keep note", excerpt: "第二篇：地")
        book.bookmarks = [bookmark]
        store.replaceBooksFromSync([book])
        var interruptedJournal: Data?
        if interrupt {
            positions.failWrites = true
            do {
                _ = try await TXTReaderIndexMigrationService.complete(preparation, store: store, positions: positions, settings: settings)
                Issue.record("Expected failed position persistence")
            } catch {}
            #expect(try Data(contentsOf: cache) == cacheData)
            #expect(FileManager.default.fileExists(atPath: journal.path))
            // A pre-ruby release can leave its version-1 journal behind. Plain
            // TXT must still replay those already-computed final positions.
            var legacyJournal = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: journal)) as? [String: Any])
            legacyJournal["version"] = 1
            interruptedJournal = try JSONSerialization.data(withJSONObject: legacyJournal)
            try interruptedJournal?.write(to: journal)
            positions.failWrites = false
        }
        let result = try await TXTReaderIndexMigrationService.complete(preparation, store: store, positions: positions, settings: settings)
        #expect(result.indexes.map(\.title) == ["第1章 開始", "第2章 繼續"])
        #expect(result.restoredPosition?.spineIndex == 0)
        #expect((result.restoredPosition?.charOffset ?? 0) > 0)
        let migrated = try #require(store.books.first?.bookmarks.first)
        #expect(migrated.id == bookmark.id)
        #expect(migrated.note == bookmark.note)
        #expect(migrated.length == bookmark.length)
        #expect(migrated.kind == bookmark.kind)
        #expect(migrated.excerpt == bookmark.excerpt)
        #expect(migrated.position == result.restoredPosition)
        let persisted = try JSONDecoder().decode([ReadingBook].self, from: Data(contentsOf: metadata))
        #expect(persisted.first?.bookmarks == store.books.first?.bookmarks)
        #expect(!FileManager.default.fileExists(atPath: journal.path))
        // Simulate termination after all target writes but before journal cleanup.
        if let interruptedJournal { try interruptedJournal.write(to: journal) }
        let reopened = try TXTReaderPreparationService.prepare(url: file, bookId: book.id, bookTitle: book.title)
        #expect(reopened.previousChapterIndexes == nil)
        let repeated = try await TXTReaderIndexMigrationService.complete(reopened, store: store, positions: positions, settings: settings)
        #expect(repeated.restoredPosition == result.restoredPosition)
        #expect(store.books.first?.bookmarks.first == migrated)
        #expect(!FileManager.default.fileExists(atPath: journal.path))
    }

    @Test func newImportPublishesOnlyThroughTheCommitOwner() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("book.txt")
        try Data("第1章 正文\n內容。\n第2章 正文\n內容。".utf8).write(to: file)
        let book = ReadingBook(title: "Test", author: "Test", contentFilename: "book.txt")
        let store = BookStore(metadataFileURL: directory.appendingPathComponent("books.json"))
        store.replaceBooksFromSync([book])
        let positions = Positions(nil)
        defer { TXTChapterParser.deleteCachedIndexes(bookId: book.id) }
        let preparation = try TXTReaderPreparationService.prepare(url: file, bookId: book.id, bookTitle: book.title)
        let result = try await TXTReaderIndexMigrationService.complete(preparation, store: store, positions: positions, settings: EPUBTestFixtures.renderSettings())
        #expect(result.indexes.count == 2)
        #expect(result.restoredPosition == nil)
        let reopened = try TXTReaderPreparationService.prepare(url: file, bookId: book.id, bookTitle: book.title)
        #expect(reopened.cachedChapterIndexes == result.indexes)
        #expect(reopened.previewText.isEmpty)
    }

    /// Places that fit no chapter of this device's index (another device's rules split the
    /// book otherwise) do not stop the book opening: it opens at its start, and they stay
    /// saved as they are, unread, with no index published for a later open to trust them by.
    /// A place saved in the browser engine's text moves by that text (PLAN 4-2): its offsets
    /// count no line break between paragraphs, where the legacy builder's string has one after
    /// each. A place the legacy engine saved, beside it, moves by the legacy string, and each
    /// keeps the text it counts in.
    @Test func placesInTheEngineTextMoveByTheEngineText() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let text = "第1章 開始\n正文。\n第一篇：人仙篇！\n第二篇：地仙篇。\n前文。\n後文。\n第2章 繼續\n正文。"
        let data = Data(text.utf8)
        let file = directory.appendingPathComponent("book.txt")
        try data.write(to: file)
        var book = ReadingBook(title: "Test", author: "Test", contentFilename: "book.txt")
        let ns = text as NSString
        let titles = ["第1章 開始", "第一篇：人仙篇！", "第二篇：地仙篇。", "第2章 繼續"]
        func byteOffset(_ offset: Int) -> Int { ns.substring(to: offset).utf8.count }
        let old = titles.enumerated().map { ordinal, title in
            let range = ns.range(of: title)
            let start = byteOffset(NSMaxRange(range) + 1)
            let end = ordinal + 1 < titles.count ? byteOffset(ns.range(of: titles[ordinal + 1]).location) : data.count
            return ["index": ordinal, "title": title, "lower": start, "upper": end] as [String: Any]
        }
        let cache = StorageLocations.txtChapterCache.appendingPathComponent("\(book.id.uuidString).json")
        defer {
            TXTIndexIdentities.shared.close(bookId: book.id.uuidString)
            TXTChapterParser.deleteCachedIndexes(bookId: book.id)
        }
        try JSONSerialization.data(withJSONObject: [
            "version": 5, "fileSize": data.count, "fingerprint": TXTFileReader.fileFingerprint(data: data),
            "encodingRawValue": String.Encoding.utf8.rawValue, "indexes": old
        ]).write(to: cache)
        let preparation = try TXTReaderPreparationService.prepare(url: file, bookId: book.id, bookTitle: book.title)
        let oldIndexes = try #require(preparation.previousChapterIndexes)
        let settings = EPUBTestFixtures.renderSettings()
        let rules = ReplaceRuleStore.rules(for: "")
        func engineText(_ index: Int, in indexes: [TXTMappedChapterIndex]) async throws -> NSString {
            let chapters = TXTBookChapters(mappedTextFile: preparation.mappedTextFile, chapterIndexes: indexes)
            return try #require(try await TXTEngineChapterText.chapter(index, of: chapters, settings: settings, rules: rules))
                .text as NSString
        }
        func legacyString(_ index: Int, in indexes: [TXTMappedChapterIndex]) async throws -> NSString {
            try await TXTLazyAttributedStringBuilder(mappedTextFile: preparation.mappedTextFile, chapterIndexes: indexes)
                .buildChapter(at: index, settings: settings, themeTextColor: .label, themeBackgroundColor: .systemBackground)
                .attributedString.string as NSString
        }
        let oldEngine = try await engineText(2, in: oldIndexes)
        let oldLegacy = try await legacyString(2, in: oldIndexes)
        let later = oldEngine.range(of: "後文")
        let positions = Positions(.init(spineIndex: 2, charOffset: later.location))
        positions.space = OffsetSpace.browserText
        let inHeading = oldEngine.range(of: "地仙")
        let engineMark = Bookmark(chapterIndex: 2, chapterTitle: "第二篇：地仙篇。",
                                  position: .init(spineIndex: 2, charOffset: inHeading.location),
                                  length: inHeading.length, kind: .highlight, excerpt: "地仙",
                                  offsetSpace: OffsetSpace.browserText)
        let legacyLater = oldLegacy.range(of: "後文")
        let legacyMark = Bookmark(chapterIndex: 2, chapterTitle: "第二篇：地仙篇。",
                                  position: .init(spineIndex: 2, charOffset: legacyLater.location),
                                  length: legacyLater.length, kind: .highlight, excerpt: "後文")
        book.bookmarks = [engineMark, legacyMark]
        let store = BookStore(metadataFileURL: directory.appendingPathComponent("books.json"))
        store.replaceBooksFromSync([book])

        let result = try await TXTReaderIndexMigrationService.complete(preparation, store: store, positions: positions,
                                                                       settings: settings)

        #expect(result.indexes.map(\.title) == ["第1章 開始", "第2章 繼續"])
        let newEngine = try await engineText(0, in: result.indexes)
        let newLegacy = try await legacyString(0, in: result.indexes)
        // The two texts put the words at other offsets, or this proves nothing.
        #expect(newEngine.range(of: "後文").location != newLegacy.range(of: "後文").location)
        #expect(result.restoredPosition == .init(spineIndex: 0, charOffset: newEngine.range(of: "後文").location))
        #expect(positions.value == result.restoredPosition)
        #expect(positions.space == OffsetSpace.browserText)
        let moved = try #require(store.books.first?.bookmarks)
        let engineMoved = try #require(moved.first { $0.id == engineMark.id })
        #expect(engineMoved.position == .init(spineIndex: 0, charOffset: newEngine.range(of: "地仙").location))
        #expect(engineMoved.length == inHeading.length)
        #expect(engineMoved.offsetSpace == OffsetSpace.browserText)
        let legacyMoved = try #require(moved.first { $0.id == legacyMark.id })
        #expect(legacyMoved.position == .init(spineIndex: 0, charOffset: newLegacy.range(of: "後文").location))
        #expect(legacyMoved.offsetSpace == nil)
    }

    /// A bookmark another device saved is its own where it fits the text it counts in: one in
    /// the browser engine's text is read there, not in the legacy builder's string, whose
    /// offsets stand elsewhere (PLAN 4-2).
    @Test func bookmarksInTheEngineTextAreCheckedInTheEngineText() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("book.txt")
        try Data("第1章 起\n內容一。\n第2章 承\n內容二。".utf8).write(to: file)
        var book = ReadingBook(title: "Test", author: "Test", contentFilename: "book.txt")
        let store = BookStore(metadataFileURL: directory.appendingPathComponent("books.json"))
        store.replaceBooksFromSync([book])
        let settings = EPUBTestFixtures.renderSettings()
        let id = book.id.uuidString
        defer {
            TXTIndexIdentities.shared.close(bookId: id)
            TXTChapterParser.deleteCachedIndexes(bookId: book.id)
        }
        func open() async throws -> TXTReaderIndexMigrationService.Result {
            let preparation = try TXTReaderPreparationService.prepare(url: file, bookId: book.id, bookTitle: book.title)
            return try await TXTReaderIndexMigrationService.complete(preparation, store: store, positions: Positions(nil),
                                                                     settings: settings)
        }
        let first = try await open()
        let prepared = try TXTReaderPreparationService.prepare(url: file, bookId: book.id, bookTitle: book.title)
        let chapters = TXTBookChapters(mappedTextFile: prepared.mappedTextFile, chapterIndexes: first.indexes)
        let engine = try #require(try await TXTEngineChapterText.chapter(
            1, of: chapters, settings: settings, rules: ReplaceRuleStore.rules(for: ""))).text as NSString
        let legacy = try await TXTLazyAttributedStringBuilder(chapters: chapters)
            .buildChapter(at: 1, settings: settings, themeTextColor: .label, themeBackgroundColor: .systemBackground)
            .attributedString.string as NSString
        let inEngine = engine.range(of: "內容二").location
        let inLegacy = legacy.range(of: "內容二").location
        #expect(inEngine != inLegacy)
        let engineMark = Bookmark(chapterIndex: 1, chapterTitle: "第2章 承", position: .init(spineIndex: 1, charOffset: inEngine),
                                  excerpt: "內容二", txtIndex: "another-index", offsetSpace: OffsetSpace.browserText)
        let misplaced = Bookmark(chapterIndex: 1, chapterTitle: "第2章 承", position: .init(spineIndex: 1, charOffset: inLegacy),
                                 excerpt: "內容二", txtIndex: "another-index", offsetSpace: OffsetSpace.browserText)
        let legacyMark = Bookmark(chapterIndex: 1, chapterTitle: "第2章 承", position: .init(spineIndex: 1, charOffset: inLegacy),
                                  excerpt: "內容二", txtIndex: "another-index")
        book.bookmarks = [engineMark, misplaced, legacyMark]
        store.replaceBooksFromSync([book])
        _ = try await open()
        #expect(store.books.first?.bookmarks.indexingReadText(of: book.id).map(\.id) == [engineMark.id, legacyMark.id])
    }

    /// A line of the body that a re-split makes a heading: a highlight saved in the engine's text
    /// from that line's start moves to the new chapter's heading, whole, and so does a reading
    /// position there. In the engine's text that start is also where the line before ends.
    @Test func aPlaceStartingALineThatBecomesAHeadingMovesToIt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let text = "第1章 開始\n正文。\n第2章 中間\n前文。\n第3章 結尾\n正文。"
        let data = Data(text.utf8)
        let file = directory.appendingPathComponent("book.txt")
        try data.write(to: file)
        var book = ReadingBook(title: "Test", author: "Test", contentFilename: "book.txt")
        let ns = text as NSString
        func byteOffset(_ offset: Int) -> Int { ns.substring(to: offset).utf8.count }
        // An index from before, which read 第2章 as a line of the first chapter.
        let titles = ["第1章 開始", "第3章 結尾"]
        let old = titles.enumerated().map { ordinal, title in
            let range = ns.range(of: title)
            let start = byteOffset(NSMaxRange(range) + 1)
            let end = ordinal + 1 < titles.count ? byteOffset(ns.range(of: titles[ordinal + 1]).location) : data.count
            return ["index": ordinal, "title": title, "lower": start, "upper": end] as [String: Any]
        }
        let cache = StorageLocations.txtChapterCache.appendingPathComponent("\(book.id.uuidString).json")
        defer {
            TXTIndexIdentities.shared.close(bookId: book.id.uuidString)
            TXTChapterParser.deleteCachedIndexes(bookId: book.id)
        }
        try JSONSerialization.data(withJSONObject: [
            "version": 5, "fileSize": data.count, "fingerprint": TXTFileReader.fileFingerprint(data: data),
            "encodingRawValue": String.Encoding.utf8.rawValue, "indexes": old
        ]).write(to: cache)
        let preparation = try TXTReaderPreparationService.prepare(url: file, bookId: book.id, bookTitle: book.title)
        let oldIndexes = try #require(preparation.previousChapterIndexes)
        let settings = EPUBTestFixtures.renderSettings()
        let rules = ReplaceRuleStore.rules(for: "")
        let oldChapters = TXTBookChapters(mappedTextFile: preparation.mappedTextFile, chapterIndexes: oldIndexes)
        let oldEngine = try #require(try await TXTEngineChapterText.chapter(0, of: oldChapters, settings: settings,
                                                                             rules: rules)).text as NSString
        let lineStart = oldEngine.range(of: "第2章").location
        #expect(oldEngine.substring(to: lineStart).hasSuffix("正文。"), "the line before ends where it starts")
        let positions = Positions(.init(spineIndex: 0, charOffset: lineStart))
        positions.space = OffsetSpace.browserText
        let mark = Bookmark(chapterIndex: 0, chapterTitle: "第1章 開始", position: .init(spineIndex: 0, charOffset: lineStart),
                            length: 3, kind: .highlight, excerpt: "第2章", offsetSpace: OffsetSpace.browserText)
        book.bookmarks = [mark]
        let store = BookStore(metadataFileURL: directory.appendingPathComponent("books.json"))
        store.replaceBooksFromSync([book])

        let result = try await TXTReaderIndexMigrationService.complete(preparation, store: store, positions: positions,
                                                                       settings: settings)

        #expect(result.indexes.map(\.title) == ["第1章 開始", "第2章 中間", "第3章 結尾"])
        #expect(result.restoredPosition == .chapterStart(1))
        let moved = try #require(store.books.first?.bookmarks.first)
        #expect(moved.position == .chapterStart(1))
        #expect(moved.length == 3)
        #expect(moved.offsetSpace == OffsetSpace.browserText)
    }

    /// A bookmark another device's index stamped, found to fit this one, and moved into the
    /// browser engine's text when its chapter is laid out here: it keeps its stamp, counts in the
    /// engine's text, and is still this index's, as moved.
    @Test func aFittingBookmarkOfAnotherIndexStaysOnceMovedIntoTheEngineText() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("book.txt")
        try Data("第1章 起\n內容一。\n第2章 承\n內容二。\n更多的內容。".utf8).write(to: file)
        var book = ReadingBook(title: "Test", author: "Test", contentFilename: "book.txt")
        let store = BookStore(metadataFileURL: directory.appendingPathComponent("books.json"))
        store.replaceBooksFromSync([book])
        let settings = EPUBTestFixtures.renderSettings()
        let id = book.id.uuidString
        defer {
            TXTIndexIdentities.shared.close(bookId: id)
            TXTChapterParser.deleteCachedIndexes(bookId: book.id)
        }
        func open() async throws -> TXTReaderIndexMigrationService.Result {
            let preparation = try TXTReaderPreparationService.prepare(url: file, bookId: book.id, bookTitle: book.title)
            return try await TXTReaderIndexMigrationService.complete(preparation, store: store, positions: Positions(nil),
                                                                     settings: settings)
        }
        let first = try await open()
        let prepared = try TXTReaderPreparationService.prepare(url: file, bookId: book.id, bookTitle: book.title)
        let chapters = TXTBookChapters(mappedTextFile: prepared.mappedTextFile, chapterIndexes: first.indexes)
        let legacy = try await TXTLazyAttributedStringBuilder(chapters: chapters)
            .buildChapter(at: 1, settings: settings, themeTextColor: .label, themeBackgroundColor: .systemBackground)
            .attributedString.string as NSString
        let words = legacy.range(of: "更多")
        let mark = Bookmark(chapterIndex: 1, chapterTitle: "第2章 承", position: .init(spineIndex: 1, charOffset: words.location),
                            length: words.length, kind: .highlight, excerpt: "更多", txtIndex: "another-index")
        book.bookmarks = [mark]
        store.replaceBooksFromSync([book])
        _ = try await open()
        #expect(store.books.first?.bookmarks.indexingReadText(of: book.id).map(\.id) == [mark.id])
        #expect(store.holdsLegacyBookmarks(bookId: book.id, spine: 1))

        let apart = try #require(await EPUBPageRenderer().legacyTXTChapter(
            chapters: chapters, bookIdentifier: id, renderSize: CGSize(width: 300, height: 400), settings: settings, spine: 1))
        #expect(store.moveLegacyBookmarks(bookId: book.id, spine: 1, legacy: apart.legacy, engineText: apart.engineText))

        let moved = try #require(store.books.first?.bookmarks.first)
        #expect(moved.position.charOffset == (apart.engineText as NSString).range(of: "更多").location)
        #expect(moved.position.charOffset != words.location)
        #expect(moved.txtIndex == "another-index")
        #expect(moved.offsetSpace == OffsetSpace.browserText)
        #expect(store.books.first?.bookmarks.indexingReadText(of: book.id).map(\.id) == [mark.id])
    }

    /// A position a re-split moved and the browser engine then moved again, on the store the app
    /// keeps: read back where both put it, with the new index's stamp and the engine's text; and a
    /// later re-split keeps the text it counts in.
    @Test func conversionsChainOnTheStore() async throws {
        let folder = try LegacyOnlinePositionTests.Folder()
        let store = folder.store
        let bookId = UUID().uuidString
        let saved = CoreTextReadingPosition(spineIndex: 2, charOffset: 40)
        await store.save(saved, for: bookId)
        #expect(store.loadSync(for: bookId) == saved)
        #expect(store.offsetSpace(for: bookId) == nil)

        let resplit = CoreTextReadingPosition(spineIndex: 0, charOffset: 140)
        #expect(try store.convertSavedPosition(for: bookId, from: saved, txtIndex: nil, to: resplit, txtIndex: "index-a"))
        let engine = CoreTextReadingPosition(spineIndex: 0, charOffset: 133)
        #expect(try store.convertSavedPosition(for: bookId, from: resplit, to: engine, offsetSpace: OffsetSpace.browserText))
        #expect(store.loadSync(for: bookId) == engine)
        #expect(store.txtIndexStamp(for: bookId) == "index-a")
        #expect(store.offsetSpace(for: bookId) == OffsetSpace.browserText)

        let again = CoreTextReadingPosition(spineIndex: 1, charOffset: 20)
        #expect(try store.convertSavedPosition(for: bookId, from: engine, txtIndex: "index-a", to: again, txtIndex: "index-b"))
        #expect(store.loadSync(for: bookId) == again)
        #expect(store.txtIndexStamp(for: bookId) == "index-b")
        #expect(store.offsetSpace(for: bookId) == OffsetSpace.browserText)
    }

    @Test func placesOfAnotherIndexAreKeptApart() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("book.txt")
        try Data("第1章 正文\n內容。\n第2章 正文\n內容。".utf8).write(to: file)
        var book = ReadingBook(title: "Test", author: "Test", contentFilename: "book.txt")
        let position = CoreTextReadingPosition(spineIndex: 5, charOffset: 123)
        let outOfRange = Bookmark(chapterIndex: 5, chapterTitle: "Old", position: position)
        // In range, under a title this index gives another chapter.
        let retitled = Bookmark(chapterIndex: 1, chapterTitle: "第3章 正文", position: .chapterStart(1))
        book.bookmarks = [retitled, outOfRange]
        let metadata = directory.appendingPathComponent("books.json")
        let store = BookStore(metadataFileURL: metadata)
        store.replaceBooksFromSync([book])
        let original = try Data(contentsOf: metadata)
        let positions = Positions(position)
        let id = book.id.uuidString
        defer {
            TXTIndexIdentities.shared.close(bookId: id)
            TXTChapterParser.deleteCachedIndexes(bookId: book.id)
        }
        let cache = StorageLocations.txtChapterCache.appendingPathComponent("\(id).json")
        for _ in 0..<2 {
            let preparation = try TXTReaderPreparationService.prepare(url: file, bookId: book.id, bookTitle: book.title)
            let result = try await TXTReaderIndexMigrationService.complete(preparation, store: store, positions: positions, settings: EPUBTestFixtures.renderSettings())
            #expect(result.indexes.count == 2)
            #expect(result.restoredPosition == nil)
            #expect(result.positionIsApart)
            #expect(try Data(contentsOf: metadata) == original)
            #expect(positions.value == position)
            #expect(!FileManager.default.fileExists(atPath: cache.path))
            #expect(TXTIndexIdentities.shared.positionIsApart(bookId: id))
            #expect(store.books.first?.bookmarks.indexingReadText(of: book.id).isEmpty == true)
        }
    }

    /// A stamp settles what fit cannot: on a device that holds an index, an unstamped place is
    /// its own, one stamped with its index is its own, and a position stamped with another
    /// index is kept apart even where its numbers fit.
    @Test func stampedPlacesAreReadByTheirIndex() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("book.txt")
        try Data("第1章 起\n內容一。\n第2章 承\n內容二。".utf8).write(to: file)
        var book = ReadingBook(title: "Test", author: "Test", contentFilename: "book.txt")
        let store = BookStore(metadataFileURL: directory.appendingPathComponent("books.json"))
        store.replaceBooksFromSync([book])
        let settings = EPUBTestFixtures.renderSettings()
        let id = book.id.uuidString
        defer {
            TXTIndexIdentities.shared.close(bookId: id)
            TXTChapterParser.deleteCachedIndexes(bookId: book.id)
        }
        func open(_ positions: Positions) async throws -> TXTReaderIndexMigrationService.Result {
            let preparation = try TXTReaderPreparationService.prepare(url: file, bookId: book.id, bookTitle: book.title)
            return try await TXTReaderIndexMigrationService.complete(preparation, store: store, positions: positions, settings: settings)
        }
        // First open publishes the index; what is saved from then on carries its stamp.
        let fresh = Positions(nil)
        let first = try await open(fresh)
        let target = try #require(TXTIndexIdentities.shared.stamp(for: id))
        #expect(target == TXTIndexIdentity.stamp(of: first.indexes, version: TXTChapterParser.indexVersion))
        await fresh.save(.chapterStart(1), for: id)
        #expect(fresh.stamp == target)
        #expect(try await open(fresh).restoredPosition == .chapterStart(1))

        let place = CoreTextReadingPosition(spineIndex: 1, charOffset: 2)
        #expect(try await open(Positions(place)).restoredPosition == place)
        let foreign = try await open(Positions(place, stamp: "another-index"))
        #expect(foreign.restoredPosition == nil)
        #expect(foreign.positionIsApart)

        // A bookmark stamped with another index is its own where its chapter still agrees.
        // Its excerpt is what stands at its offset, not merely somewhere in the chapter.
        let prepared = try TXTReaderPreparationService.prepare(url: file, bookId: book.id, bookTitle: book.title)
        let rendered = try await TXTLazyAttributedStringBuilder(mappedTextFile: prepared.mappedTextFile, chapterIndexes: first.indexes)
            .buildChapter(at: 1, settings: settings, themeTextColor: .label, themeBackgroundColor: .systemBackground)
            .attributedString.string as NSString
        let words = CoreTextReadingPosition(spineIndex: 1, charOffset: rendered.range(of: "內容二").location)
        let agreeing = Bookmark(chapterIndex: 1, chapterTitle: "第2章 承", position: words, excerpt: "內容二", txtIndex: "another-index")
        let elsewhere = Bookmark(chapterIndex: 1, chapterTitle: "第2章 承", position: .init(spineIndex: 1, charOffset: words.charOffset + 2),
                                 excerpt: "內容二", txtIndex: "another-index")
        let moved = Bookmark(chapterIndex: 0, chapterTitle: "第2章 承", position: .chapterStart(0), txtIndex: "another-index")
        book.bookmarks = [moved, agreeing, elsewhere]
        store.replaceBooksFromSync([book])
        _ = try await open(Positions(nil))
        #expect(store.books.first?.bookmarks.indexingReadText(of: book.id).map(\.id) == [agreeing.id])

        // Moved by the other device under the same id, it is no longer the one looked at.
        let shifted = Bookmark(chapterIndex: 1, chapterTitle: "第2章 承", position: .init(spineIndex: 1, charOffset: words.charOffset + 1),
                               excerpt: "內容二", id: agreeing.id, txtIndex: "another-index")
        book.bookmarks = [moved, shifted, elsewhere]
        store.replaceBooksFromSync([book])
        #expect(store.books.first?.bookmarks.indexingReadText(of: book.id).isEmpty == true)

        // One a sync merges in while the reader stays open has had no such look.
        let late = Bookmark(chapterIndex: 0, chapterTitle: "別的目錄", position: .init(spineIndex: 0, charOffset: 1),
                            length: 2, kind: .highlight, note: "Theirs", excerpt: "別處", txtIndex: "third-index")
        book.bookmarks = [moved, agreeing, elsewhere, late]
        store.replaceBooksFromSync([book])
        #expect(store.books.first?.bookmarks.indexingReadText(of: book.id).map(\.id) == [agreeing.id])
        // A highlight drawn here over the same range is added beside it and removed alone.
        store.addTextAnnotation(bookId: book.id, chapterIndex: 0, chapterTitle: "第1章 起", position: late.position,
                                length: late.length, excerpt: "內容")
        #expect(store.books.first?.bookmarks.count == 5)
        #expect(store.textAnnotationBookmark(bookId: book.id, spineIndex: 0, range: NSRange(location: 1, length: 2))?.id != late.id)
        store.removeTextAnnotation(bookId: book.id, position: late.position, length: late.length)
        #expect(store.books.first?.bookmarks.first { $0.id == late.id } == late)
        #expect(store.books.first?.bookmarks.count == 4)
    }

    /// A parser version that splits the book as before moves nothing, and the position is
    /// this index's all the same: read with the old stamp, the next open took it for another
    /// device's and opened the book at its start. It is converted, never saved: a save would
    /// reach the other devices as newly read, over what they read since.
    @Test func aPositionThatDidNotMoveIsConvertedNotSaved() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("book.txt")
        try Data("第1章 起\n內容一。\n第2章 承\n內容二。".utf8).write(to: file)
        let book = ReadingBook(title: "Test", author: "Test", contentFilename: "book.txt")
        let store = BookStore(metadataFileURL: directory.appendingPathComponent("books.json"))
        store.replaceBooksFromSync([book])
        let settings = EPUBTestFixtures.renderSettings()
        let id = book.id.uuidString
        defer {
            TXTIndexIdentities.shared.close(bookId: id)
            TXTChapterParser.deleteCachedIndexes(bookId: book.id)
        }
        func open(_ positions: Positions) async throws -> TXTReaderIndexMigrationService.Result {
            let preparation = try TXTReaderPreparationService.prepare(url: file, bookId: book.id, bookTitle: book.title)
            return try await TXTReaderIndexMigrationService.complete(preparation, store: store, positions: positions, settings: settings)
        }
        let first = try await open(Positions(nil))
        let cache = StorageLocations.txtChapterCache.appendingPathComponent("\(id).json")
        var older = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as? [String: Any])
        older["version"] = 6
        try JSONSerialization.data(withJSONObject: older).write(to: cache)

        let place = CoreTextReadingPosition(spineIndex: 1, charOffset: 2)
        let positions = Positions(place, stamp: TXTIndexIdentity.stamp(of: first.indexes, version: 6))
        #expect(try await open(positions).restoredPosition == place)
        let current = TXTIndexIdentity.stamp(of: first.indexes, version: TXTChapterParser.indexVersion)
        #expect(positions.stamp == current)
        #expect(positions.saves == 0)
        let again = try await open(positions)
        #expect(again.restoredPosition == place)
        #expect(!again.positionIsApart)

        // So is an unstamped one.
        older["version"] = 6
        try JSONSerialization.data(withJSONObject: older).write(to: cache)
        let unstamped = Positions(place)
        let reopened = try await open(unstamped)
        #expect(reopened.restoredPosition == place)
        #expect(!reopened.positionIsApart)
        #expect(unstamped.saves == 0)
        #expect(unstamped.stamp == current)
    }

    /// A sync can bring another device's place between a re-split's journal and its commit.
    /// It is the place saved: kept, told apart by the open, and the index is published all
    /// the same. The commit used to refuse it, and the book did not open again.
    @Test func aPlaceSyncedDuringAResplitIsKeptAndTheIndexPublished() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("book.txt")
        try Data("第1章 起\n內容一。\n第2章 承\n內容二。".utf8).write(to: file)
        let book = ReadingBook(title: "Test", author: "Test", contentFilename: "book.txt")
        let store = BookStore(metadataFileURL: directory.appendingPathComponent("books.json"))
        store.replaceBooksFromSync([book])
        let settings = EPUBTestFixtures.renderSettings()
        let id = book.id.uuidString
        let journal = StorageLocations.readingPosition.appendingPathComponent("\(id).txt-reindex.json")
        defer {
            TXTIndexIdentities.shared.close(bookId: id)
            TXTChapterParser.deleteCachedIndexes(bookId: book.id)
            try? FileManager.default.removeItem(at: journal)
        }
        func open(_ positions: Positions) async throws -> TXTReaderIndexMigrationService.Result {
            let preparation = try TXTReaderPreparationService.prepare(url: file, bookId: book.id, bookTitle: book.title)
            return try await TXTReaderIndexMigrationService.complete(preparation, store: store, positions: positions, settings: settings)
        }
        let first = try await open(Positions(nil))
        let cache = StorageLocations.txtChapterCache.appendingPathComponent("\(id).json")
        var older = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as? [String: Any])
        older["version"] = 6
        try JSONSerialization.data(withJSONObject: older).write(to: cache)

        let place = CoreTextReadingPosition(spineIndex: 1, charOffset: 2)
        let positions = Positions(place, stamp: TXTIndexIdentity.stamp(of: first.indexes, version: 6))
        positions.failWrites = true
        await #expect(throws: TXTLocationMigration.Failure.self) { _ = try await open(positions) }
        #expect(FileManager.default.fileExists(atPath: journal.path))
        positions.failWrites = false
        // The same chapter and offset, counted in another device's index: not this record.
        positions.stamp = "theirs"

        let result = try await open(positions)
        #expect(result.positionIsApart)
        #expect(result.restoredPosition == nil)
        #expect(positions.value == place)
        #expect(positions.stamp == "theirs")
        #expect(positions.saves == 0)
        #expect(!FileManager.default.fileExists(atPath: journal.path))
        let reopened = try TXTReaderPreparationService.prepare(url: file, bookId: book.id, bookTitle: book.title)
        #expect(reopened.cachedChapterIndexes == first.indexes)
    }

    /// A re-split's conversion is read on this device and saved nowhere: the record that
    /// syncs keeps its bytes and its time, so no merge ranks the conversion as reading done
    /// now, over what another device read since. Reading replaces both.
    @Test func aConvertedPositionIsReadWithoutBeingSaved() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let positions = JSONFileReadingPositionStore(baseURL: directory)
        let id = UUID().uuidString
        defer { TXTIndexIdentities.shared.close(bookId: id) }
        let old = CoreTextReadingPosition(spineIndex: 2, charOffset: 7)
        positions.applySyncItems([ReadingPositionSyncItem(bookId: id, position: old, txtIndex: "old")])
        let file = directory.appendingPathComponent("\(id).json")
        let past = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: file.path)
        let bytes = try Data(contentsOf: file)
        let synced = try #require(positions.syncItems().first)
        func recordIsUntouched() throws -> Bool {
            let now = try #require(positions.syncItems().first)
            return try Data(contentsOf: file) == bytes && now.item == synced.item && now.savedAt == past
                && positions.syncItems().count == 1
        }

        let moved = CoreTextReadingPosition(spineIndex: 0, charOffset: 90)
        #expect(try positions.convertSavedPosition(for: id, from: old, txtIndex: "old", to: moved, txtIndex: "new"))
        #expect(positions.loadSync(for: id) == moved)
        #expect(positions.txtIndexStamp(for: id) == "new")
        #expect(try recordIsUntouched())
        // A commit replayed after an interruption finds it done.
        #expect(try positions.convertSavedPosition(for: id, from: old, txtIndex: "old", to: moved, txtIndex: "new"))

        // The reader restores it and closes unread.
        TXTIndexIdentities.shared.open(bookId: id, stamp: "new")
        await positions.save(moved, for: id)
        #expect(try recordIsUntouched())

        // A second re-split starts from where the first one put it.
        let again = CoreTextReadingPosition(spineIndex: 1, charOffset: 4)
        #expect(try positions.convertSavedPosition(for: id, from: moved, txtIndex: "new", to: again, txtIndex: "newer"))
        #expect(positions.loadSync(for: id) == again)
        #expect(positions.txtIndexStamp(for: id) == "newer")
        #expect(try recordIsUntouched())

        TXTIndexIdentities.shared.open(bookId: id, stamp: "newer")
        let read = CoreTextReadingPosition(spineIndex: 1, charOffset: 300)
        await positions.save(read, for: id)
        #expect(positions.loadSync(for: id) == read)
        #expect(positions.txtIndexStamp(for: id) == "newer")
        #expect(positions.syncItems().first?.item == ReadingPositionSyncItem(bookId: id, position: read, countsPictures: true,
                                                                             txtIndex: "newer"))
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("\(id).txt-place.json").path))
    }

    /// A conversion is of one record. Another device's place that a sync writes before it or
    /// after it is the place saved, the same chapter and offset in another index included.
    @Test func aConversionHoldsOnlyForTheRecordItWasMadeFor() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let positions = JSONFileReadingPositionStore(baseURL: directory)
        let id = UUID().uuidString
        let old = CoreTextReadingPosition(spineIndex: 2, charOffset: 7)
        let moved = CoreTextReadingPosition(spineIndex: 0, charOffset: 90)
        func sync(_ position: CoreTextReadingPosition, _ stamp: String?) {
            positions.applySyncItems([ReadingPositionSyncItem(bookId: id, position: position, txtIndex: stamp)])
        }
        // Before: the re-split spoke of the place counted in "old".
        sync(old, "theirs")
        #expect(try !positions.convertSavedPosition(for: id, from: old, txtIndex: "old", to: moved, txtIndex: "new"))
        #expect(positions.loadSync(for: id) == old)
        #expect(positions.txtIndexStamp(for: id) == "theirs")
        // After.
        sync(old, "old")
        #expect(try positions.convertSavedPosition(for: id, from: old, txtIndex: "old", to: moved, txtIndex: "new"))
        #expect(positions.loadSync(for: id) == moved)
        sync(old, "theirs")
        #expect(positions.loadSync(for: id) == old)
        #expect(positions.txtIndexStamp(for: id) == "theirs")
        let newer = CoreTextReadingPosition(spineIndex: 5, charOffset: 1)
        sync(newer, nil)
        #expect(positions.loadSync(for: id) == newer)
        #expect(positions.txtIndexStamp(for: id) == nil)
    }

    /// A build before stamps syncs the record back without its stamp: the same place still.
    @Test func aConversionOutlivesAnOlderBuildDroppingTheStamp() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let positions = JSONFileReadingPositionStore(baseURL: directory)
        let id = UUID().uuidString
        let old = CoreTextReadingPosition(spineIndex: 2, charOffset: 7)
        let moved = CoreTextReadingPosition(spineIndex: 0, charOffset: 90)
        positions.applySyncItems([ReadingPositionSyncItem(bookId: id, position: old, txtIndex: "old")])
        #expect(try positions.convertSavedPosition(for: id, from: old, txtIndex: "old", to: moved, txtIndex: "new"))
        positions.applySyncItems([ReadingPositionSyncItem(bookId: id, position: old, txtIndex: nil)])
        #expect(positions.loadSync(for: id) == moved)
        #expect(positions.txtIndexStamp(for: id) == "new")
        // Read on by the older build, it is another place.
        let newer = CoreTextReadingPosition(spineIndex: 2, charOffset: 8)
        positions.applySyncItems([ReadingPositionSyncItem(bookId: id, position: newer, txtIndex: nil)])
        #expect(positions.loadSync(for: id) == newer)
        #expect(positions.txtIndexStamp(for: id) == nil)
    }

    /// A chapter picked on 作品詳情 before any reader opened counts in the index that list showed.
    @Test func aChapterChosenFromAListedIndexCarriesItsStamp() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let positions = JSONFileReadingPositionStore(baseURL: directory)
        let id = UUID().uuidString
        positions.applySyncItems([ReadingPositionSyncItem(bookId: id, position: CoreTextReadingPosition(spineIndex: 40, charOffset: 7))])
        TXTIndexIdentities.shared.list(bookId: id, stamp: "listed")
        await positions.save(.chapterStart(5), for: id, arrival: .chosen)
        #expect(positions.syncItems().first?.item.position == .chapterStart(5))
        #expect(positions.txtIndexStamp(for: id) == "listed")
        // Reading saves with the open reader's index, never the list's.
        await positions.save(CoreTextReadingPosition(spineIndex: 5, charOffset: 3), for: id, arrival: .read)
        #expect(positions.txtIndexStamp(for: id) == nil)
    }

    /// A place of another index synced in after the reader opened is not replaced by closing unread.
    @Test func aPlaceSyncedIntoAnOpenReaderOutlivesClosingUnread() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let positions = JSONFileReadingPositionStore(baseURL: directory)
        let id = UUID().uuidString
        defer { TXTIndexIdentities.shared.close(bookId: id) }
        let opened = CoreTextReadingPosition(spineIndex: 3, charOffset: 7)
        positions.applySyncItems([ReadingPositionSyncItem(bookId: id, position: opened)])
        TXTIndexIdentities.shared.open(bookId: id, stamp: "ours")
        let theirs = CoreTextReadingPosition(spineIndex: 40, charOffset: 2)
        positions.applySyncItems([ReadingPositionSyncItem(bookId: id, position: theirs, txtIndex: "theirs")])
        await positions.save(opened, for: id, arrival: .resting)
        #expect(positions.syncItems().first?.item.position == theirs)
        #expect(positions.txtIndexStamp(for: id) == "theirs")
        // Reading here replaces it.
        await positions.save(opened, for: id, arrival: .read)
        #expect(positions.syncItems().first?.item.position == opened)
        #expect(positions.txtIndexStamp(for: id) == "ours")
    }

    @Test func aPositionKeptApartIsReplacedOnlyByReading() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let positions = JSONFileReadingPositionStore(baseURL: directory)
        let id = UUID().uuidString
        defer { TXTIndexIdentities.shared.close(bookId: id) }
        let synced = CoreTextReadingPosition(spineIndex: 40, charOffset: 7)
        positions.applySyncItems([ReadingPositionSyncItem(bookId: id, position: synced, txtIndex: "theirs")])
        #expect(positions.txtIndexStamp(for: id) == "theirs")
        TXTIndexIdentities.shared.open(bookId: id, stamp: "ours", positionIsApart: true)
        #expect(positions.loadSync(for: id) == nil)
        // The reader settles where it opened: not reading, so the synced place stays.
        await positions.save(.chapterStart(0), for: id)
        #expect(positions.syncItems().first?.item.position == synced)
        #expect(positions.txtIndexStamp(for: id) == "theirs")
        // Nor is the synced place itself, flushed by a session that restored it too early.
        await positions.save(synced, for: id)
        #expect(positions.txtIndexStamp(for: id) == "theirs")
        #expect(TXTIndexIdentities.shared.positionIsApart(bookId: id))
        let read = CoreTextReadingPosition(spineIndex: 0, charOffset: 300)
        await positions.save(read, for: id)
        #expect(positions.loadSync(for: id) == read)
        #expect(positions.txtIndexStamp(for: id) == "ours")
    }

    /// The reader's own choice of a place is reading wherever it lands: this index's chapter
    /// of the same number as the one kept apart, or the book's start. Told from a reader
    /// settling where it opened only by its coordinates, it was not saved, and the book
    /// opened at its start again.
    @Test(arguments: [CoreTextReadingPosition(spineIndex: 8, charOffset: 0), .chapterStart(0)], [false, true])
    func aPlaceGoneToReplacesOneKeptApart(chosen: CoreTextReadingPosition, turnsPage: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let positions = JSONFileReadingPositionStore(baseURL: directory)
        let id = UUID().uuidString
        defer { TXTIndexIdentities.shared.close(bookId: id) }
        positions.applySyncItems([ReadingPositionSyncItem(bookId: id, position: .chapterStart(8), txtIndex: "theirs")])
        TXTIndexIdentities.shared.open(bookId: id, stamp: "ours", positionIsApart: true)

        let navigator = ReaderNavigator(
            initialState: ReaderPresentationState(
                location: .chapterStart(0), direction: .ltr, spreadMode: .singlePage,
                viewportSize: CGSize(width: 320, height: 480),
                appearance: ReaderAppearance(theme: .sepia, fontSize: 17, lineHeightMultiple: 1.5,
                    lineSpacing: 0, paragraphSpacing: 8, letterSpacing: 0, marginH: 0, marginV: 0,
                    footerHeight: 0, writingMode: .horizontal),
                pagingStyle: .curl),
            positionStore: positions, bookId: id)
        if turnsPage {
            // A first chapter of one page: the page turned to is the other device's coordinates.
            navigator.settle(at: chosen, pageIndex: 1, totalPages: 9)
        } else {
            navigator.jump(to: chosen)
        }
        await navigator.flush()
        // The first page of a book opened at its start settles like any page: not reading.
        if turnsPage, chosen == .chapterStart(0) {
            #expect(TXTIndexIdentities.shared.positionIsApart(bookId: id))
            #expect(positions.txtIndexStamp(for: id) == "theirs")
            return
        }
        #expect(positions.loadSync(for: id) == chosen)
        #expect(positions.txtIndexStamp(for: id) == "ours")
        #expect(!TXTIndexIdentities.shared.positionIsApart(bookId: id))
    }

    /// A reader resting where the restore put it saves as it closes, and that is not reading:
    /// the place kept apart stays, and so does an unstamped one, unstamped.
    @Test func aRestoredReaderClosingSavesNoReading() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let positions = JSONFileReadingPositionStore(baseURL: directory)
        let id = UUID().uuidString
        defer { TXTIndexIdentities.shared.close(bookId: id) }
        let place = CoreTextReadingPosition(spineIndex: 2, charOffset: 7)
        positions.applySyncItems([ReadingPositionSyncItem(bookId: id, position: place)])
        TXTIndexIdentities.shared.open(bookId: id, stamp: "ours")
        let navigator = ReaderNavigator(
            initialState: ReaderPresentationState(
                location: .chapterStart(0), direction: .ltr, spreadMode: .singlePage,
                viewportSize: CGSize(width: 320, height: 480),
                appearance: ReaderAppearance(theme: .sepia, fontSize: 17, lineHeightMultiple: 1.5,
                    lineSpacing: 0, paragraphSpacing: 8, letterSpacing: 0, marginH: 0, marginV: 0,
                    footerHeight: 0, writingMode: .horizontal),
                pagingStyle: .curl),
            positionStore: positions, bookId: id)
        #expect(navigator.restoreSync().coreTextPosition == place)
        // The page showing it settles, unpersisted, and the restore lands on it.
        navigator.settle(at: .chapterStart(2), pageIndex: 3, totalPages: 9, persist: false)
        navigator.restore(to: place)
        await navigator.flush()
        #expect(positions.txtIndexStamp(for: id) == nil)
        #expect(positions.loadSync(for: id) == place)
    }

    /// A save that fails leaves the record as it was, and with it what reads it: the
    /// conversion a re-split made of it. Removed, the record was read in the old index again.
    @Test func aFailedSaveKeepsTheConversion() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        let positions = JSONFileReadingPositionStore(baseURL: directory)
        let id = UUID().uuidString
        defer { TXTIndexIdentities.shared.close(bookId: id) }
        let old = CoreTextReadingPosition(spineIndex: 2, charOffset: 7)
        let moved = CoreTextReadingPosition(spineIndex: 0, charOffset: 90)
        positions.applySyncItems([ReadingPositionSyncItem(bookId: id, position: old, txtIndex: "old")])
        #expect(try positions.convertSavedPosition(for: id, from: old, txtIndex: "old", to: moved, txtIndex: "new"))
        TXTIndexIdentities.shared.open(bookId: id, stamp: "new")
        // An atomic write needs a new file in the folder.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        await positions.save(CoreTextReadingPosition(spineIndex: 0, charOffset: 400), for: id)
        #expect(positions.loadSync(for: id) == moved)
        #expect(positions.txtIndexStamp(for: id) == "new")
    }

    /// The reader saves as it closes, read or not. An unstamped place it only restored, one
    /// taken from another device because it fits this index among them, keeps its file: no
    /// stamp of this device, no new time for the merge to rank it by. So does one from a
    /// build before pictures were counted, whose record lacks that stamp too.
    @Test(arguments: [true, false])
    func anUnstampedPlaceIsStampedOnlyByReading(countsPictures: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let positions = JSONFileReadingPositionStore(baseURL: directory)
        let id = UUID().uuidString
        defer { TXTIndexIdentities.shared.close(bookId: id) }
        let synced = CoreTextReadingPosition(spineIndex: 2, charOffset: 7)
        positions.applySyncItems([ReadingPositionSyncItem(bookId: id, position: synced, countsPictures: countsPictures ? true : nil)])
        let file = directory.appendingPathComponent("\(id).json")
        let past = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: file.path)
        let bytes = try Data(contentsOf: file)
        TXTIndexIdentities.shared.open(bookId: id, stamp: "ours")

        await positions.save(synced, for: id)
        #expect(try Data(contentsOf: file) == bytes)
        #expect(positions.syncItems().first?.savedAt == past)
        #expect(positions.txtIndexStamp(for: id) == nil)

        let read = CoreTextReadingPosition(spineIndex: 2, charOffset: 300)
        await positions.save(read, for: id)
        #expect(positions.loadSync(for: id) == read)
        #expect(positions.txtIndexStamp(for: id) == "ours")
        // Stamped, a save where it stands is an ordinary save again.
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: file.path)
        await positions.save(read, for: id)
        #expect(positions.syncItems().first?.savedAt != past)
    }

    /// An unstamped record keeps its bytes, and with them its sync hash.
    @Test func unstampedRecordsEncodeAsBefore() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bookmark = Bookmark(chapterIndex: 0, chapterTitle: "A", position: .chapterStart(0))
        #expect(!String(decoding: try encoder.encode(bookmark), as: UTF8.self).contains("txtIndex"))
        let item = ReadingPositionSyncItem(bookId: "b", position: .chapterStart(0))
        #expect(!String(decoding: try encoder.encode(item), as: UTF8.self).contains("txtIndex"))
        var stamped = bookmark
        stamped.txtIndex = "x"
        #expect(try JSONDecoder().decode(Bookmark.self, from: encoder.encode(stamped)).txtIndex == "x")
    }

    /// FB-296: a TXT that reached this device by sync has the other device's reading position
    /// and bookmarks, and no chapter index: the index cache never leaves the device that built it.
    @Test(arguments: [false, true])
    func syncedBookWithoutLocalIndexOpens(hasBookmark: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("book.txt")
        try Data("第1章 起\n內容一。\n第2章 承\n內容二。\n第3章 轉\n內容三。".utf8).write(to: file)
        var book = ReadingBook(title: "Test", author: "Test", contentFilename: "book.txt")
        let settings = EPUBTestFixtures.renderSettings()
        defer {
            TXTIndexIdentities.shared.close(bookId: book.id.uuidString)
            TXTChapterParser.deleteCachedIndexes(bookId: book.id)
        }

        // What the other device saved: a place in 第2章, read through the index the same
        // rules build here.
        let sender = try TXTReaderPreparationService.prepare(url: file, bookId: book.id, bookTitle: book.title)
        let senderIndexes = TXTReaderPreparationService.buildChapterIndexes(for: sender)
        #expect(senderIndexes.map(\.title) == ["第1章 起", "第2章 承", "第3章 轉"])
        let rendered = try await TXTLazyAttributedStringBuilder(
            mappedTextFile: sender.mappedTextFile, chapterIndexes: senderIndexes
        ).buildChapter(at: 1, settings: settings, themeTextColor: .label, themeBackgroundColor: .systemBackground)
            .attributedString.string as NSString
        let selected = rendered.range(of: "內容二")
        #expect(selected.location != NSNotFound)
        let position = CoreTextReadingPosition(spineIndex: 1, charOffset: selected.location)
        if hasBookmark {
            book.bookmarks = [Bookmark(chapterIndex: 1, chapterTitle: "第2章 承", position: position,
                                       length: selected.length, kind: .highlight, excerpt: "內容二")]
        }
        let store = BookStore(metadataFileURL: directory.appendingPathComponent("books.json"))
        store.replaceBooksFromSync([book])
        let positions = Positions(position)
        let journal = StorageLocations.readingPosition.appendingPathComponent("\(book.id.uuidString).txt-reindex.json")
        defer { try? FileManager.default.removeItem(at: journal) }

        let preparation = try TXTReaderPreparationService.prepare(url: file, bookId: book.id, bookTitle: book.title)
        #expect(preparation.cachedChapterIndexes == nil)
        #expect(preparation.previousChapterIndexes == nil)
        // 作品詳情's 目錄 lists the same book without waiting on its reader.
        let listed = try await TXTReaderIndexMigrationService.indexForListing(preparation, store: store, positions: positions)
        #expect(listed == senderIndexes)

        let result = try await TXTReaderIndexMigrationService.complete(preparation, store: store, positions: positions, settings: settings)
        #expect(result.indexes == senderIndexes)
        #expect(result.restoredPosition == position)
        #expect(!result.positionIsApart)
        // Nothing moved, so nothing was saved again as this device's reading.
        #expect(positions.stamp == nil)
        #expect(store.books.first?.bookmarks.indexingReadText(of: book.id) == book.bookmarks)
        #expect(positions.loadSync(for: book.id.uuidString) == position)
        #expect(store.books.first?.bookmarks == book.bookmarks)
        #expect(!FileManager.default.fileExists(atPath: journal.path))
        let reopened = try TXTReaderPreparationService.prepare(url: file, bookId: book.id, bookTitle: book.title)
        #expect(reopened.cachedChapterIndexes == senderIndexes)
    }

    @Test func fileMismatchDoesNotOverwriteTheOldIndex() throws {
        let id = UUID()
        let indexes = [TXTMappedChapterIndex(index: 0, title: "Old", byteRange: 0..<10)]
        defer { TXTChapterParser.deleteCachedIndexes(bookId: id) }
        try TXTChapterParser.writeCachedIndexes(indexes, bookId: id, fileSize: 10, fingerprint: "old", encoding: .utf8)
        let url = StorageLocations.txtChapterCache.appendingPathComponent("\(id.uuidString).json")
        let original = try Data(contentsOf: url)
        #expect(throws: TXTLocationMigration.Failure.self) {
            try TXTChapterParser.cachedIndexesForMigration(bookId: id, fileSize: 10, fingerprint: "new", encoding: .utf8)
        }
        #expect(try Data(contentsOf: url) == original)
    }
}
