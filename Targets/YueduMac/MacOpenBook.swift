//
//  MacOpenBook.swift
//  Yuedu Mac
//

import SwiftUI

/// The book in the window in front, as the menu bar's reader items use it: a text book
/// (`MacReaderSession`) or one of pictures (`MacPictureBook`). An item a book has no use for is off
/// in its `MacReaderMenuState`.
@MainActor
protocol MacOpenBook: AnyObject {
    /// 下一頁 (1) and 上一頁 (-1).
    func turn(by step: Int)
    /// 下一章 (1) and 上一章 (-1).
    func openChapter(by offset: Int)
    /// 返回: to the place left for a chapter, a mark or a search result.
    func goBack()
    func toggleBookmark()
    /// Opens a popover of the toolbar, or closes it.
    func toggle(_ panel: MacReaderPanel)
    /// 尋找下一個 (1) and 尋找上一個 (-1).
    func stepSearch(by step: Int)
    /// 放大 (1) and 縮小 (-1): the text of a text book, the pages of one of pictures.
    func enlarge(by step: Int)
    /// 實際大小.
    func resetSize()
    /// 開始自動捲動 and 暫停自動捲動.
    func toggleAutoScroll()
}

extension MacOpenBook {
    func goBack() {}
    func stepSearch(by step: Int) {}
    func toggleAutoScroll() {}
}

extension FocusedValues {
    /// The book open in the window in front, for the menu bar.
    @Entry var macReader: (any MacOpenBook)?
    /// What the menu bar offers for it. Nil too for a book that did not open.
    @Entry var macReaderMenu: MacReaderMenuState?
}

/// Which of the menu bar's reader items can be used now: a value the book's window publishes each
/// time it changes.
struct MacReaderMenuState: Equatable {
    var hasContents = false
    var hasPreviousChapter = false
    var hasNextChapter = false
    /// The book lists its bookmarks and its notes.
    var hasMarks = false
    var hasNotes = false
    var canBookmark = false
    var isBookmarked = false
    var canGoBack = false
    var canSearch = false
    var hasSearchResults = false
    var canEnlarge = false
    var canShrink = false
    /// Nil for a book that does not scroll by itself.
    var isAutoScrolling: Bool?
}

extension MacReaderMenuState {
    @MainActor
    init(_ reader: MacReaderSession, _ appearance: MacReaderAppearance) {
        hasContents = true
        hasPreviousChapter = reader.hasChapter(by: -1)
        hasNextChapter = reader.hasChapter(by: 1)
        hasMarks = reader.marks != nil
        hasNotes = hasMarks
        canBookmark = reader.canBookmark
        isBookmarked = reader.isBookmarked
        canGoBack = !reader.returnPlaces.isEmpty
        canSearch = true
        hasSearchResults = !reader.search.hits.isEmpty
        canEnlarge = appearance.canEnlargeFont
        isAutoScrolling = reader.strip == nil ? nil : reader.isAutoScrolling
        canShrink = appearance.canShrinkFont
    }
}

extension MacReaderSession: MacOpenBook {
    func enlarge(by step: Int) { appearance.stepFontSize(by: CGFloat(step)) }
    func resetSize() { appearance.resetFontSize() }
}
