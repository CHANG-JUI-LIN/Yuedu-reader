import Foundation
import Testing
@testable import yuedu_app

/// The Mac reader writes each page's place at once through a `ReadingPlaceWriter`; a place the
/// file refused is written when the reading ends. Two windows can read the same book: the place
/// one window could not write must not replace a place the other wrote after it.
@MainActor
@Suite("Reading place writer", .serialized)
struct ReadingPlaceWriterTests {
    private let root: URL
    /// Not there until a test makes it: writes into it fail as a full disk's do.
    private let folder: URL
    private let store: JSONFileReadingPositionStore
    private let book = UUID().uuidString

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReadingPlaceWriterTests-\(UUID().uuidString)", isDirectory: true)
        folder = root.appendingPathComponent("reading_position", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = JSONFileReadingPositionStore(baseURL: folder)
    }

    private func letWritesThrough() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    @Test func aPlaceIsWrittenAtOnce() throws {
        try letWritesThrough()
        let writer = ReadingPlaceWriter(store: store, bookID: book, ledger: .init())
        let place = CoreTextReadingPosition(spineIndex: 1, charOffset: 760)
        #expect(writer.write(place, arrival: .read))
        #expect(try store.loadChecked(for: book) == place)
        #expect(writer.finish() == nil)
    }

    @Test func aRefusedPlaceIsWrittenWhenTheReadingEnds() throws {
        let writer = ReadingPlaceWriter(store: store, bookID: book, ledger: .init())
        let place = CoreTextReadingPosition(spineIndex: 2, charOffset: 411)
        #expect(!writer.write(place, arrival: .read))
        try letWritesThrough()
        #expect(writer.finish() == place)
        #expect(try store.loadChecked(for: book) == place)
    }

    @Test func aRefusedPlaceGivesWayToALaterPlaceOfTheSameReading() throws {
        let writer = ReadingPlaceWriter(store: store, bookID: book, ledger: .init())
        #expect(!writer.write(CoreTextReadingPosition(spineIndex: 2, charOffset: 411), arrival: .read))
        try letWritesThrough()
        let later = CoreTextReadingPosition(spineIndex: 2, charOffset: 1363)
        #expect(writer.write(later, arrival: .read))
        #expect(writer.finish() == nil)
        #expect(try store.loadChecked(for: book) == later)
    }

    /// Window A's place is refused; window B, on the same book, writes a place after it; A closes.
    @Test func anOlderWindowsRefusedPlaceDoesNotReplaceANewerWindowsPlace() throws {
        let ledger = ReadingPlaceWriter.Ledger()
        let older = ReadingPlaceWriter(store: store, bookID: book, ledger: ledger)
        let newer = ReadingPlaceWriter(store: store, bookID: book, ledger: ledger)
        #expect(!older.write(CoreTextReadingPosition(spineIndex: 1, charOffset: 1293), arrival: .read))
        try letWritesThrough()
        let newerPlace = CoreTextReadingPosition(spineIndex: 5, charOffset: 0)
        #expect(newer.write(newerPlace, arrival: .chosen))
        #expect(older.finish() == nil)
        #expect(try store.loadChecked(for: book) == newerPlace)
    }

    /// Both windows' places are refused, A's first, then B's further on; the disk frees up. The
    /// later place stays, whichever window closes first.
    @Test(arguments: [true, false])
    func ofTwoRefusedPlacesTheLaterOneStays(olderClosesFirst: Bool) throws {
        let ledger = ReadingPlaceWriter.Ledger()
        let older = ReadingPlaceWriter(store: store, bookID: book, ledger: ledger)
        let newer = ReadingPlaceWriter(store: store, bookID: book, ledger: ledger)
        let olderPlace = CoreTextReadingPosition(spineIndex: 2, charOffset: 411)
        let newerPlace = CoreTextReadingPosition(spineIndex: 5, charOffset: 990)
        #expect(!older.write(olderPlace, arrival: .read))
        #expect(!newer.write(newerPlace, arrival: .read))
        try letWritesThrough()
        if olderClosesFirst {
            #expect(older.finish() == olderPlace)
            #expect(newer.finish() == newerPlace)
        } else {
            #expect(newer.finish() == newerPlace)
            #expect(older.finish() == nil)
        }
        #expect(try store.loadChecked(for: book) == newerPlace)
    }

    /// A place another book's window wrote says nothing about this book's.
    @Test func anotherBooksPlaceDoesNotDropThisBooksRefusedPlace() throws {
        let ledger = ReadingPlaceWriter.Ledger()
        let writer = ReadingPlaceWriter(store: store, bookID: book, ledger: ledger)
        let other = ReadingPlaceWriter(store: store, bookID: UUID().uuidString, ledger: ledger)
        let place = CoreTextReadingPosition(spineIndex: 3, charOffset: 414)
        #expect(!writer.write(place, arrival: .read))
        try letWritesThrough()
        #expect(other.write(CoreTextReadingPosition(spineIndex: 0, charOffset: 0), arrival: .read))
        #expect(writer.finish() == place)
        #expect(try store.loadChecked(for: book) == place)
    }

    @Test func aPlaceStillRefusedWhenTheReadingEndsLeavesTheFileAlone() throws {
        let writer = ReadingPlaceWriter(store: store, bookID: book, ledger: .init())
        #expect(!writer.write(CoreTextReadingPosition(spineIndex: 2, charOffset: 411), arrival: .read))
        #expect(writer.finish() == nil)
        #expect(try store.loadChecked(for: book) == nil)
    }
}
