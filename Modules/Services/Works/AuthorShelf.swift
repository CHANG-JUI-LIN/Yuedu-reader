import Combine
import Foundation

/// An author's works by kind, as the author's page lists them: 書籍 (text and comics) and 有聲書.
///
/// Maintainer, 2026-11-14: an author's name opens the author's own page from every source's
/// detail page, never the search screen (「作者分類就不應該直接進搜索，應該都是自己一個頁面」). An
/// author with both kinds has a row of each, as Apple Books' store draws an author; an author
/// with one kind has that kind's works alone.
struct AuthorShelf: Hashable, Sendable {
    /// Text and comics.
    var books: [CollectionEntry]
    var audiobooks: [CollectionEntry]

    var hasBothKinds: Bool { !books.isEmpty && !audiobooks.isEmpty }
    var isEmpty: Bool { books.isEmpty && audiobooks.isEmpty }

    /// Works kept per kind: a shelf of thousands by one name is still a page.
    static let limit = 60

    /// `more` after this shelf's own works, each by its kind (a video is neither), without a work
    /// the kind already has, by title. A book and its audiobook share a title and are both kept.
    ///
    /// A title is the author's work's own (`WorkMatchKey.title(_:by:)`): one a source wrote the
    /// author's name before is the same work, and of the two the one written plainly is shown,
    /// in the place the first had.
    func adding(_ more: [CollectionEntry], limit: Int = AuthorShelf.limit) -> AuthorShelf {
        var growth = AuthorShelfGrowth(self)
        growth.add(more)
        return growth.shelf(limit: limit)
    }
}

/// A shelf that takes works a few at a time (`AuthorShelf.adding`'s rule): what it holds and
/// each title's place are kept between additions, so an addition folds the titles of what it
/// brings, not of everything before it — a search adds to the author's page once a publication.
struct AuthorShelfGrowth {
    private typealias Placed = [String: (index: Int, plain: Bool)]

    /// Every work taken, past the page's limit too: a later one written plainly still takes
    /// the place of one that is not.
    private var books: [CollectionEntry]
    private var audiobooks: [CollectionEntry]
    private var bookTitles: Placed = [:]
    private var audioTitles: Placed = [:]

    init(_ shelf: AuthorShelf) {
        books = shelf.books
        audiobooks = shelf.audiobooks
        for (index, entry) in books.enumerated() {
            if let key = Self.keys(entry) { bookTitles[key.work] = bookTitles[key.work] ?? (index, key.plain) }
        }
        for (index, entry) in audiobooks.enumerated() {
            if let key = Self.keys(entry) { audioTitles[key.work] = audioTitles[key.work] ?? (index, key.plain) }
        }
    }

    private static func keys(_ entry: CollectionEntry) -> (work: String, plain: Bool)? {
        guard case .item(let record, _, _) = entry else { return nil }
        let work = WorkMatchKey.title(record.title, by: record.authors)
        return work.isEmpty ? nil : (work, work == WorkMatchKey.title(record.title))
    }

    private static func place(_ entry: CollectionEntry, in shelf: inout [CollectionEntry], _ placed: inout Placed) {
        guard let key = keys(entry) else { return }
        if let held = placed[key.work] {
            guard key.plain, !held.plain else { return }
            shelf[held.index] = entry
            placed[key.work] = (held.index, true)
        } else {
            placed[key.work] = (shelf.count, key.plain)
            shelf.append(entry)
        }
    }

    mutating func add(_ more: [CollectionEntry]) {
        for entry in more {
            guard case .item(let record, _, _) = entry else { continue }
            switch record.contentKind {
            case .text, .comic: Self.place(entry, in: &books, &bookTitles)
            case .audio: Self.place(entry, in: &audiobooks, &audioTitles)
            case .video: continue
            }
        }
    }

    func shelf(limit: Int = AuthorShelf.limit) -> AuthorShelf {
        AuthorShelf(books: Array(books.prefix(limit)), audiobooks: Array(audiobooks.prefix(limit)))
    }
}

/// The author's page a detail page pushes: the name, and where the page it was opened from has
/// its author's works.
struct AuthorPageRequest: Hashable, Sendable {
    let name: String
    let context: Context

    enum Context: Hashable, Sendable {
        /// A copy, a library file, a module's or a bibliographic record: this device's works, and
        /// the modules that search by author.
        case device
        /// A 來源配置's book: this device's works, and the source's own search for the name.
        case source(UUID)
        /// A public library's book: this device's works, and the library's record of the author.
        case library(PublicLibraryAuthorDestination)
    }
}

extension RelatedWorks {
    /// The entries by one of `authorKeys`, as books (text, comics) and as audiobooks: one card
    /// per work in each, a shelf copy before an indexed file, by title.
    ///
    /// Per kind, unlike `byAuthors`: the index joins a book and its audiobook into one work
    /// (same title, same author), and one card for the work would hide the audiobook behind
    /// the book.
    static func byAuthorKinds(in index: WorkIndex, authorKeys: [String], shown: Set<SourceItemKey>,
                              limit: Int) -> (books: [SourceItemKey], audiobooks: [SourceItemKey]) {
        let authors = Set(authorKeys.filter { !$0.isEmpty })
        guard limit > 0, !authors.isEmpty else { return ([], []) }
        let workOf = index.workPositions()
        var books: [Int: Int] = [:], audiobooks: [Int: Int] = [:]
        var looseBooks: [Int] = [], looseAudiobooks: [Int] = []
        for (position, entry) in index.entries.enumerated()
        where shown.contains(entry.nodeKey) && !authors.isDisjoint(with: entry.authorKeys) {
            let isAudio: Bool
            switch entry.record.contentKind {
            case .text, .comic: isAudio = false
            case .audio: isAudio = true
            case .video: continue
            }
            guard let work = workOf[entry.nodeKey] else {
                if isAudio { looseAudiobooks.append(position) } else { looseBooks.append(position) }
                continue
            }
            let current = isAudio ? audiobooks[work] : books[work]
            // A shelf copy stands for its work before an indexed file does.
            let replaces = current.map { index.entries[$0].record.copyID == nil && entry.record.copyID != nil } ?? true
            guard replaces else { continue }
            if isAudio { audiobooks[work] = position } else { books[work] = position }
        }
        func ordered(_ positions: [Int]) -> [SourceItemKey] {
            positions.sorted { (index.entries[$0].titleKey, index.entries[$0].nodeKey.sortKey)
                < (index.entries[$1].titleKey, index.entries[$1].nodeKey.sortKey) }
                .prefix(limit).map { index.entries[$0].nodeKey }
        }
        return (ordered(Array(books.values) + looseBooks), ordered(Array(audiobooks.values) + looseAudiobooks))
    }
}

/// The author's books a search has found, taken from each publication of its results: a search
/// matches titles too, so only a book whose author is the author by name is one
/// (`WorkMatchKey.authorsSame`), each title once a kind, from the first source that has it.
///
/// A publication hands over every result again, and a search of thousands of sources publishes
/// hundreds of times. Making each origin's card on each of them — its kind, its intro through
/// `LegadoHTMLFormatter` — cost the main thread 90 s of CPU in under three minutes on an
/// install with 2685 sources (3.0.2 (156), Crashlytics d873b41c19d8c320944dfc2add1ce5ba and
/// 66898da760d3af77ceeadc4f0595fcc1). So what was read is kept: a row is asked once whether it
/// is the author's, an origin's kind is inferred once, and a card is made only for a title
/// the page does not have.
struct AuthorSearchIntake {
    private struct Row {
        /// The row's title as works are told apart (`WorkMatchKey.title`).
        let title: String
        /// How many of the row's origins were read: a row gains origins at its end, and keeps
        /// its id while the search's sort moves it (`SearchBook.publicationSnapshot`).
        var read = 0
        /// The row's intro when it was last read. An origin without an intro shows the row's
        /// (`OnlineBook(detailOrigin:in:)`), and its kind is read from that too: those origins
        /// (`borrowers`) are read again when a longer intro takes the row's place.
        var intro = ""
        var borrowers: [Int] = []
    }

    private var rows: [UUID: Row] = [:]
    /// Rows that are not the author's, or have no title.
    private var others: Set<UUID> = []
    private var seen: Set<String> = []
    /// How many origins the last `take` read.
    private(set) var lastRead = 0

    /// The author's books `results` has that no earlier call was given, in the results' order.
    ///
    /// - Parameter modeMarkers: each source's mode markers, read once a call for the sources
    ///   whose origins it reads (`CollectionEntry.onlineBooks`).
    mutating func take(_ results: [SearchBook], author: String, sources: [UUID: BookSource],
                       modeMarkers: CollectionEntry.SourceModeMarkers = CollectionEntry.storedModeMarkers) -> [CollectionEntry] {
        var added: [CollectionEntry] = []
        var markers: [UUID: [String]] = [:]
        lastRead = 0
        for result in results where !others.contains(result.id) {
            var row: Row
            if let known = rows[result.id] {
                row = known
            } else {
                let title = WorkMatchKey.title(result.name)
                guard !title.isEmpty, WorkMatchKey.authorsSame([author], [result.author]) else {
                    others.insert(result.id)
                    continue
                }
                row = Row(title: title)
            }
            let origins = result.origins
            let intro = result.detailIntro
            let again = intro == row.intro ? [] : row.borrowers
            guard row.read < origins.count || !again.isEmpty else { continue }
            for index in again + Array(row.read..<origins.count) {
                if index >= row.read, result.ownDetailIntro(at: index).isEmpty { row.borrowers.append(index) }
                lastRead += 1
                guard let source = sources[origins[index].sourceId] else { continue }
                let book = OnlineBook(detailOriginAt: index, in: result)
                let sourceMarkers = markers[source.id] ?? modeMarkers(source)
                markers[source.id] = sourceMarkers
                let kind = book.inferredContentKind(sourceType: source.bookSourceType, sourceModeMarkers: sourceMarkers)
                // The card comes after the title is known to be new: making one sanitizes the
                // book's intro, and nearly every origin is a title the page already has.
                guard seen.insert("\(ContentKind(kind).rawValue)\u{1F}\(row.title)").inserted else { continue }
                added.append(.onlineBook(book, source: source, contentKind: kind))
            }
            row.read = origins.count
            row.intro = intro
            rows[result.id] = row
        }
        return added
    }
}

/// One author's page: this device's works by the author at once (the shelf's and the WebDAV
/// index's), then what the page's own source has by the author, then — in the background, as
/// 作品詳情 finds a work's sources (maintainer, 2026-11-14: 「作者的頁面能做後台搜索來補齊嗎」) —
/// what every enabled 來源配置's search finds for the name, only the books whose author is that
/// author. Each book joins the page as its source answers; nothing is stored.
@MainActor
final class AuthorPageModel: ObservableObject {
    enum State: Equatable {
        case loading
        case loaded(AuthorShelf)
    }

    @Published private(set) var state: State = .loading
    /// While the background search still has sources to hear from.
    @Published private(set) var isSearching = false
    private var loaded: AuthorPageRequest?

    private let aggregator = SearchAggregator()
    private var subscriptions: Set<AnyCancellable> = []
    /// What the page had before the search and what the search has added, in the order found:
    /// a later answer reorders the aggregator's results, and the page's cards must not move.
    private var shelf = AuthorShelfGrowth(AuthorShelf(books: [], audiobooks: []))
    /// What of the search's results has been read (`AuthorSearchIntake`).
    private var intake = AuthorSearchIntake()
    /// The aggregator's publication the page last read; nil before the search's first.
    private var readPublication: Int?
    private var foundCount = 0
    private var searchedAuthor = ""
    private var searchedSources: [UUID: BookSource] = [:]

    typealias ReadDevice = @MainActor (String, BookStore) async -> AuthorShelf
    /// What the request's own source has by the author; throws when its request failed.
    typealias ReadSource = @MainActor (AuthorPageRequest) async throws -> [CollectionEntry]

    private let readDevice: ReadDevice
    private let readSource: ReadSource
    private let enabledSources: @MainActor () -> [BookSource]

    init(readDevice: @escaping ReadDevice = { name, store in
             await ShelfProvider(store: store).shelf(ofAuthor: name, limit: AuthorShelf.limit)
         },
         readSource: @escaping ReadSource = { try await AuthorPageModel.sourceWorks($0) },
         enabledSources: @escaping @MainActor () -> [BookSource] = { BookSourceStore.shared.sources.filter(\.enabled) }) {
        self.readDevice = readDevice
        self.readSource = readSource
        self.enabledSources = enabledSources
        // The aggregator publishes its results through `objectWillChange` alone; read them once
        // the change has landed (`WorkSourceFinder`).
        aggregator.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.searchChanged() }
            .store(in: &subscriptions)
    }

    /// Loads the page once; the same request is not read again when the page reappears.
    func load(_ request: AuthorPageRequest, store: BookStore) async {
        guard request != loaded else { return }
        state = .loading
        let started = SourcePerfTrace.now
        var shelf = await readDevice(request.name, store)
        guard !Task.isCancelled else { return }
        do {
            shelf = shelf.adding(try await readSource(request))
        } catch is CancellationError {
            return
        } catch {
            // The source's own failure (a site that is down): the page still lists what this
            // device has by the author. Nothing is retried.
            AppLogger.network("⟐ author page: source works failed", error: SourceFailure.loggable(error),
                              context: ["author": request.name])
        }
        guard !Task.isCancelled else { return }
        state = .loaded(shelf)
        loaded = request
        SourcePerfTrace.record("works.authorPage", "books=\(shelf.books.count) audiobooks=\(shelf.audiobooks.count)",
                               since: started, thresholdMs: 0)
        searchSources(for: request.name, after: shelf)
    }

    /// The background search: every enabled 來源配置 is asked for the name, as 搜索 asks them
    /// (`SearchAggregator`). None when no source is enabled. Leaving the page ends it: the
    /// aggregator goes with this model.
    private func searchSources(for name: String, after shelf: AuthorShelf) {
        let sources = enabledSources()
        guard !sources.isEmpty else { return }
        self.shelf = AuthorShelfGrowth(shelf)
        intake = AuthorSearchIntake()
        readPublication = nil
        foundCount = 0
        searchedAuthor = name
        searchedSources = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        isSearching = true
        aggregator.search(query: name, sources: sources, origin: .changeSource)
    }

    private func searchChanged() {
        guard isSearching else { return }
        // The aggregator also changes when a source answers with nothing new and when it
        // pauses or ends: only a publication has results the page has not read.
        if readPublication != aggregator.publicationRevision {
            readPublication = aggregator.publicationRevision
            readPublishedResults()
        }
        guard !aggregator.isSearching else { return }
        isSearching = false
        AppLogger.info("works.authorPage search done found=\(foundCount) "
                       + "completed=\(aggregator.progress.completed) failed=\(aggregator.progress.failed) "
                       + "timedOut=\(aggregator.progress.timedOut)")
    }

    /// Adds the author's books the publication brought. On the main actor, where the results
    /// live: its work is a lookup a row, the kind of each origin the publication added to the
    /// author's rows, and a card for each title not on the page yet (`AuthorSearchIntake`).
    private func readPublishedResults() {
        let results = aggregator.results
        var added = 0
        SourcePerfTrace.span("works.authorPage.search",
                             "rows=\(results.count) origins=\(intake.lastRead) added=\(added) main=\(Thread.isMainThread)",
                             thresholdMs: 4) {
            let entries = intake.take(results, author: searchedAuthor, sources: searchedSources)
            added = entries.count
            guard !entries.isEmpty else { return }
            foundCount += entries.count
            shelf.add(entries)
            // A work past the page's limit changes nothing the page shows.
            let loaded = State.loaded(shelf.shelf())
            if state != loaded { state = loaded }
        }
    }

    /// An inactive scene is never handed results (`SearchAggregator.setResultPresentationActive`).
    func setPresentationActive(_ active: Bool) {
        aggregator.setResultPresentationActive(active)
    }

    /// The app's own sources: a 來源配置's search for the name (only the books whose author is that
    /// author, `AuthorWorks.sameAuthor`), a public library's record of the author, the modules
    /// that search by author.
    static func sourceWorks(_ request: AuthorPageRequest) async throws -> [CollectionEntry] {
        switch request.context {
        case .device:
            return await ModuleAuthorWorks.load(authors: [request.name], limit: AuthorShelf.limit)
        case .source(let sourceID):
            guard let source = BookSourceStore.shared.source(id: sourceID), !source.searchUrl.isEmpty else { return [] }
            // Through the source's own search, as 搜索 asks it (`BookSourceSession` under it).
            switch try await BookSourceFetcher.shared.searchOutcome(query: request.name, in: source) {
            case .results(let books):
                return CollectionEntry.onlineBooks(
                    AuthorWorks.sameAuthor(books, author: request.name, excludingTitle: "", bookURL: "", limit: AuthorShelf.limit),
                    source: source)
            case .empty:
                return []
            case .failed(let failure):
                throw failure
            }
        case .library(.aozora(let person, let index)):
            return index.works(forPerson: person.id).prefix(AuthorShelf.limit).map { CollectionEntry.aozora($0, index: index) }
        case .library(.gutenberg(let author)):
            return try await SourceProviderRegistry.shared.gutenberg
                .browse(CollectionLocation(id: author.url.absoluteString, title: author.name), after: nil)
                .items(limit: AuthorShelf.limit)
        }
    }
}
