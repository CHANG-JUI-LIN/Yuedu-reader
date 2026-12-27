import Foundation

/// Writes one reading's places to the book's position file at once, for a reader that saves each
/// page it turns to (the Mac reader, `MacReaderSession`). A place the file refuses (a full disk, a
/// folder that cannot be written) is kept for its book until a later place of the book is written:
/// it is tried again when a reading of the book ends, a reading of the book opened meanwhile starts
/// from it (`keptPlace`), and the app tries it a last time as it quits (`Ledger.writeKeptPlaces`).
/// One still refused then is lost, and logged. A kept place is written only over a position file
/// that reads or is not there: one that cannot be read now may be readable again, or by a newer
/// build, and stays as it is (the reader opens such a book without saving over it either).
///
/// The ledger keeps one place per book, the last one any reading of it tried: places are tried
/// in the order readers get to them (all on the main actor), so the last one tried is the
/// furthest read, whichever reading tried it and whichever reading ends first.
@MainActor
final class ReadingPlaceWriter {
    /// The place of each book the position file refused last, while no later place of the book
    /// has been written.
    @MainActor
    final class Ledger {
        static let shared = Ledger()
        fileprivate var kept: [String: Kept] = [:]
        init() {}

        /// Writes every kept place, as the app quits. Returns the places written, by book, for the
        /// caller to give their percentages to its shelf. A place still refused, or kept from a file
        /// that cannot be read, stays kept, and is lost with the app.
        func writeKeptPlaces() -> [String: Written] {
            var written: [String: Written] = [:]
            for (book, place) in kept {
                guard ReadingPlaceWriter.fileMayBeReplaced(for: book, in: place.store),
                      place.store.saveNow(place.written.place, for: book, arrival: place.arrival,
                                          offsetSpace: place.offsetSpace) else {
                    AppLogger.error("Reading place could not be saved", context: ["book": book])
                    continue
                }
                written[book] = place.written
                kept[book] = nil
            }
            return written
        }

        /// The book is deleted: its kept place is dropped, not written. Written, it would leave a
        /// position file for a book that is gone.
        func forget(_ book: String) {
            kept[book] = nil
        }
    }

    /// A place written, with the book's percentage there that the reader gave with it.
    struct Written: Equatable {
        let place: CoreTextReadingPosition
        let progress: Double
    }

    fileprivate struct Kept {
        let written: Written
        let arrival: ReadingPositionArrival
        /// The text the place counts in (`OffsetSpace`).
        let offsetSpace: Int?
        let store: JSONFileReadingPositionStore
    }

    private let store: JSONFileReadingPositionStore
    private let bookID: String
    /// The text the reading's places count in (`ReadingBook.currentOffsetSpace`).
    private let offsetSpace: Int?
    private let ledger: Ledger

    init(store: JSONFileReadingPositionStore, bookID: String, offsetSpace: Int? = nil, ledger: Ledger = .shared) {
        self.store = store
        self.bookID = bookID
        self.offsetSpace = offsetSpace
        self.ledger = ledger
    }

    /// A place of the book the file refused and that is still to be written: read further than
    /// the file's place, so a reading opened now starts from it.
    var keptPlace: CoreTextReadingPosition? { ledger.kept[bookID]?.written.place }

    /// Writes `place`, at `progress` through the book, now. False when the file refused it: it
    /// is kept until a later place of the book is written.
    func write(_ place: CoreTextReadingPosition, arrival: ReadingPositionArrival, progress: Double) -> Bool {
        guard store.saveNow(place, for: bookID, arrival: arrival, offsetSpace: offsetSpace) else {
            ledger.kept[bookID] = Kept(written: Written(place: place, progress: progress), arrival: arrival,
                                       offsetSpace: offsetSpace, store: store)
            return false
        }
        ledger.kept[bookID] = nil
        return true
    }

    /// The reading ends: writes the book's kept place, if it has one. Returns it, if written; one
    /// the file still refuses, or that would replace a file that cannot be read, stays kept.
    func finish() -> Written? {
        guard let kept = ledger.kept[bookID] else { return nil }
        guard Self.fileMayBeReplaced(for: bookID, in: kept.store),
              kept.store.saveNow(kept.written.place, for: bookID, arrival: kept.arrival, offsetSpace: kept.offsetSpace) else {
            AppLogger.error("Last reading place could not be saved; kept until the app quits", context: ["book": bookID])
            return nil
        }
        ledger.kept[bookID] = nil
        return kept.written
    }

    /// Whether the book's position file reads, or is not there: a kept place may replace it.
    fileprivate static func fileMayBeReplaced(for book: String, in store: JSONFileReadingPositionStore) -> Bool {
        do {
            _ = try store.loadChecked(for: book)
            return true
        } catch {
            AppLogger.error("Kept reading place not written over a position file that cannot be read",
                            error: error, context: ["book": book])
            return false
        }
    }
}
