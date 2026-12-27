//
//  MacSettingsWindow.swift
//  Yuedu Mac
//
//  設定 (⌘,), arranged as the system's own settings are: the pages at the left, grouped as the
//  iOS app groups them, and the chosen one beside them. Every page is the iOS app's own.
//

import SwiftUI

/// The pages of 設定, in the iOS app's groups and under its names (`SettingsView`).
enum MacSettingsPage: String, Hashable, CaseIterable, Identifiable {
    case general, appearance
    case sources, modules, remoteLibraries, aggregation, network
    case narration, ai, replaceRules, tocRules, dictionaries
    case statistics, backup, downloads, cache, lanServer
    case feedback, about

    var id: Self { self }

    struct Group: Identifiable {
        let titleKey: String
        let pages: [MacSettingsPage]
        var id: String { titleKey }
    }

    @MainActor static let groups = [
        Group(titleKey: "設定分組：一般", pages: [.general, .appearance]),
        Group(titleKey: "設定分組：資源", pages: [.sources, .modules, .remoteLibraries, .aggregation, .network]),
        Group(titleKey: "設定分組：閱讀", pages: [.narration, .ai, .replaceRules, .tocRules, .dictionaries]),
        Group(titleKey: "設定分組：資料", pages: [.statistics, .backup, .downloads, .cache, .lanServer]),
        Group(titleKey: "設定分組：支援", pages: MacFirebase.hasProject ? [.feedback, .about] : [.about]),
    ]

    var title: String {
        switch self {
        case .general: localized("設定分組：一般")
        case .appearance: localized("外觀主題")
        case .sources: localized("來源配置管理")
        case .modules: localized("模組")
        case .remoteLibraries: localized("遠端書庫")
        case .aggregation: localized("聚合設定")
        case .network: localized("網路設定")
        case .narration: localized("語音朗讀設定")
        case .ai: localized("AI 助手設定")
        case .replaceRules: localized("替換規則")
        case .tocRules: localized("TXT 分章規則")
        case .dictionaries: localized("字典規則")
        case .statistics: localized("閱讀統計")
        case .backup: localized("備份與同步")
        case .downloads: localized("下載管理")
        case .cache: localized("快取管理")
        case .lanServer: localized("局域網服務")
        case .feedback: localized("回饋中心")
        case .about: localized("關於 Yuedu Reader")
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape.fill"
        case .appearance: "paintpalette.fill"
        case .sources: "books.vertical.fill"
        case .modules: "puzzlepiece.extension.fill"
        case .remoteLibraries: "server.rack"
        case .aggregation: "square.stack.3d.up.fill"
        case .network: "network"
        case .narration: "waveform"
        case .ai: "sparkles"
        case .replaceRules: "text.magnifyingglass"
        case .tocRules: "list.number"
        case .dictionaries: "character.book.closed"
        case .statistics: "chart.bar.fill"
        case .backup: "arrow.triangle.2.circlepath.icloud"
        case .downloads: "arrow.down.circle.fill"
        case .cache: "externaldrive.fill"
        case .lanServer: "wifi"
        case .feedback: "exclamationmark.bubble"
        case .about: "info.circle.fill"
        }
    }
}

/// Nothing to see: with an item in it the title bar is as tall on a page without buttons as on the others.
private struct MacSteadyToolbar: ToolbarContent {
    var body: some ToolbarContent {
        if #available(macOS 26.0, *) {
            item.sharedBackgroundVisibility(.hidden)
        } else {
            item
        }
    }

    private var item: some ToolbarContent {
        ToolbarItem(placement: .automatic) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
    }
}

struct MacSettingsWindow: View {
    let updater: MacUpdater
    @Environment(MacMainModel.self) private var model
    @EnvironmentObject private var library: BookStore
    @EnvironmentObject private var subscription: SubscriptionStore
    /// 模組's 新增模組, presented from this root as from the iOS app's.
    @StateObject private var moduleFlow = RuleModuleAddFlow()
    @State private var showsPaywall = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: Binding(get: { model.settingsPage }, set: { if let page = $0 { model.settingsPage = page } })) {
                ForEach(MacSettingsPage.groups) { group in
                    Section(localized(group.titleKey)) {
                        ForEach(group.pages) { page in
                            Label(page.title, systemImage: page.systemImage).tag(page)
                        }
                    }
                }
            }
            // The sidebar is the only way between the pages.
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(min: DSLayout.macSidebarIdealWidth, ideal: DSLayout.macSidebarIdealWidth)
        } detail: {
            // A page of its own: the last one's scroll place and pushed pages are not this one's.
            page(model.settingsPage)
                .id(model.settingsPage)
                .toolbar { MacSteadyToolbar() }
                .modifier(ThemedSurfaceBackground(scope: .settings, isProActive: subscription.hasAccess(.readerThemePacks)))
        }
        .frame(minWidth: DSLayout.macSettingsWindowMinSize.width, minHeight: DSLayout.macSettingsWindowMinSize.height)
        .environment(\.showsPageCloseButton, false)
        .environment(\.ruleModuleAddFlow, moduleFlow)
        .ruleModuleAddFlow(moduleFlow)
        .sheet(isPresented: $showsPaywall) { PaywallView(highlightedFeature: .aiReading) }
        // 外觀主題's 淺色／深色 preview is for 外觀主題.
        .onChange(of: model.settingsPage) { GlobalSettings.shared.endAppearanceSlotPreview() }
        .onDisappear { GlobalSettings.shared.endAppearanceSlotPreview() }
    }

    /// The pages iOS shows as sheets bring a navigation stack of their own; the others get one.
    @ViewBuilder
    private func page(_ page: MacSettingsPage) -> some View {
        switch page {
        case .general:
            NavigationStack { MacGeneralSettings(updater: updater) }
        case .appearance:
            NavigationStack { AppearanceThemeView() }
        case .sources:
            pushingRoutes { BookSourceListView() }
        case .modules:
            pushingRoutes { RuleModuleManagerView() }
        case .remoteLibraries:
            NavigationStack { RemoteLibrarySettingsView() }
        case .aggregation:
            pushingRoutes { AggregationSettingsView() }
        case .network:
            NetworkSettingsView()
        case .narration:
            NavigationStack { TTSSettingsView(isPushed: true) }
        case .ai:
            NavigationStack {
                if ReaderPremiumVisibilityPolicy(isProActive: subscription.isProActive).allowsAI {
                    AISettingsView(embedded: true)
                } else {
                    ContentUnavailableView {
                        Label(localized("需要 Pro"), systemImage: "lock.fill")
                    } actions: {
                        Button(localized("閱讀Pro")) { showsPaywall = true }
                    }
                    .navigationTitle(page.title)
                }
            }
        case .replaceRules:
            ReplaceRuleListView()
        case .tocRules:
            NavigationStack { TXTTocRuleListView() }
        case .dictionaries:
            NavigationStack { DictionaryRuleListView() }
        case .statistics:
            ReadingStatsView()
        case .backup:
            BackupSyncView()
        case .downloads:
            DownloadManagementView()
        case .cache:
            CacheManagementView(service: CacheManagementService(coverOwner: library, retentionOwner: library))
        case .lanServer:
            LanServerView()
        case .feedback:
            NavigationStack { FeedbackCenterView() }
        case .about:
            NavigationStack { AboutSupportView() }
                .environment(model.onboarding)
        }
    }

    /// The pages that push others by value. None of them opens a source's page, the one route
    /// that goes out to the browser.
    private func pushingRoutes(@ViewBuilder _ page: () -> some View) -> some View {
        NavigationStack { page().exploreRouteDestinations(openBrowser: { _ in }) }
    }
}

/// 一般: the app's language and its updates.
private struct MacGeneralSettings: View {
    let updater: MacUpdater
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Section {
                Button {
                    if let url = PlatformApp.systemSettingsURL { openURL(url) }
                } label: {
                    LabeledContent(localized("語言")) {
                        Text(Locale.current.localizedString(forIdentifier: Bundle.main.preferredLocalizations.first ?? "") ?? "")
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } footer: {
                Text(localized("Mac.LanguageHint")).dsSectionFooter()
            }
            MacUpdateSettings(updater: updater)
        }
        .navigationTitle(MacSettingsPage.general.title)
    }
}

#Preview {
    MacSettingsWindow(updater: MacUpdater())
        .environmentObject(BookStore(metadataFileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-settings-preview.json")))
        .environmentObject(SubscriptionStore.shared)
        .environment(MacMainModel())
}
