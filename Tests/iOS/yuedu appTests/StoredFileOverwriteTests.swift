import Foundation
import Testing
@testable import yuedu_app

/// A store whose file is there but does not read or decode must not replace it with its next
/// save (`StoredFile`). Each test leaves the user's bytes in a file the store could not read,
/// makes the edit that used to write over them, and looks for those bytes afterwards.
@Suite("Stores keep a file they could not read", .serialized)
@MainActor
struct StoredFileOverwriteTests {
    private let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("StoredFileOverwriteTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // MARK: 來源配置

    @Test("a source library that cannot be read is not written over by the next edit")
    func unreadableSourceLibraryIsNotWrittenOver() async throws {
        let file = directory.appendingPathComponent("book_sources.json")
        let original = try JSONEncoder().encode([Self.source(1), Self.source(2)])
        try original.write(to: file)
        try Self.makeUnreadable(file)
        defer { Self.makeReadable(file) }

        let store = BookSourceStore(directory: directory)
        await store.waitUntilLoaded()
        store.add(Self.source(3))
        store.waitForQueuedWrites()

        Self.makeReadable(file)
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("a source library that does not decode is kept aside before the next edit writes")
    func undecodableSourceLibraryIsKeptAside() async throws {
        let file = directory.appendingPathComponent("book_sources.json")
        let original = Data(#"[{"bookSourceUrl": 42}"#.utf8)
        try original.write(to: file)

        let store = BookSourceStore(directory: directory)
        await store.waitUntilLoaded()
        store.add(Self.source(3))
        store.waitForQueuedWrites()

        #expect(try keptCopies(of: "book_sources") == [original])
    }

    @Test("source pins that cannot be read are not pruned or written over")
    func unreadablePinsAreNotWrittenOver() async throws {
        let library = directory.appendingPathComponent("book_sources.json")
        let pinned = Self.source(1)
        try JSONEncoder().encode([pinned]).write(to: library)
        let pins = directory.appendingPathComponent("book_source_pins.json")
        let original = Data(#"{"not": "pins"#.utf8)
        try original.write(to: pins)
        try Self.makeUnreadable(pins)
        defer { Self.makeReadable(pins) }

        let store = BookSourceStore(directory: directory)
        await store.waitUntilLoaded()
        store.pinToTop(id: pinned.id)

        Self.makeReadable(pins)
        #expect(try Data(contentsOf: pins) == original)
    }

    // MARK: RSS

    @Test("RSS subscriptions that cannot be read are not written over by the next edit")
    func unreadableRSSSubscriptionsAreNotWrittenOver() throws {
        let file = directory.appendingPathComponent("rss_sources.json")
        let original = try JSONEncoder().encode([
            RSSSource(id: "kept", name: "Kept", url: "https://kept.example/rss"),
        ])
        try original.write(to: file)
        try Self.makeUnreadable(file)
        defer { Self.makeReadable(file) }

        let store = RSSStore(storageDirectory: directory)
        store.addSource(RSSSource(id: "new", name: "New", url: "https://new.example/rss"))

        Self.makeReadable(file)
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("RSS read states that do not decode are kept aside before the next edit writes")
    func undecodableRSSStatusesAreKeptAside() throws {
        let file = directory.appendingPathComponent("rss_article_status.json")
        let original = Data(#"{"article": "not a status"}"#.utf8)
        try original.write(to: file)

        let store = RSSStore(storageDirectory: directory)
        store.markAllRead(articleIDs: ["article"])

        #expect(try keptCopies(of: "rss_article_status") == [original])
    }

    // MARK: 書籤劃線

    @Test("one bookmark that does not decode leaves out only itself, and the shelf is kept aside")
    func oneBadBookmarkKeepsTheOthers() throws {
        var book = ReadingBook(title: "書", author: "作者", contentFilename: "")
        book.bookmarks = [
            Bookmark(chapterIndex: 0, chapterTitle: "一", position: CoreTextReadingPosition(spineIndex: 0, charOffset: 5)),
            Bookmark(chapterIndex: 1, chapterTitle: "二", position: CoreTextReadingPosition(spineIndex: 1, charOffset: 9)),
        ]
        let file = directory.appendingPathComponent("books_meta.json")
        // The second bookmark lost its chapter title, as a newer or broken build may write it.
        var shelf = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode([book])) as? [[String: Any]])
        var bookmarks = try #require(shelf[0]["bookmarks"] as? [[String: Any]])
        bookmarks[1]["chapterTitle"] = nil
        shelf[0]["bookmarks"] = bookmarks
        let original = try JSONSerialization.data(withJSONObject: shelf)
        try original.write(to: file)

        let store = BookStore(metadataFileURL: file)
        #expect(store.books.first?.bookmarks.map(\.chapterTitle) == ["一"])
        store.addBookmark(bookId: book.id, bookmark: Bookmark(
            chapterIndex: 2, chapterTitle: "三", position: CoreTextReadingPosition(spineIndex: 2, charOffset: 0)))

        #expect(try keptCopies(of: "books_meta") == [original])
    }

    @Test("a healthy book decodes with nothing left out and encodes to the same bytes")
    func healthyBookRoundTripsByteIdentical() throws {
        var book = ReadingBook(title: "書", author: "作者", contentFilename: "book.epub")
        book.isOnline = true
        book.bookSourceId = UUID()
        book.bookInfoURL = "https://example.com/book"
        book.tocURL = "https://example.com/toc"
        book.runtimeVariables = ["k": "v"]
        book.totalChapterNum = 12
        book.latestChapterTitle = "第十二章"
        book.coverUrl = "https://example.com/cover.jpg"
        book.hasNewChapterUpdate = true
        book.group = "分組"
        book.lastOpenedDate = Date(timeIntervalSince1970: 1_000)
        book.mangaChapterIndex = 3
        book.audioTimeSeconds = 12.5
        book.bookmarks = [Bookmark(chapterIndex: 1, chapterTitle: "一", position: CoreTextReadingPosition(spineIndex: 1, charOffset: 2),
                                   length: 4, kind: .highlight, note: "註", excerpt: "摘錄",
                                   date: Date(timeIntervalSince1970: 2_000), textVersion: 2, txtIndex: "idx")]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode([book])

        let losses = DecodeLosses()
        let decoded = try JSONDecoder().recordingLosses(into: losses).decode([ReadingBook].self, from: bytes)

        #expect(losses.isEmpty)
        #expect(try encoder.encode(decoded) == bytes)
    }

    // MARK: 閱讀位置

    @Test("a position file that does not decode is kept aside before the reader saves over it")
    func undecodablePositionIsKeptAside() async throws {
        let bookId = UUID().uuidString
        let file = directory.appendingPathComponent("\(bookId).json")
        let original = Data(#"{"spineIndex": "seven"}"#.utf8)
        try original.write(to: file)

        let store = JSONFileReadingPositionStore(baseURL: directory)
        #expect(store.loadSync(for: bookId) == nil)
        await store.save(CoreTextReadingPosition(spineIndex: 0, charOffset: 0), for: bookId, arrival: .chosen)

        #expect(try keptCopies(of: bookId) == [original])
    }

    @Test("a position file that cannot be read is not replaced by the page the book opened at")
    func unreadablePositionIsNotWrittenOver() async throws {
        let bookId = UUID().uuidString
        let file = directory.appendingPathComponent("\(bookId).json")
        let original = try JSONEncoder().encode(CoreTextReadingPosition(spineIndex: 7, charOffset: 300))
        try original.write(to: file)
        try Self.makeUnreadable(file)
        defer { Self.makeReadable(file) }

        let store = JSONFileReadingPositionStore(baseURL: directory)
        #expect(store.loadSync(for: bookId) == nil)
        await store.save(CoreTextReadingPosition(spineIndex: 0, charOffset: 0), for: bookId, arrival: .chosen)

        Self.makeReadable(file)
        #expect(try Data(contentsOf: file) == original)
    }

    // MARK: 閱讀統計

    @Test("reading stats that cannot be read are not replaced by the next session")
    func unreadableStatsAreNotWrittenOver() throws {
        let file = directory.appendingPathComponent("reading_stats.json")
        let original = try JSONEncoder().encode([
            ReadingSession(id: UUID(), bookId: "kept", bookTitle: "Kept", startDate: Date(timeIntervalSince1970: 100),
                           duration: 60, charactersRead: 75),
        ])
        try original.write(to: file)
        try Self.makeUnreadable(file)
        defer { Self.makeReadable(file) }

        let store = ReadingStatsStore(fileURL: file)
        store.recordSession(ReadingSession(id: UUID(), bookId: "new", bookTitle: "New",
                                           startDate: Date(timeIntervalSince1970: 200), duration: 30, charactersRead: 10))

        Self.makeReadable(file)
        #expect(try Data(contentsOf: file) == original)
    }

    // MARK: StoredFile

    @Test("a second read of the same undecodable bytes reuses the copy it made")
    func secondReadReusesTheKeptCopy() throws {
        let file = directory.appendingPathComponent("store.json")
        let original = Data("not json".utf8)
        try original.write(to: file)

        let first = StoredFile.load([String].self, from: file, named: "Test store")
        let second = StoredFile.load([String].self, from: file, named: "Test store")

        #expect(first.writesAllowed && second.writesAllowed)
        #expect(first.lostContents && second.lostContents)
        #expect(try keptCopies(of: "store") == [original])
    }

    @Test("only a missing file is an empty store that lost nothing")
    func missingFileIsQuietlyEmpty() {
        let load = StoredFile.load([String].self, from: directory.appendingPathComponent("none.json"),
                                   named: "Test store")
        #expect(load.value == nil)
        #expect(load.writesAllowed)
        #expect(!load.lostContents)
    }

    // MARK: Helpers

    private func keptCopies(of name: String) throws -> [Data] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("\(name).corrupt-") }
            .map { try Data(contentsOf: $0) }
    }

    private static func source(_ index: Int) -> BookSource {
        var source = BookSource()
        source.bookSourceName = "Source \(index)"
        source.bookSourceUrl = "https://example.com/source-\(index)"
        return source
    }

    /// The file stays where it is, with its bytes, but cannot be opened for reading.
    private static func makeUnreadable(_ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        #expect(throws: (any Error).self) { try Data(contentsOf: url) }
    }

    private static func makeReadable(_ url: URL) {
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        } catch {
            Issue.record("could not make \(url.lastPathComponent) readable again: \(error)")
        }
    }
}
