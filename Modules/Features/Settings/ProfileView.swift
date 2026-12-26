import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct SettingsView: View {
    @EnvironmentObject var store: BookStore
    @EnvironmentObject private var subscriptionStore: SubscriptionStore
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var colorScheme
    @Bindable private var gs = GlobalSettings.shared
    /// 來源配置管理, 模組 and its pages, and 聚合設定 push `ExploreNavigationRoute` values. A page
    /// opened by `navigationDestination(isPresented:)` on a stack without a path is pushed again on
    /// top of a value pushed after it (模組 reappeared over 測試倉庫), so each is a value.
    @State private var path = NavigationPath()
    /// 模組's 新增模組 (its toolbar), presented from this root: the one place a module is added.
    @StateObject private var moduleFlow = RuleModuleAddFlow()
    @State private var showDownloadManager = false
    @State private var showReplaceRules = false
    @State private var showBackupSync = false
    @State private var showCacheManagement = false
    @State private var showLanServer = false
    @State private var showTTSSettings = false
    @State private var showNetworkSettings = false
    @State private var showAISettings = false
    @State private var showAIPaywall = false
    #if DEBUG
    @State private var autoOpenDiagnostics = false
    @State private var autoOpenFeedbackCenter = false
    #endif

    private var appLanguageFooter: String {
        // The name iOS Settings lists the app under: the display name (閱讀), not the bundle name.
        let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "App"
        let template = localized("跟隨系統語言。可在「設定 → %@ → 語言」單獨設定")
        return String(format: template, appName)
    }

    private var appearanceThemeName: String {
        gs.appearanceTheme(
            for: colorScheme,
            isProActive: subscriptionStore.hasAccess(.readerThemePacks)
        ).localizedName
    }

    var body: some View {
        NavigationStack(path: $path) {
                Form {
                    Section {
                        NavigationLink(destination: UserDetailView()) {
                            AccountRowContent()
                        }
                        .accessibilityIdentifier("settings_account_row")
                        // The first row measures the form's scroll for the title's fade.
                        .rootTabTitleScrollAnchor()
                    }
                    .interfaceSectionSurface()

                    // Grouped by what each is for (maintainer, 2026-10-27): 一般, 資源, 閱讀, 資料, 支援.

                    // ── 一般 ──
                    // 書架顯示 (每列欄數, 預設封面) lives in 外觀主題's 介面 since 2026-09-29.
                    Section {
                        NavigationLink {
                            AppearanceThemeView()
                        } label: {
                            HStack {
                                Label(localized("外觀主題"), systemImage: "paintpalette.fill")
                                    .foregroundColor(DSColor.textPrimary)
                                    .labelStyle(IconConsistentLabelStyle())
                                Spacer(minLength: 12)
                                Text(appearanceThemeName)
                                    .font(DSFont.caption)
                                    .foregroundColor(DSColor.textSecondary)
                            }
                        }

                        DSSettingsRow(
                            icon: "globe",
                            title: localized("語言"),
                            action: {
                                if let url = PlatformApp.systemSettingsURL {
                                    openURL(url)
                                }
                            }
                        )
                    } header: {
                        Text(localized("設定分組：一般"))
                            .foregroundStyle(DSColor.textSecondary)
                    } footer: {
                        Text(appLanguageFooter)
                            .dsSectionFooter()
                    }
                    .interfaceSectionSurface()

                    // ── 資源 ──
                    // Where every source is added (maintainer, 2026-10-27: 「把添加資源的入口都放在設置頁」):
                    // each kind's page, whose toolbar adds one. 資源庫 lists what is there. RSS 訂閱
                    // stays in 資源庫, a page to read rather than a setting (the maintainer's choice).
                    Section {
                        DSSettingsRow(
                            icon: "books.vertical.fill",
                            title: localized("來源配置管理"),
                            action: { path.append(ExploreNavigationRoute.sourceManager) }
                        )
                        .accessibilityIdentifier("settings_sources")

                        // 模組 (M6), here since the maintainer moved it from 資源庫's •••
                        // (2026-10-17: 「模組設定頁在設置好了」).
                        DSSettingsRow(
                            icon: "puzzlepiece.extension.fill",
                            title: localized("模組"),
                            action: { path.append(ExploreNavigationRoute.moduleManager) }
                        )
                        .accessibilityIdentifier("settings_modules")

                        NavigationLink {
                            RemoteLibrarySettingsView()
                        } label: {
                            Label(localized("遠端書庫"), systemImage: "server.rack")
                                .foregroundColor(DSColor.textPrimary)
                                .labelStyle(IconConsistentLabelStyle())
                        }
                        .accessibilityIdentifier("settings_remote_libraries")

                        // 聚合設定 (unified library 5d-3d, decision 21): here only, as Emby's
                        // aggregation settings sit in its user settings.
                        DSSettingsRow(
                            icon: "square.stack.3d.up.fill",
                            title: localized("聚合設定"),
                            action: { path.append(ExploreNavigationRoute.aggregationSettings) }
                        )
                        .accessibilityIdentifier("settings_aggregation")

                        DSSettingsRow(
                            icon: "network",
                            title: localized("網路設定"),
                            action: { showNetworkSettings = true }
                        )
                    } header: {
                        Text(localized("設定分組：資源"))
                            .foregroundStyle(DSColor.textSecondary)
                    }
                    .interfaceSectionSurface()

                    // ── 閱讀 ──
                    Section {
                        DSSettingsRow(
                            icon: "waveform",
                            title: localized("語音朗讀設定"),
                            action: { showTTSSettings = true }
                        )

                        DSSettingsRow(
                            icon: "sparkles",
                            // Named for what it is — the reader's panel is also called
                            // 「AI 助手」, and someone looking for 人物卡 went here first.
                            title: localized("AI 助手設定"),
                            detail: isAILocked ? localized("需要 Pro") : aiAssistantDetail,
                            isLocked: isAILocked,
                            action: {
                                if isAILocked { showAIPaywall = true } else { showAISettings = true }
                            }
                        )

                        DSSettingsRow(
                            icon: "text.magnifyingglass",
                            title: localized("替換規則"),
                            action: { showReplaceRules = true }
                        )

                        // FB-139: pushed, not a sheet like 替換規則 — its file importer needs a
                        // first-level presenter on iOS 17.
                        NavigationLink {
                            TXTTocRuleListView()
                        } label: {
                            Label(localized("TXT 分章規則"), systemImage: "list.number")
                                .foregroundColor(DSColor.textPrimary)
                                .labelStyle(IconConsistentLabelStyle())
                        }
                        .accessibilityIdentifier("settings_txt_toc_rules")

                        // FB-307: pushed for the same reason as TXT 分章規則.
                        NavigationLink {
                            DictionaryRuleListView()
                        } label: {
                            Label(localized("字典規則"), systemImage: "character.book.closed")
                                .foregroundColor(DSColor.textPrimary)
                                .labelStyle(IconConsistentLabelStyle())
                        }
                        .accessibilityIdentifier("settings_dictionary_rules")
                    } header: {
                        Text(localized("設定分組：閱讀"))
                            .foregroundStyle(DSColor.textSecondary)
                    }
                    .interfaceSectionSurface()

                    // ── 資料 ──
                    Section {
                        DSSettingsRow(
                            icon: "arrow.triangle.2.circlepath.icloud",
                            title: localized("備份與同步"),
                            detail: localized("iCloud、WebDAV"),
                            action: { showBackupSync = true }
                        )

                        DSSettingsRow(
                            icon: "arrow.down.circle.fill",
                            title: localized("下載管理"),
                            detail: String(format: localized("%d 本"), downloadedBooksCount),
                            action: { showDownloadManager = true }
                        )

                        DSSettingsRow(
                            icon: "externaldrive.fill",
                            title: localized("快取管理"),
                            action: { showCacheManagement = true }
                        )

                        DSSettingsRow(
                            icon: "wifi",
                            title: localized("局域網服務"),
                            action: { showLanServer = true }
                        )
                    } header: {
                        Text(localized("設定分組：資料"))
                            .foregroundStyle(DSColor.textSecondary)
                    }
                    .interfaceSectionSurface()

                    // ── 支援 ──
                    Section {
                        // 回饋中心 replaced 診斷與回報 (2026-10-15): reports, replies, and the
                        // diagnostic log viewer as its 診斷紀錄 row.
                        NavigationLink {
                            FeedbackCenterView()
                        } label: {
                            Label(localized("回饋中心"), systemImage: "exclamationmark.bubble")
                                .foregroundColor(DSColor.textPrimary)
                                .labelStyle(IconConsistentLabelStyle())
                        }
                        .accessibilityIdentifier("settings_feedback_center")

                        NavigationLink {
                            AboutSupportView()
                        } label: {
                            HStack {
                                Label(localized("關於 Yuedu Reader"), systemImage: "info.circle.fill")
                                    .foregroundColor(DSColor.textPrimary)
                                    .labelStyle(IconConsistentLabelStyle())
                                Spacer(minLength: 12)
                                Text(AboutSupportView.appVersion)
                                    .font(DSFont.caption)
                                    .foregroundColor(DSColor.textSecondary)
                            }
                        }
                    } header: {
                        Text(localized("設定分組：支援"))
                            .foregroundStyle(DSColor.textSecondary)
                    }
                    .interfaceSectionSurface()
                }
            .softScrollEdges()
            .themedAppSurface(for: .settings)
            .rootTabTitle(localized("設定"), onScroll: .minimizesBar)
            // Back from 外觀主題: its 淺色／深色 preview ends here.
            .onAppear { gs.endAppearanceSlotPreview() }
            // 來源配置管理, 模組 and 聚合設定 are `ExploreNavigationRoute` values, as are 模組's own
            // pages (官方模組, 匯入的模組, a repository, a module). None of them opens a source's
            // page, the one route that goes out to the browser, so this stack has no browser to open.
            .exploreRouteDestinations(openBrowser: { _ in })
            #if DEBUG
            // Screenshot/driver hooks: `-open-diagnostics` pushes 診斷紀錄 and
            // `-open-feedback-center` pushes 回饋中心 straight from launch, so their
            // appearance can be inspected without driving the tab bar. Same shape as the
            // `-browser-overlay` launch flags in `yuedu_appApp.init()`, and compiled out
            // of Release.
            .navigationDestination(isPresented: $autoOpenDiagnostics) {
                DiagnosticsView()
            }
            .navigationDestination(isPresented: $autoOpenFeedbackCenter) {
                FeedbackCenterView()
            }
            .onAppear {
                let arguments = ProcessInfo.processInfo.arguments
                if arguments.contains("-open-diagnostics") {
                    autoOpenDiagnostics = true
                } else if arguments.contains("-open-feedback-center") {
                    autoOpenFeedbackCenter = true
                }
            }
            #endif
            .sheet(isPresented: $showDownloadManager) {
                DownloadManagementView()
                    .environmentObject(store)
            }
            .sheet(isPresented: $showNetworkSettings) {
                NetworkSettingsView()
            }
            .sheet(isPresented: $showAISettings) {
                AISettingsView()
            }
            .sheet(isPresented: $showAIPaywall) {
                PaywallView(highlightedFeature: .aiReading)
                    .environmentObject(subscriptionStore)
            }
            .sheet(isPresented: $showReplaceRules) {
                ReplaceRuleListView()
            }
            .sheet(isPresented: $showBackupSync) {
                BackupSyncView()
            }
            .sheet(isPresented: $showCacheManagement) {
                CacheManagementView(service: CacheManagementService(coverOwner: store, retentionOwner: store))
            }
            .sheet(isPresented: $showLanServer) {
                LanServerView().environmentObject(store)
            }
            .sheet(isPresented: $showTTSSettings) {
                TTSSettingsView()
            }
            // The only file importer on this root (one per view: SwiftUI presents just one).
            .ruleModuleAddFlow(moduleFlow)
        }
        .environment(\.ruleModuleAddFlow, moduleFlow)
    }

    private var downloadedBooksCount: Int {
        store.books.filter { $0.isOnline && $0.offlineDownloadState == .available }.count
    }

    /// AI is Pro, its settings included (`ReaderPremiumVisibilityPolicy.allowsAI`).
    private var isAILocked: Bool {
        !ReaderPremiumVisibilityPolicy(isProActive: subscriptionStore.isProActive).allowsAI
    }

    /// Says whether AI is usable at a glance. A reader who has not set it up should not have
    /// to open the screen to find that out.
    private var aiAssistantDetail: String {
        AIProviderStore.shared.hasConfiguredProfile ? localized("已啟用") : localized("未設定")
    }

    @ViewBuilder func AccountRowContent() -> some View {
        HStack(spacing: 15) {
            AccountAvatarView(size: 50)

            VStack(alignment: .leading, spacing: 4) {
                Text(gs.isLoggedIn ? (gs.accountDisplayName.isEmpty ? localized("已登入") : gs.accountDisplayName) : localized("尚未登入"))
                    .font(DSFont.headline)
                    .foregroundStyle(DSColor.textPrimary)
                Text(gs.accountSubtitle)
                    .font(DSFont.caption).foregroundStyle(DSColor.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()
        }
    }

}

#Preview {
    SettingsView()
        .environmentObject(BookStore())
        .environmentObject(SubscriptionStore.shared)
}
