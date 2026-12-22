import Foundation

/// The files 分享 can hand on, for every book on the shelf, looked up when 選取 begins.
///
/// The selection bar is built again on every tap in 選取, and `ShareLink` needs its files up
/// front. Asking the disk there, book by book, froze shelves of 1 500 books until the system
/// killed the app (Crashlytics d4b5fb94). The disk is asked once, off the main thread, and the
/// bar only picks the selected books out of the answer.
struct ShelfShareableFiles: Equatable, Sendable {
    /// What the answer depends on: a change of any of it asks the disk again.
    struct Request: Equatable {
        let isSelecting: Bool
        /// `BookStore.mutationRevision`.
        let revision: UInt64
        /// A file can be deleted in the Files app while this one is in the background.
        let isSceneActive: Bool
    }

    private struct File: Equatable, Sendable {
        let bookID: UUID
        let url: URL
    }

    /// In the shelf's order.
    private var files: [File] = []

    /// The files of the `selected` books, in the shelf's order: books with no file on this
    /// device (online ones, or a file that is gone) are left out. Reads memory only.
    func urls(for selected: Set<UUID>) -> [URL] {
        guard !selected.isEmpty else { return [] }
        return files.compactMap { selected.contains($0.bookID) ? $0.url : nil }
    }

    /// Asks `locate` for each book's file. Nil once the task is cancelled: a newer lookup is on
    /// its way. `@concurrent`: a file check per book, never on the main thread.
    @concurrent
    static func lookUp(
        _ books: [ReadingBook],
        locate: @Sendable (ReadingBook) -> URL?
    ) async -> ShelfShareableFiles? {
        SourcePerfTrace.span("library.shelf.shareableFiles", "main=\(Thread.isMainThread) books=\(books.count)") {
            var found = ShelfShareableFiles()
            for book in books {
                if Task.isCancelled { return nil }
                if let url = locate(book) { found.files.append(File(bookID: book.id, url: url)) }
            }
            return found
        }
    }
}
