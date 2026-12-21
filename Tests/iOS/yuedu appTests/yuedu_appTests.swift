@testable import YueduCoreText
//
import CoreGraphics
//  yuedu_appTests.swift
//  yuedu appTests
//
//  Created by 張瑞麟 on 2026/2/27.
//

import Testing
import Foundation
import CoreText
import UIKit
@testable import yuedu_app

struct yuedu_appTests {
    /// Machine-local fixtures, not in the repository. A test that needs one is disabled — and
    /// reported as skipped with the reason — on a machine that does not have it.
    private static let bookSourceFixturePath = "/Users/zhangruilin/Library/Mobile Documents/com~apple~CloudDocs/书源(856)-已测试并去重.json"
    private static let bookSourceFixtureExists = FileManager.default.fileExists(atPath: bookSourceFixturePath)

    private let testBookSourcePath = Self.bookSourceFixturePath

    private var hasBookSourceFixture: Bool {
        FileManager.default.fileExists(atPath: testBookSourcePath)
    }

    private func loadSource(named name: String) throws -> BookSource {
        let json = try String(contentsOfFile: testBookSourcePath, encoding: .utf8)
        let sources = try JSONDecoder().decode([BookSource].self, from: Data(json.utf8))
        return try #require(sources.first(where: { $0.bookSourceName == name }))
    }

    private actor ProgressiveTOCGate {
        private var continuation: CheckedContinuation<Void, Never>?

        func wait() async {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
            }
        }

        func release() {
            continuation?.resume()
            continuation = nil
        }
    }

    private final class ProgressiveTOCFetcher: BookSourceFetching {
        let source: BookSource
        let firstPageChapters: [OnlineChapterRef]
        let finalPackage: TOCPackage
        let gate = ProgressiveTOCGate()

        init(source: BookSource, firstPageChapters: [OnlineChapterRef], finalPackage: TOCPackage) {
            self.source = source
            self.firstPageChapters = firstPageChapters
            self.finalPackage = finalPackage
        }

        func fetchBookInfoPackage(
            url: String,
            source: BookSource,
            runtimeVariables: [String: String]?,
            knownBook: OnlineBook?
        ) async throws -> BookInfoPackage {
            throw NSError(domain: "ProgressiveTOCFetcher", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "fetchBookInfoPackage should not be called in this test"
            ])
        }

        func fetchTOCPackage(
            tocUrl: String,
            source: BookSource,
            runtimeVariables: [String: String]?,
            onFirstPageReady: (([OnlineChapterRef]) -> Void)?,
            forceRefresh: Bool
        ) async throws -> TOCPackage {
            #expect(source.id == self.source.id)
            #expect(tocUrl == finalPackage.tocURL)
            onFirstPageReady?(firstPageChapters)
            await gate.wait()
            return finalPackage
        }

        func isChapterCached(
            bookId: UUID,
            chapterIndex: Int,
            expectedSourceURL: String?,
            expectedTOCTitle: String?
        ) -> Bool {
            false
        }

        func clearChapterCache(bookId: UUID, chapterIndex: Int) {}

        func clearAllChapterCache(bookId: UUID) {}

        func search(query: String, in source: BookSource) async throws -> [OnlineBook] { [] }

        func loadChapterPackageSync(
            bookId: UUID,
            chapterIndex: Int,
            expectedSourceURL: String?,
            expectedTOCTitle: String?
        ) -> ChapterPackage? {
            nil
        }

        func loadNormalizedChapterHTMLSync(
            bookId: UUID,
            chapterIndex: Int,
            expectedSourceURL: String?,
            expectedTOCTitle: String?
        ) -> String? {
            nil
        }
    }

    private final class StubPaginatedURLProtocol: URLProtocol {
        struct Stub {
            var htmlByURL: [String: String] = [:]
            var blockingURL: String?
            var blockSemaphore = DispatchSemaphore(value: 0)
        }

        /// Read by URLSession's loading thread, written by the test.
        static let stub = Locked(Stub())

        static func reset() {
            stub.withLock { $0 = Stub() }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url?.absoluteString,
                  let responseURL = request.url else {
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            let (html, blocking) = Self.stub.withLock { stub in
                (stub.htmlByURL[url], url == stub.blockingURL ? stub.blockSemaphore : nil)
            }
            guard let html else {
                client?.urlProtocolDidFinishLoading(self)
                return
            }

            blocking?.wait()

            let response = HTTPURLResponse(
                url: responseURL,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "text/html; charset=utf-8"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(html.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private struct HundredChapters: BookContentProvider {
        var totalChapters: Int { 100 }
        func chapterTitle(at index: Int) -> String { "c\(index)" }
        func contentForChapter(index: Int) async throws -> ChapterContentPayload {
            ChapterContentPayload(index: index, title: chapterTitle(at: index), plainText: "", body: .html("<p>c</p>"), sourceHref: nil)
        }
    }

    private func fetchFirstChapter(sourceName: String, keyword: String, expectedTitle: String) async throws
        -> ChapterPackage
    {
        let source = try loadSource(named: sourceName)
        let books = try await BookSourceFetcher.shared.search(query: keyword, in: source)
        let exactMatch = books.first(where: { $0.name == expectedTitle })
        let partialMatch = books.first(where: { $0.name.contains(expectedTitle) })
        let book = try #require(exactMatch ?? partialMatch)
        let info = try await BookSourceFetcher.shared.fetchBookInfo(
            url: book.bookUrl,
            source: source,
            runtimeVariables: book.runtimeVariables
        )
        let tocUrl = info.tocUrl.isEmpty ? book.bookUrl : info.tocUrl
        let chapters = try await BookSourceFetcher.shared.fetchTOC(
            tocUrl: tocUrl,
            source: source,
            runtimeVariables: info.runtimeVariables
        )
        let first = try #require(chapters.first)
        return try await BookSourceFetcher.shared.fetchChapterPackage(
            ref: first,
            bookId: UUID(),
            source: source,
            chapterReferer: tocUrl
        )
    }

    @Test func readerLocatorRoundTripsAndSupportsLegacyKeys() throws {
        let locator = ReaderLocator(
            spineHref: "Text/chapter-3.xhtml",
            chapterIndex: 2,
            pageInChapter: 4,
            totalPagesInChapter: 9,
            globalPage: 18,
            progression: 0.42,
            generationId: 7,
            title: "第三章",
            chapterProgression: 0.5,
            totalProgression: 0.42,
            locatorJSON: "{\"href\":\"Text/chapter-3.xhtml\"}",
            cssSelector: "#p-12",
            partialCFI: "/4/2[p12]",
            domRangeJSON: "{\"start\":12}",
            highlightedText: "測試段落",
            timestamp: Date(timeIntervalSince1970: 1_700_000_000)
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(locator)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(ReaderLocator.self, from: data)

        #expect(decoded == locator)

        let legacyJSON = """
        {
          "href": "Text/legacy.xhtml",
          "position": 3,
          "spineIndex": 1
        }
        """
        let legacy = try decoder.decode(ReaderLocator.self, from: Data(legacyJSON.utf8))
        #expect(legacy.spineHref == "Text/legacy.xhtml")
        #expect(legacy.chapterIndex == 1)
        #expect(legacy.pageInChapter == 3)
        #expect(legacy.totalPagesInChapter == 1)
    }

    @Test(.enabled(if: bookSourceFixtureExists, "Needs 书源(856)-已测试并去重.json in iCloud Drive"))
    func suduguSourceCanFetchFirstChapterEndToEnd() async throws {
        let package = try await fetchFirstChapter(
            sourceName: "速读谷",
            keyword: "斗罗大陆",
            expectedTitle: "斗罗大陆"
        )
        #expect(!package.content.isEmpty)
        #expect(package.content.contains("巴蜀"))
    }

    @Test(.enabled(if: bookSourceFixtureExists, "Needs 书源(856)-已测试并去重.json in iCloud Drive"))
    func sixtyNineBookBarCanFetchFirstChapterEndToEnd() async throws {
        let package = try await fetchFirstChapter(
            sourceName: "69书吧👌",
            keyword: "斗罗大陆",
            expectedTitle: "斗罗大陆"
        )
        #expect(!package.content.isEmpty)
    }

    @Test(.enabled(if: bookSourceFixtureExists, "Needs 书源(856)-已测试并去重.json in iCloud Drive"))
    func aiKanShuBaCanFetchFirstChapterEndToEnd() async throws {
        let package = try await fetchFirstChapter(
            sourceName: "爱看书吧",
            keyword: "斗罗大陆",
            expectedTitle: "斗罗大陆"
        )
        #expect(!package.content.isEmpty)
    }

    @Test(.enabled(if: bookSourceFixtureExists, "Needs 书源(856)-已测试并去重.json in iCloud Drive"))
    func tuJiuSanCanFetchFirstChapterEndToEnd() async throws {
        let package = try await fetchFirstChapter(
            sourceName: "兔九三🐰",
            keyword: "斗罗大陆",
            expectedTitle: "斗罗大陆"
        )
        #expect(!package.content.isEmpty)
    }

    @Test func charOffsetStoreRoundTrips() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CharOffsetStoreTest-\(UUID().uuidString)")
        let store = CharOffsetStore(directoryURL: dir)
        let record = CharOffsetRecord(
            bookId: "book-abc",
            spineIndex: 3,
            charOffset: 1024,
            timestamp: Date(timeIntervalSince1970: 1_700_000_000)
        )
        store.save(record)
        store.flushSync()

        let loaded = store.load(bookId: "book-abc")
        #expect(loaded?.spineIndex == 3)
        #expect(loaded?.charOffset == 1024)
    }

    @Test func charOffsetStoreReturnsNilForUnknownBook() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CharOffsetStoreTest-\(UUID().uuidString)")
        let store = CharOffsetStore(directoryURL: dir)
        #expect(store.load(bookId: "unknown") == nil)
    }

    @Test func charOffsetStoreSupportsBookIdWithSlashes() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CharOffsetStoreTest-\(UUID().uuidString)")
        let store = CharOffsetStore(directoryURL: dir)
        let record = CharOffsetRecord(
            bookId: "/var/mobile/Documents/book.epub",
            spineIndex: 1,
            charOffset: 42,
            timestamp: Date(timeIntervalSince1970: 1_700_000_100)
        )
        store.save(record)
        store.flushSync()
        let loaded = store.load(bookId: record.bookId)
        #expect(loaded == record)
    }

    @Test func readerRestoreResolverReturnsNilWhenPositionUnavailable() {
        let resolvedPage = ReaderProgressRestoreResolver.resolvePage(
            chapterIndex: 0,
            charOffset: 14_000_000
        ) { _ in
            nil
        }

        #expect(resolvedPage == nil)
    }

    @Test func readerRestoreResolverAcceptsResolvedFirstPage() {
        let resolvedPage = ReaderProgressRestoreResolver.resolvePage(
            chapterIndex: 0,
            charOffset: 120
        ) { _ in
            0
        }

        #expect(resolvedPage == 0)
    }

    @Test func readerProgressSyncPolicySkipsStartupOverwriteWhenEngineNotReady() {
        let shouldPersist = ReaderProgressSyncPolicy.shouldPersistOnPageChanged(
            isCoreTextReady: true,
            totalPages: 0,
            isRestoringPosition: false
        )
        #expect(shouldPersist == false)
    }

    @Test func readerProgressSyncPolicyAllowsPersistAfterReady() {
        let shouldPersist = ReaderProgressSyncPolicy.shouldPersistOnPageChanged(
            isCoreTextReady: true,
            totalPages: 4206,
            isRestoringPosition: false
        )
        #expect(shouldPersist == true)
    }

    /// `BrowserLayoutPageEngine.totalProgress` reads `BookReadingProgress`: a spine past the
    /// book's end counts as its last chapter.
    @Test @MainActor func readingProgressClampsOutOfRangeSpine() {
        let progress = BookReadingProgress(resource: OnlineBrowserLayoutResourceAdapter(
            provider: HundredChapters(),
            rules: { _ in [] }
        ))
        progress.start(bookID: UUID().uuidString)

        let fraction = progress.fraction(forSpine: 999, charOffset: 0, characterCount: nil)
        #expect(abs(fraction - 0.99) < 0.0001)
    }

    @Test func addBookImportGuardRejectsStaleSessionResult() {
        let active = UUID()
        let stale = UUID()
        let accepted = AddBookImportGuard.shouldApplyResult(
            activeSessionID: active,
            resultSessionID: stale,
            isCancelled: false
        )
        #expect(accepted == false)
    }

    @Test func addBookImportGuardRejectsCancelledResult() {
        let session = UUID()
        let accepted = AddBookImportGuard.shouldApplyResult(
            activeSessionID: session,
            resultSessionID: session,
            isCancelled: true
        )
        #expect(accepted == false)
    }

    @Test func addBookImportGuardAcceptsMatchingActiveResult() {
        let session = UUID()
        let accepted = AddBookImportGuard.shouldApplyResult(
            activeSessionID: session,
            resultSessionID: session,
            isCancelled: false
        )
        #expect(accepted == true)
    }

    @Test(.enabled(if: bookSourceFixtureExists, "Needs 书源(856)-已测试并去重.json in iCloud Drive"))
    @MainActor func refreshOnlineBookMetadataRepairsLegacyShelfEntry() async throws {
        let source = try loadSource(named: "速读谷")
        let previousSources = BookSourceStore.shared.sources
        BookSourceStore.shared.replaceSources([source])
        defer {
            BookSourceStore.shared.replaceSources(previousSources)
        }

        let books = try await BookSourceFetcher.shared.search(query: "斗罗大陆", in: source)
        let exactMatch = books.first(where: { $0.name == "斗罗大陆" })
        let partialMatch = books.first(where: { $0.name.contains("斗罗大陆") })
        let book = try #require(exactMatch ?? partialMatch)

        let store = BookStore()
        let stale = store.addOnlineBook(
            name: book.name,
            author: book.author,
            sourceId: source.id,
            bookInfoURL: book.bookUrl,
            tocURL: nil,
            runtimeVariables: nil,
            chapters: []
        )
        defer {
            store.delete(bookId: stale.id)
        }

        let refreshed = try await store.refreshOnlineBookMetadata(
            bookId: stale.id,
            forceInfoRefresh: true
        )
        #expect(!(refreshed.tocURL ?? "").isEmpty)
        #expect((refreshed.onlineChapters?.isEmpty ?? true) == false)

        let current = try #require(store.books.first(where: { $0.id == stale.id }))
        let package = try await ChapterFetchManager.shared.fetchChapter(
            book: current,
            chapterIndex: 0,
            priority: .jump,
            store: store
        )
        #expect(!package.content.isEmpty)
        BookSourceFetcher.shared.clearAllChapterCache(bookId: stale.id)
    }

    @Test @MainActor func refreshOnlineBookMetadataPersistsFirstTOCPageBeforeFullFetchCompletes() async throws {
        let source = BookSource(bookSourceUrl: "https://example.com", bookSourceName: "測試書源")
        let previousSources = BookSourceStore.shared.sources
        BookSourceStore.shared.replaceSources([source])
        defer {
            BookSourceStore.shared.replaceSources(previousSources)
        }

        let store = BookStore()
        let stale = store.addOnlineBook(
            name: "測試書",
            author: "作者",
            sourceId: source.id,
            bookInfoURL: "https://example.com/book",
            tocURL: "https://example.com/toc",
            runtimeVariables: nil,
            chapters: []
        )
        defer {
            store.delete(bookId: stale.id)
        }

        let firstPage = [
            OnlineChapterRef(index: 0, title: "第 1 章", url: "https://example.com/c1"),
            OnlineChapterRef(index: 1, title: "第 2 章", url: "https://example.com/c2"),
        ]
        let fullTOC = firstPage + [
            OnlineChapterRef(index: 2, title: "第 3 章", url: "https://example.com/c3")
        ]
        let fetcher = ProgressiveTOCFetcher(
            source: source,
            firstPageChapters: firstPage,
            finalPackage: TOCPackage(
                sourceId: source.id,
                sourceName: source.bookSourceName,
                tocURL: "https://example.com/toc",
                runtimeVariables: ["token": "final"],
                chapters: fullTOC,
                rawHTMLFilename: nil,
                savedAt: Date()
            )
        )

        let refreshTask = Task {
            try await store.refreshOnlineBookMetadata(
                bookId: stale.id,
                forceInfoRefresh: false,
                bookSourceFetcher: fetcher
            )
        }

        var intermediate: ReadingBook?
        for _ in 0..<100 {
            if let current = store.readingBook(id: stale.id),
               current.onlineChapters?.count == firstPage.count {
                intermediate = current
                break
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        let repairedEarly = try #require(intermediate)
        #expect(repairedEarly.onlineChapters?.map { $0.title } == firstPage.map { $0.title })

        await fetcher.gate.release()
        let refreshed = try await refreshTask.value
        #expect(refreshed.onlineChapters?.map { $0.title } == fullTOC.map { $0.title })
        #expect(refreshed.runtimeVariables?["token"] == "final")
    }

    @Test func fetchWebContentProgressivelyPublishesFirstPageBeforeNextPageCompletes() async throws {
        StubPaginatedURLProtocol.reset()
        let firstURL = "https://example.com/chapter-1"
        let secondURL = "https://example.com/chapter-1?page=2"
        let firstText = String(repeating: "第一頁內容", count: 80)
        let secondText = String(repeating: "第二頁內容", count: 80)

        StubPaginatedURLProtocol.stub.withLock {
            $0.htmlByURL = [
                firstURL: """
                <html><body><article><p>\(firstText)</p><a href="\(secondURL)">下一頁</a></article></body></html>
                """,
                secondURL: """
                <html><body><article><p>\(secondText)</p></article></body></html>
                """
            ]
            $0.blockingURL = secondURL
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubPaginatedURLProtocol.self]
        let session = URLSession(configuration: config)
        let webFetcher = WebFetcher(session: session)
        let fetcher = BookSourceFetcher(webFetcher: webFetcher)

        // Written by the fetch task, read by the polling loop: shared across tasks, so locked.
        let published = Locked<String?>(nil)
        let task = Task {
            try await fetcher.fetchWebContent(
                url: firstURL,
                referer: nil,
                onFirstPageReady: { partial in
                    published.withLock { $0 = partial }
                }
            )
        }

        for _ in 0..<100 {
            if published.withLock({ $0 })?.contains("第一頁內容") == true {
                break
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        let firstPageContent = published.withLock { $0 }
        #expect(firstPageContent?.contains("第一頁內容") == true)
        #expect(firstPageContent?.contains("第二頁內容") != true)

        StubPaginatedURLProtocol.stub.withLock { $0.blockSemaphore }.signal()
        let finalContent = try await task.value
        #expect(finalContent.contains("第一頁內容"))
        #expect(finalContent.contains("第二頁內容"))
    }

    @Test func onlineInitialChapterResolverPrefersRestoreTargetAndProgress() {
        let explicit = OnlineInitialChapterResolver.preferredInitialChapter(
            chapterCount: 3000,
            savedPositionSnapshot: 0,
            restoreTargetChapter: 100
        )
        #expect(explicit == 100)

        let fromProgress = OnlineInitialChapterResolver.preferredInitialChapter(
            chapterCount: 3000,
            savedPositionSnapshot: 100.0 / 2999.0,
            restoreTargetChapter: nil
        )
        #expect(fromProgress == 100)

        let clamped = OnlineInitialChapterResolver.preferredInitialChapter(
            chapterCount: 10,
            savedPositionSnapshot: 2.0,
            restoreTargetChapter: 99
        )
        #expect(clamped == 9)
    }
}
