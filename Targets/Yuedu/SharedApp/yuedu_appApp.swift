import YueduCoreText
import SwiftUI
import GoogleSignIn

@main
struct yuedu_appApp: App {
    @UIApplicationDelegateAdaptor(RSSAppNotificationDelegate.self) private var rssNotificationDelegate
    // The app's own store is the only one that takes over the reading modes older builds
    // kept in UserDefaults, the only one whose removed books leave their names in
    // 搜索's 最近閱讀, and the only one whose opened books feed AI 推薦's genres.
    @StateObject private var bookStore = BookStore(
        legacyReaderSettingsDefaults: .standard,
        offShelfReadRecordsDefaults: .standard,
        readingGenres: ReadingGenreRecorder.shared
    )
    @StateObject private var subscriptionStore = SubscriptionStore.shared
    @StateObject private var bookSourceDeepLinkHandler = BookSourceDeepLinkHandler()
    @Environment(\.scenePhase) private var scenePhase
    /// Set when the scene reaches the background, consumed by the next `.active`: only a
    /// return from the background merges with the cloud. `.active` also follows every
    /// `.inactive` — Control Center, a system alert, the app switcher left open — and none of
    /// those is a time another device can have moved the reading on.
    @State private var resumesFromBackground = false
    /// Set by launch, whose own sync-then-refresh (`syncThenRefreshChapters`) owns the first
    /// chapter check; consumed by the first `.active`, which would otherwise start the check
    /// at once — beside the launch sync, while it is still on its way — and take the
    /// throttle's allowance from the one ordered after it.
    @State private var launchOwnsChapterRefresh = false

    #if DEBUG
    /// UI-test hook: imports the Documents-relative EPUB named by
    /// `-auto-import-epub` once (idempotent — skips when already on the shelf). An absolute
    /// path is taken as it is: a UI test writes its own book beside it on the simulator.
    @MainActor
    private static func runAutoImportIfNeeded(bookStore: BookStore) async {
        guard let filename = autoImportFilename else { return }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = filename.hasPrefix("/") ? URL(fileURLWithPath: filename) : docs.appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: url.path) else {
            AppLogger.error("AUTO-IMPORT file missing", context: ["path": url.path])
            return
        }
        // Skip if already imported (same filename) to keep the shelf stable.
        let exists = bookStore.books.contains { $0.contentFilename == filename }
            || bookStore.books.contains { $0.title.contains("红楼梦") }
            || autoImportTitle.map { title in bookStore.books.contains { $0.title == title } } == true
        if exists { return }
        do {
            // The generic importer, not importEpub: the same flag has to seed
            // .cbz manga and .pdf for the screenshot harness, and it already
            // dispatches on the extension.
            _ = try await LocalBookImportService.importBook(
                at: url, title: autoImportTitle, author: autoImportAuthor, store: bookStore)
        } catch {
            AppLogger.error("AUTO-IMPORT failed", error: error)
        }
    }

    nonisolated private static var autoImportFilename: String? {
        argument(after: "-auto-import-epub")
    }

    /// Comics and PDFs take their title from the filename and leave the author
    /// blank, which reads as "Unknown" on the shelf. These let the harness seed
    /// the real ones.
    nonisolated private static var autoImportTitle: String? { argument(after: "-auto-import-title") }
    nonisolated private static var autoImportAuthor: String? { argument(after: "-auto-import-author") }

    nonisolated private static func argument(after flag: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: flag),
              args.indices.contains(idx + 1) else { return nil }
        return args[idx + 1]
    }
    #endif

    init() {
        // First statement on purpose: this relocates books_meta.json, book_sources.json,
        // covers and the caches out of the now user-visible Documents directory, and
        // every store below reads from the new locations. A launch that touched a store
        // before this ran would come up with an empty shelf.
        StorageMigration.runIfNeeded()
        // Immediately after the migration and before anything else can log: every
        // `AppLogger` call from here on is captured for 設定 → 診斷與回報, and the
        // session record is what tells the next launch whether this one survived.
        DiagnosticLog.shared.beginSession()
        // Books imported before `BookFileProtection.copy` kept the class of the app they came
        // from; one that locks with the device crashes 朗讀 behind the lock screen. Off main:
        // it lists Documents, and nothing waits on it.
        Task.detached(priority: .utility) { BookFileProtection.relaxExistingFiles() }
        // Before any source script can ask for it: `java.deviceID()` runs on the JS queue,
        // and `UIDevice` can only be read here, on main.
        DeviceIdentity.captureAtLaunch()
        // Before the scene connects: every scene-settings update after that looks up two
        // SpringBoard classes by Swift name, and each miss searches the whole binary.
        SpringBoardSceneExtensionLookup.install()
        #if DEBUG
        // Isolate first-install / upgrade UI cases without clearing the reader's books.
        if ProcessInfo.processInfo.arguments.contains("-reset-public-library-explore") {
            UserDefaults.standard.removeObject(forKey: ExploreSettings.modeKey)
        }
        // Reading settings as the launch arguments give them (`-yd_scroll_mode`,
        // `-yd_page_turn_style`, …). Since 排版生效範圍 (2026-09-28) the reader wears the
        // shared and per-theme stores over those keys, so a value an earlier run left there
        // (a scroll-mode test's) would win. Emptied, the next read captures them from the keys.
        if ProcessInfo.processInfo.arguments.contains("-reset-reading-settings") {
            for key in GlobalSettings.readingSettingsStoreKeys + [GlobalSettings.readingSettingSyncRecordsKey] {
                UserDefaults.standard.removeObject(forKey: key)
                // Only the app's own domain empties. A simulator can also hold the app's keys in
                // its device-level preferences (`simctl spawn … defaults write` without the
                // container path), which the app reads beneath its own and cannot write: the
                // store stays worn and the launch arguments lose. An iPhone 18 Pro Max kept a
                // paged setup there, and the 上下滑動 tests opened a paged reader (2026-10-21).
                if UserDefaults.standard.object(forKey: key) != nil {
                    AppLogger.error("-reset-reading-settings: \(key) is still set by another defaults domain; reading settings will not follow the launch arguments")
                }
            }
        }
        // 資源庫's first-launch card, shown again.
        if ProcessInfo.processInfo.arguments.contains("-reset-library-notice") {
            UserDefaults.standard.removeObject(forKey: LibraryTabRoot.noticeDismissedKey)
        }
        // The home as a new install sees it: no saved sections, 範圍 全部, no 聚合設定. Before
        // anything reads `HomePageStore.shared` or `AggregationSettingsStore.shared`.
        if ProcessInfo.processInfo.arguments.contains("-reset-explore-home") {
            for key in [ExploreSettings.scopeKey, AggregationSettingsStore.defaultsKey,
                        ExploreSettings.legacyLandingKey, HomePageStore.defaultsRhythmKey,
                        HomePageStore.defaultsStoreKey, HomePageStore.defaultsGenresKey] {
                UserDefaults.standard.removeObject(forKey: key)
            }
            for name in ["explore_home.json", "custom_explore_pages.json"] {
                let file = StorageLocations.applicationSupportRoot.appendingPathComponent(name)
                do {
                    if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                } catch {
                    AppLogger.error("Explore home reset failed: \(error)")
                }
            }
        }
        // A home of the test's own sections, written where `HomePageStore` reads it: after the
        // reset above, so the two together give exactly this page.
        if let path = Self.argument(after: "-explore-home-file") {
            let file = StorageLocations.applicationSupportRoot.appendingPathComponent("explore_home.json")
            do {
                try Data(contentsOf: URL(fileURLWithPath: path)).write(to: file, options: .atomic)
            } catch {
                AppLogger.error("-explore-home-file: \(path) was not written as the home: \(error)")
            }
        }
        // A shelf of the test's own, before anything reads `BookStore.shared`.
        if let layout = Self.argument(after: "-seed-shelf") {
            BookStoreTestSeed.writeShelf(layout)
        }
        if let path = Self.argument(after: "-seed-local-book") {
            BookStoreTestSeed.writeLocalBook(from: path)
        }
        // AI 推薦 as before its first run (8f): no stored list, so the row offers 產生推薦.
        if ProcessInfo.processInfo.arguments.contains("-reset-ai-recommendations") {
            do {
                if FileManager.default.fileExists(atPath: AIRecommendationStore.directory.path) {
                    try FileManager.default.removeItem(at: AIRecommendationStore.directory)
                }
            } catch {
                AppLogger.error("AI recommendations reset failed: \(error)")
            }
        }
        // A custom page saved before 5d-4, chosen as the old 首屏頁面, for the move into 首頁配置.
        if ProcessInfo.processInfo.arguments.contains("-seed-custom-explore-page") {
            LegacyCustomExplorePages.seedForTesting()
        }
        // A feed with two articles, for 訂閱的最新文章 (unified library 5g).
        if ProcessInfo.processInfo.arguments.contains("-seed-rss-articles") {
            RSSStore.shared.seedForTesting()
        } else {
            RSSStore.shared.removeTestSeed()
        }
        #endif
        // First launch only, and only once the library is read: the read runs off the main
        // thread now, and evaluating `sources` here used to read the whole file inline on
        // every launch just to pass an argument that is ignored after the first.
        BookSourceStore.shared.whenLoaded { library in
            ExploreMode.initializeIfNeeded(
                hasImportedSources: !library.isEmpty || BookSourceStore.shared.contentsWereLost)
        }
        _ = ExploreTabModel.shared
        #if DEBUG
        // UI tests pose as a storefront (`-debug-storefront-country CHN`) instead of reading
        // the App Store's, which the simulator cannot change.
        if let country = UserDefaults.standard.string(forKey: "debug-storefront-country") {
            PublicLibraryAvailability.shared.receive(countryCode: country)
        } else {
            PublicLibraryAvailability.shared.start()
        }
        #else
        PublicLibraryAvailability.shared.start()
        #endif
        // Frees the retired semantic-search model's ~258 MB on devices that had downloaded it.
        Task.detached(priority: .utility) { AIRetiredEmbeddingCleanup.run() }
        #if DEBUG
        // EPUB rollout remains Legacy. The separate Simulator-only interaction
        // hook lives in EPUBPageRenderer; old -browser-mode arguments stay inert.
        // `-browser-overlay` is read by `BrowserLayoutFeature.showDebugOverlay` itself.
        let args = ProcessInfo.processInfo.arguments
        // UI-test automation: `-auto-import-epub <filename>` (relative to
        // Documents) imports the book once at launch (see runAutoImportIfNeeded).
        _ = args.contains("-auto-import-epub")
        // Launch banner: confirms the running binary + engine mode + flags.
        BrowserLayoutDeviceDiagnostic.log(
            .launch, spine: -1, generation: -1,
            message: "app commit=\(BrowserLayoutDeviceDiagnostic.commitSHA) build=\(BrowserLayoutDeviceDiagnostic.buildDate) "
                + "mode=\(BrowserLayoutFeature.mode) overlay=\(BrowserLayoutFeature.showDebugOverlay) "
                + "browserEnabled=\(BrowserLayoutFeature.browserEnabled)"
        )
        #endif
        UserFontStorageManager.shared.removeSupersededCopies(keeping: GlobalSettings.shared.userFonts)
        UserFontStorageManager.shared.registerAllOnLaunch()
        GlobalSettings.shared.validateGlobalFontSelection()
        GlobalSettings.shared.loadInitialReaderStyleAssetRevision()
    }

    /// Presents the book-source import sheet whenever the deep-link handler
    /// is in any non-`.idle` phase. Dismiss is driven by `finish()` /
    /// `cancel()`, which flip back to `.idle` and let SwiftUI animate the sheet
    /// down naturally instead of fighting a separate `isPresented` flag.
    private var bookSourceImportSheetBinding: Binding<Bool> {
        Binding(
            get: { TestFlightAccessController.shared.state.allowsUse && bookSourceDeepLinkHandler.phase != .idle },
            set: { presented in
                if !presented, bookSourceDeepLinkHandler.phase != .idle {
                    bookSourceDeepLinkHandler.finish()
                }
            }
        )
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-continuous-scroll-gesture-test") {
                    ContinuousScrollGestureFixture()
                } else if ProcessInfo.processInfo.arguments.contains(AIChatDesignFixture.launchArgument) {
                    AIChatDesignFixture()
                } else if ProcessInfo.processInfo.arguments.contains(HomeDesignFixture.launchArgument) {
                    HomeDesignFixture()
                } else {
                    ContentView()
                }
                #else
                ContentView()
                #endif
            }
                .environmentObject(bookStore)
                .environment(bookStore.filledCovers)
                .environmentObject(subscriptionStore)
                .environment(\.appDependencies, .live)
                #if DEBUG
                .task {
                    await Self.runAutoImportIfNeeded(bookStore: bookStore)
                }
                #endif
                .onOpenURL { incomingURL in
                    if incomingURL.isFileURL {
                        guard TestFlightAccessController.shared.state.allowsUse else { return }
                        let importer = SharedImportQueueDrainer.shared
                        // A cold-launch URL may arrive before onAppear binds stores.
                        importer.bind(bookStore: bookStore)
                        Task { await importer.openFile(incomingURL) }
                        return
                    }
                    // Google Sign-In OAuth callback: hand off first so a Google
                    // sign-in round-trip completes. `handle(_:)` returns false
                    // for non-Google URLs, in which case we route to book-source
                    // import. Routing one concern per URL keeps a deep link from
                    // accidentally invoking both handlers.
                    if GIDSignIn.sharedInstance.handle(incomingURL) {
                        return
                    }
                    handleImportLink(incomingURL)
                }
                // A source script's `java.openUrl(legado://…)` (legado-E opens its importer
                // directly). Routed here rather than through the system: another installed
                // app can claim the `legado` scheme.
                .onReceive(NotificationCenter.default.publisher(for: .sourceRequestedImportLink)) { note in
                    guard let url = note.userInfo?["url"] as? URL else { return }
                    handleImportLink(url)
                }
                .sheet(isPresented: bookSourceImportSheetBinding) {
                    BookSourceImportConfirmSheet(handler: bookSourceDeepLinkHandler)
                }
                .onAppear {
                    CoreTextFontRegistrationService.cleanupStaleTemporaryFonts()
                    // Remove the retired discover-page cache directory written by
                    // earlier test builds; nothing reads it anymore. No-op once gone.
                    Task.detached(priority: .background) {
                        let dir = FileManager.default
                            .urls(for: .documentDirectory, in: .userDomainMask)[0]
                            .appendingPathComponent("discover_cache")
                        try? FileManager.default.removeItem(at: dir)
                    }
                    // Bind the book store before the auth listener fires, so the
                    // first post-launch sync (triggered by the listener) sees it.
                    FirestoreSyncManager.shared.bind(bookStore: bookStore)
                    ICloudSyncManager.shared.bind(bookStore: bookStore)
                    SharedImportQueueDrainer.shared.bind(bookStore: bookStore)
                    WebDAVManager.shared.bind(bookStore: bookStore)
                    LocalBackupManager.shared.bind(bookStore: bookStore)
                    DiagnosticScale.publish(bookStore: bookStore, reason: "launch")
                    // What an earlier 清除封面快取 deleted, or a cover download that failed then
                    // (feedback #116).
                    Task(priority: .utility) { await bookStore.restoreMissingCovers() }
                    // Caches over the cap in 快取管理 lose their least recently used first
                    // (feedback #47, #129): checked now, then as cache writes add up.
                    CacheAutoCleaner.shared.bind(
                        CacheManagementService(coverOwner: bookStore, retentionOwner: bookStore)
                    )
                    CacheAutoCleaner.shared.requestCheck(reason: "launch")
                    _ = FirebaseAuthManager.shared
                    Task {
                        await AppDependencies.live.offlineDownloadManager
                            .reconcileInterruptedDownloads(store: bookStore)
                    }
                    // Before anything runs a source: `java.startBrowser(Await)` opens its page
                    // through this from any script — search, a chapter, 書源驗證.
                    SourceBrowserPresenter.install()
                    // Prime the WebView cookie mirror before the first source request
                    // needs it, so no fetch pays a cold WebKit round trip.
                    WebViewCookieMirror.shared.start()
                    // Web logins saved by 3.0.3 and earlier carry every site's cookies (FB-312).
                    BookSourceStore.shared.whenLoaded { library in
                        let voices = GlobalSettings.shared.importedTTSSources
                        Task(priority: .utility) {
                            await SourceWebLoginCookies.repairOnce(bookSources: library, ttsSources: voices)
                        }
                    }
                    // Finish any book-source imports the Share Extension queued
                    // (it can only stash the payload; the merge must happen here).
                    Task { await SharedImportQueueDrainer.shared.drain() }
                    // The download Live Activity's pause button records a request rather than
                    // calling the downloader; this is the end that applies it.
                    DownloadActivityCommandApplier.start(
                        store: bookStore,
                        manager: AppDependencies.live.offlineDownloadManager
                    )
                    #if DEBUG
                    DownloadActivityDebugHarness.startIfRequested()
                    #endif
                    // Unified library 2d: WebDAV libraries index in the foreground, on Wi-Fi.
                    NetworkPathMonitor.shared.start()
                    // The phase is set here, now, and by every change below; never after the
                    // attach below, which awaits and would overwrite a newer phase with this one.
                    WebDAVIndexCoordinator.shared.setActive(scenePhase == .active)
                    Task { await WebDAVIndexCoordinator.shared.attach(store: bookStore.remoteRecords) }
                    // Unified library 3d: empty covers and descriptions fill in the foreground, on Wi-Fi.
                    bookStore.metadataFill.setActive(scenePhase == .active)
                    // The image reader follows the source's declared type; books an image-only
                    // chapter moved there through 3.0.2 go back (feedback #251).
                    BookSourceStore.shared.whenLoaded { [bookStore] _ in
                        Task { await bookStore.returnTextDeclaredComicsToTextReader() }
                    }
                    // Seamless iCloud: merge with the cloud on launch, then look for new chapters.
                    launchOwnsChapterRefresh = true
                    syncThenRefreshChapters(syncReason: GlobalSettings.shared.iCloudAutoSync ? "launch" : nil)
                }
        }
        // On the scene, not on the window's content: SwiftUI does not update a view out of the
        // window, and UIKit's `.fullScreen` took the content out of it — on the content, this
        // never heard the app reach the background while the Open In reader was up. The app's
        // full-screen presentations now leave the content in place (`coversFullScreen()`), but
        // what the app does on leaving it does not hang on that. The scene's first `.active`
        // still comes after the content's `onAppear` (iOS 17.5 and 27.1, 2026-11-02), so what
        // `onAppear` binds is bound by then.
        .onChange(of: scenePhase) { _, newPhase in
            MainThreadMonitor.shared.notePhase(String(describing: newPhase))
            // Named so a stall on the way into the background says whether this
            // handler was it: the field's background stalls all read "no
            // instrumented span" (MainThreadStall, 3.0.0 (129)).
            SourcePerfTrace.span("scene.phase.\(newPhase)", thresholdMs: 5) {
                WebDAVIndexCoordinator.shared.setActive(newPhase == .active)
                bookStore.metadataFill.setActive(newPhase == .active)
                // Diagnostics session bookkeeping: reaching the background is
                // this app's definition of "survived", and is also the last
                // reliable moment to get buffered log lines onto disk.
                switch newPhase {
                case .background:
                    resumesFromBackground = true
                    DiagnosticLog.shared.noteEnteredBackground()
                    // Book-source persistence moved off the main thread to stop iCloud
                    // sync blowing the scene-update watchdog; the cost is that a save
                    // issued moments ago may still be in flight. This is the last
                    // reliable moment to let it land.
                    BookSourceStore.shared.flushPendingWrites()
                    SourcePerfTrace.span("openIn.inbox.clean", thresholdMs: 5) {
                        SharedImportQueueDrainer.shared.removeOpenInCopies()
                    }
                    DiagnosticScale.publish(bookStore: bookStore, reason: "background")
                    // Here, not in the app delegate: in a scene-based app UIKit never
                    // calls `applicationDidEnterBackground`, so the badge and the next
                    // RSS refresh were only ever set at launch.
                    RSSNotificationManager.shared.updateBadge(unreadCount: RSSStore.shared.totalUnreadCount())
                    RSSBackgroundRefresh.shared.schedule()
                    // Its backup starts in a task, after this handler has queued the shelf
                    // save below, and waits for queued writes to land
                    // (`BookStore.queuedWritesLanded`).
                    WebDAVAutoSync.shared.sceneEnteredBackground()
                case .active:
                    DiagnosticLog.shared.noteBecameActive()
                    WebDAVAutoSync.shared.sceneBecameActive()
                default: break
                }
                // Inactive, not only background: the app switcher kills the app
                // while it is inactive, before a debounced shelf save has run.
                if newPhase != .active { bookStore.flushPendingMetadataSave() }
                // Pick up sources shared while the app was backgrounded.
                if newPhase == .active {
                    Task { await subscriptionStore.refreshAllEntitlements() }
                    Task { await subscriptionStore.reloadProductsIfStorefrontChanged() }
                    Task { await PublicLibraryAvailability.shared.refresh() }
                    Task { await SharedImportQueueDrainer.shared.drain() }
                    // A button tap while the app was suspended is waiting in the queue.
                    Task { await DownloadActivityCommandApplier.drainObserved() }
                    Task {
                        await AppDependencies.live.offlineDownloadManager
                            .reconcileInterruptedDownloads(store: bookStore)
                    }
                    // Back from the background, merge with the cloud before the book on
                    // screen is read on: another device may have moved it on while this
                    // one was suspended, unaware (feedback #6: read to 15% on an
                    // iPhone, the iPad that had only been suspended opened chapter 1).
                    // Returning to the foreground also checks online books for new
                    // chapters (throttled). Cold launch already kicked one off in
                    // onAppear, after its sync; the first `.active` leaves it to that.
                    let syncReason = resumesFromBackground && GlobalSettings.shared.iCloudAutoSync
                        ? "foreground" : nil
                    resumesFromBackground = false
                    let launchRefreshes = launchOwnsChapterRefresh
                    launchOwnsChapterRefresh = false
                    if syncReason != nil || !launchRefreshes {
                        syncThenRefreshChapters(syncReason: syncReason)
                    }
                }
                // Seamless iCloud: push/merge when leaving the app, in background time.
                if newPhase == .background, GlobalSettings.shared.iCloudAutoSync {
                    ICloudSyncManager.shared.syncOnTheWayToTheBackground()
                }
            }
        }
    }

    /// A module link or a source-import link, from the system (`onOpenURL`) or from a source's
    /// `java.openUrl`; anything else is ignored.
    private func handleImportLink(_ url: URL) {
        guard TestFlightAccessController.shared.state.allowsUse else { return }
        if case .module(let address) = BookSourceImportDeepLink.target(from: url) {
            RuleModuleLinkPresenter.present(address)
            return
        }
        bookSourceDeepLinkHandler.handle(url: url)
    }

    /// The iCloud sync named by `syncReason` (none when nil), and the automatic chapter check
    /// after it — never side by side. The sync applies the shelf it merged only if the shelf
    /// did not change during the round trip (`BookStore.snapshotForSync`), and the check
    /// changes every online book it finds new chapters for: run together, it voided the very
    /// merge that brings another device's reading progress, which then waited for a later
    /// sync. `metadataFill` changes the shelf in the foreground too and is not ordered here.
    private func syncThenRefreshChapters(syncReason: String?) {
        Task {
            if let syncReason {
                do {
                    try await ICloudSyncManager.shared.sync(reason: syncReason)
                } catch {
                    AppLogger.sync("sync(\(syncReason)) ended: \(error.localizedDescription)", level: .notice)
                }
            }
            // `.utility`: this walks every online book's table of contents through
            // its source's bridge, and a chapter the reader opens meanwhile must
            // not wait behind it (`BookSourceSession`'s turn queue).
            Task(priority: .utility) {
                await ChapterUpdater.refreshAll(bookStore: bookStore, auto: true)
            }
        }
    }
}

// MARK: - Auto-Update Latest Chapters

/// When the last automatic "check for new chapters" ran, kept across launches.
///
/// It used to be a static in memory, so every cold launch re-walked every online book's
/// table of contents however recently the last launch had — the field timeline showed two
/// full refreshes (and two 90 s CPU exceptions) seven minutes apart, one per launch.
struct AutoRefreshThrottle {
    static let defaultsKey = "yd_last_auto_chapter_refresh"
    let defaults: UserDefaults
    let minimumInterval: TimeInterval

    /// True, and records `now`, when the last refresh is older than the interval. A stored
    /// time in the future (the clock was moved back) does not block refreshing forever.
    func consume(now: Date = Date()) -> Bool {
        if let last = defaults.object(forKey: Self.defaultsKey) as? Date,
           last <= now, now.timeIntervalSince(last) < minimumInterval {
            return false
        }
        defaults.set(now, forKey: Self.defaultsKey)
        return true
    }
}

/// At most one "check for new chapters" pass at a time.
///
/// A pass walks every online book's table of contents a few at a time, so on a large shelf it
/// outlives the throttle window: on 3.0.0 (140) a 258-book shelf took 25–67 min from start to
/// end (suspensions included), and every return to the foreground after five minutes started
/// another pass beside the running one — five at once, each refetching the same lists.
@MainActor
final class ChapterRefreshPass {
    private var running: Task<Void, Never>?

    /// Runs `pass` when none is running and `admit` allows it. While one runs, nothing new
    /// starts: an automatic check returns at once, the running pass already covers it; a
    /// pull-to-refresh (`waitForRunning`) waits for that pass, so its spinner lasts until the
    /// check it asked for is done.
    func run(
        waitForRunning: Bool,
        admit: () -> Bool = { true },
        _ pass: @escaping @Sendable () async -> Void
    ) async {
        if let running {
            if waitForRunning { await running.value }
            return
        }
        guard admit() else { return }
        // Detached: the walk stays off the main thread, at the caller's priority (`.utility`
        // for the automatic check, so a chapter the reader opens is not queued behind it).
        let task = Task.detached(priority: Task.currentPriority) { await pass() }
        running = task
        await task.value
        running = nil
    }
}

enum ChapterUpdater {
    @MainActor private static let pass = ChapterRefreshPass()

    /// Returns true (and records the time) when an automatic refresh is allowed
    /// under the throttle window; false when one ran too recently. Manual
    /// pull-to-refresh bypasses it.
    @MainActor private static func consumeAutoRefreshAllowance() -> Bool {
        AutoRefreshThrottle(defaults: .standard, minimumInterval: AppConfig.autoRefreshMinInterval).consume()
    }

    /// Scans all online books on the bookshelf and refreshes their table of contents (adds new chapters).
    /// - Parameter auto: `true` for launch / foreground refreshes (throttled by
    ///   `AppConfig.autoRefreshMinInterval`); `false` for explicit pull-to-refresh,
    ///   which always runs. Either way only one pass runs at a time (`ChapterRefreshPass`).
    @MainActor static func refreshAll(bookStore: BookStore, auto: Bool = false) async {
        await pass.run(waitForRunning: !auto, admit: { !auto || consumeAutoRefreshAllowance() }) {
            await refreshEveryOnlineBook(bookStore: bookStore, auto: auto)
        }
    }

    private static func refreshEveryOnlineBook(bookStore: BookStore, auto: Bool) async {
        // Every refreshed book looks its source up on the main thread; wait for the library
        // read here, off it, rather than there. Without it only a module's book can be asked.
        let sourcesAreRead = await BookSourceStore.shared.readIfNeeded()
        let onlineBooks = await MainActor.run {
            bookStore.books.filter { $0.isOnline && (sourcesAreRead || $0.module != nil) }
        }
        guard !onlineBooks.isEmpty else { return }
        // Bracketed in the Crashlytics log: a hang, CPU or disk-write report that arrives
        // during or after it shows the refresh was running and how big it was.
        let started = SourcePerfTrace.now
        CrashContext.breadcrumb("refresh.all start books=\(onlineBooks.count) auto=\(auto)")
        defer {
            CrashContext.breadcrumb(
                "refresh.all end books=\(onlineBooks.count) ms=\(Int((SourcePerfTrace.now - started) * 1000))"
            )
        }

        // legado-E / MD3: each listening source among the refreshed books hears the refresh start
        // and end (`SourceCallBack.START_SHELF_REFRESH` / `END_SHELF_REFRESH`).
        await MainActor.run { SourceCallBackService.notifyShelfRefresh(.startShelfRefresh, books: onlineBooks) }

        let maxConcurrentTasks = AppConfig.startupRefreshMaxConcurrentTasks
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<min(maxConcurrentTasks, onlineBooks.count) {
                group.addTask {
                    await refreshBook(book: onlineBooks[i], bookStore: bookStore)
                }
            }
            
            var index = maxConcurrentTasks
            for await _ in group {
                if index < onlineBooks.count {
                    let nextBook = onlineBooks[index]
                    group.addTask {
                        await refreshBook(book: nextBook, bookStore: bookStore)
                    }
                    index += 1
                }
            }
        }
        await MainActor.run { SourceCallBackService.notifyShelfRefresh(.endShelfRefresh, books: onlineBooks) }
    }

    private static func refreshBook(book: ReadingBook, bookStore: BookStore) async {
        do {
            let needInfoRefresh = (book.tocURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                || (book.totalChapterNum ?? 0) == 0
            _ = try await bookStore.refreshOnlineBookMetadata(
                bookId: book.id,
                forceInfoRefresh: needInfoRefresh,
                bookSourceFetcher: AppDependencies.live.bookSourceFetcher,
                offlineChapterStore: AppDependencies.live.offlineChapterStore,
                positionStore: AppDependencies.live.readingPositionStore
            )
        } catch {
            AppLogger.network(
                "Failed to auto-update book TOC",
                error: error,
                context: ["bookId": book.id.uuidString, "title": book.title]
            )
        }
    }
}
