import SwiftUI

/// 繼續閱讀 atop the shelf's 全部 page (feedback #190, #93): the books opened most recently and
/// not finished or taken out since, newest first, as a row of covers to swipe through, the way
/// Apple Books' Continue sits over its library. The same books as 探索's 繼續閱讀
/// (`ReadingBook.isInContinueReading`); 從繼續閱讀移除 takes one out until it is opened again.
struct BookshelfContinueReadingStrip: View {
    let books: [ReadingBook]
    let onOpen: (ReadingBook) -> Void
    let onRemove: (ReadingBook) -> Void
    let onShowWork: (ReadingBook) -> Void
    /// The shelf's own margin, so the heading and the first cover line up with the books below.
    var horizontalInset: CGFloat = DSSpacing.lg
    /// Told where each cover is on screen, for a shelf whose books below are not covers.
    var onCoverFrameChange: ((ReadingBook.ID, CGRect) -> Void)?

    @ScaledMetric(relativeTo: .subheadline) private var coverWidth = DSLayout.bookshelfContinueCoverWidth
    @Environment(\.colorScheme) private var colorScheme

    /// The most the row lists; the rest are on the shelf below, under 最近閱讀 in that order.
    static let limit = 12

    /// `books`' members in 繼續閱讀, the last opened first, at most `limit`.
    static func books(from books: [ReadingBook]) -> [ReadingBook] {
        Array(
            books
                .compactMap { book in book.isInContinueReading ? book.lastOpenedDate.map { (book, $0) } : nil }
                .sorted { $0.1 > $1.1 }
                .prefix(limit)
                .map(\.0)
        )
    }

    private var coverSize: CGSize {
        let width = min(coverWidth, DSLayout.bookshelfContinueCoverMaxWidth)
        return CGSize(width: width, height: width / DSLayout.discoverCoverAspectRatio)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            Text(localized("繼續閱讀"))
                .font(DSFont.headline)
                .foregroundStyle(DSColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, horizontalInset)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: DSSpacing.md) {
                    ForEach(books) { book in
                        card(book)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, horizontalInset, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .sidewaysScroll()
            .scrollClipDisabled()
        }
        .padding(.vertical, DSSpacing.sm)
    }

    private func card(_ book: ReadingBook) -> some View {
        Button { onOpen(book) } label: {
            VStack(alignment: .leading, spacing: DSLayout.bookshelfGridCoverTitleSpacing) {
                Color.clear
                    .frame(width: coverSize.width, height: coverSize.height)
                    .overlay(
                        BookshelfCoverStyle.artwork(for: book, colorScheme: colorScheme, displaySize: coverSize)
                    )
                    .clipped()
                    .overlay(alignment: .bottom) {
                        if book.currentPosition > 0 {
                            HomeProgressBar(progress: min(max(book.currentPosition, 0), 1))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: BookshelfCoverStyle.cornerRadius))
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        onCoverFrameChange?(book.id, frame)
                    }
                    .overlay(alignment: .topTrailing) {
                        if let symbol = ContentKind(book.resolvedPipelineKind).coverBadgeSymbol {
                            MediaCoverBadge(systemImage: symbol, glyphSize: 11)
                        }
                    }
                Text(book.title)
                    .font(DSFont.caption)
                    .foregroundStyle(DSColor.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(width: coverSize.width, alignment: .leading)
                Text(BookshelfAccessibility.readingStatus(for: book))
                    .font(DSFont.caption2)
                    .foregroundStyle(DSColor.textSecondary)
                    .lineLimit(1)
                    .frame(width: coverSize.width, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { onShowWork(book) } label: {
                Label(localized("作品詳情"), systemImage: "info.circle")
            }
            Button { onRemove(book) } label: {
                Label(localized("從繼續閱讀移除"), systemImage: "minus.circle")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(BookshelfAccessibility.description(for: book))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpen(book) }
        .accessibilityActions {
            Button(localized("作品詳情")) { onShowWork(book) }
            Button(localized("從繼續閱讀移除")) { onRemove(book) }
        }
    }
}

#Preview("繼續閱讀") {
    let books = (1...4).map { index in
        var book = ReadingBook(title: "第 \(index) 本書", author: "作者", contentFilename: "preview\(index).txt")
        book.currentPosition = Double(index) * 0.2
        book.lastOpenedDate = Date().addingTimeInterval(Double(-index) * 3600)
        return book
    }
    BookshelfContinueReadingStrip(books: books, onOpen: { _ in }, onRemove: { _ in }, onShowWork: { _ in })
}
