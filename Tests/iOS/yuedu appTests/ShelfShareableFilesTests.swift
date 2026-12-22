import Combine
import Foundation
import os
import Testing
@testable import yuedu_app

/// 分享 in the shelf's 選取. The bar used to ask the disk for every selected book each time it
/// was built, twice; with 1 568 books the main thread stopped and the system killed the app
/// (Crashlytics d4b5fb94).
@Suite("Shelf shareable files")
struct ShelfShareableFilesTests {
    private static func shelf(_ count: Int) -> [ReadingBook] {
        (0..<count).map { ReadingBook(title: "Book \($0)", contentFilename: "\($0).epub") }
    }

    private static func url(_ book: ReadingBook) -> URL {
        URL(fileURLWithPath: "/books/\(book.contentFilename)")
    }

    @Test("the disk is asked once per book, however often the bar is built")
    func barAsksTheDiskNothing() async throws {
        let books = Self.shelf(1_500)
        let asked = OSAllocatedUnfairLock(initialState: 0)
        let files = try #require(await ShelfShareableFiles.lookUp(books) { book in
            asked.withLock { $0 += 1 }
            return Self.url(book)
        })
        #expect(asked.withLock { $0 } == 1_500)

        let selected = Set(books.map(\.id))
        for _ in 0..<10 {
            #expect(files.urls(for: selected).count == 1_500)
        }
        #expect(asked.withLock { $0 } == 1_500)
    }

    /// `HomeView`'s body cannot be run on its own, so its source is held to it: the only way to
    /// a book's file there is the lookup's.
    @Test("the shelf's body has no other way to a book's file")
    func homeViewLooksFilesUpInOnePlace() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(
            contentsOf: root.appendingPathComponent("Modules/Features/Bookshelf/HomeView.swift"), encoding: .utf8
        )
        let uses = source.components(separatedBy: .newlines).filter { $0.contains("shareableFileURL(") }
        #expect(uses.count == 1)
        #expect(uses.allSatisfy { $0.contains("ShelfShareableFiles.lookUp(") })
    }

    @Test("a selected book whose file is missing is left out, the rest stay in shelf order")
    func missingFileIsLeftOut() async throws {
        let books = Self.shelf(4)
        let missing = books[1].id
        let files = try #require(await ShelfShareableFiles.lookUp(books) { $0.id == missing ? nil : Self.url($0) })
        #expect(files.urls(for: [books[3].id, books[1].id, books[0].id]) == [Self.url(books[0]), Self.url(books[3])])
    }

    @Test("nothing to share is empty: nothing selected, or only books without a file")
    func nothingShareableIsEmpty() async throws {
        let books = Self.shelf(3)
        let files = try #require(await ShelfShareableFiles.lookUp(books) { $0.id == books[0].id ? Self.url($0) : nil })
        #expect(files.urls(for: []).isEmpty)
        #expect(files.urls(for: [books[1].id, books[2].id]).isEmpty)
        #expect(ShelfShareableFiles().urls(for: Set(books.map(\.id))).isEmpty)
    }

    @Test("the store finds a local book's file, not an online book's or a missing one")
    @MainActor
    func storeLocatesFiles() async throws {
        let folder = "ShelfShareableFilesTests-\(UUID().uuidString)"
        let directory = StorageLocations.documents.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BookStore(metadataFileURL: directory.appendingPathComponent("books_meta.json"))
        let local = ReadingBook(title: "Local", contentFilename: "\(folder)/local.epub")
        try Data("x".utf8).write(to: StorageLocations.bookFile(local.contentFilename))
        let missing = ReadingBook(title: "Missing", contentFilename: "\(folder)/missing.epub")
        var online = ReadingBook(title: "Online", contentFilename: "")
        online.isOnline = true

        let files = try #require(await ShelfShareableFiles.lookUp([online, missing, local]) { store.shareableFileURL(for: $0) })
        #expect(files.urls(for: [online.id, missing.id, local.id]).map(\.lastPathComponent) == ["local.epub"])
    }
}

/// Deleting and pinning a selection work on the whole of it at once.
@Suite("Shelf bulk actions", .serialized)
@MainActor
struct ShelfBulkActionTests {
    private func withStore(_ body: (BookStore) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShelfBulkActionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BookStore(metadataFileURL: directory.appendingPathComponent("books_meta.json"))
        try body(store)
        store.waitForQueuedWrites()
    }

    private func onlineBook(_ title: String) -> ReadingBook {
        var book = ReadingBook(title: title, contentFilename: "")
        book.isOnline = true
        return book
    }

    @Test("deleting a selection publishes the shelf once and takes each book's versions along")
    func deletesInOnePublish() throws {
        try withStore { store in
            let books = (0..<20).map { onlineBook("Book \($0)") }
            var version = onlineBook("Version")
            version.isInBookshelf = false
            version.versionOf = books[2].id
            store.records = books + [version]

            var publishes = 0
            let subscription = store.objectWillChange.sink { publishes += 1 }
            store.delete(bookIds: books.prefix(15).map(\.id))
            subscription.cancel()

            #expect(publishes == 1)
            #expect(store.records.map(\.id) == books.suffix(5).map(\.id))
        }
    }

    @Test("pinning a selection publishes once and leaves the last of it on top")
    func pinsInOnePublish() throws {
        try withStore { store in
            let books = (0..<5).map { onlineBook("Book \($0)") }
            store.records = books

            var publishes = 0
            let subscription = store.objectWillChange.sink { publishes += 1 }
            store.setPinned(true, bookIds: [books[1].id, books[3].id])
            #expect(publishes == 1)
            #expect(BookSortOrder.pinnedFirst(store.books).prefix(2).map(\.id) == [books[3].id, books[1].id])

            store.setPinned(false, bookIds: books.map(\.id))
            #expect(publishes == 2)
            #expect(store.books.allSatisfy { !$0.isPinned })
            subscription.cancel()
        }
    }
}
