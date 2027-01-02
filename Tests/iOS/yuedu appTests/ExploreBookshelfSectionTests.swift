import Foundation
import SwiftUI
import Testing
import UIKit
@testable import yuedu_app

/// Feedback #24: 探索's 書架 section, the shelf's books on the home.
@MainActor
@Suite("Explore 書架 section", .serialized)
struct ExploreBookshelfSectionTests {
    private func titles(_ entries: [CollectionEntry]) -> [String] {
        entries.compactMap { entry in
            if case .item(_, let summary, _) = entry { summary.title } else { nil }
        }
    }

    @Test("it lists the shelf in the 書架 tab's order, books only, the first twenty")
    func shelfInTabOrder() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BookshelfSection-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BookStore(metadataFileURL: folder.appendingPathComponent("books_meta.json"))
        defer { store.waitForQueuedWrites() }
        for title in ["Charlie", "Alpha", "Bravo"] {
            var book = ReadingBook(title: title, author: "", source: "local_epub", contentFilename: "\(title).epub")
            book.group = "小說"
            store.saveReadingBook(book)
        }
        let section = HomeSection(layout: .row, binding: .bookshelf)

        let manual = ShelfProvider(store: store, sortOrder: { .manual })
        #expect(manual.loadPolicy(for: section) == .local)
        let shelf = try await manual.load(section)
        // A group's books are listed with the rest; the group itself is no chip.
        #expect(shelf.count == 3)
        #expect(titles(shelf) == store.books.map(\.title))

        let byTitle = ShelfProvider(store: store, sortOrder: { .title })
        #expect(titles(try await byTitle.load(section)) == ["Alpha", "Bravo", "Charlie"])

        for index in 0..<HomeRow.limit {
            store.saveReadingBook(ReadingBook(title: "Book \(index)", author: "", source: "local_epub",
                                              contentFilename: "book\(index).epub"))
        }
        #expect(try await manual.load(section).count == HomeRow.limit)
    }

    private func book(_ title: String, group: String = "") -> ReadingBook {
        var book = ReadingBook(title: title, author: "", source: "local_epub", contentFilename: "\(title).epub")
        book.group = group
        return book
    }

    /// 45 books in 小說, held last to first, 25 in no group and one in 漫畫.
    private func groupedStore(in folder: URL) -> BookStore {
        let store = BookStore(metadataFileURL: folder.appendingPathComponent("books_meta.json"))
        store.books = (1...45).reversed().map { book(String(format: "Novel %02d", $0), group: "小說") }
            + (1...25).map { book(String(format: "Loose %02d", $0)) } + [book("Comic", group: "漫畫")]
        return store
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BookshelfSection-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func groupCards(_ provider: ShelfProvider) async throws -> [CollectionSummary] {
        try await provider.load(HomeSection(layout: .collageCards, binding: .bookshelf)).compactMap { entry in
            if case .collection(let card) = entry { card } else { nil }
        }
    }

    private func route(of card: CollectionSummary) throws -> HomeListRoute {
        guard case .list(let route) = ExplorePlace.page(of: card, aozoraIndex: nil) else {
            throw CocoaError(.featureUnsupported)
        }
        return route
    }

    @Test("a group's card draws its first twenty, counts them all, and opens the whole group in the 書架 tab's order (FB-388)")
    func wholeGroup() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = groupedStore(in: folder)
        defer { store.waitForQueuedWrites() }
        let provider = ShelfProvider(store: store, sortOrder: { .title })

        let cards = try await groupCards(provider)
        #expect(cards.map(\.title) == ["小說", "漫畫", localized("未分組")])
        #expect(cards.map(\.bookCount) == [45, 1, 25])
        #expect(cards.map(\.bookEntries.count) == [HomeRow.limit, 1, HomeRow.limit])

        let novels = try route(of: cards[0])
        let whole = try #require(provider.wholeList(of: novels))
        #expect(titles(whole) == (1...45).map { String(format: "Novel %02d", $0) })
        #expect(Array(whole.prefix(HomeRow.limit)) == novels.entries, "the page grows from what the card drew")
        let comics = try route(of: cards[1])
        #expect(provider.wholeList(of: comics).map(titles) == ["Comic"])
        let loose = try route(of: cards[2])
        #expect(provider.wholeList(of: loose).map(titles) == (1...25).map { String(format: "Loose %02d", $0) })

        // As the shelf has the group when its page shows, not as the card found it.
        store.books.removeAll { $0.title == "Novel 03" }
        #expect(provider.wholeList(of: novels)?.count == 44)
    }

    @Test("繼續閱讀 and 之前讀過 open whole too; 相關, all of which its card drew, stays as drawn")
    func wholeReadingLists() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BookStore(metadataFileURL: folder.appendingPathComponent("books_meta.json"))
        defer { store.waitForQueuedWrites() }
        store.books = (1...55).map { index in
            var opened = book("Book \(index)")
            opened.lastOpenedDate = Date(timeIntervalSinceReferenceDate: Double(index))
            // The first 25 were taken out of 繼續閱讀 since.
            if index <= 25 { opened.continueReadingHiddenAt = Date(timeIntervalSinceReferenceDate: 1_000) }
            return opened
        }
        let provider = ShelfProvider(store: store, sortOrder: { .manual })
        func whole(_ binding: HomeSectionBinding) -> [CollectionEntry]? {
            provider.wholeList(of: HomeListRoute(title: "", binding: binding, entries: []))
        }
        #expect(whole(.continueReading).map(titles) == (26...55).reversed().map { "Book \($0)" })
        #expect(whole(.readBefore).map(titles) == (1...25).reversed().map { "Book \($0)" })
        for binding: HomeSectionBinding in [.related, .nextInSeries, .latest] {
            #expect(whole(binding) == nil, "\(binding)")
        }
    }

    @Test("a group's page is as long as its whole group, not as its card's twenty")
    func groupPage() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = groupedStore(in: folder)
        defer { store.waitForQueuedWrites() }
        // The page reads the order the 書架 tab saved, which only moves the books about.
        let provider = ShelfProvider(store: store)
        let novels = try route(of: try await groupCards(provider)[0])
        let whole = try #require(provider.wholeList(of: novels))
        #expect(novels.entries.count == HomeRow.limit && whole.count == 45)

        // 相關's page draws what its route holds: pages known to draw twenty and 45.
        let twenty = try await pageHeight(HomeListRoute(title: "小說", binding: .related, entries: novels.entries), store: store)
        let all = try await pageHeight(HomeListRoute(title: "小說", binding: .related, entries: whole), store: store)
        #expect(all > twenty)
        let page = try await pageHeight(novels, store: store)
        #expect(abs(page - all) < 1, "page \(page), twenty \(twenty), all \(all)")
    }

    /// The height of the page's content once it stops changing.
    private func pageHeight(_ route: HomeListRoute, store: BookStore) async throws -> CGFloat {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = UIHostingController(rootView: NavigationStack { HomeListPage(route: route) }.environmentObject(store))
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        func scrollView(in view: UIView) -> UIScrollView? {
            (view as? UIScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
        }
        var height: CGFloat = 0
        var unchanged = 0
        let deadline = ContinuousClock.now + .seconds(20)
        while unchanged < 50, ContinuousClock.now < deadline {
            window.layoutIfNeeded()
            let now = window.rootViewController.flatMap { scrollView(in: $0.view) }?.contentSize.height ?? 0
            unchanged = now > 0 && now == height ? unchanged + 1 : 0
            height = now
            await Task.yield()
        }
        try #require(unchanged >= 50, "the page never settled")
        return height
    }

    @Test("it is saved by name, offered under App 資料, titled 書架, and keeps books read to the end")
    func binding() throws {
        let section = HomeSection(layout: .coverGrid, binding: .bookshelf)
        let data = try JSONEncoder().encode(section)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((json["binding"] as? [String: Any])?["type"] as? String == "bookshelf")
        #expect(try JSONDecoder().decode(HomeSection.self, from: data) == section)

        #expect(HomeSectionBinding.bookshelf.contentOwner == .appData)
        #expect(HomeSectionBinding.appData.contains(.bookshelf))
        #expect(section.isEditable)
        #expect(section.displayTitle(sourceName: "") == localized("書架"))
        #expect(!HomeReadFilter(hides: true, isRead: { _ in true }).hides(in: .bookshelf))
    }
}
