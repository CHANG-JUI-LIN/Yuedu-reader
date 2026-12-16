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
    /// Deletes a book the reader confirmed.
    let onDelete: (ReadingBook) -> Void

    /// 最近閱讀 until the reader picks another; not iOS's 手動, since the Mac cannot reorder its
    /// shelf by hand yet.
    @AppStorage(BookSortOrder.storageKey) private var sortOrder = BookSortOrder.recentlyRead.rawValue
    @State private var bookToDelete: ReadingBook?
    @State private var selection: UUID?
    /// The grid takes the keyboard when the shelf shows, so Return opens the selected book.
    @FocusState private var gridFocused: Bool

    var body: some View {
        let shelf = library.books
        let books = scope.books(from: shelf, order: BookSortOrder(rawValue: sortOrder) ?? .recentlyRead)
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
                            MacShelfBookCell(book: book, isSelected: selection == book.id)
                                .onTapGesture(count: 2) { onOpen(book) }
                                .onTapGesture { selection = book.id }
                                .contextMenu {
                                    Button(localized("開始閱讀")) { onOpen(book) }
                                    Divider()
                                    Button(localized("刪除書籍"), role: .destructive) { bookToDelete = book }
                                }
                                .accessibilityAction { onOpen(book) }
                        }
                    }
                    .padding(28)
                }
                .focusable()
                .focusEffectDisabled()
                .focused($gridFocused)
                .onAppear { gridFocused = true }
                .onKeyPress(.return) {
                    guard let selection, let book = books.first(where: { $0.id == selection }) else { return .ignored }
                    onOpen(book)
                    return .handled
                }
            }
        }
        .navigationTitle(scope.title)
        .focusedSceneValue(\.macShelfOrder, $sortOrder)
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
            isPresented: Binding(get: { bookToDelete != nil }, set: { if !$0 { bookToDelete = nil } })
        ) {
            Button(localized("刪除"), role: .destructive) {
                if let book = bookToDelete { onDelete(book) }
            }
            Button(localized("取消"), role: .cancel) {}
        } message: {
            if let book = bookToDelete {
                Text(String(format: localized("確定要從書架刪除《%@》嗎？"), book.title))
            }
        }
    }

}

/// 排序 ▸ in the shelf's ••• menu and the menu bar's 顯示方式: the orders iOS offers but 手動.
struct MacShelfSortPicker: View {
    @Binding var selection: String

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
}

/// One book on the shelf: its cover (or its title on a plain card), title, author and how far
/// it has been read.
private struct MacShelfBookCell: View {
    let book: ReadingBook
    let isSelected: Bool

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
