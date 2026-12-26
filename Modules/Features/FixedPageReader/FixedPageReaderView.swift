import YueduCoreText
import Combine
import SwiftUI

// MARK: - Fixed page reader (SwiftUI entry)
//
// Hosts the UIKit `FixedPageReaderViewController` full-screen and overlays SwiftUI
// controls. Shared state flows through `FixedPageReaderState`.

struct FixedPageReaderView: View {
    let bookId: UUID
    @EnvironmentObject var store: BookStore
    // iOS 17 invalidates DismissAction over and over while a reader is pushed above
    // a book detail, and this reader's toolbar feeds every rebuild back into
    // navigation layout. Same stable binding as BookReaderView and ReaderView
    // (Technotes/iOS17ReaderNavigationWatchdog.md).
    @Environment(\.presentationMode) private var presentationMode
    @Environment(\.readerNavigator) private var readerNavigator
    @Environment(\.readerUsesParentNavigationStack) private var usesParentNavigationStack
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appDependencies) private var dependencies
    @StateObject private var state = FixedPageReaderState()
    @Bindable private var globalSettings = GlobalSettings.shared
    @State private var readingStatsTracker: ReadingStatsSessionTracker?
    @State private var showTouchZoneEditor = false

    var body: some View {
        // The shelf's card push hosts this reader in a UIKit controller whose bar
        // carries the toolbar. Every other entry lets ReaderNavigationContainer
        // decide, as the flowing reader does: a modal reader brings its own stack,
        // a reader pushed from a book detail joins the detail's. No card navigator
        // does not mean modal; the detail's destination must never hold a second
        // NavigationStack (DetailReaderStackTests).
        if readerNavigator == nil {
            ReaderNavigationContainer { readerContent }
        } else {
            readerContent
        }
    }

    private var readerContent: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let book = store.readingBook(id: bookId) {
                FixedPageReaderRepresentable(
                    book: book,
                    store: store,
                    state: state,
                    chapterFetcher: dependencies.chapterFetcher,
                    dependencies: dependencies,
                    showsStatusBar: globalSettings.readerShowsStatusBar
                )
                    .ignoresSafeArea()

                if state.isLoading {
                    ProgressView().tint(.white).controlSize(.large)
                }

                if let message = state.errorMessage {
                    errorView(message)
                }

                if state.showControls {
                    FixedPageReaderControlsOverlay(
                        state: state,
                        isModal: readerNavigator == nil && !usesParentNavigationStack,
                        onClose: {
                            if let readerNavigator {
                                readerNavigator.close()
                            } else {
                                // Pops a detail-origin push, dismisses a modal reader.
                                presentationMode.wrappedValue.dismiss()
                            }
                        },
                        onOpenTouchZoneEditor: {
                            state.showControls = false
                            showTouchZoneEditor = true
                        }
                    )
                        .transition(.opacity)
                }

                if state.fixedPageReaderConfiguration.layout == .continuousVerticalScroll,
                   globalSettings.fixedPageAutoScrollButton {
                    FixedPageAutoScrollButton(
                        isAutoScrolling: state.isAutoScrolling,
                        isContentScrolling: state.isContentScrolling,
                        position: globalSettings.fixedPageAutoScrollButtonPosition,
                        action: { state.onToggleAutoScroll?() }
                    )
                    .transition(.opacity)
                }

                if showTouchZoneEditor {
                    ReaderTouchZoneEditorView(
                        isRTL: state.fixedPageReaderConfiguration.progression == .rightToLeft,
                        offersChangeSource: false,
                        onCancel: { showTouchZoneEditor = false },
                        onSave: { showTouchZoneEditor = false }
                    )
                    .zIndex(100)
                }
            }
        }
        .animation(DSAnimation.fast, value: state.showControls)
        .hidesRootTabBar(hasBottomBar: true)
        .navigationBarBackButtonHidden(true)
        .toolbarTitleDisplayMode(.inline)
        .toolbar(state.showControls ? .visible : .hidden, for: .navigationBar, .bottomBar)
        // The page is black in either appearance, and light-mode bars put a black
        // title and status bar on it. A visible bar background keeps the controls on
        // a backdrop wherever a bar does not take the dark scheme (iOS 27's bottom
        // bar does not, and iOS 17 draws its bars transparent over the page).
        .toolbarBackground(.visible, for: .navigationBar, .bottomBar)
        .toolbarColorScheme(.dark, for: .navigationBar, .bottomBar)
        .statusBarHidden(
            ReaderOverlayPresentationPolicy.hidesStatusBar(
                showsReaderChrome: state.showControls,
                isEditing: false,
                showsWhileReading: globalSettings.readerShowsStatusBar
            )
        )
        // Same immersive rule as the flowing reader: the home indicator fades with
        // the controls and comes back with them.
        .persistentSystemOverlays(
            ReaderOverlayPresentationPolicy.hidesHomeIndicator(
                showsReaderChrome: state.showControls,
                isEditing: false
            ) ? .hidden : .automatic
        )
        .onChange(of: state.isLoading) { _, isLoading in
            if !isLoading {
                // The page container or its error state has been installed.
                readerNavigator?.signalReaderContentReady()
            }
        }
        .onChange(of: state.fixedPageReaderConfiguration) { _, configuration in
            readerNavigator?.updateOpeningDirection(
                ReaderBookOpeningDirection.resolve(
                    writingMode: .horizontal,
                    pageProgressionIsRTL: configuration.progression == .rightToLeft
                )
            )
        }
        .onAppear {
            beginReadingStatsSession()
        }
        .onDisappear {
            finishReadingStatsSession()
        }
        .onChanged(of: scenePhase) { phase in
            if phase == .background || phase == .inactive {
                finishReadingStatsSession()
            } else if phase == .active {
                beginReadingStatsSession()
            }
        }
        .onChange(of: state.showChapterList) { _, isPresented in
            if isPresented { state.onStopAutoScroll?() }
        }
        // Switched off in settings: its button goes, so nothing would be left to stop it.
        .onChange(of: globalSettings.fixedPageAutoScrollButton) { _, isOn in
            if !isOn { state.onStopAutoScroll?() }
        }
        // VoiceOver turned on while the controls were away: they are its only way out.
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.voiceOverStatusDidChangeNotification)) { _ in
            if UIAccessibility.isVoiceOverRunning { state.showControls = true }
        }
        .sheet(isPresented: $state.showChapterList) {
            FixedPageChapterListView(state: state, bookID: bookId) { state.showChapterList = false }
        }
    }

    private var currentBook: ReadingBook? {
        store.readingBook(id: bookId)
    }

    private func beginReadingStatsSession() {
        guard readingStatsTracker == nil, let currentBook else { return }
        readingStatsTracker = ReadingStatsSessionTracker(
            bookId: currentBook.id.uuidString,
            bookTitle: currentBook.title
        )
    }

    private func finishReadingStatsSession() {
        guard let tracker = readingStatsTracker else { return }
        if let session = tracker.finish() {
            ReadingStatsStore.shared.recordSession(session)
        }
        readingStatsTracker = nil
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: DSSpacing.md) {
            Text(message)
                .foregroundColor(.white)
                .font(DSFont.body)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            Button(localized("重試")) { state.onReload?() }
                .foregroundColor(DSColor.accent)
                .font(DSFont.bodyBold)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - UIKit bridge

private struct FixedPageReaderRepresentable: UIViewControllerRepresentable {
    let book: ReadingBook
    let store: BookStore
    let state: FixedPageReaderState
    let chapterFetcher: any ChapterFetching
    let dependencies: AppDependencies
    /// 顯示狀態列.
    let showsStatusBar: Bool

    func makeUIViewController(context: Context) -> FixedPageReaderViewController {
        let store = store
        let dependencies = dependencies
        return FixedPageReaderViewController(
            book: book,
            store: store,
            state: state,
            chapterFetcher: chapterFetcher,
            // The text reader's repair for an online book opened without its chapters
            // (`ReaderView.performInitialLoad`), with the same services.
            refreshTableOfContents: { bookId in
                _ = try await store.refreshOnlineBookMetadata(
                    bookId: bookId,
                    forceInfoRefresh: true,
                    bookSourceFetcher: dependencies.bookSourceFetcher,
                    offlineChapterStore: dependencies.offlineChapterStore,
                    positionStore: dependencies.readingPositionStore
                )
            }
        )
    }

    func updateUIViewController(_ uiViewController: FixedPageReaderViewController, context: Context) {
        uiViewController.keepsClearOfStatusBar = showsStatusBar
    }
}

// MARK: - Controls overlay

struct FixedPageReaderControlsOverlay: View {
    @ObservedObject var state: FixedPageReaderState
    var isModal = true
    var onClose: () -> Void
    var onOpenTouchZoneEditor: () -> Void
    @State private var showSettings = false
    @State private var pendingTouchZoneEditor = false
    /// iOS 17: the paywall a locked setting asked for, presented once settings is gone.
    @State private var pendingPaywall: PremiumFeature?
    @State private var paywallFeature: PremiumFeature?

    var body: some View {
        GeometryReader { geometry in
            Color.clear
                .allowsHitTesting(false)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: onClose) {
                            Label(localized(isModal ? "關閉" : "返回"), systemImage: isModal ? "xmark" : "chevron.left")
                                .labelStyle(.iconOnly)
                        }
                    }
                    ToolbarItem(placement: .topBarLeading) {
                        if !state.chapterListItems.isEmpty {
                            Button {
                                state.onStopAutoScroll?()
                                state.showChapterList = true
                            } label: {
                                Label(localized("目錄"), systemImage: "list.bullet")
                                    .labelStyle(.iconOnly)
                            }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            state.onStopAutoScroll?()
                            showSettings = true
                        } label: {
                            Label(localized("閱讀設定"), systemImage: "slider.horizontal.3")
                                .labelStyle(.iconOnly)
                        }
                    }
                    ToolbarItem(placement: .bottomBar) {
                        // Like Aidoku, the progress control lives in the native toolbar.
                        // Measure this window, including Split View, rather than the screen.
                        bottomBar
                            .frame(width: max(0, geometry.size.width - DSSpacing.xl * 2))
                    }
                }
        }
        .navigationTitle(state.chapterTitle)
        .sheet(isPresented: $showSettings, onDismiss: {
            if pendingTouchZoneEditor {
                pendingTouchZoneEditor = false
                onOpenTouchZoneEditor()
            }
            if let feature = pendingPaywall {
                pendingPaywall = nil
                paywallFeature = feature
            }
        }) {
            FixedPageReaderSettingsView(
                state: state,
                onClose: { showSettings = false },
                onOpenTouchZoneEditor: {
                    pendingTouchZoneEditor = true
                    showSettings = false
                },
                onOpenPaywall: ReaderSettingsPresentationPolicy.requiresFirstLevelImporter
                    ? { feature in
                        pendingPaywall = feature
                        showSettings = false
                    }
                    : nil
            )
        }
        .sheet(item: $paywallFeature) { feature in
            PaywallView(highlightedFeature: feature)
                .environmentObject(SubscriptionStore.shared)
        }
    }

    private var isRTL: Bool {
        state.fixedPageReaderConfiguration.progression == .rightToLeft
    }

    private var pageIndicatorText: String {
        String(format: localized("第 %d / %d 頁"), state.currentPage + 1,
               max(state.totalPages, state.currentPage + 1))
    }

    private var bottomBar: some View {
        HStack(spacing: DSSpacing.sm) {
            chapterButton(forward: false)
            // Aidoku's ReaderToolbarView anchors the slider to the top of the
            // bar and pins the page labels to its bottom edge, so the label
            // never takes part in the slider's own layout. Stacking the two in
            // a VStack instead centres them as a pair and leaves the slider
            // about 6pt above the bar's centre line.
            ZStack {
                Slider(
                    value: Binding(
                        get: { Double(state.currentPage) },
                        set: { state.onJumpToPage?(Int($0.rounded())) }
                    ),
                    in: 0...Double(max(1, state.totalPages - 1)),
                    step: 1
                )
                .disabled(state.totalPages <= 1)
                // The value is always plain forward progress; a right-to-left
                // book mirrors the *track* instead, which is what Aidoku's
                // ReaderSliderView does for `direction == .backward` by
                // re-anchoring its thumb and filled track to the trailing edge.
                // Inverting the value here instead filled the whole bar on page
                // one of a manga, so a freshly opened book read as finished.
                .environment(\.layoutDirection, isRTL ? .rightToLeft : .leftToRight)
                .tint(DSColor.textPrimary)
                .accessibilityLabel(localized("閱讀進度"))
                .accessibilityValue(pageIndicatorText)
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Text(pageIndicatorText)
                        .font(DSFont.caption2)
                        .foregroundStyle(DSColor.textSecondary)
                        .accessibilityHidden(true)
                }
            }
            chapterButton(forward: true)
        }
        // The bar itself never mirrors with the app's UI language; only the
        // slider above follows the book. This is what Aidoku gets from
        // `semanticContentAttribute = .playback` on its slider view.
        .environment(\.layoutDirection, .leftToRight)
        // The toolbar's capsule keeps its own height whatever this frame asks for,
        // so anything laid out past minimumTapTarget spills outside it — that is
        // what pushed the page number half out of the bar.
        .frame(height: DSLayout.minimumTapTarget)
    }

    private func chapterButton(forward: Bool) -> some View {
        let nextChapter = forward != isRTL
        return Button {
            if nextChapter { state.onNextChapter?() } else { state.onPrevChapter?() }
        } label: {
            Image(systemName: forward ? "forward.end" : "backward.end")
                .frame(width: DSLayout.minimumTapTarget, height: DSLayout.minimumTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(DSColor.textPrimary)
        .accessibilityLabel(nextChapter ? localized("下一章") : localized("上一章"))
    }
}

#Preview {
    FixedPageReaderView(bookId: UUID())
        .environmentObject(BookStore())
}

#Preview("Controls overlay") {
    let state = FixedPageReaderState()
    state.chapterTitle = "第 1 話"
    state.chapterListItems = FixedPageChapterListItem.items(
        from: [OnlineChapterRef(index: 0, title: "第 1 話", url: "")]
    )
    state.totalPages = 24
    return NavigationStack {
        ZStack {
            Color.black.ignoresSafeArea()
            FixedPageReaderControlsOverlay(state: state, onClose: {}, onOpenTouchZoneEditor: {})
        }
        .toolbarTitleDisplayMode(.inline)
    }
}

#Preview("目錄・倒序") {
    let state = FixedPageReaderState()
    state.chapterListItems = FixedPageChapterListItem.items(
        from: (0..<12).map { OnlineChapterRef(index: $0, title: "第 \($0 + 1) 話", url: "") }
    )
    state.currentChapterIndex = 4
    let bookID = UUID()
    ChapterListOrder.store(.descending, for: bookID)
    return FixedPageChapterListView(state: state, bookID: bookID, onClose: {})
}

#Preview("Settings") {
    // Paged by default, so 翻頁區塊編輯 shows — locked unless Pro is active.
    FixedPageReaderSettingsView(state: FixedPageReaderState(), onClose: {}, onOpenTouchZoneEditor: {})
        .environmentObject(SubscriptionStore.shared)
}

#Preview("Settings — webtoon auto-scroll") {
    // Webtoon layout with the auto-scroll button on, so the speed slider shows.
    let state = FixedPageReaderState()
    state.fixedPageReaderConfiguration = .recommendedDefault(for: .webtoon)
    GlobalSettings.shared.fixedPageAutoScrollButton = true
    return FixedPageReaderSettingsView(state: state, onClose: {}, onOpenTouchZoneEditor: {})
        .environmentObject(SubscriptionStore.shared)
}

#Preview("Settings — manga") {
    // A manga offers 漫畫預設模式 under its own reading mode.
    let state = FixedPageReaderState()
    state.isManga = true
    state.followsMangaDefault = true
    return FixedPageReaderSettingsView(state: state, onClose: {}, onOpenTouchZoneEditor: {})
        .environmentObject(SubscriptionStore.shared)
}
