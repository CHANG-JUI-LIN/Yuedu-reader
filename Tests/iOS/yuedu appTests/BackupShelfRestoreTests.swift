import Foundation
import Testing
@testable import yuedu_app

/// A restored backup that holds no versions, and the other versions of its books held on this
/// device (`ReadingBook.versionOf`): `BackupPayload.keepingVersions`, through the whole restore.
@MainActor
@Suite("Restoring a backup that holds no versions", .serialized)
struct BackupShelfRestoreTests {
    private let chapters = [
        OnlineChapterRef(index: 0, title: "第一章 開始", url: "https://backup-restore.test/1"),
        OnlineChapterRef(index: 1, title: "第二章 相遇", url: "https://backup-restore.test/2"),
    ]

    @Test("a version of a book in the backup stays, with its chapters, bookmarks and settings")
    func versionOfBackedUpBookStays() async throws {
        try await withStore { store, url in
            let imported = importedBook()
            store.saveReadingBook(imported)
            var version = sourceCopy()
            version.isInBookshelf = false
            version.versionOf = imported.id
            store.saveReadingBook(version)
            let settings = FixedPageReadingMode.webtoon.recommendedConfiguration
            store.readerSettings.setFixedPageConfiguration(settings, for: version.id)

            try await BackupPayload.apply(try backup(of: [imported]), bookStore: store)

            store.waitForQueuedWrites()
            for library in [store, BookStore(metadataFileURL: url)] {
                #expect(library.books.map(\.id) == [imported.id])
                try expectKept(version, beside: imported, in: library)
                #expect(library.readerSettings.fixedPageConfiguration(for: version.id) == settings)
            }
        }
    }

    @Test("a backup from before a 換源 puts its copy back on the shelf, and the one read since stays beside it")
    func backupFromBeforeSwitch() async throws {
        try await withStore { store, url in
            var imported = importedBook()
            store.saveReadingBook(imported)
            let backup = try backup(of: [imported])
            // As `ShelfVersionSwitch.commit` leaves them.
            let source = sourceCopy()
            store.saveReadingBook(source)
            imported.isInBookshelf = false
            imported.versionOf = source.id
            store.saveReadingBook(imported)
            var secondFile = importedBook()
            secondFile.isInBookshelf = false
            secondFile.versionOf = source.id
            store.saveReadingBook(secondFile)

            try await BackupPayload.apply(backup, bookStore: store)

            store.waitForQueuedWrites()
            for library in [store, BookStore(metadataFileURL: url)] {
                #expect(library.books.map(\.id) == [imported.id])
                #expect(library.readingBook(id: imported.id)?.versionOf == nil)
                #expect(Set(library.keptVersions(of: imported.id).map(\.id)) == [source.id, secondFile.id])
                try expectKept(source, beside: imported, in: library)
            }
        }
    }

    // MARK: - Fixture

    private func expectKept(_ version: ReadingBook, beside book: ReadingBook, in library: BookStore) throws {
        let kept = try #require(library.readingBook(id: version.id))
        #expect(kept.versionOf == book.id)
        #expect(!kept.isInBookshelf)
        #expect(kept.onlineChapters?.map(\.url) == chapters.map(\.url))
        #expect(kept.bookmarks.map(\.chapterTitle) == ["第二章 相遇"])
        // Still what iCloud sends: gone from here, the merge would delete it everywhere.
        #expect(library.syncedBooks.contains { $0.id == version.id })
    }

    private func importedBook() -> ReadingBook {
        ReadingBook(title: "三體", author: "劉慈欣", source: "local_epub", contentFilename: "\(UUID()).epub")
    }

    private func sourceCopy() -> ReadingBook {
        var book = ReadingBook(title: "三體", author: "劉慈欣", source: "https://backup-restore.test/book", contentFilename: "")
        book.isOnline = true
        book.contentPipelineKind = .html
        book.bookSourceId = UUID()
        book.bookInfoURL = "https://backup-restore.test/book"
        book.onlineChapters = chapters
        book.bookmarks = [Bookmark(
            chapterIndex: 1, chapterTitle: "第二章 相遇", position: CoreTextReadingPosition(spineIndex: 1, charOffset: 0)
        )]
        return book
    }

    private func backup(of shelf: [ReadingBook]) throws -> [String: Data] {
        [BackupPayload.FileName.books: try WebDAVManager.bookshelfBackupData(from: JSONEncoder().encode(shelf))]
    }

    private func withStore(_ body: (BookStore, URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupShelfRestoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("books_meta.json")
        let store = BookStore(metadataFileURL: url)
        try await body(store, url)
        store.flushPendingMetadataSave()
        store.waitForQueuedWrites()
    }
}
