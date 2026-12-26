import SwiftUI

// MARK: - Online Book Detail + TOC

/// Everything a book-source detail page pushes, through its one `navigationDestination`.
private enum OnlineBookDetailPush: Hashable {
    case reader(UUID)
    /// A genre link's category, or 同題材's 查看全部.
    case category(ExploreCategoryReference)
    /// A 同題材 book.
    case book(OnlineBook)
    /// 讀者評論, every review the section showed the first of.
    case reviews(WorkReviewSet)
    /// The author's page.
    case author(AuthorPageRequest)
    /// A genre the source has no category of: the source's books for it.
    case tag(SourceTagPage)

    var readerID: UUID? {
        if case .reader(let id) = self { return id }
        return nil
    }
}

struct OnlineBookView: View {
    /// The aggregated search book, when opened from search — enables source switching (換源).
    /// `nil` when opened from a single-source context (e.g. Discover).
    private let searchBook: SearchBook?
    /// When opened from the reader, this is the shelf record whose source the detail page is
    /// editing. `OnlineBook` is only a presentation value, so changing its local state alone
    /// cannot update the reader's `ReadingBook`.
    private let sourceSwitchBookId: UUID?
    private let onRemoveFromShelf: (() -> Void)?
    /// Reader-owned details return to their retained reader instead of opening another.
    private let onContinueReading: ((Int?) -> Void)?
    /// Hands a confirmed switch to an audio source to `OnlineBookDetailDestination`,
    /// which replaces this page with the audiobook detail page. `nil` for the
    /// reader-owned detail, which commits every switch to its open reader's book.
    private let onSourceKindChange: ((BookOrigin) -> Void)?
    /// On 作品詳情, the work's versions: 換源 lists the others first, and picking one switches
    /// the page to it (unified library 5f-3). `nil` elsewhere.
    private let workVersions: BookDetailInfoChoice?

    @State private var currentBook: OnlineBook
    @EnvironmentObject var bookStore: BookStore
    // DismissAction is repeatedly replaced by iOS 17 while a reader is pushed
    // above this detail. Its stable binding avoids a navigation layout loop.
    @Environment(\.presentationMode) private var presentationMode
    @Environment(\.appDependencies) private var dependencies
    @Environment(\.openBookWindow) private var openBookWindow
    /// `WorkDetailView.readerStack`.
    private let readerStack: DetailReaderStack?
    /// The path this page is the end of (`DetailReaderStack.push`).
    @State private var pagePath: NavigationPath?
    @State private var pushed: OnlineBookDetailPush?
    @StateObject private var genres = SourceGenreLinks()
    /// 讀者評論: what a module's readers wrote about the book (`WorkReviews`).
    @StateObject private var reviews = WorkReviewsModel()
    /// 作者其他作品: the source's own search for the author (`AuthorWorksRequest.source`).
    @StateObject private var authorWorks = AuthorWorksModel()
    @State private var pendingChapterSelection: Int?

    private var gs: GlobalSettings { GlobalSettings.shared }
    private var source: BookSource? { BookSourceStore.shared.source(id: currentBook.sourceId) }

    @State private var chapters: [OnlineChapterRef] = []
    @State private var loadingTOC = false
    @State private var tocError: String? = nil
    @State private var addingToShelf = false
    @State private var openingReader = false
    @State private var addedBookId: UUID? = nil
    @State private var sourceCallBackTap: SourceCallBackTapRequest?
    @State private var showReader = false
    @State private var alreadyInShelf = false
    /// The shelved copy's sidecar values, read once per copy for its description.
    @State private var copySidecar: [MetadataValue] = []
    /// The chapter the shelf copy's reader left off in, for 「繼續閱讀　第 N 章」.
    @State private var resumeChapterIndex: Int?
    @State private var temporaryReaderBookId: UUID? = nil
    /// The book just read without adding, while 「加入書架？」 asks about it.
    @State private var shelvePrompt: ReadingBook?
    @State private var detailInfo: OnlineBook? = nil
    @State private var tocRuntimeVariables: [String: String]? = nil
    /// The chapters shown are a whole list, not a first page still loading: only those outlive a
    /// refresh that finds none.
    @State private var chaptersAreWhole = false
    @State private var pendingShelfSourceSwitch = false
    @State private var introExpanded = false
    @State private var showSourcePicker = false
    /// Chosen in the source sheet; applied once the sheet has dismissed.
    @State private var pendingOrigin: BookOrigin?
    /// A source of another content kind, waiting for the user's confirmation.
    @State private var kindMismatchOrigin: BookOrigin?
    /// A version of the work chosen in the source sheet; applied once the sheet has dismissed.
    @State private var pendingVersion: String?
    @State private var showChapterList = false
    @State private var confirmsRemoval = false
    @State private var showsSourceVariableEditor = false
    @State private var showsBookVariableEditor = false
    @State private var showsMoreChooser = false
    @State private var introActionRequest: BookIntroActionRequest?

    // MARK: Init

    /// Single-source entry (Discover). No source switching.
    init(
        book: OnlineBook,
        sourceSwitchBookId: UUID? = nil,
        onRemoveFromShelf: (() -> Void)? = nil,
        onContinueReading: ((Int?) -> Void)? = nil,
        onSourceKindChange: ((BookOrigin) -> Void)? = nil,
        workVersions: BookDetailInfoChoice? = nil,
        readerStack: DetailReaderStack? = nil
    ) {
        self.readerStack = readerStack
        self.searchBook = nil
        self.sourceSwitchBookId = sourceSwitchBookId
        self.onRemoveFromShelf = onRemoveFromShelf
        self.onContinueReading = onContinueReading
        self.onSourceKindChange = onSourceKindChange
        self.workVersions = workVersions
        _currentBook = State(
            initialValue: OnlineBookDetailPresentationPolicy.sanitized(book)
        )
    }

    /// Search entry — opens `initialOrigin` when given, otherwise the first origin;
    /// keeps the rest for 換源.
    init(
        searchBook: SearchBook,
        initialOrigin: BookOrigin? = nil,
        sourceSwitchBookId: UUID? = nil,
        onRemoveFromShelf: (() -> Void)? = nil,
        onContinueReading: ((Int?) -> Void)? = nil,
        onSourceKindChange: ((BookOrigin) -> Void)? = nil,
        workVersions: BookDetailInfoChoice? = nil,
        readerStack: DetailReaderStack? = nil
    ) {
        self.readerStack = readerStack
        self.searchBook = searchBook
        self.sourceSwitchBookId = sourceSwitchBookId
        self.onRemoveFromShelf = onRemoveFromShelf
        self.onContinueReading = onContinueReading
        self.onSourceKindChange = onSourceKindChange
        self.workVersions = workVersions
        if let origin = initialOrigin ?? searchBook.origins.first {
            _currentBook = State(initialValue: OnlineBook(detailOrigin: origin, in: searchBook))
        } else {
            _currentBook = State(initialValue: OnlineBook(
                id: SearchResultDetailIdentity.onlineBookID(
                    searchBookID: searchBook.id,
                    originID: nil
                ),
                name: searchBook.name, author: searchBook.author,
                intro: searchBook.detailIntro, coverUrl: searchBook.coverUrl,
                bookUrl: "", tocUrl: "", wordCount: "",
                lastChapter: searchBook.lastChapter, kind: searchBook.kind,
                sourceId: searchBook.id, sourceName: ""
            ))
        }
    }

    private var canSwitchSource: Bool {
        (searchBook?.origins.count ?? 0) > 1
    }

    // MARK: Resolved display values (detail page overrides search result)

    private var displayName: String {
        let d = detailInfo?.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = currentBook.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let d = d, !d.isEmpty { return d }
        return b.isEmpty ? localized("未知書名") : b
    }

    private var displayAuthor: String {
        let d = detailInfo?.author.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = currentBook.author.trimmingCharacters(in: .whitespacesAndNewlines)
        if let d = d, !d.isEmpty { return d }
        if !b.isEmpty { return b }
        let candidates = [
            detailInfo?.intro ?? "",
            currentBook.intro,
            detailInfo?.kind ?? "",
            currentBook.kind
        ].joined(separator: "\n")
        if let extracted = Self.extractAuthorFromText(candidates), !extracted.isEmpty {
            return extracted
        }
        return localized("未知作者")
    }

    private static func extractAuthorFromText(_ text: String) -> String? {
        guard !text.isEmpty else { return nil }
        let pattern = "作者[：:]\\s*([^\\s|、，,]+)"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text)
        else { return nil }
        return String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var displayCoverUrl: String {
        let d = detailInfo?.coverUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = currentBook.coverUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if let d = d, !d.isEmpty { return d }
        return b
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

    private var displayWordCount: String {
        OnlineBookMetadataFormatter.wordCount(
            detailValue: detailInfo?.wordCount,
            fallbackValue: currentBook.wordCount
        )
    }

    private var displayLatestChapter: String {
        let d = detailInfo?.lastChapter.trimmingCharacters(in: .whitespacesAndNewlines)
        if let d = d, !d.isEmpty { return d }
        return currentBook.lastChapter.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var sourceName: String {
        let name = currentBook.sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        if let s = source?.bookSourceName, !s.isEmpty { return s }
        return localized("未知來源配置")
    }

    /// Category string split into individual genre tags, junk filtered out.
    private var tags: [String] {
        OnlineBookMetadataFormatter.tags(
            detailKind: detailInfo?.kind,
            fallbackKind: currentBook.kind
        )
    }

    private var resolvedTOCURL: String? {
        let detailed = detailInfo?.tocUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if let detailed, !detailed.isEmpty { return detailed }
        let fallback = currentBook.tocUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        return fallback.isEmpty ? nil : fallback
    }

    // MARK: Body

    var body: some View {
        let shown = shownMetadata
        return BookDetailScaffold(
            title: shown.name,
            compactAction: readAction,
            onRefresh: { await loadTOC(forceRefresh: true) }
        ) {
            BookDetailHero(
                artworkShape: .book,
                cover: coverArtwork(shown),
                title: shown.name,
                author: shown.author,
                meta: BookDetailMainGenre.main(of: tags).joined(),
                primary: readAction,
                secondary: shelfAction,
                authorActions: authorActions(shown.author),
                sourceGestures: sourceCallBacks?.gestures,
                links: linksGenres ? sourceLinks.links(for: tags) : [],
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
                    links: linksGenres ? sourceLinks.links(for: tags) : []
                )
            }
            BookDetailChapterSection(
                title: localized("目錄"),
                chapters: chapters,
                isLoading: loadingTOC,
                errorMessage: tocError,
                latestChapter: displayLatestChapter,
                onRetry: { Task { await loadTOC() } },
                onShowAll: { showChapterList = true },
                preview: .latestAndResume(resumeIndex: resumeChapterIndex)
            ) { offset, chapter in
                BookDetailChapterRow(
                    title: BookDetailChapterTitle.display(chapter, offset: offset),
                    isLocked: chapter.isVip || chapter.isPay,
                    trailing: .disclosure,
                    action: { openReader(chapterIndex: chapter.index) }
                )
            }
            if onContinueReading == nil {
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
            }
            if onContinueReading == nil {
                BookDetailAuthorWorksSection(
                    state: authorWorks.state,
                    // The author's every book in the source: its search, as the author's name opens.
                    onShowAll: authorActions(shown.author).first?.action,
                    onSelect: { route in
                        if case .onlineBook(let frozen) = route.opening { pushed = .book(frozen.book) }
                    },
                    onRetry: { Task { await authorWorks.retry(authorWorksRequest, store: bookStore) } }
                )
            }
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
        .bookIntroActions($introActionRequest) { await loadTOC(forceRefresh: true) }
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
                        kind: DetailSourceKind.kind(of: currentBook, in: searchBook),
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
        .navigationDestination(item: $pushed) { push in
            switch push {
            case .reader(let id):
                BookReaderView(bookId: id)
                    .environmentObject(bookStore)
                    // SwiftUI owns this destination and its return path. Never attach
                    // the shelf's UIKit card driver to an Explore/Search route.
                    .environment(\.readerNavigator, nil)
                    .environment(\.readerUsesParentNavigationStack, true)
                    .navigationBarBackButtonHidden(true)
                    .reservingNavigationBackSwipe()
                    .onDisappear {
                        // Opening details above this reader also makes it disappear;
                        // only a removed reader route releases the trial book.
                        if pushed?.readerID == nil { readerDidClose() }
                    }
            case .category(let reference):
                BookDetailCategoryPage(reference: reference)
                    .environmentObject(bookStore)
            case .book(let book):
                BookDetailRelatedBookDestination(book: book)
                    .environmentObject(bookStore)
            case .reviews(let reviews):
                WorkReviewsPage(reviews: reviews)
            case .author(let request):
                AuthorPageView(request: request).environmentObject(bookStore)
            case .tag(let page):
                SourceTagWorksPage(page: page).environmentObject(bookStore)
            }
        }
        .readerShelvePrompt($shelvePrompt, onAdd: keepReadBook, onDecline: leaveReadBook)
        .fullScreenCover(isPresented: $showReader, onDismiss: readerDidClose) {
            // Audiobooks and videos keep their dedicated modal player.
            if let bid = addedBookId {
                BookReaderView(bookId: bid)
                    .environmentObject(bookStore)
                    .environment(\.readerNavigator, nil)
            }
        }
        .sheet(isPresented: $showChapterList, onDismiss: {
            guard let chapterIndex = pendingChapterSelection else { return }
            pendingChapterSelection = nil
            openReader(chapterIndex: chapterIndex)
        }) {
            // The app's one 目錄, the reader's; it closes itself on a pick, and the chapter opens
            // once it is gone.
            ReaderTOCView(
                detailChapters: chapters, bookID: addedBookId,
                current: resumeChapterIndex.flatMap { resume in chapters.firstIndex { $0.index == resume } },
                accessory: .disclosure, isPresented: $showChapterList,
                onSelect: { offset in pendingChapterSelection = chapters[offset].index }
            )
        }
        .onAppear {
            if pagePath == nil { pagePath = readerStack?.path.wrappedValue }
            checkAlreadyInShelf()
            if chapters.isEmpty { Task { await loadTOC() } }
        }
        .task(id: shelvedCopy?.id) { copySidecar = shelvedCopy.map(bookStore.copyIntroValues(of:)) ?? [] }
        // Read again when the reader moves the copy on, so coming back shows the new chapter.
        .task(id: shelvedCopy.map { "\($0.id)|\($0.currentPosition)" }) {
            guard let id = shelvedCopy?.id else { resumeChapterIndex = nil; return }
            resumeChapterIndex = await ReadingChapterPlace(store: bookStore, positionStore: dependencies.readingPositionStore)
                .resumeChapterIndex(of: id)
        }
        .task(id: reviewsQuery) { await reviews.load(reviewsQuery) }
        .task(id: authorWorksRequest) { await authorWorks.load(authorWorksRequest, store: bookStore) }
        .task(id: genreLoadKey) {
            guard let key = genreLoadKey else { return }
            await genres.load(key: key, source: source, tags: tags, book: currentBook)
        }
    }

    // MARK: Genres and author

    /// What 讀者評論 asks the modules about: the book as the source names it. The page a reader
    /// opened asks too (maintainer, 2026-11-17, #212: its readers' reviews must show).
    private var reviewsQuery: WorkReviewQuery? {
        // A book the source gave no name is 「未知書名」 on the page: nothing to ask by.
        guard displayName != localized("未知書名") else { return nil }
        return WorkReviewQuery(title: displayName, authors: [displayAuthor], contentKind: .text)
    }

    /// The author's name as a link to the author's page. None for a source that takes label taps
    /// itself, nor on the page a reader opened, where another book's page could open a second
    /// reader (decision 32).
    private func authorActions(_ author: String) -> [BookDetailAuthorAction] {
        guard sourceCallBacks == nil, onContinueReading == nil else { return [] }
        return sourceLinks.authorActions(author)
    }

    /// What 作者其他作品 is read for: the source and the author, once the chapters have loaded or
    /// failed, as 同題材 waits, so the search is never in the way of the page's own loading. Not
    /// on the page a reader opened (decision 32), nor for a book that names no author.
    private var authorWorksRequest: AuthorWorksRequest? {
        guard onContinueReading == nil, !(loadingTOC || (chapters.isEmpty && tocError == nil)),
              let author = WorkMatchKey.knownAuthors([displayAuthor]).first else { return nil }
        return .source(sourceID: currentBook.sourceId, author: author, title: displayName, bookURL: currentBook.bookUrl)
    }

    /// What the genre links and 同題材 are read for: the source, the genres and the book. Nil
    /// until the chapters have loaded or failed: the source's categories are read after them,
    /// never in the way of the page's own loading, and with the genres the detail gives.
    private var genreLoadKey: String? {
        guard onContinueReading == nil, !(loadingTOC || (chapters.isEmpty && tocError == nil)) else { return nil }
        return ([source?.bookSourceUrl ?? "", currentBook.bookUrl] + tags).joined(separator: "\u{1F}")
    }

    /// Whether the genres are links: not for a source that takes label taps itself, and not on
    /// the page a reader opened, where another book's page could open a second reader
    /// (decision 32). That page has no 同題材 either.
    private var linksGenres: Bool { sourceCallBacks == nil && onContinueReading == nil }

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
                             size: CGSize(width: DSLayout.bookDetailCoverWidth, height: DSLayout.bookDetailCoverHeight))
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

    private var readAction: BookDetailAction {
        BookDetailAction(
            title: openingReader
                ? localized("打開中…")
                : (alreadyInShelf ? localized("繼續閱讀") : localized("立即閱讀")),
            systemImage: "book.fill",
            isBusy: openingReader,
            isEnabled: !chapters.isEmpty && !addingToShelf,
            detail: openingReader ? nil : BookDetailResume.detail(chapterIndex: resumeChapterIndex,
                                                                  progress: shelvedCopy?.currentPosition),
            action: { openReader() }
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

    /// 來源, on the hero's panel: the source read from, whose name opens 換源, then what is
    /// known of the book there: its chapters and its length, rounded (maintainer, 2026-11-12:
    /// the length is said on the panel, in 萬, not listed exactly among 作品資訊).
    private var heroSource: BookDetailHeroSource {
        var facts = [localized("線上")]
        if !chapters.isEmpty { facts.append(String(format: localized("%d 章"), chapters.count)) }
        if let length = OnlineBookMetadataFormatter.roundedWordCount(displayWordCount,
                                                                     locale: Locale(identifier: gs.localeIdentifier)) {
            facts.append(length)
        }
        return BookDetailHeroSource(name: sourceName, switchAction: { showSourcePicker = true }, facts: facts)
    }

    /// The runtime variables the next fetch, shelf add or reader open will carry.
    private var effectiveRuntimeVariables: [String: String]? {
        if alreadyInShelf, let id = addedBookId,
           let shelved = bookStore.books.first(where: { $0.id == id }) {
            return shelved.runtimeVariables
        }
        return tocRuntimeVariables ?? detailInfo?.runtimeVariables ?? currentBook.runtimeVariables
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
        if let toc = tocRuntimeVariables {
            tocRuntimeVariables = BookCustomVariable.merged(value, into: toc)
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

    // MARK: Logic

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
        if DetailPageKind.of(origin, in: searchBook) != .book,
           let onSourceKindChange {
            onSourceKindChange(origin)
            return
        }
        switchToOrigin(origin)
    }

    /// Switch to a different source (origin) and reload the detail + TOC from scratch.
    private func switchToOrigin(_ origin: BookOrigin) {
        let newBook: OnlineBook
        if let searchBook {
            newBook = OnlineBook(detailOrigin: origin, in: searchBook)
        } else {
            newBook = OnlineBook(detailOrigin: origin, name: currentBook.name, author: currentBook.author)
        }
        guard newBook.sourceId != currentBook.sourceId
            || newBook.bookUrl != currentBook.bookUrl else { return }

        pendingShelfSourceSwitch = sourceSwitchBookId != nil
        currentBook = newBook
        detailInfo = nil
        tocRuntimeVariables = nil
        chapters = []
        chaptersAreWhole = false
        tocError = nil
        addedBookId = nil
        alreadyInShelf = false
        introExpanded = false
        checkAlreadyInShelf()
        Task { await loadTOC() }
    }

    private func isCurrentRequest(_ request: OnlineBook) -> Bool {
        request.sourceId == currentBook.sourceId
            && ChangeSourceCache.urlKey(request.bookUrl)
                == ChangeSourceCache.urlKey(currentBook.bookUrl)
    }

    private func checkAlreadyInShelf() {
        // Reader details edit the book that opened the page. Do not replace its identity with
        // an already-shelved sibling just because the newly selected source is also present.
        // The source switch must commit back to the reader's original `bookId`.
        if let sourceSwitchBookId,
           bookStore.books.contains(where: { $0.id == sourceSwitchBookId }) {
            addedBookId = sourceSwitchBookId
            alreadyInShelf = true
            return
        }
        let existing = bookStore.onlineBook(
            sourceId: currentBook.sourceId, bookInfoURL: currentBook.bookUrl)
        addedBookId = existing?.id
        alreadyInShelf = existing != nil
    }

    private func loadTOC(forceRefresh: Bool = false) async {
        guard let source else {
            tocError = localized("來源配置已被刪除")
            return
        }

        loadingTOC = true
        tocError = nil
        let requestBook = currentBook
        let shouldPersistShelfSourceSwitch = pendingShelfSourceSwitch
        // The details of the list on screen, put back when a refresh keeps that list: its address
        // and the chapters belong together.
        let shownInfo = chaptersAreWhole ? detailInfo : nil

        do {
            var currentRuntimeVariables = requestBook.runtimeVariables

            // ① Cache-first: a previously fetched TOC for this book renders
            //    instantly; the detail info and a fresh TOC still load below.
            let provisionalTocURL = requestBook.tocUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? requestBook.bookUrl
                : requestBook.tocUrl
            var showedCachedTOC = false
            if !forceRefresh, !provisionalTocURL.isEmpty,
               let cached = await dependencies.bookSourceFetcher.cachedTOCPackage(
                   tocUrl: provisionalTocURL, source: source
               ) {
                showedCachedTOC = true
                await MainActor.run {
                    guard isCurrentRequest(requestBook) else { return }
                    chapters = cached.chapters
                    chaptersAreWhole = !cached.chapters.isEmpty
                    tocRuntimeVariables = cached.runtimeVariables
                    loadingTOC = false
                }
            }

            let applyFirstPage: @Sendable ([OnlineChapterRef]) -> Void = { firstChapters in
                // First page ready — show immediately, don't wait for multi-page fetch
                Task { @MainActor in
                    guard self.isCurrentRequest(requestBook) else { return }
                    if self.chapters.isEmpty {
                        self.chapters = firstChapters
                        self.loadingTOC = false
                    }
                    // A first page never replaces the shelf copy's whole list: the pages after it
                    // may still fail.
                    if !shouldPersistShelfSourceSwitch, let bookId = self.addedBookId,
                       (self.bookStore.shelfRecord(id: bookId)?.totalChapterNum ?? 0) == 0 {
                        self.bookStore.updateOnlineChapters(bookId: bookId, chapters: firstChapters)
                    }
                }
            }

            let applyFinal: (TOCPackage) async -> Void = { tocPackage in
                if shouldPersistShelfSourceSwitch, let sourceSwitchBookId = self.sourceSwitchBookId {
                    // A second source tap can finish before this request. Never let an older
                    // TOC commit under the newer selection's shelf record.
                    let commitContext = await MainActor.run { () -> (UUID, BookOrigin)? in
                        guard self.isCurrentRequest(requestBook) else { return nil }
                        return (sourceSwitchBookId, self.sourceOrigin(for: tocPackage))
                    }
                    guard let (sourceSwitchBookId, origin) = commitContext else { return }
                    do {
                        // The reader's 換源 commit: rebinds the source and carries the stored
                        // place over to the new list (it used to keep the old chapter index).
                        try await OnlineBookSourceSwitch(store: self.bookStore, dependencies: self.dependencies)
                            .commit(bookId: sourceSwitchBookId, origin: origin, toc: tocPackage)
                    } catch {
                        await MainActor.run {
                            guard self.isCurrentRequest(requestBook) else { return }
                            self.tocError = error.localizedDescription
                            self.loadingTOC = false
                        }
                        return
                    }
                    await MainActor.run {
                        guard self.isCurrentRequest(requestBook) else { return }
                        self.pendingShelfSourceSwitch = false
                    }
                }
                await MainActor.run {
                    guard isCurrentRequest(requestBook) else { return }
                    loadingTOC = false
                    // No chapter where there were some is a page that did not parse (a check
                    // page), not an emptied book: the list stays, here and on the shelf.
                    guard !tocPackage.chapters.isEmpty || !chaptersAreWhole else {
                        if let shownInfo { detailInfo = shownInfo }
                        AppLogger.parse("⟐ detail refresh found no chapters, kept the list", context: [
                            "book": requestBook.bookUrl,
                        ])
                        return
                    }
                    chapters = tocPackage.chapters
                    chaptersAreWhole = !tocPackage.chapters.isEmpty
                    tocRuntimeVariables = tocPackage.runtimeVariables
                    if !shouldPersistShelfSourceSwitch, !tocPackage.chapters.isEmpty, let bookId = addedBookId {
                        bookStore.updateOnlineChapters(
                            bookId: bookId,
                            chapters: tocPackage.chapters,
                            runtimeVariables: tocPackage.runtimeVariables
                        )
                    }
                }
            }

            // ② Concurrent fast path: the book already carries a TOC URL
            //    distinct from the detail page, so detail info and TOC can
            //    load in parallel instead of TOC waiting on detail.
            let trimmedTocURL = requestBook.tocUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            if !showedCachedTOC,
               !trimmedTocURL.isEmpty,
               trimmedTocURL != requestBook.bookUrl,
               !requestBook.bookUrl.isEmpty {
                let parallelRuntimeVariables = currentRuntimeVariables
                async let tocTask = dependencies.bookSourceFetcher.fetchTOCPackage(
                    tocUrl: trimmedTocURL,
                    source: source,
                    runtimeVariables: parallelRuntimeVariables,
                    onFirstPageReady: applyFirstPage,
                    forceRefresh: forceRefresh
                )
                let infoPackage = try await SourcePerfTrace.spanAsync(
                    "detail.total", source.bookSourceName
                ) {
                    try await dependencies.bookSourceFetcher.fetchBookInfoPackage(
                        url: requestBook.bookUrl,
                        source: source,
                        runtimeVariables: parallelRuntimeVariables,
                        knownBook: requestBook
                    )
                }
                currentRuntimeVariables = infoPackage.runtimeVariables
                await MainActor.run {
                    guard isCurrentRequest(requestBook) else { return }
                    detailInfo = OnlineBookDetailPresentationPolicy.sanitized(
                        infoPackage.onlineBook
                    )
                }
                var tocPackage = try await tocTask
                // Detail resolved a different TOC URL (rare) — it wins.
                if !infoPackage.tocUrl.isEmpty, infoPackage.tocUrl != trimmedTocURL {
                    tocPackage = try await dependencies.bookSourceFetcher.fetchTOCPackage(
                        tocUrl: infoPackage.tocUrl,
                        source: source,
                        runtimeVariables: currentRuntimeVariables,
                        onFirstPageReady: nil,
                        forceRefresh: forceRefresh,
                        detailPage: infoPackage.onlineBook.detailPage
                    )
                }
                await applyFinal(tocPackage)
                return
            }

            // ③ Serial fallback: fetch the detail page for full info and the
            //    real TOC URL, then the TOC (instant when ① already showed
            //    this URL's cache).
            var finalTocURL = requestBook.bookUrl
            var detailPage: BookDetailPage?
            if !requestBook.bookUrl.isEmpty {
                let infoPackage = try await SourcePerfTrace.spanAsync(
                    "detail.total", source.bookSourceName
                ) {
                    try await dependencies.bookSourceFetcher.fetchBookInfoPackage(
                        url: requestBook.bookUrl,
                        source: source,
                        runtimeVariables: currentRuntimeVariables,
                        knownBook: requestBook
                    )
                }
                currentRuntimeVariables = infoPackage.runtimeVariables
                await MainActor.run {
                    guard isCurrentRequest(requestBook) else { return }
                    detailInfo = OnlineBookDetailPresentationPolicy.sanitized(
                        infoPackage.onlineBook
                    )
                }
                if !infoPackage.tocUrl.isEmpty {
                    finalTocURL = infoPackage.tocUrl
                }
                detailPage = infoPackage.onlineBook.detailPage
            }
            let tocPackage = try await dependencies.bookSourceFetcher.fetchTOCPackage(
                tocUrl: finalTocURL,
                source: source,
                runtimeVariables: currentRuntimeVariables,
                onFirstPageReady: applyFirstPage,
                forceRefresh: forceRefresh,
                detailPage: detailPage
            )
            await applyFinal(tocPackage)
        } catch {
            await MainActor.run {
                guard isCurrentRequest(requestBook) else { return }
                // A cached TOC is already on screen — keep it rather than
                // replacing it with an error banner.
                if chapters.isEmpty {
                    tocError = error.localizedDescription
                } else if let shownInfo {
                    detailInfo = shownInfo
                }
                loadingTOC = false
            }
        }
    }

    /// Converts the detail page's selected source back into the shelf model. The TOC package is
    /// passed through so the source switch does not fetch the same TOC a second time.
    private func sourceOrigin(for tocPackage: TOCPackage) -> BookOrigin {
        BookOrigin(
            sourceId: currentBook.sourceId,
            sourceName: currentBook.sourceName,
            bookUrl: currentBook.bookUrl,
            tocUrl: resolvedTOCURL ?? tocPackage.tocURL,
            coverUrl: displayCoverUrl,
            intro: displayIntro,
            lastChapter: displayLatestChapter,
            wordCount: displayWordCount,
            kind: detailInfo?.kind ?? currentBook.kind,
            runtimeVariables: tocPackage.runtimeVariables
                ?? detailInfo?.runtimeVariables
                ?? currentBook.runtimeVariables
        )
    }

    /// Remove from shelf.
    private func removeFromShelf() {
        guard alreadyInShelf, let bookId = addedBookId else { return }
        // Return control to the presenting navigation route before removing its backing item.
        // Otherwise `navigationDestination(item:)` keeps this detail destination alive after
        // the shelf row disappears, leaving only the themed background (white or black).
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
        alreadyInShelf = false
    }

    /// Add to shelf without opening the reader. A work already on the shelf from another
    /// source is not added twice: that book switches to this source (`ShelfWorkService`), and
    /// this page then shows it as on the shelf and continues it.
    private func addToShelfOnly() {
        guard !alreadyInShelf, !addingToShelf, !chapters.isEmpty, let source else { return }
        addingToShelf = true
        let requestBook = currentBook
        let copy = onlineCopy(from: source)
        Task { @MainActor in
            defer { addingToShelf = false }
            do {
                let outcome = try await ShelfWorkService(store: bookStore, dependencies: dependencies).add(copy)
                guard isCurrentRequest(requestBook) else { return }
                addedBookId = outcome.book.id
                alreadyInShelf = true
                if case .alreadyOnShelf = outcome { return }
                SourceCallBackService.notify(.addBookShelf, book: outcome.book)
            } catch {
                guard isCurrentRequest(requestBook) else { return }
                tocError = error.localizedDescription
            }
        }
    }

    /// What this page has in hand for 加入書架 and 立即閱讀.
    private func onlineCopy(from source: BookSource) -> ShelfWorkService.OnlineCopy {
        ShelfWorkService.OnlineCopy(
            name: displayName,
            author: displayAuthor == localized("未知作者") ? "" : displayAuthor,
            sourceId: source.id,
            bookInfoURL: currentBook.bookUrl,
            tocURL: resolvedTOCURL,
            coverUrl: displayCoverUrl,
            runtimeVariables: tocRuntimeVariables
                ?? detailInfo?.runtimeVariables
                ?? currentBook.runtimeVariables,
            chapters: chapters
        )
    }

    /// Kept once it is on the shelf: its download put it there
    /// (`BookStore.ensureOnlineBookForDownload`).
    private func shouldKeepTemporaryReaderBook(_ bookId: UUID) -> Bool {
        bookStore.books.contains { $0.id == bookId }
    }

    /// A book read without adding is offered to the shelf (`readerShelvePrompt`); until
    /// 2026-10-13 a swipe back removed it without asking.
    private func readerDidClose() {
        guard let tempId = temporaryReaderBookId else { return }
        if shouldKeepTemporaryReaderBook(tempId) {
            temporaryReaderBookId = nil
            addedBookId = tempId
            alreadyInShelf = true
        } else if let book = ReaderShelvePrompt.copy(tempId, in: bookStore) {
            shelvePrompt = book
        } else {
            discardTemporaryReaderBook(tempId)
        }
    }

    /// 加入書架 after reading: the record read joins the shelf, with where it was read to. When
    /// its work is already on the shelf from another source, that book takes this source and
    /// what was just read instead (`ShelfWorkService.shelveReadCopy`).
    private func keepReadBook(_ book: ReadingBook) {
        Task { @MainActor in
            do {
                guard let shelved = try await ShelfWorkService(store: bookStore, dependencies: dependencies)
                    .shelveReadCopy(id: book.id) else { return }
                temporaryReaderBookId = nil
                addedBookId = shelved.id
                alreadyInShelf = true
                SourceCallBackService.notify(.addBookShelf, book: shelved)
            } catch {
                tocError = error.localizedDescription
            }
        }
    }

    /// 不加入: the record read stays off the shelf, and 立即閱讀 reads it again with its place
    /// and reading mode (`ShelfWorkService.leaveReadCopyOffShelf`, feedback #101).
    private func leaveReadBook(_ book: ReadingBook) {
        ShelfWorkService(store: bookStore, dependencies: dependencies).leaveReadCopyOffShelf(id: book.id)
        if temporaryReaderBookId == book.id { temporaryReaderBookId = nil }
        if addedBookId == book.id { addedBookId = nil }
        checkAlreadyInShelf()
    }

    /// The reader closed with nothing for 「加入書架？」 to ask: a copy made for it and never
    /// opened goes, a version read as itself stays (`ShelfWorkService.discardUnopenedCopy`).
    private func discardTemporaryReaderBook(_ tempId: UUID) {
        ShelfWorkService(store: bookStore, dependencies: dependencies).discardUnopenedCopy(id: tempId)
        if temporaryReaderBookId == tempId { temporaryReaderBookId = nil }
        if addedBookId == tempId { addedBookId = nil }
        checkAlreadyInShelf()
    }

    /// Ensure the book is on the shelf before opening, so the reader has a valid bookId.
    private func openReader(chapterIndex: Int? = nil) {
        guard !chapters.isEmpty, let source, !openingReader else { return }
        if let onContinueReading {
            onContinueReading(chapterIndex)
            return
        }
        guard pushed?.readerID == nil, !showReader else { return }
        openingReader = true

        var targetBookId: UUID

        if alreadyInShelf, let existingId = addedBookId,
            bookStore.books.contains(where: { $0.id == existingId })
        {
            bookStore.updateOnlineChapters(
                bookId: existingId,
                chapters: chapters,
                runtimeVariables: tocRuntimeVariables
            )
            temporaryReaderBookId = nil
            targetBookId = existingId
        } else {
            // A book read without being added is a record off the shelf: it neither shows
            // on the shelf nor syncs. It used to be a shelf book until the reader closed,
            // and synced while it was open; a device on 2.0.6, which never takes a
            // deletion, kept it as a second copy of the book (reported 2026-10-04). One read
            // before — 不加入, or the app ended before its reader closed — is read again.
            let tempBook = ShelfWorkService(store: bookStore, dependencies: dependencies)
                .readingCopy(onlineCopy(from: source))
            addedBookId = tempBook.id
            temporaryReaderBookId = tempBook.id
            targetBookId = tempBook.id
        }

        Task { @MainActor in
            // Finish persisting a selected chapter before the new reader restores it.
            if let chapterIndex {
                await ReadingChapterPlace(store: bookStore, positionStore: dependencies.readingPositionStore)
                    .open(atChapter: chapterIndex, bookId: targetBookId)
            }
            guard let readingBook = bookStore.readingBook(id: targetBookId) else {
                openingReader = false
                return
            }
            // A shelf book that is an audiobook plays
            // out of the now-playing bar, as every shelf audiobook does. A copy read without
            // being added keeps its cover: closing it is when 加入書架？ is asked.
            if temporaryReaderBookId == nil,
               NowPlayingHub.shared.openIfAudiobook(readingBook, store: bookStore) {
                openingReader = false
                return
            }
            if let openBookWindow {
                openBookWindow(targetBookId, onClose: readerDidClose)
                openingReader = false
                return
            }
            if readingBook.resolvedPipelineKind == .audio || readingBook.resolvedPipelineKind == .video {
                openingReader = false
                showReader = true
                return
            }
            if let readerStack {
                readerStack.push(.book(targetBookId), from: pagePath, onClose: readerDidClose)
            } else {
                pushed = .reader(targetBookId)
            }
            openingReader = false
        }
    }
}

// MARK: - Preview

#Preview {
    let sample = OnlineBook(
        name: "修仙聊天群",
        author: "世味煮作茶",
        intro: "某一天，剛被開除的上班族余小安偶然進入了一個奇怪的修仙聊天群，接受了一個種藥草的委託，從此，他變成了一個種地的……不過他的顧客名字都很奇怪，比如：白帝仙王、青龍仙君、太上仙尊。",
        coverUrl: "",
        bookUrl: "https://example.com/book/1",
        tocUrl: "https://example.com/book/1/toc",
        wordCount: "34.8萬字",
        lastChapter: "第703章 大結局",
        kind: "都市腦洞 | 都市 | 系統 | 神豪 | 諸天萬界",
        sourceId: UUID(),
        sourceName: "晴天小說"
    )
    return NavigationStack {
        OnlineBookView(book: sample)
            .environmentObject(BookStore())
    }
}

#Preview("作品詳情的書源版本") {
    let sample = OnlineBook(
        name: "修仙聊天群", author: "世味煮作茶", intro: "", coverUrl: "",
        bookUrl: "https://example.com/book/1", tocUrl: "https://example.com/book/1/toc",
        wordCount: "34.8萬字", lastChapter: "第703章 大結局", kind: "都市", sourceId: UUID(), sourceName: "晴天小說"
    )
    // 換源 lists 書架 above the sources.
    let versions = BookDetailInfoChoice(options: [.init(id: "source", title: "晴天小說"), .init(id: "copy", title: "書架 · 已讀 42%")],
                                        selection: .constant("source"))
    return NavigationStack {
        OnlineBookView(book: sample, workVersions: versions)
            .environmentObject(BookStore())
    }
}
