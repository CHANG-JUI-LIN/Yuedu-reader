import Foundation

extension BookStore {
    /// Moves the bookmarks of `spine` the legacy engine saved in an online chapter
    /// (`LegacyOnlineBookmarks`), once the chapter's browser layout exists.
    /// - Returns: whether any moved.
    @discardableResult
    func moveLegacyOnlineBookmarks(bookId: UUID, spine: Int, legacy: LegacyOnlineText, engineText: String) -> Bool {
        guard let idx = records.firstIndex(where: { $0.id == bookId }),
              let moved = LegacyOnlineBookmarks.moved(records[idx].bookmarks, spine: spine, legacy: legacy,
                                                      engineText: engineText,
                                                      indexesReadText: { $0.indexesReadText(of: bookId) })
        else { return false }
        let count = zip(records[idx].bookmarks, moved).filter { $0 != $1 }.count
        records[idx].bookmarks = moved.sortedByStablePosition()
        saveMeta()
        AppLogger.cache("[LegacyOnlineBookmarks] bookId=\(bookId) spine=\(spine) moved=\(count)")
        return true
    }
}
