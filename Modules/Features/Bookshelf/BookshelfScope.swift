import Foundation

/// What the Mac library window's sidebar shows on the shelf: one 書籍類型 or one 分組
/// (Technotes/MacLayout-2026-12-16.md §4.2). iOS filters the same shelf from the ••• menu and
/// the group bar instead.
enum BookshelfScope: Hashable, Sendable {
    case category(BookshelfCategory)
    case group(String)

    /// 全部類型: every book on the shelf.
    static let everything = BookshelfScope.category(.all)

    /// The sidebar's 書籍類型 for `shelf`: 全部類型, then each kind at least one book is, in the
    /// order iOS offers them.
    static func categories(for shelf: [ReadingBook]) -> [BookshelfCategory] {
        BookshelfCategory.offered(for: shelf, current: .all)
    }

    func includes(_ book: ReadingBook) -> Bool {
        switch self {
        case .category(let category): category.includes(book)
        case .group(let group): !group.isEmpty && book.group == group
        }
    }

    /// The books of `shelf` this item shows, in `order`.
    func books(from shelf: [ReadingBook], order: BookSortOrder) -> [ReadingBook] {
        order.sorted(shelf.filter(includes))
    }

    /// This item while the shelf still has a book it shows; 全部類型 once its last book is gone
    /// or has moved to another group, since the sidebar no longer lists it.
    func stillListed(in shelf: [ReadingBook]) -> BookshelfScope {
        self == .everything || shelf.contains(where: includes) ? self : .everything
    }

    /// The window's title: the sidebar row's name.
    var title: String {
        switch self {
        case .category(let category): category.title
        case .group(let group): group
        }
    }
}
