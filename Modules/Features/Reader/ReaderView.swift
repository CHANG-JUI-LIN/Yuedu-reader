import Combine
import Foundation
import SwiftUI
import UIKit
import YueduCoreText

private enum ReaderSettingsDeferredPresentationRoute {
    /// 匯入字體 / 匯入閱讀設定 / 匯入正則高亮 — the settings sheet's document pickers,
    /// handed to this first-level presenter because they live inside that sheet.
    case styleImporter(ReaderStyleImportRoute)
    /// A locked control inside settings (匯入字體 without Pro) asked for the paywall.
    case paywall(PremiumFeature)
}

// MARK: - Main Reader View
struct ReaderView: View {
    let bookId: UUID

    init(bookId: UUID, openingTOCTarget: ReaderTOCTarget? = nil) {
        self.bookId = bookId
        _pendingOpeningTOCTarget = State(initialValue: openingTOCTarget)
        // The book's 整章翻譯 setting is part of the first layout, so a translated book never
        // opens on its untranslated text first.
        _readerTranslation = State(initialValue: ReaderTranslationSettingsStore.presentation(for: bookId))
        // A reader of this book closed mid-narration and the narration is still going: this
        // reader takes that narrator over rather than starting one of its own beside it.
        _ttsCoordinator = StateObject(
            wrappedValue: NowPlayingHub.shared.narrationToTakeOver(forBook: bookId) ?? TTSCoordinator()
        )
    }
    @EnvironmentObject var store: BookStore
    @Environment(\.appDependencies) var dependencies
    @Environment(\.presentationMode) var presentationMode
    @Environment(\.readerNavigator) var readerNavigator
    /// 換源 to another version of the work hands the reader over to it (`BookReaderView`).
    @Environment(\.readerVersionSwitch) var readerVersionSwitch
    @Environment(\.rootTabBarVisibility) var rootTabBarVisibility
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var systemColorScheme
    /// Pixel density for rasterizing an imported battery template. Read from the
    /// environment rather than `UIScreen.main`: everything the bars compute runs
    /// during body evaluation, and reaching into UIKit from there is what froze
    /// the shelf entry once already (see `effectiveReaderSafeTop`).
    @Environment(\.displayScale) var readerDisplayScale
    @Bindable var settings = GlobalSettings.shared
    @ObservedObject var subscriptionStore = SubscriptionStore.shared
    @StateObject var readerConfig = ReaderConfig.shared
    /// The clock/battery readings the bars draw — read, never observed.
    ///
    /// `ClockBatteryModel` used to live here as a `@StateObject`. It publishes `now`
    /// and `displayTime` on a minute-aligned timer, which invalidated the whole
    /// reader: a device trace measured ~13 ms of `buildBody()`, the toolbars and the
    /// bar models on E cores when the minute rolled over mid-fling — a dropped frame
    /// at 120 Hz, for a clock nothing outside the two bars reads. `ReaderPageBarsLayer`
    /// owns and observes the model now and pushes its readings here, so a tick
    /// rebuilds the bars and leaves the rest of the reader alone.
    var readerOverlayClock: ReaderOverlayClockSnapshot { pageBarsController.clock }

    // MARK: - Speculative Pre-Layout for Cross-Chapter Scrolling
    @State private var scrollVelocity: CGFloat = 0.0
    @State private var isGhostModeActive: Bool = false
    
    private func updateScrollVelocity(_ newVelocity: CGFloat) {
        scrollVelocity = newVelocity
        if abs(scrollVelocity) > 1000 && !isGhostModeActive {
            isGhostModeActive = true
        } else if abs(scrollVelocity) < 500 && isGhostModeActive {
            isGhostModeActive = false
            speculativePreLayoutNextChapter()
        }
    }
    
    private func speculativePreLayoutNextChapter() {
        Task { @MainActor in
            guard currentChapterIndex + 1 < spineChapters.count else { return }
            if let engine = epubRenderer.engine {
                applyReaderEffects(
                    readerSessionCoordinator?.send(.warmUpNext(currentGlobalPage: currentPage + 1))
                        ?? [.warmUpNext(currentGlobalPage: currentPage + 1)],
                    engine: engine
                )
            }
        }
    }


    /// Set only for a slow open: the card animation already started on the
    /// loading chrome, so the first page must not be swapped in until the
    /// transition commits. See `holdContentForOpeningTransitionIfNeeded`.
    @State private var isHoldingContentForOpeningTransition = false
    @State var chapters: [BookChapter] = []
    @State var allPages: [PageContent] = []
    @State var currentPage = 0
    // Phase-2 explicit page-turn intent channel (see ReaderPageTurnCommand).
    @State var pageTurnCommand: ReaderPageTurnCommand?
    @State var pageTurnVersion: UInt = 0
    @State var showBars = false
    @State var showSettings = false
    /// What 閱讀設定's preview shows, picked as it opens (`openReaderSettings`).
    @State private var settingsPreviewPassage: ReaderSettingsPassage?
    @State private var readerSettingsDeferredPresentation =
        DismissalSequencedPresentation<ReaderSettingsDeferredPresentationRoute>()
    @State private var readerStyleImportRoute: ReaderStyleImportRoute?
    @State var showQuickThemePanel = false
    /// What the quick panel asked to open. iOS drops a sheet requested while the
    /// sheet it came from is still dismissing, so the request is recorded here and
    /// run from the panel's real `onDismiss` — the same contract
    /// `Technotes/iOS17MenuModalPresentation.md` sets out, and the reason 現代's
    /// book card lost 聽書 before it was applied there.
    @State var quickPanelDeferredRoute: ReaderQuickPanelRoute?
    /// 全書搜尋's sheet, and the words it opens on.
    @State var bookSearchRoute: ReaderBookSearchRoute?
    /// 全書搜尋: the last search and its results while the book is open, and the hit the
    /// reader is stepping through.
    @State var bookSearch = ReaderBookSearchSession()
    /// The hit last jumped to, washed on the page while nothing is being read aloud.
    @State var searchHitHighlight: ReaderPlaybackHighlight?
    @State var bookSearchJumpTask: Task<Void, Never>?
    @State var showBookSearchExitConfirmation = false
    @State var readerTranslationSelection = ""
    @State var showReaderTranslation = false
    @State var showTOC = false
    /// 目錄's uncached chapters as last read from the cache (`scanTOCCacheMarks`); nil until
    /// then, and for a book that is not online.
    @State var tocUncachedChapters: Set<Int>?
    /// The offline download's finished chapters at that read: only what it finishes afterwards
    /// comes off the marks, so the cache stays the one thing that says what is cached.
    @State var tocCompletedAtScan: Set<Int> = []
    @State var showBookmarkList = false
    /// The confirmation that pops up after a bookmark is added or removed.
    @State var bookmarkToast: ReaderBookmarkToast?
    @Environment(\.accessibilityReduceMotion) var accessibilityReduceMotion
    /// 目前正在編輯的段落筆記；nil 表示沒有開著編輯頁。
    @State var noteEditorRoute: ReaderNoteEditorRoute?
    /// 待確認的筆記刪除（alert 由這個值驅動）。
    @State var noteDeleteRoute: ReaderNoteDeleteRoute?
    /// 在筆記編輯頁裡按了刪除／續訂：alert 與付費牆都要等編輯頁真的關掉才彈，否則 iOS 17
    /// 會在 sheet 還在收的時候把它吃掉（Technotes/iOS17MenuModalPresentation.md 的同一類問題）。
    @State private var noteEditorFollowUp =
        DismissalSequencedPresentation<ReaderNoteEditorFollowUp>()
    /// 開著的付費牆；`nil` 表示沒開。
    @State var paywallFeature: PremiumFeature?
    @State var showTouchZoneEditor = false
    @State var readerOverlaySVGAssetStore: ReaderOverlaySVGAssetStore?
    @State var readerOverlaySVGAssetStoreIsPersistent = false

    // Online chapter lazy loading
    @StateObject var readerViewModel = ReaderViewModel()
    @State var observedChapterStates: [Int: ChapterLoadState] = [:]
    /// Chapters already refetched once because their `.ready` state disagreed with the cache
    /// on disk. Bounds `recoverInconsistentChapterOnce` so a genuinely broken chapter still
    /// reaches the failure overlay instead of refetching forever.
    @State var chapterConsistencyRecoveryAttempts: [Int: Int] = [:]
    /// Distinct chapters that have failed since the last success or table-of-contents
    /// revalidation. See `noteChapterFailureForStaleTOC`.
    @State var chaptersFailedSinceTOCCheck: Set<Int> = []
    /// One forced table-of-contents revalidation per reader session.
    @State var didRevalidateTOCForFailures = false

    /// Top safe area (points), passed to EPUB engine as minimum margin-top.
    @State var readerSafeAreaTop: CGFloat = 59
    /// Tracked the same way as the top, and for the same reason — the bars ask for
    /// it while the body is being evaluated. Seeded with the common home-indicator
    /// inset so the first layout is close before the real value arrives.
    @State var readerSafeAreaBottom: CGFloat = 34
    /// The reader's own window size, as reported by `reportsReaderViewport` — zero until the
    /// view has been laid out. Not seeded from `UIScreen`: the reader is often not the screen's
    /// size (a Stage Manager or Split View window), and everything seeded from it — the first
    /// layout, the spread mode — would be for a window the reader is not in. While it is zero the
    /// renderer holds the engine start (`EPUBPageRenderer.pendingStartBookId`).
    @State var readerViewportSize: CGSize = .zero
    /// The page size the latest layout refresh asked for, ahead of the engine — see
    /// `ReaderSubmittedLayoutSize`. `submitReaderRefresh` records every request into it.
    @State var submittedLayoutSize = ReaderSubmittedLayoutSize()
    /// The last window size reported while the app was in the background, taken up when it
    /// comes back. iOS turns a backgrounded window to landscape for the app-switcher snapshot
    /// and back again; laying the chapter out for each of those cost two full relayouts per
    /// visit to the home screen, for a picture taken before either finished.
    @State private var viewportSizeReportedInBackground: CGSize?
    /// The last obstructions reported while the app was in the background, taken up when it
    /// comes back — the other half of `viewportSizeReportedInBackground`. The snapshot's window
    /// is reported with its own: a folded iPhone Duo's 466×678pt reader was told of a 951×669pt
    /// window whose camera housing stands 2pt off its 84pt side, which is no housing, so the
    /// text got its 84pt right inset back and the chapter was laid out narrow for a page still
    /// 466pt wide, then wide again once the window was reported as it is (iOS 27.2 simulator,
    /// 2026-11-22: two refreshes per visit to the home screen).
    @State private var obstructionsReportedInBackground: ReaderWindowObstructions?
    /// What the window keeps the reader clear of, from `reportsReaderWindowObstructions`: the text
    /// and the 頁眉／頁腳 each keep clear of what reaches their own height (`readerTextSideInsets`,
    /// `readerBarSideInsets`). Nothing in an iPhone's portrait.
    @State var readerWindowObstructions: ReaderWindowObstructions = .none
    @StateObject private var volumeHandler = VolumeKeyHandler()

    /// Not private: the footer pill in `ReaderView+Footer` reads its running state.
    @StateObject var autoReader = AutoReadController()
    /// This reader's key for 閱讀時螢幕常亮 in `ScreenAwakeController`.
    @State private var screenAwakeOwner = ScreenAwakeController.Owner()
    /// Between `onAppear` and `onDisappear`. A page pushed over the reader, or a
    /// full-screen cover, takes it off screen; a sheet does not.
    @State private var readerIsOnScreen = false

    /// Builds 頁眉／頁腳 for any page the paged engine asks about. A reference type
    /// so the escaping closure the engine holds cannot freeze a copy of this
    /// struct's state — see `bindPageBarsProvider`.
    /// `@State`, not `@StateObject`: it publishes nothing, and a `@MainActor`
    /// class cannot satisfy `ObservableObject`'s nonisolated requirements.
    @State var pageBarsController = ReaderPageBarsController()
    /// Bumped when the bars say something new without the pagination changing, so
    /// pages already on screen get told.
    @State var pageBarsRevision: UInt = 0
    /// 自動閱讀's route into the scroll view, filled in by `CoreTextScrollHostView`.
    @State var autoScrollHandle = ReaderAutoScrollHandle()
    /// The chapter the fixed bars name while scroll mode's text moves.
    @State var passingChapter = ReaderPassingChapter()
    /// 自動閱讀's route to the curtain layer, filled in by the paged host.
    @State var autoReadRevealHandle = ReaderAutoReadRevealHandle()
    @StateObject var ttsCoordinator: TTSCoordinator
    /// This reader's key in `NowPlayingHub`'s set of readers hosting the mini-player.
    @State var nowPlayingHostID = UUID()
    @StateObject var mediaOverlayCoordinator = EPUBMediaOverlayPlaybackCoordinator()
    /// Plays an EPUB chapter's authored background soundtrack (controls-less autoplay/loop `<audio>`).
    @State var backgroundAudioCoordinator = EPUBBackgroundAudioCoordinator()
    /// The active EPUB publication session, retained so the background-audio coordinator can read chapter
    /// HTML and resolve resource URLs on chapter change.
    @State var activePublicationSession: PublicationSession?

    private func syncReaderBrightnessFromSystem() {
        guard let screen = readerWindow.screen else { return }
        let current = Double(screen.brightness)
        systemBrightness = current
        settings.readerBrightness = current
    }

    /// Takes the brightness of the screen the reader opened on, and puts the reader's own
    /// on it unless it follows the system.
    private func applyReaderBrightness(on screen: UIScreen) {
        systemBrightness = Double(screen.brightness)
        if settings.followSystemBrightness {
            settings.readerBrightness = systemBrightness
        } else {
            screen.brightness = CGFloat(settings.readerBrightness)
        }
    }

    /// 閱讀時螢幕常亮: the screen stays on while this reader is on screen with the app in
    /// the foreground. Re-run whenever any of the three changes.
    private func applyReadingScreenAwake() {
        let holdsScreen = settings.readerKeepsScreenAwake
            && readerIsOnScreen
            && scenePhase != .background
        ScreenAwakeController.shared.setHeld(holdsScreen, .reading, by: screenAwakeOwner)
    }

    private func restoreReaderDisplayStateAfterResume() {
        guard let engine = epubRenderer.engine, isEPUB, engine.totalPages > 0 else { return }
        let (spineIndex, charOffset) = displayedCoreTextPosition(in: engine)
        currentChapterIndex = spineIndex
        moveReaderSession(
            to: CoreTextReadingPosition(spineIndex: spineIndex, charOffset: charOffset),
            source: .restored,
            pageIndex: currentPage,
            totalPages: engine.totalPages,
            shouldPersist: false
        )
    }

    @StateObject var epubRenderer = EPUBPageRenderer()

    @State var showTTSPanel = false
    /// AI 助手's sheet, and what it opens to do.
    @State var aiAssistantRoute: ReaderAIAssistantRoute?
    /// 整章翻譯 for this book, and the sheet that sets it.
    @State var readerTranslation: ReaderTranslationPresentation
    @State var showTranslationSheet = false
    /// Scroll mode keeps neighbouring chapters sliced; those whose translations changed off
    /// screen are laid out again when they become the chapter on screen.
    @State var staleTranslatedChapters: Set<Int> = []
    /// AI 查詞's card, and the assistant launch its 繼續問 AI asks for once the card is gone.
    @State var wordLookup: ReaderWordLookupRoute?
    /// 查字典 (FB-307): the selected word the dictionary sheet is open on.
    @State var dictionaryLookup: ReaderDictionaryRoute?
    @State var aiLaunchAfterWordLookup: AIReadingLaunch?
    @State var aiCitationTask: Task<Void, Never>?
    /// Whole-book text for the AI features, gathered from the source rather than the layout
    /// cache. Filled by `gatherAIBookText()` when an AI surface opens. See `aiBookAdapter()`.
    @State var aiPreparedSourceIdentity: ReaderAISourceIdentity?
    @State var aiSourceAdapter: AIBookContentAdapter?
    /// The current chapter as the 多角色朗讀 screen sees it: its analysis request and the
    /// speakers read off the prose. Built in a `.task`, never in `body`.
    @State var ttsRoleCastContext: TTSRoleCastContext = .empty
    @State var aiGatherGeneration = UUID()
    @State var aiGatherTask: Task<Void, Never>?
    @State var aiCitationError: String?
    @State var showDownloadOptions = false
    @State var showWorkDetail = false
    @State var workDetailSnapshot: WorkDetailRoute?
    @State var pendingDetailTOCTarget: ReaderTOCTarget?
    /// 作品詳情's 目錄 entry this reader was opened at. The opening restore lands on its spine
    /// item first; the entry's anchor is then reached by the reader's own 目錄 jump, once.
    @State var pendingOpeningTOCTarget: ReaderTOCTarget?
    /// Bumped by every chapter jump: a 目錄 jump still waiting on its spine item's layout lands
    /// only if no other jump came since.
    @State var chapterJumpGeneration = 0
    /// Scroll mode's 目錄 entry waiting for its anchor's spine item (`jumpToTOCEntry`).
    @State var pendingScrollTOCEntry: ReaderPendingTOCEntry?
    /// 現代 interface: the card hanging off the cover thumbnail in the top bar.
    @State var showModernBookCard = false
    /// 書卡裡按下的動作。每個動作都要開 sheet，而 sheet 在 popover 還在收的時候會被系統丟掉
    /// （聽書就是這樣「面板縮回圓圈、但 sheet 沒出來」），所以先記在這裡，等 popover 真的關掉
    /// 才開——跟 Technotes/iOS17MenuModalPresentation.md 是同一類邊界。
    @State var modernBookCardPresentation =
        DismissalSequencedPresentation<ReaderModernBookCardRoute>()
    /// Cover art for the 現代 chrome, read from disk once instead of on every body
    /// pass (the top bar and the book card both draw it).
    @State var modernCoverImage: UIImage?
    /// Whether the auto-read controls are showing over the page. Not private: the
    /// footer pill in `ReaderView+Footer` is what opens them.
    @State var showAutoReadPanel = false
    // The three below live on the narrator (`TTSCoordinator`), not here: a reader closed
    // mid-narration hands its narrator on, and the reader opened on the book next takes it
    // over — which only works if it finds where the narration is on the narrator itself.

    /// Chapter being narrated.
    var ttsChapterIndex: Int? {
        get { ttsCoordinator.narrationChapterIndex }
        nonmutating set { ttsCoordinator.narrationChapterIndex = newValue }
    }
    /// Maps the narration handed to the engine back to `ttsChapterIndex`'s laid-out text,
    /// so the playback wash can be positioned instead of searched for. Only the reader
    /// knows how the unit was sliced out of the chapter, which is why the engine reports
    /// narration offsets and this side finishes the conversion.
    ///
    /// `nil` when the narration did not come from a CoreText layout — the joined page text
    /// and the raw chapter content have no shared coordinate space with what is on screen,
    /// and highlighting falls back to searching there.
    var ttsNarrationOffsets: TTSNarrationOffsetMap? {
        get { ttsCoordinator.narrationOffsets }
        nonmutating set { ttsCoordinator.narrationOffsets = newValue }
    }
    /// Chapter the narration is blocked on at a chapter boundary, while the engine holds the
    /// audio session open. Non-nil only between `beginWaitingForTTSChapter` and its resolution.
    var ttsPendingChapterIndex: Int? {
        get { ttsCoordinator.pendingNarrationChapterIndex }
        nonmutating set { ttsCoordinator.pendingNarrationChapterIndex = newValue }
    }
    /// A start waiting for the paged engine to lay its chapter out (scroll mode lays chapters
    /// out in the scroll engine only). Non-nil only while that layout is in flight; clearing it
    /// cancels the start.
    @State var ttsStartLayoutRequest: UUID? = nil
    /// A chapter started on its opening's analysis, waiting for the whole chapter's to switch
    /// to it (`switchToWholeChapterAnalysis`). Any new start or a stop cancels it.
    @State var ttsWholeChapterSwitch: Task<Void, Never>? = nil
    @State var showTTSJumpPrompt = false
    @State var ttsJumpPromptChapterIndex: Int? = nil
    @State var ttsPlaybackAnchor: CoreTextReadingPosition?
    /// This reader took narration over from a closed reader of the book: once the opening
    /// restore lands, it goes to where the narration is (`alignToAdoptedNarration`).
    @State var alignsToNarrationOnRestore = false
    /// What the capsule's cover opened over this reader: the book whose narration outlived its
    /// reader, or the audiobook's player.
    @State var artworkDestination: NowPlayingHub.ArtworkDestination?
    @State var isAligningReaderToTTSAnchor = false
    @State var showMediaOverlayPanel = false
    @State var activeMediaOverlayChapterIndex: Int? = nil

    @StateObject var chapterPresentation = ReaderChapterPresentationState()
    var currentChapterIndex: Int {
        get { chapterPresentation.currentChapter }
        nonmutating set { chapterPresentation.setCurrentChapter(newValue) }
    }

    // Scroll mode progress tracking
    var scrollVisibleChapter: Int {
        get { chapterPresentation.visibleChapter }
        nonmutating set { chapterPresentation.setVisibleChapter(newValue) }
    }
    @State var scrollNavigationVersion: UInt64 = 0
    @State var scrollNavigationRequest: ReaderScrollNavigationRequest?
    @State var pendingScrollJumpTarget: CoreTextReadingPosition?
    @State var manuallyRefreshingChapterIndex: Int?
    @State var pendingChapterContentReplacements: Set<Int> = []

    @State var readerSessionCoordinator: ReaderSessionCoordinator?
    @State private var readingStatistics = ReaderReadingStatistics()
    // Metrics are consumed by the session/clock-driven bars. A progress sample
    // must not invalidate ReaderView's navigation, sheets and UIKit bridge.
    var readingStatsTracker: ReadingStatsSessionTracker? {
        get { readingStatistics.tracker }
        nonmutating set { readingStatistics.tracker = newValue }
    }
    @State var readerOverlayLegacyContentIndex = ReaderLegacyContentIndex.empty

    @State var isRestoringPosition = true
    /// The saved position the book opened at, while the reader is still owed it.
    @State var openingRestore = ReaderOpeningRestore()
    var savedCoreTextRestoreTarget: (chapterIndex: Int, charOffset: Int, translationOffset: Int?)? {
        get { openingRestore.target }
        nonmutating set { openingRestore.target = newValue }
    }
    /// 換源 sheet 內的變量編輯入口 (Legado 設置書籍變量/設置源變量)。
    @State var showBookVariableEditor = false
    @State var showSourceVariableEditor = false
    @State private var isApplyingCoreTextRestore = false
    @State var isLoadingPipeline = false
    @State var txtIndexReady = false
    @State var showTXTIndexFailure = false
    /// Set when a local EPUB fails to open; cleared when the next load starts.
    @State var bookOpenFailure: BookOpenFailure?
    @State private var hasPerformedInitialLoad = false
    @State var activeFixedLayoutOrientationRequest: FixedLayoutOrientation?

    // Source change
    @State var showChangeSourceSheet = false
    /// 換源's 書庫與模組: the work's versions in the libraries and modules.
    @State var versionFinder = ReaderVersionFinder()
    /// The source whose 來源配置登入 the book card opened.
    @State var sourceLoginTarget: BookSource?
    /// A module's comments in the text of this book (`ReaderChapterCommentDecorator`).
    @State var commentDecorator = ReaderChapterCommentDecorator()
    /// 調試正文's 調試規則, from 更多.
    @State var contentDebugTarget: ReaderContentDebugTarget?
    @State private var replaceRuleDraft: ReplaceRule?
    @State var reviewTarget: ReaderHTMLUtilities.ReviewTarget?
    @State private var coreTextExternalTargetVersion: UInt = 0
    @State var bookDocument: (any BookDocument)? = nil
    @State var contentProvider: (any BookContentProvider)? = nil
    @State var readerCapabilities: ReaderCapabilities = .reflowableText

    /// Snapshot of the book at reader launch, so we can re-add it to the shelf
    /// if it was deleted during the reading session.
    @State var snapshotBook: ReadingBook?

    @State private var systemBrightness: Double = 0.5
    /// The window the reader is in; see `ReaderWindowReference`. Not private:
    /// `ReaderView+Footer` reads its safe area and asks its scene for orientations.
    @State var readerWindow = ReaderWindowReference()

    var fontSize: CGFloat {
        get { readerConfig.fontSize }
        nonmutating set { readerConfig.fontSize = newValue }
    }

    var readerTheme: ReaderTheme {
        get { readerConfig.theme }
        nonmutating set { readerConfig.theme = newValue }
    }

    /// The imported image is the reader surface itself, not a SwiftUI decoration
    /// behind an opaque CoreText page. The same URL is passed into render settings
    /// so every paged canvas draws it beneath the text.
    var activeReaderBackgroundImageURL: URL? {
        settings.readerBackgroundImageURL(wearing: readerBackgroundResolution)
    }

    /// The background on screen, for the reader's mode and its own pick.
    var readerBackgroundResolution: ReaderBackgroundResolution {
        settings.readerBackgroundResolution(mode: settings.readerMode, wornTheme: readerTheme)
    }

    var readerScrollBackgroundColor: UIColor {
        activeReaderBackgroundImageURL == nil ? readerTheme.uiBackgroundColor : .clear
    }

    var readerSurfaceBackground: some View {
        ReaderSurfaceBackground(theme: readerTheme, imageURL: activeReaderBackgroundImageURL)
    }

    /// The device's appearance, handed to the reader's mode as the reader opens, as the
    /// scene comes back from the background, and whenever the appearance or what follows
    /// it changes. The mode decides the background; this only moves the mode
    /// (`GlobalSettings.alignReaderDarkMode`), and not in the background.
    ///
    /// - Parameter phase: the scene's phase, when the caller is the phase changing; the
    ///   environment's otherwise.
    func alignReaderModeWithDevice(in phase: ScenePhase? = nil) {
        settings.alignReaderDarkMode(deviceIsDark: systemColorScheme == .dark, in: phase ?? scenePhase)
    }

    /// The 深色／白天 button: the reader's own dark mode, set by hand.
    func toggleReaderDarkMode() {
        withAnimation(DSAnimation.standard) {
            settings.setReaderDarkMode(!settings.readerDarkMode, deviceIsDark: systemColorScheme == .dark)
            syncActiveThemePreset()
        }
    }

    /// Puts the background of the reader's mode on screen: the built-in one it sits on,
    /// and over it the palette of a saved background or — under 綁定閱讀主題 › 跟隨外觀主題
    /// — of the appearance theme. `readerBackgroundResolution` decides; this is the one
    /// place that applies it, so the button's symbol, which reads the mode, and the page
    /// cannot part ways (reported 2026-09-30: switched by hand the symbol stayed as it
    /// was, and a change of appearance moved the symbol without the page).
    func syncActiveThemePreset() {
        let resolution = readerBackgroundResolution
        let preset = settings.readerPreset(for: resolution, isProActive: subscriptionStore.hasAccess(.readerThemePacks))

        // Order matters: changing the theme recolors the render-settings snapshot, so
        // the preset must already be in place before that happens.
        let presetChanged = AppearanceThemePreset.activeReaderTheme != preset
        if presetChanged {
            AppearanceThemePreset.activeReaderTheme = preset
        }
        if readerConfig.theme != resolution.theme {
            // The theme write flows through the unified settings observation, which
            // classifies it as an appearance refresh on its own.
            readerConfig.theme = resolution.theme
            return
        }
        // A preset-only change moves no observed property, so nothing else would notice
        // that the palette is different — submit the appearance refresh explicitly.
        // (`ReaderConfig.refresh` no longer exists; every refresh goes through the one
        // pipeline entry.)
        guard presetChanged else { return }
        submitReaderRefresh(intent: .appearance)
    }

    var usesReadableReaderWidth: Bool {
        horizontalSizeClass == .regular
    }

    var overlayContentMaxWidth: CGFloat {
        usesReadableReaderWidth ? DSLayout.readableOverlayWidth : .infinity
    }

    /// 左右邊距 as laid out: the reader's own margin, measured from what the text keeps clear of
    /// on each side and the same on both sides. `effectivePageMargins` adds those sides to it.
    var effectivePageMarginH: CGFloat {
        pageMarginH(for: activeReaderDisplayMode)
    }

    /// The page's two side margins in the current mode. See `pageSideMargins(for:)`.
    var effectivePageMargins: ReaderSideInsets {
        pageSideMargins(for: activeReaderDisplayMode)
    }

    func pageMarginH(for mode: ReaderDisplayMode) -> CGFloat {
        let sides = readerTextSideInsets(for: mode)
        return ReaderReadableWidthPolicy.effectiveMargin(
            readerConfig.pageMarginH,
            pageWidth: max(0, currentReaderRenderSize.width - sides.left - sides.right)
        )
    }

    /// The page's two side margins: what the text keeps clear of on each side, plus the reader's
    /// own margin. So in iPhone landscape the text clears the Dynamic Island by the reader's
    /// margin, and on a folded iPhone Duo, whose status bar runs down the right side only, the
    /// left side does not pay for it. Taking the larger side's inset on both sides left ~66pt
    /// unused on that left (2026-10-27). iPhone landscape reports the same inset on both sides,
    /// so turning the phone over still needs no relayout there.
    func pageSideMargins(for mode: ReaderDisplayMode) -> ReaderSideInsets {
        let sides = readerTextSideInsets(for: mode)
        let margin = pageMarginH(for: mode)
        return ReaderSideInsets(left: sides.left + margin, right: sides.right + margin)
    }

    /// What the text keeps clear of on each side in `mode`, before the reader's own margin.
    ///
    /// Only what reaches the text's own height: on a folded iPhone Duo the camera housing ends
    /// above the first line, so the text runs the full width beneath it, as 微信讀書's does, and
    /// only the 頁眉 beside the camera keeps clear (`readerBarSideInsets`; maintainer's choice,
    /// 2026-10-27). In a two-page spread on a screen that folds, every page also clears the fold.
    func readerTextSideInsets(for mode: ReaderDisplayMode) -> ReaderSideInsets {
        readerSideInsets(across: readerTextBand(for: mode))
    }

    /// What one bar keeps clear of on each side, before its own padding.
    func readerBarSideInsets(for bar: ReaderBar) -> ReaderSideInsets {
        let height = readerViewportSize.height
        let extents = readerBarExtents
        switch bar {
        case .header:
            let top = readerHeaderBarOffset
            return readerSideInsets(across: Self.band(top, top + extents.header))
        case .footer:
            let bottom = height - readerFooterBarOffset
            return readerSideInsets(across: Self.band(bottom - extents.footer, bottom))
        }
    }

    /// The window's span, top to bottom, that the text runs through in `mode`. Scroll mode
    /// clips its text at the bars' bands (`readerScrollBarInsets`); vertical writing scrolls
    /// sideways, so its columns stand where a page's text does.
    private func readerTextBand(for mode: ReaderDisplayMode) -> ClosedRange<CGFloat> {
        let height = readerViewportSize.height
        if mode == .scroll, scrollAxis == .vertical {
            let bands = readerScrollBarInsets
            return Self.band(bands.topBand, height - bands.bottomBand)
        }
        let insets = readerBarContentInsets
        return Self.band(insets.top, height - insets.bottom)
    }

    /// Before the first layout the window is zero high, and the bottom of a band comes out
    /// above its top.
    private static func band(_ top: CGFloat, _ bottom: CGFloat) -> ClosedRange<CGFloat> {
        top...max(top, bottom)
    }

    private func readerSideInsets(across band: ClosedRange<CGFloat>) -> ReaderSideInsets {
        let obstructions = readerWindowObstructions
        guard isDoublePageSpreadActive, obstructions.hasVerticalFold else {
            return obstructions.sideInsets(across: band)
        }
        return obstructions.spreadPageInsets(
            across: band,
            pageWidth: currentReaderRenderSize.width,
            gutter: readerPagingAdapter.spreadGutter
        )
    }

    var pageMarginHUpperBound: CGFloat {
        ReaderReadableWidthPolicy.sliderUpperBound(
            pageWidth: currentReaderRenderSize.width,
            usesReadableWidth: usesReadableReaderWidth,
            defaultMargin: ReaderSettingsView.defaultPageMarginH
        )
    }

    var effectiveReaderSpreadMode: ReaderSpreadMode {
        ReaderSpreadPolicy.effectiveMode(
            preferredMode: settings.readerSpreadMode,
            viewportSize: readerViewportSize,
            horizontalSizeClassIsRegular: horizontalSizeClass == .regular,
            isScrollMode: effectiveScrollMode,
            fixedLayoutSpread: usesFixedLayoutRenderer ? epubRenderer.fixedLayoutSpread : nil,
            fixedLayoutOrientation: usesFixedLayoutRenderer ? epubRenderer.fixedLayoutOrientation : nil
        )
    }

    var isDoublePageSpreadActive: Bool {
        effectiveReaderSpreadMode == .doublePage
    }

    var readerPageStep: Int {
        isDoublePageSpreadActive ? 2 : 1
    }

    func nextReaderPage(after page: Int, maxPage: Int) -> Int {
        if isDoublePageSpreadActive,
           let pairingProvider = epubRenderer.engine as? FixedLayoutSpreadPairingProviding,
           let next = pairingProvider.nextFixedLayoutSpreadPage(after: page) {
            return min(maxPage, next)
        }
        return min(maxPage, page + readerPageStep)
    }

    func previousReaderPage(before page: Int) -> Int {
        if isDoublePageSpreadActive,
           let pairingProvider = epubRenderer.engine as? FixedLayoutSpreadPairingProviding,
           let previous = pairingProvider.previousFixedLayoutSpreadPage(before: page) {
            return max(0, previous)
        }
        return max(0, page - readerPageStep)
    }

    /// Keep the user's selected animation in either mode. Under 仿真 a spread turns
    /// around its centre spine; see `readerPagingAdapter`.
    var effectivePageTurnStyle: PageTurnStyle {
        settings.pageTurnStyle
    }

    /// How the paged reader's page view controller is built for this book and window.
    var readerPagingAdapter: PageViewControllerPagingAdapterDescriptor {
        PageViewControllerPagingAdapterDescriptor(
            pageTurnStyle: effectivePageTurnStyle,
            isDoublePageSpread: isDoublePageSpreadActive,
            pairsOwnSpreads: usesFixedLayoutRenderer,
            rendersSnapshots: !usesFixedLayoutRenderer
        )
    }

    private var readerPageViewIdentity: String {
        // Include the render size so a device rotation that keeps the same spread mode (e.g.
        // single-page portrait↔landscape) still recreates the paged view. Otherwise the existing
        // page views are reused with their old `layout.renderSize`, and CoreTextPageView scales the
        // stale CTFrame to the new bounds → text renders narrow. (Double-page rotation already
        // recreates because the spread mode toggles, which is why it never showed this bug.)
        Self.pageViewIdentity(pageTurnStyle: effectivePageTurnStyle, spreadMode: effectiveReaderSpreadMode,
                              size: currentReaderRenderSize, direction: bookDirection)
    }

    /// The direction too: the page view controller's spine side and page order are fixed when it is
    /// built, so 排版方向 turning a TXT book needs a new one.
    static func pageViewIdentity(pageTurnStyle: PageTurnStyle, spreadMode: ReaderSpreadMode, size: CGSize,
                                 direction: BookDirection) -> String {
        "\(pageTurnStyle.rawValue)-\(spreadMode.rawValue)-\(Int(size.width))x\(Int(size.height))-\(direction.isRTL ? "rtl" : "ltr")"
    }

    var currentReaderRenderSize: CGSize {
        readerRenderSize(forViewport: readerViewportSize)
    }

    private func readerRenderSize(forViewport viewportSize: CGSize) -> CGSize {
        guard effectiveReaderSpreadMode == .doublePage else { return viewportSize }
        return CGSize(
            width: max(1, (viewportSize.width - readerPagingAdapter.spreadGutter) / 2),
            height: max(1, viewportSize.height)
        )
    }

    var systemVerticalPadding: CGFloat {
        ReaderLayoutMetrics.minimumVerticalPadding
    }

    // ── Derived Properties ──
    var book: ReadingBook? { store.readingBook(id: bookId) }

    var isEPUB: Bool {
        book?.resolvedPipelineKind == .epub
    }

    var isTXT: Bool {
        book?.resolvedPipelineKind == .txt
    }

    var usesCoreTextEPUB: Bool {
        epubRenderer.engine != nil
    }

    var isFixedLayoutEPUB: Bool {
        isEPUB && epubRenderer.layoutMode == .prePaginated
    }

    var usesFixedLayoutRenderer: Bool {
        isEPUB && isFixedLayoutEPUB
    }

    private var usesPagedRenderer: Bool { usesCoreTextEPUB }

    private var renderedPageCount: Int {
        if let engine = epubRenderer.engine, usesCoreTextEPUB { return engine.totalPages }
        return allPages.count
    }

    /// The single TOC entry to highlight as "current". EPUB uses spine index + in-spine
    /// character offset because the TOC/nav list is not guaranteed to be 1:1 with the spine.
    var currentTOCChapterID: UUID? {
        currentTOCChapter?.id
    }

    /// The 目錄 entry narration is in, for 聽書's chapter list; the reader's while nothing is read.
    private var ttsTOCChapterID: UUID? {
        guard let spine = ttsChapterIndex else { return currentTOCChapterID }
        let offset = ttsPlaybackAnchor.flatMap { $0.spineIndex == spine ? $0.charOffset : nil } ?? 0
        return tocChapter(forSpineIndex: spine, charOffset: offset)?.id
    }

    private var currentTOCChapter: BookChapter? {
        if let engine = epubRenderer.engine, usesCoreTextEPUB {
            let position = displayedCoreTextPosition(in: engine)
            return tocChapter(
                forSpineIndex: position.spineIndex,
                charOffset: position.charOffset
            )
        }

        return chapters.first(where: { $0.index == currentChapterIndex })
            ?? (chapters.indices.contains(currentChapterIndex) ? chapters[currentChapterIndex] : nil)
    }

    /// Paragraph-review capability is published by the loading pipeline. Keeping this
    /// lookup in memory prevents settings-sheet construction from scanning every rendered
    /// attributed string (or reopening the cached chapter) during `body` evaluation.
    private var currentBookHasParagraphReviews: Bool {
        readerViewModel.hasParagraphReviews
    }

    func tocChapter(forSpineIndex spineIndex: Int, charOffset: Int) -> BookChapter? {
        ReaderTOCSelection.currentChapter(
            in: chapters,
            currentSpineIndex: spineIndex,
            currentCharOffset: charOffset
        ) { chapter in
            guard let engine = epubRenderer.engine else { return 0 }
            return tocAnchorOffset(for: chapter, engine: engine)
        }
    }

    func tocAnchorOffset(
        for chapter: BookChapter,
        engine: any PageRenderingProvider
    ) -> Int? {
        guard let fragment = chapter.fragment, !fragment.isEmpty else { return 0 }

        if let cfi = EPUBCFIResolver.parse(fragment),
           let session = activePublicationSession {
            let resolver = EPUBCFIResolver(
                spineReferences: session.opfSpineReferences,
                manifestItemsByID: session.opfManifestItemsByID
            )
            let spineIndex = resolver.resolveSpineIndex(cfi, chapters: session.chapters) ?? chapter.index
            guard let anchorOffsets = engine.chapterAnchorOffsets(forSpine: spineIndex),
                  let text = engine.chapterText(forSpine: spineIndex) else { return nil }
            return resolver.resolveCharOffset(
                cfi,
                anchorOffsets: anchorOffsets,
                contentLength: (text as NSString).length
            )
        }

        // Scroll mode lays its chapters out itself; the paged engine knows only those it paged.
        if effectiveScrollMode, let scrollEngine = epubRenderer.scrollEngine {
            return scrollEngine.anchorOffsets(forChapter: chapter.index)?[fragment]
        }
        return engine.charOffset(forSpine: chapter.index, fragment: fragment)
    }

    func tocPosition(
        for chapter: BookChapter,
        engine: (any PageRenderingProvider)?
    ) -> CoreTextReadingPosition {
        guard usesCoreTextEPUB,
              let engine,
              let fragment = chapter.fragment,
              !fragment.isEmpty
        else {
            return CoreTextReadingPosition(spineIndex: chapter.index, charOffset: 0)
        }

        var spineIndex = chapter.index
        if let cfi = EPUBCFIResolver.parse(fragment),
           let session = activePublicationSession {
            let resolver = EPUBCFIResolver(
                spineReferences: session.opfSpineReferences,
                manifestItemsByID: session.opfManifestItemsByID
            )
            spineIndex = resolver.resolveSpineIndex(cfi, chapters: session.chapters) ?? chapter.index
        }

        let charOffset = tocAnchorOffset(for: chapter, engine: engine) ?? 0
        return CoreTextReadingPosition(spineIndex: spineIndex, charOffset: charOffset)
    }

    private var tocPageOffsets: [UUID: Int] {
        guard let engine = epubRenderer.engine, usesCoreTextEPUB else { return [:] }
        var offsets: [UUID: Int] = [:]
        for chapter in chapters {
            // Resolve the entry's anchor to a char offset so sub-sections of one spine map to
            // distinct pages; fall back to the spine start when the anchor isn't laid out yet.
            let position = tocPosition(for: chapter, engine: engine)
            offsets[chapter.id] = engine.pageIndex(
                forSpine: position.spineIndex,
                charOffset: position.charOffset
            )
        }
        return offsets
    }

    private var localEPUBBookIdentifier: String? {
        guard let currentBook = book, usesCoreTextEPUB else { return nil }
        if currentBook.resolvedPipelineKind == .epub {
            return currentBook.remoteEPUBRenderIdentifier ?? store.localEPUBURL(for: currentBook).standardizedFileURL.path
        }
        if currentBook.resolvedPipelineKind == .txt {
            return currentBook.id.uuidString
        }
        return "coretext-\(currentBook.id.uuidString)"
    }

    func onlineChapterRef(for chapterIndex: Int) -> OnlineChapterRef? {
        guard let refs = book?.onlineChapters, refs.indices.contains(chapterIndex) else { return nil }
        return refs[chapterIndex]
    }

    func cachedChapterPackage(for chapterIndex: Int) -> ChapterPackage? {
        guard let currentBook = book,
              let ref = onlineChapterRef(for: chapterIndex)
        else {
            return nil
        }

        let sanitizedURL = OnlineChapterRef.sanitizeExtractedURL(ref.url)
        return dependencies.bookSourceFetcher.loadChapterPackageSync(
            bookId: currentBook.id,
            chapterIndex: chapterIndex,
            expectedSourceURL: sanitizedURL,
            expectedTOCTitle: ref.title
        ) ?? (
            sanitizedURL != ref.url
                ? dependencies.bookSourceFetcher.loadChapterPackageSync(
                    bookId: currentBook.id,
                    chapterIndex: chapterIndex,
                    expectedSourceURL: ref.url,
                    expectedTOCTitle: ref.title
                )
                : nil
        )
    }

    /// Drop queued pagination when the app leaves the foreground — except while TTS is
    /// narrating. Backgrounding used to cancel unconditionally, which killed the layout pass
    /// for the chapter TTS was about to need; because layout is otherwise only scheduled by
    /// page turns (`warmUpNext`), and a locked screen turns no pages, nothing ever rebuilt it
    /// and narration stopped dead at the chapter boundary. Listening is precisely the case
    /// where offscreen pagination still has to run.
    func cancelPendingRenderWorkUnlessNarrating() {
        guard ttsCoordinator.playbackState == .stopped else {
            ttsLog("[TTS][Reader] keeping pagination alive while narrating (phase change)")
            return
        }
        epubRenderer.engine?.cancelPendingWork(cause: .appPhaseChange)
    }

    func isChapterContentAvailable(at chapterIndex: Int) -> Bool {
        // Volume headers (作品相关 / 第N卷 …) render a divider page with no fetched content. Treat
        // them as available, otherwise the "ready but no content" path refetches them forever.
        if let refs = book?.onlineChapters,
           refs.indices.contains(chapterIndex),
           refs[chapterIndex].shouldRenderAsVolumeSeparator {
            return true
        }
        guard let package = cachedChapterPackage(for: chapterIndex) else {
            // Not cached yet is the ordinary case here; only an unusable package
            // (below) is worth a log line.
            return false
        }
        let ok = package.state == .cached && !package.content.isEmpty
        if !ok {
            AppLogger.cache("⟐ chapterCache unavailable", context: [
                "index": chapterIndex,
                "reason": "packageState",
                "state": "\(package.state)",
                "contentLen": package.content.count,
            ])
        }
        return ok
    }

    /// Raises or hides the reader chrome. Loading surfaces route their taps here so a
    /// chapter that never arrives is not a dead end: the toolbar is the only way to
    /// refresh, change source, or leave, and without it the reader had to be force-quit.
    func toggleReaderChrome() {
        // 自動閱讀's panel is chrome too, and it goes first: one tap puts it away,
        // the next one is what raises the reading menu.
        guard !consumeTapForAutoReadPanel() else { return }
        setReaderChromeVisible(!showBars)
    }

    /// The only place `showBars` is written, so the menu comes and goes on one
    /// timing however it was asked for. The reader tree carries no implicit
    /// animation for it: a write that bypasses this shows or hides the menu abruptly.
    func setReaderChromeVisible(_ visible: Bool) {
        guard showBars != visible else { return }
        withAnimation(DSAnimation.readerChrome) { showBars = visible }
    }

    /// Starting to turn the page — a swipe, a drag, a scroll — puts the menu away, in
    /// every reader and mode. A tap on a turning zone with the menu up does only this
    /// (`handleTouchAction`).
    func hideReaderChromeForPageTurn() {
        setReaderChromeVisible(false)
    }

    var currentChapterOverlayState: ReaderChapterOverlayState {
        guard book?.onlineChapters?.isEmpty == false else { return .hidden }
        return ReaderChapterPresentation.overlayState(
            isContentAvailable: readerViewModel.isChapterContentAvailable(
                at: currentChapterIndex
            ),
            loadState: readerViewModel.chapterState(for: currentChapterIndex)
        )
    }

    func progressTrace(_ message: String) {
        AppLogger.render("[ProgressTrace][ReaderView][\(bookId.uuidString)] \(message)")
    }

    var currentReaderPresentationState: ReaderPresentationState {
        ReaderPresentationState(
            location: readerSessionCoordinator?.state.location
                ?? ReaderLocation(spineIndex: currentChapterIndex, charOffset: 0),
            direction: bookDirection.isRTL ? .rtl : .ltr,
            spreadMode: effectiveReaderSpreadMode,
            viewportSize: readerViewportSize,
            appearance: ReaderAppearance(
                settings: readerRenderSettings(for: activeReaderDisplayMode),
                theme: readerTheme
            ),
            pagingStyle: ReaderPagingStyle(pageTurnStyle: settings.pageTurnStyle)
        )
    }

    /// What the window keeps the reader clear of, held like its size while the app is in the
    /// background (`obstructionsReportedInBackground`).
    func handleReaderWindowObstructions(_ obstructions: ReaderWindowObstructions) {
        guard scenePhase != .background else {
            obstructionsReportedInBackground = obstructions
            return
        }
        readerWindowObstructions = obstructions
    }

    func handleReaderViewportSizeChange(_ newSize: CGSize) {
        guard newSize.width > 1, newSize.height > 1 else { return }
        guard scenePhase != .background else {
            viewportSizeReportedInBackground = newSize
            return
        }

        let previousSize = readerViewportSize
        readerViewportSize = newSize
        // The size `load*` is given: one page, which across a double-page spread is half the
        // window — and the whole window for a fixed-layout book, which pairs its own pages.
        let targetRenderSize = readerRenderSize(forViewport: newSize)
        epubRenderer.notifyViewportSize(usesFixedLayoutRenderer ? newSize : targetRenderSize)
        readerSessionCoordinator?.send(.updateViewport(newSize))
        readerSessionCoordinator?.send(.updateSpreadMode(effectiveReaderSpreadMode))

        let sizeChanged =
            abs(newSize.width - previousSize.width) > 0.5 ||
            abs(newSize.height - previousSize.height) > 0.5
        guard sizeChanged else { return }

        guard let engine = epubRenderer.engine, engine.renderSize != .zero else {
            if epubRenderer.scrollEngine != nil {
                submitReaderRefresh(
                    intent: .layout,
                    viewportSize: targetRenderSize
                )
            }
            return
        }

        if submittedLayoutSize.needsLayout(toFit: targetRenderSize, engineRenderSize: engine.renderSize) {
            submitReaderRefresh(
                intent: .layout,
                viewportSize: targetRenderSize
            )
        }
    }

    func ensureReaderNavigator(initialPosition: CoreTextReadingPosition) {
        if readerSessionCoordinator == nil {
            var state = currentReaderPresentationState
            state.location = ReaderLocation(initialPosition, source: .restored)
            let navigator = ReaderNavigator(
                initialState: state,
                positionStore: dependencies.readingPositionStore,
                bookId: book?.id.uuidString ?? bookId.uuidString
            )
            readerSessionCoordinator = ReaderSessionCoordinator(navigator: navigator)
            // One book per session coordinator, so this is the per-book reset point.
            // Positions from the previous book share no coordinate space with this
            // one; carrying `lastCommitted` across would report an anomaly at every
            // book open.
            ReaderPositionSentry.shared.beginBook(label: book?.title ?? bookId.uuidString)
            return
        }
        readerSessionCoordinator?.send(.updateAppearance(currentReaderPresentationState.appearance))
        readerSessionCoordinator?.send(.updateViewport(readerViewportSize))
        readerSessionCoordinator?.send(.updateDirection(bookDirection.isRTL ? .rtl : .ltr))
        readerSessionCoordinator?.send(.updatePagingStyle(ReaderPagingStyle(pageTurnStyle: settings.pageTurnStyle)))
        readerSessionCoordinator?.send(.updateSpreadMode(effectiveReaderSpreadMode))
    }

    func moveReaderSession(
        to position: CoreTextReadingPosition,
        source: ReaderLocation.Source,
        pageIndex: Int? = nil,
        totalPages: Int? = nil,
        isEstimated: Bool = false,
        shouldPersist: Bool = true
    ) {
        guard ReaderProgressSyncPolicy.canPublishIndexPosition(
            isTXT: book?.resolvedPipelineKind == .txt, indexReady: txtIndexReady
        ) else { return }
        ensureReaderNavigator(initialPosition: position)
        passingChapter.clear()
        epubRenderer.engine?.updateReadingPosition(position)
        recordReadingStatsPosition(position, source: source)
        declarePositionIntent(for: source, target: position)
        switch source {
        case .settledPage:
            readerSessionCoordinator?.send(.settlePage(
                position: position,
                pageIndex: pageIndex,
                totalPages: totalPages,
                persist: shouldPersist
            ))
        case .scrollCommit:
            readerSessionCoordinator?.send(.scrollCommit(position: position))
        case .internalLink:
            readerSessionCoordinator?.send(.internalLinkResolved(
                position: position,
                pageIndex: pageIndex,
                totalPages: totalPages
            ))
        case .jump:
            readerSessionCoordinator?.send(.jumpToPosition(
                position: position,
                pageIndex: pageIndex,
                totalPages: totalPages,
                isEstimated: isEstimated
            ))
        case .modeSwitch:
            readerSessionCoordinator?.send(.switchMode(position: position))
        case .restored:
            readerSessionCoordinator?.navigator.restore(
                to: position,
                pageIndex: pageIndex,
                totalPages: totalPages,
                isEstimated: isEstimated
            )
        case .placeholder:
            readerSessionCoordinator?.send(.jumpToPosition(
                position: position,
                pageIndex: pageIndex,
                totalPages: totalPages,
                isEstimated: true
            ))
        }
    }

    /// Tells `ReaderPositionSentry` that this move was asked for, so its
    /// unexplained-jump guard does not flag a legitimate destination.
    ///
    /// Hooked here because `moveReaderSession` is already the single funnel every
    /// deliberate move passes through — TOC taps, internal links, restore, TTS
    /// alignment and mode switches all arrive as a `ReaderLocation.Source`. Declaring
    /// at each of those call sites instead would leave the next one added silently
    /// unguarded.
    ///
    /// `settledPage` and `scrollCommit` are excluded deliberately: they report where
    /// the reader *ended up*, they do not ask it to go anywhere. Treating them as
    /// intent would vouch for exactly the jumps this is meant to catch.
    private func declarePositionIntent(for source: ReaderLocation.Source, target: CoreTextReadingPosition) {
        let intent: ReaderPositionSentry.JumpIntent
        switch source {
        case .settledPage, .scrollCommit:
            return
        case .restored:
            intent = .openRestore
        case .jump, .placeholder:
            intent = .tocJump
        case .internalLink:
            intent = .contentLink
        case .modeSwitch:
            intent = .userSeek
        }
        ReaderPositionSentry.shared.declareIntent(intent, target: target)
    }

    func setCoreTextExternalTarget(_ position: CoreTextReadingPosition) {
        epubRenderer.engine?.updateReadingPosition(position)
        readerSessionCoordinator?.setExternalTarget(position)
        coreTextExternalTargetVersion &+= 1
    }

    func clearCoreTextExternalTarget() {
        readerSessionCoordinator?.send(.clearExternalTarget)
        coreTextExternalTargetVersion &+= 1
    }

    func applyReaderEffects(
        _ effects: [ReaderEffect],
        engine: any PageRenderingProvider
    ) {
        for effect in effects {
            switch effect {
            case let .warmUpNext(currentGlobalPage):
                engine.warmUpNext(currentGlobalPage: currentGlobalPage)
            default:
                break
            }
        }
    }

    func coreTextPositionIfLayoutReady(
        engine: any PageRenderingProvider,
        page: Int
    ) -> (spineIndex: Int, charOffset: Int)? {
        let (spineIndex, charOffset) = engine.charOffset(forPage: page)
        guard engine.chapterPagination(forSpine: spineIndex, charOffset: charOffset) != nil else {
            return nil
        }
        return (spineIndex, charOffset)
    }

    func scheduleCoreTextPageChanged(
        _ newPage: Int,
        engine: any PageRenderingProvider,
        visiblePosition: CoreTextReadingPosition? = nil
    ) {
        DispatchQueue.main.async {
            // Every settled page, turned by hand, by 朗讀 or by 自動翻頁: timed, so a stall
            // during one names it.
            SourcePerfTrace.span("reader.page.changed", "page=\(newPage)", thresholdMs: 5) {
                handleCoreTextPageChanged(newPage, engine: engine, visiblePosition: visiblePosition)
            }
        }
    }

    func handleCoreTextPageChanged(
        _ newPage: Int,
        engine: any PageRenderingProvider,
        visiblePosition: CoreTextReadingPosition? = nil
    ) {
        guard ReaderProgressSyncPolicy.canPublishIndexPosition(
            isTXT: book?.resolvedPipelineKind == .txt, indexReady: txtIndexReady
        ) else { return }
        // A page number alone is display output. Read back into a chapter, it named
        // whichever chapter the page estimates put there by the time this ran — two
        // main-queue hops after it was taken, with a chapter landing in between — and
        // this moved the reader there: 目錄 to 第31章, then 第112章 (回饋中心 #140). Every
        // page the reader can settle on comes with its position.
        guard let settledPosition = visiblePosition else {
            progressTrace("onPageChanged page=\(newPage) noPosition — the reading position stays")
            return
        }
        let newChapter = settledPosition.spineIndex
        let chapterChanged = newChapter != currentChapterIndex

        currentChapterIndex = newChapter
        // The page that holds the session's position is where the reader already is: laid
        // out again (a theme, a font, a chapter loading), not turned to. The position stays
        // the one held, not this page's start, and is not saved as a page read to: an
        // unread TXT went to the other devices stamped with this device's index (FB-296).
        let staysOnPage = readerSessionCoordinator.map { coordinator in
            let held = coordinator.state.location.coreTextPosition
            return engine.pageIndex(forSpine: held.spineIndex, charOffset: held.charOffset) == newPage
        } ?? false
        if !staysOnPage {
            moveReaderSession(
                to: settledPosition,
                source: .settledPage,
                pageIndex: newPage,
                totalPages: engine.totalPages,
                shouldPersist: false
            )
        }
        // The executor showing the saved position delivers the restore. Left owed, a later
        // run of it (`applyInitialProgressIfNeeded`) took the reader back there over every
        // turn made since (feedback #112). It settles once this page change is handled, so
        // this settle is still not persisted: it would store the page's start over the saved
        // offset.
        let deliveredRestore = savedCoreTextRestoreTarget.flatMap { target in
            openingRestore.pageSettled(newPage, pageIndex: { engine.pageIndex(for: $0) })
                ? CoreTextReadingPosition(spineIndex: target.chapterIndex, charOffset: target.charOffset,
                                          translationOffset: target.translationOffset)
                : nil
        }
        defer {
            if let deliveredRestore {
                progressTrace("restore shown page=\(newPage)")
                settleCoreTextRestore(at: deliveredRestore, page: newPage, engine: engine)
            }
        }

        progressTrace("onPageChanged page=\(newPage) chapter=\(currentChapterIndex) visiblePosition=\(String(describing: visiblePosition))")

        if chapterChanged {
            let entryState = readerViewModel.chapterState(for: newChapter)
            let entryContentAvailable = isChapterContentAvailable(at: newChapter)
            let entryAction = ReaderChapterPresentation.entryRefreshAction(
                chapterIndex: newChapter,
                usesCoreText: usesCoreTextEPUB,
                loadState: entryState,
                isContentAvailable: entryContentAvailable,
                isLayoutAvailable: engine.chapterPagination(forSpine: newChapter, charOffset: 0) != nil
            )
            ensureChapterReady(chapterIndex: newChapter)
            // Entering a chapter whose state was already `.ready` publishes no transition, so
            // the state/cache mismatch check in `applyChapterRefreshAction` never runs for it.
            if entryState == .ready, !entryContentAvailable {
                recoverInconsistentChapterOnce(newChapter)
            }
            if case .notifyChapterDataChanged = entryAction {
                submitChapterContentRefresh(chapterIndex: newChapter, update: .available)
            }
            // Switch the authored background soundtrack to the new chapter's (or stop it if none).
            if let session = activePublicationSession {
                Task { await backgroundAudioCoordinator.update(session: session, chapterIndex: newChapter) }
            }
            // Keep BOTH neighbors paginated, not just forward ones. Previously only
            // chapters ahead stayed warm, so turning back (or a nearby TOC jump) hit a
            // cold chapter and stalled on on-demand pagination — the "laggy" feel.
            //
            // Neighbour pagination is the heaviest work an open triggers, and this
            // runs while the card transition is still in flight — its layer updates
            // land in the transition's own render pass and drop frames. Waiting for
            // the transition to commit costs nothing visible: the first page comes
            // from `applyInitialProgressIfNeeded`, which deliberately does not wait.
            // The gate is open (returns instantly) for every later page turn.
            if let engine = epubRenderer.engine, usesCoreTextEPUB {
                let navigator = readerNavigator
                for neighbor in [newChapter - 1, newChapter + 1]
                where spineChapters.indices.contains(neighbor) && isChapterContentAvailable(at: neighbor) {
                    Task { @MainActor in
                        let waitStart = ProcessInfo.processInfo.systemUptime
                        let waited = await navigator?.awaitOpeningTransitionEnd() ?? false
                        // Threshold 0 so this line appears even when the gate
                        // was already open: absent output would otherwise be
                        // ambiguous between "never reached here" and "did not
                        // need to wait", which are very different diagnoses.
                        SourcePerfTrace.record(
                            "reader.open.deferredPreload",
                            "spine=\(neighbor) waited=\(waited)",
                            since: waitStart,
                            thresholdMs: 0
                        )
                        await engine.preloadChapter(at: neighbor)
                    }
                }
            }
        }

        // The page that shows the saved position is where the reader was put, not a page
        // turned to. A TXT is past `isRestoringPosition` by now, and this saved the page's
        // start over the offset: a book opened and closed unread went to the other devices
        // as read here (FB-296).
        guard deliveredRestore == nil else {
            progressTrace("onPageChanged skipPersist page=\(newPage) reason=restoreDelivered")
            return
        }

        guard ReaderProgressSyncPolicy.shouldPersistOnPageChanged(
            isCoreTextReady: epubRenderer.isCoreTextReady,
            totalPages: engine.totalPages,
            isRestoringPosition: isRestoringPosition
        ) else {
            progressTrace(
                "onPageChanged skipPersist page=\(newPage) ready=\(epubRenderer.isCoreTextReady) totalPages=\(engine.totalPages) restoring=\(isRestoringPosition)"
            )
            return
        }

        guard coreTextPositionIfLayoutReady(engine: engine, page: newPage) != nil else {
            progressTrace("onPageChanged skipPersist page=\(newPage) reason=layoutNotReady")
            return
        }

        epubRenderer.updateCurrentPosition(globalPage: newPage, engine: engine)

        guard !staysOnPage else {
            progressTrace("onPageChanged skipPersist page=\(newPage) reason=samePage")
            return
        }
        readerSessionCoordinator?.send(.settlePage(
            position: settledPosition,
            pageIndex: newPage,
            totalPages: engine.totalPages,
            persist: true
        ))
    }

    /// EPUB font asset directory (Documents/{uuid}_epub_assets/).
    var epubAssetsURL: URL? {
        guard let b = book, b.isLegacyParsedEPUB else { return nil }
        let assetsDir = b.contentFilename.replacingOccurrences(
            of: "_epub.json", with: "_epub_assets")
        let docsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = docsDir.appendingPathComponent(assetsDir)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Base URL for the current chapter: assets root + chapter subdirectory (for resolving relative font paths in CSS).
    var epubBaseURL: URL? {
        guard let assetsURL = epubAssetsURL else { return nil }
        if isEPUB {
            guard chapters.indices.contains(currentChapterIndex) else { return assetsURL }
            let href = chapters[currentChapterIndex].href
            guard !href.isEmpty, href != "synthetic_cover" else { return assetsURL }
            let hrefDir = (href as NSString).deletingLastPathComponent
            return hrefDir.isEmpty ? assetsURL : assetsURL.appendingPathComponent(hrefDir)
        }
        guard chapters.indices.contains(currentPage) else { return assetsURL }
        let href = chapters[currentPage].href
        guard !href.isEmpty, href != "synthetic_cover" else { return assetsURL }
        let hrefDir = (href as NSString).deletingLastPathComponent
        return hrefDir.isEmpty ? assetsURL : assetsURL.appendingPathComponent(hrefDir)
    }

    var currentChapterTitle: String {
        if usesCoreTextEPUB {
            if let chapter = currentTOCChapter {
                return chapter.title
            }
            return book?.title ?? ""
        }
        guard !allPages.isEmpty else { return "" }
        return allPages[min(currentPage, allPages.count - 1)].chapterTitle
    }

    /// Everything a screen-fixed bar shows, for one set of clock readings.
    ///
    /// Takes the clock rather than reading it so `ReaderPageBarsLayer` — which owns
    /// the ticking model — can build this from the value it is redrawing for, without
    /// the reader having to observe the clock to stay in step.
    func readerOverlayContentSnapshot(
        clock: ReaderOverlayClockSnapshot
    ) -> ReaderOverlayContentSnapshot {
        let now = clock.now
        let readingMetrics = readingStatsTracker?.currentMetrics(at: now) ?? (elapsed: 0, charactersRead: 0)
        // A spread's one pair of bars describes its later page, the same way that
        // page's own bars would (`spreadBarsGlobalPage`).
        if let spreadPage = spreadBarsGlobalPage,
           let content = pageBarsContent(forGlobalPage: spreadPage) {
            return ReaderOverlayContentSnapshot(
                bookTitle: book?.title ?? snapshotBook?.title ?? "",
                chapterTitle: content.chapterTitle,
                chapterPage: content.chapterPage,
                chapterPageCount: content.chapterPageCount,
                pageScope: .resolve(chapterPage: content.chapterPage, isScrolling: effectiveScrollMode),
                totalProgress: content.totalProgress,
                now: now,
                batteryLevel: clock.batteryLevel,
                isCharging: clock.isCharging,
                readingDuration: readingMetrics.elapsed,
                estimatedRemainingTime: content.estimatedRemainingTime
            )
        }
        // Read only here: a view that reads it is redrawn each time a chapter passes, and the
        // reader's own body must not be.
        let passing = effectiveScrollMode ? passingChapter.position : nil
        let chapterTitle = passing.flatMap {
            tocChapter(forSpineIndex: $0.spineIndex, charOffset: $0.charOffset)?.title
        } ?? currentChapterTitle
        let pageMetrics = readerOverlayPageMetrics(passing: passing)
        let paceMetrics = readingStatsTracker?.currentPaceMetrics(at: now) ?? (elapsed: 0, contentUnitsRead: 0)
        let estimatedRemainingTime = ReaderRemainingTimeEstimator.estimate(
            elapsed: paceMetrics.elapsed,
            contentUnitsRead: paceMetrics.contentUnitsRead,
            remainingContentUnits: readerOverlayRemainingContentUnits(passing: passing)
        )

        return ReaderOverlayContentSnapshot(
            bookTitle: book?.title ?? snapshotBook?.title ?? "",
            chapterTitle: chapterTitle.converted(to: settings.textConversion),
            chapterPage: pageMetrics.chapterPage,
            chapterPageCount: pageMetrics.chapterPageCount,
            pageScope: .resolve(chapterPage: pageMetrics.chapterPage, isScrolling: effectiveScrollMode),
            totalProgress: pageMetrics.totalProgress,
            now: now,
            batteryLevel: clock.batteryLevel,
            isCharging: clock.isCharging,
            readingDuration: readingMetrics.elapsed,
            estimatedRemainingTime: estimatedRemainingTime
        )
    }

    /// Which of the bar layout's two field sets is on screen now.
    private var readerOverlayPageScope: ReaderOverlayPageScope {
        .resolve(chapterPage: readerOverlayPageMetrics().chapterPage, isScrolling: effectiveScrollMode)
    }

    /// - Parameter passing: described instead of the displayed position (`ReaderPassingChapter`).
    private func readerOverlayPageMetrics(passing: CoreTextReadingPosition? = nil) -> (
        chapterPage: Int,
        chapterPageCount: Int,
        totalProgress: Double
    ) {
        if let spreadPage = spreadBarsGlobalPage,
           let content = pageBarsContent(forGlobalPage: spreadPage) {
            return (content.chapterPage, content.chapterPageCount, content.totalProgress)
        }
        if let engine = epubRenderer.engine, usesCoreTextEPUB, engine.totalPages > 0 {
            let position = barsPosition(passing: passing, in: engine)
            let pagination = chapterPagination(at: position, in: engine)
            let chapterPageCount = pagination?.displayPageCount ?? 0
            let chapterPage = pagination.map { $0.localPageIndex + 1 } ?? 0
            return (
                chapterPage,
                chapterPageCount,
                engine.totalProgress(
                    forSpine: position.spineIndex,
                    charOffset: position.charOffset
                )
            )
        }

        guard !allPages.isEmpty else { return (0, 0, 0) }
        let pageIndex = max(0, min(currentPage, allPages.count - 1))
        let page = allPages[pageIndex]
        return (
            page.pageInChapter + 1,
            readerOverlayLegacyContentIndex.chapterPageCount(for: page.chapterIndex),
            Double(pageIndex) / Double(max(allPages.count - 1, 1))
        )
    }

    private func readerOverlayRemainingContentUnits(passing: CoreTextReadingPosition?) -> Int? {
        if let engine = epubRenderer.engine, usesCoreTextEPUB {
            let position = barsPosition(passing: passing, in: engine)
            return readerContentMetrics(
                for: CoreTextReadingPosition(
                    spineIndex: position.spineIndex,
                    charOffset: position.charOffset
                ),
                engine: engine
            )?.remainingUnitCount
        }

        guard book?.isOnline != true, !allPages.isEmpty else { return nil }
        let currentIndex = max(0, min(currentPage, allPages.count - 1))
        return readerOverlayLegacyContentIndex.remainingUnitCount(forPageAt: currentIndex)
    }

    /// The position the reader is showing, in either mode: what the bars, the
    /// menu, the TOC's current chapter and a bookmark all describe. Scroll mode does
    /// not move `currentPage` (it stays on the page the book opened at), so its
    /// position is the session's, as each settled scroll commits it. Only the bars run
    /// ahead of it, while the text moves into another chapter (`ReaderPassingChapter`).
    func displayedCoreTextPosition(
        in engine: any PagedReaderEngine
    ) -> (spineIndex: Int, charOffset: Int) {
        let position = ReaderDisplayedPosition.resolve(
            engine: engine, currentPage: currentPage, isScrolling: effectiveScrollMode,
            sessionLocation: readerSessionCoordinator?.state.location
        )
        return (position.spineIndex, position.charOffset)
    }

    private func barsPosition(
        passing: CoreTextReadingPosition?, in engine: any PagedReaderEngine
    ) -> (spineIndex: Int, charOffset: Int) {
        guard let passing else { return displayedCoreTextPosition(in: engine) }
        return (passing.spineIndex, passing.charOffset)
    }

    /// The displayed position's page within its chapter. Scroll mode has no pages:
    /// one visible band between the bars counts as one (the user's choice,
    /// 2026-09-23), measured on the scroll view.
    func displayedChapterPagination(in engine: any PagedReaderEngine) -> ChapterPagination? {
        chapterPagination(at: displayedCoreTextPosition(in: engine), in: engine)
    }

    private func chapterPagination(
        at position: (spineIndex: Int, charOffset: Int), in engine: any PagedReaderEngine
    ) -> ChapterPagination? {
        if effectiveScrollMode {
            return autoScrollHandle.screenPagination?(position.spineIndex)
        }
        return engine.chapterPagination(forSpine: position.spineIndex, charOffset: position.charOffset)
    }

    var canGoPrevChapter: Bool { currentChapterIndex > 0 }
    var canGoNextChapter: Bool { currentChapterIndex < spineChapters.count - 1 }

    /// Footer intrinsic height (points), excluding safe area bottom.
    let footerOverlayHeight: CGFloat = ReaderLayoutMetrics.footerHeight

    /// 一頁一個書籤：目前這一頁在章節內的字元範圍。頂部書籤鈕、觸控區動作、
    /// 翻頁模式的下拉手勢全部以它為準，所以三者永遠談的是同一個書籤。
    var currentPageBookmarkRange: ReaderPageBookmarkRange? {
        if let engine = epubRenderer.engine, usesCoreTextEPUB {
            let displayed = displayedCoreTextPosition(in: engine)
            return ReaderPageBookmarkRange.page(
                startingAt: CoreTextReadingPosition(
                    spineIndex: displayed.spineIndex, charOffset: displayed.charOffset),
                in: engine
            )
        }
        if !allPages.isEmpty {
            let index = min(currentPage, allPages.count - 1)
            let page = allPages[index]
            // 舊的 allPages 路徑沒有字元位移，頁在章內的序號就是它的位置。
            // 同一章的頁在 allPages 裡是連續的，所以章首頁減一下就是章內頁號。
            let localPage = index - (findChapterFirstPage(page.chapterIndex) ?? index)
            return ReaderPageBookmarkRange(
                spineIndex: page.chapterIndex, startOffset: localPage, endOffset: localPage + 1)
        }
        guard chapters.indices.contains(currentChapterIndex) else { return nil }
        return ReaderPageBookmarkRange(spineIndex: currentChapterIndex, startOffset: 0, endOffset: 1)
    }

    /// Whether the current page has a bookmark.
    var isCurrentPageBookmarked: Bool {
        guard let range = currentPageBookmarkRange else { return false }
        return store.isPageBookmarked(bookId: bookId, range: range)
    }

    /// 加書籤／移除書籤：頂部書籤鈕、觸控區動作與下拉手勢共用這一條路徑，
    /// 成功後的提示也只在這裡發。
    /// - Returns: `true` 加入、`false` 移除；沒有可用的頁面範圍、什麼都沒做時是 `nil`。
    @discardableResult
    func toggleCurrentPageBookmark() -> Bool? {
        guard let range = currentPageBookmarkRange else { return nil }
        let added = store.togglePageBookmark(
            bookId: bookId,
            chapterIndex: range.spineIndex,
            chapterTitle: chapterTitle(forSpineIndex: range.spineIndex),
            range: range,
            excerpt: currentPageBookmarkExcerpt
        )
        let toast = ReaderBookmarkToast(isAdded: added)
        withAnimation(accessibilityReduceMotion ? nil : DSAnimation.fast) {
            bookmarkToast = toast
        }
        UIAccessibility.post(notification: .announcement, argument: localized(toast.titleKey))
        return added
    }

    /// The title a spine item reads under: the 目錄 entry it starts in. An EPUB's spine index
    /// does not index `chapters`, which is its TOC; a spine item before the first entry (a
    /// cover) takes its own title.
    func chapterTitle(forSpineIndex chapterIndex: Int) -> String {
        if usesCoreTextEPUB,
           let chapter = tocChapter(forSpineIndex: chapterIndex, charOffset: 0) {
            return chapter.title
        }
        if spineChapters.indices.contains(chapterIndex) {
            return spineChapters[chapterIndex].title
        }
        if let page = allPages.first(where: { $0.chapterIndex == chapterIndex }) {
            return page.chapterTitle
        }
        return currentChapterTitle
    }

    /// Current page excerpt (first 30 characters).
    var currentPageExcerpt: String {
        if let engine = epubRenderer.engine, usesCoreTextEPUB {
            if effectiveScrollMode {
                let position = displayedCoreTextPosition(in: engine)
                return ReaderDisplayedPosition.excerpt(
                    in: epubRenderer.scrollEngine?.chapterText(forSpine: position.spineIndex) ?? "",
                    charOffset: position.charOffset
                )
            }
            return String(engine.plainText(forPage: currentPage).prefix(30))
        }
        guard !allPages.isEmpty else { return "" }
        let content = allPages[min(currentPage, allPages.count - 1)].content
        return String(content.prefix(30))
    }

    /// 書籤卡片上的摘錄。比 `currentPageExcerpt` 長，因為卡片留了兩行給它；
    /// 30 字只填得滿一行，第二行會空著。
    var currentPageBookmarkExcerpt: String {
        if let engine = epubRenderer.engine, usesCoreTextEPUB {
            if effectiveScrollMode {
                let position = displayedCoreTextPosition(in: engine)
                return ReaderDisplayedPosition.excerpt(
                    in: epubRenderer.scrollEngine?.chapterText(forSpine: position.spineIndex) ?? "",
                    charOffset: position.charOffset,
                    maxLength: Bookmark.pageExcerptLength
                )
            }
            return String(engine.plainText(forPage: currentPage).prefix(Bookmark.pageExcerptLength))
        }
        guard !allPages.isEmpty else { return "" }
        let content = allPages[min(currentPage, allPages.count - 1)].content
        return String(content.prefix(Bookmark.pageExcerptLength))
    }

    /// Highlights of another converted text version mark other words here, and are not drawn.
    var coreTextTextAnnotations: [CoreTextTextAnnotation] {
        (book?.bookmarks ?? []).indexingReadText(of: bookId).compactMap(\.coreTextTextAnnotation)
    }

    func syncCoreTextTextAnnotations() {
        let annotations = coreTextTextAnnotations
        epubRenderer.engine?.setTextAnnotations(annotations)
        epubRenderer.scrollEngine?.textAnnotations = annotations
    }

    func addUnderlineBookmark(_ request: CoreTextUnderlineSelectionRequest) {
        let position = request.position
        guard spineChapters.indices.contains(position.spineIndex) else { return }
        if request.removesExistingUnderline {
            store.removeTextAnnotation(
                bookId: bookId,
                position: position,
                length: request.length,
                style: request.style,
                color: request.color
            )
            syncCoreTextTextAnnotations()
            return
        }
        store.addTextAnnotation(
            bookId: bookId,
            chapterIndex: position.spineIndex,
            chapterTitle: chapterTitle(forSpineIndex: position.spineIndex),
            position: position,
            length: request.length,
            excerpt: request.excerpt.isEmpty ? currentPageExcerpt : String(request.excerpt.prefix(80)),
            style: request.style,
            color: request.color
        )
        syncCoreTextTextAnnotations()
    }

    /// Where the reader is in the whole book, 0…1.
    var totalProgressFraction: Double {
        if usesCoreTextEPUB, let engine = epubRenderer.engine {
            let (spine, offset) = displayedCoreTextPosition(in: engine)
            return engine.totalProgress(forSpine: spine, charOffset: offset)
        }
        guard !allPages.isEmpty else { return 0 }
        return Double(currentPage) / Double(max(allPages.count - 1, 1))
    }

    /// This chapter's page and its page count, or nil while there is none to show — an
    /// online chapter still loading, or a chapter not paginated yet.
    var chapterPagePosition: (page: Int, count: Int)? {
        if book?.isOnline == true && readerViewModel.chapterState(for: currentChapterIndex) == .loading {
            return nil
        }
        if let engine = epubRenderer.engine, usesCoreTextEPUB {
            guard let pagination = displayedChapterPagination(in: engine) else { return nil }
            return (pagination.localPageIndex + 1, pagination.displayPageCount)
        }
        guard !allPages.isEmpty else { return nil }
        let page = allPages[min(currentPage, allPages.count - 1)]
        let total = allPages.filter { $0.chapterIndex == page.chapterIndex }.count
        return (page.pageInChapter + 1, total)
    }

    /// The line under the bottom bar's slider: 「12 / 28 頁 · 全書 6%」.
    var readerProgressText: String {
        guard let position = chapterPagePosition else { return "" }
        return String(
            format: localized("%d / %d 頁 · 全書 %d%%"),
            position.page, position.count, Int((totalProgressFraction * 100).rounded(.down))
        )
    }

    /// Current page text (for TTS).
    var currentPageText: String {
        if let engine = epubRenderer.engine, usesCoreTextEPUB {
            return engine.plainText(forPage: currentPage)
        }
        guard !allPages.isEmpty else { return "" }
        return allPages[min(currentPage, allPages.count - 1)].content
    }

    /// The words to wash, plus where the reader expects to find them.
    ///
    /// Media overlays carry no narration mapping — their text comes from the SMIL clip, not
    /// from a narration unit — so they supply the words alone and the render paths search
    /// for them exactly as they always have.
    ///
    /// 全書搜尋's hit shares the slot and gives way to anything playing: the wash follows
    /// what is being read aloud.
    var activePlaybackHighlight: ReaderPlaybackHighlight? {
        if mediaOverlayCoordinator.playbackState != .stopped {
            return ReaderPlaybackHighlight(text: currentMediaOverlayHighlightText())
        }
        guard ttsCoordinator.playbackState != .stopped else { return searchHitHighlight }
        return ReaderPlaybackHighlight(
            text: ttsCoordinator.currentSegmentText,
            expectedChapterOffset: expectedPlaybackChapterOffset(),
            chapterIndex: ttsChapterIndex
        )
    }

    /// Chapter offset of the segment now being spoken, or `nil` when the narration unit
    /// carried no mapping back to the laid-out chapter.
    func expectedPlaybackChapterOffset() -> Int? {
        guard let offsets = ttsNarrationOffsets,
              let narrationRange = ttsCoordinator.currentSegmentNarrationRange
        else { return nil }
        return offsets.sourceOffset(forNarrationOffset: narrationRange.location)
    }

    var activeTTSChapterTitle: String {
        let title = ttsChapterIndex.map { chapterTitle(forSpineIndex: $0) } ?? currentChapterTitle
        return title.converted(to: settings.textConversion)
    }

    /// The book's title, or for a book without one the title of the chapter being started:
    /// the start passes it before it commits that chapter as the one being read.
    func ttsNowPlayingBookTitle(chapterTitle: String) -> String {
        let title = book?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? chapterTitle : title
    }

    var ttsNowPlayingAuthor: String {
        book?.author.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    func ttsNowPlayingArtwork(bookTitle: String) -> UIImage? {
        if let coverPath = book?.coverImagePath,
           let image = loadTOCStyleCoverImage(filename: coverPath) {
            return image
        }
        return makeTOCStyleTitleCardArtwork(title: bookTitle)
    }

    func loadTOCStyleCoverImage(filename: String) -> UIImage? {
        BookCoverLoader.localImage(filename: filename)
    }

    func makeTOCStyleTitleCardArtwork(title: String) -> UIImage? {
        let size = CGSize(width: 512, height: 768)
        let format = UIGraphicsImageRendererFormat()
        format.scale = readerDisplayScale

        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let displayTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return renderer.image { context in
            UIColor.secondarySystemBackground.setFill()
            context.fill(CGRect(origin: .zero, size: size))

            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .left
            paragraph.lineBreakMode = .byTruncatingTail

            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 44, weight: .medium),
                .foregroundColor: UIColor.secondaryLabel,
                .paragraphStyle: paragraph
            ]
            let rect = CGRect(x: 56, y: 64, width: size.width - 112, height: size.height - 128)
            let titleString = displayTitle.isEmpty ? "閱讀" : displayTitle
            (titleString as NSString).draw(
                with: rect,
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: attributes,
                context: nil
            )
        }
    }

    // ── Body ──
    /// Drops what this reader installed on its own objects once it has left for good (see
    /// `ReaderTeardownProbe`); until then each callback's capture of the view keeps the whole
    /// reader alive. Narration still running is handed to `NowPlayingHub`, which keeps it —
    /// and through its callbacks this reader's state — until it stops.
    ///
    /// Captures the objects, never `self`.
    private var readerTeardownProbe: ReaderTeardownProbe {
        let tts = ttsCoordinator
        let autoReader = autoReader
        let volumeHandler = volumeHandler
        let pageBars = pageBarsController
        let renderer = epubRenderer
        let readerBookID = bookId
        let viewModel = readerViewModel
        return ReaderTeardownProbe {
            viewModel.readerClosed()
            volumeHandler.onPageTurn = nil
            autoReader.usesContinuousScroll = { false }
            autoReader.onAdvancePage = nil
            autoReader.onScrollByFraction = nil
            autoReader.onProgressChanged = nil
            pageBars.releaseContent()
            renderer.pageBarsProvider = nil
            // The library's reading setup again, without this book's own.
            GlobalSettings.shared.clearBookReadingOverride(bookID: readerBookID)
            // The reader is gone for good: stop laying out its chapters. `onDisappear` cannot
            // (a covered reader comes back), and the engine's deinit never runs while a
            // preload task holds it. Two closed readers of one 857,793-character chapter kept
            // laying it out side by side until MetricKit's CPU limit (Crashlytics 7d6c4b95).
            // Narration held past the reader still pages through this engine, so it keeps it.
            if tts.playbackState == .stopped {
                renderer.engine?.cancelPendingWork(cause: .readerTeardown)
            }
            NowPlayingHub.shared.holdNarrationPastReader(tts)
        }
    }

    var body: some View {
        ReaderNavigationContainer {
            buildBody()
                .navigationBarBackButtonHidden(true)
                .toolbar { modernToolbarContent }
                .toolbar(showBars ? .visible : .hidden, for: .navigationBar)
                .readerTopBarBackground(readerColorScheme)
        }
        // What this reader's capsule cover opens, over this reader: another book's narration
        // reopens that book, whose reader takes the narration over (`ReaderView.init`); an
        // audiobook opens its player. Closing it comes back here. Not the app root's to present:
        // this reader may be presented full screen, and presenting from the root closed it.
        // Outside the reader's own NavigationStack, not on its root: iOS 26.4.x builds a cover on
        // a stack's root again whenever anything is presented over it (the player's 目錄 or 定時,
        // here; #51).
        .fullScreenCover(item: $artworkDestination) { destination in
            NowPlayingArtworkDestinationView(destination: destination)
                .environmentObject(store)
                // Modal, of its own. This reader's navigator and parent stack are not its:
                // closing a reader through them would close this reader instead.
                .environment(\.readerNavigator, nil)
                .environment(\.readerUsesParentNavigationStack, false)
        }
        .tint(readerTheme.textColor)
        // Here, outside the reader's own NavigationStack, so it sees the window and not the
        // content area under the navigation bar. See `reportsReaderViewport`.
        .reportsReaderViewport { handleReaderViewportSizeChange($0) }
        // Also keeps `readerWindow` pointed at the reader's window.
        .reportsReaderWindowObstructions(
            in: readerWindow,
            statusBarShownWhileReading: settings.readerShowsStatusBar
        ) { handleReaderWindowObstructions($0) }
        .task {
            guard readerSessionCoordinator == nil else { return }
            let fallback = CoreTextReadingPosition(spineIndex: 0, charOffset: 0)
            ensureReaderNavigator(initialPosition: fallback)
            let restored = await readerSessionCoordinator?.restore()
            if let restored {
                currentChapterIndex = restored.spineIndex
                scrollVisibleChapter = restored.spineIndex
                pendingScrollJumpTarget = restored.coreTextPosition
            }
            isRestoringPosition = false
        }
        .task(id: book?.coverImagePath) {
            // Toolbar chrome, not first-page content — and the toolbar is hidden
            // for the whole opening transition. Decoding the cover here used to
            // commit an image upload straight into the transition's render pass.
            await readerNavigator?.awaitOpeningTransitionEnd()
            loadModernCoverImage()
        }
    }

    /// The loading spinner stays up either because there is genuinely nothing to
    /// show yet, or because the opening card animation started on that spinner
    /// and swapping the real page in now would land the whole first layout in
    /// the animation's render pass. See `isHoldingContentForOpeningTransition`.
    private var showsLoadingChrome: Bool {
        // 「無法開啟書籍」 replaces the spinner: a TXT that failed to open has no chapters.
        (chapters.isEmpty && bookOpenFailure == nil) || isHoldingContentForOpeningTransition
    }

    /// 「無法開啟書籍」 is on screen. The book has no engine and so nothing to page, scroll
    /// or report in the bars, whose placeholder lists would only say 1/1 and 0%.
    var showsBookOpenFailure: Bool {
        bookOpenFailure != nil && !usesCoreTextEPUB
    }

    /// Slow opens only. The card animation has already started on the loading
    /// chrome — the content-ready ceiling fired — so a first page arriving now
    /// would commit a full layout into the running animation, which is the
    /// hitch this whole change exists to remove. Hold the chrome until the
    /// transition commits: the spinner was already on screen, so the extra wait
    /// is barely perceptible, and it buys an animation window with nothing
    /// competing for the main thread. Fast opens never reach here — they signal
    /// ready before the ceiling, leaving `openingStartedWithoutContent` false.
    private func holdContentForOpeningTransitionIfNeeded(contentIsEmpty: Bool) {
        guard !contentIsEmpty,
              !isHoldingContentForOpeningTransition,
              let navigator = readerNavigator,
              navigator.isOpeningTransitionActive,
              navigator.openingStartedWithoutContent
        else { return }

        isHoldingContentForOpeningTransition = true
        let holdStart = ProcessInfo.processInfo.systemUptime
        Task { @MainActor in
            await navigator.awaitOpeningTransitionEnd()
            isHoldingContentForOpeningTransition = false
            SourcePerfTrace.record(
                "reader.open.contentHold",
                since: holdStart,
                thresholdMs: 0
            )
        }
    }

    private func buildBody() -> AnyView {
        // Only the page number is needed here, so the full bar snapshot — reading
        // pace, remaining-time estimate, clock — is no longer built on every body
        // pass. `ReaderPageBarsLayer` builds it, once, for the bars that show it.
        let barVisibility = ReaderOverlayPresentationPolicy.visibility(
            layout: settings.readerBarLayout,
            headerEnabled: readerConfig.readerHeaderVisible,
            footerEnabled: readerConfig.readerFooterVisible,
            isChapterOpeningPage: readerOverlayPageScope == .chapterOpening
        )
        let readerLayers = AnyView(
            ZStack(alignment: .top) {
            readerSurfaceBackground
                .animation(DSAnimation.standard, value: readerTheme)

            if showsLoadingChrome {
                ReaderLoadingIndicator()
                .readerLoadingChromeTap { toggleReaderChrome() }
                .transition(accessibilityReduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
            } else if usesFixedLayoutRenderer, let flEngine = epubRenderer.engine {
                CoreTextPageEngineView(
                    engine: flEngine,
                    pageTurnStyle: effectivePageTurnStyle,
                    theme: readerTheme,
                    playbackHighlight: nil,
                    isRTL: epubRenderer.pageProgressionDirection == .rtl,
                    isDoublePageSpread: isDoublePageSpreadActive,
                    spreadGutter: readerPagingAdapter.spreadGutter,
                    sessionCoordinator: nil,
                    externalTargetVersion: 0,
                    externalTargetPosition: nil,
                    pageTurnCommand: pageTurnCommand,
                    clearExternalTargetPosition: {},
                    currentPage: $currentPage,
                    pageIsCovered: pageIsCoveredBySurface,
                    // No reveal over a fixed-layout page, but 自動閱讀 still waits for the
                    // answer to each turn it asks for.
                    autoReadRevealHandle: autoReadRevealHandle,
                    onPageChanged: { newPage, _ in
                        currentPage = newPage
                    },
                    onTapZone: handleTouchAction,
                    onUserPageTurnBegan: { hideReaderChromeForPageTurn() },
                    onSwipeUpExit: { closeReader() },
                    isCurrentPageBookmarked: { isCurrentPageBookmarked },
                    onPullDownBookmark: { toggleCurrentPageBookmark() },
                    visibleRefreshCommit: epubRenderer.pendingVisibleRefreshCommit,
                    onVisibleRefreshFinished: { transactionID, outcome in
                        epubRenderer.finishVisibleRefresh(
                            transactionID: transactionID,
                            outcome: outcome
                        )
                    }
                )
                .id(readerPageViewIdentity)
                .ignoresSafeArea()
                .transition(.opacity.animation(DSAnimation.standard))
            } else if !usesCoreTextEPUB {
                if let bookOpenFailure {
                    // The page has its own way out, so a tap raises no chrome over it: the
                    // toolbar, its slider and the contents would only show placeholders.
                    BookOpenFailureView(
                        message: bookOpenFailure.message,
                        titleColor: readerTheme.textColor,
                        detailColor: readerTheme.textColor.opacity(0.62),
                        onRetry: { loadContent() },
                        onClose: { closeReader() }
                    )
                    .transition(.opacity.animation(DSAnimation.standard))
                } else {
                    // No engine yet, in either mode: a local EPUB still opening. There is
                    // nothing to page or scroll, so the reader's background and status lines
                    // show; a tap still raises the chrome, so back and 換源 stay in reach. Paged
                    // mode once drew nothing here, and every tap went unanswered (2026-10-16). A
                    // clear colour is no accessibility element of its own, so VoiceOver gets one
                    // made for it.
                    Color.clear
                        .accessibilityElement()
                        .readerLoadingChromeTap { toggleReaderChrome() }
                }
            } else if effectiveScrollMode {
                // scrollBody must stay mounted so the collection host drives the
                // engine's start()/isReady. Overlay (not replace) the loading state,
                // otherwise the engine never kicks off and loading spins forever.
                ZStack {
                    scrollBody
                    if epubRenderer.scrollEngine != nil, !epubRenderer.scrollEngineReady {
                        readerSurfaceBackground
                            .overlay { ReaderLoadingIndicator() }
                            .readerLoadingChromeTap { toggleReaderChrome() }
                            .transition(.opacity)
                    }
                }
                .transition(.opacity.animation(DSAnimation.standard))
                .animation(DSAnimation.standard, value: epubRenderer.scrollEngineReady)
            } else if let ctEngine = epubRenderer.engine, epubRenderer.isCoreTextReady {
                CoreTextPageEngineView(
                    engine: ctEngine,
                    pageTurnStyle: effectivePageTurnStyle,
                    theme: readerTheme,
                    playbackHighlight: activePlaybackHighlight,
                    // The book's direction, for every chapter: a horizontal chapter of a vertical
                    // book still turns right to left, and so do RTL scripts (Hebrew, Arabic, …).
                    isRTL: bookDirection.isRTL,
                    isDoublePageSpread: isDoublePageSpreadActive,
                    spreadGutter: readerPagingAdapter.spreadGutter,
                    sessionCoordinator: readerSessionCoordinator,
                    externalTargetVersion: coreTextExternalTargetVersion,
                    externalTargetPosition: readerSessionCoordinator?.externalTargetPosition,
                    pageTurnCommand: pageTurnCommand,
                    clearExternalTargetPosition: { clearCoreTextExternalTarget() },
                    currentPage: $currentPage,
                    pageBarsRevision: pageBarsRevision,
                    pageIsCovered: pageIsCoveredBySurface,
                    autoReadRevealPage: autoReadRevealPage,
                    autoReadRevealHandle: autoReadRevealHandle,
                    onPageChanged: { newPage, visiblePosition in
                        scheduleCoreTextPageChanged(newPage, engine: ctEngine, visiblePosition: visiblePosition)
                    },
                    onTapZone: handleTouchAction,
                    onUserPageTurnBegan: { hideReaderChromeForPageTurn() },
                    onSwipeUpExit: { closeReader() },
                    isCurrentPageBookmarked: { isCurrentPageBookmarked },
                    onPullDownBookmark: { toggleCurrentPageBookmark() },
                    visibleRefreshCommit: epubRenderer.pendingVisibleRefreshCommit,
                    onVisibleRefreshFinished: { transactionID, outcome in
                        epubRenderer.finishVisibleRefresh(
                            transactionID: transactionID,
                            outcome: outcome
                        )
                    },
                    hasChapterFailedToLoad: { chapter in
                        if case .failed = readerViewModel.chapterState(for: chapter) { return true }
                        return false
                    }
                )
                .id(readerPageViewIdentity)
                .ignoresSafeArea()
                .transition(.opacity.animation(DSAnimation.standard))
            } else {
                ReaderLoadingIndicator()
                .readerLoadingChromeTap { toggleReaderChrome() }
                .transition(accessibilityReduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
            }

            if usesSessionLocalScrollProgress, let session = readerSessionCoordinator?.navigator.sessionStore {
                ReaderSessionProgressView(session: session) { _ in readerChapterStatusOverlays }
            } else {
                readerChapterStatusOverlays
            }

            // Paged CoreText draws its own bars inside each page, so they turn with
            // it. What is drawn here is the cases that cannot: scroll mode, where
            // a stationary band is the whole point, fixed-layout pages, which
            // are images with no CoreText surface to draw into, and a two-page
            // spread, which is one screen with one pair of bars.
            //
            // The layer is mounted either way, because it also owns the reader's
            // clock — the baked bars tick from it too, and an unmounted layer would
            // stop the header's time at whatever minute the book opened on.
            if usesSessionLocalScrollProgress, !chapters.isEmpty, !usesPageBakedBars,
               let session = readerSessionCoordinator?.navigator.sessionStore {
                // Continuous scroll keeps its position in the session; only the bars
                // observe it, so a settled scroll redraws them and not the reader.
                ReaderSessionProgressView(session: session) { _ in
                    let visibility = ReaderOverlayPresentationPolicy.visibility(
                        layout: settings.readerBarLayout,
                        headerEnabled: readerConfig.readerHeaderVisible,
                        footerEnabled: readerConfig.readerFooterVisible,
                        isChapterOpeningPage: readerOverlayPageScope == .chapterOpening
                    )
                    readerBars(visibility: visibility,
                               drawsFixedBars: visibility.showsHeader || visibility.showsFooter)
                }
            } else {
                readerBars(
                    visibility: barVisibility,
                    drawsFixedBars: !chapters.isEmpty
                        && !usesPageBakedBars
                        && (barVisibility.showsHeader || barVisibility.showsFooter)
                )
            }

            // The pill lives at the bottom of the screen, independent of the
            // footer bar — it shows with the footer off and overlaps whatever the
            // footer's centre slot happens to hold. It stands down for the reading
            // menu, which anchors its own control bar to the same safe area and has
            // already paused the mode: two stacked bottom bars, one of them for a
            // mode that is not currently running.
            if autoReader.isActive, !showAutoReadPanel, !showBars {
                VStack {
                    Spacer()
                    AutoReadPill(
                        secondsPerPage: autoReader.secondsPerPage,
                        fill: autoReadChrome.fill,
                        tint: autoReadChrome.tint
                    ) {
                        withAnimation(DSAnimation.standard) { showAutoReadPanel = true }
                    }
                    .padding(.bottom, effectiveReaderSafeBottom + DSSpacing.sm)
                }
                .transition(.opacity)
                .zIndex(44)
            }

            // Sits where the pill was, over the page rather than in a sheet: the
            // reader has just collapsed every other surface to watch the page turn
            // itself, and a modal would put one straight back.
            if autoReader.isActive, showAutoReadPanel {
                VStack {
                    Spacer()
                    AutoReadControlPanel(
                        autoReader: autoReader,
                        fill: autoReadChrome.fill,
                        tint: autoReadChrome.tint,
                        accent: autoReadChrome.accent,
                        onOpenTOC: {
                            withAnimation(DSAnimation.standard) { showAutoReadPanel = false }
                            showTOC = true
                        },
                        onOpenReadingMenu: {
                            withAnimation(DSAnimation.standard) { showAutoReadPanel = false }
                            setReaderChromeVisible(true)
                        },
                        onOpenSettings: {
                            withAnimation(DSAnimation.standard) { showAutoReadPanel = false }
                            openReaderSettings()
                        },
                        onCollapse: { consumeTapForAutoReadPanel() },
                        onClose: {
                            withAnimation(DSAnimation.standard) { showAutoReadPanel = false }
                            exitAutoRead()
                        }
                    )
                    .padding(.bottom, effectiveReaderSafeBottom + DSSpacing.sm)
                }
                .transition(
                    accessibilityReduceMotion
                        ? .opacity
                        : .move(edge: .bottom).combined(with: .opacity)
                )
                .zIndex(45)
            }
            // The bar comes and goes inside a bottom-aligned stack that stays, so the view that
            // moves is only the bar's height (see `ReaderModernBottomControlBar.body`) and the
            // menu slides away instead of vanishing with a cut (feedback #81).
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                if showBars {
                    readerChrome
                        .transition(
                            accessibilityReduceMotion
                                ? .opacity
                                : .move(edge: .bottom).combined(with: .opacity)
                        )
                }
            }
            // Below every overlay here, where it sat by declaration order; explicit so the
            // order is not left to where this sits in the stack.
            .zIndex(10)
            if bookSearch.isNavigating, !showBars {
                VStack {
                    Spacer()
                    // On the footer band, like 聽書's prompt: a hit can sit on the page's
                    // last lines, and the bar must not cover it.
                    bookSearchNavigationBar
                        .padding(.bottom, footerBandBottomPadding(forHeight: DSLayout.minimumTapTarget))
                }
                .transition(
                    accessibilityReduceMotion
                        ? .opacity
                        : .move(edge: .bottom).combined(with: .opacity)
                )
                .zIndex(21)
            }
            if showTTSJumpPrompt {
                VStack {
                    Spacer()
                    ttsJumpPromptView(alignment: showBars ? .trailing : .center)
                        .padding(.horizontal, showBars ? 20 : 120)
                        .padding(.bottom, showBars ? 150 : ttsJumpPromptCollapsedBottomPadding)
                }
                .transition(
                    accessibilityReduceMotion
                        ? .opacity
                        : .move(edge: .bottom).combined(with: .opacity)
                )
                .zIndex(20)
            }
            // Always present (even with the reader bars hidden); it self-hides when
            // nothing is playing. `barsVisible` lets it lift above the bottom toolbar
            // when the bars appear, and drop lower while they're hidden.
            NowPlayingMiniPlayer(
                barsVisible: showBars,
                presentDestination: { artworkDestination = $0 }
            )
            .zIndex(50)

            if let notice = ttsCoordinator.preparationNotice {
                // Same band as the bookmark toast. Stays for as long as narration waits on
                // the AI, which is the whole point: a press of 聽書 followed by silence.
                ReaderTTSPreparationBanner(
                    text: notice,
                    colorScheme: readerTheme == .night ? .dark : .light
                )
                .padding(.top, DSSpacing.sm)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
                .transition(.opacity)
                .zIndex(51)
            }

            if let notice = readerViewModel.autoChangeSourceNotice {
                // 自動換源: the same band, while it searches and briefly when it fails.
                ReaderAutoChangeSourceBanner(
                    notice: notice,
                    colorScheme: readerTheme == .night ? .dark : .light,
                    onExpire: { readerViewModel.dismissAutoChangeSourceNotice(notice) }
                )
                .padding(.top, DSSpacing.sm)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
                .transition(.opacity)
                .zIndex(52)
            }

            if let toast = bookmarkToast {
                // A banner at the top, just under the Dynamic Island, below the top safe
                // area the status bar stands in when 顯示狀態列 keeps it up. With the chrome
                // up it sits over the top bar's empty middle, clear of its buttons.
                ReaderBookmarkToastView(
                    toast: toast,
                    colorScheme: readerTheme == .night ? .dark : .light
                )
                .padding(.top, DSSpacing.sm)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
                .transition(
                    accessibilityReduceMotion
                        ? .opacity
                        : .opacity.combined(with: .offset(y: -DSSpacing.lg))
                )
                .zIndex(70)
                .task(id: toast.id) {
                    do {
                        // convention-allow: timing-wait how long the bookmark toast stays on screen, a display duration
                        try await Task.sleep(for: ReaderBookmarkToast.displayDuration)
                    } catch {
                        // Cancelled: a newer toast replaced this one, or the reader
                        // closed. Either way the dismissal is no longer this one's.
                        return
                    }
                    guard bookmarkToast?.id == toast.id else { return }
                    withAnimation(accessibilityReduceMotion ? nil : DSAnimation.standard) {
                        bookmarkToast = nil
                    }
                }
            }

            if showTouchZoneEditor {
                ReaderTouchZoneEditorView(
                    isRTL: bookDirection.isRTL,
                    offersChangeSource: canChangeModernSource,
                    onCancel: { showTouchZoneEditor = false },
                    onSave: { showTouchZoneEditor = false }
                )
                .zIndex(100)
            }

            }
        )
        let configuredLayers = AnyView(
            readerLayers
                .background(
            GeometryReader { g in
                Color.clear
                    .preference(key: ReaderSafeAreaTopKey.self, value: g.safeAreaInsets.top)
                    .preference(key: ReaderSafeAreaBottomKey.self, value: g.safeAreaInsets.bottom)
            }
        )
        .onPreferenceChange(ReaderSafeAreaTopKey.self) {
            readerSafeAreaTop = max($0, windowSafeTop)
        }
        .onPreferenceChange(ReaderSafeAreaBottomKey.self) {
            // An event handler is the correct place to consult UIKit; the getter
            // the bars call must not.
            readerSafeAreaBottom = max($0, windowSafeBottom)
        }
        // Everything the bars show, in one Equatable value: the clock ticking, the
        // battery moving, a theme or style edit, the safe area settling. Any of
        // them and the pages already on screen need their bars rebuilt.
        .onChange(of: readerPageBarsEnvironment) { _, _ in
            refreshPageBars()
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerPageBarsNeedRedraw)) { _ in
            refreshPageBars()
        }
        // The ribbon rides in the bars, so a bookmark added or removed any way at
        // all is a bars change for the page it sits on.
        .onChange(of: pageBookmarkPositions) { _, _ in
            refreshPageBars()
        }
        .sensoryFeedback(trigger: bookmarkToast?.id) { _, _ in
            guard let toast = bookmarkToast else { return nil }
            return toast.isAdded ? .success : .impact(weight: .light)
        }
        .animation(DSAnimation.standard, value: chapters.isEmpty)
        .statusBarHidden(
            ReaderOverlayPresentationPolicy.hidesStatusBar(
                showsReaderChrome: showBars,
                isEditing: false,
                showsWhileReading: settings.readerShowsStatusBar
            )
        )
        // The home indicator is the other half of the system chrome the immersive
        // page has to shed. `.hidden` is an auto-hide request, so the indicator
        // fades out while reading and still reappears on the next touch — exactly
        // how it behaves in Books. Applied on the same layer as `.statusBarHidden`
        // because that layer is proven to reach the hosting controller through the
        // reader's inner NavigationStack.
        .persistentSystemOverlays(
            ReaderOverlayPresentationPolicy.hidesHomeIndicator(
                showsReaderChrome: showBars,
                isEditing: false
            ) ? .hidden : .automatic
        )
        // Chrome-owned panels close with the chrome, wherever the chrome was hidden
        // from — the tap zone, the touch-zone editor, or a search result jump. Clearing
        // this at each `showBars = false` site left panels that popped back up the next
        // time the bars were shown.
        .onChange(of: showBars) { _, visible in
            readerNavigator?.readerChromeVisibilityDidChange(visible)
            guard !visible else { return }
            showModernBookCard = false
            // A reopen tapped on the cover belongs to the chrome that is now gone.
            if modernBookCardPresentation.pendingRoute == .reopen {
                modernBookCardPresentation.cancel()
            }
        }
        // The reveal holds while the reading menu or one of the panel's own sheets
        // is over the page — and only then. 目錄 and 設置 used to let it run on
        // behind them, because the pause was keyed to the panel closing.
        .onChange(of: autoReadIsCoveredBySurface) { _, _ in
            applyAutoReadPause()
        }
        .hidesRootTabBar()
        .alert(localized("TXT 目錄修復未完成"), isPresented: $showTXTIndexFailure) {
            Button(localized("確定"), role: .cancel) { setReaderChromeVisible(true) }
        } message: {
            Text(localized("為避免閱讀進度或書籤錯移，尚未套用新目錄。原有位置資料已保留。請保留原始 TXT，並匯出診斷記錄以供檢查。"))
        }
        )
        let lifecycleLayers = AnyView(
            configuredLayers
                // 直排 and 橫排 Japanese have a 排版基準 each.
                .onChange(of: bookDirection.principalMode.isVertical) { _, _ in
                    if let baseline = bookReadingBaseline { settings.setReadingBaseline(baseline) }
                }
                .onAppear {
            ensureReaderOverlaySVGAssetStore()
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            readerViewModel.configure(
                chapterFetcher: dependencies.chapterFetcher,
                offlineDownloadManager: dependencies.offlineDownloadManager
            )
            installReadingSetupForBook()
            readerConfig.syncFromGlobalSettings()
            alignReaderModeWithDevice()
            syncActiveThemePreset()
            if !hasPerformedInitialLoad {
                snapshotBook = book
                hasPerformedInitialLoad = true
                performInitialLoad()
            } else {
                snapshotBook = book
                restoreReaderDisplayStateAfterResume()
            }
            if let target = pendingDetailTOCTarget {
                pendingDetailTOCTarget = nil
                jumpToTOCEntry(target.entry)
            }
            rebuildReaderOverlayLegacyContentIndex()
            beginReadingStatsSession()
            readerIsOnScreen = true
            applyReadingScreenAwake()
            syncCoreTextTextAnnotations()
            readerWindow.withWindow { window in
                guard let screen = window.windowScene?.screen else { return }
                applyReaderBrightness(on: screen)
            }
            // The safe-area preference can arrive before the reader is in a window (a reader
            // pushed by UIKit appears before its view joins one), while `windowSafeBottom`
            // still reads 0 — and the full-screen page reports no bottom inset of its own, so
            // nothing would correct it: the footer sat on the home indicator (since the move
            // to the reader's own window for iPhone Duo). Fold the window's inset in once known.
            readerWindow.withWindow { window in
                readerSafeAreaBottom = max(readerSafeAreaBottom, window.safeAreaInsets.bottom)
            }
            volumeHandler.onPageTurn = { dir in
                switch dir {
                case .prev: goToPrevPage()
                case .next: goToNextPage()
                }
            }
            if volumeHandler.isEnabled { volumeHandler.startListening() }
            bindAutoRead()
            bindPageBarsProvider()
            ttsCoordinator.showsGlobalFloatingPlayer = true
            ttsCoordinator.narrationBookID = bookId
            // The narrator this reader took over at its creation is its own from here; the
            // callbacks below replace the closed reader's.
            if NowPlayingHub.shared.takeOverHeldNarration(ttsCoordinator) {
                alignsToNarrationOnRestore = true
            }
            // Allow the in-reader mini-player the whole time the reader is on screen,
            // independent of the bars — bar visibility only repositions it now.
            setTTSFloatingOverlayVisible(true)
            ttsCoordinator.nextChapterLoadingStatusTitle = localized("正在載入下一章…")
            ttsCoordinator.onNextNarrationUnit = {
                ttsLog("[TTS][Reader] onChapterFinished ttsChapter=\(ttsChapterIndex.map(String.init) ?? "nil") currentChapter=\(currentChapterIndex)")
                return advanceTTSChapterFromEngine()
            }
            ttsCoordinator.onWillResume = {
                alignReaderToTTSAnchorIfNeeded()
            }
            ttsCoordinator.onNextTrackRequested = {
                startAdjacentTTSChapter(delta: 1)
            }
            ttsCoordinator.onPreviousTrackRequested = {
                startAdjacentTTSChapter(delta: -1)
            }
            ttsCoordinator.onStop = {
                ttsChapterIndex = nil
                ttsNarrationOffsets = nil
                ttsPendingChapterIndex = nil
                ttsStartLayoutRequest = nil
                ttsWholeChapterSwitch?.cancel()
                ttsWholeChapterSwitch = nil
                ttsCoordinator.setPreparationNotice(nil)
                ttsPlaybackAnchor = nil
                showTTSJumpPrompt = false
                ttsJumpPromptChapterIndex = nil
            }
        }
        .onDisappear {
            ttsLog("[TTS][Reader] onDisappear cleanup only ttsPlaying=\(ttsCoordinator.isPlaying)")
            // No pagination cancel here. `onDisappear` also fires when the reader is
            // merely *covered* — a pushed page, a sheet, a full-screen cover — and the
            // reader is still on screen underneath, about to be uncovered. The comment
            // on the fetch cancel below already established exactly this; the layout
            // cancel that used to sit on this line never got the same treatment, so
            // opening any sheet threw away every laid-out chapter in the book.
            if !settings.followSystemBrightness {
                readerWindow.screen?.brightness = CGFloat(systemBrightness)
            }
            saveProgress()
            finishReadingStatsSession()
            restoreFixedLayoutOrientationPreference()
            // Same invariant as the pagination guard above: while TTS is narrating, the
            // chapter-supply pipeline must stay up. `onDisappear` also fires when the reader
            // is merely covered (a pushed page, a full-screen cover), and cancelling the
            // in-flight fetch there would strand a chapter-boundary wait with no fetch left
            // to complete it. A real teardown stops the coordinator, which releases these.
            if let b = book, b.isOnline, ttsCoordinator.playbackState == .stopped {
                Task {
                    await readerViewModel.cancelAll(for: b.id)
                }
            }
            volumeHandler.stopListening()
            autoReader.stopForReaderExit()
            readerIsOnScreen = false
            applyReadingScreenAwake()
            mediaOverlayCoordinator.stop()
            EPUBVideoPlaybackManager.shared.stopAll()
            ReaderWebEmbedManager.shared.stopAll()
            backgroundAudioCoordinator.stop()
            setTTSFloatingOverlayVisible(false)
        }
        .background(readerTeardownProbe)
        .onChanged(of: scenePhase) { phase in
            // Named like the app's own `scene.phase.*`: a stall on a phase change says
            // whether the reader's share of it was the cause.
            SourcePerfTrace.span("reader.scene.\(phase)", thresholdMs: 5) {
                ttsLog("[TTS][Reader] scenePhase=\(String(describing: phase)) ttsPlaying=\(ttsCoordinator.isPlaying)")
                if phase == .background || phase == .inactive {
                    ttsCoordinator.refreshNowPlayingForSystemSurfaces()
                    saveProgress()
                    finishReadingStatsSession()
                }
                // Only a real move to the background drops pagination. `.inactive` is
                // transient and the user has not left: a notification banner, a Control
                // Centre pull, an app-switcher glance, an incoming call. Cancelling there
                // discarded every laid-out chapter mid-read — a device log showed 18 of 19
                // generation bumps coming from this path, four of them inside the same four
                // minutes as 26 page-turn anomalies.
                if phase == .background {
                    cancelPendingRenderWorkUnlessNarrating()
                }
                // Back from the background, the environment's light／dark is the device's
                // again, and the device may have changed while the app was away.
                if phase.showsDeviceAppearance {
                    alignReaderModeWithDevice(in: phase)
                    syncActiveThemePreset()
                }
                if phase != .background, let size = viewportSizeReportedInBackground {
                    viewportSizeReportedInBackground = nil
                    handleReaderViewportSizeChange(size)
                }
                if phase != .background, let obstructions = obstructionsReportedInBackground {
                    obstructionsReportedInBackground = nil
                    handleReaderWindowObstructions(obstructions)
                }
                if phase == .active {
                    restoreReaderDisplayStateAfterResume()
                    beginReadingStatsSession()
                }
                applyReadingScreenAwake()
            }
        }
        .onReceive(epubRenderer.$scrollEngine) { engine in
            guard engine != nil else { return }
            syncCoreTextTextAnnotations()
        }
        .onReceive(scrollChaptersInserted) { _ in
            resolvePendingScrollTOCEntry()
        }
        .onReceive(store.chapterRenumberings) { renumbering in
            followChapterRenumbering(renumbering)
        }
        .onReceive(
            NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
        ) { _ in
            // Resign-active is the same moment `scenePhase` reports `.inactive`, so the
            // pagination cancel that used to be here ran a second time for one phase
            // change — the paired bumps a second apart in the device log. Saving
            // progress twice is harmless and worth the belt-and-braces; discarding
            // every layout twice is not.
            SourcePerfTrace.span("reader.willResignActive", thresholdMs: 5) {
                saveProgress()
                finishReadingStatsSession()
            }
        }
        .onChanged(of: settings.readerBrightness) { val in
            if !settings.followSystemBrightness { readerWindow.screen?.brightness = CGFloat(val) }
        }
        .onChanged(of: settings.followSystemBrightness) { follow in
            if follow {
                syncReaderBrightnessFromSystem()
            } else {
                readerWindow.screen?.brightness = CGFloat(settings.readerBrightness)
            }
        }
        .onChanged(of: settings.readerKeepsScreenAwake) { _ in
            applyReadingScreenAwake()
        }
        .onChanged(of: systemColorScheme) { _ in
            alignReaderModeWithDevice()
            syncActiveThemePreset()
        }
        .onChanged(of: settings.readerFollowSystemTheme) { _ in
            alignReaderModeWithDevice()
            syncActiveThemePreset()
        }
        .onChanged(of: settings.readerDarkMode) { _ in
            syncActiveThemePreset()
        }
        .onChanged(of: settings.appearanceThemeID) { _ in
            syncActiveThemePreset()
        }
        .onChanged(of: settings.appearanceDarkThemeID) { _ in
            syncActiveThemePreset()
        }
        .onChanged(of: settings.appearanceUsesSeparateDarkTheme) { _ in
            syncActiveThemePreset()
        }
        .onChanged(of: settings.appearanceBindReaderTheme) { _ in
            alignReaderModeWithDevice()
            syncActiveThemePreset()
        }
        .onChanged(of: settings.appearanceBoundLightReaderTheme) { _ in
            syncActiveThemePreset()
        }
        .onChanged(of: settings.appearanceBoundDarkReaderTheme) { _ in
            syncActiveThemePreset()
        }
        .onChanged(of: settings.readerCustomBackgroundID) { _ in
            syncActiveThemePreset()
        }
        .onChanged(of: settings.readerCustomBackgrounds) { _ in
            syncActiveThemePreset()
        }
        )
        let settingsObservationLayers = AnyView(
            lifecycleLayers
                .onChanged(of: activeReaderRenderSettings) { oldSettings, newSettings in
                    guard let intent = newSettings.refreshIntent(comparedTo: oldSettings) else {
                        return
                    }
                    submitReaderRefresh(intent: intent, settings: newSettings)
                }
                .onChanged(of: readerDocumentStyleFingerprint) { _ in
                    submitReaderRefresh(
                        intent: .documentStyle,
                        settings: activeReaderRenderSettings
                    )
                }
                .onChanged(of: readerTranslation) { old, new in
                    readerTranslationDidChange(from: old, to: new)
                }
                .onChanged(of: readerPremiumVisibility.allowsAI) { _ in aiAccessDidChange() }
                .onReceive(AIChapterTranslationService.shared.updates) { chapter in
                    applyTranslationUpdate(chapter)
                }
                .onChanged(of: currentChapterIndex) { _ in translationChapterDidChange() }
                .onChanged(of: scrollVisibleChapter) { _ in translationChapterDidChange() }
                .onChanged(of: epubRenderer.isCoreTextReady) { _ in translateVisibleChapterIfNeeded() }
                // A chapter's text is only there once it is laid out: paged mode lands on a
                // page, scroll mode inserts the chapter's chunks.
                .onChanged(of: currentPage) { _ in translateVisibleChapterIfNeeded() }
                .onChanged(of: epubRenderer.scrollChapterInsertions) { _ in translateVisibleChapterIfNeeded() }
        .onChanged(of: settings.customAppearanceThemes) { _ in
            syncActiveThemePreset()
        }
        .onReceive(subscriptionStore.$isProActive) { _ in
            syncActiveThemePreset()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.brightnessDidChangeNotification))
        { notification in
            // Every screen posts this; only the one the reader is on is its business.
            guard let screen = notification.object as? UIScreen, screen === readerWindow.screen else { return }
            let current = Double(screen.brightness)
            systemBrightness = current
            if settings.followSystemBrightness {
                settings.readerBrightness = current
            }
        }
        )
        let selectionObservationLayers = AnyView(
            settingsObservationLayers
        .readerSelectionTranslation(isPresented: $showReaderTranslation, text: readerTranslationSelection)
        .onReceive(NotificationCenter.default.publisher(for: .coreTextSearchSelectionRequested)) { notification in
            guard let text = notification.userInfo?["text"] as? String else { return }
            bookSearchRoute = ReaderBookSearchRoute(query: text)
        }
        .onReceive(NotificationCenter.default.publisher(for: .coreTextAISelectionRequested)) { notification in
            guard let request = notification.userInfo?["request"] as? CoreTextAISelectionRequest else { return }
            let renderedChapterText = effectiveScrollMode
                ? epubRenderer.scrollEngine?.chapterText(forSpine: request.spineIndex) ?? epubRenderer.engine?.chapterText(forSpine: request.spineIndex)
                : epubRenderer.engine?.chapterText(forSpine: request.spineIndex)
            // 查詞's 繼續問 AI continues as 解釋 of the same selection.
            var launch = AIReadingLaunch(action: request.action == .lookup ? .explain : request.action,
                selection: .init(bookID: bookId, spineIndex: request.spineIndex, range: request.range, text: request.text),
                renderedChapterText: renderedChapterText)
            if let source = aiSourceAdapter, aiPreparedSourceIdentity == aiSourceIdentity { launch = launch.resolvingSelection(in: source) }
            if request.action == .lookup {
                let context = request.context ?? renderedChapterText.map { AIWordLookup.context(in: $0, range: request.range) } ?? ""
                // A translation has no place in the book for the assistant to cite.
                wordLookup = ReaderWordLookupRoute(term: request.text, context: context.isEmpty ? request.text : context,
                                                   launch: request.isTranslation ? nil : launch)
                return
            }
            guard !request.isTranslation else { return }
            aiAssistantRoute = ReaderAIAssistantRoute(launch: launch)
        }
        .onReceive(NotificationCenter.default.publisher(for: .coreTextDictionarySelectionRequested)) { notification in
            guard let text = notification.userInfo?["text"] as? String else { return }
            dictionaryLookup = ReaderDictionaryRoute(term: text)
        }
        .onReceive(NotificationCenter.default.publisher(for: .coreTextTranslateSelectionRequested)) { notification in
            guard let text = notification.userInfo?["text"] as? String else { return }
            readerTranslationSelection = text
            showReaderTranslation = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .coreTextUnderlineSelectionRequested)) { notification in
            guard let request = notification.userInfo?["request"] as? CoreTextUnderlineSelectionRequest else { return }
            addUnderlineBookmark(request)
        }
        .onReceive(NotificationCenter.default.publisher(for: .coreTextNoteEditRequested)) { notification in
            guard let request = notification.userInfo?["request"] as? CoreTextNoteEditRequest else { return }
            openNoteEditor(request)
        }
        .onReceive(NotificationCenter.default.publisher(for: .coreTextNoteDeleteRequested)) { notification in
            guard let request = notification.userInfo?["request"] as? CoreTextNoteDeleteRequest else { return }
            noteDeleteRoute = ReaderNoteDeleteRoute(
                position: request.position,
                length: request.length,
                style: request.style,
                color: request.color
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: .coreTextReplaceSelectionRequested)) { notification in
            guard let request = notification.userInfo?["request"] as? CoreTextReplaceSelectionRequest else { return }
            let currentBook = book ?? snapshotBook
            let sourceURL = currentBook?.bookSourceId.flatMap { sourceID in
                BookSourceStore.shared.source(id: sourceID)?.bookSourceUrl
            }
            replaceRuleDraft = ReplaceSelectionDraft.makeRule(
                selectedText: request.selectedText,
                scope: sourceURL ?? "global"
            )
        }
        .onReceive(ReplaceRuleStore.shared.$rules) { _ in refreshAIContentIfVisible() }
        .onChanged(of: settings.textConversion) { _ in refreshAIContentIfVisible() }
        .onChange(of: aiSourceIdentity) { _, _ in
            aiSourceAdapter = nil
            refreshAIContentIfVisible()
        }
        .onReceive(readerViewModel.$chapterStates) { states in
            handleChapterStateChanges(states)
            refreshAIContentIfVisible()
        }
        .onReceive(NotificationCenter.default.publisher(for: .onlineChapterCacheDidClear)) { notification in
            guard notification.userInfo?["bookId"] as? UUID == bookId else { return }
            handleOnlineChapterCacheCleared()
            refreshAIContentIfVisible()
        }
        )
        let positionObservationLayers = AnyView(
            selectionObservationLayers
        .onChanged(of: settings.scrollMode) { enabled in
            handleScrollModeChanged(enabled)
        }
        .onChanged(of: settings.readerWritingMode) { writingMode in
            // Only TXT, online and converted Aozora books follow 排版方向. It also changes
            // with the worn theme now, and an EPUB, which keeps its own writing mode, need
            // not relayout.
            guard (book ?? snapshotBook)?.allowsVerticalWritingMode == true else { return }
            readerNavigator?.updateOpeningDirection(
                ReaderBookOpeningDirection.resolve(
                    writingMode: writingMode,
                    pageProgressionIsRTL: false
                )
            )
            submitReaderRefresh(intent: .layout)
        }
        .onChanged(of: effectiveReaderSpreadMode) { _ in
            readerSessionCoordinator?.send(.updateSpreadMode(effectiveReaderSpreadMode))
            submitReaderRefresh(
                intent: .layout,
                viewportSize: currentReaderRenderSize
            )
        }
        .onChanged(of: readerPagingAdapter.spreadGutter) { _ in
            // 仿真 and the other styles give a spread's pages different widths; a single
            // page is the window's width either way.
            guard isDoublePageSpreadActive else { return }
            submitReaderRefresh(
                intent: .layout,
                viewportSize: currentReaderRenderSize
            )
        }
        .onChanged(of: book?.bookmarks ?? []) { _ in
            syncCoreTextTextAnnotations()
        }
        .onChanged(of: chapterPresentation.currentChangeRevision) { _ in
            guard chapterPresentation.consumeCurrentChapterChange() else { return }
            handleReaderPositionChangedForTTS()
        }
        .onChanged(of: currentPage) { _ in
            handleReaderPositionChangedForTTS()
        }
        .onChanged(of: ttsCoordinator.currentSegmentIndex) { _ in
            // Auto page-turn while listening: follow the spoken sentence.
            SourcePerfTrace.span("reader.tts.follow", thresholdMs: 5) {
                followTTSPlaybackHighlight()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .ttsFloatingPlayerOpenPanel)) { _ in
            // Every reader alive hears it; only the one narrating opens its panel. A reader under
            // the cover of another book's reader would drive its own idle narrator instead.
            guard NowPlayingHub.shared.isNarrating(with: ttsCoordinator) else { return }
            showTTSPanel = true
        }
        .onChanged(of: chapterPresentation.visibleChangeRevision) { _ in
            guard chapterPresentation.consumeVisibleChapterChange() else { return }
            let newChapter = scrollVisibleChapter
            autoSaveProgress()
            handleReaderPositionChangedForTTS()
            if let session = activePublicationSession {
                Task { await backgroundAudioCoordinator.update(session: session, chapterIndex: newChapter) }
            }
        }
        )
        let presentationLayers = AnyView(
            positionObservationLayers
                .sheet(isPresented: $showSettings, onDismiss: presentDeferredReaderSettingsRoute) {
            AdaptiveSheetContainer(maxWidth: DSLayout.readableListWidth) {
                ReaderSettingsView(
                    fontSize: Binding(
                        get: { fontSize },
                        set: { fontSize = $0 }
                    ),
                    theme: Binding(
                        get: { readerTheme },
                        set: { readerTheme = $0 }
                    ),
                    pageSettings: readerRenderSettings(for: activeReaderDisplayMode),
                    previewPassage: settingsPreviewPassage.flatMap { passage in
                        epubRenderer.engine?.chapterText(forSpine: passage.spineIndex).flatMap(passage.words)
                    },
                    readerSafeTop: effectiveReaderSafeTop,
                    readerSafeBottom: effectiveReaderSafeBottom,
                    pageMarginHUpperBound: pageMarginHUpperBound,
                    readerWindowCanHoldSpread: ReaderSpreadPolicy.windowCanHoldSpread(
                        viewportSize: readerViewportSize
                    ),
                    capabilities: readerCapabilities,
                    allowsUserSelectedReaderFont: book?.allowsUserSelectedReaderFont == true,
                    usesPublicationFontDefault: book?.resolvedPipelineKind == .epub,
                    isVerticalWritingMode: bookDirection.principalMode.isVertical,
                    allowsVerticalWritingMode: (book ?? snapshotBook)?.allowsVerticalWritingMode == true,
                    hasParagraphReviews: currentBookHasParagraphReviews,
                    onOpenTouchZoneEditor: {
                        guard subscriptionStore.isProActive, !effectiveScrollMode else { return }
                        setReaderChromeVisible(false)
                        showTouchZoneEditor = true
                    },
                    onOpenStyleImporter: requestFirstLevelReaderStyleImporter,
                    onOpenPaywall: readerSettingsPaywallAction
                )
            }
        }
        .sheet(isPresented: $showQuickThemePanel, onDismiss: presentDeferredQuickPanelRoute) {
            ReaderQuickThemePanelView(
                fontSize: Binding(
                    get: { fontSize },
                    set: { fontSize = $0 }
                ),
                readerTheme: Binding(
                    get: { readerTheme },
                    set: { readerTheme = $0 }
                ),
                pageTurnOption: quickPageTurnOption,
                isVerticalWritingMode: bookDirection.principalMode.isVertical,
                onSelectPageTurnOption: { applyQuickPageTurnOption($0) },
                onStartAutoRead: {
                    // The whole flow: enter the mode, put every surface away, and
                    // leave the reader on the page. From here the only control is
                    // the footer pill, which starts collapsed and opens on tap.
                    enterAutoRead()
                    showAutoReadPanel = false
                    setReaderChromeVisible(false)
                    showQuickThemePanel = false
                },
                onCustomize: {
                    quickPanelDeferredRoute = .settings
                    showQuickThemePanel = false
                },
                onOpenPaywall: { feature in
                    quickPanelDeferredRoute = .paywall(feature)
                    showQuickThemePanel = false
                },
                allowsUserSelectedReaderFont: book?.allowsUserSelectedReaderFont == true,
                usesPublicationFontDefault: book?.resolvedPipelineKind == .epub
            )
        }
        .sheet(item: $bookSearchRoute, onDismiss: { bookSearchSheetDidDismiss() }) { route in
            AdaptiveSheetContainer(maxWidth: DSLayout.readableListWidth) {
                ReaderBookSearchView(
                    session: bookSearch,
                    historyKey: bookSearchHistoryKey,
                    initialQuery: route.query,
                    offersReplaceRules: epubRenderer.appliesReplaceRules,
                    onSearch: { runBookSearch($0) },
                    onReopen: { refreshBookSearchIfStale() },
                    onSelect: { openBookSearchHit(at: $0) },
                    onClose: { bookSearchRoute = nil }
                )
            }
        }
        .sheet(isPresented: $showDownloadOptions) {
            if let b = book {
                AdaptiveSheetContainer(maxWidth: DSLayout.readableListWidth) {
                    ReaderDownloadOptionsView(
                        bookId: b.id,
                        bookTitle: b.title,
                        currentChapterIndex: currentChapterIndex,
                        totalChapters: b.onlineChapters?.count ?? chapters.count,
                        onStart: { startChapterIndex, chapterCount in
                            startOfflineDownload(
                                startChapterIndex: startChapterIndex,
                                chapterCount: chapterCount
                            )
                        },
                        onPause: { pauseOfflineDownload() },
                        onResume: { resumeOfflineDownload() },
                        onSkipFailed: { skipFailedOfflineDownload() },
                        onRemove: {
                            Task {
                                do {
                                    try await dependencies.offlineDownloadManager.remove(
                                        bookId: b.id,
                                        store: store
                                    )
                                    await MainActor.run { showDownloadOptions = false }
                                } catch {
                                    AppLogger.error("Offline book removal failed", error: error)
                                }
                            }
                        },
                        onClose: { showDownloadOptions = false }
                    )
                    .environmentObject(store)
                }
            }
        }
        // UIKit-pushed readers route details through their outer coordinator.
        // Activating an inner SwiftUI destination there previously reconciled
        // the reader off the shelf stack. SwiftUI-owned readers use this route.
        .navigationDestination(isPresented: Binding(
            get: { readerNavigator == nil && showWorkDetail },
            set: { showWorkDetail = $0 }
        )) {
            if let route = workDetailSnapshot {
                workDetailDestination(route)
            }
        }
        .sheet(isPresented: $showTOC) {
            AdaptiveSheetContainer(maxWidth: DSLayout.readableListWidth) {
                ReaderTOCView(
                    chapters: chapters.map { chapter in
                        var display = chapter
                        display.title = chapter.title.converted(to: settings.textConversion)
                        display.updateTime = chapter.updateTime?.converted(to: settings.textConversion)
                        return display
                    },
                    bookTitle: book?.title ?? "",
                    bookID: book?.id,
                    currentPage: currentPage,
                    totalPages: renderedPageCount,
                    tocLayoutMode: .from(writingMode: bookDirection.principalMode),
                    pageOffsets: tocPageOffsets,
                    showsPageNumbers: book?.isOnline != true,
                    currentIndex: currentChapterIndex,
                    currentChapterID: currentTOCChapterID,
                    uncachedChapterIndexes: tocUncachedChapterIndexes,
                    onSelectChapter: { jumpToTOCEntry($0) },
                    isPresented: $showTOC
                )
            }
            // Each time 目錄 opens, and again if the list changed under it (a refresh landing).
            .task(id: book?.onlineChapters?.count) { await scanTOCCacheMarks() }
        }
        .sheet(isPresented: $showBookmarkList) {
            AdaptiveSheetContainer(maxWidth: DSLayout.readableListWidth) {
                ReaderBookmarkListView(
                    bookTitle: book?.title ?? "",
                    bookmarks: book?.bookmarks ?? [],
                    pageNumber: { inChapterPageNumber(for: $0) },
                    chapterTitle: { index in
                        // 章節已經不在目錄裡（換源、目錄重抓）就回空字串，讓清單退回
                        // 書籤存檔時的章名——`chapterTitle(forSpineIndex:)` 最後一手會回
                        // 「目前章節」，掛在別章的書籤上是錯的。
                        guard spineChapters.indices.contains(index) else { return "" }
                        return chapterTitle(forSpineIndex: index).converted(to: settings.textConversion)
                    },
                    onSelect: { bm in
                        showBookmarkList = false
                        jumpToBookmark(bm)
                    },
                    onSelectChapter: { index in
                        showBookmarkList = false
                        jumpToChapter(index)
                    },
                    onDelete: { deleteBookmarkEntry($0) },
                    indexesReadText: { $0.indexesReadText(of: bookId) },
                    unreadableCaption: book?.resolvedPipelineKind == .txt
                        ? localized("建立在另一台裝置的目錄上，無法跳轉")
                        : localized("建立在這本書另一版的轉換文字上，無法跳轉"),
                    isPresented: $showBookmarkList
                )
            }
        }
        .sheet(
            item: $noteEditorRoute,
            onDismiss: {
                switch noteEditorFollowUp.consumeAfterDismissal() {
                case .confirmDelete(let route): noteDeleteRoute = route
                case .paywall: paywallFeature = .paragraphNote
                case nil: break
                }
            }
        ) { route in
            ReaderNoteEditorView(
                excerpt: route.excerpt,
                note: route.note,
                date: route.date,
                showsDelete: !route.note.isEmpty,
                isEditable: route.isEditable,
                onSave: { saveNote($0, for: route) },
                onDelete: {
                    noteEditorFollowUp.select(
                        .confirmDelete(
                            ReaderNoteDeleteRoute(
                                position: route.position,
                                length: route.length,
                                style: route.style,
                                color: route.color
                            )
                        )
                    )
                    noteEditorRoute = nil
                },
                onUpgrade: {
                    noteEditorFollowUp.select(.paywall)
                    noteEditorRoute = nil
                },
                onClose: { noteEditorRoute = nil }
            )
            // App UI, so the app's accent rather than the reader's ink (`body`): its prominent
            // button was filled with the ink, 黑色's D9D9D9 under white text.
            .tint(DSColor.accent)
        }
        .sheet(item: $paywallFeature) { feature in
            PaywallView(highlightedFeature: feature)
                .environmentObject(subscriptionStore)
                // The app's accent, not the reader's ink, as the note editor above.
                .tint(DSColor.accent)
        }
        .alert(
            localized("刪除筆記"),
            isPresented: Binding(
                get: { noteDeleteRoute != nil },
                set: { if !$0 { noteDeleteRoute = nil } }
            ),
            presenting: noteDeleteRoute
        ) { route in
            Button(localized("刪除筆記和標註"), role: .destructive) {
                deleteNote(route, removesAnnotation: true)
            }
            Button(localized("只刪除筆記"), role: .destructive) {
                deleteNote(route, removesAnnotation: false)
            }
            Button(localized("取消"), role: .cancel) {}
        } message: { _ in
            Text(localized("標註可以保留下來，或是連同筆記一起刪除。"))
        }
        .sheet(item: $aiAssistantRoute) { route in
            let sourceContext = aiCurrentSourceContext
            let sourceBook = book
            let sourceChapters = aiSourceIdentity.chapters
            let sourceConversion = settings.textConversion
            AdaptiveSheetContainer(maxWidth: DSLayout.readableListWidth) {
                AIAssistantPanelView(
                    bookID: bookId,
                    bookTitle: book?.title ?? currentChapterTitle,
                    adapter: aiBookAdapter(launch: route.launch),
                    progress: aiReadingProgress(),
                    onOpenCitation: { citation, boundary in openAICitation(citation, boundary: boundary) },
                    launch: route.launch,
                    sourceIdentity: sourceContext,
                    isSourceReady: aiSourceAdapter != nil && aiPreparedSourceIdentity == aiSourceIdentity,
                    prepareContent: { context in
                        guard sourceContext == aiCurrentSourceContext else { throw CancellationError() }
                        let prepared = try await AIReadingContentService.prepare(context, book: sourceBook, chapters: sourceChapters,
                            renderer: epubRenderer, store: store, conversion: sourceConversion)
                        guard sourceContext == aiCurrentSourceContext else { throw CancellationError() }
                        return prepared
                    },
                    onSourcePrepared: { source in
                        guard source.chunkBookID == bookId, sourceContext == aiCurrentSourceContext else { return }
                        aiSourceAdapter = source
                    },
                    bookAnnotations: { [store, bookId] in
                        (store.readingBook(id: bookId)?.bookmarks ?? []).compactMap { AIReaderAnnotation($0, bookTitle: nil) }
                    },
                    libraryAnnotations: { [store, bookId] in
                        store.books.filter { $0.id != bookId }.flatMap { other in
                            other.bookmarks.compactMap { AIReaderAnnotation($0, bookTitle: other.title) }
                        }
                    }
                )
                .task { await gatherAIBookText() }
                .alert(localized("引用定位未驗證"), isPresented: Binding(get: { aiCitationError != nil }, set: { if !$0 { aiCitationError = nil } })) {
                    Button(localized("確定"), role: .cancel) { aiCitationError = nil }
                } message: { Text(aiCitationError ?? "") }
            }
        }
        .sheet(isPresented: $showTranslationSheet) {
            let position = translationReadingPosition
            ReaderTranslationSheet(
                presentation: $readerTranslation,
                bookID: bookId,
                chapter: position?.spineIndex ?? currentChapterIndex,
                chapterText: translationSourceText(forSpine: position?.spineIndex ?? currentChapterIndex),
                onTranslateChapter: {
                    guard let position = translationReadingPosition else { return }
                    translateChapter(position.spineIndex, readingOffset: position.charOffset, force: true)
                }
            )
        }
        .sheet(item: $dictionaryLookup) { route in
            ReaderDictionarySheet(term: route.term)
        }
        .sheet(item: $wordLookup, onDismiss: {
            // Opened only after the card is gone: two sheets asked for at once, one is dropped.
            guard let launch = aiLaunchAfterWordLookup else { return }
            aiLaunchAfterWordLookup = nil
            aiAssistantRoute = ReaderAIAssistantRoute(launch: launch)
        }) { route in
            AIWordLookupView(term: route.term, context: route.context, bookTitle: book?.title, bookID: bookId,
                             onAskAI: route.launch.map { launch in {
                                 aiLaunchAfterWordLookup = launch
                                 wordLookup = nil
                             } })
        }
        .sheet(isPresented: $showTTSPanel) {
            AdaptiveSheetContainer(maxWidth: DSLayout.readableListWidth) {
                TTSPanelView(
                    tts: ttsCoordinator,
                    chapters: chapters,
                    currentChapterID: ttsTOCChapterID,
                    currentReaderChapterIndex: currentChapterIndex,
                    activeTTSChapterIndex: ttsChapterIndex,
                    canGoNextChapter: ttsHasNextChapter,
                    activeChapterTitle: activeTTSChapterTitle,
                    coverImage: modernCoverImage,
                    bookTitle: modernBookTitle,
                    bookAuthor: modernBookAuthor,
                    onPlayPause: { handleTTSPlayPause() },
                    onPreviousChapter: { startAdjacentTTSChapter(delta: -1) },
                    onNextChapter: { startAdjacentTTSChapter(delta: 1) },
                    onSelectChapter: { startTTSChapter(atTOCEntry: $0) },
                    bookID: bookId,
                    castContext: ttsRoleCastContext,
                    aiAdapter: aiBookAdapter(),
                    aiProgress: aiReadingProgress(),
                    onPreAnalyze: { preAnalyzeTTSChapters(count: $0) },
                    onCastChanged: { reapplyTTSRoleCast() }
                )
                .task(id: ttsSpeakerDetectionKey) {
                    // Detection may load persisted cards. Never perform it
                    // during SwiftUI body/accessibility tree evaluation.
                    await AIDialogueCastService.shared.loadRoster(forBook: bookId)
                    ttsRoleCastContext = makeTTSRoleCastContext()
                }
                .task { await gatherAIBookText() }
            }
        }
        )
        let mediaPresentationLayers = AnyView(
            presentationLayers
        .sheet(isPresented: $showMediaOverlayPanel) {
            AdaptiveSheetContainer(maxWidth: DSLayout.readableListWidth) {
                if let chapterIndex = activeMediaOverlayChapterIndex,
                   let overlay = epubRenderer.mediaOverlaysByChapter[chapterIndex] {
                    EPUBMediaOverlayPlayerView(
                        title: chapterTitle(forSpineIndex: chapterIndex).converted(to: settings.textConversion),
                        overlay: overlay,
                        chapterIndex: chapterIndex,
                        coordinator: mediaOverlayCoordinator,
                        resourceURL: { epubRenderer.resourceURL(for: $0) }
                    )
                } else {
                    ContentUnavailableView {
                        UnavailableLabel(localized("媒體旁白"), systemImage: "waveform")
                    } description: {
                        Text(localized("目前章節沒有媒體旁白")).font(DSFont.unavailableDescription).foregroundStyle(DSColor.textSecondary)
                    }
                }
            }
            // The app's accent, not the reader's ink, as the note editor.
            .tint(DSColor.accent)
        }

        .sheet(isPresented: $showChangeSourceSheet) {
            AdaptiveSheetContainer(maxWidth: DSLayout.readableExpandedWidth) {
                changeSourceSheetContent
            }
        }
        .sheet(item: $sourceLoginTarget) { source in
            BookSourceLoginSheet(source: source) { sourceLoginTarget = nil }
        }
        // A chapter's comments arrived from a module: build the chapter again with them.
        .onReceive(commentDecorator.updates) { spine in
            readerViewModel.recordModuleComments()
            applyCommentUpdate(spine: spine)
        }
        .sheet(item: $contentDebugTarget) { target in
            BookSourceRuleDebugView(source: target.source, initialTab: .content, initialURL: target.chapterURL)
        }
        .sheet(item: $replaceRuleDraft) { rule in
            AdaptiveSheetContainer(maxWidth: DSLayout.readableListWidth) {
                ReplaceRuleEditView(rule: rule) { savedRule in
                    ReplaceRuleStore.shared.add(savedRule)
                    refreshCurrentChapter()
                }
            }
        }
        .sheet(item: $reviewTarget) { target in
            ReaderReviewSheetContent(target: target) { _ in
                reviewTarget = nil
            }
        }
        )
        return AnyView(
            mediaPresentationLayers
                // The reader's only `.fileImporter`, fonts included: SwiftUI presents one
                // of two on a view (feedback #61).
                .readerStyleImportPresentation(route: $readerStyleImportRoute)
                .onChanged(of: showChangeSourceSheet) { show in
            if show {
                loadOtherOrigins()
                versionFinder.start(for: bookId, store: store)
            } else {
                // Swiping the sheet away is a cancel too — otherwise a switch the user
                // walked away from would still commit and yank them to another source.
                readerViewModel.cancelPendingSourceSwitch()
                readerViewModel.stopChangeSourceSearch()
                readerViewModel.resetChangeSourceSheetMode()
                versionFinder.stop()
            }
        }
        .onChanged(of: chapters.isEmpty) { isEmpty in
            holdContentForOpeningTransitionIfNeeded(contentIsEmpty: isEmpty)
        }
        .onChanged(of: epubRenderer.isCoreTextReady) { ready in
            if ready {
                // Releases the card animation, which is holding at the shelf
                // tile so this chapter's CSS/font/pagination work does not land
                // inside the animation window.
                readerNavigator?.signalReaderContentReady()
                syncCoreTextTextAnnotations()
                applyInitialProgressIfNeeded()
                relocateReadingStatsPosition()
            }
        }
        .onChanged(of: epubRenderer.fixedLayoutOrientation) { _ in
            updateFixedLayoutOrientationPreference()
        }
        .onChanged(of: allPages.count) { _ in
            rebuildReaderOverlayLegacyContentIndex()
            applyInitialProgressIfNeeded()
            relocateReadingStatsPosition()
        }
        .onChanged(of: chapters.count) { _ in
            applyInitialProgressIfNeeded()
        }
        )
    }

    /// Settings' paywall route, taken over by the reader only where it must present first-level.
    private var readerSettingsPaywallAction: ((PremiumFeature) -> Void)? {
        let openPaywall: (PremiumFeature) -> Void = requestFirstLevelReaderPaywall
        return ReaderSettingsPresentationPolicy.requiresFirstLevelImporter ? openPaywall : nil
    }

    private func requestFirstLevelReaderPaywall(_ feature: PremiumFeature) {
        readerSettingsDeferredPresentation.select(.paywall(feature))
        showSettings = false
    }

    private func requestFirstLevelReaderStyleImporter(_ route: ReaderStyleImportRoute) {
        guard ReaderSettingsPresentationPolicy.requiresFirstLevelImporter else {
            readerStyleImportRoute = route
            return
        }
        readerSettingsDeferredPresentation.select(.styleImporter(route))
        showSettings = false
    }

    private func openReaderSettings() {
        settingsPreviewPassage = epubRenderer.engine.flatMap { engine in
            guard usesCoreTextEPUB, let page = currentPageBookmarkRange,
                  let text = engine.chapterText(forSpine: page.spineIndex) else { return nil }
            return ReaderSettingsPassage.starting(
                on: page, of: text, paragraphs: engine.chapterParagraphRanges(forSpine: page.spineIndex),
                title: chapterTitle(forSpineIndex: page.spineIndex).converted(to: settings.textConversion))
        }
        showSettings = true
    }

    /// Runs whatever the quick panel asked for, once its sheet is actually gone.
    private func presentDeferredQuickPanelRoute() {
        guard let route = quickPanelDeferredRoute else { return }
        quickPanelDeferredRoute = nil
        switch route {
        case .settings:
            openReaderSettings()
        case .paywall(let feature):
            paywallFeature = feature
        }
    }

    private func presentDeferredReaderSettingsRoute() {
        guard let route = readerSettingsDeferredPresentation.consumeAfterDismissal() else {
            return
        }
        switch route {
        case .styleImporter(let styleRoute):
            readerStyleImportRoute = styleRoute
        case .paywall(let feature):
            paywallFeature = feature
        }
    }

    func handleTouchAction(_ action: TouchAction) {
        // While 自動閱讀's panel is up the page behaves like the area outside
        // legado's `AutoReadDialog`: the first touch anywhere dismisses it and does
        // nothing else, whichever tap zone it landed in. Only the touch after that
        // means what the zone says.
        guard !consumeTapForAutoReadPanel() else { return }
        // With the menu up, a tap on a page- or chapter-turn zone only puts the menu
        // away, as in Apple Books and legado. A swipe still turns the page, and closes
        // the menu as it starts (`hideReaderChromeForPageTurn`).
        if showBars, action.readerCommand.turnsPage {
            hideReaderChromeForPageTurn()
            return
        }
        switch action.readerCommand {
        case .none:
            return
        case .toggleMenu:
            setReaderChromeVisible(!showBars)
        case .previousPage:
            goToPrevPage()
        case .nextPage:
            goToNextPage()
        case .previousChapter:
            guard canGoPrevChapter else { return }
            jumpToChapter(currentChapterIndex - 1)
        case .nextChapter:
            guard canGoNextChapter else { return }
            jumpToChapter(currentChapterIndex + 1)
        case .toggleBookmark:
            toggleCurrentPageBookmark()
        case .tableOfContents:
            showTOC = true
        case .changeSource:
            // Wherever the toolbar offers 換源 (feedback #80).
            guard canChangeModernSource else { return }
            showChangeSourceSheet = true
        }
    }

    private func performInitialLoad() {
        refreshInitialRestoreState()
        notifySourceStartRead()
        autoChangeSourceIfSourceMissing()
        guard let currentBook = book, currentBook.isOnline else {
            loadContent()
            return
        }

        // Repair only when metadata is genuinely missing: no TOC URL or no chapters.
        // Empty `runtimeVariables` is NOT a defect — most sources never set any, so gating
        // on it made `needsRepair` true on EVERY open of such a book, firing a background
        // `refreshOnlineBookMetadata(forceInfoRefresh: true)` that re-fetches the book info AND
        // re-traverses the whole multi-page TOC (serial, ~13s for 神魔/捞尸人). That refetch
        // contends with the opening chapter's 段評 fetch on the same per-source bridge/network,
        // dragging a ~3s first-chapter open out to ~10s — every single time. Runtime variables
        // that a source DOES need are captured per-chapter during content parse (runtimeBox),
        // not from this open-time repair, so dropping the check doesn't starve them.
        let needsRepair =
            (currentBook.bookSourceId != nil)
            && (
                (currentBook.tocURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                    || (currentBook.onlineChapters?.isEmpty != false)
            )

        guard needsRepair else {
            loadContent()
            return
        }

        // Bookshelf has chapters: open reader immediately, repair metadata in background —
        // at `.utility`, so the opening chapter's parse goes first on the source's bridge.
        if currentBook.onlineChapters?.isEmpty == false {
            loadContent()
            Task(priority: .utility) {
                _ = try? await store.refreshOnlineBookMetadata(
                    bookId: currentBook.id,
                    forceInfoRefresh: true,
                    bookSourceFetcher: dependencies.bookSourceFetcher,
                    offlineChapterStore: dependencies.offlineChapterStore,
                    positionStore: dependencies.readingPositionStore
                )
            }
        } else {
            // No chapters: open as soon as the first batch of TOC arrives, without waiting for the full TOC.
            // Except a book opening from its shelf progress (FB-179): that progress is a share of the
            // whole list, and a first page of a multi-page TOC would put it in the wrong chapter.
            let waitsForWholeList = opensFromShelfProgress
            Task {
                _ = try? await store.refreshOnlineBookMetadata(
                    bookId: currentBook.id,
                    forceInfoRefresh: true,
                    bookSourceFetcher: dependencies.bookSourceFetcher,
                    offlineChapterStore: dependencies.offlineChapterStore,
                    positionStore: dependencies.readingPositionStore,
                    onFirstChaptersReady: { repairedBook in
                        guard !waitsForWholeList,
                              repairedBook.id == currentBook.id, self.chapters.isEmpty else { return }
                        self.loadContent()
                    }
                )
                await MainActor.run {
                    if self.chapters.isEmpty {
                        loadContent()
                    }
                }
            }
        }
    }

    /// A TXT whose saved position counts in another device's chapter index
    /// (`TXTIndexIdentities`) opens at its start. The position stays saved as it is until a
    /// place is read to here.
    func openAtBookStartKeepingSavedPosition() {
        let start = CoreTextReadingPosition.chapterStart(0)
        savedCoreTextRestoreTarget = nil
        isApplyingCoreTextRestore = false
        // The session restored that other place before the index was known: scroll mode opens
        // from it, and a flush on the way to the background would save it as read here.
        readerSessionCoordinator?.send(.settlePage(position: start, pageIndex: nil, totalPages: nil, persist: false))
        setCoreTextExternalTarget(start)
        currentChapterIndex = 0
        scrollVisibleChapter = 0
        pendingScrollJumpTarget = nil
        progressTrace("openAtBookStartKeepingSavedPosition")
    }

    func refreshInitialRestoreState() {
        let fallback = CoreTextReadingPosition(spineIndex: currentChapterIndex, charOffset: 0)
        ensureReaderNavigator(initialPosition: fallback)
        guard let restored = readerSessionCoordinator?.restoreSync(),
              restored.source == .restored else {
            savedCoreTextRestoreTarget = nil
            isApplyingCoreTextRestore = false
            progressTrace("refreshInitialRestoreState source=none target=nil")
            return
        }

        // No position file here: the navigator hands back its opening fallback. An online book's
        // shelf progress, which syncs with the shelf, names the chapter instead (FB-179).
        let position = shelfProgressOpeningPosition() ?? restored.coreTextPosition
        savedCoreTextRestoreTarget = (position.spineIndex, max(0, position.charOffset), position.translationOffset)
        // The restore is asked for here, before the executor commits the pages it shows on the
        // way there (the saved chapter's 載入中 page among them). Declared only when the restore
        // settled (`settleCoreTextRestore`), those commits arrived first, and an open into a
        // chapter two or more past the start reported G2 every time (YD-HBA2-QUW3, FB-256).
        declarePositionIntent(for: .restored, target: position)
        setCoreTextExternalTarget(position)
        currentChapterIndex = position.spineIndex
        scrollVisibleChapter = position.spineIndex
        pendingScrollJumpTarget = position
        isApplyingCoreTextRestore = false
        progressTrace(
            "refreshInitialRestoreState source=positionStore target=(\(position.spineIndex),\(position.charOffset))"
        )
    }

    /// An online book with progress on the shelf but no saved position on this device opens at
    /// the chapter that progress names (`OnlineInitialChapterResolver.shelfProgressChapter`).
    /// After a reinstall the shelf comes back from iCloud before the position file can; the
    /// reader opened at chapter 1, and its first save went up over the synced position (FB-179).
    /// Nil while the chapter count is unknown (`totalChapterNum` is per device, set when the
    /// table of contents is stored), and once the book has a position file.
    func shelfProgressOpeningPosition() -> CoreTextReadingPosition? {
        guard opensFromShelfProgress, let book else { return nil }
        guard let chapter = OnlineInitialChapterResolver.shelfProgressChapter(
            currentPosition: book.currentPosition,
            totalChapterCount: book.totalChapterNum ?? 0
        ) else { return nil }
        return CoreTextReadingPosition(spineIndex: chapter, charOffset: 0)
    }

    /// The opening depends on the shelf's progress: an online book read on some device, with
    /// no position saved on this one.
    var opensFromShelfProgress: Bool {
        guard let book, book.isOnline, book.currentPosition > 0 else { return false }
        return dependencies.readingPositionStore.loadSync(for: book.id.uuidString) == nil
    }

    func applyInitialProgressIfNeeded() {
        // Scroll mode restores on the axis of the restore chapter's segment, which `scrollAxis` is the
        // book's until that segment is entered (`scrollBody`, which calls this again then).
        if effectiveScrollMode, epubRenderer.scrollSegmentIsPending { return }
        if effectiveScrollMode, scrollAxis == .vertical {
            // Every continuous source restores a character anchor in the scroll
            // host. A late paged-engine preload must not reassert the opening
            // position after the reader has already scrolled elsewhere.
            guard epubRenderer.scrollEngine != nil,
                  ReaderProgressSyncPolicy.canPublishIndexPosition(isTXT: isTXT, indexReady: txtIndexReady)
            else { return }
            if let target = savedCoreTextRestoreTarget {
                // Positions count spine items; an EPUB's `chapters` are its TOC entries (`spineChapters`).
                let position = CoreTextReadingPosition(spineIndex: max(0, min(target.chapterIndex, spineChapters.count - 1)),
                                                       charOffset: max(0, target.charOffset),
                                                       translationOffset: target.translationOffset)
                pendingScrollJumpTarget = position
                currentChapterIndex = position.spineIndex
                scrollVisibleChapter = position.spineIndex
                moveReaderSession(to: position, source: .restored, shouldPersist: false)
                finishCoreTextRestore(restoredSpine: position.spineIndex)
            }
            return
        }
        if let engine = epubRenderer.engine {
            progressTrace(
                "applyInitialProgress start enginePage=\(engine.currentPage) totalPages=\(engine.totalPages) target=\(savedCoreTextRestoreTarget.map { "(\($0.chapterIndex),\($0.charOffset))" } ?? "nil")"
            )

            if let target = savedCoreTextRestoreTarget,
               !isApplyingCoreTextRestore {
                isApplyingCoreTextRestore = true
                Task { @MainActor in
                    defer { self.isApplyingCoreTextRestore = false }
                    self.progressTrace("applyInitialProgress tryPreciseRestore requested=(\(target.chapterIndex),\(target.charOffset))")
                    let resolution = await self.openingRestore.resolve(
                        chapterCount: self.spineChapters.count,
                        preload: { spineIndex in _ = await engine.preloadChapter(at: spineIndex) },
                        pageIndex: { engine.pageIndex(for: $0) }
                    )
                    guard case let .restore(position, resolvedPage) = resolution else {
                        self.progressTrace("applyInitialProgress preciseRestore \(resolution == .unresolved ? "unresolved keepTarget" : "shown meanwhile")=(\(target.chapterIndex),\(target.charOffset))")
                        return
                    }
                    self.progressTrace("applyInitialProgress preciseRestore resolvedPage=\(resolvedPage) from=(\(position.spineIndex),\(position.charOffset))")
                    self.currentPage = resolvedPage
                    // Phase-2: binding writes are display-only; re-issue the position
                    // command so the executor corrects any estimated-page residual
                    // (previously the binding-vs-visible reconciler picked this up).
                    self.setCoreTextExternalTarget(position)
                    self.currentChapterIndex = position.spineIndex
                    self.settleCoreTextRestore(at: position, page: resolvedPage, engine: engine)
                }
                return
            }
            return
        }
    }

    /// The restore is on screen at `page`, reached by the restore's own resolution or by the
    /// executor settling there, whichever comes first. The reader's state takes the saved
    /// position — not the start of the page showing it — and the restore finishes.
    func settleCoreTextRestore(
        at position: CoreTextReadingPosition,
        page: Int,
        engine: any PageRenderingProvider
    ) {
        moveReaderSession(
            to: position,
            source: .restored,
            pageIndex: page,
            totalPages: engine.totalPages,
            shouldPersist: false
        )
        ensureChapterReady(chapterIndex: position.spineIndex)
        epubRenderer.updateCurrentPosition(globalPage: page, engine: engine)
        finishCoreTextRestore(restoredSpine: position.spineIndex)
    }

    /// The saved position is on screen, so the restore is no longer owed, and what waited on
    /// it runs now, once.
    func finishCoreTextRestore(restoredSpine: Int) {
        savedCoreTextRestoreTarget = nil
        isRestoringPosition = false
        alignToAdoptedNarration()
        openAtOpeningTOCTarget(restoredSpine: restoredSpine)
    }

    func handleScrollModeChanged(_ enabled: Bool) {
        let targetMode: ReaderDisplayMode = enabled ? .scroll : .paged
        // The mode switch carries the reader's own position; a 目錄 anchor still waiting stays behind.
        pendingScrollTOCEntry = nil
        let position: CoreTextReadingPosition
        if enabled {
            guard let pagedPosition = currentPagedReadingPositionForModeSwitch() else { return }
            position = pagedPosition
            moveReaderSession(to: position, source: .modeSwitch)
            currentChapterIndex = position.spineIndex
            scrollVisibleChapter = position.spineIndex
            pendingScrollJumpTarget = position
            ensureChapterReady(chapterIndex: position.spineIndex, priority: .jump)
        } else {
            pendingScrollJumpTarget = nil
            epubRenderer.leaveScrollSegment()
            position = readerSessionCoordinator?.state.location.coreTextPosition
                ?? CoreTextReadingPosition(spineIndex: scrollVisibleChapter, charOffset: 0)
            moveReaderSession(to: position, source: .modeSwitch)
            currentChapterIndex = position.spineIndex
            if let page = findChapterFirstPage(position.spineIndex), !usesCoreTextEPUB {
                currentPage = page
            }
        }

        submitReaderRefresh(
            intent: .modeActivation,
            settings: readerRenderSettings(for: targetMode),
            mode: targetMode,
            position: position
        )
    }

    func currentPagedReadingPositionForModeSwitch() -> CoreTextReadingPosition? {
        if let engine = epubRenderer.engine, usesCoreTextEPUB {
            return engine.readingPosition(forPage: currentPage)
                ?? CoreTextReadingPosition(
                    spineIndex: engine.charOffset(forPage: currentPage).spineIndex,
                    charOffset: engine.charOffset(forPage: currentPage).charOffset
                )
        }

        guard !allPages.isEmpty else { return nil }
        let page = allPages[min(currentPage, allPages.count - 1)]
        return CoreTextReadingPosition(spineIndex: page.chapterIndex, charOffset: 0)
    }

    // MARK: - Bottom Footer (overlay for slide/cover/tab modes)
    // Extracted to ReaderView+Footer.swift

    // MARK: - Inline Footer (curl mode: baked into page texture, moves with the page)
    // Extracted to ReaderView+Footer.swift

    // MARK: - TXT Vertical Scroll Mode
    // Extracted to ReaderView+TXTVerticalScroll.swift

    // MARK: - Top Bar
    // Extracted to ReaderView+Toolbars.swift

    // MARK: - Bottom Bar
    // Extracted to ReaderView+Toolbars.swift

    // MARK: - Source Change Sheet
    // Extracted to ReaderView+SourceChange.swift

    // MARK: - Logic
    // Extracted to ReaderView+Logic.swift

    // MARK: - Online Chapter Lazy Loading
    // Extracted to ReaderView+OnlineChapterLoading.swift

    // MARK: - Loading & Page Building
    // Extracted to ReaderView+PageBuilding.swift
}

/// One AI 查詞 card: the selected word, its sentence, and the assistant launch that
/// 繼續問 AI opens for the same selection.
struct ReaderDictionaryRoute: Identifiable {
    let id = UUID()
    let term: String
}

struct ReaderWordLookupRoute: Identifiable {
    let id = UUID()
    let term: String
    let context: String
    /// Nil when the word is in a translation (整章翻譯): the assistant cites the book, and a
    /// translation has no place in it.
    let launch: AIReadingLaunch?
}

/// 全書搜尋's sheet. The words travel with it: kept in a state of their own, set as the sheet was
/// asked for, the first sheet was built from the render before and opened without them (FB-394;
/// `SheetStateSnapshotTests`).
struct ReaderBookSearchRoute: Identifiable {
    let id = UUID()
    /// The selection's words; empty when 搜尋 was opened without one.
    var query = ""
}

/// AI 助手's sheet. What to do travels with it, for the reason `ReaderBookSearchRoute` gives.
struct ReaderAIAssistantRoute: Identifiable {
    let id = UUID()
    /// Nil when the assistant was opened from 更多. Changes under the open sheet once the
    /// selection is found in the gathered source text.
    var launch: AIReadingLaunch?
}
