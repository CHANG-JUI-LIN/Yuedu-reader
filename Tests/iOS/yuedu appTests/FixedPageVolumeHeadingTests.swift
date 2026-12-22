import Foundation
import Testing
import UIKit
@testable import yuedu_app

/// 回饋 #264：來源目錄把「单行本」標成分卷（`isVolume`），漫畫閱讀器照樣去抓它，黑底只剩一句
/// 「Volume separator has no chapter content: 单行本」。分卷標題沒有圖可看，閱讀器碰到它的每一條路
/// （開書、上／下一章、條漫往兩頭接、預抓、目錄點選、存下的位置）都要走到旁邊那一章。
@Suite("Fixed page volume headings", .serialized)
@MainActor
struct FixedPageVolumeHeadingTests {

    // 0 heading · 1 · 2 · 3 heading · 4 heading · 5 · 6 · 7 heading
    private static let headings: Set<Int> = [0, 3, 4, 7]

    @Test("a book whose list starts with a heading opens at the chapter after it (FB-264)")
    func opensPastALeadingHeading() async throws {
        let harness = try await Harness()
        defer { harness.tearDown() }
        try await harness.waitForChapter(1)
        #expect(harness.state.chapterTitle == "Chapter 1")

        harness.leave()
        #expect(harness.savedChapter == 1, "the saved place is the chapter's index in the whole list")
        await harness.expectNoHeadingFetched()
    }

    @Test("next and previous step over headings, two in a row included, and stop at the book's ends")
    func stepsOverHeadings() async throws {
        let harness = try await Harness(savedChapter: 2)
        defer { harness.tearDown() }
        try await harness.waitForChapter(2)

        harness.reader.readerRequestsNextChapter()
        try await harness.waitForChapter(5)
        harness.reader.readerRequestsPreviousChapter()
        try await harness.waitForChapter(2)
        harness.reader.readerRequestsPreviousChapter()
        try await harness.waitForChapter(1)

        // Nothing readable above the first chapter, nor below the last: the page stays.
        harness.reader.readerRequestsPreviousChapter()
        #expect(harness.state.currentChapterIndex == 1)
        #expect(!harness.state.isLoading)
        harness.state.onSelectChapter?(6)
        try await harness.waitForChapter(6)
        harness.reader.readerRequestsNextChapter()
        #expect(harness.state.currentChapterIndex == 6)
        #expect(!harness.state.isLoading)
        await harness.expectNoHeadingFetched()
    }

    @Test("a heading picked in the table of contents opens the chapter after it")
    func pickedHeadingOpensTheNextChapter() async throws {
        let harness = try await Harness(savedChapter: 1)
        defer { harness.tearDown() }
        try await harness.waitForChapter(1)

        harness.state.onSelectChapter?(3)
        try await harness.waitForChapter(5)

        // The chapter after this heading is the one being read: its page is kept.
        harness.reader.reader?.goToPage(4, animated: false)
        harness.state.onSelectChapter?(4)
        #expect(!harness.state.isLoading)
        #expect(harness.reader.reader?.currentPageIndex() == 4)
        await harness.expectNoHeadingFetched()
    }

    @Test("a place saved on a heading opens the chapter after it, or the last one when it ends the book",
          arguments: [(saved: 3, opened: 5), (saved: 7, opened: 6)])
    func savedOnAHeading(saved: Int, opened: Int) async throws {
        let harness = try await Harness(savedChapter: saved, savedPage: 3)
        defer { harness.tearDown() }
        try await harness.waitForChapter(opened)
        #expect(harness.reader.reader?.currentPageIndex() == 0, "the saved page was the heading's, not this chapter's")
        await harness.expectNoHeadingFetched()
    }

    @Test("the webtoon strip grows past headings at both ends and keeps the chapters' own indices")
    func stripGrowsPastHeadings() async throws {
        let harness = try await Harness(savedChapter: 2, savedPage: 5, layout: .webtoon)
        defer { harness.tearDown() }
        try await harness.waitForChapter(2)

        // Asked as the strip asks; one of its own near the end may already have been answered.
        _ = await harness.reader.readerAppendNextChapter()
        harness.reader.reader(didMoveToPage: Harness.pagesPerChapter, total: Harness.pagesPerChapter * 2)
        #expect(harness.state.currentChapterIndex == 5)
        #expect(harness.state.currentPage == 0)
        await harness.expectNoHeadingFetched()

        let upward = try await Harness(savedChapter: 5, savedPage: 5, layout: .webtoon)
        defer { upward.tearDown() }
        try await upward.waitForChapter(5)
        _ = await upward.reader.readerPrependPreviousChapter()
        #expect(await upward.fetcher.priorities(for: 2).contains(.immediate))
        await upward.expectNoHeadingFetched()
    }

    @Test("prefetching asks for the readable chapters around, not the headings between")
    func prefetchSkipsHeadings() async throws {
        let harness = try await Harness(savedChapter: 2)
        defer { harness.tearDown() }
        try await harness.waitForChapter(2)

        for index in [5, 6, 1] { try await harness.waitForFetch(of: index) }
        // The chapter's last quarter asks for the next chapter's first images.
        harness.reader.reader(didMoveToPage: Harness.pagesPerChapter - 1, total: Harness.pagesPerChapter)
        try await harness.waitForFetch(of: 5, count: 2)
        await harness.expectNoHeadingFetched()
    }

    /// A local archive's chapters carry no URL, where a title such as 番外 alone reads as a heading.
    @Test("a local archive's chapters are all readable, whatever their titles")
    func localChaptersAreNeverHeadings() {
        let refs = ["番外", "第1卷", "正文"].enumerated().map { OnlineChapterRef(index: $0, title: $1, url: "") }
        #expect(refs.map(\.shouldRenderAsVolumeSeparator) == [true, true, true])
        let local = FixedPageReadableChapters(chapters: refs, isOnline: false)
        #expect(local.opening(0) == 0)
        #expect(local.next(after: 0) == 1)
        #expect(local.previous(before: 2) == 1)
        #expect(FixedPageReadableChapters(chapters: refs, isOnline: true).opening(0) == nil)
    }

    @Test("a list with nothing but headings says so, and saves no place")
    func onlyHeadings() async throws {
        let harness = try await Harness(headings: Set(0..<8))
        defer { harness.tearDown() }
        try await harness.wait("the reader never settled") { harness.state.errorMessage != nil }
        #expect(harness.state.errorMessage == localized("目錄只有分卷標題"))
        #expect(!harness.state.isLoading)
        await harness.expectNoHeadingFetched()
    }

    /// An eight-chapter online manga open in the reader.
    @MainActor
    private final class Harness {
        static let pagesPerChapter = 8

        let state = FixedPageReaderState()
        let fetcher = MockChapterFetcher()
        let reader: FixedPageReaderViewController
        private let headings: Set<Int>
        private let store: BookStore
        private let bookID: UUID
        private let directory: URL
        private let window: UIWindow

        init(
            headings: Set<Int> = FixedPageVolumeHeadingTests.headings,
            savedChapter: Int = 0,
            savedPage: Int = 0,
            layout: FixedPageReadingMode = .ltr
        ) async throws {
            self.headings = headings
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("FixedPageVolumeHeadingTests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            store = BookStore(metadataFileURL: directory.appendingPathComponent("books_meta.json"))
            var book = ReadingBook(title: "Manga", author: "", contentFilename: "")
            book.isOnline = true
            book.mangaChapterIndex = savedChapter
            book.mangaPage = savedPage
            book.onlineChapters = (0..<8).map {
                OnlineChapterRef(
                    index: $0,
                    title: headings.contains($0) ? "单行本" : "Chapter \($0)",
                    url: "https://example.invalid/chapter/\($0)",
                    isVolume: headings.contains($0)
                )
            }
            bookID = book.id
            store.replaceBooksFromSync([book])
            store.waitForQueuedWrites()
            store.readerSettings.setFixedPageConfiguration(.recommendedDefault(for: layout), for: book.id)
            for chapter in 0..<8 where !headings.contains(chapter) {
                for _ in 0..<12 {
                    await fetcher.enqueuePackage(chapterIndex: chapter, package: Self.package(of: book, chapter: chapter))
                }
            }
            reader = FixedPageReaderViewController(book: book, store: store, state: state, chapterFetcher: fetcher)
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            window.rootViewController = reader
            window.makeKeyAndVisible()
        }

        var savedChapter: Int? { store.books.first { $0.id == bookID }?.mangaChapterIndex }

        func wait(_ message: Comment, until condition: () async -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while ContinuousClock.now < deadline {
                if await condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(await condition(), message)
        }

        func waitForChapter(_ index: Int) async throws {
            try await wait("chapter \(index) never opened; at \(state.currentChapterIndex), error \(state.errorMessage ?? "none")") {
                state.currentChapterIndex == index && !state.isLoading
                    && state.errorMessage == nil && state.totalPages == Self.pagesPerChapter
            }
        }

        func waitForFetch(of index: Int, count: Int = 1) async throws {
            try await wait("chapter \(index) was not asked for \(count) time(s)") {
                await fetcher.fetchCount(for: index) >= count
            }
        }

        /// The fetcher refuses a heading (`FetchError.volumeSeparator`): none may reach it.
        func expectNoHeadingFetched() async {
            for index in headings.sorted() {
                #expect(await fetcher.fetchCount(for: index) == 0, "heading \(index) was fetched as a chapter")
            }
        }

        func leave() {
            reader.beginAppearanceTransition(false, animated: false)
            reader.endAppearanceTransition()
        }

        func tearDown() {
            window.isHidden = true
            window.rootViewController = nil
            store.waitForQueuedWrites()
            try? FileManager.default.removeItem(at: directory)
        }

        private static func package(of book: ReadingBook, chapter: Int) -> ChapterPackage {
            let content = (0..<pagesPerChapter)
                .map { #"<img src="https://example.invalid/c\#(chapter)/p\#($0).jpg">"# }
                .joined(separator: "\n")
            return ChapterPackage(
                bookId: book.id, chapterIndex: chapter, sourceURL: nil, tocTitle: nil,
                canonicalTitle: nil, content: content, contentChecksum: "",
                rawHTMLFilename: nil, normalizedHTMLFilename: nil,
                savedAt: Date(), state: .cached, failureReason: nil
            )
        }
    }
}
