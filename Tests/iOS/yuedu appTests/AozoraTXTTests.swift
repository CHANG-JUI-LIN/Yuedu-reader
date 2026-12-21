import CoreText
import Foundation
import Testing
import UIKit
import YueduCoreText
@testable import yuedu_app

@MainActor
@Suite(.serialized)
struct AozoraTXTTests {
    @Test("explicit and implicit ruby read the same from the whole text and the mapped file", arguments: [false, true])
    func rubyInBothTXTChapterSources(mapped: Bool) async throws {
        let source = "前。｜漢字《かんじ》、東京《とうきょう》を読む。"
        let read = try readText(source, mapped: mapped)
        #expect(read.text.hasSuffix("前。漢字、東京を読む。\n"))
        expectRuby("かんじ", base: "漢字", in: read)
        expectRuby("とうきょう", base: "東京", in: read)
        #expect(!read.rubies.contains { $0.base.contains("前") }, "\(read.rubies)")
    }

    @Test("the explicit marker permits kana and Latin base text")
    func explicitNonKanjiBase() async throws {
        let read = try readText("｜Alice《アリス》と｜ひと《人》。")
        #expect(read.text.hasSuffix("Aliceとひと。\n"))
        expectRuby("アリス", base: "Alice", in: read)
        expectRuby("人", base: "ひと", in: read)
    }

    @Test("implicit ruby stops at kana and includes supplementary Han and iteration marks")
    func implicitRangeAndUTF16() async throws {
        let read = try readText("の𠮷野《よしの》、日々《ひび》。")
        expectRuby("よしの", base: "𠮷野", in: read)
        expectRuby("ひび", base: "日々", in: read)
        let range = (read.text as NSString).range(of: "𠮷野")
        #expect(range.length == 3)
    }

    @Test("all Aozora editorial notes disappear, including multiline notes")
    func stripsAllEditorialNotes() async throws {
        let read = try readText("前。［＃大きな文字］中。［＃傍点\n続き］後。［＃改ページ］")
        #expect(read.text.hasSuffix("前。中。後。\n"))
        #expect(!read.text.contains("［＃"))
        #expect(!read.text.contains("傍点"))
    }

    @Test("ordinary brackets and incomplete ruby remain literal")
    func literalBracketsRemain() async throws {
        let source = "かな《かな》、漢字《途中、｜未完成、［普通の括弧］。"
        #expect(try readText(source).text.hasSuffix(source + "\n"))
    }

    @Test("ruby is preserved across the fixed encoding sample boundary")
    func rubyAcrossSampleBoundary() async throws {
        let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)))
        let line = try #require("私は本を読みます。\n".data(using: encoding))
        var data = Data()
        while data.count + line.count < 512 * 1024 - 3 { data.append(line) }
        data.append(Data(repeating: 0x61, count: 512 * 1024 - 3 - data.count))
        data.append(try #require("｜漢字《かんじ》を読む。\n".data(using: encoding)))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try TXTFileReader.readMappedTextFile(url: url)
        #expect(file.encoding == encoding)
        let indexes = TXTChapterParser.parseMappedChapterIndexes(file, bookTitle: "Boundary")
        let index = try #require(indexes.firstIndex { $0.byteRange.contains(512 * 1024) })
        let read = try readText(TXTBookChapters(mappedTextFile: file, chapterIndexes: indexes), at: index)
        expectRuby("かんじ", base: "漢字", in: read)
        #expect(!read.text.contains("《かんじ》"))
    }

    @Test("removed markup remaps UTF-16 reading offsets within the same chapter")
    func markupLocationMigration() throws {
        let raw = "前。｜漢字《かんじ》、［＃改ページ］後文𠮷。\n"
        let displayed = "前。漢字、後文𠮷。\n"
        let file = TXTMappedTextFile(data: Data(raw.utf8), encoding: .utf8)
        let indexes = [TXTMappedChapterIndex(index: 0, title: "Title", byteRange: 0..<file.byteCount)]
        let mapping = try TXTLocationMigration(file: file, oldIndexes: indexes, newIndexes: indexes)
        let oldRendered = "Title\n" + raw
        let newRendered = "Title\n" + displayed
        let oldRange = (oldRendered as NSString).range(of: "後文𠮷")
        let newRange = (newRendered as NSString).range(of: "後文𠮷")
        for delta in [0, oldRange.length] {
            let result = try mapping.map(.init(spineIndex: 0, charOffset: oldRange.location + delta),
                                         oldRendered: oldRendered, newRendered: newRendered)
            #expect(result == .init(spineIndex: 0, charOffset: newRange.location + delta))
        }
    }

    @Test("Chinese book-title brackets are preserved", arguments: [
        "功法《九陽神功》", "功法《九陽・神功》",
    ])
    func chineseBookTitlesRemain(source: String) async throws {
        let read = try readText(source)
        #expect(read.text.hasSuffix(source + "\n"))
    }

    @Test("halfwidth Japanese kana also identifies implicit ruby")
    func halfwidthKanaReading() async throws {
        let read = try readText("漢字《ｶﾝｼﾞ》。")
        #expect(read.text.hasSuffix("漢字。\n"))
        expectRuby("ｶﾝｼﾞ", base: "漢字", in: read)
    }

    @Test("v6 stored reading position and highlight migrate exactly once", arguments: [false, true])
    func storedV6LocationsMigrateOnce(interrupt: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let text = "第1章 初め\n前。｜漢字《かんじ》、［＃大きな文字］後文𠮷。\n"
        let data = Data(text.utf8)
        let url = directory.appendingPathComponent("book.txt")
        try data.write(to: url)
        var book = ReadingBook(title: "Test", author: "Test", contentFilename: "book.txt")
        let file = TXTMappedTextFile(data: data, encoding: .utf8)
        let indexes = TXTChapterParser.parseMappedChapterIndexes(file, bookTitle: book.title)
        let settings = EPUBTestFixtures.renderSettings()
        let rules = ReplaceRuleStore.rules(for: "")
        // The string a v6 index read places in: the legacy builder's, with 青空文庫 markup as text.
        let oldString = try await LegacyTXTText.unsizedString(
            0, of: TXTBookChapters(mappedTextFile: file, chapterIndexes: indexes), parsesAozoraMarkup: false,
            settings: settings, rules: rules)
        let old = try #require(oldString) as NSString
        let oldRange = old.range(of: "後文𠮷")
        let position = CoreTextReadingPosition(spineIndex: 0, charOffset: oldRange.location)
        let bookmark = Bookmark(chapterIndex: 0, chapterTitle: indexes[0].title, position: position,
                                length: oldRange.length, kind: .highlight, note: "Keep note", excerpt: "後文𠮷")
        book.bookmarks = [bookmark]
        let store = BookStore(metadataFileURL: directory.appendingPathComponent("books.json"))
        store.replaceBooksFromSync([book])
        let positions = Positions(position)
        let cache = StorageLocations.txtChapterCache.appendingPathComponent("\(book.id.uuidString).json")
        let journal = StorageLocations.readingPosition.appendingPathComponent("\(book.id.uuidString).txt-reindex.json")
        defer {
            TXTChapterParser.deleteCachedIndexes(bookId: book.id)
            try? FileManager.default.removeItem(at: journal)
        }
        try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        let entries = indexes.map { ["index": $0.index, "title": $0.title,
                                     "lower": $0.byteRange.lowerBound, "upper": $0.byteRange.upperBound] as [String: Any] }
        try JSONSerialization.data(withJSONObject: [
            "version": 6, "fileSize": data.count, "fingerprint": TXTFileReader.fileFingerprint(data: data),
            "encodingRawValue": String.Encoding.utf8.rawValue, "indexes": entries,
        ]).write(to: cache)
        let prepared = try TXTReaderPreparationService.prepare(url: url, bookId: book.id, bookTitle: book.title)
        #expect(prepared.previousChapterIndexes == indexes)
        if interrupt {
            let originalCache = try Data(contentsOf: cache)
            positions.failWrites = true
            do {
                _ = try await TXTReaderIndexMigrationService.complete(prepared, store: store,
                                                                      positions: positions, settings: settings)
                Issue.record("Expected failed position persistence")
            } catch TXTLocationMigration.Failure.invalidPosition {}
            let currentJournal = try Data(contentsOf: journal)
            var legacyJournal = try #require(JSONSerialization.jsonObject(with: currentJournal) as? [String: Any])
            legacyJournal["version"] = 1
            let ambiguousJournal = try JSONSerialization.data(withJSONObject: legacyJournal)
            try ambiguousJournal.write(to: journal)
            let beforeReplay = store.readingBook(id: book.id)?.bookmarks
            do {
                _ = try await TXTReaderIndexMigrationService.complete(prepared, store: store,
                                                                      positions: positions, settings: settings)
                Issue.record("Pre-ruby journal must not publish ambiguous markup offsets")
            } catch TXTLocationMigration.Failure.missingSourceIdentity {}
            #expect(positions.value == position)
            #expect(store.readingBook(id: book.id)?.bookmarks == beforeReplay)
            #expect(try Data(contentsOf: cache) == originalCache)
            #expect(try Data(contentsOf: journal) == ambiguousJournal)
            try currentJournal.write(to: journal)
            positions.failWrites = false
        }
        let migrated = try await TXTReaderIndexMigrationService.complete(prepared, store: store,
                                                                          positions: positions, settings: settings)
        let renderedString = try await LegacyTXTText.unsizedString(
            0, of: TXTBookChapters(mappedTextFile: file, chapterIndexes: migrated.indexes), parsesAozoraMarkup: true,
            settings: settings, rules: rules)
        let rendered = try #require(renderedString) as NSString
        let expectedRange = rendered.range(of: "後文𠮷")
        let expected = CoreTextReadingPosition(spineIndex: 0, charOffset: expectedRange.location)
        #expect(positions.value == expected)
        #expect(migrated.restoredPosition == expected)
        let migratedBookmark = try #require(store.readingBook(id: book.id)?.bookmarks.first)
        #expect(migratedBookmark.position == expected)
        #expect(migratedBookmark.length == expectedRange.length)
        #expect(migratedBookmark.id == bookmark.id)
        #expect(migratedBookmark.note == bookmark.note)
        let reopened = try TXTReaderPreparationService.prepare(url: url, bookId: book.id, bookTitle: book.title)
        #expect(reopened.cachedChapterIndexes == migrated.indexes)
        let again = try await TXTReaderIndexMigrationService.complete(reopened, store: store,
                                                                      positions: positions, settings: settings)
        #expect(again.restoredPosition == expected)
        #expect(try Data(contentsOf: url) == data)
    }

    private final class Positions: ReadingPositionStore, @unchecked Sendable {
        private let lock = NSLock()
        var value: CoreTextReadingPosition?
        var failWrites = false
        /// The index the saved position counts in, as the file store keeps it (FB-296).
        var stamp: String?
        init(_ position: CoreTextReadingPosition) { value = position }
        func save(_ position: CoreTextReadingPosition, for bookId: String) async {
            lock.withLock {
                guard !failWrites else { return }
                value = position
                stamp = TXTIndexIdentities.shared.stamp(for: bookId)
            }
        }
        func txtIndexStamp(for bookId: String) -> String? { lock.withLock { stamp } }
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

    /// A TXT chapter as the reader reads it (`TXTChapterHTML.paragraphs`): each paragraph's text
    /// and a line break, and each ruby's base and reading.
    private struct ReadText {
        var text: String
        var rubies: [(base: String, reading: String)]
    }

    /// `source` as a book's only chapter: from the whole text (a first open's preview) or from
    /// the file mapped in memory.
    private func readText(_ source: String, mapped: Bool = true) throws -> ReadText {
        let chapters: TXTBookChapters
        if mapped {
            let file = TXTMappedTextFile(data: Data(source.utf8), encoding: .utf8)
            chapters = TXTBookChapters(mappedTextFile: file, chapterIndexes: [
                TXTMappedChapterIndex(index: 0, title: "Title", byteRange: 0..<file.byteCount),
            ])
        } else {
            chapters = TXTBookChapters(text: source, chapterIndexes: [
                TXTChapterIndex(index: 0, title: "Title", contentRange: NSRange(location: 0, length: (source as NSString).length)),
            ])
        }
        return try readText(chapters, at: 0)
    }

    private func readText(_ chapters: TXTBookChapters, at index: Int) throws -> ReadText {
        let text = try #require(chapters.text(at: index, conversion: .original, rules: []))
        let paragraphs = TXTChapterHTML.paragraphs(of: text)
        var rubies: [(base: String, reading: String)] = []
        for case .ruby(let base, let reading, _) in paragraphs.joined() {
            rubies.append((TXTChapterHTML.bodyText([base]), reading))
        }
        return ReadText(text: paragraphs.map { TXTChapterHTML.bodyText([$0]) + "\n" }.joined(), rubies: rubies)
    }

    private func expectRuby(_ reading: String, base: String, in read: ReadText) {
        #expect(read.rubies.contains { $0.base == base && $0.reading == reading }, "\(base)《\(reading)》 in \(read.rubies)")
    }
}
