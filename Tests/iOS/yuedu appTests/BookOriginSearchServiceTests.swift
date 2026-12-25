import Combine
import Foundation
import Testing
@testable import yuedu_app

/// Characterization tests (unified library, Phase 0a) for the 換源 / 封面搜索 fan-out.
///
/// Side effect: every answered search records a success in `SourceHealthStore.shared`
/// for the fake source ids. They never appear in a real source list.
@MainActor
@Suite("Book origin search (characterization)", .serialized)
struct BookOriginSearchServiceTests {
    @Test("換源 keeps every result with the book's name, whatever its author")
    func changeSourceComparesTheNameOnly() async {
        // Legado's ChangeBookSourceViewModel: `fName == name && (!checkAuthor || …)`, and
        // 校验作者 is off by default. Comparing the author always hid sources that write it
        // differently.
        let source = makeSource("name-only")
        let fetcher = ScriptedOriginFetcher([
            source.bookSourceUrl: .success([
                book("三體", "劉慈欣", in: source, path: "match"),
                book("三體", "作者：劉慈欣", in: source, path: "labelled-author"),
                book("三体", "", in: source, path: "no-author"),
                book("三體II", "劉慈欣", in: source, path: "sequel"),
            ]),
        ])
        var origins: [BookOrigin] = []

        await BookOriginSearchService.stream(
            title: "三體", author: "劉慈欣", sources: [source], concurrency: 1, fetcher: fetcher,
            onBatch: { origins.append(contentsOf: $0) }
        )

        #expect(Set(origins.map(\.bookUrl)) == [
            "\(source.bookSourceUrl)/match/三體",
            "\(source.bookSourceUrl)/labelled-author/三體",
            "\(source.bookSourceUrl)/no-author/三体",
        ])
    }

    @Test("under a name the reader typed, a longer name that contains it counts too (feedback #258)")
    func typedNameMatchesAPart() async {
        let source = makeSource("typed-name")
        let fetcher = ScriptedOriginFetcher([
            source.bookSourceUrl: .success([
                book("海賊王", "尾田", in: source, path: "same"),
                book("海贼王（全彩版）", "尾田", in: source, path: "longer"),
                book("海賊", "尾田", in: source, path: "shorter"),
            ]),
        ])
        var origins: [BookOrigin] = []
        await BookOriginSearchService.stream(
            title: "海賊王", author: "", sources: [source], concurrency: 1, fetcher: fetcher,
            matchesPartOfTitle: true, onBatch: { origins.append(contentsOf: $0) }
        )
        #expect(origins.map(\.bookName) == ["海賊王", "海贼王（全彩版）"])
    }

    @Test("搜尋書名 changes what is asked, not the book: its cached list stays its own (feedback #258)")
    func editedTitleLeavesTheBookAlone() async throws {
        let source = makeSource("edited-title")
        let fetcher = ScriptedOriginFetcher([
            source.bookSourceUrl: .success([book("海賊王（全彩版）", "尾田", in: source, path: "longer")]),
        ])
        let search = ChangeSourceSearch(fetcher: fetcher)
        let bookID = UUID()
        let target = ChangeSourceTarget(title: "航海王", author: "尾田", bookId: bookID)
        search.start(target, sources: [source])
        try await finished(search)
        #expect(search.origins.isEmpty)

        search.search(title: "海賊王")
        try await finished(search)
        #expect(search.origins.count == 1)
        #expect(search.otherName(of: try #require(search.origins.first)) == "海賊王（全彩版）")
        #expect(search.target?.title == "航海王")
        #expect(ChangeSourceCache.shared.entry(for: bookID)?.origins.isEmpty ?? true)

        // The sheet opened again keeps what was found; the book's own name goes back.
        search.start(target, sources: [source])
        #expect(search.origins.count == 1)
        search.search(title: "")
        try await finished(search)
        #expect(search.searchTitle == "航海王")
        #expect(search.origins.isEmpty)
    }

    @Test("自動換源 takes nothing another name found, even under exactly that name")
    func automaticSwitchKeepsToTheBook() async throws {
        let source = makeSource("auto-switch")
        let fetcher = ScriptedOriginFetcher([
            source.bookSourceUrl: .success([book("神鵰俠侶", "金庸", in: source, path: "other")]),
        ])
        let search = ChangeSourceSearch(fetcher: fetcher)
        search.start(ChangeSourceTarget(title: "射鵰英雄傳", author: "金庸", bookId: UUID()), sources: [source])
        try await finished(search)
        search.search(title: "神鵰俠侶")
        try await finished(search)
        #expect(search.origins.count == 1)

        #expect(await search.firstLoadable(kind: .text) == nil)
        #expect(search.searchTitle == "射鵰英雄傳")
        #expect(search.origins.isEmpty)
        #expect(search.failedKeys.isEmpty, "its 目錄 was never asked for")
    }

    @Test("自動換源 after another name was searched compares the author, whatever the cached list held")
    func automaticSwitchComparesTheAuthor() async throws {
        let source = makeSource("auto-author")
        let fetcher = ScriptedOriginFetcher([
            source.bookSourceUrl: .success([book("射鵰英雄傳", "別的作者", in: source, path: "namesake")]),
        ])
        let checksAuthor = GlobalSettings.shared.changeSourceCheckAuthor
        GlobalSettings.shared.changeSourceCheckAuthor = false
        defer { GlobalSettings.shared.changeSourceCheckAuthor = checksAuthor }
        let search = ChangeSourceSearch(fetcher: fetcher)
        search.start(ChangeSourceTarget(title: "射鵰英雄傳", author: "金庸", bookId: UUID()), sources: [source])
        try await finished(search)
        #expect(search.origins.count == 1, "the name alone is enough for a list to pick from")
        search.search(title: "射鵰")
        try await finished(search)

        #expect(await search.firstLoadable(kind: .text) == nil)
        #expect(search.origins.isEmpty)
    }

    @Test("自動換源 cancelled while a 目錄 downloads does not mark its source as failed")
    func cancelledSwitchMarksNothing() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CancelledSwitch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = makeSource("cancelled-switch")
        let store = BookSourceStore(directory: directory)
        store.replaceSourcesAndSave([source])
        let fetcher = ScriptedOriginFetcher([
            source.bookSourceUrl: .success([book("射鵰英雄傳", "金庸", in: source)]),
        ], tocWaitsUntilCancelled: true)
        let settings = GlobalSettings.shared
        let loadsInfo = settings.changeSourceLoadInfo, loadsToc = settings.changeSourceLoadToc
        let loadsWordCount = settings.changeSourceLoadWordCount
        // Only the switch itself asks for the 目錄.
        settings.changeSourceLoadInfo = false
        settings.changeSourceLoadToc = false
        settings.changeSourceLoadWordCount = false
        defer {
            settings.changeSourceLoadInfo = loadsInfo
            settings.changeSourceLoadToc = loadsToc
            settings.changeSourceLoadWordCount = loadsWordCount
        }
        let search = ChangeSourceSearch(fetcher: fetcher, sourceStore: store)
        search.start(ChangeSourceTarget(title: "射鵰英雄傳", author: "金庸", bookId: UUID()), sources: [source])
        try await finished(search)
        #expect(search.origins.count == 1)

        let attempt = Task { await search.firstLoadable(kind: .text) }
        for await _ in fetcher.tocStarted { break }
        attempt.cancel()
        #expect(await attempt.value == nil)
        #expect(search.failedKeys.isEmpty)
        store.waitForQueuedWrites()
    }

    private func finished(_ search: ChangeSourceSearch) async throws {
        for await searching in search.$isSearching.values where !searching { return }
    }

    @Test("with the author compared, only the same book is kept: same title, compatible author")
    func keepsOnlyTheSameBook() async {
        let source = makeSource("same-book")
        let fetcher = ScriptedOriginFetcher([
            source.bookSourceUrl: .success([
                book("三體", "劉慈欣", in: source, path: "match"),
                book("三體", "", in: source, path: "no-author"),
                book("三體II", "劉慈欣", in: source, path: "sequel"),
                book("三體", "王晉康", in: source, path: "other-author"),
            ]),
        ])

        let origins = await collect(title: "三體", author: "劉慈欣", sources: [source], fetcher: fetcher)

        #expect(Set(origins.map(\.bookUrl)) == [
            "\(source.bookSourceUrl)/match/三體",
            "\(source.bookSourceUrl)/no-author/三體",
        ])
    }

    @Test("a Simplified or punctuated title of the same book is kept (4d)")
    func keepsFoldedTitles() async {
        let source = makeSource("folded")
        let fetcher = ScriptedOriginFetcher([
            source.bookSourceUrl: .success([
                book("三体", "刘慈欣", in: source, path: "simplified"),
                book("三體！", "", in: source, path: "punctuated"),
                book("三体", "王晉康", in: source, path: "other-author"),
                book("三体II", "刘慈欣", in: source, path: "sequel"),
            ]),
        ])

        let origins = await collect(title: "三體", author: "劉慈欣", sources: [source], fetcher: fetcher)

        #expect(Set(origins.map(\.bookUrl)) == [
            "\(source.bookSourceUrl)/simplified/三体",
            "\(source.bookSourceUrl)/punctuated/三體！",
        ])
    }

    @Test("the parser's same-book filter never runs on the main thread")
    func earlyFilterRunsOffTheMainThread() async {
        // Since 4d it folds every parsed item with `WorkMatchKey` (ICU, ≈85 µs a book): on the
        // main actor a 400-source 換源 would stall the reader.
        let source = makeSource("early-filter-thread")
        let fetcher = ScriptedOriginFetcher([
            source.bookSourceUrl: .success([
                book("三体", "刘慈欣", in: source, path: "1"),
                book("球狀閃電", "劉慈欣", in: source, path: "2"),
            ]),
        ])

        _ = await collect(title: "三體", author: "劉慈欣", sources: [source], fetcher: fetcher)

        #expect(fetcher.filterThreads.count == 2)
        #expect(!fetcher.filterThreads.contains(true), "the early filter ran on the main thread")
    }

    @Test("a repeated source and URL is kept once, and the excluded origin is dropped")
    func deduplicatesAndExcludes() async {
        let source = makeSource("dedup")
        let repeated = book("三體", "劉慈欣", in: source, path: "repeated")
        let current = book("三體", "劉慈欣", in: source, path: "current")
        let fetcher = ScriptedOriginFetcher([
            source.bookSourceUrl: .success([repeated, repeated, current]),
        ])

        let origins = await collect(
            title: "三體", author: "劉慈欣", sources: [source], fetcher: fetcher,
            excludingOriginKey: ChangeSourceCache.originKey(sourceId: source.id, bookUrl: current.bookUrl)
        )

        #expect(origins.map(\.bookUrl) == [repeated.bookUrl])
    }

    @Test("the source filter decides which sources are queried")
    func sourceFilterSkipsSources() async {
        let kept = makeSource("filter-kept")
        let skipped = makeSource("filter-skipped")
        let fetcher = ScriptedOriginFetcher([
            kept.bookSourceUrl: .success([book("三體", "劉慈欣", in: kept)]),
            skipped.bookSourceUrl: .success([book("三體", "劉慈欣", in: skipped)]),
        ])

        let origins = await collect(
            title: "三體", author: "劉慈欣", sources: [kept, skipped], fetcher: fetcher,
            sourceFilter: { $0.id == kept.id }
        )

        #expect(origins.map(\.sourceId) == [kept.id])
        #expect(fetcher.queriedSourceURLs == [kept.bookSourceUrl])
    }

    @Test("once shouldStop is true, no further source is started")
    func shouldStopEndsTheFanOut() async {
        let sources = (1...3).map { makeSource("stop-\($0)") }
        var script: [String: Result<[OnlineBook], Error>] = [:]
        for source in sources {
            script[source.bookSourceUrl] = .success([book("三體", "劉慈欣", in: source)])
        }
        let fetcher = ScriptedOriginFetcher(script)
        var batches: [[BookOrigin]] = []

        // One source at a time, so the order of answers is the order of sources.
        await BookOriginSearchService.stream(
            title: "三體", author: "劉慈欣", sources: sources, concurrency: 1, fetcher: fetcher,
            shouldStop: { $0 >= 2 },
            onBatch: { batches.append($0) }
        )

        #expect(batches.map(\.count) == [1, 1])
        #expect(fetcher.queriedSourceURLs == sources.prefix(2).map(\.bookSourceUrl))
    }

    @Test("the outcome says whether every source was asked or the fan-out stopped early")
    func outcomeTellsCompleteFromStopped() async {
        let sources = (1...3).map { makeSource("outcome-\($0)") }
        var script: [String: Result<[OnlineBook], Error>] = [:]
        for source in sources {
            script[source.bookSourceUrl] = .success([book("三體", "劉慈欣", in: source)])
        }

        let stopped = await BookOriginSearchService.stream(
            title: "三體", author: "劉慈欣", sources: sources, concurrency: 1,
            fetcher: ScriptedOriginFetcher(script),
            shouldStop: { $0 >= 1 },
            onBatch: { _ in }
        )
        let completed = await BookOriginSearchService.stream(
            title: "三體", author: "劉慈欣", sources: sources, concurrency: 1,
            fetcher: ScriptedOriginFetcher(script),
            onBatch: { _ in }
        )

        #expect(stopped == .stopped)
        #expect(completed == .completed)
    }

    @Test("each source with matches is delivered as one batch")
    func oneBatchPerSource() async {
        let a = makeSource("batch-a")
        let b = makeSource("batch-b")
        let empty = makeSource("batch-empty")
        let fetcher = ScriptedOriginFetcher([
            a.bookSourceUrl: .success([
                book("三體", "劉慈欣", in: a, path: "1"),
                book("三體", "劉慈欣", in: a, path: "2"),
            ]),
            b.bookSourceUrl: .success([book("三體", "劉慈欣", in: b)]),
            empty.bookSourceUrl: .success([book("球狀閃電", "劉慈欣", in: empty)]),
        ])
        var batches: [[BookOrigin]] = []

        await BookOriginSearchService.stream(
            title: "三體", author: "劉慈欣", sources: [a, b, empty], concurrency: 1, fetcher: fetcher,
            onBatch: { batches.append($0) }
        )

        #expect(batches.map(\.count) == [2, 1])
    }

    @Test("a source that fails gives its slot to the next source, and only answers are counted")
    func failedSourceKeepsTheFanOutGoing() async {
        // Until Phase 3b a failed source's slot was dropped: with one slot, the fan-out ended
        // at the first failure and the remaining sources were never asked.
        let failing = makeSource("slot-failing")
        let answering = makeSource("slot-answering")
        let fetcher = ScriptedOriginFetcher([
            failing.bookSourceUrl: .failure(URLError(.badServerResponse)),
            answering.bookSourceUrl: .success([book("三體", "劉慈欣", in: answering)]),
        ])
        var answered = 0
        var finished = 0
        var origins: [BookOrigin] = []

        await BookOriginSearchService.stream(
            title: "三體", author: "劉慈欣", sources: [failing, answering], concurrency: 1, fetcher: fetcher,
            onSourceAnswered: { answered += 1 },
            onSourceFinished: { finished += 1 },
            onBatch: { origins.append(contentsOf: $0) }
        )

        #expect(fetcher.queriedSourceURLs == [failing.bookSourceUrl, answering.bookSourceUrl])
        #expect(origins.map(\.sourceId) == [answering.id])
        #expect(answered == 1)
        // The failed source is finished too: 換源's done/total progress counts it.
        #expect(finished == 2)
    }

    @Test("a source that throws answers nil, the same as one that times out")
    func thrownErrorLooksLikeATimeout() async {
        // The slot goes to the next source either way; since 2026-10-18 the error is logged
        // (AppLogger.network) instead of being discarded with `try?`.
        let source = makeSource("throws")
        let fetcher = ScriptedOriginFetcher([
            source.bookSourceUrl: .failure(URLError(.badServerResponse)),
        ])

        let books = await BookOriginSearchService.searchSourceWithTimeout(
            query: "三體", bookTitle: "三體", bookAuthor: "劉慈欣", matchesAuthor: true,
            source: source, bookSourceFetcher: fetcher, seconds: 5
        )

        #expect(books == nil)
    }

    @Test("a source slower than the timeout answers nil")
    func slowSourceTimesOut() async {
        let source = makeSource("slow")
        let fetcher = ScriptedOriginFetcher([:], waitsUntilCancelled: [source.bookSourceUrl])

        let books = await BookOriginSearchService.searchSourceWithTimeout(
            query: "三體", bookTitle: "三體", bookAuthor: "劉慈欣", matchesAuthor: true,
            source: source, bookSourceFetcher: fetcher, seconds: 1
        )

        #expect(books == nil)
    }

    // MARK: - Helpers

    private func collect(
        title: String,
        author: String,
        sources: [BookSource],
        fetcher: ScriptedOriginFetcher,
        excludingOriginKey: String? = nil,
        sourceFilter: ((BookSource) -> Bool)? = nil
    ) async -> [BookOrigin] {
        var origins: [BookOrigin] = []
        // With the author compared, as 封面搜索 and the metadata filler ask.
        await BookOriginSearchService.stream(
            title: title, author: author, sources: sources, concurrency: 1, fetcher: fetcher,
            excludingOriginKey: excludingOriginKey,
            sourceFilter: sourceFilter,
            matchesAuthor: true,
            onBatch: { origins.append(contentsOf: $0) }
        )
        return origins
    }

    private func makeSource(_ name: String) -> BookSource {
        var source = BookSource()
        source.bookSourceName = "Phase 0 \(name)"
        source.bookSourceUrl = "https://phase0-origin.test/\(name)"
        source.searchUrl = "https://phase0-origin.test/\(name)/search?q={{key}}"
        return source
    }

    private func book(_ name: String, _ author: String, in source: BookSource, path: String = "book") -> OnlineBook {
        OnlineBook(
            name: name,
            author: author,
            intro: "",
            coverUrl: "",
            bookUrl: "\(source.bookSourceUrl)/\(path)/\(name)",
            tocUrl: "\(source.bookSourceUrl)/\(path)/\(name)/toc",
            wordCount: "",
            lastChapter: "",
            kind: "",
            sourceId: source.id,
            sourceName: source.bookSourceName
        )
    }
}

/// Answers each source from a script keyed by `bookSourceUrl`. A source listed in
/// `waitsUntilCancelled` never answers; its task ends when the caller cancels it.
private final class ScriptedOriginFetcher: BookSourceFetching, @unchecked Sendable {
    private let script: [String: Result<[OnlineBook], Error>]
    private let waitsUntilCancelled: Set<String>
    private let lock = NSLock()
    private var queried: [String] = []

    private let tocWaitsUntilCancelled: Bool
    /// Yields when a 目錄 is asked for.
    let tocStarted: AsyncStream<Void>
    private let tocStart: AsyncStream<Void>.Continuation

    init(_ script: [String: Result<[OnlineBook], Error>], waitsUntilCancelled: Set<String> = [],
         tocWaitsUntilCancelled: Bool = false) {
        (tocStarted, tocStart) = AsyncStream.makeStream()
        self.tocWaitsUntilCancelled = tocWaitsUntilCancelled
        self.script = script
        self.waitsUntilCancelled = waitsUntilCancelled
    }

    var queriedSourceURLs: [String] {
        lock.withLock { queried }
    }

    /// For each item the early filter was asked about: whether it ran on the main thread.
    var filterThreads: [Bool] {
        lock.withLock { filtered }
    }
    private var filtered: [Bool] = []

    /// As the protocol's post-filtering default, recording the thread of each call.
    func search(
        query: String,
        in source: BookSource,
        earlyFilter: (@Sendable (_ name: String, _ author: String) -> Bool)?
    ) async throws -> [OnlineBook] {
        let books = try await search(query: query, in: source)
        guard let earlyFilter else { return books }
        return books.filter { book in
            let onMain = Self.isMainThread()
            lock.withLock { filtered.append(onMain) }
            return earlyFilter(book.name, book.author)
        }
    }

    private static func isMainThread() -> Bool { Thread.isMainThread }

    func search(query: String, in source: BookSource) async throws -> [OnlineBook] {
        lock.withLock { queried.append(source.bookSourceUrl) }
        if waitsUntilCancelled.contains(source.bookSourceUrl) {
            // Not a timing assumption: this sleep only ends by cancellation, which the
            // service's own timeout triggers.
            try await Task.sleep(nanoseconds: 600 * 1_000_000_000)
        }
        return try script[source.bookSourceUrl]?.get() ?? []
    }

    func fetchBookInfoPackage(
        url: String,
        source: BookSource,
        runtimeVariables: [String: String]?,
        knownBook: OnlineBook?
    ) async throws -> BookInfoPackage {
        throw NSError(domain: "ScriptedOriginFetcher", code: 1)
    }

    func fetchTOCPackage(
        tocUrl: String,
        source: BookSource,
        runtimeVariables: [String: String]?,
        onFirstPageReady: (([OnlineChapterRef]) -> Void)?,
        forceRefresh: Bool
    ) async throws -> TOCPackage {
        tocStart.yield()
        if tocWaitsUntilCancelled {
            // Ends by cancellation only, and then as the network does: with its own error.
            do {
                try await Task.sleep(nanoseconds: 600 * 1_000_000_000)
            } catch {
                throw URLError(.cancelled)
            }
        }
        throw NSError(domain: "ScriptedOriginFetcher", code: 2)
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
