import Foundation

/// How many chapters of each online book are still unread, for the shelf (feedback #346):
/// Legado's `getUnreadChapterNum`, the chapters after the one being read.
///
/// The chapter comes from the saved place, never from `currentPosition`: that share was written
/// against the chapter count of the day, and a book read to its end shows no share left when ten
/// chapters are added. A text book's place is a file, so the files are read off the main thread,
/// and only for the books whose place moved since they were last read.
struct ShelfUnreadChapters: Equatable, Sendable {
    /// What the answer depends on: a change of any of it looks again.
    struct Request: Equatable {
        let isShown: Bool
        /// `BookStore.mutationRevision`.
        let revision: UInt64
        /// Bumped when a reader has written its last place (`BookStore.readingPlaceWritten`).
        let placesWritten: Int
    }

    private struct Place: Equatable, Sendable {
        /// `currentPosition` when the file was read: a place that moved, moved it.
        let progress: Double
        let chapter: Int?
    }

    private var places: [UUID: Place] = [:]
    private var counts: [UUID: Int] = [:]

    /// Nil for a book with no chapter list, and for one with nothing left to read.
    func count(of bookID: UUID) -> Int? { counts[bookID] }

    /// The place of `bookID` is read again next time, whether or not its progress moved.
    mutating func forgetPlace(of bookID: UUID) { places[bookID] = nil }

    /// `previous` brought up to date with `books`. Nil once the task is cancelled: a newer lookup
    /// is on its way. `@concurrent`: a file per book that moved, never on the main thread.
    @concurrent
    static func lookUp(
        _ books: [ReadingBook], previous: ShelfUnreadChapters, savedChapter: @Sendable (UUID) -> Int?
    ) async -> ShelfUnreadChapters? {
        var found = ShelfUnreadChapters()
        for book in books where book.isOnline {
            if Task.isCancelled { return nil }
            guard let total = book.totalChapterNum, total > 0 else { continue }
            let chapter: Int?
            switch book.resolvedPipelineKind {
            case .manga, .fixedPage:
                chapter = book.mangaChapterIndex
            case .audio, .video:
                chapter = book.audioChapterIndex
            case .epub, .txt, .html:
                let place = previous.places[book.id].flatMap { $0.progress == book.currentPosition ? $0 : nil }
                    ?? Place(progress: book.currentPosition, chapter: savedChapter(book.id))
                found.places[book.id] = place
                chapter = place.chapter
            }
            let unread = unreadCount(of: book, total: total, chapter: chapter)
            if unread > 0 { found.counts[book.id] = unread }
        }
        return found
    }

    /// - Parameter chapter: the zero-based chapter of the book's saved place, when it has one.
    static func unreadCount(of book: ReadingBook, total: Int, chapter: Int?) -> Int {
        // Not opened yet: every chapter.
        if book.shouldShowNewOnBookshelf { return total }
        // 標記為已讀完, and not opened since. The saved place stays where reading stopped.
        if book.currentPosition >= 1, book.continueReadingHiddenAt != nil, !book.isInContinueReading { return 0 }
        // Progress that synced before its place did still says about where it is.
        let reading = chapter ?? OnlineInitialChapterResolver.shelfProgressChapter(
            currentPosition: book.currentPosition, totalChapterCount: total) ?? 0
        return max(0, total - reading - 1)
    }
}
