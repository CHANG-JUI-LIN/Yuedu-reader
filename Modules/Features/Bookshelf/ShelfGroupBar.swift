/// What the bar above the shelf's pages offers: the 書籍類型 in use, and the pages to move
/// between.
struct ShelfGroupBar: Equatable {
    /// The 書籍類型 chip, while a filter is in use: it says why books are missing, with or
    /// without groups.
    let showsCategory: Bool
    /// The pages with a chip. 全部 alone has none: already the page in view, its chip would do
    /// nothing, and beside the 書籍類型 chip it reads as a way to clear the filter (FB-381).
    let groupPages: [String]

    /// `pages`: the shelf's pages, 全部 (`""`) then each group.
    init(pages: [String], category: BookshelfCategory) {
        showsCategory = category != .all
        groupPages = pages.count > 1 ? pages : []
    }

    var isShown: Bool { showsCategory || !groupPages.isEmpty }
}
