import Foundation

extension BookStore {
    /// Whether `spine` of an online book holds a bookmark the legacy engine saved, for the
    /// reader to move (`moveLegacyOnlineBookmarks`) before it rebuilds the chapter's legacy
    /// string. False for any other book (`ReadingBook.currentOffsetSpace`).
    func holdsLegacyOnlineBookmarks(bookId: UUID, spine: Int) -> Bool {
        guard let book = records.first(where: { $0.id == bookId }), book.currentOffsetSpace != nil else { return false }
        return book.bookmarks.contains {
            $0.position.spineIndex == spine && $0.offsetSpace == nil && $0.indexesReadText(of: bookId)
        }
    }

    /// Moves the bookmarks of `spine` the legacy engine saved in an online chapter
    /// (`LegacyOnlineBookmarks`), once the chapter's browser layout exists.
    /// - Returns: whether any changed: moved, or stamped where it stays.
    @discardableResult
    func moveLegacyOnlineBookmarks(bookId: UUID, spine: Int, legacy: LegacyOnlineText, engineText: String) -> Bool {
        guard let idx = records.firstIndex(where: { $0.id == bookId }),
              let moved = LegacyOnlineBookmarks.moved(records[idx].bookmarks, spine: spine, legacy: legacy,
                                                      engineText: engineText,
                                                      indexesReadText: { $0.indexesReadText(of: bookId) })
        else { return false }
        let count = zip(records[idx].bookmarks, moved)
            .filter { $0.position != $1.position || $0.length != $1.length }.count
        records[idx].bookmarks = moved.sortedByStablePosition()
        saveMeta()
        AppLogger.cache("[LegacyOnlineBookmarks] bookId=\(bookId) spine=\(spine) moved=\(count)")
        return true
    }
}
