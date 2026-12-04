import Foundation
import Testing
@testable import yuedu_app

/// The pages that listen to a `SearchAggregator` of their own (作者頁's background search,
/// 作品詳情's 尋找可用來源) do work that grows with what a publication brought, not with what the
/// search holds: every publication used to rebuild every result's book, kind and intro again
/// (3.0.2 (156) MetricKit CPU exceptions, Crashlytics d873b41c19d8c320944dfc2add1ce5ba and
/// 66898da760d3af77ceeadc4f0595fcc1, an install with 2685 sources).
///
/// Each test replays one search both ways and prints the main-thread CPU of each. The way before
/// grows with the square of the search, so the suite runs 120 sources; at 300 sources and 150
/// publications (simulator, 2026-12-04) the author's page took 74 997 ms before and 529 ms
/// after, 作品詳情's source search 41 277 ms and 1 656 ms. The source search still walks the
/// books it holds on each publication (its versions are not append-only), a lookup a book:
/// the last publication of the 120-source run, 720 books, takes 5 ms.
@Suite("Search subscribers scale with what arrived", .serialized)
@MainActor
struct SearchSubscriberScalingTests {
    /// A search as its subscribers see it: the result list of each publication, rows merged,
    /// re-sorted and snapshotted the way `SearchAggregator` publishes them.
    struct Feed {
        var sources: [UUID: BookSource] = [:]
        var publications: [[SearchBook]] = []
        var origins = 0
    }

    private static func book(_ name: String, _ author: String, _ intro: String, source: BookSource, _ item: Int) -> OnlineBook {
        OnlineBook(name: name, author: author, intro: intro, coverUrl: item % 3 == 0 ? "" : "/cover/\(item).jpg",
                   bookUrl: "\(source.bookSourceUrl)/book/\(item)", tocUrl: "", wordCount: "", lastChapter: "第\(item)章",
                   kind: "科幻", sourceId: source.id, sourceName: source.bookSourceName)
    }

    private static func intro(_ seed: Int) -> String {
        "<p>　　" + String(repeating: "這是一段來源給的簡介，第 \(seed) 種寫法。", count: 12)
            + "</p><br/><p><b>標籤:</b> 科幻</p><div class=\"more\">" + String(repeating: "更多內容。", count: 20) + "</div>"
    }

    /// Merges each source's answer as 換源's rule does (`SearchAggregator.mergeBook`, `.changeSource`)
    /// and publishes after every `every` sources.
    static func feed(sourceCount: Int, every: Int, books: (Int, BookSource) -> [OnlineBook]) async -> Feed {
        var feed = Feed()
        var rows: [SearchBook] = []
        var buckets: [String: [SearchBook]] = [:]
        for number in 0..<sourceCount {
            var source = BookSource()
            source.id = UUID()
            source.bookSourceUrl = "https://s\(number).example"
            source.bookSourceName = "來源\(number)"
            if number % 60 == 59 { source.bookSourceType = 1 }
            feed.sources[source.id] = source
            let prepared = await SearchResultPresentationBuilder.prepareBatch(books(number, source), source: source, foldsWorkKeys: true)
            for result in prepared {
                guard let keys = result.workKeys else { continue }
                let origin = result.preparedOrigin.origin
                if let row = buckets[keys.title]?.first(where: { row in row.workKeys.map { SearchBook.isLikelySameBook(keys, $0) } ?? false }) {
                    guard !row.origins.contains(where: { $0.sourceId == origin.sourceId && $0.bookUrl == origin.bookUrl }) else { continue }
                    row.append(result.preparedOrigin)
                } else {
                    let row = SearchBook(name: result.book.name, author: result.book.author, workKeys: keys,
                                         preparedOrigins: [result.preparedOrigin])
                    rows.append(row)
                    buckets[keys.title, default: []].append(row)
                }
                feed.origins += 1
            }
            guard (number + 1) % every == 0 || number == sourceCount - 1 else { continue }
            // Rows move between publications, as the aggregator's sort moves them.
            rows.sort { ($0.name.count, -$0.origins.count, $0.name) < ($1.name.count, -$1.origins.count, $1.name) }
            feed.publications.append(rows.map { $0.publicationSnapshot() })
        }
        return feed
    }

    /// An author's name searched in every source: each has some of the author's 40 works under
    /// one of the ways sources write the name, others' books whose title holds the name, an
    /// audiobook source every 60, origins without an intro, and one work whose longest intro
    /// (a late source's) says 听书 — the row's origins without an intro borrow it.
    static func authorFeed(sourceCount: Int = 120, every: Int = 2) async -> Feed {
        let names = ["劉慈欣", "刘慈欣", "劉慈欣 著", "作者：刘慈欣"]
        return await feed(sourceCount: sourceCount, every: every) { number, source in
            var books: [OnlineBook] = []
            for slot in 0..<8 {
                let work = (number * 3 + slot * 5) % 40
                let title = number % 2 == 0 ? "作品\(work)號" : "作品\(work)号"
                let text: String
                if work == 7 {
                    text = number == sourceCount * 2 / 3 ? "当前模式：听书。" + intro(number) + intro(slot) : ""
                } else {
                    text = (number + slot) % 5 == 0 ? "" : intro(number % 7 + slot)
                }
                books.append(book(title, names[(number + slot) % names.count], text, source: source, slot))
            }
            books.append(book("劉慈欣傳", "別人", intro(number), source: source, 8))
            books.append(book("劉慈欣作品集\(number % 9)", "驕傲的劉慈欣", intro(number), source: source, 9))
            books.append(book("作品\(number % 40)號", "", "", source: source, 10))
            books.append(book("另一本\(number % 25)", "別人\(number % 4)", intro(number), source: source, 11))
            return books
        }
    }

    /// `AuthorPageModel.byAuthor` as it was before this suite (3.0.2 (156)): the page's cards
    /// are held to what it made of the same publications.
    private static func byAuthorBefore(_ books: [OnlineBook], author: String, sources: [UUID: BookSource],
                                       seen: inout Set<String>) -> [CollectionEntry] {
        var added: [CollectionEntry] = []
        var modeMarkers: [UUID: [String]] = [:]
        for book in books {
            guard WorkMatchKey.authorsSame([author], [book.author]), let source = sources[book.sourceId] else { continue }
            let markers = modeMarkers[source.id] ?? CollectionEntry.storedModeMarkers(source)
            modeMarkers[source.id] = markers
            let entry = CollectionEntry.onlineBook(
                book, source: source,
                contentKind: book.inferredContentKind(sourceType: source.bookSourceType, sourceModeMarkers: markers))
            guard case .item(let record, _, _) = entry else { continue }
            let title = WorkMatchKey.title(record.title)
            guard !title.isEmpty, seen.insert("\(record.contentKind.rawValue)\u{1F}\(title)").inserted else { continue }
            added.append(entry)
        }
        return added
    }

    private static func cpuMs<T>(_ work: () -> T) -> (T, Double) {
        let start = SourcePerfTrace.threadCPU
        let value = work()
        return (value, (SourcePerfTrace.threadCPU - start) * 1000)
    }

    private static let base = AuthorShelf(books: [], audiobooks: [])

    /// The page before: every publication, every result again.
    private static func pageBefore(_ feed: Feed, author: String) -> (found: [CollectionEntry], shelves: [AuthorShelf]) {
        var seen = Set<String>(), found: [CollectionEntry] = [], shelves: [AuthorShelf] = []
        for results in feed.publications {
            let books = results.flatMap { result in result.origins.map { OnlineBook(detailOrigin: $0, in: result) } }
            let added = byAuthorBefore(books, author: author, sources: feed.sources, seen: &seen)
            if !added.isEmpty { found += added }
            shelves.append(base.adding(found))
        }
        return (found, shelves)
    }

    @Test("the author's page makes of a search what it made before, reading each origin once")
    func authorPage() async {
        let feed = await Self.authorFeed()
        let (before, beforeMs) = Self.cpuMs { Self.pageBefore(feed, author: "劉慈欣") }

        // What ships: each publication through the page's intake and its growing shelf.
        var read = 0
        let (shipped, shippedMs) = Self.cpuMs { () -> (found: [CollectionEntry], shelves: [AuthorShelf]) in
            var intake = AuthorSearchIntake(), shelf = AuthorShelfGrowth(Self.base)
            var found: [CollectionEntry] = [], shelves: [AuthorShelf] = []
            for results in feed.publications {
                let added = intake.take(results, author: "劉慈欣", sources: feed.sources)
                read += intake.lastRead
                found += added
                shelf.add(added)
                shelves.append(shelf.shelf())
            }
            return (found, shelves)
        }
        let authorOrigins = feed.publications.last?.filter { WorkMatchKey.authorsSame(["劉慈欣"], [$0.author]) }
            .reduce(0) { $0 + $1.origins.count } ?? 0
        print(String(format: "AUTHORPAGESEARCH origins=%d authorOrigins=%d read=%d publications=%d found=%d before=%.0fms after=%.0fms",
                     feed.origins, authorOrigins, read, feed.publications.count, before.found.count, beforeMs, shippedMs))
        #expect(shipped.found == before.found, "the same cards, in the order found")
        #expect(shipped.shelves == before.shelves, "the same page after every publication")
        #expect(before.found.count > 40, "the fixture has works in both kinds")
        // Each origin once, and again only the ones that borrow a row's intro when it changes.
        #expect(read >= authorOrigins && read < authorOrigins * 2)
        #expect(Set(before.found.compactMap { entry -> String? in
            guard case .item(let record, _, _) = entry, record.contentKind == .audio else { return nil }
            return record.title
        }).contains { $0.hasPrefix("作品7") }, "the row whose late intro says 听书 gave an audiobook card from an origin read before it")
    }

    /// A work's title searched in every source: each has the work under one of its spellings
    /// and authors, sequels, and others' books of the same title.
    static func workFeed(sourceCount: Int = 120, every: Int = 2) async -> Feed {
        let authors = ["劉慈欣", "刘慈欣", "", "劉慈欣 著"]
        return await feed(sourceCount: sourceCount, every: every) { number, source in
            [
                book(number % 2 == 0 ? "三體" : "三体", authors[number % authors.count], intro(number % 7), source: source, 0),
                book("三體2：黑暗森林", "劉慈欣", intro(number % 5), source: source, 1),
                book("三體", "同名的別人", intro(number % 3), source: source, 2),
                book("三體全集", "劉慈欣", number % 4 == 0 ? "" : intro(number % 6), source: source, 3),
                book("三體X", "寶樹", intro(number), source: source, 4),
                book("三體", authors[(number + 1) % authors.count], "", source: source, 5),
            ]
        }
    }

    @Test("作品詳情's source search finds what it found before")
    func workSources() async throws {
        let feed = await Self.workFeed()
        var own = BookSource()
        own.id = UUID()
        own.bookSourceUrl = "https://own.example"
        let work = try #require(WorkDetailRoute(.onlineBook(Self.book("三體", "劉慈欣", "", source: own, 0), source: own)))
        // Before: every publication read on its own (`WorkSourceFinder.matches`, no memo).
        let (before, beforeMs) = Self.cpuMs { () -> [[WorkDetailRoute]] in
            feed.publications.flatMap { results in
                [WorkSourceFinder.matches(of: work, in: results, sources: feed.sources),
                 WorkSourceFinder.matches(of: work, in: results, sources: feed.sources, kind: .audio)]
            }
        }
        // What ships: the finder's reading, one memo for the search.
        var lastMs = 0.0
        let (found, ms) = Self.cpuMs { () -> [[WorkDetailRoute]] in
            var memo = WorkOffers.Memo()
            return feed.publications.flatMap { results in
                let (read, readMs) = Self.cpuMs {
                    let books = results.flatMap { result in result.origins.indices.map { OnlineBook(detailOriginAt: $0, in: result) } }
                    return [WorkOffers.books(of: work, in: books, sources: feed.sources, memo: &memo),
                            WorkOffers.books(of: work, in: books, sources: feed.sources, kind: .audio, memo: &memo)]
                }
                lastMs = readMs
                return read
            }
        }
        print(String(format: "WORKSOURCESEARCH origins=%d publications=%d found=%d otherForm=%d before=%.0fms after=%.0fms lastPublication=%.1fms",
                     feed.origins, feed.publications.count, found[found.count - 2].count, found[found.count - 1].count, beforeMs, ms, lastMs))
        #expect(found == before, "the same versions and other forms after every publication")
        #expect(found[found.count - 2].count > 100)
    }

    // MARK: The pages themselves, on a search that runs

    /// A source whose search answers from `SearchResultCache.shared`, without the network
    /// (`SearchFirstResultSpanTests`).
    private static func cachedSource(_ name: String) -> BookSource {
        var source = BookSource()
        source.bookSourceName = "Subscribers \(name)"
        source.bookSourceUrl = "https://subscribers.test/\(name)"
        source.searchUrl = "https://subscribers.test/\(name)/search?q={{key}}"
        source.ruleSearch.bookList = ".item"
        source.ruleSearch.name = ".title"
        source.ruleSearch.author = ".author"
        source.ruleSearch.bookUrl = "a@href"
        return source
    }

    private static func withCachedAnswers(_ answers: [(source: BookSource, books: [OnlineBook])], query: String,
                                          _ body: () async throws -> Void) async throws {
        let settings = GlobalSettings.shared
        let savedCacheDays = settings.searchCacheDays
        settings.searchCacheDays = 1
        let cache = SearchResultCache.shared
        for answer in answers { cache.store(books: answer.books, query: query, source: answer.source, days: 1) }
        cache.waitForPendingWritesForTesting()
        defer {
            for answer in answers { cache.clear(query: query, source: answer.source) }
            settings.searchCacheDays = savedCacheDays
        }
        try await body()
    }

    private static func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        Issue.record("Timed out waiting for the search")
    }

    private static func titles(_ entries: [CollectionEntry]) -> Set<String> {
        Set(entries.compactMap { entry in
            guard case .item(let record, _, _) = entry else { return nil }
            return record.title
        })
    }

    @Test("the author's page takes its background search's books and ends its search")
    func authorPageOnASearch() async throws {
        let first = Self.cachedSource("author-a"), second = Self.cachedSource("author-b")
        try await Self.withCachedAnswers([
            (first, [Self.book("球狀閃電", "劉慈欣", Self.intro(1), source: first, 0),
                     Self.book("劉慈欣傳", "別人", "", source: first, 1)]),
            (second, [Self.book("三體", "刘慈欣", "", source: second, 0),
                      Self.book("球状闪电", "劉慈欣 著", "", source: second, 1)]),
        ], query: "劉慈欣") {
            let model = AuthorPageModel(readDevice: { _, _ in AuthorShelf(books: [], audiobooks: []) }, readSource: { _ in [] },
                                        enabledSources: { [first, second] })
            await model.load(AuthorPageRequest(name: "劉慈欣", context: .device), store: BookStore())
            #expect(model.isSearching)
            try await Self.waitUntil { !model.isSearching }
            guard case .loaded(let shelf) = model.state else {
                Issue.record("expected a loaded page, got \(model.state)")
                return
            }
            #expect(Self.titles(shelf.books).count == 2 && shelf.books.count == 2, "\(Self.titles(shelf.books))")
            #expect(Self.titles(shelf.books).isSubset(of: ["球狀閃電", "球状闪电", "三體"]) && Self.titles(shelf.books).contains("三體"))
        }
    }

    @Test("作品詳情's source search lists the sources a search finds and ends")
    func workSourcesOnASearch() async throws {
        let first = Self.cachedSource("work-a"), second = Self.cachedSource("work-b")
        var own = BookSource()
        own.id = UUID()
        own.bookSourceUrl = "https://subscribers.test/own"
        let work = try #require(WorkDetailRoute(.onlineBook(Self.book("三體", "劉慈欣", "", source: own, 0), source: own)))
        try await Self.withCachedAnswers([
            (first, [Self.book("三體", "劉慈欣", Self.intro(1), source: first, 0), Self.book("三體X", "寶樹", "", source: first, 1)]),
            (second, [Self.book("三体", "刘慈欣 著", "", source: second, 0)]),
        ], query: "三體") {
            let finder = WorkSourceFinder()
            finder.find(work, sources: [first, second])
            #expect(finder.state == .searching)
            try await Self.waitUntil { finder.state != .searching }
            #expect(finder.state == .done(more: false))
            #expect(Set(finder.found.map(\.record.key.instance.id)) == [first.bookSourceUrl, second.bookSourceUrl])
            #expect(finder.otherForm.isEmpty)
        }
    }
}
