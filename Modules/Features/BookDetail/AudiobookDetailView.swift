import Combine
import SwiftUI
import os.log

/// On-device routing diagnostics (Console.app, category `audioroute`): one line per
/// detail-page tap showing every signal the audio/text routing decision used.
private let audioRouteLog = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.yuedu.app", category: "audioroute")

// MARK: - Audiobook Detail (unified audiobook landing page)

/// Everything an audiobook detail page pushes, through its one `navigationDestination`.
private enum AudiobookDetailPush: Hashable {
    /// A genre link's category, or 同題材's 查看全部.
    case category(ExploreCategoryReference)
    /// A 同題材 book.
    case book(OnlineBook)
    /// The author's page.
    case author(AuthorPageRequest)
    /// A genre the source has no category of: the source's books for it.
    case tag(SourceTagPage)
    /// 讀者評論, every review the section showed the first of.
    case reviews(WorkReviewSet)
}

/// Dedicated detail page for audiobooks. Audiobooks must NOT fall into the text-book
/// `OnlineBookView`; this is the single UI every audiobook lands on regardless of
/// whether the signal comes from `bookSourceType == 1` or a per-book aggregate-source
/// payload such as `tab=听书`.
struct AudiobookDetailView: View {
    /// Aggregated search book when opened from search; `nil` from a single-source context (Discover).
    private let searchBook: SearchBook?
    private let onRemoveFromShelf: (() -> Void)?
    /// Hands a confirmed switch to a non-audio source to `OnlineBookDetailDestination`,
    /// which replaces this page with the text detail page.
    private let onSourceKindChange: ((BookOrigin) -> Void)?
    /// On 作品詳情, the work's versions: 換源 lists the others first, and picking one switches
    /// the page to it (unified library 5f-3). `nil` elsewhere.
    private let workVersions: BookDetailInfoChoice?

    @State private var currentBook: OnlineBook
    @State private var pushed: AudiobookDetailPush?
    @StateObject private var genres = SourceGenreLinks()
    /// 讀者評論 and 作者其他作品, as every detail page has them (maintainer, 2026-11-14: the same
    /// sections whatever the source).
    @StateObject private var reviews = WorkReviewsModel()
    @StateObject private var authorWorks = AuthorWorksModel()
    @EnvironmentObject var bookStore: BookStore
    // DismissAction is repeatedly replaced by iOS 17 while a page is pushed above this
    // detail (a genre's category, a 同題材 book). Its stable binding avoids a navigation
    // layout loop, as on `OnlineBookView`.
    @Environment(\.presentationMode) private var presentationMode
    @Environment(\.appDependencies) private var dependencies
    private var gs: GlobalSettings { GlobalSettings.shared }
    private var source: BookSource? { BookSourceStore.shared.source(id: currentBook.sourceId) }

    @State private var chapters: [OnlineChapterRef] = []
    @State private var loading = false
    @State private var loadError: String? = nil
    @State private var detailInfo: OnlineBook? = nil
    @State private var loadedRuntimeVariables: [String: String]? = nil
    @State private var introExpanded = false
    @State private var addingToShelf = false
    @State private var addedBookId: UUID? = nil
    @State private var sourceCallBackTap: SourceCallBackTapRequest?
    @State private var activePlayerBookId: UUID? = nil
    @State private var alreadyInShelf = false
    /// The shelved copy's sidecar values, read once per copy for its description.
    @State private var copySidecar: [MetadataValue] = []
    @State private var openingPlayer = false
    @State private var showPlayer = false
    @State private var showSourcePicker = false
    @State private var showChapterList = false
    @State private var pendingChapterSelection: Int?
    @State private var confirmsRemoval = false
    @State private var showsSourceVariableEditor = false
    @State private var showsBookVariableEditor = false
    @State private var showsMoreChooser = false
    @State private var introActionRequest: BookIntroActionRequest?
    /// Chosen in the source sheet; applied once the sheet has dismissed.
    @State private var pendingOrigin: BookOrigin?
    /// A source of another content kind, waiting for the user's confirmation.
    @State private var kindMismatchOrigin: BookOrigin?
    /// A version of the work chosen in the source sheet; applied once the sheet has dismissed.
    @State private var pendingVersion: String?

    // MARK: Init

    /// Single-source entry (Discover).
    init(
        book: OnlineBook,
        onRemoveFromShelf: (() -> Void)? = nil,
        onSourceKindChange: ((BookOrigin) -> Void)? = nil,
        workVersions: BookDetailInfoChoice? = nil
    ) {
        self.searchBook = nil
        self.onRemoveFromShelf = onRemoveFromShelf
        self.onSourceKindChange = onSourceKindChange
        self.workVersions = workVersions
        _currentBook = State(
            initialValue: OnlineBookDetailPresentationPolicy.sanitized(book)
        )
    }

    /// Search entry — opens `initialOrigin` when given, otherwise the first audio
    /// origin, then falls back to the first origin.
    init(
        searchBook: SearchBook,
        initialOrigin: BookOrigin? = nil,
        onRemoveFromShelf: (() -> Void)? = nil,
        onSourceKindChange: ((BookOrigin) -> Void)? = nil,
        workVersions: BookDetailInfoChoice? = nil
    ) {
        self.searchBook = searchBook
        self.onRemoveFromShelf = onRemoveFromShelf
        self.onSourceKindChange = onSourceKindChange
        self.workVersions = workVersions
        if let origin = initialOrigin
            ?? searchBook.preferredOrigin(for: .audio)
            ?? searchBook.origins.first {
            let selectedIntro = searchBook.detailIntro(for: origin)
            _currentBook = State(initialValue: OnlineBook(
                id: SearchResultDetailIdentity.onlineBookID(
                    searchBookID: searchBook.id,
                    originID: origin.id
                ),
                name: searchBook.name, author: searchBook.author,
                intro: selectedIntro.isEmpty
                    ? searchBook.detailIntro
                    : selectedIntro,
                coverUrl: origin.coverUrl,
                bookUrl: origin.bookUrl, tocUrl: origin.tocUrl,
                wordCount: origin.wordCount, lastChapter: origin.lastChapter,
                kind: origin.kind, sourceId: origin.sourceId,
                sourceName: origin.sourceName, runtimeVariables: origin.runtimeVariables))
        } else {
            _currentBook = State(initialValue: OnlineBook(
                id: SearchResultDetailIdentity.onlineBookID(
                    searchBookID: searchBook.id,
                    originID: nil
                ),
                name: searchBook.name, author: searchBook.author,
                intro: "", coverUrl: "", bookUrl: "", tocUrl: "",
                wordCount: "", lastChapter: "", kind: "",
                sourceId: searchBook.id, sourceName: ""))
        }
    }

    private var sourceName: String {
        let name = currentBook.sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        if let s = source?.bookSourceName, !s.isEmpty { return s }
        return localized("未知來源配置")
    }

    private var canSwitchSource: Bool {
        (searchBook?.origins.count ?? 0) > 1
    }

    // MARK: Display fallbacks (detail overrides search result, never with placeholders)

    private var displayName: String {
        if let d = detailInfo?.name.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty { return d }
        let b = currentBook.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return b.isEmpty ? localized("未知書名") : b
    }

    private var displayAuthor: String {
        if let d = detailInfo?.author.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty { return d }
        let b = currentBook.author.trimmingCharacters(in: .whitespacesAndNewlines)
        return b.isEmpty ? localized("未知作者") : b
    }

    private var displayCoverUrl: String {
        if let d = detailInfo?.coverUrl.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty { return d }
        return currentBook.coverUrl
    }

    /// The book on the shelf this page shows, while it is on the shelf.
    private var shelvedCopy: ReadingBook? {
        guard alreadyInShelf, let id = addedBookId else { return nil }
        return bookStore.shelfRecord(id: id)
    }

    /// What the page shows of the book: a shelved copy's own title, author and description
    /// (5f-4d, decisions 32–33: the reader's edits come first), else the source's.
    /// `displayName`, `displayAuthor` and `displayIntro` stay the source's, for its scripts
    /// and for what a shelf add writes.
    private var shownMetadata: (name: String, author: String, intro: CopyMetadata.Intro?) {
        guard let copy = shelvedCopy.map({ bookStore.copyMetadata(of: $0, sidecar: copySidecar, liveIntro: displayIntro,
                                                                   display: .current) }) else {
            let intro = displayIntro.isEmpty ? nil : CopyMetadata.Intro(text: displayIntro, isEdited: false, isSourcesOwn: true)
            return (displayName, displayAuthor, intro)
        }
        return (copy.title ?? displayName, copy.author ?? displayAuthor, copy.intro)
    }

    private var displayIntro: String {
        if let detail = detailInfo?.intro, !detail.isEmpty {
            return detail
        }
        return currentBook.intro
    }

    private var displayLatestChapter: String {
        if let d = detailInfo?.lastChapter.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty {
            return d
        }
        return currentBook.lastChapter.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var tags: [String] {
        OnlineBookMetadataFormatter.tags(
            detailKind: detailInfo?.kind,
            fallbackKind: currentBook.kind
        )
    }

    private var resolvedTOCURL: String? {
        if let detailed = detailInfo?.tocUrl.trimmingCharacters(in: .whitespacesAndNewlines), !detailed.isEmpty {
            return detailed
        }
        let fallback = currentBook.tocUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        return fallback.isEmpty ? nil : fallback
    }

    private var resolvedRuntimeVariables: [String: String]? {
        loadedRuntimeVariables ?? detailInfo?.runtimeVariables ?? currentBook.runtimeVariables
    }

    // MARK: Body

    var body: some View {
        let shown = shownMetadata
        return BookDetailScaffold(title: shown.name, compactAction: playAction,
                                  onRefresh: { await load(forceRefresh: true) }) {
            BookDetailHero(
                artworkShape: .square,
                cover: coverArtwork(shown),
                title: shown.name,
                author: shown.author,
                meta: BookDetailMainGenre.main(of: tags).joined(),
                primary: playAction,
                secondary: shelfAction,
                authorActions: sourceCallBacks == nil ? sourceLinks.authorActions(shown.author) : [],
                sourceGestures: sourceCallBacks?.gestures,
                links: sourceCallBacks == nil ? sourceLinks.links(for: tags) : [],
                // 檢視有聲書／檢視書籍: the book as its own source's page, as a 同題材 book opens.
                openOtherForm: { work in
                    if case .onlineBook(let frozen) = work.opening { pushed = .book(frozen.book) }
                },
                source: heroSource
            )
        } content: {
            if let intro = shown.intro {
                BookDetailIntroSection(
                    text: intro.text,
                    isExpanded: $introExpanded,
                    baseURL: intro.isSourcesOwn ? currentBook.bookUrl : nil,
                    onAction: introAction(isSourcesOwn: intro.isSourcesOwn),
                    readsSourceFormats: intro.isSourcesOwn,
                    isUnavailable: intro.isUnavailable,
                    links: sourceCallBacks == nil ? sourceLinks.links(for: tags) : []
                )
            }
            BookDetailChapterSection(
                title: localized("章節"),
                chapters: chapters,
                isLoading: loading,
                errorMessage: loadError,
                latestChapter: displayLatestChapter,
                onRetry: { load() },
                onShowAll: { showChapterList = true },
                preview: .latestAndResume(resumeIndex: resumeChapterIndex > 0 ? resumeChapterIndex : nil)
            ) { offset, chapter in
                BookDetailChapterRow(
                    title: BookDetailChapterTitle.display(chapter, offset: offset),
                    caption: String(format: localized("第 %d 章"), offset + 1),
                    isLocked: chapter.isVip || chapter.isPay,
                    trailing: .play,
                    action: { play(chapterIndex: offset) }
                )
            }
            BookDetailReviewsSection(reviews: reviews.reviews, onShowAll: { pushed = .reviews($0) })
            BookDetailRelatedSection(
                related: genres.related,
                choices: genres.choices,
                onChoose: { title in
                    guard let key = genreLoadKey else { return }
                    Task { await genres.choose(title, key: key, source: source, tags: tags, book: currentBook) }
                },
                onShowAll: { pushed = .category($0) },
                onSelect: { pushed = .book($0) },
                onRetry: {
                    guard let key = genreLoadKey else { return }
                    Task { await genres.retryRelated(key: key, source: source, tags: tags, book: currentBook) }
                }
            )
            BookDetailAuthorWorksSection(
                state: authorWorks.state,
                onShowAll: sourceCallBacks == nil ? sourceLinks.authorActions(shown.author).first?.action : nil,
                onSelect: { route in
                    if case .onlineBook(let frozen) = route.opening { pushed = .book(frozen.book) }
                },
                onRetry: { Task { await authorWorks.retry(authorWorksRequest, store: bookStore) } }
            )
            // 作品資訊 last: the first half serves reading and finding more (2026-10-12).
            BookDetailInfoSection(items: infoItems)
        }
        .environment(\.locale, Locale(identifier: gs.localeIdentifier))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                BookDetailMoreMenu(
                    hasSource: source != nil,
                    onSetSourceVariable: { showsSourceVariableEditor = true },
                    onSetBookVariable: { showsBookVariableEditor = true },
                    onOpenChooser: { showsMoreChooser = true },
                    sourceActions: sourceMenuActions
                )
            }
        }
        .bookDetailMoreChooser(
            isPresented: $showsMoreChooser,
            onSetSourceVariable: { showsSourceVariableEditor = true },
            onSetBookVariable: { showsBookVariableEditor = true },
            sourceActions: sourceMenuActions
        )
        .sourceCallBackTaps($sourceCallBackTap)
        .bookIntroActions($introActionRequest) { load() }
        .bookVariableEditors(
            source: source,
            showsSourceVariable: $showsSourceVariableEditor,
            showsBookVariable: $showsBookVariableEditor,
            bookVariable: { BookCustomVariable.value(in: effectiveRuntimeVariables) },
            onSaveBookVariable: saveBookVariable
        )
        .sheet(isPresented: $showSourcePicker, onDismiss: resolvePendingOrigin) {
            if canSwitchSource, let searchBook {
                AdaptiveSheetContainer(maxWidth: DSLayout.readableListWidth) {
                    SourcePickerSheet(
                        searchBook: searchBook,
                        currentOrigin: currentOrigin,
                        otherVersions: otherWorkVersions,
                        onSelectVersion: { id in pendingVersion = id },
                        onSelectOrigin: { origin in pendingOrigin = origin }
                    )
                }
            } else {
                AdaptiveSheetContainer(maxWidth: DSLayout.readableListWidth) {
                    SourceSearchSheet(
                        query: currentBook.name,
                        author: currentBook.author,
                        currentSourceId: currentBook.sourceId,
                        currentBookURL: currentBook.bookUrl,
                        kind: .audio,
                        currentSourceName: currentBook.sourceName,
                        currentLastChapter: currentBook.lastChapter,
                        otherVersions: otherWorkVersions,
                        onSelectVersion: { id in pendingVersion = id },
                        onSelectOrigin: { origin in pendingOrigin = origin }
                    )
                }
            }
        }
        .sourceKindMismatchAlert(origin: $kindMismatchOrigin, onConfirm: applyOrigin)
        .sheet(isPresented: $showChapterList, onDismiss: {
            guard let chapterIndex = pendingChapterSelection else { return }
            pendingChapterSelection = nil
            play(chapterIndex: chapterIndex)
        }) {
            // The app's one 目錄, the reader's; it closes itself on a pick, and the chapter plays
            // once it is gone.
            ReaderTOCView(
                detailChapters: chapters, bookID: addedBookId,
                current: resumeChapterIndex > 0 ? resumeChapterIndex : nil,
                accessory: .play, isPresented: $showChapterList,
                onSelect: { offset in pendingChapterSelection = offset }
            )
        }
        .navigationDestination(item: $pushed) { push in
            switch push {
            case .category(let reference):
                BookDetailCategoryPage(reference: reference)
                    .environmentObject(bookStore)
            case .book(let book):
                BookDetailRelatedBookDestination(book: book)
                    .environmentObject(bookStore)
            case .author(let request):
                AuthorPageView(request: request).environmentObject(bookStore)
            case .tag(let page):
                SourceTagWorksPage(page: page).environmentObject(bookStore)
            case .reviews(let reviews):
                WorkReviewsPage(reviews: reviews)
            }
        }
        // The player's own 加入書架 shelves the book while it is up; this page learns of it
        // only once the player has gone.
        .fullScreenCover(isPresented: $showPlayer, onDismiss: checkAlreadyInShelf) {
            if let bid = activePlayerBookId {
                if bookStore.books.contains(where: { $0.id == bid }) {
                    BookReaderView(bookId: bid).environmentObject(bookStore)
                } else {
                    // This page is the book's page: the player's cover and 作品詳情 come back to it.
                    AudiobookReaderView(bookId: bid, detailIsPresenter: true).environmentObject(bookStore)
                }
            }
        }
        // The same, for the player opened out of the now-playing bar: it has gone once the bar
        // has folded it away.
        .onReceive(NowPlayingHub.shared.$isPlayerOpen.dropFirst().filter { !$0 }) { _ in
            checkAlreadyInShelf()
        }
        .onAppear {
            checkAlreadyInShelf()
            if chapters.isEmpty, loadError == nil { load() }
        }
        .task(id: shelvedCopy?.id) { copySidecar = shelvedCopy.map(bookStore.copyIntroValues(of:)) ?? [] }
        .task(id: genreLoadKey) {
            guard let key = genreLoadKey else { return }
            await genres.load(key: key, source: source, tags: tags, book: currentBook)
        }
        .task(id: reviewsQuery) { await reviews.load(reviewsQuery) }
        .task(id: authorWorksRequest) { await authorWorks.load(authorWorksRequest, store: bookStore) }
    }

    // MARK: Genres and author

    /// What 讀者評論 asks the modules about. An audiobook's reviews are its book's: the modules
    /// list books, so the work is asked for as one.
    private var reviewsQuery: WorkReviewQuery? {
        guard displayName != localized("未知書名") else { return nil }
        return WorkReviewQuery(title: displayName, authors: [displayAuthor], contentKind: .text)
    }

    /// What 作者其他作品 is read for: the source and the author, once the chapters have loaded or
    /// failed, as 同題材 waits. Not for a book that names no author.
    private var authorWorksRequest: AuthorWorksRequest? {
        guard !(loading || (chapters.isEmpty && loadError == nil)),
              let author = WorkMatchKey.knownAuthors([displayAuthor]).first else { return nil }
        return .source(sourceID: currentBook.sourceId, author: author, title: displayName, bookURL: currentBook.bookUrl)
    }

    /// What the genre links and 同題材 are read for: the source, the genres and the book. Nil
    /// until the chapters have loaded or failed: the source's categories are read after them,
    /// never in the way of the page's own loading, and with the genres the detail gives.
    private var genreLoadKey: String? {
        guard !(loading || (chapters.isEmpty && loadError == nil)) else { return nil }
        return ([source?.bookSourceUrl ?? "", currentBook.bookUrl] + tags).joined(separator: "\u{1F}")
    }

    /// The genre and author taps, for a source that does not take them itself.
    private var sourceLinks: BookDetailSourceLinks {
        BookDetailSourceLinks(source: source, genres: genres, openCategory: { pushed = .category($0) },
                              openTag: { pushed = .tag($0) }, openAuthor: { pushed = .author($0) })
    }

    // MARK: Hero

    /// A shelved copy's own artwork, custom cover included, as the shelf draws it; else the
    /// source's cover.
    @ViewBuilder
    private func coverArtwork(_ shown: (name: String, author: String, intro: CopyMetadata.Intro?)) -> some View {
        if let copy = shelvedCopy {
            HomeCoverArtwork(cover: .shelf(copy), title: shown.name,
                             author: shown.author == localized("未知作者") ? "" : shown.author,
                             size: CGSize(width: DSLayout.bookDetailSquareArtworkSide, height: DSLayout.bookDetailSquareArtworkSide))
        } else {
            sourceCoverArtwork
        }
    }

    private var sourceCoverArtwork: some View {
        BookCoverImage(
            coverURL: displayCoverUrl,
            title: displayName,
            author: displayAuthor == localized("未知作者") ? "" : displayAuthor,
            sourceBaseURL: source?.bookSourceUrl,
            sourceHeaders: source?.parsedHeaders ?? [:]
        )
    }

    private var playAction: BookDetailAction {
        BookDetailAction(
            title: resumeChapterIndex > 0 ? localized("繼續播放") : localized("開始播放"),
            systemImage: "play.fill",
            isBusy: openingPlayer,
            isEnabled: !chapters.isEmpty && !addingToShelf,
            detail: resumeChapterIndex > 0 ? BookDetailResume.detail(chapterIndex: resumeChapterIndex, progress: nil) : nil,
            action: { play(chapterIndex: resumeChapterIndex) }
        )
    }

    private var shelfAction: BookDetailAction {
        BookDetailAction(
            // The shelf's state, not what a tap does: a tap asks before it takes the book off.
            title: alreadyInShelf
                ? localized("已在書架")
                : (addingToShelf ? localized("加入中…") : localized("加入書架")),
            systemImage: alreadyInShelf ? "checkmark" : "plus",
            isBusy: addingToShelf,
            isEnabled: !chapters.isEmpty,
            removalConfirmation: BookDetailRemovalConfirmation(isPresented: $confirmsRemoval, onConfirm: removeFromShelf),
            action: {
                if alreadyInShelf { confirmsRemoval = true } else { addToShelfOnly() }
            }
        )
    }

    private var infoItems: [BookDetailInfoItem] {
        var items: [BookDetailInfoItem] = []
        if !chapters.isEmpty {
            items.append(BookDetailInfoItem(
                id: "chapters", label: localized("章節"), value: chapters.count.formatted()
            ))
        }
        return items
    }

    /// 來源, on the hero's panel: the source played from, whose name opens 換源.
    private var heroSource: BookDetailHeroSource {
        BookDetailHeroSource(
            name: sourceName, switchAction: { showSourcePicker = true },
            facts: [localized("線上")] + (chapters.isEmpty ? [] : [String(format: localized("%d 章"), chapters.count)])
        )
    }

    /// The runtime variables the next play, shelf add or fetch will carry.
    private var effectiveRuntimeVariables: [String: String]? {
        if alreadyInShelf, let id = addedBookId,
           let shelved = bookStore.books.first(where: { $0.id == id }) {
            return shelved.runtimeVariables
        }
        return resolvedRuntimeVariables
    }

    /// A 簡介 button or image: its script runs against this page's book.
    /// `book` as this page's source scripts see it (簡介 buttons, `callBackJs`).
    private var sourceScriptBook: ReaderHTMLUtilities.LegadoSourceActionContext.BookSnapshot {
        .detailPage(
            name: displayName,
            author: displayAuthor,
            coverURL: displayCoverUrl,
            bookURL: currentBook.bookUrl,
            tocURL: resolvedTOCURL ?? currentBook.bookUrl,
            intro: displayIntro,
            runtimeVariables: effectiveRuntimeVariables ?? [:]
        )
    }

    /// 「更多」's items for this book's source (`BookDetailSourceMenuActions`).
    private var sourceMenuActions: BookDetailSourceMenuActions? {
        BookDetailSourceMenuActions(source: source, book: sourceScriptBook, callBacks: sourceCallBacks)
    }

    /// The taps and menu items a source that listens for events takes (legado `SourceCallBack`).
    private var sourceCallBacks: BookDetailSourceCallBacks? {
        BookDetailSourceCallBacks(
            source: source,
            book: sourceScriptBook,
            runtimeVariables: effectiveRuntimeVariables ?? [:],
            labels: tags,
            shelfBookId: addedBookId,
            bookStore: bookStore,
            send: { sourceCallBackTap = $0 }
        )
    }

    /// The intro's link actions, run only for an intro the source wrote itself.
    private func introAction(isSourcesOwn: Bool) -> ((BookIntroAction) -> Void)? {
        let action: (BookIntroAction) -> Void = requestIntroAction
        return isSourcesOwn ? action : nil
    }

    private func requestIntroAction(_ action: BookIntroAction) {
        guard let source else { return }
        introActionRequest = BookIntroActionRequest(
            action: action,
            source: source,
            book: sourceScriptBook,
            runtimeVariables: effectiveRuntimeVariables ?? [:]
        )
    }

    /// Legado's 設置書籍變量: write `custom` into every runtime-variable map this page
    /// carries forward, and into the shelf record when the book is on the shelf.
    private func saveBookVariable(_ value: String) {
        currentBook.runtimeVariables = BookCustomVariable.merged(value, into: currentBook.runtimeVariables)
        if let loaded = loadedRuntimeVariables {
            loadedRuntimeVariables = BookCustomVariable.merged(value, into: loaded)
        }
        if detailInfo != nil {
            detailInfo?.runtimeVariables = BookCustomVariable.merged(value, into: detailInfo?.runtimeVariables)
        }
        if alreadyInShelf, let id = addedBookId,
           let shelved = bookStore.books.first(where: { $0.id == id }) {
            bookStore.updateBookRuntimeVariables(
                bookId: id,
                variables: BookCustomVariable.merged(value, into: shelved.runtimeVariables)
            )
        }
    }

    /// The search-result origin this page shows, for the source sheet's checkmark.
    private var currentOrigin: BookOrigin? {
        searchBook?.origins.first {
            $0.sourceId == currentBook.sourceId && $0.bookUrl == currentBook.bookUrl
        }
    }

    /// Resume from the saved audio position when this book is already on the shelf.
    private var resumeChapterIndex: Int {
        guard let id = addedBookId ?? existingShelfBookId(),
              let book = bookStore.books.first(where: { $0.id == id })
        else { return 0 }
        return min(max(0, book.audioChapterIndex), max(0, chapters.count - 1))
    }

    // MARK: Load (detail + TOC via the shared fetcher API)

    /// Runs after the source sheet has dismissed, so the confirmation alert is not
    /// presented over a sheet that is still leaving.
    private func resolvePendingOrigin() {
        if let version = pendingVersion {
            pendingVersion = nil
            workVersions?.selection.wrappedValue = version
            return
        }
        guard let origin = pendingOrigin else { return }
        pendingOrigin = nil
        if DetailSourceKind.kind(of: origin, in: searchBook)
            != DetailSourceKind.kind(of: currentBook, in: searchBook) {
            kindMismatchOrigin = origin
        } else {
            applyOrigin(origin)
        }
    }

    /// The work's versions besides the one this page shows.
    private var otherWorkVersions: [BookDetailInfoChoice.Option] {
        guard let workVersions else { return [] }
        return workVersions.options.filter { $0.id != workVersions.selection.wrappedValue }
    }

    private func applyOrigin(_ origin: BookOrigin) {
        if DetailPageKind.of(origin, in: searchBook) != .audio,
           let onSourceKindChange {
            onSourceKindChange(origin)
            return
        }
        switchToOrigin(origin)
    }

    private func switchToOrigin(_ origin: BookOrigin) {
        let newBook: OnlineBook
        if let searchBook {
            newBook = OnlineBook(detailOrigin: origin, in: searchBook)
        } else {
            newBook = OnlineBook(detailOrigin: origin, name: currentBook.name, author: currentBook.author)
        }
        guard newBook.sourceId != currentBook.sourceId
            || newBook.bookUrl != currentBook.bookUrl else { return }

        currentBook = newBook
        detailInfo = nil
        chapters = []
        loadError = nil
        loadedRuntimeVariables = nil
        addedBookId = nil
        activePlayerBookId = nil
        alreadyInShelf = false
        introExpanded = false
        checkAlreadyInShelf()
        load()
    }

    private func isCurrentRequest(_ request: OnlineBook) -> Bool {
        request.sourceId == currentBook.sourceId
            && ChangeSourceCache.urlKey(request.bookUrl)
                == ChangeSourceCache.urlKey(currentBook.bookUrl)
    }

    private func load() {
        Task { await load(forceRefresh: false) }
    }

    /// - Parameter forceRefresh: reads the chapter list from the site again (下拉刷新).
    private func load(forceRefresh: Bool) async {
        guard let source else { loadError = localized("來源配置已被刪除"); return }
        loading = true
        loadError = nil
        let request = currentBook
        do {
            var tocURL = request.bookUrl
            var runtimeVars = request.runtimeVariables
            var detailPage: BookDetailPage?
            // With chapters on screen, the new details wait for their list: its address and the
            // chapters belong together.
            var refreshedInfo: OnlineBook?
            if !request.bookUrl.isEmpty {
                let pkg = try await dependencies.bookSourceFetcher.fetchBookInfoPackage(
                    url: request.bookUrl, source: source, runtimeVariables: runtimeVars,
                    knownBook: request)
                runtimeVars = Self.mergedRuntimeVariables(runtimeVars, pkg.runtimeVariables)
                await MainActor.run {
                    guard isCurrentRequest(request) else { return }
                    let info = OnlineBookDetailPresentationPolicy.sanitized(pkg.onlineBook)
                    if chapters.isEmpty { detailInfo = info } else { refreshedInfo = info }
                }
                if !pkg.tocUrl.isEmpty { tocURL = pkg.tocUrl }
                detailPage = pkg.onlineBook.detailPage
            }
            let tocPkg = try await dependencies.bookSourceFetcher.fetchTOCPackage(
                tocUrl: tocURL, source: source, runtimeVariables: runtimeVars,
                onFirstPageReady: nil, forceRefresh: forceRefresh, detailPage: detailPage)
            runtimeVars = Self.mergedRuntimeVariables(runtimeVars, tocPkg.runtimeVariables)
            await MainActor.run {
                guard isCurrentRequest(request) else { return }
                loading = false
                // No chapter where there were some is a page that did not parse (a check page), not
                // an emptied book: what plays now stays, with its variables.
                guard !tocPkg.chapters.isEmpty || chapters.isEmpty else {
                    AppLogger.parse("⟐ detail refresh found no chapters, kept the list", context: ["book": request.bookUrl])
                    return
                }
                if let refreshedInfo { detailInfo = refreshedInfo }
                chapters = tocPkg.chapters
                loadedRuntimeVariables = runtimeVars
            }
        } catch {
            await MainActor.run {
                guard isCurrentRequest(request) else { return }
                AppLogger.error("[Audiobook] detail load failed", error: error, context: ["book": request.bookUrl])
                // A refresh that fails keeps the chapters on screen.
                if chapters.isEmpty { loadError = error.localizedDescription }
                loading = false
            }
        }
    }

    private static func mergedRuntimeVariables(
        _ base: [String: String]?,
        _ next: [String: String]?
    ) -> [String: String]? {
        var merged = base ?? [:]
        if let next {
            merged.merge(next) { _, new in new }
        }
        return merged.isEmpty ? nil : merged
    }

    // MARK: Play

    private func existingShelfBookId() -> UUID? {
        bookStore.onlineBook(
            sourceId: currentBook.sourceId, bookInfoURL: currentBook.bookUrl)?.id
    }

    private func checkAlreadyInShelf() {
        addedBookId = existingShelfBookId()
        alreadyInShelf = addedBookId != nil
    }

    private func removeFromShelf() {
        guard alreadyInShelf, let bookId = addedBookId else { return }
        if let onRemoveFromShelf {
            onRemoveFromShelf()
        } else {
            presentationMode.wrappedValue.dismiss()
        }
        if let shelved = bookStore.readingBook(id: bookId) {
            SourceCallBackService.notify(.delBookShelf, book: shelved)
        }
        bookStore.delete(bookId: bookId)
        addedBookId = nil
        activePlayerBookId = nil
        alreadyInShelf = false
    }

    private func addToShelfOnly() {
        guard !alreadyInShelf, !addingToShelf, !chapters.isEmpty, let source else { return }
        addingToShelf = true
        // One book per work: an audiobook already on the shelf from another source switches to
        // this one rather than being added twice (`ShelfWorkService`).
        let copy = ShelfWorkService.OnlineCopy(
            name: displayName,
            author: displayAuthor == localized("未知作者") ? "" : displayAuthor,
            sourceId: source.id,
            bookInfoURL: currentBook.bookUrl,
            tocURL: resolvedTOCURL,
            coverUrl: displayCoverUrl,
            runtimeVariables: resolvedRuntimeVariables,
            contentKind: .audio,
            chapters: chapters)
        Task { @MainActor in
            defer { addingToShelf = false }
            do {
                let outcome = try await ShelfWorkService(store: bookStore, dependencies: dependencies).add(copy)
                addedBookId = outcome.book.id
                activePlayerBookId = outcome.book.id
                alreadyInShelf = true
                if case .alreadyOnShelf = outcome { return }
                SourceCallBackService.notify(.addBookShelf, book: outcome.book)
            } catch {
                loadError = error.localizedDescription
            }
        }
    }

    private func preparePlayerCoverFallback(bookId: UUID, source: BookSource) {
        AudiobookPlayer.shared.prepareCoverFallback(
            bookId: bookId,
            coverUrl: displayCoverUrl,
            sourceBaseURL: source.bookSourceUrl,
            sourceHeaders: source.parsedHeaders
        )
    }

    private func transientAudiobook(
        source: BookSource,
        runtimeVariables: [String: String]?,
        chapterIndex: Int
    ) -> ReadingBook {
        var book = ReadingBook(
            title: displayName,
            author: displayAuthor == localized("未知作者") ? "" : displayAuthor,
            source: currentBook.bookUrl,
            contentFilename: "")
        book.isOnline = true
        book.contentPipelineKind = .audio
        book.bookSourceId = source.id
        book.bookInfoURL = currentBook.bookUrl
        book.tocURL = resolvedTOCURL
        book.runtimeVariables = runtimeVariables
        book.onlineChapters = chapters.map { chapter in
            var sanitized = chapter
            sanitized.title = ReaderHTMLUtilities.displayText(fromHTMLFragment: chapter.title)
            return sanitized
        }
        book.audioChapterIndex = chapterIndex
        return book
    }

    /// Open playback. Only the explicit "加入書架" action creates a permanent shelf item.
    private func play(chapterIndex: Int) {
        guard !chapters.isEmpty, let source, !openingPlayer else { return }
        openingPlayer = true

        let runtimeVars = resolvedRuntimeVariables
        if let existing = existingShelfBookId() {
            addedBookId = existing
            alreadyInShelf = true
            bookStore.updateOnlineBookContentKind(bookId: existing, kind: .audio)
            bookStore.updateOnlineChapters(
                bookId: existing,
                chapters: chapters,
                runtimeVariables: runtimeVars
            )
            bookStore.updateAudioPosition(
                bookId: existing, chapter: chapterIndex, time: 0,
                totalChapters: chapters.count, forceSave: true)
            preparePlayerCoverFallback(bookId: existing, source: source)
            activePlayerBookId = existing
            openingPlayer = false
            // The player grows out of the now-playing bar, as Apple Books opens an audiobook;
            // under a sheet or a cover, this page presents it over itself.
            if let book = bookStore.readingBook(id: existing),
               NowPlayingHub.shared.openAudiobookPlayer(book, store: bookStore) {
                return
            }
            showPlayer = true
        } else {
            let transient = transientAudiobook(
                source: source,
                runtimeVariables: runtimeVars,
                chapterIndex: chapterIndex
            )
            preparePlayerCoverFallback(bookId: transient.id, source: source)
            activePlayerBookId = transient.id
            // Listened to without being shelved, by a player that never enters the library:
            // only its name stays, for 搜索's 最近閱讀.
            OffShelfReadRecords.record(title: transient.title, author: transient.author, coverUrl: displayCoverUrl)
            openingPlayer = false
            // This page is the book's page: the player's cover and 作品詳情 come back to it.
            if NowPlayingHub.shared.openAudiobookPlayer(
                transient, store: bookStore, transient: true, fromDetailPage: true
            ) {
                return
            }
            AudiobookPlayer.shared.startTransient(book: transient, store: bookStore)
            showPlayer = true
        }
    }
}

// MARK: - Source-type routing helper

extension BookSourceStore {
    /// True when the source backing this id is a dedicated audiobook source.
    nonisolated func isAudiobookSource(id: UUID?) -> Bool {
        guard let id else { return false }
        return sources.first { $0.id == id }?.bookSourceType == 1
    }

    /// The kind that picks the book's detail page, logged as the routing diagnostic.
    nonisolated func routedContentKind(_ book: OnlineBook) -> OnlineBookContentKind {
        let source = sources.first { $0.id == book.sourceId }
        let kind = book.inferredContentKind(source: source)
        let modes = OnlineBookContentInference.sourceRuntimeModeMarkers(for: source)
        audioRouteLog.notice(
            "⟐ route \(book.name, privacy: .public) → \(String(describing: kind), privacy: .public) srcType=\(source?.bookSourceType ?? -1) modes=\(modes.joined(separator: ","), privacy: .public) vars=\(book.runtimeVariables?.keys.joined(separator: ",") ?? "-", privacy: .public) url=\(String(book.bookUrl.prefix(160)), privacy: .public)"
        )
        return kind
    }

    nonisolated func routedContentKind(_ searchBook: SearchBook) -> OnlineBookContentKind {
        let kind = searchBook.inferredContentKind(sourceStore: self)
        let origin = searchBook.origins.first
        let source = sources.first { $0.id == origin?.sourceId }
        audioRouteLog.notice(
            "⟐ route(search snapshot) \(searchBook.name, privacy: .public) → \(String(describing: kind), privacy: .public) origins=\(searchBook.origins.count) srcType=\(source?.bookSourceType ?? -1) url=\(String(origin?.bookUrl.prefix(160) ?? ""), privacy: .public)"
        )
        return kind
    }

    // Quiet variants for list/cover badges — the logging `routedContentKind` methods above are
    // routing diagnostics and must not fire per-cell while a list scrolls.
    nonisolated func isAudiobookForBadge(_ book: OnlineBook) -> Bool {
        book.inferredContentKind(source: sources.first { $0.id == book.sourceId }) == .audio
    }

    nonisolated func isAudiobookForBadge(_ searchBook: SearchBook) -> Bool {
        searchBook.inferredContentKind(sourceStore: self) == .audio
    }
}

#Preview {
    NavigationStack {
        AudiobookDetailView(book: OnlineBook(
            name: "斗羅大陸",
            author: "唐家三少",
            intro: "唐門外門弟子唐三，因偷學內門絕學為唐門所不容，跳崖明志卻來到了另一個世界——斗羅大陸。",
            coverUrl: "",
            bookUrl: "https://example.com/audiobook/1",
            tocUrl: "https://example.com/audiobook/1/toc",
            wordCount: "",
            lastChapter: "",
            kind: "玄幻",
            sourceId: UUID(),
            sourceName: "示範有聲來源配置"))
        .environmentObject(BookStore())
    }
}
