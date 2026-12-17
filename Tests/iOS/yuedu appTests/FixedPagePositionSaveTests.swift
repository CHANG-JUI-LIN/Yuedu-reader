import Combine
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import yuedu_app

/// 漫畫閱讀器讀著讀著存進度，不能讓書庫發布變更。
///
/// 回饋 #133（iOS 27.2、線上漫畫、條漫）：捲動時大約每秒一次 67–150 ms 沒有新幀。每停在一頁
/// 0.8 秒，閱讀器就存一次位置；`updateMangaPosition` 一律發 `objectWillChange`，閱讀器底下的
/// 書架（`ContentView`、`HomeView` 都掛著 `@EnvironmentObject store`）和閱讀器自己的 SwiftUI
/// 外殼整個重算一次——`ShelfRerenderBudgetTests` 記下的就是這條路。文字閱讀器早就改成捲動中
/// 安靜寫入、離開時才發布；漫畫閱讀器（分頁和條漫共用這段存檔）一直沒有跟上。
@Suite("Fixed page position save", .serialized)
@MainActor
struct FixedPagePositionSaveTests {

    @Test("reading page after page saves each position without publishing the library; leaving publishes it once")
    func readingDoesNotPublishTheLibrary() async throws {
        let harness = try await Harness()
        defer { harness.tearDown() }

        for page in 1...3 {
            try await harness.read(page: page)
        }
        #expect(harness.publishes == 0, "a position saved while reading rebuilt the shelf behind the reader")
        #expect(harness.store.books.first { $0.id == harness.bookID }?.mangaPage == 3)

        harness.leave()
        #expect(harness.publishes == 1, "leaving the reader shows the shelf where the reader is")
        #expect(harness.store.books.first { $0.id == harness.bookID }?.mangaPage == 3)
    }

    /// 回饋 #183：線上漫畫開書後翻頁、從 App 切換器殺掉，重開回到第一頁。開書剛寫過書架
    /// （`updateLastOpened`），同一章內翻頁只改 `mangaPage`，存檔判斷不把它當變化，等 60 秒才寫；
    /// 離開前景時也沒有待寫的存檔可以沖掉。
    @Test("a page turned within a chapter right after opening survives the app being killed (FB-183)")
    func pageTurnRightAfterOpeningIsWritten() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FixedPagePositionSaveTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("books_meta.json")
        let store = BookStore(metadataFileURL: file)
        var book = ReadingBook(title: "Manga", author: "", contentFilename: "")
        book.isOnline = true
        book.onlineChapters = (0..<3).map {
            OnlineChapterRef(index: $0, title: "Chapter \($0 + 1)", url: "https://example.invalid/chapter/\($0)")
        }
        store.replaceBooksFromSync([book])
        store.waitForQueuedWrites()

        // Opening the book writes the shelf.
        store.updateLastOpened(bookId: book.id)
        store.flushPendingMetadataSave()
        await BookStore.queuedWritesLanded()

        // The reader's quiet save for a page turned in the same chapter.
        store.updateMangaPosition(bookId: book.id, chapter: 0, page: 5, totalChapters: 3, notifyLibraryViews: false)
        // The scene leaves the foreground; the app is then killed.
        store.flushPendingMetadataSave()
        await BookStore.queuedWritesLanded()

        let relaunched = BookStore(metadataFileURL: file)
        #expect(relaunched.books.first { $0.id == book.id }?.mangaPage == 5)
    }

    /// MetricKit disk-write exceptions in `BookStore.writeMetadata` (crashlytics_00f6a2e7): a
    /// comic rewrote the whole shelf file for every page read, every 3–5 s while reading
    /// (`diskwrite shelf` n=1001 in one process); a 1.5 MB shelf passes a gigabyte in ~700
    /// pages. Pages inside one chapter now wait for the scene leaving the foreground, the
    /// 60-second ceiling or a chapter change.
    @Test("pages turned inside one chapter schedule no shelf write until the scene leaves the foreground")
    func pageTurnsInsideAChapterDoNotRewriteTheShelf() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FixedPagePositionSaveTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("books_meta.json")
        let store = BookStore(metadataFileURL: file)
        var book = ReadingBook(title: "Manga", author: "", contentFilename: "")
        book.isOnline = true
        book.onlineChapters = (0..<3).map {
            OnlineChapterRef(index: $0, title: "Chapter \($0 + 1)", url: "https://example.invalid/chapter/\($0)")
        }
        store.replaceBooksFromSync([book])
        store.updateLastOpened(bookId: book.id)
        store.flushPendingMetadataSave()
        await BookStore.queuedWritesLanded()
        let writesBefore = DiskWriteTally.total("shelf").count

        for page in 1...20 {
            store.updateMangaPosition(bookId: book.id, chapter: 0, page: page, totalChapters: 3, notifyLibraryViews: false)
        }
        #expect(!store.hasPendingMetadataSave, "a page turned inside a chapter scheduled a whole-shelf write")

        store.flushPendingMetadataSave()
        await BookStore.queuedWritesLanded()
        #expect(DiskWriteTally.total("shelf").count - writesBefore == 1, "twenty pages are one write on leaving the foreground")
        #expect(BookStore(metadataFileURL: file).books.first { $0.id == book.id }?.mangaPage == 20)

        store.updateMangaPosition(bookId: book.id, chapter: 1, page: 0, totalChapters: 3, notifyLibraryViews: false)
        #expect(store.hasPendingMetadataSave, "a new chapter is written without waiting for the scene")
    }

    /// The reader waits 0.8 s on a page before saving it; an app sent to the background inside
    /// that wait saves the page there and then, as the text reader does on resign-active.
    @Test("resigning active saves the page on screen without waiting for the dwell (FB-183)")
    func resigningActiveSavesTheCurrentPage() async throws {
        let harness = try await Harness()
        defer { harness.tearDown() }
        let strip = try #require(harness.reader.reader as? FixedPageWebtoonViewController)

        strip.goToPage(5, animated: false)
        try #require(strip.currentPageIndex() == 5)
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        #expect(harness.store.books.first { $0.id == harness.bookID }?.mangaPage == 5)

        harness.store.flushPendingMetadataSave()
        await BookStore.queuedWritesLanded()
        let relaunched = BookStore(metadataFileURL: harness.directory.appendingPathComponent("books_meta.json"))
        #expect(relaunched.books.first { $0.id == harness.bookID }?.mangaPage == 5)
    }

    /// A page turned inside a chapter waits to be written; closing the reader writes it, so a
    /// backup made right after (which reads the shelf file once queued writes land) has it.
    @Test("closing the reader writes the page on screen without leaving the foreground")
    func closingTheReaderWritesTheCurrentPage() async throws {
        let harness = try await Harness()
        defer { harness.tearDown() }
        let strip = try #require(harness.reader.reader as? FixedPageWebtoonViewController)

        strip.goToPage(5, animated: false)
        try #require(strip.currentPageIndex() == 5)
        harness.reader.beginAppearanceTransition(false, animated: false)
        harness.reader.endAppearanceTransition()

        await BookStore.queuedWritesLanded()
        let relaunched = BookStore(metadataFileURL: harness.directory.appendingPathComponent("books_meta.json"))
        #expect(relaunched.books.first { $0.id == harness.bookID }?.mangaPage == 5)
    }

    /// FB-179: after a reinstall the shelf comes back from iCloud without any book's table of
    /// contents (each device keeps its own). The reader opened blank, and closing it saved
    /// chapter 0 page 0 over the synced position, which the next sync uploaded.
    @Test("an online manga opened without its chapters keeps its synced place when its list cannot be fetched (FB-179)")
    func blankReaderSavesNothing() async throws {
        let fixture = try ReinstalledManga()
        defer { fixture.tearDown() }
        struct Unreachable: Error {}
        let state = FixedPageReaderState()
        let reader = FixedPageReaderViewController(
            book: fixture.book, store: fixture.store, state: state, chapterFetcher: MockChapterFetcher(),
            refreshTableOfContents: { _ in throw Unreachable() }
        )
        let window = try fixture.show(reader)
        defer { window.isHidden = true; window.rootViewController = nil }

        let deadline = ContinuousClock.now + .seconds(3)
        while state.errorMessage == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(state.errorMessage != nil, "a list that could not be fetched is shown, with 重試")

        reader.beginAppearanceTransition(false, animated: false)
        reader.endAppearanceTransition()
        let saved = try #require(fixture.store.books.first { $0.id == fixture.book.id })
        #expect(saved.mangaChapterIndex == 7)
        #expect(saved.mangaPage == 12)
    }

    @Test("an online manga opened without its chapters fetches them and opens at its synced place (FB-179)")
    func fetchesTheListAndOpensAtTheSyncedPlace() async throws {
        let fixture = try ReinstalledManga()
        defer { fixture.tearDown() }
        let fetcher = MockChapterFetcher()
        for _ in 0..<6 {
            await fetcher.enqueuePackage(
                chapterIndex: 7, package: Harness.package(of: fixture.book, chapter: 7, pages: 20))
        }
        let store = fixture.store
        let bookId = fixture.book.id
        let state = FixedPageReaderState()
        let reader = FixedPageReaderViewController(
            book: fixture.book, store: store, state: state, chapterFetcher: fetcher,
            refreshTableOfContents: { id in
                // What `refreshOnlineBookMetadata` leaves: the list stored for the book.
                var book = try #require(store.readingBook(id: id))
                book.onlineChapters = (0..<10).map {
                    OnlineChapterRef(index: $0, title: "Chapter \($0 + 1)", url: "https://example.invalid/chapter/\($0)")
                }
                store.replaceBooksFromSync([book])
            }
        )
        let window = try fixture.show(reader)
        defer { window.isHidden = true; window.rootViewController = nil }

        let deadline = ContinuousClock.now + .seconds(5)
        while state.totalPages != 20, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(state.totalPages == 20, "the saved chapter never opened")
        #expect(state.currentChapterIndex == 7)
        #expect(state.chapterListItems.count == 10)
        #expect(reader.reader?.currentPageIndex() == 12)

        reader.beginAppearanceTransition(false, animated: false)
        reader.endAppearanceTransition()
        let saved = try #require(store.books.first { $0.id == bookId })
        #expect(saved.mangaChapterIndex == 7)
        #expect(saved.mangaPage == 12)
    }

    /// A reinstalled shelf's online manga: its place synced (chapter 8, page 13), its chapters not.
    @MainActor
    private struct ReinstalledManga {
        let directory: URL
        let store: BookStore
        let book: ReadingBook

        init() throws {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("FixedPagePositionSaveTests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            store = BookStore(metadataFileURL: directory.appendingPathComponent("books_meta.json"))
            var book = ReadingBook(title: "Manga", author: "", contentFilename: "")
            book.isOnline = true
            book.mangaChapterIndex = 7
            book.mangaPage = 12
            book.currentPosition = 0.35
            store.replaceBooksFromSync([book])
            store.waitForQueuedWrites()
            store.readerSettings.setFixedPageConfiguration(.recommendedDefault(for: .webtoon), for: book.id)
            self.book = book
        }

        func show(_ reader: UIViewController) throws -> UIWindow {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            window.rootViewController = reader
            window.makeKeyAndVisible()
            return window
        }

        func tearDown() {
            store.waitForQueuedWrites()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @Test("a strip closed while it is still moving stops watching its frames")
    func closingMidFlingStopsTheFrameProbe() async throws {
        let harness = try await Harness()
        defer { harness.tearDown() }
        let strip = try #require(harness.reader.reader as? FixedPageWebtoonViewController)

        // A drag begins and is let go with momentum; the reader closes before the glide ends.
        strip.scrollViewWillBeginDragging(strip.collectionView)
        strip.scrollViewDidEndDragging(strip.collectionView, willDecelerate: true)
        #expect(strip.isWatchingFrames)

        harness.leave()
        #expect(!strip.isWatchingFrames, "the probe's display link outlived the reader")
    }

    /// The main thread's own time for each page read, with the real `HomeView` and 300 books
    /// mounted behind the reader: what one position save costs while the strip moves.
    /// Opt-in (`TEST_RUNNER_SHELF_RENDER_SCALE_TESTS=1`), like `ShelfRenderScaleTests`; the
    /// numbers are the evidence, not assertions.
    @Test(
        "reading pages with a 300-book shelf mounted",
        .enabled(if: ShelfScale.enabled, "Set SHELF_RENDER_SCALE_TESTS=1")
    )
    func readingCostWithShelfMounted() async throws {
        let harness = try await Harness(shelfBooks: 300)
        defer { harness.tearDown() }
        let pages = 6

        var readCPU: [Double] = []
        for page in 1...pages {
            let start = SourcePerfTrace.threadCPU
            try await harness.read(page: page)
            harness.settle()
            readCPU.append((SourcePerfTrace.threadCPU - start) * 1000)
        }
        // The same wait with nothing read: what the test host's main thread spends anyway.
        var idleCPU: [Double] = []
        for _ in 0..<3 {
            let start = SourcePerfTrace.threadCPU
            try await Task.sleep(for: .milliseconds(900))
            harness.settle()
            idleCPU.append((SourcePerfTrace.threadCPU - start) * 1000)
        }
        let perPage = readCPU.reduce(0, +) / Double(readCPU.count)
        let idle = idleCPU.reduce(0, +) / Double(idleCPU.count)
        print(
            "SCALE webtoonPageRead books=300 pages=\(pages) publishes=\(harness.publishes) "
                + "perPageCpuMs=\(String(format: "%.1f", perPage)) idleCpuMs=\(String(format: "%.1f", idle)) "
                + "pages=[\(readCPU.map { String(format: "%.1f", $0) }.joined(separator: ","))]"
        )
    }

    private enum ShelfScale {
        nonisolated static let enabled: Bool = {
            let env = ProcessInfo.processInfo.environment
            return (env["SHELF_RENDER_SCALE_TESTS"] ?? env["TEST_RUNNER_SHELF_RENDER_SCALE_TESTS"]) == "1"
        }()
    }

    /// An online manga on the shelf (with `shelfBooks` others, and the real `HomeView` mounted
    /// when there are any), open in the fixed-page reader, and a count of the store's publishes
    /// from the moment its first chapter is on screen.
    @MainActor
    private final class Harness {
        static let pagesPerChapter = 8

        let directory: URL
        let store: BookStore
        let bookID: UUID
        let reader: FixedPageReaderViewController
        private let window: UIWindow
        private let shelf: WindowHost?
        private var cancellable: AnyCancellable?
        private(set) var publishes = 0

        init(shelfBooks: Int = 0) async throws {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("FixedPagePositionSaveTests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            store = BookStore(metadataFileURL: directory.appendingPathComponent("books_meta.json"))

            var book = ReadingBook(title: "Manga", author: "", contentFilename: "")
            book.isOnline = true
            book.onlineChapters = (0..<3).map {
                OnlineChapterRef(index: $0, title: "Chapter \($0 + 1)", url: "https://example.invalid/chapter/\($0)")
            }
            bookID = book.id
            let others: [ReadingBook] = (0..<shelfBooks).map { index in
                var other = ReadingBook(title: "書名 \(index)", author: "作者 \(index % 23)", contentFilename: "")
                other.group = index % 3 == 0 ? "分組 \(index % 10)" : ""
                other.isOnline = true
                other.totalChapterNum = 1_000
                other.latestChapterTitle = "第\(index)章"
                return other
            }
            store.replaceBooksFromSync([book] + others)
            store.waitForQueuedWrites()
            shelf = shelfBooks > 0 ? try WindowHost(HomeView().environmentObject(store)) : nil
            shelf?.pump(seconds: 0.5)

            let fetcher = MockChapterFetcher()
            for chapter in 0..<3 {
                for _ in 0..<12 {
                    await fetcher.enqueuePackage(chapterIndex: chapter, package: Self.package(of: book, chapter: chapter))
                }
            }
            // The strip, as 回饋 #133 reads it.
            store.readerSettings.setFixedPageConfiguration(.recommendedDefault(for: .webtoon), for: book.id)
            let state = FixedPageReaderState()
            reader = FixedPageReaderViewController(book: book, store: store, state: state, chapterFetcher: fetcher)
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            window.rootViewController = reader
            window.makeKeyAndVisible()

            let deadline = ContinuousClock.now + .seconds(5)
            while state.totalPages != Self.pagesPerChapter, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(state.totalPages == Self.pagesPerChapter, "the first chapter never opened")

            cancellable = store.objectWillChange.sink { [weak self] _ in
                MainActor.assumeIsolated { self?.publishes += 1 }
            }
        }

        /// The strip scrolls to `page` of the first chapter and stays there until its position
        /// is saved.
        func read(page: Int) async throws {
            let strip = try #require(reader.reader as? FixedPageWebtoonViewController)
            strip.goToPage(page, animated: false)
            try #require(strip.currentPageIndex() == page)
            let deadline = ContinuousClock.now + .seconds(3)
            while store.books.first(where: { $0.id == bookID })?.mangaPage != page, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(store.books.first { $0.id == bookID }?.mangaPage == page, "page \(page) was never saved")
        }

        /// One run-loop turn plus layout of the shelf: SwiftUI's update for what was published.
        func settle() {
            RunLoop.main.run(until: Date())
            shelf?.controller.view.layoutIfNeeded()
        }

        /// The reader goes away, as a pop or a dismiss takes it.
        func leave() {
            reader.beginAppearanceTransition(false, animated: false)
            reader.endAppearanceTransition()
        }

        func tearDown() {
            cancellable = nil
            window.isHidden = true
            window.rootViewController = nil
            shelf?.tearDown()
            store.waitForQueuedWrites()
            try? FileManager.default.removeItem(at: directory)
        }

        static func package(of book: ReadingBook, chapter: Int, pages: Int = pagesPerChapter) -> ChapterPackage {
            let content = (0..<pages)
                .map { #"<img src="https://example.invalid/c\#(chapter)/p\#($0).jpg">"# }
                .joined(separator: "\n")
            return ChapterPackage(
                bookId: book.id,
                chapterIndex: chapter,
                sourceURL: nil,
                tocTitle: nil,
                canonicalTitle: nil,
                content: content,
                contentChecksum: "",
                rawHTMLFilename: nil,
                normalizedHTMLFilename: nil,
                savedAt: Date(),
                state: .cached,
                failureReason: nil
            )
        }
    }
}
