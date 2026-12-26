import AppKit
import SwiftUI

/// The shelf as covers: 繼續閱讀 atop 全部類型, then the books. A click selects as in Finder, a
/// double click or Return opens, the arrow keys move, and a drag puts the books in a group of the
/// sidebar or, in 手動 order, somewhere else on the shelf.
struct MacShelfGrid<BookMenu: View>: View {
    let books: [ReadingBook]
    @Binding var selection: BookshelfSelection
    /// Nil while the shelf does not show them.
    let unreadChapters: ShelfUnreadChapters?
    let continueReading: [ReadingBook]
    /// 手動 order: a drop on a book puts the dragged ones before it.
    let reorders: Bool
    let actions: MacShelfActions
    @ViewBuilder let menu: (MacShelfMenuTargets) -> BookMenu

    /// The grid takes the keyboard when the shelf shows, so Return opens the selected books.
    @FocusState private var isFocused: Bool
    @State private var columns = 1

    var body: some View {
        let order = books.map(\.id)
        let picked = selection.picked(from: books)
        // Worked out once for every selected book's two menus.
        let pickedTargets = MacShelfMenuTargets(picked)
        ScrollViewReader { scroll in
            ScrollView {
                if !continueReading.isEmpty {
                    BookshelfContinueReadingStrip(
                        books: continueReading, onOpen: actions.open, onRemove: actions.removeFromContinueReading,
                        onShowWork: actions.showWork, horizontalInset: DSLayout.macShelfMargin
                    )
                    .padding(.top, DSSpacing.md)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: DSLayout.macShelfCoverMinWidth, maximum: DSLayout.macShelfCoverMaxWidth),
                                             spacing: DSLayout.macShelfColumnSpacing, alignment: .top)],
                          spacing: DSLayout.macShelfMargin) {
                    ForEach(books) { book in
                        let targets = selection.targets(of: book, picked: pickedTargets) { MacShelfMenuTargets([$0]) }
                        cell(book, targets: targets, order: order)
                    }
                }
                .padding(DSLayout.macShelfMargin)
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { columns = Self.columns(in: $0) }
            }
            // A click between the books picks none.
            .background {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { selection.clear() }
            }
            .focusable()
            .focusEffectDisabled()
            .focused($isFocused)
            .onAppear { isFocused = true }
            .onKeyPress(.return) {
                guard !picked.isEmpty else { return .ignored }
                picked.forEach(actions.open)
                return .handled
            }
            .onMoveCommand { direction in
                let step = switch direction {
                case .left: -1
                case .right: 1
                case .up: -columns
                case .down: columns
                @unknown default: 0
                }
                if let book = selection.move(by: step, in: order) { scroll.scrollTo(book) }
            }
            .onCommand(#selector(NSResponder.selectAll(_:))) { selection.selectAll(order) }
            .onExitCommand { selection.clear() }
            .onDeleteCommand(perform: picked.isEmpty ? nil : { actions.delete(picked) })
        }
    }

    /// The columns an adaptive grid makes in `width`, its padding included.
    private static func columns(in width: CGFloat) -> Int {
        let inner = width - 2 * DSLayout.macShelfMargin
        return max(1, Int((inner + DSLayout.macShelfColumnSpacing)
            / (DSLayout.macShelfCoverMinWidth + DSLayout.macShelfColumnSpacing)))
    }

    private func cell(_ book: ReadingBook, targets: MacShelfMenuTargets, order: [UUID]) -> some View {
        let isSelected = selection.ids.contains(book.id)
        return MacShelfBookCell(book: book, isSelected: isSelected, unreadChapters: unreadChapters?.count(of: book.id)) {
            menu(targets)
        }
        // One tap gesture, not a single and a double one: a single one beside a double waits out
        // the double-click time, and the keys held by then need not be the ones the click was
        // made with.
        .onTapGesture { clicked(book, in: order) }
        .contextMenu { menu(targets) }
        // Dragged onto a group in the sidebar, or another book: the books it would act on.
        .draggable(MacShelfDrag.payload(targets.ids))
        .modifier(MacShelfReorderDrop(before: reorders ? book.id : nil, move: actions.move))
        .accessibilityAction { actions.open(book) }
        // ⌘-click's selection, for VoiceOver.
        .accessibilityAction(named: localized(isSelected ? "取消選取" : "選取")) {
            selection.click(book.id, .toggle, in: order)
        }
    }

    /// A click on a book: the second click of a double click opens it; otherwise the keys held
    /// with the click pick it alone, add or remove it (⌘), or pick the books up to it (⇧).
    private func clicked(_ book: ReadingBook, in order: [UUID]) {
        // The click being handled: the gesture ends on its mouse-up.
        let event = NSApp.currentEvent
        if event?.clickCount == 2 {
            actions.open(book)
            return
        }
        isFocused = true
        let flags = event?.modifierFlags ?? NSEvent.modifierFlags
        selection.click(book.id, flags.contains(.command) ? .toggle : flags.contains(.shift) ? .range : .only, in: order)
    }
}

/// Takes the books dropped on one of the shelf's: they go before it, and a line beside it says so
/// while they are over it. A file dragged in from Finder is not the shelf's, and passes through to
/// the window's importer.
private struct MacShelfReorderDrop: ViewModifier {
    /// Nil where the shelf's order is not the reader's to change.
    let before: UUID?
    let move: ([UUID], UUID?) -> Void
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        if let before {
            content
                .overlay(alignment: .leading) {
                    if isTargeted {
                        Capsule()
                            .fill(DSColor.accent)
                            .frame(width: DSLayout.macShelfDropLineWidth)
                            .offset(x: -DSLayout.macShelfColumnSpacing / 2)
                    }
                }
                .dropDestination(for: String.self) { items, _ in
                    let books = MacShelfDrag.books(in: items).filter { $0 != before }
                    guard !books.isEmpty else { return false }
                    move(books, before)
                    return true
                } isTargeted: { isTargeted = $0 }
        } else {
            content
        }
    }
}

/// One book on the shelf: its cover, title, author and how far it has been read.
private struct MacShelfBookCell<BookMenu: View>: View {
    let book: ReadingBook
    let isSelected: Bool
    let unreadChapters: Int?
    /// The ••• under the cover: the same menu as the book's right-click.
    @ViewBuilder let menu: () -> BookMenu
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: DSLayout.bookshelfGridCoverTitleSpacing) {
            cover
            Text(book.title)
                .font(DSFont.bookshelfGridTitle(compact: false))
                .foregroundStyle(DSColor.textPrimary)
                .lineLimit(2)
            HStack(spacing: DSSpacing.xs) {
                if book.isPinned {
                    Image(systemName: "pin.fill")
                }
                Text(book.author.isEmpty ? status : book.author)
                    .lineLimit(1)
                Spacer(minLength: DSSpacing.xs)
                if !book.author.isEmpty {
                    Text(status)
                        .monospacedDigit()
                        .fixedSize()
                }
                // VoiceOver reaches the same items through the book's right-click menu.
                Menu(content: menu) {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(localized("更多"))
                .opacity(isHovered || isSelected ? 1 : 0)
            }
            .font(DSFont.caption)
            .foregroundStyle(DSColor.textSecondary)
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(BookshelfAccessibility.description(for: book, unreadChapters: unreadChapters))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var status: String {
        if let unreadChapters { return BookshelfAccessibility.unread(unreadChapters) }
        return BookshelfAccessibility.readingStatus(for: book)
    }

    private var cover: some View {
        let shape = RoundedRectangle(cornerRadius: BookshelfCoverStyle.cornerRadius)
        return Color.clear
            .aspectRatio(DSLayout.discoverCoverAspectRatio, contentMode: .fit)
            .overlay {
                BookshelfCoverStyle.artwork(
                    for: book, colorScheme: colorScheme,
                    displaySize: CGSize(width: DSLayout.macShelfCoverMaxWidth,
                                        height: DSLayout.macShelfCoverMaxWidth / DSLayout.discoverCoverAspectRatio)
                )
            }
            .overlay(alignment: .bottom) {
                if book.currentPosition > 0, book.currentPosition < 0.99 {
                    HomeProgressBar(progress: min(max(book.currentPosition, 0), 1))
                }
            }
            .clipShape(shape)
            .overlay(alignment: .topLeading) {
                if book.hasNewChapterUpdate { MacShelfBadge(text: localized("更新")) }
            }
            .overlay(alignment: .topTrailing) {
                if let symbol = ContentKind(book.resolvedPipelineKind).coverBadgeSymbol {
                    MediaCoverBadge(systemImage: symbol, glyphSize: 11)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if book.offlineDownloadState == .downloading {
                    ProgressView()
                        .controlSize(.small)
                        .padding(DSSpacing.xs)
                        .background(.regularMaterial, in: Circle())
                        .padding(DSSpacing.xs)
                }
            }
            .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
            // Around the cover, not over it: the accent shows on any artwork.
            .overlay {
                if isSelected {
                    shape.inset(by: -DSLayout.macShelfSelectionWidth)
                        .strokeBorder(DSColor.accent, lineWidth: DSLayout.macShelfSelectionWidth)
                }
            }
    }
}

/// 更新 on a cover.
struct MacShelfBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(DSFont.caption2.weight(.bold))
            .foregroundStyle(DSColor.textOnAccent)
            .padding(.horizontal, DSSpacing.xs)
            .padding(.vertical, DSSpacing.xxs)
            .background(DSColor.accent, in: Capsule())
            .padding(DSSpacing.xs)
    }
}

#Preview {
    @Previewable @State var selection = BookshelfSelection()
    let books = (1...6).map { index in
        var book = ReadingBook(title: "第 \(index) 本書", author: "作者", contentFilename: "preview\(index).txt")
        book.currentPosition = Double(index) * 0.15
        return book
    }
    let actions = MacShelfActions(
        open: { _ in }, showWork: { _ in }, edit: { _ in }, exportTXT: { _ in }, delete: { _ in }, pin: { _, _ in },
        group: { _, _ in }, newGroup: { _ in }, removeFromContinueReading: { _ in }, move: { _, _ in }, share: { _ in }
    )
    MacShelfGrid(books: books, selection: $selection, unreadChapters: nil, continueReading: [], reorders: true,
                 actions: actions) { _ in Text(localized("更多")) }
        .frame(width: 640, height: 480)
}
