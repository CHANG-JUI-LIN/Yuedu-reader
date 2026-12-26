import YueduCoreText
import Combine
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Bookshelf Home
/// A place on the shelf that lists books: 全部 or a group's page, which the shelf swipes
/// between, or a group opened from its folder on 全部.
private enum ShelfPage: Hashable {
    case all
    case group(String)
    case folder(String)

    /// The page `HomeView.selectedGroup` names — `""` is 全部.
    init(pagerGroup group: String) {
        self = group.isEmpty ? .all : .group(group)
    }

    /// One of the pages the shelf swipes between, not a folder's page pushed over it.
    var isOnPager: Bool {
        if case .folder = self { false } else { true }
    }

    /// The group whose pushed page this is; nil on the pager.
    var folder: String? {
        if case .folder(let group) = self { group } else { nil }
    }
}

/// What a page lists. 全部 folds each group into one folder; every other page lists books.
/// `HomeView.entries(onPage:)`'s results, kept until anything they are computed from changes.
///
/// A page's entries are the shelf filtered to the page and sorted — by title or author with
/// `localizedCompare` — and the body asks for them for every page the pager lays out plus the
/// toolbar's selection state, on every store publish and settings change. The key holds
/// everything the computation reads (the records' revision, the sort order, the page), so a
/// stale result cannot be returned; a new revision empties the memo. Held in `@State` and
/// not observed: storing a result must not invalidate the view.
private final class ShelfEntriesMemo {
    struct Key: Hashable {
        let sortOrder: String
        let page: ShelfPage
        let category: BookshelfCategory
    }
    private var revision: UInt64?
    private var entries: [Key: [ShelfEntry]] = [:]
    /// 繼續閱讀's books and the 書籍類型 the shelf has, by filter: both read every book.
    private var continueReading: [BookshelfCategory: [ReadingBook]] = [:]
    private var categories: [BookshelfCategory: [BookshelfCategory]] = [:]

    private func begin(revision: UInt64) {
        guard revision != self.revision else { return }
        self.revision = revision
        entries.removeAll(keepingCapacity: true)
        continueReading.removeAll(keepingCapacity: true)
        categories.removeAll(keepingCapacity: true)
    }

    func entries(revision: UInt64, key: Key, compute: () -> [ShelfEntry]) -> [ShelfEntry] {
        begin(revision: revision)
        if let cached = entries[key] { return cached }
        let computed = compute()
        entries[key] = computed
        return computed
    }

    func continueReading(
        revision: UInt64, category: BookshelfCategory, compute: () -> [ReadingBook]
    ) -> [ReadingBook] {
        begin(revision: revision)
        if let cached = continueReading[category] { return cached }
        let computed = compute()
        continueReading[category] = computed
        return computed
    }

    func categories(
        revision: UInt64, current: BookshelfCategory, compute: () -> [BookshelfCategory]
    ) -> [BookshelfCategory] {
        begin(revision: revision)
        if let cached = categories[current] { return cached }
        let computed = compute()
        categories[current] = computed
        return computed
    }

    /// The order a sort produced, reused while the fields it sorts by are unchanged.
    ///
    /// Every store publish is a new revision, so the memo above recomputes — and re-sorting
    /// by title or author is `localizedCompare` over the whole shelf, the largest part of the
    /// shelf's own work per publish when sampled. A reading-position write (the commonest
    /// publish) cannot move a book under any sort order but 最近閱讀, and that one sorts by
    /// when a book was opened, not by its position. `signature` covers each book's id and
    /// sort field; while it matches, the stored order is applied to the current books.
    private var orders: [OrderKey: (signature: Int, ids: [UUID])] = [:]

    struct OrderKey: Hashable {
        let group: String?
        let sortOrder: String
        let category: BookshelfCategory
    }

    func sorted(
        _ books: [ReadingBook],
        key: OrderKey,
        signature: Int,
        sort: ([ReadingBook]) -> [ReadingBook]
    ) -> [ReadingBook] {
        if let cached = orders[key], cached.signature == signature, cached.ids.count == books.count {
            let byID = Dictionary(books.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let reordered = cached.ids.compactMap { byID[$0] }
            if reordered.count == books.count { return reordered }
        }
        let result = sort(books)
        orders[key] = (signature, result.map(\.id))
        return result
    }
}

private enum ShelfEntry: Identifiable {
    case book(ReadingBook)
    /// A group, with its books in the shelf's order.
    case folder(name: String, books: [ReadingBook])

    var id: String {
        switch self {
        case .book(let book): "book:" + book.id.uuidString
        case .folder(let name, _): "group:" + name
        }
    }

    var book: ReadingBook? {
        if case .book(let book) = self { book } else { nil }
    }

    /// The book, or a folder's first book: what a book dropped before it in 手動 lands before.
    var firstBookID: UUID? {
        switch self {
        case .book(let book): book.id
        case .folder(_, let books): books.first?.id
        }
    }

    /// What 書名 sorts it by: a folder goes by its group's name.
    var sortTitle: String {
        switch self {
        case .book(let book): book.title
        case .folder(let name, _): name
        }
    }
}

@MainActor
private final class BookshelfReaderGeometryStore: ObservableObject {
    /// By shelf page, then by book. A book is on 全部 and on its group's page, and the
    /// page beside the one in view is laid out too, off screen, so one frame per book
    /// would be whichever page reported last.
    private var frames: [ShelfPage: [UUID: CGRect]] = [:]

    func update(_ frame: CGRect, for bookID: UUID, onPage page: ShelfPage) {
        guard !frame.isEmpty else { return }
        frames[page, default: [:]][bookID] = frame
    }

    func frame(for bookID: UUID, onPage page: ShelfPage) -> CGRect? {
        frames[page]?[bookID]
    }

    func invalidate(bookID: UUID) {
        for page in frames.keys {
            frames[page]?[bookID] = nil
        }
    }
}

/// The last on-screen frame of a shelf cover, held by reference so recording it does not
/// invalidate the cell. It used to be `@State`, written through a preference: the global
/// frame changes every scroll frame, so every visible cell re-ran its body on every frame
/// of a scroll. The frame is read when the book opens; the geometry store gets each value.
final class BookshelfCoverFrameBox {
    var frame: CGRect = .zero
    /// What the cover slot reports drawing, for the open-book transition to lift.
    var drawnCover: BookshelfDrawnCover?
    /// The image a catalog cover (`BookCoverImage`) reports drawing.
    var catalogImage: UIImage?

    /// The tapped card's cover, as the open-book transition takes it.
    @MainActor
    func tappedCover() -> BookshelfTappedCover {
        BookshelfTappedCover(
            geometry: frame.isEmpty
                ? nil
                : ReaderCardGeometry(frame: frame, cornerRadius: BookshelfCoverStyle.cornerRadius),
            drawnCover: drawnCover,
            catalogImage: catalogImage
        )
    }
}

/// The shelf grid's measurements: its own width, and the width it would have in portrait — the
/// window's narrower side — which the chosen column count is for.
struct ShelfGridGeometry: Equatable {
    var width: CGFloat = 0
    var portraitWidth: CGFloat = 0

    init() {}

    /// From the grid's scroll view. Its size plus its safe-area insets is the window (the
    /// insets are the bars and the screen's edges), whose narrower side is portrait's width.
    init(proxy: GeometryProxy) {
        let insets = proxy.safeAreaInsets
        width = proxy.size.width
        portraitWidth = min(
            proxy.size.width + insets.leading + insets.trailing,
            proxy.size.height + insets.top + insets.bottom
        )
    }
}

/// A tapped shelf card's cover: where it is (nil before it reported a frame) and what
/// it draws. The radius has to match what the card clipped with, or the card
/// visibly re-rounds as it lifts off the shelf.
struct BookshelfTappedCover {
    var geometry: ReaderCardGeometry?
    var drawnCover: BookshelfDrawnCover?
    var catalogImage: UIImage?
}

/// The bookshelf ＋'s ways of putting a book on the shelf. Browsing a library is Explore's
/// (unified library 5c-5): its WebDAV, OPDS and Calibre entries left this menu.
private enum BookshelfImportPresentationRoute: Hashable {
    case local
    case calibreWireless
}

private extension View {
    /// Same frames, at the same moments, as the `GeometryReader` + preference it replaces —
    /// in window coordinates, empty ones ignored — written to `box` instead of to state.
    /// What the cover draws goes to `box` too, so a tap lifts exactly that.
    func reportBookshelfCoverFrame(into box: BookshelfCoverFrameBox, onChange: ((CGRect) -> Void)?) -> some View {
        onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .global)
        } action: { frame in
            guard !frame.isEmpty else { return }
            box.frame = frame
            onChange?(frame)
        }
        .environment(\.bookshelfDrawnCoverObserver, BookshelfCoverReport(box: box))
        .environment(\.coverImageObserver, BookshelfCoverReport(box: box))
    }
}

/// Keeps the shelf's reader coordinator alive with the shelf without the shelf observing it.
///
/// The coordinator publishes `readerBookID` and `isReaderPresented` in the same main-thread
/// turn as it pushes the reader onto this shelf's NavigationStack. Observed directly, that
/// re-rendered the shelf before UIKit had started the push, and on iOS 17 SwiftUI then set the
/// stack back to its own path — the shelf alone — which UIKit applied as the push ended: the
/// reader opened and was popped again ("reader controller popped externally"), the first time
/// a book was opened after launch (iOS 17.5 simulator, 2026-10-26). The shelf's body reads
/// none of the coordinator's state, so it has nothing to re-render for.
@MainActor
private final class ShelfReaderNavigation: ObservableObject {
    let coordinator = ReaderNavigationCoordinator()
}

struct HomeView: View {
    @EnvironmentObject var store: BookStore
    @Environment(\.appDependencies) private var appDependencies
    @Environment(\.rootTabBarVisibility) private var rootTabBarVisibility
    @Environment(OnboardingState.self) private var onboarding: OnboardingState?
    @Bindable private var gs = GlobalSettings.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControlEnabled

    @State private var showAddSheet = false
    @State private var showCalibreWireless = false
    @State private var addSheetSessionID = UUID()
    @State private var showLegacyImportChooser = false
    @State private var legacyImportSequence =
        DismissalSequencedPresentation<BookshelfImportPresentationRoute>()
    /// 書籍資訊 from a book's •••.
    @State private var editingTarget: BookshelfEditingTarget? = nil
    @State private var bookToDelete: ReadingBook? = nil
    /// 作品詳情 from a book's •••, the shelf's one item destination (iOS 17 guardrail 12,
    /// `Technotes/iOS17SearchWatchdogPostmortem.md`).
    @State private var shelfWork: WorkDetailRoute? = nil
    @State private var editMode = EditMode.inactive
    /// The group's page in view on the shelf; `""` is 全部.
    @State private var selectedGroup: String = ""
    /// The group whose folder was opened from 全部, its page pushed over the shelf.
    @State private var openedFolder: String?
    @State private var selectedBookIds: Set<UUID> = []
    /// What 分享 can hand on, found off the main thread while 選取 is on.
    @State private var shareableFiles = ShelfShareableFiles()
    @Environment(\.scenePhase) private var scenePhase
    @State private var showBulkDeleteAlert = false
    @State private var txtExport: BookTXTExport.Request?
    /// 加入分組: the 選取 selection from the bottom bar, or one book from its •••.
    @State private var groupingTarget: BookshelfGroupingTarget?
    /// 重命名分組 from a folder's •••: the group, and the name being typed for it. The alert's
    /// button reads them when it is tapped; closing the alert leaves them be.
    @State private var showsRenameGroupAlert = false
    @State private var groupToRename = ""
    @State private var groupRenameText = ""
    /// Pushed rather than presented: a sheet asked for from a menu action can be dropped on iOS 17.
    @State private var showBookshelfOrganizer = false
    @State private var showAIPaywall = false
    @ObservedObject private var subscription = SubscriptionStore.shared
    @AppStorage("bookLayoutIsGrid") private var isGridMode = false
    @AppStorage(BookSortOrder.storageKey) private var sortOrder = BookSortOrder.manual.rawValue
    /// 書籍類型 (feedback #190, #93): the kind of book every page lists; 全部類型 lists all.
    @AppStorage(BookshelfCategory.storageKey) private var categoryRawValue = BookshelfCategory.all.rawValue
    /// 繼續閱讀 atop 全部 (feedback #190, #93), on unless turned off in the ••• menu.
    @AppStorage("bookshelfShowsContinueReading") private var showsContinueReading = true
    /// 顯示未讀章數 (feedback #346), from the ••• menu.
    @AppStorage("bookshelfShowsUnreadChapters") private var showsUnreadChapters = false
    @State private var unreadChapters = ShelfUnreadChapters()
    @State private var readingPlacesWritten = 0
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Namespace private var bookTransition
    @State private var entriesMemo = ShelfEntriesMemo()

    private var hInset: CGFloat { sizeClass == .regular ? 32 : 20 }
    private var isCompactFiveColumnGrid: Bool { gs.bookshelfGridColumnCount >= 5 }
    private var gridHorizontalInset: CGFloat {
        sizeClass == .regular ? 32 : (isCompactFiveColumnGrid ? DSSpacing.lg : hInset)
    }
    private var gridColumnSpacing: CGFloat {
        isCompactFiveColumnGrid ? DSSpacing.sm : DSSpacing.md
    }
    private var gridColumns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: gridColumnSpacing, alignment: .top),
            count: gridColumnCount
        )
    }
    /// The chosen column count is the count across the window's narrower side — the grid as it
    /// is in portrait. A wider window (iPhone landscape, an unfolded iPhone Duo, iPad landscape)
    /// keeps that cover width and fits as many more columns as there is room for, instead of
    /// covers taller than the screen.
    private var gridColumnCount: Int {
        let chosen = max(gs.bookshelfGridColumnCount, 1)
        let portraitWidth = gridGeometry.portraitWidth
        guard portraitWidth > 0, gridGeometry.width > portraitWidth else { return chosen }
        let coverWidth = gridCellWidth(containerWidth: portraitWidth, columns: chosen)
        guard coverWidth > 0 else { return chosen }
        let room = gridGeometry.width - gridHorizontalInset * 2 + gridColumnSpacing
        return max(chosen, Int(room / (coverWidth + gridColumnSpacing)))
    }
    /// One flexible column's share of `containerWidth` after the insets and the gaps.
    private func gridCellWidth(containerWidth: CGFloat, columns: Int) -> CGFloat {
        let count = CGFloat(max(columns, 1))
        return (containerWidth - gridHorizontalInset * 2 - gridColumnSpacing * (count - 1)) / count
    }
    /// A grid cell's cover frame: the flexible columns' share of the width left after
    /// the insets and the gaps between columns, at the cell's 2:3. `.zero` before the
    /// first layout, which leaves covers on their placeholder until it is known.
    private var gridCoverDisplaySize: CGSize {
        let width = gridCellWidth(containerWidth: gridGeometry.width, columns: gridColumnCount)
        guard width > 0 else { return .zero }
        return CGSize(width: width, height: width * 3 / 2)
    }

    /// Not observed (`ShelfReaderNavigation`): its state is read in actions, never to decide
    /// what `body` draws.
    @StateObject private var readerNavigation = ShelfReaderNavigation()
    private var readerCoordinator: ReaderNavigationCoordinator { readerNavigation.coordinator }
    @StateObject private var readerGeometryStore = BookshelfReaderGeometryStore()
    /// Bumped when the book just opened has moved to the front of 最近閱讀. The shelf then
    /// goes back to its top behind the reader: left scrolled down to where the book was,
    /// its new place is off screen, and the closing card had nowhere to land but a
    /// stand-in in the middle of the shelf.
    @State private var shelfScrollToTopRequest = 0
    /// The page the book was opened from, which the request takes back to its top.
    @State private var shelfScrollToTopPage = ShelfPage.all
    /// The grid scroll view's width and the window's narrower side, measured once per size change
    /// (not per cell, not per scroll), so every cell knows how large to decode its cover.
    @State private var gridGeometry = ShelfGridGeometry()
    @State private var pendingReaderOpenToken: UUID?

    /// Audiobooks and the iPad shell retain their modal reader presentation.
    /// Other iPhone shelf readers share the coordinator and card transition.
    @State private var modalReaderBookId: UUID? = nil

    #if DEBUG
    /// DEBUG: `-open-book <titleSubstring>` opens the first shelf book whose
    /// title contains the substring. Runs once from onAppear (after the shelf
    /// is mounted) — a launch-arg hook for diagnostics, never in Release.
    @State private var didHandleDebugOpenBook = false

    private func handleDebugOpenBookIfNeeded() {
        guard !didHandleDebugOpenBook else { return }
        didHandleDebugOpenBook = true
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "-open-book"),
              args.indices.contains(idx + 1) else { return }
        let needle = args[idx + 1]
        guard let book = store.books.first(where: { $0.title.contains(needle) }) else { return }
        openBook(book, from: ShelfPage(pagerGroup: selectedGroup), tapped: nil)
    }
    #endif

    /// `page` is where the book was tapped, and where its card goes back to when it closes:
    /// the reader covers the shelf, so nothing pages it or pops it in between.
    private func openBook(_ book: ReadingBook, from page: ShelfPage, tapped: BookshelfTappedCover?) {
        let sourceGeometry = tapped?.geometry
        let usesCardTransition = BookCardNavigationGate.shouldUseCardTransition(
            for: book, isRegularWidth: sizeClass == .regular
        )
        AppLogger.info("⟐ openBook tap bookID=\(book.id) title=\(book.title) pipelineKind=\(book.resolvedPipelineKind) useCard=\(usesCardTransition) hasGeometry=\(sourceGeometry != nil)")
        // An audiobook's player grows out of the now-playing bar, as Apple Books opens one.
        if NowPlayingHub.shared.openIfAudiobook(book, store: store) { return }
        if usesCardTransition {
            // Re-entrancy guard: once a card open is staged (readerBookID set)
            // or the reader is already on screen, ignore further shelf taps.
            // An impatient double-tap otherwise fired a second open *after*
            // the reader controller had been pushed onto the shelf's SwiftUI
            // NavigationStack. That second pass reconciled the directly-pushed
            // controller back off the stack ("flash back to shelf"), and
            // because the removal never went through the coordinator it stayed
            // convinced a reader was still presented — refusing every later
            // open (the "can't get back into the reader" lock). Blocking here
            // makes a double-tap behave exactly like a single tap.
            if readerCoordinator.shouldIgnoreOpenRequest() {
                AppLogger.info("⟐ openBook ignored re-entrant tap bookID=\(book.id) presented=\(readerCoordinator.isReaderPresented) activeBook=\(String(describing: readerCoordinator.activeBookID))")
                return
            }
            let requestToken = UUID()
            pendingReaderOpenToken = requestToken
            AppLogger.info("⟐ openBook staged token=\(requestToken) hasPendingToken=\(pendingReaderOpenToken != nil)")
            // What the tapped card reported drawing, so the lifted card carries the
            // very image the shelf was showing (including a 預設封面).
            let snapshot = BookshelfCoverStyle.snapshot(
                for: book,
                drawn: tapped?.drawnCover,
                catalogImage: tapped?.catalogImage,
                colorScheme: colorScheme,
                sourceSize: sourceGeometry?.frame.size
                    ?? readerGeometryStore.frame(for: book.id, onPage: page)?.size
            )
            let snapshotUpgrade = snapshot == nil
                ? nil
                : BookshelfCoverStyle.snapshotUpgrade(for: tapped?.drawnCover)
            AppLogger.info("⟐ openBook snapshot resolved hasSnapshot=\(snapshot != nil) drawn=\(tapped?.drawnCover?.kindName ?? "none")")
            Task { @MainActor in
                AppLogger.info("⟐ openBook begin resolveOpeningDirection bookID=\(book.id)")
                let direction = await resolveOpeningDirection(for: book)
                guard pendingReaderOpenToken == requestToken else {
                    AppLogger.info("⟐ openBook DROPPED: token mismatch (newTap=\(String(describing: pendingReaderOpenToken))) stale=\(requestToken)")
                    return
                }
                pendingReaderOpenToken = nil
                AppLogger.info("⟐ openBook direction resolved=\(direction) calling coordinator.open")
                #if compiler(>=6.2)
                weak let geometryStore = readerGeometryStore
                weak let transitionBookStore = store
                weak let navigator = readerCoordinator
                #else
                weak var geometryStore = readerGeometryStore
                weak var transitionBookStore = store
                weak var navigator = readerCoordinator
                #endif
                let source = ReaderTransitionSource(
                    bookID: book.id,
                    cornerRadius: sourceGeometry?.cornerRadius ?? DSRadius.md,
                    frame: sourceGeometry?.frame,
                    frameProvider: {
                        guard transitionBookStore?.books.contains(where: { $0.id == book.id }) == true else {
                            return nil
                        }
                        return geometryStore?.frame(for: book.id, onPage: page)
                    },
                    snapshot: snapshot,
                    snapshotUpgrade: snapshotUpgrade,
                    direction: direction
                )
                let shouldInvalidateForRecentSort =
                    sortOrder == BookSortOrder.recentlyRead.rawValue
                    && entries(onPage: page).first?.book?.id != book.id
                let readerBookID = book.id
                let readerStore = store
                let readerDependencies = appDependencies
                let readerTabBarVisibility = rootTabBarVisibility
                readerCoordinator.open(
                    bookID: readerBookID,
                    source: source,
                    destination: {
                        ReaderHostingController(content: AnyView(
                            BookReaderView(bookId: readerBookID)
                                .environmentObject(readerStore)
                                .environment(\.appDependencies, readerDependencies)
                                .environment(\.readerNavigator, navigator)
                                // Its own hosting controller starts a new environment;
                                // without this the reader could hide only 書架's tab bar.
                                .environment(\.rootTabBarVisibility, readerTabBarVisibility)
                        ))
                    },
                    onTransitionCompleted: {
                        if shouldInvalidateForRecentSort {
                            // Do not let a closing transition use the old row
                            // position while the recently-read sort moves it.
                            geometryStore?.invalidate(bookID: readerBookID)
                        }
                        // The one open its reader leaves to its presenter (`BookReaderView`).
                        transitionBookStore?.updateLastOpened(bookId: readerBookID)
                        if shouldInvalidateForRecentSort {
                            shelfScrollToTopPage = page
                            shelfScrollToTopRequest += 1
                        }
                    }
                )
            }
        } else {
            AppLogger.info("⟐ openBook MODAL path bookID=\(book.id) (audiobook or non-phone shell)")
            pendingReaderOpenToken = nil
            modalReaderBookId = book.id
        }
    }

    private func resolveOpeningDirection(
        for book: ReadingBook
    ) async -> ReaderBookOpeningDirection {
        if book.resolvedPipelineKind == .manga || book.resolvedPipelineKind == .fixedPage {
            let configuration = store.fixedPageConfiguration(for: book)
            return ReaderBookOpeningDirection.resolve(
                writingMode: .horizontal,
                pageProgressionIsRTL: configuration.progression == .rightToLeft
            )
        }
        if book.opensWithDeclaredEPUBFlow {
            let url = store.localEPUBURL(for: book)
            AppLogger.info("⟐ resolveOpeningDirection EPUB url=\(url.lastPathComponent) starting inspect")
            let t0 = CACurrentMediaTime()
            let isRTL = await PublicationSession.inspectDirectionIsRTL(sourceURL: url)
            let direction = ReaderBookOpeningDirection.resolve(isRTL: isRTL)
            let elapsed = (CACurrentMediaTime() - t0) * 1000
            AppLogger.info("⟐ resolveOpeningDirection EPUB done elapsedMs=\(Int(elapsed)) isRTL=\(isRTL) direction=\(direction)")
            return direction
        }

        let writingMode: ReaderWritingMode = book.allowsVerticalWritingMode
            ? gs.readerWritingMode
            : .horizontal
        if !book.allowsVerticalWritingMode {
            AppLogger.info("⟐ resolveOpeningDirection book denies vertical writing mode; using horizontal")
        }
        let direction = ReaderBookOpeningDirection.resolve(
            writingMode: writingMode,
            pageProgressionIsRTL: false
        )
        AppLogger.info("⟐ resolveOpeningDirection follows 排版方向 done direction=\(direction)")
        return direction
    }

    /// The page the shelf's buttons act on: a group opened from its folder, otherwise the
    /// page in view on the shelf.
    private var activePage: ShelfPage {
        openedFolder.map(ShelfPage.folder) ?? ShelfPage(pagerGroup: selectedGroup)
    }

    /// The books 選取 can take on that page: on 全部, the ones outside a folder.
    var sortedFilteredBooks: [ReadingBook] {
        entries(onPage: activePage).compactMap(\.book)
    }

    /// The shelf's pages: 全部 (`""`), then each group, in the order of the group bar.
    private var shelfPages: [String] {
        [""] + store.allGroups
    }

    /// What a page lists, in the shelf's order. On 全部 each group is one folder, where
    /// its first book would be — the one read last, under 最近閱讀 — except under 書名,
    /// which sorts a folder by its group's name among the titles.
    private func entries(onPage page: ShelfPage) -> [ShelfEntry] {
        entriesMemo.entries(
            revision: store.mutationRevision,
            key: ShelfEntriesMemo.Key(sortOrder: sortOrder, page: page, category: category)
        ) { computeEntries(onPage: page) }
    }

    private var category: BookshelfCategory {
        BookshelfCategory(rawValue: categoryRawValue) ?? .all
    }

    private var categoryBinding: Binding<BookshelfCategory> {
        Binding(
            get: { category },
            set: { newValue in
                withAnimation(reduceMotion ? nil : DSAnimation.standard) { categoryRawValue = newValue.rawValue }
            }
        )
    }

    /// The 書籍類型 the ••• menu offers: those the shelf has, and the one in use.
    private var offeredCategories: [BookshelfCategory] {
        let current = category
        return entriesMemo.categories(revision: store.mutationRevision, current: current) {
            BookshelfCategory.offered(for: store.books, current: current)
        }
    }

    /// 繼續閱讀's books of the 書籍類型 in use; empty while it is turned off.
    private var continueReadingBooks: [ReadingBook] {
        guard showsContinueReading else { return [] }
        let current = category
        return entriesMemo.continueReading(revision: store.mutationRevision, category: current) {
            BookshelfContinueReadingStrip.books(from: store.books.filter(current.includes))
        }
    }

    /// 繼續閱讀 shows atop 全部 alone, and not while selecting: its covers cannot be selected.
    private func showsContinueStrip(on page: ShelfPage) -> Bool {
        page == .all && editMode != .active && !continueReadingBooks.isEmpty
    }

    private static let continueReadingRowID = "bookshelf-continue-reading"

    private func continueReadingStrip(page: ShelfPage, horizontalInset: CGFloat) -> some View {
        BookshelfContinueReadingStrip(
            books: continueReadingBooks,
            onOpen: { book in openBook(book, from: page, tapped: nil) },
            onRemove: { book in
                withAnimation(reduceMotion ? nil : DSAnimation.standard) {
                    store.removeFromContinueReading(bookId: book.id)
                }
            },
            onShowWork: { book in showWorkDetail(for: book) },
            horizontalInset: horizontalInset
        )
    }

    private func computeEntries(onPage page: ShelfPage) -> [ShelfEntry] {
        switch page {
        case .group(let group), .folder(let group):
            return sortedBooks(inGroup: group).map(ShelfEntry.book)
        case .all:
            let books = sortedBooks(inGroup: nil)
            let groups = Dictionary(grouping: books.filter { !$0.group.isEmpty }, by: \.group)
            var placed = Set<String>()
            var entries: [ShelfEntry] = []
            for book in books {
                if book.group.isEmpty {
                    entries.append(.book(book))
                } else if placed.insert(book.group).inserted, let members = groups[book.group] {
                    entries.append(.folder(name: book.group, books: members))
                }
            }
            if BookSortOrder(rawValue: sortOrder) == .title {
                // Pinned books stay in front of the folders too, as `pinnedFirst` puts them.
                entries.sort { a, b in
                    let aPinned = a.book?.pinnedAt, bPinned = b.book?.pinnedAt
                    if aPinned != nil || bPinned != nil {
                        return (aPinned ?? .distantPast) > (bPinned ?? .distantPast)
                    }
                    return a.sortTitle.localizedCompare(b.sortTitle) == .orderedAscending
                }
            }
            return entries
        }
    }

    /// A group's books, or with `nil` every book, in the shelf's order.
    private func sortedBooks(inGroup group: String?) -> [ReadingBook] {
        let shelfCategory = self.category
        let base = group == nil && shelfCategory == .all
            ? store.books
            : store.books.filter { book in (group == nil || book.group == group) && shelfCategory.includes(book) }
        let order = BookSortOrder(rawValue: sortOrder) ?? .manual
        guard order != .manual else { return BookSortOrder.pinnedFirst(base) }
        var hasher = Hasher()
        for book in base {
            hasher.combine(book.id)
            hasher.combine(book.pinnedAt)
            switch order {
            case .manual: break
            case .recentlyRead: hasher.combine(book.lastOpenedDate ?? book.addedDate)
            case .title: hasher.combine(book.title)
            case .author: hasher.combine(book.author)
            }
        }
        return entriesMemo.sorted(
            base, key: ShelfEntriesMemo.OrderKey(group: group, sortOrder: sortOrder, category: shelfCategory),
            signature: hasher.finalize()
        ) { books in
            order.sorted(books)
        }
    }

    private var isAllSelected: Bool {
        !sortedFilteredBooks.isEmpty && selectedBookIds.count == sortedFilteredBooks.count
    }

    private var shareableFilesRequest: ShelfShareableFiles.Request {
        ShelfShareableFiles.Request(
            isSelecting: editMode == .active,
            revision: store.mutationRevision,
            isSceneActive: scenePhase == .active
        )
    }

    /// Finds the shelf's files again for `shareableFilesRequest`. Until the answer is in, the
    /// last one stands, so 分享 does not blink when a store change asks again.
    private func refreshShareableFiles() async {
        guard editMode == .active else {
            if shareableFiles != ShelfShareableFiles() { shareableFiles = ShelfShareableFiles() }
            return
        }
        guard scenePhase == .active else { return }
        let store = store
        guard let found = await ShelfShareableFiles.lookUp(store.books, locate: { store.shareableFileURL(for: $0) }),
              !Task.isCancelled else { return }
        if found != shareableFiles { shareableFiles = found }
    }

    private var unreadChaptersRequest: ShelfUnreadChapters.Request {
        // The revision only while the counts show: off, a store change asks for nothing.
        ShelfUnreadChapters.Request(isShown: showsUnreadChapters,
                                    revision: showsUnreadChapters ? store.mutationRevision : 0,
                                    placesWritten: showsUnreadChapters ? readingPlacesWritten : 0)
    }

    private func refreshUnreadChapters() async {
        guard showsUnreadChapters else {
            if unreadChapters != ShelfUnreadChapters() { unreadChapters = ShelfUnreadChapters() }
            return
        }
        let positions = appDependencies.readingPositionStore
        guard let found = await ShelfUnreadChapters.lookUp(
            store.books, previous: unreadChapters, savedChapter: { positions.savedChapter(for: $0.uuidString) }
        ), !Task.isCancelled else { return }
        if found != unreadChapters { unreadChapters = found }
    }

    var body: some View {
        NavigationStack {
            AdaptiveContentContainer(maxWidth: DSLayout.readableShelfWidth) {
                Group {
                    if store.books.isEmpty {
                        EmptyLibraryView(showAdd: $showAddSheet)
                            .rootTabTitleScrollAnchor()
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
                    } else {
                        groupedShelf(pages: shelfPages)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
                    }
                }
            }
            .themedAppSurface(for: .bookshelf)
            .animation(DSAnimation.standard, value: store.books.isEmpty)
            .rootTabTitle(localized("書架"), onScroll: .fadesTitle)
            .toolbar { shelfToolbar(addsBooks: true) }
            // In edit mode, hide the app tab bar so the contextual .bottomBar (delete / group / share)
            // takes its place — the system selection pattern used by Photos / Files.
            .hidesRootTabBar(editMode == .active, hasBottomBar: true)
            .onChange(of: store.allGroups) { _, groups in
                // A group whose last book moved out or was deleted has no page left to
                // show: 全部 takes over, and its folder's page goes back to the shelf.
                if !selectedGroup.isEmpty, !groups.contains(selectedGroup) {
                    selectedGroup = ""
                }
                if let openedFolder, !groups.contains(openedFolder) {
                    self.openedFolder = nil
                }
            }
            .navigationDestination(item: $openedFolder) { group in
                folderPage(group)
            }
            .onChange(of: openedFolder) { _, folder in
                // 選取 on a group's page ends with the page.
                if folder == nil, editMode == .active {
                    editMode = .inactive
                    selectedBookIds = []
                }
                // So does a 加入分組 or 書籍資訊 the page pushed (iOS 17), when the page goes first.
                // As a sheet (iOS 18+) it hangs off the shelf and stays, with what was typed in it.
                if folder == nil, MenuModalPresentationPolicy.requiresDismissalSequencedChooser,
                   case .book(_, folder: .some) = groupingTarget {
                    groupingTarget = nil
                }
                if folder == nil, BookInfoEditPresentationPolicy.prefersNavigationDestination,
                   editingTarget?.folder != nil {
                    editingTarget = nil
                }
            }
            .sheet(item: sheetGroupingTarget) { target in
                AdaptiveSheetContainer(maxWidth: DSLayout.readableNarrowWidth) {
                    BookshelfAddToGroupSheet(groups: store.groupBookCounts) { group in
                        addToGroup(group, target: target)
                    }
                }
            }
            .sheet(
                isPresented: $showLegacyImportChooser,
                onDismiss: presentLegacyImportAfterChooserDismissal
            ) {
                AdaptiveSheetContainer(maxWidth: DSLayout.readableCompactWidth) {
                    DismissalSequencedActionChooser(
                        title: localized("添加書籍"),
                        actions: [
                            DismissalSequencedAction(
                                route: .local,
                                title: localized("從本地匯入"),
                                systemImage: "folder"
                            ),
                            DismissalSequencedAction(
                                route: .calibreWireless,
                                title: localized("電腦傳書"),
                                systemImage: "desktopcomputer"
                            ),
                        ],
                        onSelect: { legacyImportSequence.select($0) }
                    )
                }
            }
            .sheet(isPresented: $showAddSheet) {
                AdaptiveSheetContainer(maxWidth: DSLayout.readableListWidth) {
                    AddBookView()
                        .id(addSheetSessionID)
                        .environmentObject(store)
                }
            }
            .onChange(of: showAddSheet) { _, isPresented in
                if isPresented {
                    addSheetSessionID = UUID()
                }
            }
            // 新手導覽's 匯入文件.
            .onChange(of: onboarding?.pendingStart, initial: true) { _, _ in
                guard onboarding?.take(.importFiles) == true else { return }
                addSheetSessionID = UUID()
                showAddSheet = true
            }
            .sheet(isPresented: $showCalibreWireless) {
                AdaptiveSheetContainer(maxWidth: DSLayout.readableListWidth) {
                    NavigationStack {
                        CalibreWirelessView(store: store, service: appDependencies.calibreWireless)
                    }
                }
            }
            .navigationDestination(isPresented: $showBookshelfOrganizer) {
                AIBookshelfOrganizerView().environmentObject(store)
            }
            .sheet(isPresented: $showAIPaywall) {
                PaywallView(highlightedFeature: .aiReading)
                    .environmentObject(subscription)
            }
            .navigationDestination(item: $shelfWork) { route in
                // A book-source book's page leaves with the book when it is taken off the shelf.
                WorkDetailView(route: route, onRemoveFromShelf: { shelfWork = nil })
                    .environmentObject(store)
            }
            // 書籍資訊 owns the cover pickers, so on iOS 17 it is pushed rather
            // than presented (`BookInfoEditPresentationPolicy`); iOS 18 keeps the
            // sheet. Two bindings, one screen — the same shape ProfileView uses
            // for book-source management.
            .navigationDestination(item: pushedEditingBookId(folder: nil)) { bookId in
                editingPage(for: bookId)
            }
            // 加入分組 from a book's ••• is pushed on iOS 17, where a sheet asked for from a
            // menu can be dropped (`MenuModalPresentationPolicy`); iOS 18 keeps the sheet.
            .navigationDestination(item: pushedGroupingBookId(folder: nil)) { bookId in
                groupingPage(for: bookId)
            }
            .sheet(item: sheetEditingBook) { book in
                AdaptiveSheetContainer(maxWidth: DSLayout.readableCompactWidth) {
                    EditBookSheet(book: book) { newTitle, newAuthor, newGroup, newIntro in
                        saveBookInfo(of: book.id, title: newTitle, author: newAuthor, group: newGroup, intro: newIntro)
                    }
                    .environmentObject(store)
                }
            }
            .alert(
                localized("確認刪除"),
                isPresented: Binding(
                    get: { bookToDelete != nil },
                    set: { if !$0 { bookToDelete = nil } }
                )
            ) {
                Button(localized("刪除"), role: .destructive) {
                    if let b = bookToDelete {
                        SourceCallBackService.notify(.delBookShelf, book: b)
                        store.delete(bookId: b.id)
                    }
                }
                Button(localized("取消"), role: .cancel) {}
            } message: {
                if let b = bookToDelete {
                    Text(String(format: localized("確定要從書架刪除《%@》嗎？"), b.title))
                }
            }
            .alert(localized("重命名分組"), isPresented: $showsRenameGroupAlert) {
                TextField(localized("分組名稱"), text: $groupRenameText)
                Button(localized("取消"), role: .cancel) {}
                Button(localized("確定")) {
                    store.renameGroup(groupToRename, to: groupRenameText)
                }
            }
            .alert(localized("確認刪除"), isPresented: $showBulkDeleteAlert) {
                Button(localized("刪除"), role: .destructive) {
                    let books = store.books.filter { selectedBookIds.contains($0.id) }
                    withAnimation(reduceMotion ? nil : DSAnimation.standard) {
                        books.forEach { SourceCallBackService.notify(.delBookShelf, book: $0) }
                        store.delete(bookIds: books.map(\.id))
                        selectedBookIds = []
                    }
                }
                Button(localized("取消"), role: .cancel) {}
            } message: {
                Text(String(format: localized("確定要刪除 %d 本書嗎？"), selectedBookIds.count))
            }
            // Keep the probe inside this NavigationStack's root destination.
            // Its responder chain resolves this shelf's UIKit navigation
            // controller before the coordinator directly pushes the reader,
            // rather than guessing among sibling stacks owned by TabView.
            .background {
                ReaderEdgeSwipeEnabler(navigator: readerCoordinator)
                    .frame(width: 0, height: 0)
                    #if DEBUG
                    .onAppear {
                        handleDebugOpenBookIfNeeded()
                    }
                    #endif
            }
        }
        // On the stack, not the shelf in it: a group's page pushed over the shelf has 選取 too.
        .task(id: shareableFilesRequest) { await refreshShareableFiles() }
        .task(id: unreadChaptersRequest) { await refreshUnreadChapters() }
        .bookTXTExport($txtExport)
        .onReceive(store.readingPlaceWritten) { bookID in
            unreadChapters.forgetPlace(of: bookID)
            readingPlacesWritten += 1
        }
        // The iPad shell and videos retain their original modal presentation, and so does an
        // audiobook tapped while something covers the tabs (`NowPlayingHub.openIfAudiobook`).
        .fullScreenCover(
            isPresented: Binding(
                get: { modalReaderBookId != nil },
                set: { if !$0 { modalReaderBookId = nil } }
            )
        ) {
            if let bookId = modalReaderBookId {
                BookReaderView(bookId: bookId)
                    .environmentObject(store)
            }
        }
    }

    private func presentLegacyImportAfterChooserDismissal() {
        guard let route = legacyImportSequence.consumeAfterDismissal() else {
            return
        }
        switch route {
        case .local:
            addSheetSessionID = UUID()
            showAddSheet = true
        case .calibreWireless:
            showCalibreWireless = true
        }
    }

    @ViewBuilder
    private var addBookMenu: some View {
        if MenuModalPresentationPolicy.requiresDismissalSequencedChooser {
            Button {
                legacyImportSequence.cancel()
                showLegacyImportChooser = true
            } label: {
                Image(systemName: "plus")
                    .font(DSFont.toolbarIcon)
            }
            .accessibilityLabel(localized("添加書籍"))
            .accessibilityIdentifier("home_add_book")
        } else {
            Menu {
                Button {
                    addSheetSessionID = UUID()
                    showAddSheet = true
                } label: {
                    Label(localized("從本地匯入"), systemImage: "folder")
                }
                Button {
                    showCalibreWireless = true
                } label: {
                    Label(localized("電腦傳書"), systemImage: "desktopcomputer")
                }
            } label: {
                Image(systemName: "plus")
                    .font(DSFont.toolbarIcon)
            }
            .accessibilityLabel(localized("添加書籍"))
            .accessibilityIdentifier("home_add_book")
            .id("\(Locale.autoupdatingCurrent.identifier)_add_menu")
        }
    }

    /// Without Pro: marked, and opens the paywall. On iOS 17 a menu cannot open a sheet
    /// (Technotes/iOS17MenuModalPresentation.md), so there it pushes the organizer, whose
    /// 開始整理 opens the paywall instead.
    private var organizerMenuItem: some View {
        let locked = !ReaderPremiumVisibilityPolicy(isProActive: subscription.isProActive).allowsAI
        return Button {
            if locked, !MenuModalPresentationPolicy.requiresDismissalSequencedChooser {
                showAIPaywall = true
            } else {
                showBookshelfOrganizer = true
            }
        } label: {
            // Two `Text`s: the second is the menu row's subtitle.
            Text(localized("AI 整理書架"))
            if locked {
                Text(localized("需要 Pro"))
            }
            Image(systemName: locked ? "lock.fill" : "sparkles")
        }
    }

    /// The 書籍類型 in use, first in the group bar while it filters: a menu to change it or
    /// turn it off, as the ••• menu's 書籍類型 does.
    private var categoryFilterChip: some View {
        Menu {
            categoryPicker
        } label: {
            DSCapsuleLabel(
                title: category.title,
                systemImage: "line.3.horizontal.decrease",
                trailingSystemImage: "chevron.down",
                isSelected: true
            )
        }
        .accessibilityLabel(localized("書籍類型"))
        .accessibilityValue(category.title)
        .accessibilityIdentifier("home_category_chip")
    }

    private var categoryPicker: some View {
        Picker(localized("書籍類型"), selection: categoryBinding) {
            ForEach(offeredCategories) { option in
                Label(option.title, systemImage: option.systemImage).tag(option)
            }
        }
        .pickerStyle(.inline)
    }

    private var bookshelfOptionsMenu: some View {
        Menu {
            Button {
                withAnimation(reduceMotion ? nil : DSAnimation.standard) { editMode = .active }
            } label: {
                Label(localized("選取"), systemImage: "checkmark.circle")
            }
            organizerMenuItem

            Divider()

            Picker("", selection: $isGridMode) {
                Label(localized("列表"), systemImage: "list.bullet").tag(false)
                Label(localized("格狀"), systemImage: "square.grid.2x2").tag(true)
            }
            .pickerStyle(.inline)
            .labelsHidden()

            Divider()

            Picker("", selection: $sortOrder) {
                Text(localized("最近閱讀")).tag(BookSortOrder.recentlyRead.rawValue)
                Text(localized("書名")).tag(BookSortOrder.title.rawValue)
                Text(localized("作者")).tag(BookSortOrder.author.rawValue)
                Text(localized("手動")).tag(BookSortOrder.manual.rawValue)
            }
            .pickerStyle(.inline)
            .labelsHidden()

            Divider()

            Menu {
                categoryPicker
            } label: {
                // Two `Text`s: the second is the menu row's subtitle.
                Text(localized("書籍類型"))
                Text(category.title)
                Image(systemName: "line.3.horizontal.decrease.circle")
            }
            Toggle(isOn: $showsContinueReading) {
                Label(localized("顯示繼續閱讀"), systemImage: "clock.arrow.circlepath")
            }
            Toggle(isOn: $showsUnreadChapters) {
                Label(localized("顯示未讀章數"), systemImage: "number")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(DSFont.toolbarIcon)
        }
        .accessibilityIdentifier("home_options_menu")
        .id("\(Locale.autoupdatingCurrent.identifier)_menu")
    }

    // MARK: - Toolbar

    /// The shelf's buttons, on 書架 and on a group's page: the options menu and, on 書架,
    /// the add button; while selecting, 全選 and done, with delete, 加入分組 and share in a
    /// bottom bar.
    @ToolbarContentBuilder
    private func shelfToolbar(addsBooks: Bool) -> some ToolbarContent {
        if editMode == .active {
            // Select-all kept as its own pill via the prominent + clear-tint
            // trick so it doesn't merge with the done button.
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    if isAllSelected {
                        selectedBookIds = []
                    } else {
                        selectedBookIds = Set(sortedFilteredBooks.map(\.id))
                    }
                } label: {
                    Text(localized(isAllSelected ? "全不選" : "全選"))
                        .font(DSFont.subheadline.weight(.medium))
                        .foregroundStyle(DSColor.textPrimary)
                }
                .buttonStyle(.borderedProminent)
                .tint(.clear)
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    withAnimation(reduceMotion ? nil : DSAnimation.standard) {
                        editMode = .inactive
                        selectedBookIds = []
                    }
                } label: {
                    Image(systemName: "checkmark")
                        .font(DSFont.toolbarIcon)
                }
            }
            // Native bottom toolbar: delete · add-to-group · share.
            ToolbarItemGroup(placement: .bottomBar) {
                Button(role: .destructive) {
                    if !selectedBookIds.isEmpty { showBulkDeleteAlert = true }
                } label: {
                    Image(systemName: "trash")
                }
                .tint(.red)
                .disabled(selectedBookIds.isEmpty)
                .accessibilityLabel(localized("刪除"))

                Spacer()

                Button {
                    if !selectedBookIds.isEmpty { groupingTarget = .selection }
                } label: {
                    ToolbarTitleAndIconLabel(
                        title: localized("加入分組"),
                        systemImage: "text.badge.plus",
                        width: DSLayout.bookshelfAddToGroupLabelWidth
                    )
                }
                .disabled(selectedBookIds.isEmpty)
                .accessibilityLabel(localized("加入分組"))
                .accessibilityIdentifier("home_add_to_group")

                Spacer()

                let files = shareableFiles.urls(for: selectedBookIds)
                ShareLink(items: files) {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(files.isEmpty)
                .accessibilityLabel(localized("分享"))
            }
        } else {
            // Two separate glass pills. A ToolbarSpacer (iOS 26+) breaks the
            // auto-merge so the two menus sit in their own glass instead of
            // fusing into one. Order swapped: options (…) leads, add (+) trails.
            ToolbarItem(placement: .navigationBarTrailing) {
                bookshelfOptionsMenu
            }
            if addsBooks {
                #if compiler(>=6.2)
                if #available(iOS 26.0, *) {
                    ToolbarSpacer(.fixed, placement: .navigationBarTrailing)
                }
                #endif
                ToolbarItem(placement: .navigationBarTrailing) {
                    addBookMenu
                }
            }
        }
    }

    /// 重命名分組 from a folder's •••: the alert opens on the group's name.
    private func beginRenaming(group: String) {
        groupToRename = group
        groupRenameText = group
        showsRenameGroupAlert = true
    }

    /// Moves what 加入分組 was opened for into `group`. A name left empty moves nothing.
    private func addToGroup(_ group: String, target: BookshelfGroupingTarget) {
        switch target {
        case .selection:
            addSelection(toGroup: group)
        case .book(let bookId, _):
            guard !group.isEmpty else { return }
            store.setGroup(group, for: bookId)
        }
    }

    /// Moves the selection into `group` and ends 選取. A name left empty moves nothing.
    private func addSelection(toGroup group: String) {
        guard !group.isEmpty, !selectedBookIds.isEmpty else { return }
        store.setGroups(Dictionary(uniqueKeysWithValues: selectedBookIds.map { ($0, group) }))
        selectedBookIds = []
        withAnimation(reduceMotion ? nil : DSAnimation.standard) { editMode = .inactive }
    }

    /// 加入分組 for one book, pushed (iOS 17) by the page its ••• is on: 全部's pager
    /// (`folder` nil) or a group's page. Nil otherwise, and for the selection, whose
    /// bottom-bar button is no menu.
    private func pushedGroupingBookId(folder: String?) -> Binding<UUID?> {
        Binding(
            get: {
                guard MenuModalPresentationPolicy.requiresDismissalSequencedChooser,
                      case .book(let bookId, folder) = groupingTarget else { return nil }
                return bookId
            },
            set: { if $0 == nil { groupingTarget = nil } }
        )
    }

    /// 加入分組 as a sheet: the selection always, one book on iOS 18+.
    private var sheetGroupingTarget: Binding<BookshelfGroupingTarget?> {
        Binding(
            get: {
                if MenuModalPresentationPolicy.requiresDismissalSequencedChooser,
                   case .book = groupingTarget { return nil }
                return groupingTarget
            },
            set: { if $0 == nil { groupingTarget = nil } }
        )
    }

    /// 加入分組 for one book as a pushed page (iOS 17). Choosing a group closes it by clearing
    /// the destination's item, which pops just this page (see `BookshelfAddToGroupSheet`).
    private func groupingPage(for bookId: UUID) -> some View {
        BookshelfAddToGroupSheet(groups: store.groupBookCounts, presentation: .push) { group in
            store.setGroup(group, for: bookId)
            groupingTarget = nil
        }
    }

    // MARK: - Group Pages

    /// The shelf as pages — 全部, then each group — that the reader swipes between, as
    /// legado's bookshelf pages through its groups; the group bar names the page in view.
    ///
    /// From iOS 26 the group bar is a safe-area bar: it and the navigation bar are one
    /// surface that the pages scroll on under. The system draws the scroll edge for the
    /// pager, the outermost scroll view, and the shelf has none (`hiddenScrollEdges()`): a
    /// soft edge blurred the covers passing under the bars (maintainer, 2026-10-21), and
    /// left to the system it is hard — a lighter band ending in a hairline under the group
    /// bar (iOS 27 simulator), unlike the page background around it. Earlier systems draw
    /// no edge and no line, so there the bar stays above the pages, which stop under it.
    ///
    /// Covers passing under the chips made a muddle of both (maintainer, 2026-10-27), so
    /// from iOS 26 the chips go with 書架's title as the page leaves its top and are back
    /// once it is. Before iOS 26 nothing passes under them, and gone they would leave an
    /// empty band over the pages, so they stay.
    @ViewBuilder
    private func groupedShelf(pages: [String]) -> some View {
        // A 書籍類型 filter in use shows its chip there even with no group, so the shelf says
        // why books are missing.
        let showsGroupBar = pages.count > 1 || category != .all
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            shelfPager(pages: pages)
                .safeAreaBar(edge: .top, spacing: 0) {
                    if showsGroupBar {
                        groupFilterBar(pages: pages)
                            .fadesWithRootTabTitle()
                    }
                }
        } else {
            VStack(spacing: 0) {
                if showsGroupBar {
                    groupFilterBar(pages: pages)
                }
                shelfPager(pages: pages)
            }
        }
        #else
        VStack(spacing: 0) {
            if showsGroupBar {
                groupFilterBar(pages: pages)
            }
            shelfPager(pages: pages)
        }
        #endif
    }

    /// `selectedGroup` is the page in view: a chip tapped pages to its group, and a page
    /// swiped past halfway selects its chip.
    private func shelfPager(pages: [String]) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(pages, id: \.self) { group in
                    let isInView = group == selectedGroup
                    shelfContent(ShelfPage(pagerGroup: group), isInView: isInView)
                        // VoiceOver reads the page in view and moves between pages with the
                        // group bar, instead of walking out of one group's books into the next.
                        .accessibilityHidden(!isInView)
                        .containerRelativeFrame(.horizontal)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: pageInView, anchor: .center)
        .scrollIndicators(.hidden)
        // 全部 alone, with no group yet, does not page at all.
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        // The edge under the bars is drawn for this scroll view, not the pages' own (see
        // `groupedShelf`). The pages' list and grid hide theirs too, so none of them puts
        // an edge back on the covers.
        .hiddenScrollEdges()
    }

    private var pageInView: Binding<String?> {
        Binding(
            get: { selectedGroup },
            set: { page in
                if let page { selectedGroup = page }
            }
        )
    }

    /// One page as the shelf shows it, in a list or a grid. `isInView`: the page on screen,
    /// not one the pager has laid out beside it.
    @ViewBuilder
    private func shelfContent(_ page: ShelfPage, isInView: Bool) -> some View {
        let listed = entries(onPage: page)
        if listed.isEmpty, category != .all {
            categoryEmptyState(page: page, isInView: isInView)
        } else if isGridMode {
            bookGrid(entries: listed, page: page, isInView: isInView)
        } else {
            bookList(entries: listed, page: page, isInView: isInView)
        }
    }

    /// A page with no book of the 書籍類型 in use: says so, and turns the filter off.
    private func categoryEmptyState(page: ShelfPage, isInView: Bool) -> some View {
        ContentUnavailableView {
            Label(category.title, systemImage: category.systemImage)
        } description: {
            Text(localized("這裡沒有這個類型的書"))
        } actions: {
            Button(localized("顯示全部類型")) { categoryBinding.wrappedValue = .all }
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if isInView, page.isOnPager { Color.clear.rootTabTitleScrollAnchor() }
        }
    }

    // MARK: - Folder Page

    /// A group opened from its folder on 全部: its books as the shelf shows them, under the
    /// group's name, with the shelf's options and 選取.
    private func folderPage(_ group: String) -> some View {
        AdaptiveContentContainer(maxWidth: DSLayout.readableShelfWidth) {
            shelfContent(.folder(group), isInView: true)
        }
        .themedAppSurface(for: .bookshelf)
        .navigationTitle(group)
        .toolbarTitleDisplayMode(.inline)
        .toolbar { shelfToolbar(addsBooks: false) }
        .hidesRootTabBar(editMode == .active, hasBottomBar: true)
        // A book's 加入分組 and 書籍資訊 on iOS 17, pushed from this page: declared on the
        // shelf instead, closing them popped this page too, back to 全部.
        .navigationDestination(item: pushedGroupingBookId(folder: group)) { bookId in
            groupingPage(for: bookId)
        }
        .navigationDestination(item: pushedEditingBookId(folder: group)) { bookId in
            editingPage(for: bookId)
        }
    }

    // MARK: - Group Filter Bar
    private func groupFilterBar(pages: [String]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DSSpacing.sm) {
                    if category != .all {
                        categoryFilterChip
                    }
                    ForEach(pages, id: \.self) { page in
                        DSChip(
                            title: page.isEmpty ? localized("全部") : page,
                            isSelected: selectedGroup == page,
                            minWidth: DSLayout.capsuleControlMinWidth
                        ) {
                            withAnimation(reduceMotion ? nil : DSAnimation.standard) { selectedGroup = page }
                        }
                        .accessibilityIdentifier("home_group_chip")
                        .id(page)
                    }
                }
                .padding(.horizontal, DSSpacing.lg).padding(.vertical, 6)
            }
            // A group swiped to brings its chip into view when the groups overflow the bar.
            .onChange(of: selectedGroup) { _, page in
                withAnimation(reduceMotion ? nil : DSAnimation.standard) {
                    proxy.scrollTo(page, anchor: .center)
                }
            }
        }
    }


    // MARK: - Book List
    private func bookList(entries: [ShelfEntry], page: ShelfPage, isInView: Bool) -> some View {
        ScrollViewReader { proxy in
            bookListContent(entries: entries, page: page, isInView: isInView)
                .onChange(of: shelfScrollToTopRequest) {
                    guard shelfScrollToTopPage == page else { return }
                    if showsContinueStrip(on: page) {
                        proxy.scrollTo(Self.continueReadingRowID, anchor: .top)
                    } else if let first = entries.first {
                        proxy.scrollTo(first.id, anchor: .top)
                    }
                }
        }
    }

    private func bookListContent(entries: [ShelfEntry], page: ShelfPage, isInView: Bool) -> some View {
        let isSelecting = editMode == .active
        let offersSwipe = BookshelfRowSwipe.isOffered(
            voiceOverEnabled: voiceOverEnabled, switchControlEnabled: switchControlEnabled
        )
        // A group's page pushed over the shelf leaves 書架's title alone.
        let measuresTitleFade = isInView && page.isOnPager
        let showsContinue = showsContinueStrip(on: page)
        // Native multi-select: binding the selection Set drives the system selection circles in
        // edit mode. A book row is tagged with its id; a folder has no id to select.
        return List(selection: $selectedBookIds) {
            if showsContinue {
                continueReadingStrip(page: page, horizontalInset: hInset)
                    .id(Self.continueReadingRowID)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .moveDisabled(true)
                    .background {
                        // Atop the page, it measures the scroll for the title's fade.
                        if measuresTitleFade { Color.clear.rootTabTitleScrollAnchor() }
                    }
            }
            ForEach(entries) { entry in
                Group {
                    switch entry {
                    case .book(let book):
                        BookRow(
                            book: book,
                            isEditing: isSelecting,
                            transitionNamespace: bookTransition,
                            onTap: { tapped in
                                openBook(book, from: page, tapped: tapped)
                            },
                            onCoverFrameChange: { frame in
                                readerGeometryStore.update(frame, for: book.id, onPage: page)
                            },
                            onEdit: { editingTarget = BookshelfEditingTarget(book: book, folder: page.folder) },
                            onDelete: { bookToDelete = book },
                            onShowWork: { showWorkDetail(for: book) },
                            onTogglePin: { togglePin(book) },
                            onAddToGroup: { groupingTarget = .book(book.id, folder: page.folder) },
                            onExportTXT: BookTXTExport.isOffered(for: book) ? { exportTXT(book) } : nil,
                            swipeIsOffered: offersSwipe,
                            unreadChapters: unreadChapters.count(of: book.id)
                        )
                        .equatable()
                        .tag(book.id)
                        // With groups, the pager would take the 左滑 below (FB-184).
                        .background {
                            if page.isOnPager { ShelfPagerRowSwipeArbiter() }
                        }
                        // 左滑 (feedback #17), as legado's shelf: 置頂 and 刪除, the delete going
                        // through the same confirmation as the ••• menu's. The list only, and
                        // not under VoiceOver or Switch Control (`BookshelfRowSwipe`).
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if !isSelecting, offersSwipe {
                                Button(role: .destructive) { bookToDelete = book } label: {
                                    Label(localized("刪除"), systemImage: "trash")
                                }
                                Button { togglePin(book) } label: {
                                    Label(
                                        BookshelfPinLabel.title(isPinned: book.isPinned),
                                        systemImage: BookshelfPinLabel.systemImage(isPinned: book.isPinned)
                                    )
                                }
                                .tint(DSColor.accent)
                            }
                        }
                    case .folder(let name, let books):
                        BookshelfFolderRow(
                            name: name,
                            books: books,
                            isSelecting: isSelecting,
                            onOpen: { openedFolder = name },
                            onRename: { beginRenaming(group: name) },
                            onDissolve: { store.dissolveGroup(name) }
                        )
                        .equatable()
                        .moveDisabled(true)
                    }
                }
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 0, leading: hInset, bottom: 0, trailing: hInset))
                .listRowBackground(Color.clear)
                .background {
                    // The first row of the page in view measures its scroll for the title's fade.
                    if measuresTitleFade, !showsContinue, entry.id == entries.first?.id {
                        Color.clear.rootTabTitleScrollAnchor()
                    }
                }
                .transition(
                    reduceMotion
                        ? .opacity
                        : .opacity.combined(with: .move(edge: .leading))
                )
            }
            .onMove { src, dst in
                guard sortOrder == BookSortOrder.manual.rawValue else { return }
                // Folders stay put; a book dropped before one lands before its first book.
                let movingIds = src.compactMap { entries[$0].book?.id }
                let targetId: UUID? = dst < entries.count ? entries[dst].firstBookID : nil
                store.moveBooks(ids: movingIds, before: targetId)
            }
        }
        .hiddenScrollEdges()
        .listStyle(.plain)
        .environment(\.editMode, $editMode)
        .animation(reduceMotion ? nil : DSAnimation.standard, value: entries.map(\.id))
        .accessibilityIdentifier(shelfAccessibilityIdentifier(for: page, isInView: isInView, grid: false))
        .refreshable {
            await ChapterUpdater.refreshAll(bookStore: store)
        }
    }

    private func exportTXT(_ book: ReadingBook) {
        txtExport = BookTXTExport.Request(bookID: book.id)
    }

    /// 置頂 / 取消置頂: the shelf's swipe, its ••• menu and its VoiceOver actions.
    private func togglePin(_ book: ReadingBook) {
        withAnimation(reduceMotion ? nil : DSAnimation.standard) {
            store.setPinned(!book.isPinned, bookId: book.id)
        }
    }

    /// The page in view answers to `home_book_list` / `home_book_grid`, a group's page pushed
    /// from its folder to `home_folder_list` / `home_folder_grid`.
    private func shelfAccessibilityIdentifier(for page: ShelfPage, isInView: Bool, grid: Bool) -> String {
        let kind = grid ? "grid" : "list"
        if !page.isOnPager { return "home_folder_\(kind)" }
        return isInView ? "home_book_\(kind)" : "home_book_\(kind)_offscreen"
    }

    // MARK: - Book Grid
    private func bookGrid(entries: [ShelfEntry], page: ShelfPage, isInView: Bool) -> some View {
        let coverDisplaySize = gridCoverDisplaySize
        let selectedCoverScale = BookshelfGridSelectionStyle.liftScale(
            coverSize: coverDisplaySize,
            columnSpacing: gridColumnSpacing
        )
        // The grid has no List to draw selection for it: each cell shows its own place
        // in `selectedBookIds`, and a tap in 選取 toggles it instead of opening the book.
        let isSelecting = editMode == .active
        return ScrollViewReader { proxy in
            bookGridScrollView(
                entries: entries,
                page: page,
                isInView: isInView,
                coverDisplaySize: coverDisplaySize,
                selectedCoverScale: selectedCoverScale,
                isSelecting: isSelecting
            )
            .onChange(of: shelfScrollToTopRequest) {
                if shelfScrollToTopPage == page {
                    proxy.scrollTo(Self.gridTopAnchorID, anchor: .top)
                }
            }
        }
    }

    /// The grid's content, for `ScrollViewReader.scrollTo` to bring back to the top.
    private static let gridTopAnchorID = "bookshelf-grid-top"

    private func bookGridScrollView(
        entries: [ShelfEntry],
        page: ShelfPage,
        isInView: Bool,
        coverDisplaySize: CGSize,
        selectedCoverScale: CGFloat,
        isSelecting: Bool
    ) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                if showsContinueStrip(on: page) {
                    continueReadingStrip(page: page, horizontalInset: gridHorizontalInset)
                }
                LazyVGrid(
                    columns: gridColumns,
                    spacing: DSSpacing.lg
                ) {
                    ForEach(entries) { entry in
                        switch entry {
                        case .book(let book):
                            BookGridCell(
                                book: book,
                                isCompactLayout: isCompactFiveColumnGrid,
                                coverDisplaySize: coverDisplaySize,
                                isEditing: isSelecting,
                                isSelected: selectedBookIds.contains(book.id),
                                selectedCoverScale: selectedCoverScale,
                                transitionNamespace: bookTransition,
                                onOpen: { tapped in
                                    openBook(book, from: page, tapped: tapped)
                                },
                                onToggleSelection: { toggleSelection(of: book.id) },
                                onCoverFrameChange: { frame in
                                    readerGeometryStore.update(frame, for: book.id, onPage: page)
                                },
                                onEdit: { editingTarget = BookshelfEditingTarget(book: book, folder: page.folder) },
                                onDelete: { bookToDelete = book },
                                onShowWork: { showWorkDetail(for: book) },
                                onTogglePin: { togglePin(book) },
                                onAddToGroup: { groupingTarget = .book(book.id, folder: page.folder) },
                                onExportTXT: BookTXTExport.isOffered(for: book) ? { exportTXT(book) } : nil,
                                unreadChapters: unreadChapters.count(of: book.id)
                            )
                            .equatable()
                        case .folder(let name, let books):
                            BookshelfFolderGridCell(
                                name: name,
                                books: books,
                                isCompactLayout: isCompactFiveColumnGrid,
                                coverDisplaySize: coverDisplaySize,
                                isSelecting: isSelecting,
                                onOpen: { openedFolder = name },
                                onRename: { beginRenaming(group: name) },
                                onDissolve: { store.dissolveGroup(name) }
                            )
                            .equatable()
                        }
                    }
                }
                .padding(.horizontal, gridHorizontalInset)
                .padding(.vertical, DSSpacing.md)
            }
            .background {
                // The page in view measures its scroll for the title's fade; a group's page
                // pushed over the shelf leaves 書架's title alone.
                if isInView, page.isOnPager {
                    Color.clear.rootTabTitleScrollAnchor()
                }
            }
            .id(Self.gridTopAnchorID)
        }
        .accessibilityIdentifier(shelfAccessibilityIdentifier(for: page, isInView: isInView, grid: true))
        .hiddenScrollEdges()
        .animation(reduceMotion ? nil : DSAnimation.standard, value: entries.map(\.id))
        .animation(reduceMotion ? nil : DSAnimation.standard, value: gs.bookshelfGridColumnCount)
        .refreshable {
            await ChapterUpdater.refreshAll(bookStore: store)
        }
        .onGeometryChange(for: ShelfGridGeometry.self) { proxy in
            ShelfGridGeometry(proxy: proxy)
        } action: { geometry in
            gridGeometry = geometry
        }
    }

    /// Puts the book into the 選取 selection, or takes it out.
    private func toggleSelection(of bookID: UUID) {
        if selectedBookIds.remove(bookID) == nil {
            selectedBookIds.insert(bookID)
        }
    }

    /// 書籍資訊 as a destination pushed (iOS 17) by the page the book's ••• is on: 全部's
    /// pager (`folder` nil) or a group's page. Nil on iOS 18+. Carries the id rather
    /// than the book because `navigationDestination(item:)` needs a Hashable value,
    /// and the editor reads the live record from the store anyway.
    private func pushedEditingBookId(folder: String?) -> Binding<UUID?> {
        Binding(
            get: {
                guard BookInfoEditPresentationPolicy.prefersNavigationDestination,
                      let editingTarget, editingTarget.folder == folder else { return nil }
                return editingTarget.book.id
            },
            set: { if $0 == nil { editingTarget = nil } }
        )
    }

    /// 書籍資訊 as a sheet (iOS 18+) — nil on iOS 17.
    private var sheetEditingBook: Binding<ReadingBook?> {
        Binding(
            get: {
                BookInfoEditPresentationPolicy.prefersNavigationDestination
                    ? nil
                    : editingTarget?.book
            },
            set: { if $0 == nil { editingTarget = nil } }
        )
    }

    /// 書籍資訊 as a pushed page (iOS 17). 完成 closes it by clearing the destination's
    /// item, which pops just this page (see `EditBookSheet`).
    @ViewBuilder
    private func editingPage(for bookId: UUID) -> some View {
        if let book = store.books.first(where: { $0.id == bookId }) {
            EditBookSheet(book: book, presentation: .push) { newTitle, newAuthor, newGroup, newIntro in
                saveBookInfo(of: book.id, title: newTitle, author: newAuthor, group: newGroup, intro: newIntro)
                editingTarget = nil
            }
            .environmentObject(store)
        }
    }

    private func saveBookInfo(of bookId: UUID, title: String, author: String, group: String, intro: String) {
        store.updateBook(bookId: bookId, title: title, author: author)
        store.setGroup(group, for: bookId)
        store.setCustomIntro(intro, for: bookId)
    }

    /// 作品詳情 (unified library 5f): the copy as the shelf's own item, as Explore's cards
    /// freeze theirs.
    private func showWorkDetail(for book: ReadingBook) {
        shelfWork = ShelfProvider(store: store).items([book]).first.flatMap(WorkDetailRoute.init)
    }
}

// MARK: - Edit Book Info Sheet

/// How 書籍資訊 is being shown. On iOS 17 the bookshelf pushes it so its image
/// pickers are first-level presentations — see `BookInfoEditPresentationPolicy`.
enum BookInfoEditPresentation {
    case sheet
    case push
}

struct EditBookSheet: View {
    let book: ReadingBook
    var presentation: BookInfoEditPresentation = .sheet
    /// Title, author, group and the reader's own description (`ReadingBook.customIntro`).
    let onSave: (String, String, String, String) -> Void

    @State private var titleInput: String
    @State private var introInput: String
    @State private var authorInput: String
    @State private var groupInput: String
    @State private var coverUrlInput: String
    @State private var isApplyingCover = false
    @State private var coverErrorMessage: String?
    /// Who gave the description and cover the filler filled in, when either is in effect
    /// (unified library 3a-2): the sheet offers to remove them. Read from the sidecar once.
    @State private var filledIntroOrigin: String?
    @State private var filledCoverOrigin: String?
    @Environment(\.presentationMode) var dismiss
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @EnvironmentObject private var store: BookStore

    init(
        book: ReadingBook,
        presentation: BookInfoEditPresentation = .sheet,
        onSave: @escaping (String, String, String, String) -> Void
    ) {
        self.book = book
        self.presentation = presentation
        self.onSave = onSave
        _titleInput = State(initialValue: book.title)
        _authorInput = State(initialValue: book.author)
        _groupInput = State(initialValue: book.group)
        // Only the reader's own: empty, the page shows the book's or its source's.
        _introInput = State(initialValue: book.customIntro ?? "")
        // The remote address currently in effect: the user's own if they set one,
        // otherwise whatever the source gave us, so the field starts truthful.
        let customUrl = book.customCoverUrl == ReadingBook.localCustomCoverMarker
            ? nil
            : book.customCoverUrl
        _coverUrlInput = State(initialValue: customUrl ?? book.coverUrl ?? "")
    }

    /// The book as the store currently has it — `book` is the snapshot the sheet
    /// was opened with, and every cover action writes through the store.
    private var liveBook: ReadingBook {
        store.books.first { $0.id == book.id } ?? book
    }

    var body: some View {
        switch presentation {
        case .sheet:
            NavigationStack {
                editorContent
                    .toolbarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                dismiss.wrappedValue.dismiss()
                            } label: {
                                Image(systemName: "xmark")
                            }
                            .accessibilityLabel(localized("關閉"))
                        }
                        saveToolbarItem
                    }
            }
        case .push:
            // Pushed from the shelf: the back button is the way out, so no 關閉.
            editorContent
                .toolbarTitleDisplayMode(.inline)
                .toolbar { saveToolbarItem }
        }
    }

    private var saveToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                onSave(titleInput, authorInput, groupInput, introInput)
                // Pushed, the presenter closes the page by clearing its item: on iOS 17.5
                // `dismiss()` from a page a group's page pushed does nothing.
                if presentation == .sheet { dismiss.wrappedValue.dismiss() }
            } label: {
                Image(systemName: "checkmark")
            }
            .accessibilityLabel(localized("完成"))
            .disabled(titleInput.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private var editorContent: some View {
            AdaptiveSheetContainer(maxWidth: DSLayout.readableCompactWidth) {
                Form {
                    coverSection

                    Section(header: Text(localized("基本資訊")).foregroundStyle(DSColor.textSecondary)) {
                        HStack {
                            Text(localized("書名"))
                                .foregroundStyle(DSColor.textPrimary)
                            Spacer()
                            TextField(localized("書名"), text: $titleInput)
                                .multilineTextAlignment(.trailing)
                        }
                        HStack {
                            Text(localized("作者"))
                                .foregroundStyle(DSColor.textPrimary)
                            Spacer()
                            TextField(localized("作者"), text: $authorInput)
                                .multilineTextAlignment(.trailing)
                        }
                        HStack {
                            Text(localized("分組"))
                                .foregroundStyle(DSColor.textPrimary)
                            Spacer()
                            TextField(localized("未分組"), text: $groupInput)
                                .multilineTextAlignment(.trailing)
                        }
                        if !store.allGroups.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(store.allGroups, id: \.self) { g in
                                        Button(g) { groupInput = g }
                                            .font(DSFont.caption)
                                            .padding(.horizontal, 10).padding(.vertical, 4)
                                            .background(groupInput == g ? DSColor.accent.opacity(0.2) : Color.secondary.opacity(0.1))
                                            .foregroundColor(groupInput == g ? DSColor.accent : DSColor.textSecondary)
                                            .clipShape(Capsule())
                                    }
                                }
                            }
                        }
                    }
                    .interfaceSectionSurface()
                    Section {
                        TextField(localized("簡介"), text: $introInput, axis: .vertical)
                            .lineLimit(3...10)
                            .accessibilityIdentifier("bookInfo.intro")
                        if let origin = filledIntroOrigin, introInput.isEmpty {
                            removeFilledButton(localized("移除自動補上的簡介"), origin: origin) {
                                store.removeFilledValue(.intro, of: book.id)
                                filledIntroOrigin = nil
                            }
                        }
                    } header: {
                        Text(localized("簡介")).foregroundStyle(DSColor.textSecondary)
                    } footer: {
                        // The field holds only the reader's own text, so it is empty for a book
                        // whose page does show a description; this says where that one comes from.
                        Text(localized("留空時顯示書本或來源提供的簡介。"))
                            .dsSectionFooter()
                    }
                    .interfaceSectionSurface()
                    Section(header: Text(localized("閱讀進度")).foregroundStyle(DSColor.textSecondary)) {
                        HStack {
                            Text(localized("目前進度"))
                                .foregroundStyle(DSColor.textPrimary)
                            Spacer()
                            Text("\(Int(book.currentPosition * 100))%")
                                .foregroundStyle(DSColor.textSecondary)
                        }
                        HStack {
                            Text(localized("加入時間"))
                                .foregroundStyle(DSColor.textPrimary)
                            Spacer()
                            Text(book.addedDate, style: .date)
                                .foregroundStyle(DSColor.textSecondary)
                        }
                        HStack {
                            Text(localized("來源"))
                                .foregroundStyle(DSColor.textPrimary)
                            Spacer()
                            Text(SourceLabel.text(for: book, record: .derived(from: book, context: .live()),
                                                 moduleTitle: { RuleModuleLibrary.shared.installed(id: $0)?.module.title }))
                                .foregroundStyle(DSColor.textSecondary)
                        }
                    }
                    .interfaceSectionSurface()
                }
                .softScrollEdges()
                .task { loadFilledOrigins() }
                .navigationTitle(localized("書籍資訊"))
                .themedAppSurface(for: .bookshelf)
                .alert(
                    localized("封面設定失敗"),
                    isPresented: Binding(
                        get: { coverErrorMessage != nil },
                        set: { if !$0 { coverErrorMessage = nil } }
                    )
                ) {
                    Button(localized("確定"), role: .cancel) {}
                } message: {
                    Text(coverErrorMessage ?? "")
                }
        }
    }

    // MARK: - Cover

    /// Legado's 换封面 block: the cover as the page's hero, a cross-source cover
    /// search, a local pick, a reset, and the raw address.
    @ViewBuilder
    private var coverSection: some View {
        // Full-bleed and card-less: the hero paints its own backdrop, so it takes
        // the row edge to edge and hands back a clear row instead of a surface.
        Section {
            coverHero
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }

        Section {
            // Pushed, not presented: a nested sheet is the shape iOS 17 drops
            // (Technotes/iOS17MenuModalPresentation.md), and internal navigation
            // inside a sheet is the sanctioned pattern anyway.
            NavigationLink {
                OnlineCoverSearchView(
                    title: liveBook.title,
                    author: liveBook.author
                ) { candidate in
                    applyCover(url: candidate.coverUrl, sourceId: candidate.sourceId)
                }
            } label: {
                SettingsRowLabel(localized("封面搜索"), systemImage: "globe")
            }
            .disabled(isApplyingCover)

            NavigationLink {
                ChangeCoverView(
                    bookId: book.id,
                    title: liveBook.title,
                    author: liveBook.author
                ) { candidate in
                    applyCover(url: candidate.coverUrl, sourceId: candidate.sourceId)
                }
            } label: {
                SettingsRowLabel(localized("換封面"), systemImage: "books.vertical")
            }
            .disabled(isApplyingCover)

            ImageSourcePickerButton(
                accessibilityTitle: localized("選擇封面圖片"),
                onPick: handleCoverPick
            ) {
                Label(localized("選擇圖片"), systemImage: "photo")
            }
            .disabled(isApplyingCover)

            if liveBook.hasCustomCover {
                Button(role: .destructive) {
                    store.resetCover(bookId: book.id)
                    coverUrlInput = liveBook.coverUrl ?? ""
                } label: {
                    Label(localized("重設封面"), systemImage: "arrow.uturn.backward")
                }
                .disabled(isApplyingCover)
            }
            if let origin = filledCoverOrigin, store.filledCovers.path(for: liveBook) != nil {
                removeFilledButton(localized("移除自動補上的封面"), origin: origin) {
                    store.removeFilledValue(.cover, of: book.id)
                    filledCoverOrigin = nil
                }
            }
        } header: {
            Text(localized("封面"))
                .foregroundStyle(DSColor.textSecondary)
        } footer: {
            Text(localized("封面搜索會上網找封面；換封面則在你已加入的來源配置裡，尋找同書名同作者的封面。"))
                .dsSectionFooter()
        }
        .interfaceSectionSurface()

        Section {
            TextField(localized("封面網址"), text: $coverUrlInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .accessibilityLabel(localized("封面網址"))

            Button {
                applyCover(url: coverUrlInput, sourceId: liveBook.bookSourceId)
            } label: {
                Label(localized("套用網址"), systemImage: "arrow.down.circle")
            }
            .disabled(isApplyingCover || !canApplyCoverUrl)
        } footer: {
            Text(localized("貼上圖片網址後，點「套用網址」下載為封面。"))
                .dsSectionFooter()
        }
        .interfaceSectionSurface()
    }

    /// A filled value's 移除, naming where it came from.
    private func removeFilledButton(_ title: String, origin: String, action: @escaping () -> Void) -> some View {
        Button(role: .destructive, action: action) {
            Label {
                VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                    Text(title)
                    Text(String(format: localized("自動補上・%@"), origin))
                        .font(DSFont.caption)
                        .foregroundStyle(DSColor.textSecondary)
                }
            } icon: {
                Image(systemName: "trash")
            }
        }
    }

    private func loadFilledOrigins() {
        filledIntroOrigin = store.filledValue(.intro, of: liveBook).map { FilledMetadata.providerName($0.provider) }
        filledCoverOrigin = store.filledValue(.cover, of: liveBook).map { FilledMetadata.providerName($0.provider) }
    }

    private var canApplyCoverUrl: Bool {
        let trimmed = coverUrlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else { return false }
        return url.scheme?.hasPrefix("http") == true
    }

    /// The artwork itself, filling whatever frame the caller gives it: the user's
    /// own image when they set one, otherwise the source's cover. Loaded like a
    /// shelf card, off the main thread, at the hero's size.
    private var coverArtwork: some View {
        BookshelfCoverArtwork(
            book: liveBook,
            plan: .bookInfo(for: liveBook, filledCover: store.filledCovers.path(for: liveBook)),
            displaySize: CGSize(width: DSLayout.bookCoverHeroWidth, height: DSLayout.bookCoverHeroHeight)
        )
    }

    /// 書籍資訊 opens on the cover: the artwork at a size worth looking at, lifted
    /// off a blurred wash of itself that melts into the page background.
    ///
    /// Both layers render one `coverArtwork` value. They request the same size, so
    /// the pipeline decodes the file once for both.
    private var coverHero: some View {
        let artwork = coverArtwork
        let shape = RoundedRectangle(cornerRadius: DSRadius.xl, style: .continuous)

        return ZStack {
            artwork

            if isApplyingCover {
                Color.black.opacity(0.35)
                ProgressView()
                    .tint(.white)
            }
        }
        .frame(width: DSLayout.bookCoverHeroWidth, height: DSLayout.bookCoverHeroHeight)
        .clipShape(shape)
        .overlay(shape.stroke(DSColor.textSecondary.opacity(0.2), lineWidth: 0.5))
        .shadow(
            color: DSColor.coverHeroShadow,
            radius: DSLayout.bookCoverHeroShadowRadius,
            y: DSLayout.bookCoverHeroShadowOffsetY
        )
        .padding(.vertical, DSSpacing.xl)
        .frame(maxWidth: .infinity)
        .background { coverHeroBackdrop(artwork) }
        // One image, not an interactive element; the buttons below act on it.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            isApplyingCover ? localized("正在套用封面") : localized("目前封面")
        )
    }

    /// The same artwork blurred out into a colour wash behind the hero. Purely
    /// decorative and carrying no state, so Reduce Transparency drops it entirely
    /// and the cover sits on the plain page background instead.
    @ViewBuilder
    private func coverHeroBackdrop<Artwork: View>(_ artwork: Artwork) -> some View {
        if !reduceTransparency {
            GeometryReader { proxy in
                artwork
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    // `opaque: true` samples the edge pixels instead of the
                    // transparency outside the frame, so the wash keeps its
                    // strength at the edges rather than fading into a halo.
                    .blur(radius: DSLayout.bookCoverHeroBackdropBlur, opaque: true)
                    .clipped()
            }
            .saturation(DSLayout.bookCoverHeroBackdropSaturation)
            .opacity(DSLayout.bookCoverHeroBackdropOpacity)
            .mask { coverHeroBackdropFade }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// Soft top and bottom edges so the wash reads as light coming off the cover,
    /// not a band pasted across the top of the form. The form's own inset above
    /// the first section means a hard top edge would show as a seam.
    private var coverHeroBackdropFade: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.16),
                .init(color: .black, location: 0.58),
                .init(color: .clear, location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private func applyCover(url: String, sourceId: UUID?) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isApplyingCover = true
        Task {
            let applied = await store.applyCustomCover(
                bookId: book.id, coverUrl: trimmed, sourceId: sourceId
            )
            isApplyingCover = false
            if applied {
                coverUrlInput = trimmed
            } else {
                coverErrorMessage = localized("無法下載這張封面，請換一張或檢查網路。")
            }
        }
    }

    private func handleCoverPick(_ result: Result<PickedImageSource, PickedImageError>) {
        switch result {
        case .success(.data(let data)):
            storePickedCover(data)
        case .success(.file(let url)):
            guard let data = try? Data(contentsOf: url) else {
                coverErrorMessage = localized("無法讀取圖片。")
                return
            }
            storePickedCover(data)
        case .failure(let error):
            coverErrorMessage = localized(error.messageKey)
        }
    }

    private func storePickedCover(_ data: Data) {
        guard store.applyCustomCover(bookId: book.id, imageData: data) else {
            coverErrorMessage = localized("無法讀取圖片。")
            return
        }
        coverUrlInput = ""
    }
}

// MARK: - Empty Bookshelf
struct EmptyLibraryView: View {
    @Binding var showAdd: Bool
    @State private var appeared = false
    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "books.vertical")
                .font(DSFont.fixed(size: 72))
                .foregroundColor(DSColor.textSecondary.opacity(0.35))
            Text(localized("書架還是空的"))
                .font(DSFont.title2.weight(.semibold))
                .foregroundStyle(DSColor.textPrimary)
            Text(localized("匯入 TXT 文件，或是輸入網址\n抓取網頁小說加入書架"))
                .font(DSFont.subheadline).foregroundColor(DSColor.textSecondary).multilineTextAlignment(.center)
            Button {
                showAdd = true
            } label: {
                Label(localized("添加書籍"), systemImage: "plus")
                    .font(DSFont.headline).foregroundStyle(DSColor.textOnAccent)
                    .padding(.horizontal, DSSpacing.xxl).padding(.vertical, 14)
                    .background(DSColor.accent).clipShape(Capsule())
            }
            NavigationLink {
                SearchView()
            } label: {
                Label(localized("搜索書籍"), systemImage: "magnifyingglass")
                    .font(DSFont.subheadline.weight(.medium))
                    .foregroundStyle(DSColor.textPrimary)
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .padding()
        .opacity(appeared ? 1 : 0)
        .onAppear {
            withAnimation(DSAnimation.standard) { appeared = true }
        }
    }
}

// MARK: - Book Row (Apple Books Style)
struct BookRow: View {
    let book: ReadingBook
    var isEditing: Bool = false
    var transitionNamespace: Namespace.ID? = nil
    let onTap: (BookshelfTappedCover) -> Void
    var onCoverFrameChange: ((CGRect) -> Void)? = nil
    let onEdit: () -> Void
    let onDelete: () -> Void
    /// 作品詳情 (5f), offered for every book.
    var onShowWork: (() -> Void)? = nil
    /// 置頂 / 取消置頂 (feedback #17).
    var onTogglePin: (() -> Void)? = nil
    /// 加入分組 for this one book.
    var onAddToGroup: (() -> Void)? = nil
    /// 匯出 TXT, for a book with downloaded chapters (feedback #351).
    var onExportTXT: (() -> Void)? = nil
    /// The list gives the row its 左滑 (置頂, 刪除), and the system hands those to VoiceOver.
    /// When it does not (`BookshelfRowSwipe`), or the row is not in that list, the row offers
    /// them as its own actions.
    var swipeIsOffered: Bool = false
    /// The chapters left to read, when the shelf shows them.
    var unreadChapters: Int? = nil

    /// A row's cover. A group's folder in the list takes the same frame.
    static let coverSize = CGSize(width: 45, height: 65)
    private let coverW: CGFloat = BookRow.coverSize.width
    private let coverH: CGFloat = BookRow.coverSize.height
    @State private var coverFrame = BookshelfCoverFrameBox()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if isEditing {
            // Let List retain its native multi-selection accessibility actions.
            content
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(BookshelfAccessibility.description(for: book, unreadChapters: unreadChapters))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { openBook() }
                .accessibilityActions {
                    if let onShowWork {
                        Button(localized("作品詳情")) { onShowWork() }
                    }
                    // With the swipe, 置頂 and 刪除 reach VoiceOver as the swipe's own actions.
                    if !swipeIsOffered, let onTogglePin {
                        Button(BookshelfPinLabel.title(isPinned: book.isPinned)) { onTogglePin() }
                    }
                    if let onAddToGroup {
                        Button(localized("加入分組")) { onAddToGroup() }
                    }
                    if let onExportTXT {
                        Button(localized("匯出 TXT")) { onExportTXT() }
                    }
                    Button(localized("編輯書籍資訊")) { onEdit() }
                    if !swipeIsOffered {
                        Button(localized("刪除書籍"), role: .destructive) { onDelete() }
                    }
                }
        }
    }

    private func openBook() {
        onTap(coverFrame.tappedCover())
    }

    private var content: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                // In edit mode the row is plain content so the List's native selection circle handles
                // taps; otherwise it's a button that opens the book.
                if isEditing {
                    rowContent
                } else {
                    Button(action: openBook) { rowContent }

                    VStack {
                        Spacer(minLength: 0)
                        HStack(spacing: 12) {
                            if book.offlineDownloadState == .downloading {
                                BookSyncIndicator(progress: offlineDownloadProgress)
                            }
                            BookOverflowMenu(
                                iconSize: 16,
                                isPinned: book.isPinned,
                                onEdit: onEdit,
                                onDelete: onDelete,
                                onShowWork: onShowWork,
                                onTogglePin: onTogglePin,
                                onAddToGroup: onAddToGroup,
                                onExportTXT: onExportTXT
                            )
                        }
                    }
                }
            }
            .padding(.vertical, 10)

            Rectangle()
                .fill(Color(uiColor: .separator))
                .frame(height: 0.5)
        }
    }

    private var rowContent: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if #available(iOS 18.0, *), let ns = transitionNamespace {
                    bookCover.matchedTransitionSource(id: book.id, in: ns)
                } else {
                    bookCover
                }
            }
            .reportBookshelfCoverFrame(into: coverFrame, onChange: onCoverFrameChange)

            VStack(alignment: .leading, spacing: 5) {
                Text(book.title)
                    .font(DSFont.bookshelfRowTitle)
                    .lineLimit(2)
                    .foregroundStyle(DSColor.textPrimary)

                if !book.author.isEmpty {
                    Text(book.author)
                        .font(DSFont.footnote)
                        .foregroundColor(DSColor.textSecondary)
                        .lineLimit(1)
                }

                if let latest = book.latestChapterDisplayTitle {
                    Text(localized("最新") + " · " + latest)
                        .font(DSFont.caption)
                        .foregroundColor(DSColor.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                HStack(spacing: 6) {
                    if book.isPinned {
                        // Read in the row's label (`BookshelfAccessibility`), not on its own.
                        Image(systemName: "pin.fill")
                            .font(DSFont.caption)
                            .foregroundStyle(DSColor.textSecondary)
                            .accessibilityHidden(true)
                    }
                    if book.hasNewChapterUpdate {
                        updateBadge
                    }
                    progressBadge
                    if let unreadChapters {
                        Text(BookshelfAccessibility.unread(unreadChapters))
                            .font(DSFont.caption)
                            .foregroundStyle(DSColor.textSecondary)
                    }
                }
            }
            .padding(.top, 2)

            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    /// Offline-download progress (downloaded chapters / total), or nil when the
    /// chapter count isn't known yet (indeterminate).
    private var offlineDownloadProgress: Double? {
        let total = book.offlineDownloadTask?.clamped(to: book.totalChapterNum ?? 0)?.totalChapterCount
            ?? book.totalChapterNum
        guard let total, total > 0 else { return nil }
        return min(1, Double(book.downloadedChapterCount) / Double(total))
    }

    /// "更新" pill shown when a refresh found new chapters the user hasn't opened yet.
    private var updateBadge: some View {
        Text(localized("更新"))
            .font(DSFont.fixed(size: 11, weight: .bold))
            .foregroundStyle(DSColor.textOnAccent)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(DSColor.accent)
            .clipShape(Capsule())
            .accessibilityLabel(localized("有新章節"))
    }

    @ViewBuilder
    private var progressBadge: some View {
        if book.shouldShowNewOnBookshelf {
            Text(localized("新增"))
                .font(DSFont.fixed(size: 11, weight: .bold))
                .foregroundColor(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color(red: 0.03, green: 0.31, blue: 0.58))
                .clipShape(Capsule())
        } else if book.currentPosition >= 0.99 {
            Text(localized("已讀完"))
                .font(DSFont.caption)
                .foregroundColor(DSColor.textSecondary)
        } else {
            Text("\(Int(book.currentPosition * 100))%")
                .font(DSFont.caption)
                .foregroundColor(DSColor.textSecondary)
        }
    }

    private var bookCover: some View {
        BookshelfCoverStyle.artwork(
            for: book,
            colorScheme: colorScheme,
            displaySize: CGSize(width: coverW, height: coverH)
        )
            .frame(width: coverW, height: coverH)
            .clipShape(RoundedRectangle(cornerRadius: BookshelfCoverStyle.cornerRadius))
            .shadow(color: .black.opacity(0.08), radius: 15, x: 0, y: 10)
            .overlay(alignment: .bottomTrailing) {
                if let symbol = ContentKind(book.resolvedPipelineKind).coverBadgeSymbol {
                    MediaCoverBadge(systemImage: symbol, glyphSize: 7)
                }
            }
    }

}

// MARK: - Book Sync Indicator

/// Cloud-in-a-ring shown on a bookshelf row only while the book is downloading
/// for offline reading. Determinate when the chapter count is known; otherwise a
/// small spinner. Hidden entirely when no sync is in progress.
private struct BookSyncIndicator: View {
    /// Download progress 0...1, or nil for indeterminate.
    let progress: Double?

    var body: some View {
        ZStack {
            if let progress {
                Circle()
                    .stroke(DSColor.accent.opacity(0.18), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: max(0.02, progress))
                    .stroke(DSColor.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(DSAnimation.standard, value: progress)
                Image(systemName: "arrow.down")
                    .font(DSFont.fixed(size: 10, weight: .semibold))
                    .foregroundColor(DSColor.accent)
            } else {
                ProgressView()
                    .scaleEffect(0.7)
            }
        }
        .frame(width: 26, height: 26)
        .accessibilityLabel(localized("下載中"))
    }
}

// MARK: - Book Grid Cell
struct BookGridCell: View {
    let book: ReadingBook
    var isCompactLayout: Bool = false
    /// The cover's frame as the grid lays it out; picks the decode size.
    var coverDisplaySize: CGSize = .zero
    /// 選取 is on: a tap selects the book instead of opening it, and the cover shows
    /// whether it is in the selection. The shelf owns the selection; the cell reports taps.
    var isEditing: Bool = false
    var isSelected: Bool = false
    /// How much a selected cover lifts, from `BookshelfGridSelectionStyle.liftScale`.
    var selectedCoverScale: CGFloat = 1
    var transitionNamespace: Namespace.ID? = nil
    let onOpen: (BookshelfTappedCover) -> Void
    var onToggleSelection: () -> Void = {}
    var onCoverFrameChange: ((CGRect) -> Void)? = nil
    let onEdit: () -> Void
    let onDelete: () -> Void
    /// 作品詳情 (5f), offered for every book.
    var onShowWork: (() -> Void)? = nil
    /// 置頂 / 取消置頂 (feedback #17): the grid has no swipe, so its ••• offers it.
    var onTogglePin: (() -> Void)? = nil
    /// 加入分組 for this one book.
    var onAddToGroup: (() -> Void)? = nil
    /// 匯出 TXT, for a book with downloaded chapters (feedback #351).
    var onExportTXT: (() -> Void)? = nil
    /// The chapters left to read, when the shelf shows them: in the percentage's place.
    var unreadChapters: Int? = nil
    @State private var coverFrame = BookshelfCoverFrameBox()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: DSLayout.bookshelfGridCoverTitleSpacing) {
            Button(action: activate) {
                ZStack(alignment: .topTrailing) {
                    Group {
                        if #available(iOS 18.0, *), let ns = transitionNamespace {
                            coverView.matchedTransitionSource(id: book.id, in: ns)
                        } else {
                            coverView
                        }
                    }
                    .reportBookshelfCoverFrame(into: coverFrame, onChange: onCoverFrameChange)
                    if let badge = progressBadge {
                        Text(badge)
                            .font(DSFont.fixed(size: 10, weight: .semibold))
                            .foregroundStyle(DSColor.textOnAccent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(DSColor.accent.opacity(0.85))
                            .clipShape(Capsule())
                            .padding(6)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if book.hasNewChapterUpdate {
                        Text(localized("更新"))
                            .font(DSFont.fixed(size: 10, weight: .bold))
                            .foregroundStyle(DSColor.textOnAccent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(DSColor.accent)
                            .clipShape(Capsule())
                            .padding(6)
                            .accessibilityLabel(localized("有新章節"))
                    }
                }
                // While 選取 is on, a cover out of the selection dims and one in it
                // lifts. The mark sits outside the dimming, so it stays white.
                .opacity(isEditing && !isSelected ? DSLayout.bookshelfUnselectedCoverOpacity : 1)
                .overlay(alignment: .bottomTrailing) {
                    if isEditing {
                        BookshelfSelectionMark(isSelected: isSelected)
                            .padding(isCompactLayout ? DSSpacing.xs : DSSpacing.sm)
                            .transition(.opacity)
                    }
                }
                .scaleEffect(coverLiftScale, anchor: BookshelfGridSelectionStyle.liftAnchor)
                // However the selection changed: a tap, 全選, or clearing it.
                .animation(DSAnimation.standard, value: isSelected)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                Text(book.title)
                    .font(DSFont.bookshelfGridTitle(compact: isCompactLayout))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(DSColor.textPrimary)

                HStack(alignment: .center, spacing: 2) {
                    Text(book.author)
                        .font(DSFont.caption2)
                        .foregroundColor(DSColor.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    BookOverflowMenu(
                        iconSize: isCompactLayout ? 13 : 14,
                        controlSize: isCompactLayout ? 28 : 32,
                        isPinned: book.isPinned,
                        onEdit: onEdit,
                        onDelete: onDelete,
                        onShowWork: onShowWork,
                        onTogglePin: onTogglePin,
                        onAddToGroup: onAddToGroup,
                        onExportTXT: onExportTXT
                    )
                    // 選取 takes the per-book menu away, as it does in the list. It keeps
                    // its room, so the shelf does not reflow on the way in and out.
                    .opacity(isEditing ? 0 : 1)
                    .allowsHitTesting(!isEditing)
                }
            }
            // While selecting, the title and author select the book too.
            .contentShape(Rectangle())
            .gesture(TapGesture().onEnded(onToggleSelection), including: isEditing ? .all : .subviews)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(BookshelfAccessibility.description(for: book, unreadChapters: unreadChapters))
        .accessibilityAddTraits(isEditing && isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { activate() }
        // The overflow menu is no longer its own element, so its items become the
        // cell's rotor actions instead — gone with the menu while selecting.
        .accessibilityActions {
            if !isEditing {
                if let onShowWork {
                    Button(localized("作品詳情")) { onShowWork() }
                }
                // The grid has no swipe: 置頂 is the ••• menu's, and VoiceOver's here.
                if let onTogglePin {
                    Button(BookshelfPinLabel.title(isPinned: book.isPinned)) { onTogglePin() }
                }
                if let onAddToGroup {
                    Button(localized("加入分組")) { onAddToGroup() }
                }
                if let onExportTXT {
                    Button(localized("匯出 TXT")) { onExportTXT() }
                }
                Button(localized("編輯書籍資訊")) { onEdit() }
                Button(localized("刪除書籍"), role: .destructive) { onDelete() }
            }
        }
    }

    /// How many chapters are unread, or how far the book is read.
    private var progressBadge: String? {
        if let unreadChapters { return "\(unreadChapters)" }
        guard book.currentPosition > 0.01, book.currentPosition < 0.99 else { return nil }
        return "\(Int(book.currentPosition * 100))%"
    }

    /// Opens the book, or while selecting, puts it in or out of the selection.
    private func activate() {
        if isEditing {
            onToggleSelection()
        } else {
            onOpen(coverFrame.tappedCover())
        }
    }

    /// A selected cover lifts; with Reduce Motion it stays put and the dimming and the
    /// mark alone tell it apart.
    private var coverLiftScale: CGFloat {
        isEditing && isSelected && !reduceMotion ? selectedCoverScale : 1
    }

    private var coverView: some View {
        Color.clear
            .aspectRatio(2/3, contentMode: .fit)
            .overlay(
                BookshelfCoverStyle.artwork(
                    for: book,
                    colorScheme: colorScheme,
                    displaySize: coverDisplaySize
                )
            )
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: BookshelfCoverStyle.cornerRadius))
            .shadow(color: .black.opacity(0.18), radius: 4, x: 0, y: 2)
            .overlay(alignment: .bottomTrailing) {
                // The selection mark takes this corner while selecting.
                if let symbol = ContentKind(book.resolvedPipelineKind).coverBadgeSymbol, !isEditing {
                    MediaCoverBadge(systemImage: symbol, glyphSize: 11)
                }
            }
    }

}

// MARK: - Group Folder

/// A group on 全部: the covers of its first four books, two by two, in the frame a book's
/// cover takes — a folder, as iOS gathers apps. A group of fewer books leaves the rest of
/// the folder empty. It fills the frame it is given; `displaySize` is that frame, and sets
/// the margins and the covers' decode size.
private struct BookshelfFolderCover: View {
    let books: [ReadingBook]
    let displaySize: CGSize
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let inset = displaySize.width * DSLayout.bookshelfFolderInsetRatio
        let spacing = displaySize.width * DSLayout.bookshelfFolderSpacingRatio
        let coverSize = CGSize(
            width: max(0, (displaySize.width - inset * 2 - spacing) / 2),
            height: max(0, (displaySize.height - inset * 2 - spacing) / 2)
        )
        Grid(horizontalSpacing: spacing, verticalSpacing: spacing) {
            GridRow {
                cover(0, displaySize: coverSize)
                cover(1, displaySize: coverSize)
            }
            GridRow {
                cover(2, displaySize: coverSize)
                cover(3, displaySize: coverSize)
            }
        }
        .padding(inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DSColor.surface)
    }

    private func cover(_ index: Int, displaySize: CGSize) -> some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if books.indices.contains(index) {
                    BookshelfCoverStyle.artwork(for: books[index], colorScheme: colorScheme, displaySize: displaySize)
                }
            }
            .clipShape(RoundedRectangle(
                cornerRadius: BookshelfCoverStyle.cornerRadius * DSLayout.bookshelfFolderCoverRadiusRatio
            ))
    }
}

/// How a group names itself: its name, and how many books are in it.
private enum BookshelfFolderLabel {
    static func count(_ bookCount: Int) -> String {
        String(format: localized("%d 本"), bookCount)
    }

    static func accessibilityLabel(name: String, books: [ReadingBook]) -> String {
        name + "，" + count(books.count)
    }
}

/// A group on 全部 in the list: its folder where a book's cover would be, its name, and how
/// many books it holds, with 重命名分組 and 解散分組 in a ••• where a book has its own. A tap
/// opens the group's page. 選取 takes books only, so the folder dims and takes no taps while
/// it is on, and its ••• goes as a book's does.
private struct BookshelfFolderRow: View {
    let name: String
    let books: [ReadingBook]
    var isSelecting = false
    let onOpen: () -> Void
    var onRename: () -> Void = {}
    var onDissolve: () -> Void = {}
    @State private var confirmsDissolving = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                Button(action: onOpen) {
                    HStack(alignment: .top, spacing: 12) {
                        BookshelfFolderCover(books: books, displaySize: BookRow.coverSize)
                            .frame(width: BookRow.coverSize.width, height: BookRow.coverSize.height)
                            .clipShape(RoundedRectangle(cornerRadius: BookshelfCoverStyle.cornerRadius))
                            .shadow(color: .black.opacity(0.08), radius: 15, x: 0, y: 10)

                        VStack(alignment: .leading, spacing: 5) {
                            Text(name)
                                .font(DSFont.bookshelfRowTitle)
                                .lineLimit(2)
                                .foregroundStyle(DSColor.textPrimary)
                            Text(BookshelfFolderLabel.count(books.count))
                                .font(DSFont.footnote)
                                .foregroundColor(DSColor.textSecondary)
                                .lineLimit(1)
                        }
                        .padding(.top, 2)

                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .opacity(isSelecting ? DSLayout.bookshelfUnselectedCoverOpacity : 1)

                if !isSelecting {
                    VStack {
                        Spacer(minLength: 0)
                        BookshelfFolderMenu(
                            iconSize: 16,
                            onRename: onRename,
                            onDissolve: { confirmsDissolving = true }
                        )
                        .confirmsDissolving(group: name, isPresented: $confirmsDissolving, onDissolve: onDissolve)
                    }
                }
            }
            .padding(.vertical, 10)

            Rectangle()
                .fill(Color(uiColor: .separator))
                .frame(height: 0.5)
        }
        .disabled(isSelecting)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(BookshelfFolderLabel.accessibilityLabel(name: name, books: books))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpen() }
        // The ••• is not its own element, so its items are the folder's rotor actions.
        .accessibilityActions {
            if !isSelecting {
                Button(localized("重命名分組")) { onRename() }
                Button(localized("解散分組"), role: .destructive) { confirmsDissolving = true }
            }
        }
        .accessibilityIdentifier("home_group_folder")
    }
}

/// A group on 全部 in the grid: its folder in a book's cover's place, its name in the
/// title's, and how many books it holds in the author's, with the group's ••• beside it as
/// a book has its own.
private struct BookshelfFolderGridCell: View {
    let name: String
    let books: [ReadingBook]
    var isCompactLayout = false
    /// The cover's frame as the grid lays it out, which the folder takes.
    var coverDisplaySize: CGSize = .zero
    var isSelecting = false
    let onOpen: () -> Void
    var onRename: () -> Void = {}
    var onDissolve: () -> Void = {}
    @State private var confirmsDissolving = false

    private var menuControlSize: CGFloat { isCompactLayout ? 28 : 32 }

    var body: some View {
        VStack(alignment: .leading, spacing: DSLayout.bookshelfGridCoverTitleSpacing) {
            Button(action: onOpen) {
                Color.clear
                    .aspectRatio(2/3, contentMode: .fit)
                    .overlay(BookshelfFolderCover(books: books, displaySize: coverDisplaySize))
                    .clipShape(RoundedRectangle(cornerRadius: BookshelfCoverStyle.cornerRadius))
                    .shadow(color: .black.opacity(0.18), radius: 4, x: 0, y: 2)
            }
            .buttonStyle(.plain)

            // The name and the count open the folder as the cover does, each on its own: on
            // iOS 17 a tap gesture on the stack around them took the •••'s taps too, and opened
            // the folder instead of its menu.
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(DSFont.bookshelfGridTitle(compact: isCompactLayout))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(DSColor.textPrimary)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onOpen)

                HStack(alignment: .center, spacing: 2) {
                    Text(BookshelfFolderLabel.count(books.count))
                        .font(DSFont.caption2)
                        .foregroundColor(DSColor.textSecondary)
                        .lineLimit(1)
                        // The line's height, the •••'s, so all of it beside the ••• opens the folder.
                        .frame(maxWidth: .infinity, minHeight: menuControlSize, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture(perform: onOpen)

                    BookshelfFolderMenu(
                        iconSize: isCompactLayout ? 13 : 14,
                        controlSize: menuControlSize,
                        onRename: onRename,
                        onDissolve: { confirmsDissolving = true }
                    )
                    .confirmsDissolving(group: name, isPresented: $confirmsDissolving, onDissolve: onDissolve)
                    // 選取 takes the ••• away, as it does a book's. It keeps its room, so the
                    // shelf does not reflow on the way in and out.
                    .opacity(isSelecting ? 0 : 1)
                    .allowsHitTesting(!isSelecting)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(isSelecting ? DSLayout.bookshelfUnselectedCoverOpacity : 1)
        .disabled(isSelecting)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(BookshelfFolderLabel.accessibilityLabel(name: name, books: books))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpen() }
        .accessibilityActions {
            if !isSelecting {
                Button(localized("重命名分組")) { onRename() }
                Button(localized("解散分組"), role: .destructive) { confirmsDissolving = true }
            }
        }
        .accessibilityIdentifier("home_group_folder")
    }
}

/// A group's •••: 重命名分組, then 解散分組 last, as 刪除書籍 is last in a book's.
private struct BookshelfFolderMenu: View {
    let iconSize: CGFloat
    var controlSize: CGFloat = 44
    let onRename: () -> Void
    /// Asks first: the folder puts `confirmsDissolving(group:isPresented:onDissolve:)` on this menu.
    let onDissolve: () -> Void

    var body: some View {
        Menu {
            Button { onRename() } label: {
                Label(localized("重命名分組"), systemImage: "pencil")
            }
            Button(role: .destructive) { onDissolve() } label: {
                Label(localized("解散分組"), systemImage: "folder.badge.minus")
            }
        } label: {
            BookshelfOverflowLabel(iconSize: iconSize, controlSize: controlSize)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(localized("更多"))
    }
}

private extension View {
    /// 解散分組's question, from the group's ••• — on iPad a popover pointing at it. The books
    /// stay on the shelf, and the question says so.
    func confirmsDissolving(group: String, isPresented: Binding<Bool>, onDissolve: @escaping () -> Void) -> some View {
        confirmationDialog(
            String(format: localized("解散「%@」？"), group),
            isPresented: isPresented,
            titleVisibility: .visible
        ) {
            Button(localized("解散分組"), role: .destructive, action: onDissolve)
            Button(localized("取消"), role: .cancel) {}
        } message: {
            Text(localized("書會留在書架上，不再屬於任何分組。"))
        }
    }
}

/// 書籍資訊 for one shelf book, and the group's page its ••• was on (nil on 全部's pager):
/// on iOS 17 that page pushes the editor.
private struct BookshelfEditingTarget {
    let book: ReadingBook
    let folder: String?
}

// MARK: - Add to Group Sheet

/// What the shelf's 加入分組 moves: the 選取 selection, or one book from its •••, on 全部's
/// pager (`folder` nil) or on a group's page.
private enum BookshelfGroupingTarget: Hashable, Identifiable {
    case selection
    case book(UUID, folder: String?)

    var id: Self { self }
}

/// 加入分組: 新建分組 first, which names a group in an alert and puts the books straight in,
/// then each of the shelf's groups with how many books it holds, and 取消 on its own below.
/// The bookshelf's selection, a shelf book's ••• and the audiobook player's ••• move books with it.
struct BookshelfAddToGroupSheet: View {
    /// A sheet; or pushed, from a shelf book's ••• on iOS 17, where a sheet asked for from a
    /// menu can be dropped (`MenuModalPresentationPolicy`). Pushed, the navigation bar names
    /// it and its back button is the way out, so the list has no header and no 取消; and the
    /// presenter closes it in `onChoose` by clearing its destination's item. On iOS 17.5
    /// `dismiss()` from the page did nothing when a group's page had pushed it, and popped
    /// the group's page too when the shelf had.
    enum Presentation {
        case sheet
        case push
    }

    let groups: [(name: String, count: Int)]
    var presentation: Presentation = .sheet
    let onChoose: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showsNewGroupAlert = false
    @State private var newGroupName = ""
    /// The list's full height, which the sheet takes: as tall as its buttons, however many
    /// groups there are and however large the text. Nil until the list is laid out.
    @State private var listHeight: CGFloat?

    var body: some View {
        switch presentation {
        case .sheet:
            list.presentationDetents(detents)
        case .push:
            list
                .navigationTitle(localized("加入分組"))
                .toolbarTitleDisplayMode(.inline)
        }
    }

    private var list: some View {
        List {
            Section {
                Button {
                    newGroupName = ""
                    showsNewGroupAlert = true
                } label: {
                    Label {
                        Text(localized("新建分組"))
                            .foregroundStyle(DSColor.textPrimary)
                    } icon: {
                        Image(systemName: "plus")
                            .foregroundStyle(DSColor.textSecondary)
                    }
                }
                .background {
                    Color.clear.reportsScrollContentHeight { listHeight = $0 }
                }
                ForEach(groups, id: \.name) { group in
                    Button {
                        choose(group.name)
                    } label: {
                        LabeledContent {
                            Text(BookshelfFolderLabel.count(group.count))
                        } label: {
                            Label {
                                Text(group.name)
                                    .foregroundStyle(DSColor.textPrimary)
                            } icon: {
                                Image(systemName: "folder")
                                    .foregroundStyle(DSColor.textSecondary)
                            }
                        }
                        .labeledContentStyle(.trailingValue)
                    }
                }
            } header: {
                if presentation == .sheet {
                    Text(localized("加入分組"))
                        .font(DSFont.subheadline)
                        .foregroundStyle(DSColor.textSecondary)
                        .textCase(nil)
                        .frame(maxWidth: .infinity)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            .interfaceSectionSurface()

            if presentation == .sheet {
                Section {
                    Button {
                        dismiss()
                    } label: {
                        Text(localized("取消"))
                            .font(DSFont.body.weight(.semibold))
                            .foregroundStyle(DSColor.textSecondary)
                            .frame(maxWidth: .infinity)
                    }
                }
                .interfaceSectionSurface()
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("home_add_to_group_list")
        .softScrollEdges()
        .themedAppSurface(for: .bookshelf)
        .alert(localized("新建分組"), isPresented: $showsNewGroupAlert) {
            TextField(localized("分組名稱"), text: $newGroupName)
            Button(localized("新建")) {
                choose(newGroupName.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            Button(localized("取消"), role: .cancel) {}
        }
    }

    /// The list's height once it is known; the medium height for the moment before.
    private var detents: Set<PresentationDetent> {
        if let listHeight { [.height(listHeight)] } else { [.medium] }
    }

    /// Puts the books in `group` and closes the sheet; pushed, `onChoose` closes the page. A
    /// new group left unnamed keeps it open, its books where they were.
    private func choose(_ group: String) {
        guard !group.isEmpty else { return }
        onChoose(group)
        if presentation == .sheet { dismiss() }
    }
}

// MARK: - Book Overflow Menu

private struct BookOverflowMenu: View {
    let iconSize: CGFloat
    var controlSize: CGFloat = 44
    var isPinned = false
    let onEdit: () -> Void
    let onDelete: () -> Void
    /// 作品詳情 (5f), offered for every book.
    var onShowWork: (() -> Void)? = nil
    /// 置頂 / 取消置頂 (feedback #17).
    var onTogglePin: (() -> Void)? = nil
    /// 加入分組, the selection's bottom-bar action for this one book.
    var onAddToGroup: (() -> Void)? = nil
    /// 匯出 TXT, for a book with downloaded chapters (feedback #351).
    var onExportTXT: (() -> Void)? = nil

    var body: some View {
        Menu {
            if let onShowWork {
                Button { onShowWork() } label: {
                    Label(localized("作品詳情"), systemImage: "books.vertical")
                }
            }
            if let onTogglePin {
                Button { onTogglePin() } label: {
                    Label(
                        BookshelfPinLabel.title(isPinned: isPinned),
                        systemImage: BookshelfPinLabel.systemImage(isPinned: isPinned)
                    )
                }
            }
            if let onAddToGroup {
                Button { onAddToGroup() } label: {
                    Label(localized("加入分組"), systemImage: "text.badge.plus")
                }
            }
            if let onExportTXT {
                Button { onExportTXT() } label: {
                    Label(localized("匯出 TXT"), systemImage: "square.and.arrow.up")
                }
            }
            Button { onEdit() } label: {
                Label(localized("編輯書籍資訊"), systemImage: "pencil")
            }
            Button(role: .destructive) { onDelete() } label: {
                Label(localized("刪除書籍"), systemImage: "trash")
            }
        } label: {
            BookshelfOverflowLabel(iconSize: iconSize, controlSize: controlSize)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(localized("更多"))
    }
}

/// Whether a shelf list row gets its 左滑 (置頂, 刪除).
///
/// Not under VoiceOver or Switch Control. Those read a row's actions, and the system hands a
/// `List` row's swipe actions to them by itself, more than once on iOS 27: measured with the
/// app's accessibility runtime on (the actions VoiceOver's rotor lists, not the element's own
/// `accessibilityCustomActions`), a plain row with a two-button swipe offered each button once
/// on iOS 17.5, 18.6 and 26.5 and twice on 27.2, where SwiftUI adds them to the row's element
/// and UIKit adds the cell's again. A blind user heard two 置頂 and two 刪除 on 27.2.1
/// (FB-196). Neither can make the swipe gesture, so there the row offers 置頂 and 刪除書籍 as
/// its own actions, once on every system, and the list has no swipe.
/// `BookshelfRowVoiceOverActionsTests` reads both.
enum BookshelfRowSwipe {
    static func isOffered(voiceOverEnabled: Bool, switchControlEnabled: Bool) -> Bool {
        !voiceOverEnabled && !switchControlEnabled
    }
}

/// The ••• of a book's menu and of a group's.
private struct BookshelfOverflowLabel: View {
    let iconSize: CGFloat
    let controlSize: CGFloat

    var body: some View {
        Image(systemName: "ellipsis")
            .font(DSFont.fixed(size: iconSize, weight: .semibold))
            .foregroundColor(DSColor.textSecondary)
            .frame(width: controlSize, height: controlSize)
            .contentShape(Rectangle())
    }
}

// MARK: - Previews

#if DEBUG
private func previewOnlineBook(hasUpdate: Bool) -> ReadingBook {
    var book = ReadingBook(
        title: "示範線上小說",
        author: "示範作者",
        source: "https://example.com",
        contentFilename: ""
    )
    book.isOnline = true
    book.currentPosition = 0.42
    // A shelf record: the summary of its table of contents, not the list.
    book.applyChapterSummary(from: [
        OnlineChapterRef(index: 0, title: "第一章 開始", url: "https://example.com/1"),
        OnlineChapterRef(index: 1, title: "第一百零八章 大結局", url: "https://example.com/108"),
    ])
    book.hasNewChapterUpdate = hasUpdate
    return book
}

#Preview("BookRow – 有更新 / 無更新") {
    List {
        BookRow(book: previewOnlineBook(hasUpdate: true), onTap: { _ in }, onEdit: {}, onDelete: {})
        BookRow(book: previewOnlineBook(hasUpdate: false), onTap: { _ in }, onEdit: {}, onDelete: {})
    }
    .softScrollEdges()
    .listStyle(.plain)
}

#Preview("書架文字 – 輔助使用大字級") {
    VStack(spacing: DSSpacing.lg) {
        BookRow(book: previewOnlineBook(hasUpdate: false), onTap: { _ in }, onEdit: {}, onDelete: {})
        BookGridCell(
            book: previewOnlineBook(hasUpdate: false),
            coverDisplaySize: CGSize(width: 110, height: 165),
            onOpen: { _ in }, onEdit: {}, onDelete: {}
        )
        .frame(width: 110)
    }
    .padding()
    .dynamicTypeSize(.accessibility2)
}

#Preview("BookGridCell – 有更新 / 無更新") {
    LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: DSSpacing.md), count: 3),
        spacing: DSSpacing.lg
    ) {
        BookGridCell(
            book: previewOnlineBook(hasUpdate: true),
            coverDisplaySize: CGSize(width: 110, height: 165),
            onOpen: { _ in }, onEdit: {}, onDelete: {}
        )
        BookGridCell(
            book: previewOnlineBook(hasUpdate: false),
            coverDisplaySize: CGSize(width: 110, height: 165),
            onOpen: { _ in }, onEdit: {}, onDelete: {}
        )
    }
    .padding()
}

#Preview("BookGridCell – 選取中") {
    @Previewable @State var selected: Set<Int> = [1]
    let coverSize = CGSize(width: 110, height: 165)
    LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: DSSpacing.md, alignment: .top), count: 3),
        spacing: DSSpacing.lg
    ) {
        ForEach(0..<6, id: \.self) { index in
            BookGridCell(
                book: previewOnlineBook(hasUpdate: index == 0),
                coverDisplaySize: coverSize,
                isEditing: true,
                isSelected: selected.contains(index),
                selectedCoverScale: BookshelfGridSelectionStyle.liftScale(
                    coverSize: coverSize,
                    columnSpacing: DSSpacing.md
                ),
                onOpen: { _ in },
                onToggleSelection: {
                    if selected.remove(index) == nil { selected.insert(index) }
                },
                onEdit: {}, onDelete: {}
            )
        }
    }
    .padding()
}

#Preview("分組資料夾 – 列表／格狀") {
    let books = (0..<3).map { previewOnlineBook(hasUpdate: $0 == 0) }
    let coverSize = CGSize(width: 110, height: 165)
    VStack(spacing: 0) {
        List {
            BookshelfFolderRow(name: "在追", books: books) {}
            BookshelfFolderRow(name: "同人", books: Array(books.prefix(1))) {}
            BookshelfFolderRow(name: "選取中", books: books, isSelecting: true) {}
        }
        .listStyle(.plain)
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: DSSpacing.md, alignment: .top), count: 3),
            spacing: DSSpacing.lg
        ) {
            BookshelfFolderGridCell(name: "在追", books: books, coverDisplaySize: coverSize) {}
            BookshelfFolderGridCell(name: "同人", books: Array(books.prefix(1)), coverDisplaySize: coverSize) {}
            BookshelfFolderGridCell(name: "選取中", books: books, coverDisplaySize: coverSize, isSelecting: true) {}
        }
        .padding()
    }
    .background(DSColor.groupedBackground)
}

#Preview("加入分組") {
    Color.clear
        .sheet(isPresented: .constant(true)) {
            BookshelfAddToGroupSheet(groups: [("未看", 18), ("在追", 18), ("同人", 3)]) { _ in }
        }
}

#Preview("加入分組 – 推入（iOS 17）") {
    NavigationStack {
        BookshelfAddToGroupSheet(groups: [("未看", 18), ("在追", 18), ("同人", 3)], presentation: .push) { _ in }
    }
}

#Preview("書籍資訊 – 封面區") {
    EditBookSheet(book: previewOnlineBook(hasUpdate: false)) { _, _, _, _ in }
        .environmentObject(BookStore())
}
#endif


// MARK: - Skipping unchanged cells

// A cell takes its book plus closures. Closures cannot be compared, so without these SwiftUI
// re-ran every visible cell's body — and re-resolved all its text — on every store publish:
// one book's reading position changing cost all of them (sampled with
// `ShelfRenderScaleTests`, 300 books). The closures only route actions back to the shelf, so
// equality is the book and the cell's value inputs, plus which ••• items are offered.

extension BookGridCell: @MainActor Equatable {
    static func == (lhs: BookGridCell, rhs: BookGridCell) -> Bool {
        lhs.book == rhs.book
            && lhs.isCompactLayout == rhs.isCompactLayout
            && lhs.coverDisplaySize == rhs.coverDisplaySize
            && lhs.isEditing == rhs.isEditing
            && lhs.isSelected == rhs.isSelected
            && lhs.selectedCoverScale == rhs.selectedCoverScale
            && lhs.transitionNamespace == rhs.transitionNamespace
            && (lhs.onShowWork == nil) == (rhs.onShowWork == nil)
            && (lhs.onTogglePin == nil) == (rhs.onTogglePin == nil)
            && (lhs.onAddToGroup == nil) == (rhs.onAddToGroup == nil)
            && (lhs.onExportTXT == nil) == (rhs.onExportTXT == nil)
            && lhs.unreadChapters == rhs.unreadChapters
            && (lhs.onCoverFrameChange == nil) == (rhs.onCoverFrameChange == nil)
    }
}

extension BookRow: @MainActor Equatable {
    static func == (lhs: BookRow, rhs: BookRow) -> Bool {
        lhs.book == rhs.book
            && lhs.isEditing == rhs.isEditing
            && lhs.transitionNamespace == rhs.transitionNamespace
            && (lhs.onShowWork == nil) == (rhs.onShowWork == nil)
            && (lhs.onTogglePin == nil) == (rhs.onTogglePin == nil)
            && (lhs.onAddToGroup == nil) == (rhs.onAddToGroup == nil)
            && (lhs.onExportTXT == nil) == (rhs.onExportTXT == nil)
            && lhs.unreadChapters == rhs.unreadChapters
            && (lhs.onCoverFrameChange == nil) == (rhs.onCoverFrameChange == nil)
            && lhs.swipeIsOffered == rhs.swipeIsOffered
    }
}

extension BookshelfFolderGridCell: @MainActor Equatable {
    static func == (lhs: BookshelfFolderGridCell, rhs: BookshelfFolderGridCell) -> Bool {
        lhs.name == rhs.name
            && lhs.books == rhs.books
            && lhs.isCompactLayout == rhs.isCompactLayout
            && lhs.coverDisplaySize == rhs.coverDisplaySize
            && lhs.isSelecting == rhs.isSelecting
    }
}

extension BookshelfFolderRow: @MainActor Equatable {
    static func == (lhs: BookshelfFolderRow, rhs: BookshelfFolderRow) -> Bool {
        lhs.name == rhs.name && lhs.books == rhs.books && lhs.isSelecting == rhs.isSelecting
    }
}
