import SwiftUI

/// A card of a layout of lists whose list has no page of its own (繼續閱讀, 相關, a 書架 group…;
/// `HomeListCards.swift`), as a grid: a shelf list whole, the card having drawn only its first
/// books; any other, the books the card drew, frozen when it was made. A book opens what its card
/// on the home opens (`ExplorePush.card`).
struct HomeListPage: View {
    let route: HomeListRoute
    @EnvironmentObject private var store: BookStore
    @Environment(\.explorePush) private var push
    /// A shelf list as the shelf had it when the page last came into view
    /// (`ShelfProvider.wholeList(of:)`); nil for a list that is all in the route.
    @State private var whole: [CollectionEntry]?

    private var cards: [HomeCardContent] {
        let entries = whole ?? route.entries
        return SourcePerfTrace.span("home.list.cards", "entries=\(entries.count)", thresholdMs: 16) {
            HomeRowContent(entries: entries, store: store).cards
        }
    }

    var body: some View {
        let cards = cards
        ScrollView {
            // Not a `LazyVStack`: the grid draws its covers once it has measured its width
            // (`ModuleListPage`). The grid itself is lazy.
            VStack(spacing: DSSpacing.lg) {
                if cards.isEmpty {
                    ContentUnavailableView { UnavailableLabel(localized("此目錄沒有內容"), systemImage: "books.vertical") }
                } else {
                    HomeSectionCards(layout: HomeSectionLayout(style: .coverGrid), cards: cards,
                                     rowID: "home.list.\(route.title)", hasShowAll: false) { card, _ in
                        if let work = card.route { push?(.card(work, in: route.binding)) }
                    }
                }
            }
            .padding(.bottom, DSSpacing.xxl)
        }
        .softScrollEdges()
        .navigationTitle(route.title)
        .toolbarTitleDisplayMode(.inline)
        .themedAppSurface(for: .explore)
        // Each time, as the home's shelf rows do (`HomeModel.reloadLocal`): a book read from here
        // moves in 繼續閱讀.
        .onAppear { whole = ShelfProvider(store: store).wholeList(of: route) }
    }
}

#Preview("卡片的書") {
    NavigationStack {
        HomeListPage(route: HomeListRoute(title: "相關", binding: .related,
                                          entries: PublicLibraryCollection.all[0].books.prefix(6).map(CollectionEntry.bundledGutenberg)))
    }
    .environmentObject(BookStore())
}

#Preview("卡片的書：空") {
    NavigationStack {
        HomeListPage(route: HomeListRoute(title: "書架", binding: .bookshelf, entries: []))
    }
    .environmentObject(BookStore())
}
