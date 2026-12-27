import SwiftUI

/// The shelf as a list: a table with the columns Finder and Apple Books give theirs. A double click
/// or Return opens, a click on 書名, 作者 or 最近閱讀 sorts by it, and a drag puts the books in a
/// group of the sidebar or, in 手動 order, elsewhere in the list.
struct MacShelfTable<BookMenu: View>: View {
    let books: [ReadingBook]
    @Binding var selection: BookshelfSelection
    /// Nil while the shelf does not show them.
    let unreadChapters: ShelfUnreadChapters?
    /// `BookSortOrder`'s raw value.
    @Binding var sortOrder: String
    let actions: MacShelfActions
    @ViewBuilder let menu: (MacShelfMenuTargets) -> BookMenu

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Table(of: ReadingBook.self, selection: ids, sortOrder: headerOrder) {
            TableColumn(localized("書名"), value: \.title) { title($0) }
                .width(min: 160, ideal: 280)
            TableColumn(localized("作者"), value: \.author) { text($0.author) }
                .width(min: 80, ideal: 120)
            TableColumn(localized("進度")) { text(status(of: $0)) }
                .width(min: 72, ideal: 96)
            TableColumn(localized("最近閱讀"), value: \.shelfRecency) { book in
                text(book.lastOpenedDate?.formatted(.relative(presentation: .named)) ?? "")
            }
            .width(min: 80, ideal: 110)
            TableColumn(localized("分組")) { text($0.group) }
                .width(min: 64, ideal: 96)
        } rows: {
            ForEach(books) { book in
                TableRow(book)
                    .draggable(MacShelfDrag.payload(dragged(with: book)))
            }
            .dropDestination(for: String.self) { index, items in
                guard sortOrder == BookSortOrder.manual.rawValue else { return }
                let moved = MacShelfDrag.books(in: items)
                let next = books[min(index, books.count)...].first { !moved.contains($0.id) }
                actions.move(moved, next?.id)
            }
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            let chosen = books.filter { ids.contains($0.id) }
            if !chosen.isEmpty { menu(MacShelfMenuTargets(chosen)) }
        } primaryAction: { ids in
            books.filter { ids.contains($0.id) }.forEach(actions.open)
        }
        .onDeleteCommand(perform: selection.ids.isEmpty ? nil : { actions.delete(selection.picked(from: books)) })
        .onExitCommand { selection.clear() }
        .scrollContentBackground(.hidden)
        .alternatingRowBackgrounds(.disabled)
    }

    private var ids: Binding<Set<UUID>> {
        Binding(get: { selection.ids }, set: { selection.replace($0) })
    }

    /// The column whose header the order lights up; 手動 lights none. A header sorts in the shelf's
    /// one direction for it, so a second click on it changes nothing.
    private var headerOrder: Binding<[KeyPathComparator<ReadingBook>]> {
        Binding(
            get: {
                switch BookSortOrder(rawValue: sortOrder) {
                case .title: [KeyPathComparator(\.title)]
                case .author: [KeyPathComparator(\.author)]
                case .recentlyRead: [KeyPathComparator(\.shelfRecency, order: .reverse)]
                case .manual, nil: []
                }
            },
            set: { order in
                let picked: BookSortOrder? = switch order.first?.keyPath {
                case \ReadingBook.title: .title
                case \ReadingBook.author: .author
                case \ReadingBook.shelfRecency: .recentlyRead
                default: nil
                }
                if let picked { sortOrder = picked.rawValue }
            }
        )
    }

    /// The whole selection when the row dragged is in it, otherwise that book.
    private func dragged(with book: ReadingBook) -> [UUID] {
        selection.ids.contains(book.id) ? selection.picked(from: books).map(\.id) : [book.id]
    }

    private func status(of book: ReadingBook) -> String {
        if let unread = unreadChapters?.count(of: book.id) { return BookshelfAccessibility.unread(unread) }
        return BookshelfAccessibility.readingStatus(for: book)
    }

    private func text(_ value: String) -> some View {
        Text(value)
            .foregroundStyle(DSColor.textSecondary)
            .lineLimit(1)
    }

    private func title(_ book: ReadingBook) -> some View {
        let size = CGSize(width: DSLayout.macShelfListCoverWidth,
                          height: DSLayout.macShelfListCoverWidth / DSLayout.discoverCoverAspectRatio)
        return HStack(spacing: DSSpacing.sm) {
            BookshelfCoverStyle.artwork(for: book, colorScheme: colorScheme, displaySize: size)
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: DSLayout.macShelfListCoverRadius))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                HStack(spacing: DSSpacing.xs) {
                    if book.isPinned {
                        Image(systemName: "pin.fill")
                            .font(DSFont.caption)
                            .foregroundStyle(DSColor.textSecondary)
                            .accessibilityLabel(localized("書架：已置頂"))
                    }
                    Text(book.title)
                        .foregroundStyle(DSColor.textPrimary)
                    if book.hasNewChapterUpdate {
                        Text(localized("更新"))
                            .font(DSFont.caption2.weight(.bold))
                            .foregroundStyle(DSColor.accent)
                            .accessibilityLabel(localized("有新章節"))
                    }
                }
                if let latest = book.latestChapterDisplayTitle {
                    Text(localized("最新") + " · " + latest)
                        .font(DSFont.caption)
                        .foregroundStyle(DSColor.textSecondary)
                }
            }
            .lineLimit(1)
        }
        .padding(.vertical, DSSpacing.xxs)
    }
}

private extension ReadingBook {
    /// What 最近閱讀 sorts by (`BookSortOrder.sorted`).
    var shelfRecency: Date { lastOpenedDate ?? addedDate }
}

#Preview {
    @Previewable @State var selection = BookshelfSelection()
    @Previewable @State var order = BookSortOrder.title.rawValue
    let books = (1...6).map { ReadingBook(title: "第 \($0) 本書", author: "作者", contentFilename: "preview\($0).txt") }
    let actions = MacShelfActions(
        open: { _ in }, showWork: { _ in }, edit: { _ in }, exportTXT: { _ in }, delete: { _ in }, pin: { _, _ in },
        group: { _, _ in }, newGroup: { _ in }, removeFromContinueReading: { _ in }, move: { _, _ in }, share: { _ in }
    )
    MacShelfTable(books: books, selection: $selection, unreadChapters: nil, sortOrder: $order, actions: actions) { _ in
        Text(localized("更多"))
    }
    .frame(width: 720, height: 480)
}
