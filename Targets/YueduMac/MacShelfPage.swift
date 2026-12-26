//
//  MacShelfPage.swift
//  Yuedu Mac
//
//  The bookshelf (Technotes/MacLayout-2026-12-16.md §4.3): the books of the sidebar's 書籍類型 or
//  分組, as covers or as a list, in the order the ••• menu (or 顯示方式 ▸ 排序) sorts them by. The
//  same shelf, choices and menus as the iOS app's (`HomeView`), with a Mac's selection, arrow keys
//  and dragging. A book opens in its own window with a double click or Return.
//

import AppKit
import SwiftUI

struct MacShelfPage: View {
    @EnvironmentObject private var library: BookStore
    @EnvironmentObject private var subscription: SubscriptionStore
    @Environment(MacMainModel.self) private var model
    @Environment(\.appDependencies) private var dependencies
    @Environment(\.openBookWindow) private var openBookWindow
    /// The sidebar's row.
    let scope: BookshelfScope
    /// Deletes the books the reader confirmed.
    let onDelete: ([ReadingBook]) -> Void

    @AppStorage("bookLayoutIsGrid") private var isGrid = true
    @AppStorage(BookSortOrder.storageKey) private var sortOrder = BookSortOrder.manual.rawValue
    @AppStorage("bookshelfShowsContinueReading") private var showsContinueReading = true
    @AppStorage("bookshelfShowsUnreadChapters") private var showsUnreadChapters = false
    @State private var selection = BookshelfSelection()
    @State private var booksToDelete: [ReadingBook] = []
    /// The books 新增分組… puts in the group it names.
    @State private var booksToGroup: [UUID] = []
    @State private var newGroupName = ""
    @State private var workDetail: WorkDetailRoute?
    @State private var showsOrganizer = false
    @State private var showsPaywall = false
    @State private var showsCalibreWireless = false
    @State private var bookToEdit: ReadingBook?
    @State private var txtExport: BookTXTExport.Request?
    @State private var unreadChapters = ShelfUnreadChapters()
    @State private var readingPlacesWritten = 0
    @State private var isRefreshing = false

    var body: some View {
        let shelf = library.books
        let order = BookSortOrder(rawValue: sortOrder) ?? .manual
        let books = scope.books(from: shelf, order: order)
        let picked = selection.picked(from: books)
        NavigationStack {
            Group {
                if shelf.isEmpty {
                    emptyShelf
                } else if isGrid {
                    MacShelfGrid(
                        books: books, selection: $selection, unreadChapters: shownUnreadChapters,
                        continueReading: continueReading(in: shelf), reorders: order == .manual,
                        actions: actions, menu: { MacShelfBookMenu(targets: $0, actions: actions) }
                    )
                } else {
                    MacShelfTable(
                        books: books, selection: $selection, unreadChapters: shownUnreadChapters, sortOrder: $sortOrder,
                        actions: actions, menu: { MacShelfBookMenu(targets: $0, actions: actions) }
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(scope.title)
            .toolbar { toolbar }
            .navigationDestination(item: $workDetail) { route in
                WorkDetailView(route: route, onRemoveFromShelf: { workDetail = nil })
            }
            .navigationDestination(isPresented: $showsOrganizer) { AIBookshelfOrganizerView() }
        }
        .onChange(of: scope) {
            workDetail = nil
            showsOrganizer = false
            selection.clear()
        }
        // A deleted book, or one another sidebar row leaves out, is not acted on.
        .onChange(of: books.map(\.id)) { _, order in selection.keep(order) }
        .focusedSceneValue(\.macShelfOrder, $sortOrder)
        .focusedSceneValue(\.macShelfLayout, $isGrid)
        .focusedSceneValue(\.macShelfNewGroup, picked.isEmpty ? nil : { askForNewGroup(picked.map(\.id)) })
        .focusedSceneValue(\.macShelfRefresh, isRefreshing ? nil : { refresh() })
        .task(id: unreadChaptersRequest) { await refreshUnreadChapters() }
        .onReceive(library.readingPlaceWritten) { bookID in
            unreadChapters.forgetPlace(of: bookID)
            readingPlacesWritten += 1
        }
        .bookTXTExport($txtExport)
        .sheet(item: $bookToEdit) { book in
            EditBookSheet(book: book) { title, author, group, intro in
                library.updateBook(bookId: book.id, title: title, author: author)
                library.setGroup(group, for: book.id)
                library.setCustomIntro(intro, for: book.id)
            }
            .frame(width: DSLayout.macSheetSize.width, height: DSLayout.macSheetSize.height)
        }
        .sheet(isPresented: $showsCalibreWireless) {
            NavigationStack { CalibreWirelessView(store: library, service: dependencies.calibreWireless) }
                .frame(width: DSLayout.macSheetSize.width, height: DSLayout.macSheetSize.height)
        }
        .sheet(isPresented: $showsPaywall) { PaywallView(highlightedFeature: .aiReading) }
        .alert(
            localized("確認刪除"),
            isPresented: Binding(get: { !booksToDelete.isEmpty }, set: { if !$0 { booksToDelete = [] } })
        ) {
            Button(localized("刪除"), role: .destructive) { onDelete(booksToDelete) }
            Button(localized("取消"), role: .cancel) {}
        } message: {
            if booksToDelete.count == 1, let book = booksToDelete.first {
                Text(String(format: localized("確定要從書架刪除《%@》嗎？"), book.title))
            } else {
                Text(String(format: localized("確定要刪除 %d 本書嗎？"), booksToDelete.count))
            }
        }
        .alert(
            localized("新建分組"),
            isPresented: Binding(get: { !booksToGroup.isEmpty }, set: { if !$0 { booksToGroup = [] } })
        ) {
            TextField(localized("分組名稱"), text: $newGroupName)
            Button(localized("新建")) {
                // An existing group's name puts the books in that group, as on iOS.
                actions.group(booksToGroup, newGroupName.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            .disabled(newGroupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button(localized("取消"), role: .cancel) {}
        }
    }

    private var emptyShelf: some View {
        ContentUnavailableView {
            Label(localized("書架還是空的"), systemImage: "books.vertical")
        } actions: {
            Button(localized("Mac.ImportBooks")) { model.importer.pickBooks() }
                .disabled(model.importer.isImporting)
            Button(localized("探索")) { model.select(.explore) }
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Picker(localized("顯示方式"), selection: $isGrid) {
                Label(localized("格狀"), systemImage: "square.grid.2x2").tag(true)
                Label(localized("列表"), systemImage: "list.bullet").tag(false)
            }
            .pickerStyle(.segmented)
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button { model.importer.pickBooks() } label: {
                    Label(localized("從本地匯入"), systemImage: "folder")
                }
                Button { model.importer.importsAddress = true } label: {
                    Label(localized("網址匯入"), systemImage: "link")
                }
                Button { showsCalibreWireless = true } label: {
                    Label(localized("電腦傳書"), systemImage: "desktopcomputer")
                }
            } label: {
                Label(localized("添加書籍"), systemImage: "plus")
            }
            .disabled(model.importer.isImporting)
            .help(localized("添加書籍"))
        }
        ToolbarItem(placement: .primaryAction) {
            Menu { optionsMenu } label: {
                Label(localized("更多選項"), systemImage: "ellipsis")
            }
            .help(localized("更多選項"))
        }
    }

    @ViewBuilder
    private var optionsMenu: some View {
        MacShelfSortPicker(selection: $sortOrder)
        Toggle(isOn: $showsContinueReading) {
            Label(localized("顯示繼續閱讀"), systemImage: "clock.arrow.circlepath")
        }
        Toggle(isOn: $showsUnreadChapters) {
            Label(localized("顯示未讀章數"), systemImage: "number")
        }
        Divider()
        Button { refresh() } label: {
            Label(localized("重新整理"), systemImage: "arrow.clockwise")
        }
        .disabled(isRefreshing)
        let locked = !ReaderPremiumVisibilityPolicy(isProActive: subscription.isProActive).allowsAI
        Button {
            if locked { showsPaywall = true } else { showsOrganizer = true }
        } label: {
            Text(localized("AI 整理書架"))
            if locked { Text(localized("需要 Pro")) }
            Image(systemName: locked ? "lock.fill" : "sparkles")
        }
    }

    // MARK: Actions

    private var actions: MacShelfActions {
        MacShelfActions(
            open: { book in
                // An audiobook plays on when its page closes, so it opens in the player's own window.
                guard !NowPlayingHub.shared.openIfAudiobook(book, store: library) else { return }
                openBookWindow?(book.id)
            },
            showWork: { workDetail = ShelfProvider(store: library).items([$0]).first.flatMap(WorkDetailRoute.init) },
            edit: { bookToEdit = $0 },
            exportTXT: { txtExport = .init(bookID: $0.id) },
            delete: { booksToDelete = $0 },
            pin: { library.setPinned($1, bookIds: $0) },
            group: { books, group in
                library.setGroups(Dictionary(books.map { ($0, group) }, uniquingKeysWith: { first, _ in first }))
            },
            newGroup: askForNewGroup,
            removeFromContinueReading: { library.removeFromContinueReading(bookId: $0.id) },
            move: { library.moveBooks(ids: $0, before: $1) },
            share: share
        )
    }

    private func askForNewGroup(_ books: [UUID]) {
        newGroupName = ""
        booksToGroup = books
    }

    private func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        Task {
            await ChapterUpdater.refreshAll(bookStore: library)
            isRefreshing = false
        }
    }

    /// 分享 for the books with a file on this Mac, under the pointer that chose it.
    private func share(_ books: [ReadingBook]) {
        let library = library
        Task {
            guard let files = await ShelfShareableFiles.lookUp(books, locate: { library.shareableFileURL(for: $0) }) else { return }
            let urls = files.urls(for: Set(books.map(\.id)))
            guard !urls.isEmpty else {
                MacToast.show(localized("Mac.NoFileToShare"))
                return
            }
            guard let view = NSApp.keyWindow?.contentView, let window = view.window else { return }
            let pointer = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            NSSharingServicePicker(items: urls)
                .show(relativeTo: NSRect(origin: pointer, size: CGSize(width: 1, height: 1)), of: view, preferredEdge: .minY)
        }
    }

    // MARK: Continue reading and unread chapters

    private func continueReading(in shelf: [ReadingBook]) -> [ReadingBook] {
        guard showsContinueReading, scope == .everything else { return [] }
        return BookshelfContinueReadingStrip.books(from: shelf)
    }

    private var shownUnreadChapters: ShelfUnreadChapters? { showsUnreadChapters ? unreadChapters : nil }

    private var unreadChaptersRequest: ShelfUnreadChapters.Request {
        // The revision only while the counts show: off, a store change asks for nothing.
        ShelfUnreadChapters.Request(isShown: showsUnreadChapters,
                                    revision: showsUnreadChapters ? library.mutationRevision : 0,
                                    placesWritten: showsUnreadChapters ? readingPlacesWritten : 0)
    }

    private func refreshUnreadChapters() async {
        guard showsUnreadChapters else {
            if unreadChapters != ShelfUnreadChapters() { unreadChapters = ShelfUnreadChapters() }
            return
        }
        let positions = dependencies.readingPositionStore
        guard let found = await ShelfUnreadChapters.lookUp(
            library.books, previous: unreadChapters, savedChapter: { positions.savedChapter(for: $0.uuidString) }
        ), !Task.isCancelled else { return }
        if found != unreadChapters { unreadChapters = found }
    }
}

/// What the shelf's books, its menus and its keys can do.
@MainActor
struct MacShelfActions {
    let open: (ReadingBook) -> Void
    let showWork: (ReadingBook) -> Void
    let edit: (ReadingBook) -> Void
    let exportTXT: (ReadingBook) -> Void
    let delete: ([ReadingBook]) -> Void
    let pin: ([UUID], Bool) -> Void
    /// Puts the books in the group; "" takes them out of theirs.
    let group: ([UUID], String) -> Void
    let newGroup: ([UUID]) -> Void
    let removeFromContinueReading: (ReadingBook) -> Void
    /// Puts the books before that one, in the shelf's own order; nil puts them last.
    let move: ([UUID], UUID?) -> Void
    let share: ([ReadingBook]) -> Void
}

/// The menu of a book's ••• and of its right-click, for the selection or the one book: the items of
/// the iOS shelf's book menu and of its selection bar.
struct MacShelfBookMenu: View {
    @EnvironmentObject private var library: BookStore
    let targets: MacShelfMenuTargets
    let actions: MacShelfActions

    var body: some View {
        let ids = targets.ids
        Button { targets.books.forEach(actions.open) } label: {
            Label(localized("開始閱讀"), systemImage: "book")
        }
        if let book = targets.single {
            Button { actions.showWork(book) } label: {
                Label(localized("作品詳情"), systemImage: "books.vertical")
            }
        }
        Divider()
        Button { actions.pin(ids, targets.pins) } label: {
            Label(BookshelfPinLabel.title(isPinned: !targets.pins),
                  systemImage: BookshelfPinLabel.systemImage(isPinned: !targets.pins))
        }
        Menu {
            ForEach(library.allGroups, id: \.self) { group in
                Button(group) { actions.group(ids, group) }
                    .disabled(targets.sharedGroup == group)
            }
            if !library.allGroups.isEmpty { Divider() }
            Button(localized("Mac.NewGroup")) { actions.newGroup(ids) }
        } label: {
            Label(localized("加入分組"), systemImage: "text.badge.plus")
        }
        if targets.hasGroup {
            Button { actions.group(ids, "") } label: {
                Label(localized("移出分組"), systemImage: "folder.badge.minus")
            }
        }
        Divider()
        if targets.hasFiles {
            Button { actions.share(targets.books) } label: {
                Label(localized("分享"), systemImage: "square.and.arrow.up")
            }
        }
        if let book = targets.single {
            if BookTXTExport.isOffered(for: book) {
                Button { actions.exportTXT(book) } label: {
                    Label(localized("匯出 TXT"), systemImage: "square.and.arrow.up")
                }
            }
            Button { actions.edit(book) } label: {
                Label(localized("編輯書籍資訊"), systemImage: "pencil")
            }
        }
        Button(role: .destructive) { actions.delete(targets.books) } label: {
            Label(localized("刪除書籍"), systemImage: "trash")
        }
    }
}

/// The books a book's menu acts on, and what its items say about them. Every cell in view builds
/// its menus with the shelf, so with the whole shelf selected nothing here is read per cell.
struct MacShelfMenuTargets {
    let books: [ReadingBook]
    let ids: [UUID]
    /// 置頂 pins them: one of them is not pinned yet.
    let pins: Bool
    /// One of them is in a group, for 移出分組.
    let hasGroup: Bool
    /// The group all of them are in already; nil when they differ.
    let sharedGroup: String?
    /// One of them is a book of this Mac's own, for 分享.
    let hasFiles: Bool

    var single: ReadingBook? { books.count == 1 ? books[0] : nil }

    init(_ books: [ReadingBook]) {
        self.books = books
        ids = books.map(\.id)
        pins = books.contains { !$0.isPinned }
        hasGroup = books.contains { !$0.group.isEmpty }
        let first = books.first?.group
        sharedGroup = books.allSatisfy { $0.group == first } ? first : nil
        hasFiles = books.contains { !$0.isOnline && !$0.contentFilename.isEmpty }
    }
}

/// What a book dragged off the shelf carries: the identifiers of the books it moves, one per line.
/// A group in the sidebar takes the drop (`MacSidebar`), and so does the shelf in 手動 order.
enum MacShelfDrag {
    static func payload(_ books: [UUID]) -> String {
        books.map(\.uuidString).joined(separator: "\n")
    }

    /// The books in dropped text; text that names none (dragged in from elsewhere) gives none.
    static func books(in items: [String]) -> [UUID] {
        items.flatMap { $0.split(whereSeparator: \.isNewline) }.compactMap { UUID(uuidString: String($0)) }
    }
}

/// 排序 ▸ in the shelf's ••• menu and the menu bar's 顯示方式.
struct MacShelfSortPicker: View {
    @Binding var selection: String

    var body: some View {
        Picker(localized("排序"), selection: $selection) {
            Text(localized("最近閱讀")).tag(BookSortOrder.recentlyRead.rawValue)
            Text(localized("書名")).tag(BookSortOrder.title.rawValue)
            Text(localized("作者")).tag(BookSortOrder.author.rawValue)
            Text(localized("手動")).tag(BookSortOrder.manual.rawValue)
        }
        .pickerStyle(.menu)
    }
}

extension FocusedValues {
    /// The shelf's order while the main window is in front, for the menu bar.
    @Entry var macShelfOrder: Binding<String>?
    /// Covers (true) or a list.
    @Entry var macShelfLayout: Binding<Bool>?
    /// 新增分組… for the shelf's selection; nil while no book is selected.
    @Entry var macShelfNewGroup: (() -> Void)?
    /// Looks for new chapters of every online book; nil while it does.
    @Entry var macShelfRefresh: (() -> Void)?
}

#Preview {
    MacShelfPage(scope: .everything, onDelete: { _ in })
        .environmentObject(BookStore(metadataFileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-shelf-preview.json")))
        .environmentObject(SubscriptionStore.shared)
        .environment(MacMainModel())
        .frame(width: 720, height: 480)
}
