import AppKit
import FirebaseAuth
import FirebaseCore
import Foundation
import UserNotifications

/// What the app does around its windows: at launch, when it comes to the front and when it leaves
/// it. The same steps, in the same order, as the iOS app's (`yuedu_appApp`), without what only a
/// phone has.
@MainActor
final class MacAppLaunch {
    private let library: BookStore
    private var started = false
    /// Its own sync-then-refresh owns the first chapter check (`syncThenRefreshChapters`).
    private var launchOwnsChapterRefresh = false
    private var wasInBackground = false

    init(library: BookStore) { self.library = library }

    /// Before any store exists: the stores read what these leave behind.
    static func prepare() {
        StorageMigration.runIfNeeded()
        DiagnosticLog.shared.beginSession()
        DeviceIdentity.captureAtLaunch()
        MacFirebase.configure()
        MetricKitDiagnosticReporter.shared.start()
        CrashContext.identifyInstall()
        MainThreadMonitor.shared.start()
        BookSourceStore.shared.whenLoaded { library in
            ExploreMode.initializeIfNeeded(
                hasImportedSources: !library.isEmpty || BookSourceStore.shared.contentsWereLost)
        }
        _ = ExploreTabModel.shared
        #if DEBUG
        if let country = UserDefaults.standard.string(forKey: "debug-storefront-country") {
            PublicLibraryAvailability.shared.receive(countryCode: country)
        } else {
            PublicLibraryAvailability.shared.start()
        }
        #else
        PublicLibraryAvailability.shared.start()
        #endif
        UserFontStorageManager.shared.removeSupersededCopies(keeping: GlobalSettings.shared.userFonts)
        UserFontStorageManager.shared.registerAllOnLaunch()
        GlobalSettings.shared.validateGlobalFontSelection()
        GlobalSettings.shared.loadInitialReaderStyleAssetRevision()
    }

    /// Once the app has finished launching.
    func start() {
        guard !started else { return }
        started = true
        CrashContext.breadcrumb("app launch (build \(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"))")
        CoreTextFontRegistrationService.cleanupStaleTemporaryFonts()
        RSSNotificationManager.shared.start()
        // Bound before the auth listener fires: the first sync after launch needs the shelf.
        if MacFirebase.hasProject { FirestoreSyncManager.shared.bind(bookStore: library) }
        ICloudSyncManager.shared.bind(bookStore: library)
        SharedImportQueueDrainer.shared.bind(bookStore: library)
        WebDAVManager.shared.bind(bookStore: library)
        LocalBackupManager.shared.bind(bookStore: library)
        DiagnosticScale.publish(bookStore: library, reason: "launch")
        let library = library
        Task(priority: .utility) { await library.restoreMissingCovers() }
        CacheAutoCleaner.shared.bind(CacheManagementService(coverOwner: library, retentionOwner: library))
        CacheAutoCleaner.shared.requestCheck(reason: "launch")
        _ = FirebaseAuthManager.shared
        Task {
            await AppDependencies.live.offlineDownloadManager.reconcileInterruptedDownloads(store: library)
        }
        SourceBrowserPresenter.install()
        WebViewCookieMirror.shared.start()
        BookSourceStore.shared.whenLoaded { sources in
            let voices = GlobalSettings.shared.importedTTSSources
            Task(priority: .utility) {
                await SourceWebLoginCookies.repairOnce(bookSources: sources, ttsSources: voices)
            }
        }
        NetworkPathMonitor.shared.start()
        WebDAVIndexCoordinator.shared.setActive(NSApp.isActive)
        Task { await WebDAVIndexCoordinator.shared.attach(store: library.remoteRecords) }
        library.metadataFill.setActive(NSApp.isActive)
        BookSourceStore.shared.whenLoaded { _ in
            Task { await library.returnTextDeclaredComicsToTextReader() }
        }
        launchOwnsChapterRefresh = true
        syncThenRefreshChapters(syncReason: GlobalSettings.shared.iCloudAutoSync ? "launch" : nil)
    }

    /// The app came to the front, at launch too.
    func becameActive() {
        MainThreadMonitor.shared.notePhase("active")
        WebDAVIndexCoordinator.shared.setActive(true)
        library.metadataFill.setActive(true)
        DiagnosticLog.shared.noteBecameActive()
        WebDAVAutoSync.shared.sceneBecameActive()
        let library = library
        Task { await SubscriptionStore.shared.refreshAllEntitlements() }
        Task { await PublicLibraryAvailability.shared.refresh() }
        Task {
            await AppDependencies.live.offlineDownloadManager.reconcileInterruptedDownloads(store: library)
        }
        let syncReason = wasInBackground && GlobalSettings.shared.iCloudAutoSync ? "foreground" : nil
        wasInBackground = false
        let launchRefreshes = launchOwnsChapterRefresh
        launchOwnsChapterRefresh = false
        if syncReason != nil || !launchRefreshes { syncThenRefreshChapters(syncReason: syncReason) }
    }

    /// Another app came to the front. The app goes on running, unlike an iPhone's in the
    /// background, but this is the time to have everything on disk and with the cloud: the reader
    /// may close the lid, or go on on another device.
    func resignedActive() {
        guard started else { return }
        wasInBackground = true
        MainThreadMonitor.shared.notePhase("inactive")
        library.flushPendingMetadataSave()
        BookSourceStore.shared.flushPendingWrites()
        DiagnosticLog.shared.noteEnteredBackground()
        DiagnosticScale.publish(bookStore: library, reason: "background")
        RSSNotificationManager.shared.updateBadge(unreadCount: RSSStore.shared.totalUnreadCount())
        WebDAVAutoSync.shared.sceneEnteredBackground()
        if GlobalSettings.shared.iCloudAutoSync { ICloudSyncManager.shared.syncOnTheWayToTheBackground() }
    }

    /// The iCloud sync, then the automatic chapter check: never side by side (`yuedu_appApp`).
    private func syncThenRefreshChapters(syncReason: String?) {
        let library = library
        Task {
            if let syncReason {
                do {
                    try await ICloudSyncManager.shared.sync(reason: syncReason)
                } catch {
                    AppLogger.sync("sync(\(syncReason)) ended: \(error.localizedDescription)", level: .notice)
                }
            }
            Task(priority: .utility) { await ChapterUpdater.refreshAll(bookStore: library, auto: true) }
        }
    }
}

/// The Firebase project behind 帳號, account sync and 回饋中心. Its settings are not in the
/// repository (`GoogleService-Info.plist`), so a build made without them runs with none of the
/// three: `hasProject` keeps them off the screen, and the placeholder lets shared code that names
/// Firebase's services exist without the SDK stopping the app.
@MainActor
enum MacFirebase {
    static let hasProject = Bundle.main.url(forResource: "GoogleService-Info", withExtension: "plist") != nil

    static func configure() {
        guard FirebaseApp.app() == nil else { return }
        guard !hasProject else {
            FirebaseApp.configure()
            return
        }
        let options = FirebaseOptions(googleAppID: "1:123456789012:ios:0123456789abcdef012345",
                                      gcmSenderID: "123456789012")
        options.apiKey = "AIzaSy" + String(repeating: "A", count: 33)
        options.projectID = "placeholder"
        options.storageBucket = "placeholder.appspot.com"
        FirebaseApp.configure(options: options)
        AppLogger.info("Built without Firebase settings: no account, account sync or feedback")
    }
}
