import Foundation

/// Writes one reading's places to the book's position file at once, for a reader that saves each
/// page it turns to (the Mac reader, `MacReaderSession`). A place the file refuses (a full disk, a
/// folder that cannot be written) is kept and written when the reading ends, unless a place was
/// written for the book since: by this reading, or by another reading of the same book open in
/// another window. That place is newer, and stays.
@MainActor
final class ReadingPlaceWriter {
    /// How many places have been written for each book, by every writer that shares it.
    @MainActor
    final class Ledger {
        static let shared = Ledger()
        fileprivate var written: [String: Int] = [:]
        init() {}
    }

    private let store: JSONFileReadingPositionStore
    private let bookID: String
    private let ledger: Ledger
    /// The place the file refused, and the book's count of places written when it did.
    private var refused: (place: CoreTextReadingPosition, arrival: ReadingPositionArrival, written: Int)?

    init(store: JSONFileReadingPositionStore, bookID: String, ledger: Ledger = .shared) {
        self.store = store
        self.bookID = bookID
        self.ledger = ledger
    }

    /// Writes `place` now. False when the file refused it: it is kept for `finish()`.
    func write(_ place: CoreTextReadingPosition, arrival: ReadingPositionArrival) -> Bool {
        guard store.saveNow(place, for: bookID, arrival: arrival) else {
            refused = (place, arrival, ledger.written[bookID, default: 0])
            return false
        }
        refused = nil
        ledger.written[bookID, default: 0] += 1
        return true
    }

    /// The reading ends: writes the place the file refused, unless a place was written for the
    /// book since. Returns the place written, if one was.
    func finish() -> CoreTextReadingPosition? {
        guard let refused else { return nil }
        self.refused = nil
        guard ledger.written[bookID, default: 0] == refused.written else {
            AppLogger.cache("[ProgressTrace][PlaceWriter] refused place dropped: a newer one was written bookId=\(bookID)",
                            level: .notice)
            return nil
        }
        guard store.saveNow(refused.place, for: bookID, arrival: refused.arrival) else {
            AppLogger.error("Last reading place could not be saved", context: ["book": bookID])
            return nil
        }
        ledger.written[bookID, default: 0] += 1
        return refused.place
    }
}
