import Foundation
import Testing
@testable import yuedu_app

/// The Mac library window's sidebar (Technotes/MacLayout-2026-12-16.md §4.2): which 書籍類型
/// and 分組 rows a shelf gets, what each row shows, and the row it falls back to once its last
/// book is gone.
@MainActor
struct BookshelfScopeTests {
    private func book(_ title: String, author: String = "", group: String = "", kind: BookPipelineKind = .epub,
                      online: Bool = false, opened: TimeInterval? = nil) -> ReadingBook {
        var book = ReadingBook(title: title, contentFilename: "\(title).epub")
        book.author = author
        book.group = group
        book.contentPipelineKind = kind
        book.isOnline = online
        book.lastOpenedDate = opened.map(Date.init(timeIntervalSince1970:))
        return book
    }

    @Test("the sidebar lists 全部類型 and only the kinds the shelf holds, in iOS's order")
    func categoriesFollowTheShelf() {
        #expect(BookshelfScope.categories(for: []) == [.all])
        let shelf = [book("Comic", kind: .manga), book("Local"), book("Web", kind: .html, online: true)]
        #expect(BookshelfScope.categories(for: shelf) == [.all, .online, .local, .comic])
    }

    @Test("a 書籍類型 row shows the books of that kind; 全部類型 shows every book")
    func categoryRowsFilterByKind() {
        let shelf = [book("Comic", kind: .manga), book("Local"), book("Audio", kind: .audio)]
        #expect(BookshelfScope.category(.comic).books(from: shelf, order: .title).map(\.title) == ["Comic"])
        #expect(BookshelfScope.category(.local).books(from: shelf, order: .title).map(\.title) == ["Local"])
        #expect(BookshelfScope.everything.books(from: shelf, order: .title).map(\.title) == ["Audio", "Comic", "Local"])
    }

    @Test("a 分組 row shows its group's books; no row shows the ungrouped ones as a group")
    func groupRowsFilterByGroup() {
        let shelf = [book("A", group: "Fantasy"), book("B"), book("C", group: "Fantasy"), book("D", group: "Poems")]
        #expect(BookshelfScope.group("Fantasy").books(from: shelf, order: .title).map(\.title) == ["A", "C"])
        #expect(BookshelfScope.group("").books(from: shelf, order: .title).isEmpty)
    }

    @Test("a row's books come in the shelf's order")
    func booksComeInTheChosenOrder() {
        let shelf = [
            book("Beta", author: "Zed", group: "G", opened: 100),
            book("Alpha", author: "Young", group: "G", opened: 300),
            book("Gamma", author: "Xu", group: "G", opened: 200),
        ]
        let scope = BookshelfScope.group("G")
        #expect(scope.books(from: shelf, order: .recentlyRead).map(\.title) == ["Alpha", "Gamma", "Beta"])
        #expect(scope.books(from: shelf, order: .title).map(\.title) == ["Alpha", "Beta", "Gamma"])
        #expect(scope.books(from: shelf, order: .author).map(\.title) == ["Gamma", "Alpha", "Beta"])
    }

    @Test("a row whose last book left falls back to 全部類型; a row with books stays")
    func emptiedRowsFallBack() {
        let shelf = [book("A", group: "Fantasy"), book("B")]
        #expect(BookshelfScope.group("Fantasy").stillListed(in: shelf) == .group("Fantasy"))
        #expect(BookshelfScope.group("Poems").stillListed(in: shelf) == .everything)
        #expect(BookshelfScope.category(.local).stillListed(in: shelf) == .category(.local))
        #expect(BookshelfScope.category(.comic).stillListed(in: shelf) == .everything)
        #expect(BookshelfScope.everything.stillListed(in: []) == .everything)
    }

    @Test("the window takes the row's name as its title")
    func titleIsTheRowsName() {
        #expect(BookshelfScope.group("Fantasy").title == "Fantasy")
        #expect(BookshelfScope.category(.comic).title == BookshelfCategory.comic.title)
    }
}
