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

    @Test("adding or importing a source while the library cannot be read is refused, and the file is kept")
    func unreadableSourceLibraryRefusesAdditions() async throws {
        let file = directory.appendingPathComponent("book_sources.json")
        let original = try JSONEncoder().encode([Self.source(1), Self.source(2)])
        try original.write(to: file)
        try Self.makeUnreadable(file)
        defer { Self.makeReadable(file) }

        let store = BookSourceStore(directory: directory)
        await store.waitUntilLoaded()
        do {
            try store.add(Self.source(3))
            Issue.record("an added source was taken while the library could not be read")
        } catch BookSourceStore.ImportError.libraryUnreadable {}
        let imported = String(decoding: try JSONEncoder().encode([Self.source(4)]), as: UTF8.self)
        do {
            try store.importFromJSON(imported)
            Issue.record("an import was taken while the library could not be read")
        } catch BookSourceStore.ImportError.libraryUnreadable {}
        store.waitForQueuedWrites()

        #expect(store.sources.isEmpty)
        Self.makeReadable(file)
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("a source library that reads again takes the next addition on top of what it holds")
    func sourceLibraryReadableAgainTakesAdditions() async throws {
        let file = directory.appendingPathComponent("book_sources.json")
        try JSONEncoder().encode([Self.source(1), Self.source(2)]).write(to: file)
        try Self.makeUnreadable(file)
        defer { Self.makeReadable(file) }
        let store = BookSourceStore(directory: directory)
        await store.waitUntilLoaded()

        // The device unlocked after a launch that could not read the file.
        Self.makeReadable(file)
        try store.add(Self.source(3))
        store.waitForQueuedWrites()

        let saved = try JSONDecoder().decode([BookSource].self, from: Data(contentsOf: file))
        let expected = [Self.source(1), Self.source(2), Self.source(3)].map(\.bookSourceUrl)
        #expect(Set(saved.map(\.bookSourceUrl)) == Set(expected))
        #expect(Set(store.sources.map(\.bookSourceUrl)) == Set(expected))
    }

    @Test("a source added while the library's first read is still running waits for that read, and an unreadable file refuses it")
    func additionDuringTheFirstReadWaitsForIt() async throws {
        let file = directory.appendingPathComponent("book_sources.json")
        let original = try JSONEncoder().encode([Self.source(1)])
        try original.write(to: file)
        try Self.makeUnreadable(file)
        defer { Self.makeReadable(file) }
        let gate = DispatchSemaphore(value: 0)
        let store = BookSourceStore(directory: directory) { url in
            gate.wait()
            return BookSourceStore.readLibrary(at: url)
        }

        // The read finishes while the addition is under way.
        DispatchQueue.global().async { gate.signal() }
        do {
            try store.add(Self.source(2))
            Issue.record("a source was taken before the library's first read had finished")
        } catch BookSourceStore.ImportError.libraryUnreadable {}
        store.waitForQueuedWrites()

        #expect(store.sources.isEmpty)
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
        try store.add(Self.source(3))
        store.waitForQueuedWrites()

        #expect(try keptCopies(of: "book_sources") == [original])
    }

    @Test("a restored source file makes the library writable again")
    func restoredSourceFileMakesTheLibraryWritable() async throws {
        let file = directory.appendingPathComponent("book_sources.json")
        try JSONEncoder().encode([Self.source(1)]).write(to: file)
        try Self.makeUnreadable(file)
        defer { Self.makeReadable(file) }
        let store = BookSourceStore(directory: directory)
        await store.waitUntilLoaded()
        #expect(!store.replaceSourcesFromSync([Self.source(9)]), "not applied while the file could not be read")

        // A restore writes the backup's file whole, then hands the store its sources.
        Self.makeReadable(file)
        try JSONEncoder().encode([Self.source(2)]).write(to: file)
        store.replaceSourcesWithRestoredFile([Self.source(2)])
        try store.add(Self.source(3))
        store.waitForQueuedWrites()

        let saved = try JSONDecoder().decode([BookSource].self, from: Data(contentsOf: file))
        #expect(Set(saved.map(\.bookSourceUrl)) == Set([Self.source(2), Self.source(3)].map(\.bookSourceUrl)))
    }

    // MARK: 書架

    @Test("a book moved toward reading records that cannot be read stays in the shelf file, and the shelf still saves")
    func movedBookStaysInTheShelfWhileReadingRecordsAreUnreadable() throws {
        var remote = ReadingBook(title: "遠端書庫的書", author: "作者", source: "local_epub", contentFilename: "")
        remote.remoteSource = RemoteBookReference(
            connectionID: "connection", entryID: "entry",
            format: RemoteLibraryFormat(url: try #require(URL(string: "https://example.com/book.epub")),
                                        fileExtension: "epub", mimeType: "application/epub+zip"))
        let other = ReadingBook(title: "書架上的書", author: "作者", source: "local_epub", contentFilename: "")
        let shelf = directory.appendingPathComponent("books_meta.json")
        try JSONEncoder().encode([remote, other]).write(to: shelf)
        let reading = BookStore.readingMetadataFileURL(forShelf: shelf)
        try JSONEncoder().encode([ReadingBook]()).write(to: reading)
        try Self.makeUnreadable(reading)
        defer { Self.makeReadable(reading) }

        let store = BookStore(metadataFileURL: shelf)
        // Taken off the shelf, a remote book stays as a reading record: in the file that
        // could not be read.
        store.delete(bookId: remote.id)
        store.addBookmark(bookId: other.id, bookmark: Bookmark(chapterIndex: 1, chapterTitle: "一",
                                                               position: CoreTextReadingPosition(spineIndex: 1, charOffset: 2)))
        store.saveMetaImmediately()
        store.waitForQueuedWrites()

        let saved = try JSONDecoder().decode([ReadingBook].self, from: Data(contentsOf: shelf))
        #expect(Set(saved.map(\.id)) == [remote.id, other.id])
        #expect(saved.first { $0.id == other.id }?.bookmarks.count == 1)
    }

    @Test("a copy kept as a version while the reading records cannot be read stays a shelf book of its own")
    func versionKeptWhileReadingRecordsAreUnreadableStaysAShelfBook() throws {
        let local = ReadingBook(title: "同一部作品", author: "作者", source: "local_epub", contentFilename: "")
        let online = ReadingBook(title: "同一部作品", author: "作者", source: "local_epub", contentFilename: "")
        let shelf = directory.appendingPathComponent("books_meta.json")
        try JSONEncoder().encode([local, online]).write(to: shelf)
        let reading = BookStore.readingMetadataFileURL(forShelf: shelf)
        try JSONEncoder().encode([ReadingBook]()).write(to: reading)
        try Self.makeUnreadable(reading)
        defer { Self.makeReadable(reading) }

        let store = BookStore(metadataFileURL: shelf)
        // 換源 keeps the local copy beside the online one as its version, off the shelf: in the
        // file that could not be read.
        ShelfWorkMerger(store: store, positionStore: JSONFileReadingPositionStore()).keep(local.id, beside: online.id)
        store.saveMetaImmediately()
        store.waitForQueuedWrites()

        let saved = try JSONDecoder().decode([ReadingBook].self, from: Data(contentsOf: shelf))
        let kept = try #require(saved.first { $0.id == local.id })
        #expect(kept.isInBookshelf)
        #expect(kept.versionOf == nil)

        // The next launch reads both files and merges the two shelf copies of the work again:
        // neither may end up a version of itself, which `BookStore.delete` follows forever.
        Self.makeReadable(reading)
        let relaunched = BookStore(metadataFileURL: shelf)
        ShelfWorkMerger(store: relaunched, positionStore: JSONFileReadingPositionStore()).keep(online.id, beside: local.id)
        #expect(relaunched.readingBook(id: local.id)?.versionOf != local.id)
        #expect(relaunched.readingBook(id: online.id)?.versionOf == local.id)
        relaunched.flushPendingMetadataSave()
        relaunched.waitForQueuedWrites()
    }

    @Test("a bookmark on a shelf book is saved while the reading records cannot be read")
    func shelfEditIsSavedWhileReadingRecordsAreUnreadable() throws {
        let book = ReadingBook(title: "書架上的書", author: "作者", source: "local_epub", contentFilename: "")
        let shelf = directory.appendingPathComponent("books_meta.json")
        try JSONEncoder().encode([book]).write(to: shelf)
        let reading = BookStore.readingMetadataFileURL(forShelf: shelf)
        try JSONEncoder().encode([ReadingBook]()).write(to: reading)
        try Self.makeUnreadable(reading)
        defer { Self.makeReadable(reading) }

        let store = BookStore(metadataFileURL: shelf)
        store.addBookmark(bookId: book.id, bookmark: Bookmark(chapterIndex: 1, chapterTitle: "一",
                                                              position: CoreTextReadingPosition(spineIndex: 1, charOffset: 2)))
        store.saveMetaImmediately()
        store.waitForQueuedWrites()

        let saved = try JSONDecoder().decode([ReadingBook].self, from: Data(contentsOf: shelf))
        #expect(saved.first?.bookmarks.count == 1)
    }

    @Test("a sync's books are not applied while the reading records cannot be read")
    func syncedBooksAreNotAppliedWhileReadingRecordsAreUnreadable() async throws {
        let book = ReadingBook(title: "書架上的書", author: "作者", source: "local_epub", contentFilename: "")
        let shelf = directory.appendingPathComponent("books_meta.json")
        try JSONEncoder().encode([book]).write(to: shelf)
        let reading = BookStore.readingMetadataFileURL(forShelf: shelf)
        try JSONEncoder().encode([ReadingBook]()).write(to: reading)
        try Self.makeUnreadable(reading)
        defer { Self.makeReadable(reading) }

        let store = BookStore(metadataFileURL: shelf)
        let arrived = ReadingBook(title: "別台裝置的書", author: "作者", source: "local_epub", contentFilename: "")
        let snapshot = try #require(store.snapshotForSync([book, arrived], expectedMutationRevision: store.mutationRevision))
        let prepared = try await BookStore.encodeSyncSnapshot(snapshot)

        // Taken as applied, the shadow would hold a book on disk nowhere here, and the next
        // sync would delete it on every device.
        #expect(!store.applySyncSnapshot(prepared))
    }

    @Test("a backup restore while the reading records cannot be read says so, and restores nothing")
    func restoreWhileReadingRecordsAreUnreadableSaysSo() async throws {
        let book = ReadingBook(title: "書架上的書", author: "作者", source: "local_epub", contentFilename: "")
        let shelf = directory.appendingPathComponent("books_meta.json")
        let original = try JSONEncoder().encode([book])
        try original.write(to: shelf)
        let reading = BookStore.readingMetadataFileURL(forShelf: shelf)
        try JSONEncoder().encode([ReadingBook]()).write(to: reading)
        try Self.makeUnreadable(reading)
        defer { Self.makeReadable(reading) }
        let store = BookStore(metadataFileURL: shelf)

        let restored = ReadingBook(title: "備份裡的書", author: "作者", source: "local_epub", contentFilename: "")
        let files = [BackupPayload.FileName.books: try JSONEncoder().encode([restored])]
        do {
            try await BackupPayload.apply(files, bookStore: store)
            Issue.record("the restore went on while the reading records could not be read")
        } catch BackupError.shelfUnreadable {}

        store.waitForQueuedWrites()
        #expect(store.books.map(\.id) == [book.id])
        #expect(try Data(contentsOf: shelf) == original)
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

    @Test("a pin is refused while the pins cannot be read, and the library's order stays as it was")
    func pinRefusedWhilePinsAreUnreadable() async throws {
        let library = directory.appendingPathComponent("book_sources.json")
        let first = Self.source(1), second = Self.source(2)
        let originalLibrary = try JSONEncoder().encode([first, second])
        try originalLibrary.write(to: library)
        let pins = directory.appendingPathComponent("book_source_pins.json")
        try JSONEncoder().encode([UUID: SourcePinRecord]()).write(to: pins)
        try Self.makeUnreadable(pins)
        defer { Self.makeReadable(pins) }

        let store = BookSourceStore(directory: directory)
        await store.waitUntilLoaded()
        store.pinToTop(id: second.id)
        store.waitForQueuedWrites()

        #expect(store.sources.map(\.id) == [first.id, second.id])
        #expect(store.pinRecord(for: second.id) == nil)
        #expect(try Data(contentsOf: library) == originalLibrary)
    }

    @Test("pins that read again take the next pin on top of what they hold")
    func pinsReadableAgainTakeTheNextPin() async throws {
        let library = directory.appendingPathComponent("book_sources.json")
        let first = Self.source(1), second = Self.source(2), third = Self.source(3)
        try JSONEncoder().encode([first, second, third]).write(to: library)
        let pins = directory.appendingPathComponent("book_source_pins.json")
        try JSONEncoder().encode([third.id: SourcePinRecord(position: .bottom, originalIndex: 0)]).write(to: pins)
        try Self.makeUnreadable(pins)
        defer { Self.makeReadable(pins) }
        let store = BookSourceStore(directory: directory)
        await store.waitUntilLoaded()

        // The device unlocked after a launch that could not read the pins.
        Self.makeReadable(pins)
        store.pinToTop(id: second.id)
        store.waitForQueuedWrites()

        let saved = try JSONDecoder().decode([UUID: SourcePinRecord].self, from: Data(contentsOf: pins))
        #expect(saved[second.id]?.position == .top)
        #expect(saved[third.id]?.position == .bottom)
    }

    // MARK: RSS

    @Test("adding or importing a feed while the subscriptions cannot be read is refused, and the file is kept")
    func unreadableRSSSubscriptionsRefuseAdditions() throws {
        let file = directory.appendingPathComponent("rss_sources.json")
        let original = try JSONEncoder().encode([
            RSSSource(id: "kept", name: "Kept", url: "https://kept.example/rss"),
        ])
        try original.write(to: file)
        try Self.makeUnreadable(file)
        defer { Self.makeReadable(file) }

        let store = RSSStore(storageDirectory: directory)
        #expect(throws: RSSStore.FileUnreadable.self) {
            try store.addSource(RSSSource(id: "new", name: "New", url: "https://new.example/rss"))
        }
        #expect(throws: RSSStore.FileUnreadable.self) {
            try store.addSourcesReturningAdded([RSSSource(id: "imported", name: "Imported", url: "https://imported.example/rss")])
        }

        #expect(store.sources.isEmpty)
        Self.makeReadable(file)
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("RSS subscriptions that read again take the next feed on top of what they hold")
    func rssSubscriptionsReadableAgainTakeAdditions() throws {
        let file = directory.appendingPathComponent("rss_sources.json")
        try JSONEncoder().encode([RSSSource(id: "kept", name: "Kept", url: "https://kept.example/rss")]).write(to: file)
        try Self.makeUnreadable(file)
        defer { Self.makeReadable(file) }
        let store = RSSStore(storageDirectory: directory)

        Self.makeReadable(file)
        try store.addSource(RSSSource(id: "new", name: "New", url: "https://new.example/rss"))

        let saved = try JSONDecoder().decode([RSSSource].self, from: Data(contentsOf: file))
        #expect(Set(saved.map(\.id)) == ["kept", "new"])
        #expect(Set(store.sources.map(\.id)) == ["kept", "new"])
    }

    @Test("renaming a feed is saved while only the folders cannot be read; moving it into a folder is refused")
    func feedEditNeedsOnlyTheFilesItChanges() throws {
        let sourcesFile = directory.appendingPathComponent("rss_sources.json")
        try JSONEncoder().encode([RSSSource(id: "feed", name: "Feed", url: "https://feed.example/rss")]).write(to: sourcesFile)
        let foldersFile = directory.appendingPathComponent("rss_folders.json")
        try JSONEncoder().encode([RSSFolder]()).write(to: foldersFile)
        try Self.makeUnreadable(foldersFile)
        defer { Self.makeReadable(foldersFile) }
        let store = RSSStore(storageDirectory: directory)

        var renamed = try #require(store.sources.first)
        renamed.name = "Renamed"
        try store.updateSource(renamed)
        var moved = renamed
        moved.sourceGroup = "新資料夾"
        #expect(throws: RSSStore.FileUnreadable.self) {
            try store.updateSource(moved)
        }

        let saved = try JSONDecoder().decode([RSSSource].self, from: Data(contentsOf: sourcesFile))
        #expect(saved.map(\.name) == ["Renamed"])
        #expect(saved.first?.sourceGroup == nil)
        #expect(store.sources.first?.sourceGroup == nil)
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

    @Test("a favorite set after the read states read again is set as the list showed it, not reversed")
    func favoriteAfterStatusesReadAgainIsSetNotReversed() throws {
        let file = directory.appendingPathComponent("rss_article_status.json")
        try JSONEncoder().encode(["a1": RSSArticleStatus(articleId: "a1", isFavorite: true)]).write(to: file)
        try Self.makeUnreadable(file)
        defer { Self.makeReadable(file) }
        let store = RSSStore(storageDirectory: directory)

        // The list showed the article as not a favorite: its state could not be read. The
        // device unlocked, and the user picked 收藏.
        Self.makeReadable(file)
        store.setFavorite(true, articleId: "a1")

        let saved = try JSONDecoder().decode([String: RSSArticleStatus].self, from: Data(contentsOf: file))
        #expect(saved["a1"]?.isFavorite == true)
    }

    @Test("a feed's old validators leave the file when its address changes while the article cache cannot be read")
    func oldValidatorsLeaveWhileArticlesAreUnreadable() throws {
        try JSONEncoder().encode(["s1": RSSFeedFetchMetadata(etag: "old", lastModified: "Mon")])
            .write(to: directory.appendingPathComponent("rss_feed_metadata.json"))
        let articles = directory.appendingPathComponent("rss_articles.json")
        try JSONEncoder().encode([String: [RSSArticleRecord]]()).write(to: articles)
        try Self.makeUnreadable(articles)
        defer { Self.makeReadable(articles) }

        let store = RSSStore(storageDirectory: directory)
        #expect(store.feedMetadata(for: "s1")?.etag == "old")
        store.clearFeedMetadata(for: "s1")

        // Kept, the old ETag would be sent to the new address, and a 304 would leave the old
        // feed's articles under it.
        #expect(RSSStore(storageDirectory: directory).feedMetadata(for: "s1") == nil)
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

    @Test("a shelf whose left-out values could not be kept aside saves the next edit once they can be")
    func shelfKeptAsideLaterTakesTheNextEdit() throws {
        var book = ReadingBook(title: "書", author: "作者", contentFilename: "")
        book.bookmarks = [
            Bookmark(chapterIndex: 0, chapterTitle: "一", position: CoreTextReadingPosition(spineIndex: 0, charOffset: 5)),
            Bookmark(chapterIndex: 1, chapterTitle: "二", position: CoreTextReadingPosition(spineIndex: 1, charOffset: 9)),
        ]
        let file = directory.appendingPathComponent("books_meta.json")
        var shelf = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode([book])) as? [[String: Any]])
        var bookmarks = try #require(shelf[0]["bookmarks"] as? [[String: Any]])
        bookmarks[1]["chapterTitle"] = nil
        shelf[0]["bookmarks"] = bookmarks
        let original = try JSONSerialization.data(withJSONObject: shelf)
        try original.write(to: file)
        // No copy can be made beside the file: the disk is full.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer { Self.makeWritable(directory) }
        let store = BookStore(metadataFileURL: file)
        #expect(try keptCopies(of: "books_meta").isEmpty)

        // Space freed.
        Self.makeWritable(directory)
        store.addBookmark(bookId: book.id, bookmark: Bookmark(
            chapterIndex: 2, chapterTitle: "三", position: CoreTextReadingPosition(spineIndex: 2, charOffset: 0)))
        store.saveMetaImmediately()
        store.waitForQueuedWrites()

        #expect(try keptCopies(of: "books_meta") == [original])
        let saved = try JSONDecoder().decode([ReadingBook].self, from: Data(contentsOf: file))
        #expect(saved.first?.bookmarks.map(\.chapterTitle) == ["一", "三"])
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
        book.audioChapterIndex = 4
        book.audioPlayMode = .singleLoop
        book.audioOpenCreditsSeconds = 30
        book.audioCloseCreditsSeconds = 45
        book.mangaPage = 7
        book.remoteSource = RemoteBookReference(
            connectionID: "connection", entryID: "entry",
            format: RemoteLibraryFormat(url: try #require(URL(string: "https://example.com/book.epub")),
                                        fileExtension: "epub", mimeType: "application/epub+zip"),
            version: "v2", contentLength: 1_024, entityTag: "etag", lastModified: "Mon",
            cachedFilename: "cached.epub", offlineFilename: "offline.epub")
        book.onlineChapters = [OnlineChapterRef(index: 0, title: "一", url: "https://example.com/1", isVolume: true,
                                                updateTime: "昨天", runtimeVariables: ["a": "b"],
                                                audioStartSeconds: 1, audioDurationSeconds: 2, pdfPageCount: 3)]
        book.coverImagePath = "cover.jpg"
        book.customCoverUrl = "https://example.com/custom.jpg"
        book.originalCoverImagePath = "original.jpg"
        book.rendererPreference = .forcedLegacy
        book.compatibilityState = .autoFallback
        book.offlineDownloadState = .partial
        book.downloadedChapterCount = 2
        book.offlineDownloadTask = BookOfflineDownloadTask(requestedIndices: [0, 1, 2], isPaused: true,
                                                           now: Date(timeIntervalSince1970: 3_000))
        book.bookmarks = [Bookmark(chapterIndex: 1, chapterTitle: "一", position: CoreTextReadingPosition(spineIndex: 1, charOffset: 2),
                                   length: 4, kind: .highlight, note: "註", excerpt: "摘錄",
                                   date: Date(timeIntervalSince1970: 2_000), annotationStyle: .underline,
                                   annotationColor: .pink, textVersion: 2, txtIndex: "idx")]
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

        #expect(JSONFileReadingPositionStore(baseURL: directory).loadSync(for: bookId) == nil)
        // Another instance, which never loaded the book: a chapter picked on 作品詳情.
        await JSONFileReadingPositionStore(baseURL: directory)
            .save(CoreTextReadingPosition(spineIndex: 0, charOffset: 0), for: bookId, arrival: .chosen)

        #expect(try keptCopies(of: bookId) == [original])
    }

    @Test("a position file that cannot be read is not replaced by an instance that never loaded it")
    func unreadablePositionIsNotWrittenOverWithoutALoad() async throws {
        let bookId = UUID().uuidString
        let file = directory.appendingPathComponent("\(bookId).json")
        let original = try JSONEncoder().encode(CoreTextReadingPosition(spineIndex: 7, charOffset: 300))
        try original.write(to: file)
        try Self.makeUnreadable(file)
        defer { Self.makeReadable(file) }

        await JSONFileReadingPositionStore(baseURL: directory)
            .save(CoreTextReadingPosition(spineIndex: 0, charOffset: 0), for: bookId, arrival: .chosen)

        Self.makeReadable(file)
        #expect(try Data(contentsOf: file) == original)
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

    @Test("reading stats that read again keep the sessions finished meanwhile")
    func statsReadableAgainKeepTheNewSessions() throws {
        let file = directory.appendingPathComponent("reading_stats.json")
        let kept = ReadingSession(id: UUID(), bookId: "kept", bookTitle: "Kept", startDate: Date(timeIntervalSince1970: 100),
                                  duration: 60, charactersRead: 75)
        try JSONEncoder().encode([kept]).write(to: file)
        try Self.makeUnreadable(file)
        defer { Self.makeReadable(file) }
        let store = ReadingStatsStore(fileURL: file)
        let first = ReadingSession(id: UUID(), bookId: "first", bookTitle: "First",
                                   startDate: Date(timeIntervalSince1970: 200), duration: 30, charactersRead: 10)
        store.recordSession(first)

        // The device unlocked after a launch that could not read the file.
        Self.makeReadable(file)
        let second = ReadingSession(id: UUID(), bookId: "second", bookTitle: "Second",
                                    startDate: Date(timeIntervalSince1970: 300), duration: 20, charactersRead: 5)
        store.recordSession(second)

        let saved = try JSONDecoder().decode([ReadingSession].self, from: Data(contentsOf: file))
        #expect(Set(saved.map(\.id)) == [kept.id, first.id, second.id])
        #expect(Set(store.sessions.map(\.id)) == [kept.id, first.id, second.id])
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

    private static func makeWritable(_ folder: URL) {
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        } catch {
            Issue.record("could not make \(folder.lastPathComponent) writable again: \(error)")
        }
    }

    private static func makeReadable(_ url: URL) {
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        } catch {
            Issue.record("could not make \(url.lastPathComponent) readable again: \(error)")
        }
    }
}
