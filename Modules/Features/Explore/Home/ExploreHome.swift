import SwiftUI

/// 探索's root since unified library 5c-3 (design §13.3): the reader's sections, in their order,
/// across every source — Emby's model under Apple Books' covers (Phase 5 plan, settled
/// decision 11). Its one ••• (decision 36, 2026-10-13, which took 範圍 away) holds every other
/// way in but 首頁配置's (5d-4, decision 22), a button of its own since 2026-10-22: 編輯首頁,
/// 聚合設定, and the browser (5d-1, settled
/// decision 12, which took 我的書庫 off the home). 古騰堡 and 青空文庫 have no page of shelves
/// since 2026-10-22: their lists are rows here, and 資源庫 says what they offer. There is no
/// catalog entry at the top (decision 20's, removed 2026-10-11 by the maintainer): a reader adds the sections
/// they want, and a row's 查看全部 opens the rest of what it shows.
///
/// - One stack for everything the home opens (decision 5): Explore's routes, the libraries'
///   feeds, folders and books, the store's pages, and the store's card carousel over it all.
/// - The page is read once the book-source library is read (its stack shows 載入中 until
///   then), and the defaults are saved then, for good but for 預設's official modules' lists,
///   which follow the language (`HomePageStore.pageOrDefaults`).
/// - Rows are built again when the page (or the 首頁配置 chosen), the sources, the connections or
///   the region change. Rows read from this device load again when the home comes back into
///   view, never on a shelf change: a page turn is one.
/// - Books are searched from the 搜索 tab. The field that narrowed 我的書庫's book sources went
///   with it.
struct ExploreHome: View {
    @ObservedObject var browser: BrowserState
    @EnvironmentObject private var store: BookStore

    var body: some View {
        // The store is handed down, not observed: every reading-position save publishes it.
        ExploreHomeRoot(store: store, browser: browser)
    }
}

private struct ExploreHomeRoot: View {
    let store: BookStore
    @ObservedObject var browser: BrowserState

    @Environment(\.openBookWindow) private var openBookWindow
    @StateObject private var model: HomeModel
    @ObservedObject private var pageStore = HomePageStore.shared
    @ObservedObject private var sourceStore = BookSourceStore.shared
    @ObservedObject private var connections = RemoteLibraryConnectionStore.shared
    @ObservedObject private var availability = PublicLibraryAvailability.shared
    @ObservedObject private var tabModel = ExploreTabModel.shared
    @ObservedObject private var aozora = AozoraCatalogStore.shared
    @ObservedObject private var aggregation = AggregationSettingsStore.shared
    /// Its installs, updates and removals change the rows (Phase 6f).
    @ObservedObject private var modules = RuleModuleLibrary.shared
    @AppStorage(ExploreSettings.modeKey) private var storedMode = ExploreMode.publicLibraries.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var path = NavigationPath()
    /// 拼貼卡片's zoom into the pages they open (`ExploreZoomTransitions`).
    @State private var zoomTransitions = ExploreZoomTransitions()
    @Namespace private var zoomNamespace
    @State private var exploreSources: [BookSource] = []
    @State private var browserPresentation: BrowserPresentation?
    /// 編輯首頁: the sections drawn as cards to show, hide, reorder and open (5d-2).
    @State private var isEditing = false
    /// 編輯首頁's bars, the bar's 完成 and the ＋ where the tab bar was: `isEditing`, but set
    /// without the morph's animation (`setEditing(_:)`).
    @State private var showsEditorBars = false
    /// 新增欄目's sheet (5d-5).
    @State private var addsSection = false
    /// The section 新增欄目 just added, brought into view: it is at the end of the home.
    @State private var addedSection: UUID?
    /// iOS 17: ••• is a chooser sheet, and what was picked runs once it is gone
    /// (Technotes/iOS17MenuModalPresentation.md).
    @State private var showsMoreChooser = false
    @State private var moreSequence = DismissalSequencedPresentation<ExploreMoreAction>()
    /// Set as the home is edited or done, until the reader drags the page: the page keeps to
    /// its end, where 編輯首頁 and 完成 are, while the other mode lays out.
    @State private var followsEnd = false
    /// The safe area under the page: the tab bar's, or the ＋'s bar while the home is edited.
    @State private var bottomInset: CGFloat = 0
    /// The page's width, which each section keeps in its card while the home is edited.
    @State private var pageWidth: CGFloat = 0

    private struct BrowserPresentation: Identifiable {
        let id = UUID()
        let entry: BrowserEntry
    }

    init(store: BookStore, browser: BrowserState) {
        self.store = store
        self.browser = browser
        _model = StateObject(wrappedValue: HomeModel.live(shelf: store))
    }

    // MARK: State

    /// The top of the home, where another 首頁配置 opens.
    private static let top = "home.top"

    private var mode: ExploreMode {
        ExploreMode.effective(stored: .storedValue(storedMode, hasImportedSources: tabModel.hasSources),
                              hasImportedSources: tabModel.hasSources, librariesAvailable: availability.isAvailable)
    }

    /// Whom the defaults are for: a new install's 預設, and 預設配置's 首頁配置 (maintainer,
    /// 2026-10-23).
    private var defaultsContext: HomePageDefaults.Context {
        HomePageDefaults.Context(mode: mode, publicLibrariesAvailable: availability.isAvailable,
                                 languages: aggregation.readingLanguages.languages)
    }

    /// The sections drawn, in the reader's languages' order (聚合設定, 5d-3d). Built again on each
    /// read, so the body reads it once and hands it on (`home(_:)`): a span, so a main-thread
    /// stall during it is named.
    private var groups: [HomeSectionGroup] {
        SourcePerfTrace.span("home.groups", "rows=\(model.rows.count)", thresholdMs: 16) {
            let lookup = store.copyLookup()
            return model.groups(in: nil, languages: aggregation.readingLanguages,
                                readFilter: HomeReadFilter(hides: aggregation.hidesRead, isRead: lookup.isRead))
        }
    }

    /// The home's sections, each one view in and out of 編輯首頁 (`HomeSectionSlot`): one list
    /// in both, the sections drawn and every section 編輯首頁 lists, so the morph changes no
    /// section's place in it, and its cards the home's books, so it changes no row either.
    private func sectionEntries(_ drawn: [HomeSectionGroup]) -> [HomeSectionEntry] {
        let home = Dictionary(drawn.map { ($0.section.id, $0) }, uniquingKeysWith: { first, _ in first })
        let editable = pageStore.page?.editableSections.map(\.id) ?? []
        // The page before its first read saves it: what the home draws.
        return (pageStore.page?.sections ?? drawn.map(\.section)).compactMap { section in
            let editableIndex = editable.firstIndex(of: section.id)
            guard home[section.id] != nil || editableIndex != nil else { return nil }
            return HomeSectionEntry(section: section, homeGroup: home[section.id], editableIndex: editableIndex)
        }
    }

    /// What the rows are built from; any change builds them again.
    private var syncKey: [AnyHashable] {
        // 中繼資料語言偏好推薦: a module's 地區 that follows it reads it.
        [tabModel.isLoaded, pageStore.page, connections.catalogs.map(\.id), exploreSources.map(\.bookSourceUrl), availability.isAvailable,
         aozora.catalog != nil, aggregation.settings.hiddenFromLatest, aggregation.readingLanguages.language,
         modules.modules.map { "\($0.module.id)@\($0.module.version)" },
         // A module's own settings (`globalParams`) set on its page build its rows again.
         modules.modules.map { $0.module.globalValues(language: nil) }]
    }

    /// Every section is settled with nothing in it, so the home would be blank: a China
    /// storefront with no source and nothing read yet, a source no section draws from, or a
    /// 首頁配置 with no section shown.
    private func showsNothing(_ groups: [HomeSectionGroup]) -> Bool {
        groups.allSatisfy(\.isSettledEmpty)
    }

    /// The selected 首頁配置 shows no section at all: none left, or every one hidden.
    private var hasNoSections: Bool {
        !(pageStore.page?.sections.contains { $0.isEnabled && $0.isEditable } ?? false)
    }

    private var selectedConfiguration: HomeConfigurationListing? {
        pageStore.configurations.first { $0.id == pageStore.selectedConfiguration }
    }

    // MARK: Body

    var body: some View {
        // The stack is there from the tab's first frame, the source library read or not, and
        // stays the same stack. On iOS 17 a tab whose content had no navigation stack on its
        // first frame never hands the status bar or the tab bar to the pages pushed on it, and
        // 探索 is the tab the app opens on: built only once the library had been read, the stack
        // left the status bar, the tab bar and the home indicator over every reader 探索 pushed —
        // 繼續閱讀's, 作品詳情's, a library's — while 書架's, which UIKit pushes, hid them (FB-100,
        // iOS 17.7.2; on the iOS 17.5 simulator the tab's hosting controller named no child for
        // the status bar).
        NavigationStack(path: $path) {
            if tabModel.isLoaded {
                home(groups)
                .toolbar { toolbar }
                // 編輯首頁 hides the tab bar while the home is being edited, as 書架's 選取 does, and
                // its ＋ takes the bar's place (maintainer, 2026-10-17).
                .hidesRootTabBar(showsEditorBars, hasBottomBar: true)
                #if os(iOS)
                .background { ExploreZoomNavigationProbe(driver: zoomTransitions.pushDriver) }
                #endif
                .exploreRouteDestinations(openBrowser: openBrowser)
                .homeEditDestinations()
                .remoteLibraryDestinations()
                .publicLibraryDestinations()
                .detailReaderDestinations()
            } else if sourceStore.isUnread {
                BookSourceLibraryUnreadView { sourceStore.whenRead { _ in } }
            } else {
                // The source library is still being read (about a second at 50 000 sources); the
                // home's default sections depend on whether it holds any, and are saved for good
                // the first time it draws.
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // Both covers on the stack, not its root: on iOS 26.4.x a cover on the root had its content
        // built again whenever anything was presented over it, 選擇內容來源's sheet or a filter's
        // menu, and 新增欄目 fell back to the layout gallery (#51; iOS 26.4.1 simulator, not 26.5 or
        // 18.6). The browser's 書籤 sheet closed as it opened there too (`BrowserCoverUITests`).
        // Full screen, as Forward's 選擇模板: the gallery's previews run to the screen's edges.
        .fullScreenCover(isPresented: $addsSection) {
            HomeNewSectionSheet(added: { addedSection = $0; addsSection = false }, close: { addsSection = false })
                .environmentObject(store)
        }
        .fullScreenCover(item: $browserPresentation) { presentation in
            NavigationStack {
                BrowserPage(browser: browser, entry: presentation.entry)
            }
            .environmentObject(store)
        }
        // The store's card carousel is off the home for now (Phase 5 plan, decision 27): a store
        // page's book opens 作品詳情 as the home's cards do. `PublicLibraryBookSheet` stays.
        .environment(\.openPublicLibraryBooks, .onto($path))
        .detailReaders(on: $path)
        .environment(\.explorePush, .onto($path, store: store, bookWindow: openBookWindow))
        .environment(\.exploreZoom, ExploreZoomContext(transitions: zoomTransitions, namespace: zoomNamespace))
        .environment(\.homeDefaults, defaultsContext)
        .task(id: syncKey) {
            // Saved here, not while drawing: the first read saves the defaults. Not before the
            // library is read: the defaults depend on whether it holds any source.
            guard tabModel.isLoaded else { return }
            await model.sync(with: pageStore.pageOrDefaults(mode: defaultsContext.mode,
                                                            publicLibrariesAvailable: defaultsContext.publicLibrariesAvailable,
                                                            languages: defaultsContext.languages),
                             hiddenFromLatest: Set(aggregation.settings.hiddenFromLatest ?? []))
        }
        // After the library is read, as when the home was built only then.
        .task(id: tabModel.isLoaded) {
            guard tabModel.isLoaded else { return }
            await aozora.load()
        }
        .onReceive(sourceStore.sourcesPublisher) { library in
            // Not the placeholder `[]` published until the library is read. The read's own
            // publish passes. The published value, not the store: the publisher sends before
            // the store holds it.
            guard sourceStore.isLoaded else { return }
            exploreSources = DiscoverViewModel.exploreSources(in: library)
        }
    }

    // MARK: 全部

    /// - Parameter groups: `groups`, built once for the whole page.
    private func home(_ groups: [HomeSectionGroup]) -> some View {
        let drawsNothing = showsNothing(groups)
        return ScrollViewReader { proxy in
        ScrollView {
            // Each section has the gap after it (`HomeSectionSlot`), going with it where only the
            // home or only the editor gives it room.
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: 0).id(Self.top)
                top
                VStack(alignment: .leading, spacing: 0) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        let entries = sectionEntries(groups)
                        let editableCount = entries.count(where: { $0.editableIndex != nil })
                        ForEach(entries) { entry in
                            HomeSectionSlot(entry: entry, isEditing: isEditing, pageWidth: pageWidth, count: editableCount,
                                            openSettings: { path.append(HomeEditRoute.section($0)) }) { group in
                                groupHost(group, model: model, isEditable: true)
                            }
                            .id(entry.id)
                        }
                    }
                    // Over a home with nothing drawn, the button is the empty state's own.
                    if model.isReady, isEditing || !drawsNothing {
                        // At the end of the home (maintainer, 2026-10-11, decision 18). Out of the lazy
                        // stack, so it is always there to scroll to.
                        Button { setEditing(!isEditing) } label: { HomeEditButtonTitle(isEditing: isEditing) }
                            .buttonStyle(.bordered)
                            // One piece moving with the page through the morph. Without it the button just
                            // tapped moved by its press's animation instead, sinking under the ＋'s bar and
                            // coming back, and its new title was drawn where it ends up while the page was
                            // still scrolling there, below its capsule (iOS 27 simulator).
                            .geometryGroup()
                            .frame(maxWidth: .infinity)
                            // Clear of the last section's ground, whose foot its row's room ends at.
                            .padding(.top, DSSpacing.xl)
                            .accessibilityLabel(localized(isEditing ? "完成" : "編輯首頁"))
                            .accessibilityIdentifier(isEditing ? "home.editDone" : "home.edit")
                    }
                }
                .padding(.vertical, DSSpacing.lg)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
            .homeEditMorph(isEditing)
            .rootTabTitleScrollAnchor()
            // Both ways the home opens at its end, where 編輯首頁 and 完成 are (maintainer,
            // 2026-10-17). The cards are taller than the rows, and the offset the scroll view
            // kept showed the editor's middle on the way in and, past the end of the shorter
            // home, nothing at all on the way out. The page travels to its end with the morph,
            // frame by frame, from as far above it as it was, then follows it through the passes
            // the other mode lays out over, its lazy stack measuring the cards it reaches (884,
            // 1505, 1773, 1749 and 1727 points tall within 100 ms, iOS 27 simulator), until the
            // reader scrolls it off its end — a drag, or VoiceOver's or the status bar's scroll,
            // which no section changing its size afterwards takes back. And through the bars
            // that come and go with the editor: the tab bar, back after the ＋'s bar was gone,
            // covered 編輯首頁 the page had just followed (iOS 18.6 simulator).
            .pinsScrollToEnd(followsEnd, through: isEditing, bottomInset: bottomInset) { followsEnd = false }
            // A drag lets go at once, the morph's hold too.
            .onScrollDragBegan { followsEnd = false }
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomInset = $0 }
        .onChange(of: addedSection) { _, added in
            guard let added else { return }
            followsEnd = false
            withAnimation(reduceMotion ? nil : DSAnimation.standard) { proxy.scrollTo(added, anchor: .center) }
            addedSection = nil
        }
        // 編輯首頁 edits one 首頁配置; deleting it, the one 預設 takes the place of, ends the edit.
        // Another 首頁配置 picked on its page is another page, opening at its top. Kept where the
        // page was, every section's identity changed under an offset deep into the home, and its
        // lazy stack drew no row at all, at that offset or any scrolled to after, and not after
        // switching back either: the home stayed blank but for 編輯首頁 (iOS 27 simulator,
        // 2026-10-23; the maintainer's 「切換完還是空白的」).
        .onChange(of: pageStore.selectedConfiguration) { _, _ in
            if isEditing {
                setEditing(false)
            } else {
                followsEnd = false
                proxy.scrollTo(Self.top, anchor: .top)
            }
        }
        }
        .overlay {
            if !model.isReady {
                ProgressView()
            } else if drawsNothing, !isEditing {
                ContentUnavailableView {
                    if hasNoSections {
                        UnavailableLabel(localized("這個首頁配置還沒有欄目"), systemImage: "rectangle.stack")
                    } else {
                        UnavailableLabel(localized("探索還沒有內容"), systemImage: "rectangle.stack")
                    }
                } actions: {
                    UnavailableActions {
                        if hasNoSections {
                            Button(localized("新增欄目")) { addsSection = true }
                                .buttonStyle(.onAccentProminent)
                                .accessibilityIdentifier("home.addSection")
                        }
                        Button(localized("編輯首頁")) { setEditing(true) }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("home.edit")
                    }
                }
            }
        }
        .refreshable { await refresh() }
        // Again when a sync changes the rows: a Gutenberg row added while the home shows.
        .task(id: model.rows.map(\.id)) { model.homeAppeared(in: nil) }
        // On the stack's root, not the stack: coming back from a page the home pushed is coming
        // back into view too. An article read there reads as read; a book read from 作品詳情
        // moves in 繼續閱讀.
        .onAppear {
            model.reloadLocal()
        }
        // A white page, which each section shades to its foot (`HomeSectionShade`).
        .background(PageBackgroundView(scope: .explore, base: DSColor.background).ignoresSafeArea())
        .pageBackgroundToolbar(for: .explore)
        // While the home is edited the bar stays, for its 完成 (maintainer, 2026-10-17).
        .rootTabTitle(localized("探索"), onScroll: isEditing ? .fadesTitle : .minimizesBar)
        .animation(reduceMotion ? nil : DSAnimation.standard, value: groups.map(\.id))
    }

    // MARK: 編輯首頁的頂部

    /// 編輯首頁's header, at the top of the home while it is edited.
    @ViewBuilder
    private var top: some View {
        if isEditing {
            HomeEditorHeader(openConfigurations: { path.append(HomeEditRoute.configurations) })
                .transition(.opacity)
        }
    }

    private func groupHost(_ group: HomeSectionGroup, model: HomeModel, isEditable: Bool) -> some View {
        HomeRowHost(group: group, store: store, aozoraIndex: aozora.catalog, model: model, isEditable: isEditable,
                    push: push,
                    openSettings: { path.append(HomeEditRoute.section(group.section.id)) })
        .equatable()
    }

    /// Pull to refresh, and ••• → 重新整理.
    private func refresh() async {
        model.reload()
        // 訂閱的最新文章 shows what the RSS tab stored; refreshing fetches the feeds too, as the
        // RSS tab's own refresh does (decision 29), then reads them again.
        async let feeds: Void = refreshSubscriptions()
        // 青空文庫's rows are read from its catalog. Refreshing checks for it again, as 青空文庫's
        // own page does, instead of waiting out the daily check: a device that found none (the
        // catalog went unpublished until 2026-10-11) would wait a day.
        if availability.isAvailable { await aozora.load(forceRefresh: true) }
        await feeds
    }

    /// Only when a section the home shows reads the feeds: a home without one sends nothing.
    private func refreshSubscriptions() async {
        guard groups.contains(where: { $0.section.binding == .subscriptionArticles }) else { return }
        await RSSFeedRefreshService.refreshAll()
        model.reloadLocal()
    }

    /// The sections morph into their cards and back (`HomeSectionSlot`, maintainer, 2026-10-21),
    /// the page taken to its end along the way (`pinsScrollToEnd`). Reduce Motion switches at once.
    private func setEditing(_ editing: Bool) {
        // The bars change at the tap, outside the morph. Changed in it, the page drew another
        // offset than the one it was set to: after 完成 the drawn one stayed some 400 points past
        // the end the page is pinned to for 0.2 s, blank under 編輯首頁, then jumped, with no
        // animation on the scroll view's layer (iOS 26.5 simulator; 27 and 17 drew the set one).
        // Changed outside, the drawn offset is the set one, a frame behind, though the safe area
        // still eases into the tab bar's there.
        withAnimation(nil) { showsEditorBars = editing }
        // In the morph's own update: set before it, the page was put at its end a frame early.
        withAnimation(reduceMotion ? nil : DSAnimation.homeEditMorph) {
            followsEnd = true
            isEditing = editing
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if showsEditorBars {
            ToolbarItem(placement: .confirmationAction) {
                Button(localized("完成")) { setEditing(false) }
                    .accessibilityIdentifier("home.editDoneBar")
            }
            // 新增欄目: a ＋ in the middle, where the tab bar was, as in the maintainer's reference
            // app (2026-10-17).
            ToolbarItemGroup(placement: .bottomBar) {
                Spacer()
                Button { addsSection = true } label: {
                    Image(systemName: "plus")
                        .accessibilityHidden(true)
                }
                .accessibilityLabel(localized("新增欄目"))
                .accessibilityIdentifier("homeEditor.addSection")
                Spacer()
            }
        } else {
            // 分類, as at the top of Apple Books' store (maintainer, 2026-11-15): 所有類型. Only
            // while a module gives lists with a store.
            if !ModuleStores.listings(in: modules).isEmpty {
                ToolbarItem(placement: .topBarTrailing) { genresButton }
                #if compiler(>=6.2)
                if #available(iOS 26.0, macOS 26.0, *) {
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                }
                #endif
            }
            ToolbarItem(placement: .topBarTrailing) { configurationsButton }
            // 首頁配置 in its own glass, apart from ••• (maintainer, 2026-10-22).
            #if compiler(>=6.2)
            if #available(iOS 26.0, macOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
            #endif
            ToolbarItem(placement: .topBarTrailing) { moreControl }
        }
    }

    private var genresButton: some View {
        Button { path.append(ExploreNavigationRoute.genres) } label: {
            Image(systemName: "square.grid.2x2")
                .accessibilityHidden(true)
        }
        .accessibilityLabel(localized("按鈕：分類"))
        .accessibilityIdentifier("explore.genres")
    }

    /// 首頁配置's page, a button of its own since 2026-10-22 (maintainer, after Rex's 管理配置):
    /// ••• had it as a submenu.
    private var configurationsButton: some View {
        Button { path.append(HomeEditRoute.configurations) } label: {
            Image(systemName: "square.stack")
                .accessibilityHidden(true)
        }
        .accessibilityLabel(localized("首頁配置"))
        .accessibilityValue(selectedConfiguration?.name ?? "")
        .accessibilityIdentifier("explore.configurations")
    }

    /// 探索's one ••• (Phase 5 plan, decisions 30 and 36). A native menu from iOS 18; on iOS 17
    /// a chooser sheet, since the browser's cover would be dropped while the menu dismisses.
    @ViewBuilder
    private var moreControl: some View {
        if MenuModalPresentationPolicy.requiresDismissalSequencedChooser {
            Button {
                moreSequence.cancel()
                showsMoreChooser = true
            } label: {
                Image(systemName: "ellipsis")
                    .accessibilityHidden(true)
            }
            .accessibilityLabel(localized("更多"))
            .accessibilityIdentifier("explore.more")
            .sheet(isPresented: $showsMoreChooser, onDismiss: {
                moreSequence.consumeAfterDismissal().map(perform)
            }) {
                AdaptiveSheetContainer(maxWidth: DSLayout.readableCompactWidth) {
                    DismissalSequencedActionChooser(title: localized("更多"), actions: moreChoices,
                                                    onSelect: { moreSequence.select($0) })
                }
            }
        } else {
            ExploreMoreMenu(perform: perform)
        }
    }

    /// The chooser's rows: the menu's items.
    private var moreChoices: [DismissalSequencedAction<ExploreMoreAction>] {
        [
            DismissalSequencedAction(route: .editHome, title: localized("編輯首頁"), systemImage: "pencil"),
            DismissalSequencedAction(route: .readingLanguages, title: localized("中繼資料語言偏好推薦"), systemImage: "globe"),
            DismissalSequencedAction(route: .aggregatedSources, title: localized("參與聚合的來源"),
                                     systemImage: "square.stack.3d.up"),
            DismissalSequencedAction(route: .refresh, title: localized("重新整理"), systemImage: "arrow.clockwise"),
            DismissalSequencedAction(route: .browser, title: localized("瀏覽器"), systemImage: "safari"),
        ]
    }

    private func perform(_ action: ExploreMoreAction) {
        switch action {
        case .editHome:
            setEditing(true)
        case .readingLanguages, .aggregatedSources:
            // Both are 聚合設定's (decision 36): the languages are its first section.
            path.append(ExploreNavigationRoute.aggregationSettings)
        case .refresh:
            Task { await refresh() }
        case .browser:
            openBrowser(.resume)
        }
    }

    // MARK: Opening

    private func push(_ push: ExplorePush) {
        push.open(in: &path, store: store, bookWindow: openBookWindow)
    }

    private func openBrowser(_ entry: BrowserEntry) {
        browserPresentation = BrowserPresentation(entry: entry)
    }
}

// MARK: - A section

/// One section, resolved against the shelf when it draws. Its own view, so a section that did
/// not change is not drawn again when another one loads: equal (`==`) while its group, the shelf
/// and its editing are, whatever its closures, which SwiftUI can never compare. Drawn as
/// `.equatable()`. Without it each row that landed made every section's cards again, their
/// text in the reader's script: 159 sections drawn for 43 landings in a cold home's first
/// scroll on an iOS 27.2 simulator.
struct HomeRowHost: View, Equatable {
    let group: HomeSectionGroup
    let store: BookStore
    let aozoraIndex: AozoraCatalogIndex?
    let model: HomeModel
    /// A section of the reader's home: its long press edits the 首頁配置. A library's own sections
    /// are made, not saved, and have nothing to edit.
    let isEditable: Bool
    let push: (ExplorePush) -> Void
    let openSettings: () -> Void
    /// The shelf as the section was made against it (`BookStore.mutationRevision`): its cards'
    /// 已加入書架 and their shelf copies change with it.
    private let shelfRevision: UInt64
    @Environment(\.exploreZoom) private var zoom
    @State private var confirmsDelete = false

    init(group: HomeSectionGroup, store: BookStore, aozoraIndex: AozoraCatalogIndex?, model: HomeModel,
         isEditable: Bool, push: @escaping (ExplorePush) -> Void, openSettings: @escaping () -> Void) {
        self.group = group
        self.store = store
        self.aozoraIndex = aozoraIndex
        self.model = model
        self.isEditable = isEditable
        self.push = push
        self.openSettings = openSettings
        shelfRevision = store.mutationRevision
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        MainActor.assumeIsolated {
            lhs.group == rhs.group && lhs.shelfRevision == rhs.shelfRevision && lhs.isEditable == rhs.isEditable
                && lhs.store === rhs.store && lhs.model === rhs.model
                // The index is made once a catalog is read; a section opens its places with it.
                && (lhs.aozoraIndex == nil) == (rhs.aozoraIndex == nil)
                && lhs.aozoraIndex?.worksByID.count == rhs.aozoraIndex?.worksByID.count
        }
    }

    var body: some View {
        row
            .homeSectionDeleteConfirmation(isPresented: $confirmsDelete, title: group.section.editorTitle()) {
                HomePageStore.shared.edit { $0.removeSection(group.section.id) }
            }
    }

    @ViewBuilder
    private var row: some View {
        // In a layout of lists, AI 推薦 is a card of its list, opening its page.
        if group.section.binding == .aiRecommendations, !group.section.drawsLists {
            AIRecommendationRow(section: group.section, title: group.title, actions: actions, open: open)
        } else {
            rowView
        }
    }

    private var rowView: some View {
        HomeRowView(group: group, content: content,
                    load: { for row in group.rows { model.load(row.id) } },
                    request: {
                        for row in group.rows { if case .failed = row.state { model.request(row.id) } }
                    },
                    showAll: showAll,
                    open: open,
                    openLocation: { location in
                        // Places come from a section of one source: an index's groups, a feed's.
                        guard let row = group.rows.first else { return }
                        ExplorePlace.page(of: location, in: row, aozoraIndex: aozoraIndex).map(push)
                    },
                    openCollection: { collection in
                        let page = ExplorePlace.page(of: collection, aozoraIndex: aozoraIndex)
                        // 拼貼卡片 zoom into their pages (`ExploreZoomTransitions`).
                        if group.section.layout.style == .collageCards {
                            zoom?.transitions.prepare(page, from: collection.id)
                        }
                        push(page)
                    },
                    openArticle: { push(.article(SubscriptionArticleRoute(articleID: $0.id))) },
                    actions: actions,
                    bookActions: bookActions)
    }

    private var actions: HomeSectionActions? {
        guard isEditable else { return nil }
        return HomeSectionActions(
            setLayout: { layout in
                withAnimation(DSAnimation.standard) {
                    HomePageStore.shared.edit { $0.setLayout(layout, section: group.section.id) }
                }
            },
            hide: { HomePageStore.shared.edit { $0.setEnabled(false, section: group.section.id) } },
            openSettings: openSettings,
            delete: { confirmsDelete = true })
    }

    /// Every card made again, its text in the reader's script, whenever the section draws: a span,
    /// so a main-thread stall during it is named.
    private var content: HomeRowContent? {
        guard case .loaded(let entries) = group.state else { return nil }
        return SourcePerfTrace.span("home.rowContent", "entries=\(entries.count)", thresholdMs: 16) {
            HomeRowContent(entries: entries, store: store, withLists: group.section.layout.style.drawsListBooks)
        }
    }

    /// A shelf copy's ••• (5d-3c). The shelf's rows load again at once, so the card leaves
    /// 繼續閱讀 and 相關 sees the change.
    private var bookActions: HomeBookActions {
        let isContinueReading = group.section.binding == .continueReading
        return HomeBookActions(
            removeFromContinueReading: isContinueReading ? { book in
                store.removeFromContinueReading(bookId: book.id)
                model.reloadLocal()
            } : nil,
            markFinished: { book in
                store.markFinished(bookId: book.id)
                model.reloadLocal()
            })
    }

    /// The section's page (`ExplorePlace.sectionPage`).
    private var showAll: (() -> Void)? {
        ExplorePlace.sectionPage(group, aozoraIndex: aozoraIndex).map { target in { push(target) } }
    }

    /// Every card opens 作品詳情 first, as Emby's posters open the item's page (Phase 5 plan,
    /// decision 27); a shelf copy on 繼續閱讀 or 書架 opens its reader (`ExplorePush.card`).
    private func open(_ card: HomeCardContent, _ cards: [HomeCardContent]) {
        guard let route = card.route else { return }
        push(.card(route, in: group.section.binding))
    }
}

// MARK: - 範圍

/// Which sources 範圍 offers, and whether a stored one is still there (design §13.3: 全部, or
/// any book source, library connection, Gutenberg or Aozora; no public library in China).
enum ExploreHomeScope {
    @MainActor
    static func isAvailable(_ key: SourceInstanceKey, sources: [BookSource], connections: RemoteLibraryConnectionStore,
                            librariesAvailable: Bool) -> Bool {
        switch key.type {
        case .bookSource:
            // The sources 探索 lists (`DiscoverViewModel.exploreSources`).
            return sources.contains {
                $0.bookSourceUrl == key.id && $0.enabledExplore
                    && !$0.exploreUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        case .opds, .calibre, .webDAV:
            return connections.connection(id: key.id).map { ProviderType($0.kind) } == key.type
        case .gutenberg, .aozora:
            return librariesAvailable
        case .library, .bibliographic, .module:
            return false
        }
    }

    @MainActor
    static func name(of key: SourceInstanceKey, sources: [BookSource], connections: RemoteLibraryConnectionStore) -> String {
        switch key.type {
        case .bookSource: sources.first { $0.bookSourceUrl == key.id }?.bookSourceName ?? key.id
        case .opds, .calibre, .webDAV: connections.connection(id: key.id)?.name ?? key.id
        case .gutenberg: localized("Project Gutenberg")
        case .aozora: localized("青空文庫")
        case .library, .bibliographic, .module: key.id
        }
    }
}

/// A library as 範圍, 顯示在最新 and 搜尋來源 list it.
struct LibraryListing: Identifiable, Hashable {
    let key: SourceInstanceKey
    let name: String
    let systemImage: String
    /// A module's, whose own `icon` (format 3.0.2) its row draws in place of `systemImage`.
    var module: RuleModule? = nil

    var id: SourceInstanceKey { key }

    /// The libraries there are now (saved connections; Gutenberg and 青空文庫 where offered).
    static func available(connections: [RemoteLibraryConnection], librariesAvailable: Bool) -> [LibraryListing] {
        let names = Dictionary(connections.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return LibraryKeys.available(connections: connections, librariesAvailable: librariesAvailable).map { key in
            let name = switch key.type {
            case .gutenberg: localized("Project Gutenberg")
            case .aozora: localized("青空文庫")
            default: names[key.id] ?? key.id
            }
            return LibraryListing(key: key, name: name, systemImage: SourceKindSymbol.symbol(for: key.type) ?? "books.vertical")
        }
    }
}

/// What 探索's ••• does (Phase 5 plan, decisions 30 and 36), from the menu or iOS 17's chooser.
enum ExploreMoreAction: Hashable {
    case editHome
    case readingLanguages
    case aggregatedSources
    case refresh
    case browser
}

/// 編輯首頁 and 完成 crossfading on the button at the home's end, each centred on the capsule
/// as it narrows or widens to the new title. Changed in place, the outgoing title kept to the
/// capsule's leading edge and ran out past its trailing one, reading as one word with the other.
private struct HomeEditButtonTitle: View {
    let isEditing: Bool

    var body: some View {
        // The title shown sizes the capsule; both are drawn over it. The button reads its own label.
        Text(localized(isEditing ? "完成" : "編輯首頁"))
            .hidden()
            .overlay {
                ZStack {
                    Text(localized("編輯首頁")).opacity(isEditing ? 0 : 1)
                    Text(localized("完成")).opacity(isEditing ? 1 : 0)
                }
                .fixedSize()
                .accessibilityHidden(true)
            }
    }
}

/// 探索's ••• from iOS 18: 編輯首頁, the two entries into 聚合設定, 重新整理, and the browser, which
/// is presented rather than shown in place (5d-1) and always offered (maintainer, 2026-10-17).
/// 首頁配置 has its own button beside it since 2026-10-22.
private struct ExploreMoreMenu: View {
    let perform: (ExploreMoreAction) -> Void

    var body: some View {
        Menu {
            Button { perform(.editHome) } label: {
                Label(localized("編輯首頁"), systemImage: "pencil")
            }
            Section {
                Button { perform(.readingLanguages) } label: {
                    Label(localized("中繼資料語言偏好推薦"), systemImage: "globe")
                }
                Button { perform(.aggregatedSources) } label: {
                    Label(localized("參與聚合的來源"), systemImage: "square.stack.3d.up")
                }
            }
            Section {
                Button { perform(.refresh) } label: {
                    Label(localized("重新整理"), systemImage: "arrow.clockwise")
                }
                Button { perform(.browser) } label: {
                    Label(localized("瀏覽器"), systemImage: "safari")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .accessibilityHidden(true)
        }
        .accessibilityLabel(localized("更多"))
        .accessibilityIdentifier("explore.more")
    }
}

#Preview("Explore home") {
    ExploreHome(browser: BrowserState())
        .environmentObject(BookStore())
}

#Preview("編輯首頁／完成") {
    @Previewable @State var isEditing = false
    Button { withAnimation(DSAnimation.homeEditMorph) { isEditing.toggle() } } label: {
        HomeEditButtonTitle(isEditing: isEditing)
    }
    .buttonStyle(.bordered)
    .geometryGroup()
}

#Preview("•••，iOS 18 起的選單") {
    NavigationStack {
        Text(localized("探索"))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    ExploreMoreMenu(perform: { _ in })
                }
            }
    }
}
