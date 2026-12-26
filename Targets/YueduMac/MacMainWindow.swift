//
//  MacMainWindow.swift
//  Yuedu Mac
//
//  The app's one main window (Technotes/MacLayout-2026-12-16.md §4.1–4.3): the sidebar
//  (`MacSidebar`) and the page of its row. 探索, 搜尋 and 資源庫 are the iOS app's own pages; the
//  bookshelf is the Mac's (`MacShelfPage`). A book opens in its own window (`MacBookWindow`).
//

import SwiftUI

/// The sidebar's rows.
enum MacSidebarItem: Hashable {
    case explore
    case shelf(BookshelfScope)
    case library(LibraryTabRoot.Part)
    case subscriptions
}

/// What the main window shows, for the menu bar and other windows to change too.
@MainActor
@Observable
final class MacMainModel {
    /// The sidebar's row. Its page is behind the search page while a search is on.
    var selection: MacSidebarItem = .explore
    /// The sidebar's search field.
    let search = HostedSearchField()
    /// The field has the keyboard, or was left with text in it: the search page is up.
    var showsSearch = false
    /// A search a book source or a detail page asked for.
    var sourceSearch: SourceSearch?
    /// 帳號, from the sidebar's bottom or the menu bar.
    var showsAccount = false
    /// 新手導覽: at the first launch, and again from 關於.
    let onboarding = OnboardingState()
    let importer = MacBookImport()
    /// 設定's page.
    var settingsPage: MacSettingsPage = .general
    /// The confirmation of a link to a pack of 來源配置.
    let sourceLinks = BookSourceDeepLinkHandler()

    struct SourceSearch: Identifiable, Equatable {
        let id = UUID()
        let keyword: String
        /// Only this source; nil searches every enabled one.
        let sourceURL: String?
    }

    func select(_ item: MacSidebarItem) {
        search.text = ""
        showsSearch = false
        sourceSearch = nil
        selection = item
    }

    /// An import link (`legado://…`, `yuedu://…`): a module's opens 新增模組's sheet, a pack of
    /// 來源配置 its confirmation. Any other address is ignored.
    func open(_ link: URL) {
        if case .module(let address) = BookSourceImportDeepLink.target(from: link) {
            RuleModuleLinkPresenter.present(address)
        } else {
            sourceLinks.handle(url: link)
        }
    }
}

struct MacMainWindow: View {
    @EnvironmentObject private var library: BookStore
    @Environment(MacMainModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    /// 探索's browser, which 資源庫's pages open too.
    @StateObject private var browser = BrowserState()
    @ObservedObject private var importDrainer = SharedImportQueueDrainer.shared

    var body: some View {
        @Bindable var model = model
        @Bindable var search = model.search
        NavigationSplitView {
            MacSidebar()
        } detail: {
            detail
                .modifier(MacPageSurface(scope: surface))
        }
        .searchable(text: $search.text, isPresented: $model.showsSearch, placement: .sidebar,
                    prompt: localized("輸入書名或作者"))
        .onSubmit(of: .search) { model.search.submit() }
        .focusedSceneValue(\.macLibrarySearch, { model.showsSearch = true })
        .frame(minWidth: DSLayout.macMainWindowMinSize.width, minHeight: DSLayout.macMainWindowMinSize.height)
        .modifier(MacBookImportPresentation(importer: model.importer) { books in
            // A new book is in no group: a shelf of a group, or of another kind, would not show it.
            guard case .shelf(let scope) = model.selection else { return model.select(.shelf(.everything)) }
            if books.contains(where: { !scope.includes($0) }) { model.select(.shelf(.everything)) }
        })
        .modifier(SharedImportReviews())
        .modifier(MacCustomizationImport())
        .modifier(MacSourceImportLinks(links: model.sourceLinks))
        .sheet(isPresented: $model.showsAccount) {
            NavigationStack {
                UserDetailView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(localized("完成")) { model.showsAccount = false }
                        }
                    }
            }
            .frame(width: DSLayout.macSheetSize.width, height: DSLayout.macSheetSize.height)
        }
        .modifier(OnboardingPresentation(state: model.onboarding, selectedTab: onboardingTab, tint: nil))
        .environment(model.onboarding)
        .onChange(of: importDrainer.readerRequest) { _, request in
            guard let request else { return }
            openWindow(id: MacWindowID.book, value: MacBookWindowTarget.shelfBook(request.bookID))
            importDrainer.didPresentReader(requestID: request.id)
        }
        .onReceive(NotificationCenter.default.publisher(for: .bookSourceRequestedSearch)) { note in
            guard let keyword = note.userInfo?["keyword"] as? String,
                  !keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            model.sourceSearch = .init(keyword: keyword, sourceURL: note.userInfo?["sourceURL"] as? String)
        }
        .sheet(item: $model.sourceSearch) { request in
            NavigationStack {
                SearchView(initialQuery: request.keyword, sessionScope: request.sourceURL.map {
                    SearchSourceScope(mode: .custom, selectedSourceURLs: [$0])
                })
                .detailReaderDestinations()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(localized("關閉")) { model.sourceSearch = nil }
                    }
                }
            }
            .frame(minWidth: DSLayout.macSheetSize.width, minHeight: DSLayout.macSheetSize.height)
        }
        #if DEBUG
        .task { MacMainWindowChecks.run(library: library, model: model, openWindow: openWindow) }
        #endif
    }

    @ViewBuilder
    private var detail: some View {
        if model.showsSearch || !model.search.text.isEmpty {
            SearchTabRoot()
                .environment(\.hostedSearchField, model.search)
        } else {
            switch model.selection {
            case .explore:
                BrowserView(browser: browser)
            case .shelf(let scope):
                MacShelfPage(scope: scope, onDelete: delete)
            case .library(let part):
                LibraryTabRoot(browser: browser, part: part).id(part)
            case .subscriptions:
                MacSubscriptionsPage()
            }
        }
    }

    private var surface: AppearancePageBackgroundScope {
        if model.showsSearch || !model.search.text.isEmpty { return .search }
        switch model.selection {
        case .explore: return .explore
        case .shelf: return .bookshelf
        case .library, .subscriptions: return .library
        }
    }

    /// The tour's last page names a tab; its row is the sidebar's, and what the tab would open past
    /// it is 設定's or the shelf's importer here.
    private var onboardingTab: Binding<RootTabItem> {
        Binding(get: { .explore }, set: { tab in
            switch tab {
            case .bookshelf: model.select(.shelf(.everything))
            default: model.select(.explore)
            }
        })
    }

    /// Closes each book's window first, so its reader stops and saves its place before the
    /// book's file and record go.
    private func delete(_ books: [ReadingBook]) {
        for book in books {
            MacReaderSession.closeBook(book.id.uuidString)
            dismissWindow(id: MacWindowID.book, value: MacBookWindowTarget.shelfBook(book.id))
            SourceCallBackService.notify(.delBookShelf, book: book)
        }
        library.delete(bookIds: books.map(\.id))
    }
}

/// The page background a reader chose in 外觀主題 for the page, or the theme's.
private struct MacPageSurface: ViewModifier {
    let scope: AppearancePageBackgroundScope
    @EnvironmentObject private var subscriptionStore: SubscriptionStore

    func body(content: Content) -> some View {
        content.modifier(ThemedSurfaceBackground(scope: scope, isProActive: subscriptionStore.hasAccess(.readerThemePacks)))
    }
}

#Preview {
    MacMainWindow()
        .environmentObject(BookStore(metadataFileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-main-preview.json")))
        .environmentObject(SubscriptionStore.shared)
        .environment(MacMainModel())
}
