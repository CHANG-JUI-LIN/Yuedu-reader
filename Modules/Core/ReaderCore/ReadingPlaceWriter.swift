import Foundation

/// Writes one reading's places to the book's position file at once, for a reader that saves each
/// page it turns to (the Mac reader, `MacReaderSession`). A place the file refuses (a full disk, a
/// folder that cannot be written) is kept and written when the reading ends, unless a newer place
/// of the book is written by then: by this reading, or by another reading of the same book open in
/// another window. Newer is by when the reader got there, not when the file took it: two windows
/// whose places were both refused leave the later one, whichever closes first.
@MainActor
final class ReadingPlaceWriter {
    /// Every place of each book a writer that shares the ledger tried to write, numbered in the
    /// order the readers got there, and the newest of them in the file.
    @MainActor
    final class Ledger {
        static let shared = Ledger()
        fileprivate var tried: [String: Int] = [:]
        fileprivate var newestWritten: [String: Int] = [:]
        init() {}

        fileprivate func number(for book: String) -> Int {
            tried[book, default: 0] += 1
            return tried[book, default: 0]
        }

        fileprivate func wrote(_ number: Int, for book: String) {
            newestWritten[book] = max(newestWritten[book, default: 0], number)
        }
    }

    private let store: JSONFileReadingPositionStore
    private let bookID: String
    private let ledger: Ledger
    /// The place the file refused, with its number in the ledger.
    private var refused: (place: CoreTextReadingPosition, arrival: ReadingPositionArrival, number: Int)?

    init(store: JSONFileReadingPositionStore, bookID: String, ledger: Ledger = .shared) {
        self.store = store
        self.bookID = bookID
        self.ledger = ledger
    }

    /// Writes `place` now. False when the file refused it: it is kept for `finish()`.
    func write(_ place: CoreTextReadingPosition, arrival: ReadingPositionArrival) -> Bool {
        let number = ledger.number(for: bookID)
        guard store.saveNow(place, for: bookID, arrival: arrival) else {
            refused = (place, arrival, number)
            return false
        }
        refused = nil
        ledger.wrote(number, for: bookID)
        return true
    }

    /// The reading ends: writes the place the file refused, unless a newer place of the book is
    /// in the file. Returns the place written, if one was.
    func finish() -> CoreTextReadingPosition? {
        guard let refused else { return nil }
        self.refused = nil
        guard refused.number > ledger.newestWritten[bookID, default: 0] else {
            AppLogger.cache("[ProgressTrace][PlaceWriter] refused place dropped: a newer one was written bookId=\(bookID)",
                            level: .notice)
            return nil
        }
        guard store.saveNow(refused.place, for: bookID, arrival: refused.arrival) else {
            AppLogger.error("Last reading place could not be saved", context: ["book": bookID])
            return nil
        }
        ledger.wrote(refused.number, for: bookID)
        return refused.place
    }
}
