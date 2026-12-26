import SwiftUI

/// What 作品詳情 pushes. One item, so the page has one destination (iOS 17 guardrail 12).
private enum WorkDetailPush: Hashable {
    /// A copy's reader; at a 目錄 entry's anchor when one was picked.
    case reader(UUID, ReaderTOCTarget? = nil)
    /// A 青空文庫 work not on the shelf yet: the reader imports it under its own 載入中….
    case aozoraReader(AozoraWork)
    /// 編輯遠端資料, for the version shown.
    case editor
    /// Another work, from 作者其他作品 or 同系列.
    case work(WorkDetailRoute)
    /// The series page, from the hero's link or 同系列's 查看全部.
    case series(WorkSeriesShelf)
    /// A 青空文庫 分類's works (依分類's group, by id), from the hero's link.
    case aozoraClassification(String)
    /// 讀者評論, every review the section showed the first of.
    case reviews(WorkReviewSet)
    /// The author's page, the one every source's author opens.
    case authorPage(AuthorPageRequest)
    /// A genre's works on this device, from a copy's genre link or 同題材's title.
    case genre(String)
    /// A module book's genre: the module's books of it (format 3.0.2).
    case moduleTag(ModuleListRoute)
}

/// When 作品詳情 reads its series: for the versions read, again when they change.
private struct SeriesLoad: Hashable {
    let versions: [SourceItemKey]
}

/// What 作品詳情's 目錄 is read for: a version in a format, once its library item is known.
private struct TOCLoad: Hashable {
    let version: SourceItemKey
    let formatID: String?
    let hasItem: Bool
}

/// When 作品詳情 reads its versions: once no action runs, again when asked, and again once
/// 青空文庫's catalog is read, which a 青空文庫 copy's work comes from.
private struct VersionsLoad: Hashable {
    let idle: Bool
    let revision: Int
    let hasAozoraCatalog: Bool
}

/// When 作品詳情 reads the shown copy's sidecar: for each copy, and again after a write to it.
private struct SidecarLoad: Hashable {
    let copy: UUID?
    let revision: Int
}

/// A Gutenberg book's catalog entry, read when its version is shown.
private enum GutenbergLoad {
    case loading
    case failed(String)

    var isLoading: Bool { if case .loading = self { true } else { false } }
}

/// 作品詳情 opened from a reader (5f-4b, decision 32): the book being read, and the way back to
/// that same reader. Never a second reader over it.
struct WorkDetailReaderContext {
    /// The book the reader has open; a book-source page switches this book's source.
    let bookId: UUID
    /// Back to the reader, at a chapter when one was picked on the page.
    let continueReading: (ReaderTOCTarget?) -> Void
    /// The book left the shelf from the page; the reader closes with it.
    let removedFromShelf: () -> Void
}

/// 作品詳情 (unified library 5f, design §14.1): the one page of a work, as Emby has one page
/// per item (Phase 5 plan, decisions 27 and 28). Every Explore card, the bookshelf's ••• and
/// the remote libraries' lists open it. 來源 switches between the versions this device knows
/// of the work in place; the buttons, the facts and the description follow the version shown.
///
/// Each version acts through what its source already uses: a library item (OPDS, Calibre,
/// WebDAV, and a Gutenberg book once its catalog entry is read) through
/// `RemoteLibraryActionModel`, a 青空文庫 work through `AozoraLibraryDownloading`. A
/// book-source version is that source's own page, drawn here in place (5f-3): its chapter
/// list, 換源, shelf and reader are `OnlineBookView`'s (or `AudiobookDetailView`'s), with the
/// work's other versions first in its 換源 sheet. A book-source book on the shelf is that
/// page too (5f-4): the shelf has no second 書籍詳情.
struct WorkDetailView: View {
    let route: WorkDetailRoute
    /// Takes the page off its stack when the shelf copy it was opened for leaves the shelf
    /// from its source's page; without it the page stays and reads its versions again.
    let onRemoveFromShelf: (() -> Void)?
    /// Set when a reader opened the page: only the version it reads is shown (decision 32:
    /// the work's other copies are not versions of it, and reading one would stack a reader).
    let readerContext: WorkDetailReaderContext?
    /// Set when 搜索 opened the page (5f-4c, unified search 4c-3): each book-source version's
    /// result, by node key, frozen at the tap. Such a version's page keeps its result's origins
    /// for 換源, as the result's own page did.
    let searchResults: [SourceItemKey: SearchBook]
    /// The work's other members 搜索 found (4c-3), listed with the versions this device knows.
    let searchVersions: [WorkDetailRoute]
    /// Set when a list's series page opened the page (`ListedSeriesPage`): the series the book
    /// belongs to, named on the hero as a shelf copy's is, and the way back to its page.
    let listedSeries: WorkDetailListedSeries?
    /// The tab's path, when this page was itself pushed onto it by value: its reader joins it.
    /// Handed over by that destination and never inherited: a page pushed by item under a path
    /// loses its place when the path grows (guardrail 11 of
    /// Technotes/iOS17SearchWatchdogPostmortem.md).
    let readerStack: DetailReaderStack?
    /// The path this page is the end of (`DetailReaderStack.push`).
    @State private var pagePath: NavigationPath?
    @EnvironmentObject private var store: BookStore
    @Environment(\.appDependencies) private var dependencies
    @Environment(\.openBookWindow) private var openBookWindow
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var connections = RemoteLibraryConnectionStore.shared
    @ObservedObject private var aozora = AozoraCatalogStore.shared
    @ObservedObject private var aggregation = AggregationSettingsStore.shared
    @StateObject private var actions = RemoteLibraryActionModel()
    @StateObject private var authorWorks = AuthorWorksModel()
    @StateObject private var toc = WorkTableOfContentsModel()
    /// 讀者評論: what a module's readers wrote about the work (`WorkReviews`).
    @StateObject private var reviews = WorkReviewsModel()
    /// A copy's genres and 同題材 (`ShelfGenresModel`).
    @StateObject private var shelfGenres = ShelfGenresModel()
    /// 相關作品: what a module's site relates to the work (`WorkRelated`, format 3.0.2).
    @StateObject private var related = WorkRelatedModel()
    /// A module book's description and genres from its module's `detail` (format 3.0.2).
    @StateObject private var moduleDetail = ModuleBookDetailModel()
    /// 「尋找可用來源」 (7b-2): the books its search found of the work join `versions`. It runs on
    /// its own once the work's page shows (2026-10-17); a work with nothing to read takes on the
    /// first one found (2026-10-24).
    @StateObject private var finder = WorkSourceFinder()
    @State private var showChapterList = false
    /// The chapter picked from 查看全部, opened once its sheet is gone.
    @State private var pendingChapter: OnlineChapterRef?
    /// The series a version on this device belongs to (同系列); nil while read, or when none.
    @State private var series: WorkSeriesShelf?
    /// The versions this device knows of the work (`ShelfProvider.versions`).
    @State private var listed: [WorkDetailRoute]
    @State private var versionsLoaded = false
    /// The version picked from 來源; nil shows the primary one.
    @State private var chosen: SourceItemKey?
    @State private var pushed: WorkDetailPush?
    /// The copy just read without adding, while 「加入書架？」 asks about it.
    @State private var shelvePrompt: ReadingBook?
    @State private var introExpanded = false
    /// The sidecar values of the shelf copy shown (`shownCopy`), read again when it is written.
    @State private var copySidecar: [MetadataValue] = []
    /// Bumped when the shown copy's sidecar is written: the filler can answer while the page is
    /// open (an import's copy opened at once, or sources imported since).
    @State private var sidecarRevision = 0
    /// Library items by version that are not in the version itself: a Gutenberg book's from
    /// its catalog entry, and one edited through 編輯遠端資料 as saved.
    @State private var items: [SourceItemKey: RemoteLibraryItem] = [:]
    @State private var gutenbergLoads: [SourceItemKey: GutenbergLoad] = [:]
    /// A Gutenberg book's authors from its catalog entry, by version.
    @State private var gutenbergAuthors: [SourceItemKey: [GutenbergAuthor]] = [:]
    /// The format picked per version; absent, the preferred one.
    @State private var formatIDs: [SourceItemKey: String] = [:]
    @State private var writeCapabilities: RemoteLibraryWriteCapabilities?

    /// Bumped when a book-source version's page takes its book off the shelf, so the versions
    /// are read again without the copy.
    @State private var versionsRevision = 0

    init(route: WorkDetailRoute, onRemoveFromShelf: (() -> Void)? = nil, readerContext: WorkDetailReaderContext? = nil,
         searchResults: [SourceItemKey: SearchBook] = [:], searchVersions: [WorkDetailRoute] = [],
         listedSeries: WorkDetailListedSeries? = nil, readerStack: DetailReaderStack? = nil) {
        self.route = route
        self.readerStack = readerStack
        self.listedSeries = listedSeries
        self.onRemoveFromShelf = onRemoveFromShelf
        self.readerContext = readerContext
        self.searchResults = searchResults
        self.searchVersions = searchVersions
        _listed = State(initialValue: WorkVersions.merge(tapped: route, copies: [], members: searchVersions))
        if readerContext != nil { _chosen = State(initialValue: route.nodeKey) }
    }

    /// The versions 來源 lists: those known, then those 「尋找可用來源」 found.
    private var versions: [WorkDetailRoute] { WorkSourceFinder.joined(listed, found: finder.found) }
    private var selected: WorkDetailRoute? { WorkVersions.selected(in: versions, chosen: chosen) }
    /// 中繼資料語言偏好推薦 on what the source sent (2026-10-25), as the card had it; a shelf
    /// copy's title and author are the reader's, as they are. The route keeps the text as sent: a
    /// search for a source asks with it.
    private var display: MetadataDisplay? {
        if case .copy = route.opening { return nil }
        return readingDisplay
    }

    private var readingDisplay: MetadataDisplay { MetadataDisplay(language: aggregation.readingLanguages.language) }

    private var title: String { display?.text(route.summary.title) ?? route.summary.title }

    private var author: String {
        route.summary.authors.map { display?.text($0) ?? $0 }.joined(separator: "、")
    }

    var body: some View {
        page
            .environment(\.bookDetailOtherForm, otherFormCard)
            .task(id: VersionsLoad(idle: actions.action == nil, revision: versionsRevision,
                                   hasAozoraCatalog: aozora.catalog != nil)) {
                // Again after each action: a book added to the shelf is a version of its own.
                guard actions.action == nil else { return }
                guard readerContext == nil else {
                    versionsLoaded = true
                    return
                }
                listed = await ShelfProvider(store: store).versions(of: route, aozora: aozora.catalog, also: searchVersions)
                versionsLoaded = true
                // A 青空文庫 copy stands for itself until the catalog is read; reading it changes
                // this task's id, and the versions are read again with the work.
                if aozora.catalog == nil,
                   versions.contains(where: { $0.record.copyID != nil && $0.record.key.instance.type == .aozora }) {
                    await aozora.load()
                }
                // A book-source page keeps its place once shown: the copy its 加入書架 makes would
                // otherwise come first and take the page from under its reader.
                if chosen == nil, let shown = selected, onlineBook(of: shown) != nil { chosen = shown.nodeKey }
            }
            .task(id: selected?.nodeKey) { await prepare(selected) }
            .task(id: openSearch) {
                guard let openSearch else { return }
                // The page searches by itself once: not with a library still unread.
                await BookSourceStore.shared.waitUntilLoaded()
                guard !Task.isCancelled else { return }
                findSources(onOpen: true, keepsVersions: openSearch == .versions)
            }
            .task(id: tocLoad) {
                await toc.load(copy: tocLoad.flatMap { _ in selected.flatMap(tocCopy(of:)) }, store: store,
                               remoteLibrary: dependencies.remoteLibrary, positions: dependencies.readingPositionStore)
            }
            .task(id: SidecarLoad(copy: shownCopy?.id, revision: sidecarRevision)) {
                copySidecar = shownCopy.map(store.copyIntroValues(of:)) ?? []
            }
            .onReceive(store.importedMetadata.writes) { id in
                if id == shownCopy?.id { sidecarRevision += 1 }
            }
            .task(id: authorWorksRequest) { await authorWorks.load(authorWorksRequest, store: store) }
            .task(id: reviewsQuery) { await reviews.load(reviewsQuery) }
            .task(id: relatedQuery) { await related.load(relatedQuery) }
            .task(id: moduleRecord) { await moduleDetail.load(moduleRecord) }
            .task(id: genreVersions?.map(\.nodeKey)) { await shelfGenres.load(genreVersions, store: store) }
            .task(id: seriesLoad) {
                guard let seriesLoad else {
                    series = nil
                    return
                }
                series = await ShelfProvider(store: store).series(of: versions.filter { seriesLoad.versions.contains($0.nodeKey) })
            }
            .onDisappear { actions.cancelForDisappearance() }
            .onChange(of: scenePhase) { _, phase in finder.setPresentationActive(phase == .active) }
            .onChange(of: finder.found) { _, found in
                // Nothing listed reads: the first book found is shown at once, its source's own
                // page as picking it from 來源 makes it (maintainer, 2026-10-24), not left in 來源's menu.
                guard let key = WorkSourceFinder.shownOnFinding(listed: listed, found: found, chosen: chosen) else { return }
                chosen = key
                // The whole page changed under VoiceOver's cursor.
                PlatformAccessibility.screenChanged()
            }
            .onChange(of: finder.state) { _, state in
                // The search ran on its own; say how it ended, as the row now does. Not a book
                // source's page's, which looks for the other form alone and has no such row.
                guard finder.keepsVersions else { return }
                switch state {
                case .done, .failed, .noSources:
                    PlatformAccessibility.announce(searchStatus)
                case .idle, .searching:
                    break
                }
            }
    }

    /// A book-source version, found or on the shelf, is its source's own page; every other
    /// version is this one's. Each has one item destination of its own (guardrail 12).
    @ViewBuilder
    private var page: some View {
        if let readerContext, let version = selected, let book = onlineBook(of: version) {
            // The reader's own book as text, as its reader reads it: no page-kind switch, and
            // 換源 rebinds this copy (`sourceSwitchBookId`), mapping the chapter.
            OnlineBookView(book: book, sourceSwitchBookId: readerContext.bookId,
                           onRemoveFromShelf: readerContext.removedFromShelf,
                           onContinueReading: { chapterIndex in
                               readerContext.continueReading(chapterIndex.map { ReaderTOCTarget(spineIndex: $0, fragment: nil) })
                           })
                .environmentObject(store)
                // The reader's own navigator, unlike the other branch: its detail returns to it.
                .id(version.nodeKey)
        } else if let version = selected, let book = onlineBook(of: version) {
            OnlineBookDetailDestination(
                onlineEntry(of: version, book: book),
                shelfCopyId: version.shelfCopyID,
                onRemoveFromShelf: { leftShelf(version) },
                workVersions: versionChoice(version),
                readerStack: readerStack
            )
            .environmentObject(store)
            // Never the shelf's card coordinator: closing a reader onto a pushed page through
            // it left iOS 17's navigation bar off screen (5f-1).
            .environment(\.readerNavigator, nil)
            .id(version.nodeKey)
        } else {
            workPage
        }
    }

    private var workPage: some View {
        BookDetailScaffold(title: title, compactAction: primaryAction, onRefresh: refresh) {
            BookDetailHero(artworkShape: route.record.contentKind == .audio ? .square : .book,
                           cover: cover, title: title, author: author,
                           // The series a list's item stands for (趨勢's), as its card names it: the
                           // fan behind the cover is silent to VoiceOver. The series link replaces it.
                           meta: route.summary.series.map { display?.text($0) ?? $0 } ?? "",
                           primary: primaryAction, secondary: secondaryAction,
                           authorActions: authorLinks, links: heroLinks,
                           openOtherForm: { pushed = .work($0) },
                           source: selected.map(heroSource))
        } content: {
            VStack(alignment: .leading, spacing: DSSpacing.xl) {
                status
                gutenbergStatus
                if let selected, let item = libraryItem(of: selected) {
                    libraryActions(selected, item: item)
                }
                // Hero → 簡介 → 作品關聯 → 作品資訊 (maintainer, 2026-10-12): the first half serves
                // reading and finding more, the end looking things up. No section without data.
                if let intro {
                    // Never a book source's own description: a book-source version draws its
                    // own page. Legado's formats are not read here (decision 33).
                    BookDetailIntroSection(text: intro.string, isExpanded: $introExpanded, readsSourceFormats: false,
                                           isUnavailable: intro.isUnavailable, links: heroLinks)
                }
                if let reason = route.recommendationReason {
                    BookDetailRecommendationSection(reason: reason)
                }
                tableOfContents
                BookDetailReviewsSection(reviews: reviews.reviews, onShowAll: { pushed = .reviews($0) })
                if let series {
                    BookDetailSeriesSection(series: series, onShowAll: { pushed = .series(series) },
                                            onSelect: { pushed = .work($0) })
                }
                BookDetailShelfGenreSection(related: shelfGenres.related, onShowAll: { pushed = .genre($0) },
                                            onSelect: { pushed = .work($0) })
                BookDetailModuleRelatedSection(related: related.related, onSelect: { pushed = .work($0) })
                BookDetailAuthorWorksSection(
                    state: authorWorks.state,
                    // Its title opens the author's page, as the author's name does (2026-11-14).
                    onShowAll: authorLinks.first?.action,
                    onSelect: { pushed = .work($0) },
                    onRetry: { Task { await authorWorks.retry(authorWorksRequest, store: store) } }
                )
                BookDetailInfoSection(items: infoItems)
            }
        }
        .onAppear { if pagePath == nil { pagePath = readerStack?.path.wrappedValue } }
        .onChange(of: pushed) { previous, current in
            guard current == nil, let previous else { return }
            offerToShelve(readCopyID(previous))
        }
        // A source copy whose work is already on the shelf joins that book (one book per work,
        // `ShelfWorkService.shelveReadCopy`); every other copy just goes on the shelf.
        .readerShelvePrompt($shelvePrompt, onAdd: { [store, dependencies] book in
            Task { @MainActor in
                do {
                    _ = try await ShelfWorkService(store: store, dependencies: dependencies).shelveReadCopy(id: book.id)
                } catch {
                    AppLogger.error("⟐ shelf: the read copy could not join its work's shelf book", error: error,
                                    context: ["book": book.id.uuidString])
                }
            }
        })
        .sheet(isPresented: $showChapterList, onDismiss: {
            guard let chapter = pendingChapter else { return }
            pendingChapter = nil
            openChapter(chapter)
        }) {
            if case .loaded(let bookID, let chapters) = toc.state {
                // The app's one 目錄, the reader's; it closes itself on a pick.
                ReaderTOCView(detailChapters: chapters, bookID: bookID, accessory: .disclosure,
                              isPresented: $showChapterList, onSelect: { offset in pendingChapter = chapters[offset] })
            }
        }
        .navigationDestination(item: $pushed) { push in
            switch push {
            case .reader(let id, let target):
                // Pushed by this page on whichever stack it is on, as every detail page pushes
                // its reader. Never the shelf's UIKit card driver: closing onto a pushed page,
                // it left iOS 17's navigation bar off screen.
                BookReaderView(bookId: id, openingTOCTarget: target).environmentObject(store)
                    .environment(\.readerNavigator, nil)
                    .environment(\.readerUsesParentNavigationStack, true)
                    .navigationBarBackButtonHidden(true)
                    .reservingNavigationBackSwipe()
            case .aozoraReader(let work):
                AozoraReaderEntry(work: work).environmentObject(store)
                    .environment(\.readerNavigator, nil)
                    .environment(\.readerUsesParentNavigationStack, true)
                    .navigationBarBackButtonHidden(true)
                    .reservingNavigationBackSwipe()
            case .editor:
                if let selected, let item = libraryItem(of: selected), let writeCapabilities {
                    RemoteLibraryBookEditor(item: item, capabilities: writeCapabilities) { updated in
                        items[selected.nodeKey] = updated
                        formatIDs[selected.nodeKey] = nil
                        pushed = nil
                    }
                    .environmentObject(store)
                }
            case .work(let route):
                WorkDetailView(route: route).environmentObject(store)
            case .series(let series):
                WorkDetailSeriesPage(series: series).environmentObject(store)
            case .aozoraClassification(let id):
                if let index = aozora.catalog, let group = index.classificationGroups.first(where: { $0.id == id }) {
                    WorkDetailAozoraWorksPage(title: localized(group.titleKey),
                                              works: group.ids.compactMap { index.worksByID[$0] }, index: index)
                        .environmentObject(store)
                }
            case .reviews(let reviews):
                WorkReviewsPage(reviews: reviews)
            case .authorPage(let request):
                AuthorPageView(request: request).environmentObject(store)
            case .genre(let genre):
                ShelfGenreWorksPage(genre: genre).environmentObject(store)
            case .moduleTag(let route):
                WorkDetailModuleTagPage(route: route).environmentObject(store)
            }
        }
    }

    // MARK: 目錄

    /// The chapters of the copy the version is read from, read as the page opens (maintainer,
    /// 2026-10-13), as a book source's page lists its own: the first few, then 查看全部.
    @ViewBuilder
    private var tableOfContents: some View {
        let chapters: [OnlineChapterRef] = if case .loaded(_, let chapters) = toc.state { chapters } else { [] }
        let failure: String? = if case .failed(let message) = toc.state { message } else { nil }
        if WorkVersions.primary(in: versions) == nil {
            // No version to read, said where its chapters would be (maintainer, 2026-10-22), not
            // as a placeholder of its own between 開始閱讀 and 簡介. It loads while the versions
            // are read and the search may still find one (maintainer, 2026-10-24), which is then
            // shown in the page's place.
            BookDetailChapterSection(
                title: localized("目錄"), chapters: [], isLoading: !versionsLoaded || searchMayFindVersion,
                errorMessage: nil, latestChapter: "", onRetry: {}, onShowAll: {},
                emptyText: localized("目前沒有可閱讀的來源")
            ) { _, _ in EmptyView() }
        } else if toc.state != .none {
            BookDetailChapterSection(
                title: localized("目錄"), chapters: chapters, isLoading: toc.state == .loading, errorMessage: failure,
                latestChapter: "", onRetry: { reloadTOC() }, onShowAll: { showChapterList = true }
            ) { offset, chapter in
                BookDetailChapterRow(title: BookDetailChapterTitle.display(chapter, offset: offset), isLocked: false,
                                     trailing: .disclosure, action: { openChapter(chapter) })
                    .accessibilityIdentifier("detail.toc.\(offset)")
            }
        }
    }

    /// Whether the page's search may still find a version: while it runs, and before it starts,
    /// which is a moment after the versions are read. Never searching (no source enabled, or a
    /// reader's page), it finds nothing.
    private var searchMayFindVersion: Bool {
        switch finder.state {
        case .searching: true
        case .idle: readerContext == nil && BookSourceStore.shared.sources.contains(where: \.enabled)
        case .done, .failed, .noSources: false
        }
    }

    /// What 目錄 is read for: the version shown, once the work's versions are known, in its
    /// format, once a Gutenberg book's item is read. None on the page a reader opened.
    private var tocLoad: TOCLoad? {
        guard readerContext == nil, versionsLoaded, let version = selected else { return nil }
        return TOCLoad(version: version.nodeKey, formatID: selectedFormat(of: version)?.id,
                       hasItem: libraryItem(of: version) != nil)
    }

    /// The copy the version is read from, as 開始閱讀 reads it; nil for a version with none
    /// (a book source's, drawn by its own page) or a format that does not read.
    private func tocCopy(of version: WorkDetailRoute) -> (() async throws -> ReadingBook)? {
        VersionReadingCopy(store: store, dependencies: dependencies)
            .acquisition(of: version, item: libraryItem(of: version), format: selectedFormat(of: version))
    }

    private func reloadTOC() {
        Task { await loadTOC() }
    }

    private func loadTOC() async {
        await toc.load(copy: selected.flatMap(tocCopy(of:)), store: store,
                       remoteLibrary: dependencies.remoteLibrary, positions: dependencies.readingPositionStore)
    }

    /// 下拉刷新: the work's versions and the shown one's 目錄 are read again, and a Gutenberg
    /// book's catalog entry when it could not be.
    private func refresh() async {
        versionsRevision += 1
        if let selected, case .gutenberg(let book) = selected.opening, case .failed = gutenbergLoads[selected.nodeKey] {
            await loadGutenberg(book, key: selected.nodeKey)
        }
        await loadTOC()
    }

    /// Opens the copy at `chapter`: its spine item's position is saved first so the reader
    /// restores to it, and the reader then goes on to the entry's anchor as its own 目錄 does.
    private func openChapter(_ chapter: OnlineChapterRef) {
        guard case .loaded(let bookID, _) = toc.state else { return }
        let target = WorkTableOfContents.target(of: chapter)
        // From a reader, its own book jumps there in that reader.
        if let readerContext, bookID == readerContext.bookId {
            readerContext.continueReading(target)
            return
        }
        Task {
            await ReadingChapterPlace(store: store, positionStore: dependencies.readingPositionStore)
                .open(atChapter: chapter.index, bookId: bookID)
            if opensAudiobookPlayer(bookID) { return }
            pushReader(bookID, at: target.fragment == nil ? nil : target)
        }
    }

    // MARK: Author

    /// Each author's name as a link to the author's page (maintainer, 2026-11-14: the same page
    /// from every source, never the search screen): this device's works by the author, and what
    /// the version's own library has. A placeholder (「未知作者」) is no author and stays text.
    /// None on the page a reader opened, where another book could open a second reader
    /// (decision 32).
    private var authorLinks: [BookDetailAuthorAction] {
        guard readerContext == nil, let selected else { return [] }
        func link(id: String, name: String, shown: String? = nil, context: AuthorPageRequest.Context) -> BookDetailAuthorAction {
            BookDetailAuthorAction(id: id, name: shown ?? name,
                                   action: { pushed = .authorPage(AuthorPageRequest(name: name, context: context)) })
        }
        switch selected.opening {
        case .aozora(let work):
            guard let index = aozora.catalog else { return [] }
            return work.authorCredits.compactMap { credit in
                guard let person = index.personsByID[credit.person] else { return nil }
                return link(id: person.id + credit.role, name: person.name, context: .library(.aozora(person, index)))
            }
        case .gutenberg:
            return (gutenbergAuthors[selected.nodeKey] ?? []).mainAuthors.map { author in
                link(id: author.id, name: author.displayName, context: .library(.gutenberg(author)))
            }
        case .copy, .opdsEntry, .webDAVFile, .moduleBook, .bibliographic:
            return WorkMatchKey.knownAuthors(selected.summary.authors).map { name in
                // The text the page shows of the name; the page is opened for the name as recorded.
                link(id: name, name: name, shown: display?.text(name), context: .device)
            }
        case .onlineBook:
            // A book-source version draws its source's own page, which links its author itself.
            return []
        }
    }

    /// Those the hero leaves out, each a row of 作品資訊 by what they did, opening their page.
    private func contributorItems(_ version: WorkDetailRoute) -> [BookDetailInfoItem] {
        switch version.opening {
        case .aozora(let work):
            guard let index = aozora.catalog else { return [] }
            return work.otherCredits.enumerated().compactMap { offset, credit in
                guard let person = index.personsByID[credit.person] else { return nil }
                return BookDetailInfoItem(id: "credit\(offset)", label: localized(credit.role), value: person.name,
                                          action: { pushed = .authorPage(AuthorPageRequest(name: person.name, context: .library(.aozora(person, index)))) })
            }
        case .gutenberg:
            return (gutenbergAuthors[version.nodeKey] ?? []).contributors.map { author in
                BookDetailInfoItem(id: "credit.\(author.id)", label: localized(author.roleKey), value: author.displayName,
                                   action: { pushed = .authorPage(AuthorPageRequest(name: author.displayName, context: .library(.gutenberg(author)))) })
            }
        case .copy, .opdsEntry, .webDAVFile, .onlineBook, .moduleBook, .bibliographic:
            return []
        }
    }

    // MARK: Series

    /// Which versions 同系列 reads: the shelf's copies and the libraries' files, which carry a
    /// series in their metadata; none on the page a reader opened, where another book could
    /// open a second reader (decision 32), and none for a book source's page.
    private var seriesLoad: SeriesLoad? {
        guard readerContext == nil, versionsLoaded, let selected, onlineBook(of: selected) == nil else { return nil }
        let keys = versions.filter { version in
            switch version.opening {
            case .copy, .opdsEntry, .webDAVFile: true
            case .gutenberg, .aozora, .onlineBook, .moduleBook, .bibliographic: false
            }
        }.map(\.nodeKey)
        return keys.isEmpty ? nil : SeriesLoad(versions: keys)
    }

    /// The links under the author: a 青空文庫 work's 分類, which open 依分類's list; a copy's or a
    /// library file's genres, which open that genre's works on this device (2026-11-14: a page of
    /// its own, as a 來源配置's genre has); then the series page: 「三體 · 第 2 冊 ›」. Only what the
    /// version shown has.
    private var heroLinks: [BookDetailLink] {
        var links: [BookDetailLink] = []
        if let selected, case .aozora(let work) = selected.opening, let index = aozora.catalog {
            links += index.classificationGroups(of: work).map { group in
                BookDetailLink(id: "classification.\(group.id)", title: localized(group.titleKey),
                               action: { pushed = .aozoraClassification(group.id) })
            }
        }
        if genreVersions != nil {
            links += shelfGenres.genres.map { genre in
                BookDetailLink(id: "genre.\(genre)", title: genre, action: { pushed = .genre(genre) })
            }
        }
        if let moduleRecord {
            links += moduleTags.map { tag in
                BookDetailLink(id: "moduleTag.\(tag)", title: tag,
                               action: { pushed = .moduleTag(.tag(tag, moduleID: moduleRecord.instance.id)) })
            }
        }
        if let series {
            links.append(BookDetailLink(id: "series", title: series.line, action: { pushed = .series(series) },
                                        hint: localized("顯示這個系列的作品")))
        } else if let listedSeries {
            links.append(BookDetailLink(id: "series", title: listedSeries.name, action: listedSeries.open,
                                        hint: localized("顯示這個系列的作品")))
        }
        return links
    }

    /// The versions whose genres the page links: those this device knows, for a copy or a library
    /// file, once they are read. Not a public library's work (青空文庫 has its own 分類), nor a
    /// record with no copy here, nor the page a reader opened (decision 32).
    private var genreVersions: [WorkDetailRoute]? {
        guard readerContext == nil, versionsLoaded, let selected else { return nil }
        switch selected.opening {
        case .copy, .opdsEntry, .webDAVFile: return listed
        case .aozora, .gutenberg, .onlineBook, .moduleBook, .bibliographic: return nil
        }
    }

    /// The module book shown, whose module's `detail` and genres the page reads (format 3.0.2):
    /// by its record, read or data only (a module with no `reading` opens its books as
    /// `.bibliographic`); not a shelf copy, whose genres are this device's (`genreVersions`), nor
    /// the page a reader opened (decision 32).
    private var moduleRecord: SourceItemKey? {
        guard readerContext == nil, let selected, selected.record.key.instance.type == .module else { return nil }
        if case .copy = selected.opening { return nil }
        return selected.record.key
    }

    /// A module book's genres: its list's, then its own page's (`detail`), each once. Only where a
    /// genre opens a page: the module has a `genre` list or a `search` (maintainer, 2026-11-14:
    /// a genre opens a page of its own, never the search screen).
    private var moduleTags: [String] {
        guard let moduleRecord, let selected,
              let module = RuleModuleLibrary.shared.installed(id: moduleRecord.instance.id)?.module,
              ModuleProvider(module: module).opensTags else { return [] }
        var seen: Set<String> = []
        return (selected.summary.tags + (moduleDetail.detail?.tags ?? [])).compactMap { tag in
            let tag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            return !tag.isEmpty && seen.insert(tag).inserted ? tag : nil
        }
    }

    /// What 讀者評論 asks the modules about: the work as the page names it, and the ISBNs of the
    /// versions this device knows. Once those are read, so a copy's ISBN is asked by. The page a
    /// reader opened asks too (maintainer, 2026-11-17, #212: its readers' reviews must show).
    private var reviewsQuery: WorkReviewQuery? {
        guard versionsLoaded else { return nil }
        let isbns = listed.flatMap { $0.record.identifiers.filter { $0.scheme == .isbn13 }.map(\.value) }
        return WorkReviewQuery(title: route.summary.title, authors: route.summary.authors, isbns: isbns,
                               contentKind: route.record.contentKind,
                               record: route.record.key.instance.type == .module ? route.record.key : nil)
    }

    /// What 同題材 asks the modules about: the same query as 讀者評論, but not on the page a reader
    /// opened, which shows its book and nothing around it (decision 32).
    private var relatedQuery: WorkReviewQuery? {
        guard readerContext == nil else { return nil }
        return reviewsQuery
    }

    /// Where 作者其他作品 reads from for the version shown: its library's record of the author,
    /// or the shelf's for a copy or a library file. Once the versions are read, so none of
    /// them is offered as another work; not on the page a reader opened (decision 32).
    private var authorWorksRequest: AuthorWorksRequest? {
        guard readerContext == nil, versionsLoaded, let selected else { return nil }
        switch selected.opening {
        case .aozora(let work):
            return aozora.catalog.map { .aozora(work, $0) }
        case .gutenberg(let book):
            return gutenbergAuthors[selected.nodeKey]?.mainAuthors.first.map { .gutenberg($0, excluding: book) }
        case .copy, .opdsEntry, .webDAVFile:
            // The versions known: a book 「尋找可用來源」 found is no shelf work, and each one
            // found would read the author's works again.
            return .shelf(versions: listed)
        case .moduleBook, .bibliographic:
            // No library of its own records its author: the modules that search by author do.
            let authors = WorkMatchKey.knownAuthors(selected.summary.authors)
            return authors.isEmpty ? nil : .modules(authors: authors, title: selected.summary.title)
        case .onlineBook:
            // A book-source version draws its source's own page, which lists them itself.
            return nil
        }
    }

    /// The book a book-source version's page shows: the found one's frozen card, or an
    /// online shelf copy as the reader opens it.
    private func onlineBook(of version: WorkDetailRoute) -> OnlineBook? {
        switch version.opening {
        case .onlineBook(let frozen): frozen.book
        case .copy(let id): copy(id).flatMap(OnlineBook.init(shelfCopy:))
        case .opdsEntry, .webDAVFile, .gutenberg, .aozora, .moduleBook, .bibliographic: nil
        }
    }

    /// The page of a book-source version: 搜索's result as it was found, with its origins for 換源;
    /// every other one (a row's book, a shelf copy) as its own book.
    private func onlineEntry(of version: WorkDetailRoute, book: OnlineBook) -> OnlineBookDetailDestination.Entry {
        if let searchResult = searchResults[version.nodeKey] { return .search(searchResult) }
        return .book(book)
    }

    /// A book-source page took its book off the shelf. The copy the page was opened for takes
    /// the page with it when its stack can; a found version's page stays, as the version is
    /// still there, and the versions are read again without the copy.
    private func leftShelf(_ version: WorkDetailRoute) {
        if case .copy = version.opening, version.nodeKey == route.nodeKey, let onRemoveFromShelf {
            onRemoveFromShelf()
        } else {
            versionsRevision += 1
        }
    }

    // MARK: Hero

    private var cover: some View {
        let content: HomeCardContent.Cover = if case .copy(let id) = route.opening, let book = copy(id) {
            .shelf(book)
        } else {
            .reference(route.summary.cover, session: HomeCardContent.session(for: route.opening, connections: .shared))
        }
        return HomeCoverArtwork(cover: content, title: title, author: author,
                                size: CGSize(width: DSLayout.bookDetailCoverWidth, height: DSLayout.bookDetailCoverHeight))
    }

    private var primaryAction: BookDetailAction {
        guard let version = selected, version.isReadable else {
            return BookDetailAction(title: localized("開始閱讀"), systemImage: "book", isEnabled: false, action: {})
        }
        switch version.opening {
        case .onlineBook, .bibliographic:
            // Drawn by the source's own page instead (see `page`); a bibliographic record is
            // never readable and is caught above.
            return BookDetailAction(title: localized("開始閱讀"), systemImage: "book", isEnabled: false, action: {})
        case .gutenberg where shelfCopy(of: version) != nil:
            return BookDetailAction(title: localized(hasBeenOpened(version) ? "繼續閱讀" : "開始閱讀"), systemImage: "book",
                                    isEnabled: actions.action == nil,
                                    detail: resumeDetail, action: { read(version) })
        case .opdsEntry, .webDAVFile, .gutenberg:
            return BookDetailAction(title: localized(libraryCopy?.lastOpenedDate == nil ? "開始閱讀" : "繼續閱讀"),
                                    systemImage: "book",
                                    isBusy: actions.action == .read || gutenbergLoads[version.nodeKey]?.isLoading == true,
                                    isEnabled: canActOnLibraryItem, detail: resumeDetail,
                                    action: { begin(.read) })
        case .copy, .aozora:
            return BookDetailAction(title: localized(hasBeenOpened(version) ? "繼續閱讀" : "開始閱讀"), systemImage: "book",
                                    isEnabled: actions.action == nil,
                                    detail: resumeDetail, action: { read(version) })
        case .moduleBook:
            return BookDetailAction(title: localized(hasBeenOpened(version) ? "繼續閱讀" : "開始閱讀"), systemImage: "book",
                                    isBusy: actions.action == .read, isEnabled: actions.action == nil,
                                    detail: resumeDetail, action: { read(version) })
        }
    }

    /// How far the copy 繼續閱讀 opens is read. Every version this page draws itself is a
    /// file (EPUB, TXT, PDF) whose spine items are not its chapters, so it is a share.
    private var resumeDetail: String? {
        BookDetailResume.detail(chapterIndex: nil, progress: readingCopy?.currentPosition)
    }

    /// 加入書架 for the version shown; 已在書架 once its copy is on the shelf. A work with no
    /// source to read keeps the button, disabled beside 開始閱讀, rather than losing it
    /// (maintainer, 2026-11-14).
    private var secondaryAction: BookDetailAction? {
        let unavailable = BookDetailAction(title: localized("加入書架"), systemImage: "plus", isEnabled: false,
                                           dimsWhenUnavailable: true, action: {})
        guard let version = selected else { return unavailable }
        let added = BookDetailAction(title: localized("已在書架"), systemImage: "checkmark", isEnabled: false, action: {})
        switch version.opening {
        case .copy(let id):
            return copy(id)?.isInBookshelf == true ? added : nil
        case .bibliographic:
            return unavailable
        case .onlineBook:
            // Drawn by the source's own page instead (see `page`).
            return nil
        case .gutenberg where shelfCopy(of: version) != nil:
            return added
        case .opdsEntry, .webDAVFile, .gutenberg:
            if libraryCopy?.isInBookshelf == true { return added }
            return BookDetailAction(title: localized("加入書架"), systemImage: "plus",
                                    isBusy: actions.action == .addToShelf, isEnabled: canActOnLibraryItem,
                                    action: { begin(.addToShelf) })
        case .aozora(let work):
            if shelfCopy(of: version) != nil { return added }
            return BookDetailAction(title: localized("加入書架"), systemImage: "plus",
                                    isBusy: actions.action == .addToShelf, isEnabled: actions.action == nil,
                                    action: { addAozoraToShelf(work) })
        case .moduleBook(let book):
            if shelfCopy(of: version) != nil { return added }
            return BookDetailAction(title: localized("加入書架"), systemImage: "plus",
                                    isBusy: actions.action == .addToShelf, isEnabled: actions.action == nil,
                                    action: { addModuleBookToShelf(book) })
        }
    }

    // MARK: Content

    @ViewBuilder
    private var status: some View {
        if let action = actions.action {
            VStack(spacing: DSSpacing.sm) {
                ProgressView(action.progressTitle)
                Button(localized("取消"), role: .cancel) { actions.cancel() }
            }
            .frame(maxWidth: .infinity)
        }
        if let message = actions.message {
            Text(message)
                .font(DSFont.subheadline)
                .foregroundStyle(actions.failed ? DSColor.destructive : DSColor.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, DSSpacing.lg)
        }
    }

    @ViewBuilder
    private var gutenbergStatus: some View {
        if let selected, case .gutenberg(let book) = selected.opening, case .failed(let message) = gutenbergLoads[selected.nodeKey] {
            VStack(spacing: DSSpacing.sm) {
                Text(message)
                    .font(DSFont.subheadline)
                    .foregroundStyle(DSColor.destructive)
                Button(localized("重試")) { Task { await loadGutenberg(book, key: selected.nodeKey) } }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, DSSpacing.lg)
        }
    }

    private var infoItems: [BookDetailInfoItem] {
        guard let version = selected else { return [] }
        var result = contributorItems(version)
        if let item = libraryItem(of: version), let format = selectedFormat(of: version) {
            result.append(BookDetailInfoItem(
                id: "format", label: localized("格式"), value: formatLabel(format),
                choice: item.formats.count > 1 ? BookDetailInfoChoice(
                    options: item.formats.map { .init(id: $0.id, title: formatLabel($0)) },
                    selection: Binding(get: { format.id }, set: { id in
                        formatIDs[version.nodeKey] = id
                        actions.clearMessage()
                    })) : nil))
            if let size = format.size, size > 0 {
                result.append(BookDetailInfoItem(id: "size", label: localized("檔案大小"),
                                                 value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file)))
            }
        }
        if case .aozora(let work) = version.opening {
            // 青空文庫's bibliography, which stood under 簡介 until it moved here (2026-10-12).
            let bibliography: [(id: String, label: String, value: String)] = [
                ("subtitle", localized("副標題"), work.subtitle), ("yomi", localized("讀音"), work.yomi),
                ("basis", localized("底本"), work.source), ("publisher", localized("出版社"), work.sourcePublisher),
                ("published", localized("公開日"), work.published), ("kana", localized("文字遣い種別"), work.kanaStyle),
            ]
            result += bibliography.filter { !$0.value.isEmpty }.map {
                BookDetailInfoItem(id: $0.id, label: $0.label, value: $0.value)
            }
        }
        result += colophonItems(cataloguedSource: { if case .aozora = version.opening { true } else { false } }())
        return result
    }

    /// The shown copy's colophon, as its package names it (Aozora plan, Task 19): a converted
    /// 青空文庫 text's 底本, 初出, 入力 and 校正. A catalogue version already has its 底本 row.
    /// Only a converted 青空文庫 text: other packages also name a `dc:source` (Project
    /// Gutenberg's is its own URL), which is no 底本.
    private func colophonItems(cataloguedSource: Bool) -> [BookDetailInfoItem] {
        guard shownCopy?.aozora != nil else { return [] }
        let rows: [(field: MetadataField, label: String)] = [
            (.printedSource, localized("底本")), (.firstAppearance, localized("初次發表")),
            (.transcribers, localized("版權頁：輸入")), (.proofreaders, localized("校對")),
        ]
        return rows.compactMap { row in
            guard !(cataloguedSource && row.field == .printedSource),
                  let value = copySidecar.first(where: { $0.field == row.field })?.value else { return nil }
            let text = switch value {
            case .text(let single): single
            case .texts(let names): names.joined(separator: "、")
            case .number, .date: ""
            }
            guard !text.isEmpty else { return nil }
            return BookDetailInfoItem(id: "colophon.\(row.field.rawValue)", label: row.label, value: text)
        }
    }

    /// 來源, on the hero's panel: the version shown, switched in place from its name's menu when
    /// the work has others. The work's own page searches the enabled sources on its own (7b-2) —
    /// what it finds joins the menu, and how the search stands is beside the name (maintainer,
    /// 2026-10-17: it is automatic, so no 「尋找可用來源」 of its own); with nothing to say of the
    /// search, how many sources the work has. Not on the page a reader opened: it shows that
    /// reader's book only (decision 32).
    private func heroSource(_ version: WorkDetailRoute) -> BookDetailHeroSource {
        var choice = versionChoice(version)
        var source = BookDetailHeroSource(name: sourceName(of: version), choice: choice,
                                          count: versions.count > 1 ? versions.count : nil, facts: sourceFacts(version))
        guard readerContext == nil else { return source }
        let status = searchStatus
        let followUp: (title: String, action: () -> Void)? = switch finder.state {
        case .done(more: true): (localized("繼續搜索"), { finder.resume() })
        case .failed: (localized("重試"), findSources)
        case .idle, .searching, .done, .noSources: nil
        }
        if choice != nil {
            // In the menu, under the versions.
            choice?.extra = followUp
            source.choice = choice
        } else {
            source.followUp = followUp
        }
        if !status.isEmpty { source.status = status }
        return source
    }

    /// What is known of the file the version reads: its format and size.
    private func sourceFacts(_ version: WorkDetailRoute) -> [String] {
        guard libraryItem(of: version) != nil, let format = selectedFormat(of: version) else { return [] }
        var facts = [formatLabel(format)]
        if let size = format.size, size > 0 {
            facts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        return facts
    }

    /// How the automatic search stands: 「搜尋來源配置中…」, 「找到 2 個來源」, nothing yet.
    private var searchStatus: String {
        libraryIsUnread ? localized("無法讀取來源配置資料") : finder.state.findSourcesValue(added: versions.count - listed.count, versionsLoaded: versionsLoaded,
                                      hasReadable: WorkVersions.primary(in: versions) != nil)
    }

    /// What the page's own search looks for.
    private enum OpenSearch {
        /// The work's versions, and the work in its other form with them.
        case versions
        /// Its other form alone (檢視有聲書, 檢視書籍).
        case otherForm
    }

    /// The page searches once its versions are read (maintainer, 2026-11-14: a book source's
    /// page too, one search more for 檢視有聲書): the work's own page for its versions; a book
    /// source's for the other form alone, since its 換源 searches for itself. Not a reader's
    /// page, which shows that reader's book only.
    ///
    /// A book source's page that 搜索 opened does not search: 搜索 has just asked every source,
    /// and a second fan-out beside it is what `Technotes/iOS17SearchWatchdogPostmortem.md`
    /// keeps out of that path. Every source is asked, not only those of the other kind: a
    /// book's kind is inferred book by book (`OnlineBook.inferredContentKind`), and a text
    /// source can list an audiobook.
    private var openSearch: OpenSearch? {
        guard readerContext == nil, versionsLoaded, let selected else { return nil }
        if onlineBook(of: selected) == nil { return .versions }
        return searchResults.isEmpty && searchVersions.isEmpty ? .otherForm : nil
    }

    /// The work in its other form, as the first source found has it: 檢視有聲書 on a book's page,
    /// 檢視書籍 on an audiobook's. The page that shows it opens the book on top of itself.
    private var otherFormCard: BookDetailOtherForm? {
        guard readerContext == nil, let other = finder.otherForm.first else { return nil }
        let shown = versions.map(\.summary.title) + versions.compactMap { onlineBook(of: $0)?.name }
        let by = other.summary.authors.joined(separator: "、")
        return BookDetailOtherForm(
            titles: Set(shown + [title, route.summary.title]),
            title: localized(other.record.contentKind == .audio ? "檢視有聲書" : "檢視書籍"),
            cover: .reference(other.summary.cover, session: HomeCardContent.session(for: other.opening, connections: .shared)),
            isSquare: other.record.contentKind == .audio,
            lines: [by, sourceName(of: other)].filter { !$0.isEmpty },
            work: other)
    }

    /// The search asked for did not start: the source library cannot be read.
    @State private var libraryIsUnread = false

    private func findSources() { findSources(onOpen: false, keepsVersions: finder.keepsVersions) }

    private func findSources(onOpen: Bool, keepsVersions: Bool = true) {
        // A version that reads stays shown, whatever the search finds. With none, the first book
        // found is shown instead (`WorkSourceFinder.shownOnFinding`, maintainer, 2026-10-24).
        if chosen == nil, let selected, selected.isReadable { chosen = selected.nodeKey }
        finder.setPresentationActive(scenePhase == .active)
        if onOpen {
            finder.findOnOpen(route, sources: BookSourceStore.shared.sources, keepsVersions: keepsVersions)
        } else {
            guard BookSourceStore.shared.ensureLoaded() else {
                libraryIsUnread = true
                BookSourceStore.shared.whenLoaded { _ in
                    guard libraryIsUnread else { return }
                    findSources(onOpen: false, keepsVersions: keepsVersions)
                }
                BookSourceStore.shared.whenRead { _ in }
                return
            }
            libraryIsUnread = false
            finder.find(route, sources: BookSourceStore.shared.sources, keepsVersions: keepsVersions)
        }
    }

    /// The work's versions, `version` selected; nil when it is the only one. A book-source
    /// version's page lists the others in its 換源 sheet.
    private func versionChoice(_ version: WorkDetailRoute) -> BookDetailInfoChoice? {
        guard versions.count > 1 else { return nil }
        return BookDetailInfoChoice(
            options: versions.map { .init(id: $0.nodeKey.pickerID, title: optionTitle($0)) },
            selection: Binding(get: { version.nodeKey.pickerID }, set: { id in
                chosen = versions.first { $0.nodeKey.pickerID == id }?.nodeKey
                actions.clearMessage()
            }))
    }

    private func optionTitle(_ version: WorkDetailRoute) -> String {
        [sourceName(of: version), status(of: version)].compactMap { $0 }.joined(separator: " · ")
    }

    /// What a library item offers besides reading and shelving: 編輯遠端資料, and the library's
    /// record of where the reader is. 下載供離線閱讀, the library's own web page and the note on
    /// what reading and shelving do were taken off on 2026-10-12 (maintainer: this page is where
    /// the book is read, not the library's control panel).
    /// Nothing at all when the item offers none of them, so no empty gap is left in the page.
    @ViewBuilder
    private func libraryActions(_ version: WorkDetailRoute, item: RemoteLibraryItem) -> some View {
        let unsupported = selectedFormat(of: version)?.isSupported != true
        let editable = writeCapabilities.map { $0.canEditMetadata || $0.canMove } ?? false
        let syncedCopy: ReadingBook? = if connections.connection(id: item.connectionID)?.syncProgress == true,
                                          selectedFormat(of: version)?.fileExtension == "epub",
                                          // Not the copy 目錄 made ahead of reading: nothing of it was read.
                                          let copy = libraryCopy, copy.isInBookshelf || copy.lastOpenedDate != nil { copy } else { nil }
        if unsupported || editable || syncedCopy != nil {
            VStack(alignment: .leading, spacing: 0) {
                if unsupported {
                    Label(localized("此格式暫不支援閱讀"), systemImage: "doc.badge.ellipsis")
                        .font(DSFont.body)
                        .foregroundStyle(DSColor.textSecondary)
                        .frame(minHeight: DSLayout.minimumTapTarget)
                }
                if editable {
                    WorkDetailActionRow(title: localized("編輯遠端資料"), systemImage: "pencil") { pushed = .editor }
                        .disabled(actions.action != nil)
                }
                if let book = syncedCopy {
                    CalibreProgressStatusView(bookID: book.id, service: dependencies.calibreProgress)
                        .padding(.top, editable || unsupported ? DSSpacing.md : 0)
                }
            }
            .padding(.horizontal, DSSpacing.lg)
        }
    }

    /// The description of the version shown (decision 33): a shelf copy's, by `CopyMetadata`
    /// (the reader's own, its file's, then its library's, the item's newest, as they are; one
    /// filled from another place in 中繼資料語言偏好推薦's script); else the library item's own,
    /// else what the card had, in that script, or that it has none in it (2026-10-25).
    private var intro: MetadataDisplay.Blurb? {
        let itemText = selected.flatMap(libraryItem(of:))?.summary
        if let copy = shownCopy {
            return store.copyMetadata(of: copy, sidecar: copySidecar, liveIntro: itemText, display: readingDisplay).intro
                .map { $0.isUnavailable ? .unavailable($0.text) : .text($0.text) }
        }
        // A module book whose list gives no description: its own page's (`detail`, format 3.0.2).
        let listed = (itemText ?? route.summary.blurb).flatMap { $0.isEmpty ? nil : $0 }
        let text = listed ?? moduleDetail.detail.flatMap { $0.intro.isEmpty ? nil : $0.intro }
        return readingDisplay.blurb(text)
    }

    /// The shelf copy of the version shown: the copy itself, or a library item's copy.
    private var shownCopy: ReadingBook? {
        guard let selected else { return nil }
        if case .copy(let id) = selected.opening { return copy(id) }
        return shelfCopy(of: selected)
    }

    // MARK: Versions

    private func sourceName(of version: WorkDetailRoute) -> String {
        switch version.opening {
        case .copy(let id): copySourceName(version.record.key, copy: copy(id))
        case .opdsEntry(_, let id), .webDAVFile(_, let id):
            connections.connection(id: id)?.name ?? id
        case .gutenberg: localized("Project Gutenberg")
        case .aozora: localized("青空文庫")
        case .moduleBook(let book): moduleTitle(book.reference.moduleID)
        case .onlineBook(let frozen): frozen.book.sourceName
        case .bibliographic: FilledMetadata.providerName(version.record.key.instance)
        }
    }

    /// Where a copy on the shelf came from: 「書架」 names only a book that is the copy alone
    /// (an imported file), never one taken from a library or a source (maintainer, 2026-10-12).
    private func copySourceName(_ key: SourceItemKey, copy: ReadingBook?) -> String {
        switch key.instance.type {
        case .aozora: localized("青空文庫")
        case .gutenberg: localized("Project Gutenberg")
        case .opds, .calibre, .webDAV: connections.connection(id: key.instance.id)?.name ?? localized("書架")
        case .bookSource:
            copy?.bookSourceId.flatMap { BookSourceStore.shared.source(id: $0)?.bookSourceName }
                .flatMap { $0.isEmpty ? nil : $0 } ?? localized("書架")
        case .module: moduleTitle(key.instance.id)
        case .library, .bibliographic: localized("書架")
        }
    }

    /// A module's title, or 模組 once it was removed.
    private func moduleTitle(_ id: String) -> String {
        RuleModuleLibrary.shared.installed(id: id)?.module.title ?? localized("模組")
    }

    private func status(of version: WorkDetailRoute) -> String? {
        if case .copy(let id) = version.opening {
            return copy(id).map(BookshelfAccessibility.readingStatus(for:))
        }
        if case .bibliographic = version.opening { return localized("只有資料") }
        if !version.isReadable { return localized("此格式暫不支援閱讀") }
        return store.copyLookup().status(for: version.record.key)?.title
    }

    private func hasBeenOpened(_ version: WorkDetailRoute) -> Bool {
        if case .copy(let id) = version.opening { return copy(id)?.lastOpenedDate != nil }
        return store.copyLookup().copies(for: version.record.key).contains { $0.lastOpenedDate != nil }
    }

    /// A copy by id, from the shelf's memoized lookup rather than a scan of every record.
    private func copy(_ id: UUID) -> ReadingBook? {
        store.copyLookup().copies(for: .copy(id)).first
    }

    /// The copy 開始閱讀／繼續閱讀 opens for the version shown: its progress is the page's.
    /// A public library's book has one copy, found by the book alone, so a Gutenberg book's
    /// is read without its catalog entry (offline too); another library's is the copy of the
    /// format shown.
    private var readingCopy: ReadingBook? {
        guard let version = selected else { return nil }
        switch version.opening {
        case .copy(let id): return copy(id)
        case .aozora, .moduleBook: return readCopy(of: version.record.key)
        case .gutenberg: return shelfCopy(of: version) ?? libraryCopy
        case .opdsEntry, .webDAVFile: return libraryCopy
        case .onlineBook, .bibliographic: return nil
        }
    }

    /// The copy a reader pushed from this page reads.
    private func readCopyID(_ push: WorkDetailPush) -> UUID? {
        switch push {
        case .reader(let id, _): id
        case .aozoraReader(let work): readCopy(of: SourceRecord.derived(from: work).key)?.id
        case .editor, .work, .series, .aozoraClassification, .reviews, .authorPage, .genre, .moduleTag: nil
        }
    }

    /// The copy a version is read from, on the shelf or not: one read without adding stays
    /// off the shelf and is read again (2026-10-13).
    private func readCopy(of key: SourceItemKey) -> ReadingBook? {
        let copies = store.copyLookup().copies(for: key)
        return copies.first(where: \.isInBookshelf) ?? copies.first
    }

    private func shelfCopy(of version: WorkDetailRoute) -> ReadingBook? {
        store.copyLookup().copies(for: version.record.key).first(where: \.isInBookshelf)
    }

    // MARK: Library items

    /// The library item a version reads from: an OPDS entry's or a WebDAV file's from the
    /// version, a Gutenberg book's once its catalog entry is read; an edit replaces either.
    private func libraryItem(of version: WorkDetailRoute) -> RemoteLibraryItem? {
        if let item = items[version.nodeKey] { return item }
        switch version.opening {
        case .opdsEntry(let entry, let connectionID):
            return RemoteLibraryBookRoute(entry: entry, connectionID: connectionID).item
        case .webDAVFile(let entry, let connectionID):
            return RemoteLibraryBookRoute(entry: entry, connectionID: connectionID).item
        case .copy, .gutenberg, .aozora, .onlineBook, .moduleBook, .bibliographic:
            return nil
        }
    }

    private func selectedFormat(of version: WorkDetailRoute) -> RemoteLibraryFormat? {
        guard let item = libraryItem(of: version) else { return nil }
        if let id = formatIDs[version.nodeKey], let format = item.formats.first(where: { $0.id == id }) { return format }
        // The format of the copy on the shelf, which this version stands for (`WorkVersions.merge`).
        if let copy = shelfCopy(of: version),
           let format = item.formats.first(where: { copy.remoteSource?.matches(item: item, format: $0) == true }) {
            return format
        }
        return RemoteLibraryBrowsePresentation.preferredFormat(in: item)
    }

    /// The copy of the shown library item in the format shown, as its library page had it.
    private var libraryCopy: ReadingBook? {
        guard let version = selected, let item = libraryItem(of: version), let format = selectedFormat(of: version) else {
            return nil
        }
        return dependencies.remoteLibrary.book(for: item, format: format, store: store)
    }

    private var canActOnLibraryItem: Bool {
        guard let version = selected else { return false }
        return selectedFormat(of: version)?.isSupported == true && actions.action == nil
    }

    private func formatLabel(_ format: RemoteLibraryFormat) -> String {
        let name = format.displayName.isEmpty ? String(format.mimeType.prefix(120)) : format.displayName
        return format.isSupported ? name : name + " · " + localized("不支援")
    }

    /// What showing a version needs first: a Gutenberg book's catalog entry, a 青空文庫 work's
    /// catalog for its credits, a library connection's write capabilities.
    private func prepare(_ version: WorkDetailRoute?) async {
        writeCapabilities = nil
        guard let version else { return }
        switch version.opening {
        case .gutenberg(let book):
            if items[version.nodeKey] == nil { await loadGutenberg(book, key: version.nodeKey) }
        case .aozora:
            if aozora.catalog == nil { await aozora.load() }
        case .opdsEntry(_, let connectionID), .webDAVFile(_, let connectionID):
            do {
                writeCapabilities = try await dependencies.remoteLibraryWriting.capabilities(connectionID: connectionID, directoryURL: nil)
            } catch {
                // Reading does not wait on it: 編輯遠端資料 is left out, as the library page did.
                AppLogger.network("Remote library write capabilities failed", error: SourceFailure.loggable(error),
                                  context: ["connection": connectionID])
            }
        case .copy, .onlineBook, .moduleBook, .bibliographic:
            break
        }
    }

    /// Reads a Gutenberg book's catalog entry through the store's own page model, the one
    /// fetch path, and keeps its item for the buttons.
    private func loadGutenberg(_ book: GutenbergBook, key: SourceItemKey) async {
        gutenbergLoads[key] = .loading
        let model = GutenbergBookPageModel(book: book)
        await model.load()
        if let detail = model.detail {
            items[key] = detail.item
            gutenbergAuthors[key] = detail.authors
            gutenbergLoads[key] = nil
        } else if let message = model.errorMessage {
            gutenbergLoads[key] = .failed(message)
        } else {
            // Cancelled with the page: nothing to show.
            gutenbergLoads[key] = nil
        }
    }

    // MARK: Actions

    private func read(_ version: WorkDetailRoute) {
        switch version.opening {
        case .copy(let id):
            openCopy(id)
        case .aozora(let work):
            if let book = readCopy(of: version.record.key) {
                openCopy(book.id)
                return
            }
            if openBookWindow != nil {
                // The window opens on a copy already made; the page waits for it, as for a module's book.
                actions.begin(.read) { [dependencies, store] in
                    openCopy(try await dependencies.aozoraLibrary.readingCopy(work: work, store: store).id)
                    return nil
                }
            } else if let readerStack {
                readerStack.push(.aozora(work), from: pagePath) { offerToShelve(readCopyID(.aozoraReader(work))) }
            } else {
                pushed = .aozoraReader(work)
            }
        case .gutenberg:
            if let book = shelfCopy(of: version) {
                openCopy(book.id)
                return
            }
            begin(.read)
        case .opdsEntry, .webDAVFile:
            begin(.read)
        case .moduleBook(let book):
            if let copy = readCopy(of: version.record.key) {
                openCopy(copy.id)
                return
            }
            // Its table of contents is read first: the reader opens a copy that has one.
            actions.begin(.read) { [dependencies, store] in
                openCopy(try await dependencies.moduleBooks.readingCopy(book, store: store).id)
                return nil
            }
        case .onlineBook, .bibliographic:
            // Read from the source's own page (see `page`); a bibliographic record has nothing
            // to read.
            break
        }
    }

    private func addAozoraToShelf(_ work: AozoraWork) {
        actions.begin(.addToShelf) { [dependencies, store] in
            _ = try await dependencies.aozoraLibrary.addToShelf(work: work, store: store)
            return localized("已加入書架")
        }
    }

    private func addModuleBookToShelf(_ book: ModuleBook) {
        actions.begin(.addToShelf) { [dependencies, store] in
            _ = try await dependencies.moduleBooks.addToShelf(book, store: store)
            return localized("已加入書架")
        }
    }

    private func openCopy(_ id: UUID) {
        // From a reader, its own book is read in that reader.
        if let readerContext, id == readerContext.bookId {
            readerContext.continueReading(nil)
            return
        }
        if opensAudiobookPlayer(id) { return }
        pushReader(id)
    }

    private func pushReader(_ id: UUID, at target: ReaderTOCTarget? = nil) {
        if let openBookWindow {
            openBookWindow(id, at: target) { offerToShelve(id) }
        } else if let readerStack {
            readerStack.push(.book(id, target), from: pagePath) { offerToShelve(id) }
        } else {
            pushed = .reader(id, target)
        }
    }

    /// Back from a reader, by its close button or a swipe: offer what was read to the shelf.
    private func offerToShelve(_ id: UUID?) {
        guard let id else { return }
        shelvePrompt = ReaderShelvePrompt.copy(id, in: store)
    }

    /// An audiobook's player grows out of the now-playing bar, as Apple Books opens one, rather
    /// than being pushed onto this page's stack.
    private func opensAudiobookPlayer(_ id: UUID) -> Bool {
        guard let book = store.readingBook(id: id) else { return false }
        return NowPlayingHub.shared.openIfAudiobook(book, store: store)
    }

    /// Reads or shelves the shown library item in the shown format.
    private func begin(_ action: RemoteLibraryActionModel.Action) {
        guard canActOnLibraryItem, let version = selected, let item = libraryItem(of: version),
              let format = selectedFormat(of: version) else { return }
        actions.begin(action, item: item, format: format, service: dependencies.remoteLibrary, store: store,
                      onRead: openCopy)
    }
}

private extension SourceItemKey {
    /// A `Picker` tag for 來源's menu.
    var pickerID: String { "\(instance.type.rawValue)|\(instance.id)|\(item)" }
}

/// One of a library item's further actions on its 作品詳情 (編輯遠端資料).
private struct WorkDetailActionRow: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(DSFont.body)
                .frame(maxWidth: .infinity, minHeight: DSLayout.minimumTapTarget, alignment: .leading)
                .contentShape(Rectangle())
        }
    }
}

extension WorkSourceFinder.State {
    /// 「尋找可用來源」's value. Before a search, a work with no readable version says so
    /// (AI 推薦 decision 4), once its versions are read: shelf copies arrive after the page opens.
    func findSourcesValue(added: Int, versionsLoaded: Bool, hasReadable: Bool) -> String {
        switch self {
        case .idle:
            versionsLoaded && !hasReadable ? localized("未找到可用來源") : ""
        case .searching:
            localized("搜尋來源配置中…")
        case .done:
            added > 0 ? String(format: localized("找到 %d 個來源"), added) : localized("未找到其他來源配置")
        case .failed:
            localized("搜索失敗")
        case .noSources:
            localized("沒有可用的來源配置，請先啟用來源配置")
        }
    }
}

#Preview("作品詳情") {
    let book = PublicLibraryCollection.chinese.books[0]
    NavigationStack {
        WorkDetailView(route: WorkDetailRoute(.gutenberg(book)))
    }
    .environmentObject(BookStore())
}

#Preview("作品詳情 · AI 推薦") {
    // An AI pick Open Library did not match: data only, its reason under 推薦理由.
    let record = SourceRecord(key: SourceItemKey(instance: AIRecommendationProvider.recordInstance, item: "十二國記"),
                              title: "十二國記", authors: ["小野不由美"], language: nil, contentKind: .text,
                              identifiers: [], copyID: nil, acquisitions: [.viewOnly])
    NavigationStack {
        WorkDetailView(route: WorkDetailRoute(
            record: record,
            summary: WorkSummary(title: "十二國記", authors: ["小野不由美"], cover: .generated(seed: "十二國記"),
                                 blurb: nil, language: nil, contentKind: .text),
            opening: .bibliographic,
            recommendationReason: "你最近讀了不少架空奇幻，這部以十二個國家為舞台的群像小說節奏紮實。"))
    }
    .environmentObject(BookStore())
}

#Preview("作品詳情 · WebDAV") {
    let entry = WebDAVBrowseClient.Entry(url: URL(string: "https://dav.example.com/books/三體.epub")!, name: "三體.epub",
                                         isDirectory: false, size: 1_048_576, etag: nil, lastModified: nil)
    NavigationStack {
        if let route = WorkDetailRoute(webDAV: entry, connectionID: "preview", root: URL(string: "https://dav.example.com/books/")!) {
            WorkDetailView(route: route)
        }
    }
    .environmentObject(BookStore())
}

#Preview("作品詳情 · 來源") {
    // 來源 on the hero's panel: after the automatic search found a source, and when it failed.
    @Previewable @State var version = "local"
    let versions = BookDetailInfoChoice(options: [.init(id: "local", title: "本機"), .init(id: "a", title: "書山聚合 · 可閱讀")],
                                        selection: $version)
    let read = BookDetailAction(title: localized("開始閱讀"), systemImage: "book", action: {})
    let shelve = BookDetailAction(title: localized("加入書架"), systemImage: "plus", action: {})
    ScrollView {
        VStack(spacing: DSSpacing.xl) {
            BookDetailHero(artworkShape: .book, cover: GeneratedBookCover(title: "無名之書", author: "佚名"),
                           title: "無名之書", author: "佚名", meta: "", primary: read, secondary: shelve,
                           source: BookDetailHeroSource(name: "本機", choice: versions,
                                                        status: String(format: localized("找到 %d 個來源"), 1),
                                                        facts: ["EPUB", "2.1 MB"]))
            BookDetailHero(artworkShape: .book, cover: GeneratedBookCover(title: "無名之書", author: "佚名"),
                           title: "無名之書", author: "佚名", meta: "", primary: read, secondary: shelve,
                           source: BookDetailHeroSource(name: "本機", status: localized("搜索失敗"),
                                                        followUp: (localized("重試"), {})))
        }
    }
}

#Preview("作品詳情 · 版權頁") {
    // A converted 青空文庫 text's colophon, as `colophonItems` adds it under 來源.
    ScrollView {
        BookDetailInfoSection(items: [
            BookDetailInfoItem(id: "source", label: localized("來源"), value: "本機"),
            BookDetailInfoItem(id: "colophon.printedSource", label: localized("底本"),
                               value: "「筑摩全集類聚版　夏目漱石全集第十巻」筑摩書房 1972（昭和47）年1月10日第1刷発行"),
            BookDetailInfoItem(id: "colophon.firstAppearance", label: localized("初次發表"), value: "「雑誌」1900年1月号"),
            BookDetailInfoItem(id: "colophon.transcribers", label: localized("版權頁：輸入"), value: "Nana ohbe"),
            BookDetailInfoItem(id: "colophon.proofreaders", label: localized("校對"), value: "米田進"),
        ])
    }
}
