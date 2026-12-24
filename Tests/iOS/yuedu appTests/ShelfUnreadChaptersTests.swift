import Foundation
import Testing
@testable import yuedu_app

/// 未讀章數 (feedback #346).
@Suite("Shelf unread chapters")
struct ShelfUnreadChaptersTests {
    private func book(total: Int?, progress: Double = 0.5, kind: BookPipelineKind = .html) -> ReadingBook {
        var book = ReadingBook(title: "連載", source: "https://example.com/book", contentFilename: "")
        book.isOnline = true
        book.contentPipelineKind = kind
        book.totalChapterNum = total
        book.currentPosition = progress
        book.lastOpenedDate = Date(timeIntervalSince1970: 1_700_000_000)
        return book
    }

    private func count(_ book: ReadingBook, chapter: Int?) async throws -> Int? {
        try #require(await ShelfUnreadChapters.lookUp([book], previous: .init(), savedChapter: { _ in chapter }))
            .count(of: book.id)
    }

    @Test("a book read to its end shows the chapters added since")
    func chaptersAddedAfterTheEnd() async throws {
        // Read to the end of chapter 100 of 100, then ten more came: the share alone says none.
        #expect(try await count(book(total: 110, progress: 1), chapter: 99) == 10)
    }

    @Test func countsTheChaptersAfterTheOneBeingRead() async throws {
        #expect(try await count(book(total: 100), chapter: 41) == 58)
        #expect(try await count(book(total: 100), chapter: 99) == nil)
        // The list got shorter than the place: nothing left, never a negative count.
        #expect(try await count(book(total: 10), chapter: 40) == nil)
        #expect(try await count(book(total: nil), chapter: 3) == nil)
    }

    @Test func aBookNeverOpenedIsAllUnread() async throws {
        var fresh = book(total: 30, progress: 0)
        fresh.lastOpenedDate = nil
        #expect(try await count(fresh, chapter: nil) == 30)
    }

    @Test func progressStandsInForAPlaceNotSyncedYet() async throws {
        #expect(try await count(book(total: 100, progress: 0.42), chapter: nil) == 57)
    }

    @Test func markedFinishedHasNoneLeft() async throws {
        var finished = book(total: 100, progress: 1)
        finished.continueReadingHiddenAt = finished.lastOpenedDate?.addingTimeInterval(60)
        #expect(try await count(finished, chapter: 5) == nil)
    }

    @Test func comicsAndAudiobooksCountFromTheirOwnPlace() async throws {
        var comic = book(total: 20, kind: .manga)
        comic.mangaChapterIndex = 4
        var audio = book(total: 20, kind: .audio)
        audio.audioChapterIndex = 9
        #expect(try await count(comic, chapter: nil) == 15)
        #expect(try await count(audio, chapter: nil) == 10)
    }

    @Test("a place is read once, until it moves or its reader writes it again")
    func readsOnlyPlacesThatMoved() async throws {
        let reads = Reads()
        var one = book(total: 100)
        let look: (ReadingBook, ShelfUnreadChapters) async throws -> ShelfUnreadChapters = { book, previous in
            try #require(await ShelfUnreadChapters.lookUp([book], previous: previous, savedChapter: { _ in reads.next() }))
        }
        var found = try await look(one, .init())
        found = try await look(one, found)
        #expect(reads.count == 1)
        one.currentPosition = 0.6
        found = try await look(one, found)
        #expect(reads.count == 2)
        found.forgetPlace(of: one.id)
        _ = try await look(one, found)
        #expect(reads.count == 3)
    }

    @Test func theSavedChapterComesFromThePlaceFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("unread-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = JSONFileReadingPositionStore(baseURL: folder)
        let id = UUID().uuidString
        #expect(store.savedChapter(for: id) == nil)
        await store.save(CoreTextReadingPosition(spineIndex: 12, charOffset: 30), for: id)
        #expect(store.savedChapter(for: id) == 12)
    }

    private final class Reads: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func next() -> Int { lock.withLock { value += 1; return 10 } }
    }
}
