import Foundation
import Observation

/// The bookmarks, highlights and notes of the book a reader window has open, as the shelf record
/// keeps them (`BookStore`). A book is read in one window at a time (`MacBookWindow`), so they
/// change only here while it is open, and are read again after each change.
@MainActor
@Observable
final class MacReaderMarks {
    /// Every mark in the book's order, those of another text version included: they are listed, and
    /// neither drawn nor jumped to (`Bookmark.indexesReadText`).
    private(set) var all: [Bookmark] = []
    /// The highlights and underlines a page draws.
    private(set) var annotations: [CoreTextTextAnnotation] = []

    @ObservationIgnored private let library: BookStore
    @ObservationIgnored let bookID: UUID

    init(library: BookStore, bookID: UUID) {
        self.library = library
        self.bookID = bookID
        reload()
    }

    var bookmarks: [Bookmark] { all.filter { $0.kind == .bookmark } }
    /// Highlights and underlines, with or without a note.
    var highlights: [Bookmark] { all.filter { $0.kind != .bookmark } }

    /// Reads the book's marks again: they changed in the library.
    func reload() {
        guard let book = library.shelfRecord(id: bookID) else {
            // Deleted while it was open: its window has nothing left to mark.
            all = []
            annotations = []
            return
        }
        all = book.bookmarks.sortedByStablePosition()
        annotations = book.bookmarksOnPages.compactMap(\.coreTextTextAnnotation)
    }

    // MARK: - Bookmarks

    func hasBookmark(in range: ReaderPageBookmarkRange) -> Bool {
        !range.pageBookmarks(in: bookmarks).isEmpty
    }

    /// Adds a bookmark at the start of `range`, or removes every one in it.
    /// - Returns: whether one was added.
    func toggleBookmark(in range: ReaderPageBookmarkRange, chapterTitle: String, excerpt: String) -> Bool {
        defer { reload() }
        return library.togglePageBookmark(bookId: bookID, chapterIndex: range.spineIndex, chapterTitle: chapterTitle,
                                          range: range, excerpt: excerpt)
    }

    func remove(_ mark: Bookmark) {
        library.removeBookmark(bookId: bookID, bookmarkId: mark.id)
        reload()
    }

    // MARK: - Highlights and notes

    /// The highlight or underline that covers `text`.
    func annotation(covering text: MacReaderTextRange) -> Bookmark? {
        library.textAnnotationBookmark(bookId: bookID, spineIndex: text.spineIndex, range: text.range)
    }

    /// Draws `text` in `style` and `color`, taking in the highlights it overlaps. The one already
    /// there keeps its note.
    func annotate(_ text: MacReaderTextRange, style: AnnotationStyle, color: AnnotationColor,
                  chapterTitle: String, excerpt: String) {
        library.addTextAnnotation(bookId: bookID, chapterIndex: text.spineIndex, chapterTitle: chapterTitle,
                                  position: text.start, length: text.range.length,
                                  excerpt: String(excerpt.prefix(Bookmark.highlightExcerptLength)),
                                  style: style, color: color)
        reload()
    }

    /// Writes `note` on `mark`; an empty one leaves the highlight without a note.
    func setNote(_ note: String, on mark: Bookmark) {
        library.setTextAnnotationNote(bookId: bookID, bookmarkId: mark.id, note: note)
        reload()
    }
}

extension Bookmark {
    /// The text a highlight or underline covers.
    var textRange: MacReaderTextRange {
        MacReaderTextRange(spineIndex: position.spineIndex, range: NSRange(location: position.charOffset, length: length))
    }

    var hasNote: Bool { !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
