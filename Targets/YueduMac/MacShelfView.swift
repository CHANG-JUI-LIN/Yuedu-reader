//
//  MacShelfView.swift
//  Yuedu Mac
//
//  The bookshelf: the books imported on this Mac of the sidebar's 書籍類型 or 分組, in the order
//  the ••• menu (or 顯示方式 ▸ 排序) sorts them by. A book opens with a double click or Return, in
//  its own window. Importing, opening and deleting are the library window's (`MacLibraryWindow`).
//  Technotes/MacLayout-2026-12-16.md §4.3, Technotes/MacAppPlan-2026-12-14.md.
//

import AppKit
import SwiftUI

struct MacShelfView: View {
    @EnvironmentObject private var library: BookStore
    /// The sidebar's row.
    let scope: BookshelfScope
    /// Books are being copied into the library.
    let importing: Bool
    let onImport: () -> Void
    let onOpen: (ReadingBook) -> Void
    /// Deletes the books the reader confirmed.
    let onDelete: ([ReadingBook]) -> Void

    /// 最近閱讀 until the reader picks another; not iOS's 手動, since the Mac cannot reorder its
    /// shelf by hand yet.
    @AppStorage(BookSortOrder.storageKey) private var sortOrder = BookSortOrder.recentlyRead.rawValue
    @State private var selection = BookshelfSelection()
    @State private var booksToDelete: [ReadingBook] = []
    /// The books 新增分組… puts in the group it names.
    @State private var booksToGroup: [UUID] = []
    @State private var newGroupName = ""
    /// The grid takes the keyboard when the shelf shows, so Return opens the selected books.
    @FocusState private var gridFocused: Bool

    var body: some View {
        let shelf = library.books
        let books = scope.books(from: shelf, order: MacShelfSortPicker.order(sortOrder))
        let order = books.map(\.id)
        let picked = selection.picked(from: books)
        // Worked out once for every selected book's two menus.
        let pickedTargets = MacShelfMenuTargets(picked)
        Group {
            if shelf.isEmpty {
                ContentUnavailableView {
                    Label(localized("書架還是空的"), systemImage: "books.vertical")
                } actions: {
                    Button(localized("Mac.ImportBooks"), action: onImport)
                        .disabled(importing)
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 132, maximum: 168), spacing: 24)],
                              spacing: 28) {
                        ForEach(books) { book in
                            let isSelected = selection.ids.contains(book.id)
                            let targets = selection.targets(of: book, picked: pickedTargets) { MacShelfMenuTargets([$0]) }
                            MacShelfBookCell(book: book, isSelected: isSelected) {
                                bookMenu(for: targets)
                            }
                            // One tap gesture, not a single and a double one: a single one beside a
                            // double waits out the double-click time, and the keys held by then
                            // need not be the ones the click was made with.
                            .onTapGesture { clicked(book, in: order) }
                            .contextMenu { bookMenu(for: targets) }
                            // Dragged onto a group in the sidebar: the books it would act on.
                            .draggable(MacShelfDrag.payload(targets.ids))
                            .accessibilityAction { onOpen(book) }
                            // ⌘-click's selection, for VoiceOver.
                            .accessibilityAction(named: localized(isSelected ? "取消選取" : "選取")) {
                                selection.click(book.id, .toggle, in: order)
                            }
                        }
                    }
                    .padding(28)
                }
                // A click between the books picks none.
                .background {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { selection.clear() }
                }
                .focusable()
                .focusEffectDisabled()
                .focused($gridFocused)
                .onAppear { gridFocused = true }
                .onKeyPress(.return) {
                    guard !picked.isEmpty else { return .ignored }
                    picked.forEach(onOpen)
                    return .handled
                }
                .onCommand(#selector(NSResponder.selectAll(_:))) { selection.selectAll(order) }
                .onExitCommand { selection.clear() }
                .onDeleteCommand(perform: picked.isEmpty ? nil : { booksToDelete = picked })
            }
        }
        // A deleted book, or one another sidebar row leaves out, is not acted on.
        .onChange(of: order) { _, order in selection.keep(order) }
        .navigationTitle(scope.title)
        .focusedSceneValue(\.macShelfOrder, $sortOrder)
        .focusedSceneValue(\.macShelfNewGroup, picked.isEmpty ? nil : { askForNewGroup(picked.map(\.id)) })
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if importing {
                    ProgressView().controlSize(.small)
                } else {
                    Button(action: onImport) {
                        Label(localized("Mac.ImportBooks"), systemImage: "plus")
                    }
                    .help(localized("Mac.ImportBooks"))
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    MacShelfSortPicker(selection: $sortOrder)
                } label: {
                    Label(localized("更多選項"), systemImage: "ellipsis")
                }
                .help(localized("更多選項"))
            }
        }
        .alert(
            localized("確認刪除"),
            isPresented: Binding(get: { !booksToDelete.isEmpty }, set: { if !$0 { booksToDelete = [] } })
        ) {
            Button(localized("刪除"), role: .destructive) {
                onDelete(booksToDelete)
            }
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
                let name = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
                library.setGroups(Dictionary(uniqueKeysWithValues: booksToGroup.map { ($0, name) }))
            }
            .disabled(newGroupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button(localized("取消"), role: .cancel) {}
        }
    }

    /// The menu of a book's ••• and of its right-click, for `menuTargets` (the selection, or the one
    /// book): the same items as the iOS shelf's book menu that work on the Mac.
    @ViewBuilder
    private func bookMenu(for menuTargets: MacShelfMenuTargets) -> some View {
        let targets = menuTargets.ids
        let pins = menuTargets.pins
        Button(localized("開始閱讀")) { menuTargets.books.forEach(onOpen) }
        Button(BookshelfPinLabel.title(isPinned: !pins)) {
            library.setPinned(pins, bookIds: targets)
        }
        Menu(localized("加入分組")) {
            ForEach(library.allGroups, id: \.self) { group in
                Button(group) { library.setGroups(Dictionary(uniqueKeysWithValues: targets.map { ($0, group) })) }
                    .disabled(menuTargets.sharedGroup == group)
            }
            if !library.allGroups.isEmpty { Divider() }
            Button(localized("Mac.NewGroup")) { askForNewGroup(targets) }
        }
        if menuTargets.hasGroup {
            Button(localized("移出分組")) {
                library.setGroups(Dictionary(uniqueKeysWithValues: targets.map { ($0, "") }))
            }
        }
        Divider()
        Button(localized("刪除書籍"), role: .destructive) { booksToDelete = menuTargets.books }
    }

    private func askForNewGroup(_ books: [UUID]) {
        newGroupName = ""
        booksToGroup = books
    }

    /// A click on a book: the second click of a double click opens it; otherwise the keys held
    /// with the click pick it alone, add or remove it (⌘), or pick the books up to it (⇧).
    private func clicked(_ book: ReadingBook, in order: [UUID]) {
        // The click being handled: the gesture ends on its mouse-up.
        let event = NSApp.currentEvent
        if event?.clickCount == 2 {
            onOpen(book)
            return
        }
        let flags = event?.modifierFlags ?? NSEvent.modifierFlags
        selection.click(book.id, flags.contains(.command) ? .toggle : flags.contains(.shift) ? .range : .only, in: order)
    }
}

/// The books a book's menu acts on, and what its items say about them. Every cell in view builds
/// its menus with the shelf, so with the whole shelf selected nothing here is read per cell.
private struct MacShelfMenuTargets {
    let books: [ReadingBook]
    let ids: [UUID]
    /// 置頂 pins them: one of them is not pinned yet.
    let pins: Bool
    /// One of them is in a group, for 移出分組.
    let hasGroup: Bool
    /// The group all of them are in already; nil when they differ.
    let sharedGroup: String?

    init(_ books: [ReadingBook]) {
        self.books = books
        ids = books.map(\.id)
        pins = books.contains { !$0.isPinned }
        hasGroup = books.contains { !$0.group.isEmpty }
        let first = books.first?.group
        sharedGroup = books.allSatisfy { $0.group == first } ? first : nil
    }
}

/// What a book dragged off the shelf carries: the identifiers of the books it moves, one per line.
/// A group in the sidebar takes the drop (`MacShelfSidebar`).
enum MacShelfDrag {
    static func payload(_ books: [UUID]) -> String {
        books.map(\.uuidString).joined(separator: "\n")
    }

    /// The books in dropped text; text that names none (dragged in from elsewhere) gives none.
    static func books(in items: [String]) -> [UUID] {
        items.flatMap { $0.split(whereSeparator: \.isNewline) }.compactMap { UUID(uuidString: String($0)) }
    }
}

/// 排序 ▸ in the shelf's ••• menu and the menu bar's 顯示方式: the orders iOS offers but 手動.
struct MacShelfSortPicker: View {
    @Binding var selection: String

    /// The order the shelf shows for a stored value: one the picker offers, else 最近閱讀, so the
    /// shelf never sorts in an order neither menu marks.
    static func order(_ stored: String) -> BookSortOrder {
        switch BookSortOrder(rawValue: stored) {
        case .some(let order) where order != .manual: order
        default: .recentlyRead
        }
    }

    var body: some View {
        Picker(localized("排序"), selection: $selection) {
            Text(localized("最近閱讀")).tag(BookSortOrder.recentlyRead.rawValue)
            Text(localized("書名")).tag(BookSortOrder.title.rawValue)
            Text(localized("作者")).tag(BookSortOrder.author.rawValue)
        }
        .pickerStyle(.menu)
    }
}

extension FocusedValues {
    /// The shelf's order while the library window is in front, for the menu bar.
    @Entry var macShelfOrder: Binding<String>?
    /// 新增分組… for the shelf's selection; nil while no book is selected.
    @Entry var macShelfNewGroup: (() -> Void)?
}

/// One book on the shelf: its cover (or its title on a plain card), title, author and how far
/// it has been read.
private struct MacShelfBookCell<BookMenu: View>: View {
    let book: ReadingBook
    let isSelected: Bool
    /// The ••• under the cover: the same menu as the book's right-click.
    @ViewBuilder let menu: () -> BookMenu

    @State private var cover: PlatformImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                if let cover {
                    Image(nsImage: cover)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Rectangle()
                        .fill(.quaternary)
                        .overlay {
                            Text(book.title)
                                .font(.headline)
                                .multilineTextAlignment(.center)
                                .padding(12)
                        }
                }
            }
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 3)
            }
            .shadow(radius: 2, y: 1)
            Text(book.title)
                .font(.callout)
                .lineLimit(2)
            HStack {
                Text(book.author)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(progressText)
                    .monospacedDigit()
                // VoiceOver reaches the same items through the book's right-click menu.
                Menu(content: menu) {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(localized("更多"))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(book.title)
        .accessibilityValue("\(book.author), \(progressText)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .task(id: book.coverImagePath) { await loadCover() }
    }

    private var progressText: String {
        book.currentPosition >= 1 ? localized("已讀完")
            : book.currentPosition > 0 ? book.currentPosition.formatted(.percent.precision(.fractionLength(0)))
            : localized("未讀")
    }

    private func loadCover() async {
        guard let filename = book.coverImagePath else {
            cover = nil
            return
        }
        let size = CoverPixelSize.fitting(pointSize: CGSize(width: 168, height: 252),
                                          scale: NSScreen.main?.backingScaleFactor ?? 2) ?? .standard
        let result = await CoverImagePipeline.shared.image(for: CoverImageRequest(source: .bookCover(filename: filename),
                                                                                  size: size))
        switch result {
        case .image(let image):
            cover = image
        case .unavailable(let reason):
            AppLogger.cache("Mac shelf cover unavailable: \(reason)", level: .notice)
            cover = nil
        case .superseded, .cancelled:
            break
        }
    }
}

#Preview {
    MacShelfView(scope: .everything, importing: false, onImport: {}, onOpen: { _ in }, onDelete: { _ in })
        .environmentObject(BookStore(metadataFileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-shelf-preview.json")))
        .frame(width: 720, height: 480)
}
