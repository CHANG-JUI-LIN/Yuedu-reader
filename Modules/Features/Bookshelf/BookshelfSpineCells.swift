import SwiftUI
import UIKit

// MARK: - Open-book transition

/// The book the open-book transition has off the shelf: its place stands empty meanwhile.
/// Read by one modifier in each cell, so a book leaving redraws no spine.
@MainActor
@Observable
final class ShelfSpineLift {
    var bookID: UUID?
}

/// What the tapped spine was drawn on, for the transition to draw it again.
struct BookshelfTappedSpine: Equatable {
    var ground: BookSpineGround
}

private struct HidesLiftedSpine: ViewModifier {
    let bookID: UUID
    let lift: ShelfSpineLift

    func body(content: Content) -> some View {
        content.opacity(lift.bookID == bookID ? 0 : 1)
    }
}

/// A spine as one picture, for the transition, which carries pictures rather than views.
enum BookSpineSnapshot {
    @MainActor
    static func image(
        book: ReadingBook,
        size: CGSize,
        ground: BookSpineGround,
        cover: UIImage?,
        typeScale: CGFloat,
        unreadChapters: Int?,
        colorScheme: ColorScheme,
        dynamicTypeSize: DynamicTypeSize
    ) -> UIImage? {
        let face = BookSpineFace(
            book: book, size: size, ground: ground, typeScale: typeScale, unreadChapters: unreadChapters
        ) {
            if let cover {
                Image(uiImage: cover).resizable().scaledToFill()
            } else {
                Color.clear
            }
        }
        let renderer = ImageRenderer(
            content: face
                .environment(\.colorScheme, colorScheme)
                .environment(\.dynamicTypeSize, dynamicTypeSize)
        )
        renderer.scale = 3
        return renderer.uiImage
    }
}

// MARK: - Book

/// Passes on what the cover slot reports, and takes its colour for the spine.
private struct SpineCoverObserver: CoverImageObserver {
    let report: BookshelfCoverReport
    let tint: CoverTintObserver

    @MainActor func coverDrew(_ image: PlatformImage) {
        report.coverDrew(image)
        tint.coverDrew(image)
    }
}

/// A book on the 書脊 shelf: its spine, which opens it. A long press offers what the ••• does in
/// the list and the grid.
struct BookSpineCell: View {
    let book: ReadingBook
    let size: CGSize
    /// Degrees the book leans on its neighbour, about its bottom-left corner.
    var lean: Double = 0
    var typeScale: CGFloat = 1
    /// 選取 is on: a tap selects the book instead of opening it.
    var isEditing = false
    var isSelected = false
    let lift: ShelfSpineLift
    let onOpen: (BookshelfTappedCover) -> Void
    var onToggleSelection: () -> Void = {}
    /// Where the spine stands, upright, and how far it leans.
    var onPlaceChange: ((CGRect, Double) -> Void)?
    let onEdit: () -> Void
    let onDelete: () -> Void
    var onShowWork: (() -> Void)?
    var onTogglePin: (() -> Void)?
    var onAddToGroup: (() -> Void)?
    var onExportTXT: (() -> Void)?
    var unreadChapters: Int?

    @State private var coverFrame = BookshelfCoverFrameBox()
    @State private var tint: CoverTint.RGB?
    @State private var drawsGenerated: Bool?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var ground: BookSpineGround {
        switch drawsGenerated {
        case true?: .paper
        case false?: tint.map(BookSpineGround.cover) ?? .pending
        case nil: .pending
        }
    }

    var body: some View {
        let report = BookshelfCoverReport(box: coverFrame, drawsGenerated: $drawsGenerated)
        Button(action: activate) {
            BookSpineFace(
                book: book, size: size, ground: ground, typeScale: typeScale, unreadChapters: unreadChapters
            ) {
                BookshelfCoverStyle.artwork(
                    for: book, colorScheme: colorScheme, displaySize: BookSpineFace<Color>.coverSize(spine: size)
                )
            }
            .environment(\.bookshelfDrawnCoverObserver, report)
            .environment(
                \.coverImageObserver, SpineCoverObserver(report: report, tint: CoverTintObserver(tint: $tint))
            )
            .opacity(isEditing && !isSelected ? DSLayout.bookshelfUnselectedCoverOpacity : 1)
            .overlay(alignment: .bottom) {
                if isEditing {
                    BookshelfSelectionMark(isSelected: isSelected)
                        .padding(.bottom, DSSpacing.sm)
                        .transition(.opacity)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: DSLayout.bookshelfSpineCornerRadius))
        .contextMenu {
            if !isEditing {
                BookActionItems(
                    isPinned: book.isPinned, onEdit: onEdit, onDelete: onDelete, onShowWork: onShowWork,
                    onTogglePin: onTogglePin, onAddToGroup: onAddToGroup, onExportTXT: onExportTXT
                )
            }
        }
        .modifier(HidesLiftedSpine(bookID: book.id, lift: lift))
        // A selected book is pulled up out of the row; with Reduce Motion the dimming and the
        // mark alone tell it apart.
        .offset(y: isEditing && isSelected && !reduceMotion ? -DSLayout.bookshelfSpineSelectedLift : 0)
        .animation(DSAnimation.standard, value: isSelected)
        .rotationEffect(.degrees(lean), anchor: .bottomLeading)
        // Outside the lean, so the frame is the upright spine's.
        .reportBookshelfFrame(into: coverFrame) { onPlaceChange?($0, lean) }
        .onChange(of: lean) { _, lean in onPlaceChange?(coverFrame.frame, lean) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(BookshelfAccessibility.description(for: book, unreadChapters: unreadChapters))
        .accessibilityAddTraits(isEditing && isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { activate() }
        // The long press's menu, as rotor actions, as the grid's cell offers its •••.
        .accessibilityActions {
            if !isEditing {
                if let onShowWork {
                    Button(localized("作品詳情")) { onShowWork() }
                }
                if let onTogglePin {
                    Button(BookshelfPinLabel.title(isPinned: book.isPinned)) { onTogglePin() }
                }
                if let onAddToGroup {
                    Button(localized("加入分組")) { onAddToGroup() }
                }
                if let onExportTXT {
                    Button(localized("匯出 TXT")) { onExportTXT() }
                }
                Button(localized("編輯書籍資訊")) { onEdit() }
                Button(localized("刪除書籍"), role: .destructive) { onDelete() }
            }
        }
        .accessibilityIdentifier("home_book_spine")
    }

    private func activate() {
        if isEditing {
            onToggleSelection()
            return
        }
        var tapped = coverFrame.tappedCover()
        tapped.spine = BookshelfTappedSpine(ground: ground)
        onOpen(tapped)
    }
}

// MARK: - Group

/// A group on the 書脊 shelf: its slipcase, which opens the group.
struct BookSpineCaseCell: View {
    let name: String
    let books: [ReadingBook]
    let size: CGSize
    var typeScale: CGFloat = 1
    var isSelecting = false
    let onOpen: () -> Void
    var onRename: () -> Void = {}
    var onDissolve: () -> Void = {}
    @State private var confirmsDissolving = false

    var body: some View {
        Button(action: onOpen) {
            BookSpineCase(name: name, books: books, size: size, typeScale: typeScale)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if !isSelecting {
                BookshelfFolderActionItems(onRename: onRename, onDissolve: { confirmsDissolving = true })
            }
        }
        .confirmsDissolving(group: name, isPresented: $confirmsDissolving, onDissolve: onDissolve)
        .opacity(isSelecting ? DSLayout.bookshelfUnselectedCoverOpacity : 1)
        .disabled(isSelecting)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(BookshelfFolderLabel.accessibilityLabel(name: name, books: books))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpen() }
        .accessibilityActions {
            if !isSelecting {
                Button(localized("重命名分組")) { onRename() }
                Button(localized("解散分組"), role: .destructive) { confirmsDissolving = true }
            }
        }
        .accessibilityIdentifier("home_group_folder")
    }
}

// MARK: - Skipping unchanged cells

// As the grid's cells (`HomeView.swift`): closures never compare equal, so a cell is its book and
// its value inputs, plus which menu items are offered.

extension BookSpineCell: @MainActor Equatable {
    static func == (lhs: BookSpineCell, rhs: BookSpineCell) -> Bool {
        lhs.book == rhs.book
            && lhs.size == rhs.size
            && lhs.lean == rhs.lean
            && lhs.typeScale == rhs.typeScale
            && lhs.isEditing == rhs.isEditing
            && lhs.isSelected == rhs.isSelected
            && lhs.unreadChapters == rhs.unreadChapters
            && (lhs.onShowWork == nil) == (rhs.onShowWork == nil)
            && (lhs.onTogglePin == nil) == (rhs.onTogglePin == nil)
            && (lhs.onAddToGroup == nil) == (rhs.onAddToGroup == nil)
            && (lhs.onExportTXT == nil) == (rhs.onExportTXT == nil)
    }
}

extension BookSpineCaseCell: @MainActor Equatable {
    static func == (lhs: BookSpineCaseCell, rhs: BookSpineCaseCell) -> Bool {
        lhs.name == rhs.name
            && lhs.books == rhs.books
            && lhs.size == rhs.size
            && lhs.typeScale == rhs.typeScale
            && lhs.isSelecting == rhs.isSelecting
    }
}

#if DEBUG
#Preview("書脊書架") {
    let books = ["聊齋誌異", "水滸傳", "The Time Machine", "夜航船", "浮生六記", "老殘遊記", "道德經"].map {
        ReadingBook(title: $0, author: "作者", contentFilename: "")
    }
    let rows = BookSpineShelfLayout.rows(
        books.map {
            .init(id: $0.id.uuidString, size: BookSpineSize.book(title: $0.title, chapterCount: nil, scale: 1, typeScale: 1))
        },
        width: 350, spacing: DSLayout.bookshelfSpineSpacing
    )
    VStack(spacing: DSSpacing.xl) {
        ForEach(rows) { row in
            VStack(spacing: 0) {
                HStack(alignment: .bottom, spacing: DSLayout.bookshelfSpineSpacing) {
                    ForEach(row.slots) { slot in
                        BookSpineCell(
                            book: books[slot.index], size: slot.size, lean: slot.lean, lift: ShelfSpineLift(),
                            onOpen: { _ in }, onEdit: {}, onDelete: {}
                        )
                        .padding(.leading, slot.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                BookSpineLedge()
            }
        }
    }
    .frame(width: 350)
    .padding()
    .background(DSColor.groupedBackground)
}
#endif
