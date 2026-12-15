import Foundation
import Testing
@testable import yuedu_app

/// The Mac reader writes each page's place at once through a `ReadingPlaceWriter`. A place the
/// file refused is kept for its book until a later place of the book is written: it is tried
/// again when the reading ends and as the app quits, and a reading of the book opened meanwhile
/// starts from it. Two readings can share a book (tests; the Mac opens one window per book): the
/// place one could not write must not replace a place written after it.
@MainActor
@Suite("Reading place writer", .serialized)
struct ReadingPlaceWriterTests {
    private let root: URL
    /// Read-only until a test lets writes through: writes into it fail as a full disk's do.
    private let folder: URL
    private let store: JSONFileReadingPositionStore
    private let book = UUID().uuidString

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReadingPlaceWriterTests-\(UUID().uuidString)", isDirectory: true)
        folder = root.appendingPathComponent("reading_position", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        store = JSONFileReadingPositionStore(baseURL: folder)
    }

    private func letWritesThrough() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    }

    private func refuseWrites() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
    }

    @Test func aPlaceIsWrittenAtOnce() throws {
        try letWritesThrough()
        let writer = ReadingPlaceWriter(store: store, bookID: book, ledger: .init())
        let place = CoreTextReadingPosition(spineIndex: 1, charOffset: 760)
        #expect(writer.write(place, arrival: .read, progress: 0.015))
        #expect(try store.loadChecked(for: book) == place)
        #expect(writer.finish() == nil)
    }

    @Test func aRefusedPlaceIsWrittenWhenTheReadingEnds() throws {
        let writer = ReadingPlaceWriter(store: store, bookID: book, ledger: .init())
        let place = CoreTextReadingPosition(spineIndex: 2, charOffset: 411)
        #expect(!writer.write(place, arrival: .read, progress: 0.04))
        try letWritesThrough()
        #expect(writer.finish() == .init(place: place, progress: 0.04))
        #expect(try store.loadChecked(for: book) == place)
    }

    @Test func aRefusedPlaceGivesWayToALaterPlaceOfTheSameReading() throws {
        let writer = ReadingPlaceWriter(store: store, bookID: book, ledger: .init())
        #expect(!writer.write(CoreTextReadingPosition(spineIndex: 2, charOffset: 411), arrival: .read, progress: 0.04))
        try letWritesThrough()
        let later = CoreTextReadingPosition(spineIndex: 2, charOffset: 1363)
        #expect(writer.write(later, arrival: .read, progress: 0.05))
        #expect(writer.finish() == nil)
        #expect(try store.loadChecked(for: book) == later)
    }

    /// Reading A's place is refused; reading B, of the same book, writes a place after it; A ends.
    @Test func anOlderReadingsRefusedPlaceDoesNotReplaceANewerReadingsPlace() throws {
        let ledger = ReadingPlaceWriter.Ledger()
        let older = ReadingPlaceWriter(store: store, bookID: book, ledger: ledger)
        let newer = ReadingPlaceWriter(store: store, bookID: book, ledger: ledger)
        #expect(!older.write(CoreTextReadingPosition(spineIndex: 1, charOffset: 1293), arrival: .read, progress: 0.02))
        try letWritesThrough()
        let newerPlace = CoreTextReadingPosition(spineIndex: 5, charOffset: 0)
        #expect(newer.write(newerPlace, arrival: .chosen, progress: 0.3))
        #expect(older.finish() == nil)
        #expect(try store.loadChecked(for: book) == newerPlace)
    }

    /// Both readings' places are refused, A's first, then B's further on; the disk frees up. The
    /// later place is written by whichever reading ends first.
    @Test(arguments: [true, false])
    func ofTwoRefusedPlacesTheLaterOneStays(olderEndsFirst: Bool) throws {
        let ledger = ReadingPlaceWriter.Ledger()
        let older = ReadingPlaceWriter(store: store, bookID: book, ledger: ledger)
        let newer = ReadingPlaceWriter(store: store, bookID: book, ledger: ledger)
        let olderPlace = CoreTextReadingPosition(spineIndex: 2, charOffset: 411)
        let newerPlace = CoreTextReadingPosition(spineIndex: 5, charOffset: 990)
        #expect(!older.write(olderPlace, arrival: .read, progress: 0.04))
        #expect(!newer.write(newerPlace, arrival: .read, progress: 0.31))
        try letWritesThrough()
        let first = olderEndsFirst ? older : newer
        let second = olderEndsFirst ? newer : older
        #expect(first.finish() == .init(place: newerPlace, progress: 0.31))
        #expect(second.finish() == nil)
        #expect(try store.loadChecked(for: book) == newerPlace)
    }

    /// Both readings' places are refused; the later one's reading ends first and still cannot
    /// write; the disk frees up; the older one's reading ends.
    @Test func theLaterRefusedPlaceStaysWhenItsReadingEndsFirstAndCannotWrite() throws {
        let ledger = ReadingPlaceWriter.Ledger()
        let older = ReadingPlaceWriter(store: store, bookID: book, ledger: ledger)
        let newer = ReadingPlaceWriter(store: store, bookID: book, ledger: ledger)
        let newerPlace = CoreTextReadingPosition(spineIndex: 5, charOffset: 990)
        #expect(!older.write(CoreTextReadingPosition(spineIndex: 2, charOffset: 411), arrival: .read, progress: 0.04))
        #expect(!newer.write(newerPlace, arrival: .read, progress: 0.31))
        #expect(newer.finish() == nil)
        try letWritesThrough()
        #expect(older.finish() == .init(place: newerPlace, progress: 0.31))
        #expect(try store.loadChecked(for: book) == newerPlace)
    }

    /// A place another book's reading wrote says nothing about this book's.
    @Test func anotherBooksPlaceDoesNotDropThisBooksRefusedPlace() throws {
        let ledger = ReadingPlaceWriter.Ledger()
        let writer = ReadingPlaceWriter(store: store, bookID: book, ledger: ledger)
        let other = ReadingPlaceWriter(store: store, bookID: UUID().uuidString, ledger: ledger)
        let place = CoreTextReadingPosition(spineIndex: 3, charOffset: 414)
        #expect(!writer.write(place, arrival: .read, progress: 0.07))
        try letWritesThrough()
        #expect(other.write(CoreTextReadingPosition(spineIndex: 0, charOffset: 0), arrival: .read, progress: 0))
        #expect(writer.finish() == .init(place: place, progress: 0.07))
        #expect(try store.loadChecked(for: book) == place)
    }

    @Test func aPlaceStillRefusedWhenTheReadingEndsLeavesTheFileAlone() throws {
        let writer = ReadingPlaceWriter(store: store, bookID: book, ledger: .init())
        #expect(!writer.write(CoreTextReadingPosition(spineIndex: 2, charOffset: 411), arrival: .read, progress: 0.04))
        #expect(writer.finish() == nil)
        #expect(try store.loadChecked(for: book) == nil)
    }

    /// Read to page 20 with page 10 saved, the disk full; the book closes and still cannot write;
    /// it opens again in the same run.
    @Test func aPlaceStillRefusedWhenTheReadingEndsIsWhereTheNextReadingStarts() throws {
        try letWritesThrough()
        let ledger = ReadingPlaceWriter.Ledger()
        let first = ReadingPlaceWriter(store: store, bookID: book, ledger: ledger)
        #expect(first.write(CoreTextReadingPosition(spineIndex: 1, charOffset: 100), arrival: .read, progress: 0.01))
        try refuseWrites()
        let unwritten = CoreTextReadingPosition(spineIndex: 2, charOffset: 4125)
        #expect(!first.write(unwritten, arrival: .read, progress: 0.05))
        #expect(first.finish() == nil)
        let reopened = ReadingPlaceWriter(store: store, bookID: book, ledger: ledger)
        #expect(reopened.keptPlace == unwritten)
        try letWritesThrough()
        #expect(reopened.finish() == .init(place: unwritten, progress: 0.05))
        #expect(try store.loadChecked(for: book) == unwritten)
        #expect(ReadingPlaceWriter(store: store, bookID: book, ledger: ledger).keptPlace == nil)
    }

    @Test func aPlaceWrittenAfterTheKeptOneReplacesIt() throws {
        let ledger = ReadingPlaceWriter.Ledger()
        let first = ReadingPlaceWriter(store: store, bookID: book, ledger: ledger)
        #expect(!first.write(CoreTextReadingPosition(spineIndex: 2, charOffset: 4125), arrival: .read, progress: 0.05))
        #expect(first.finish() == nil)
        try letWritesThrough()
        let reopened = ReadingPlaceWriter(store: store, bookID: book, ledger: ledger)
        let later = CoreTextReadingPosition(spineIndex: 3, charOffset: 0)
        #expect(reopened.write(later, arrival: .read, progress: 0.07))
        #expect(reopened.keptPlace == nil)
        #expect(ledger.writeKeptPlaces().isEmpty)
        #expect(try store.loadChecked(for: book) == later)
    }

    @Test func keptPlacesAreWrittenAsTheAppQuits() throws {
        let ledger = ReadingPlaceWriter.Ledger()
        let writer = ReadingPlaceWriter(store: store, bookID: book, ledger: ledger)
        let place = CoreTextReadingPosition(spineIndex: 2, charOffset: 4125)
        #expect(!writer.write(place, arrival: .read, progress: 0.05))
        #expect(writer.finish() == nil)
        // Still refused at quit: nothing written, nothing reported.
        #expect(ledger.writeKeptPlaces().isEmpty)
        #expect(try store.loadChecked(for: book) == nil)
        try letWritesThrough()
        #expect(ledger.writeKeptPlaces() == [book: .init(place: place, progress: 0.05)])
        #expect(try store.loadChecked(for: book) == place)
        #expect(ledger.writeKeptPlaces().isEmpty)
    }

    /// The file was replaced, since the place was kept, by one this build cannot read (another
    /// build's): the kept place does not replace it, at close or at quit, until it reads again.
    @Test func aKeptPlaceIsNotWrittenOverAFileThatCannotBeRead() throws {
        let ledger = ReadingPlaceWriter.Ledger()
        let writer = ReadingPlaceWriter(store: store, bookID: book, ledger: ledger)
        let place = CoreTextReadingPosition(spineIndex: 2, charOffset: 4125)
        #expect(!writer.write(place, arrival: .read, progress: 0.05))
        try letWritesThrough()
        let file = folder.appendingPathComponent("\(book).json")
        let unreadable = Data("{\"spineIndex\": \"three\"".utf8)
        try unreadable.write(to: file)
        #expect(writer.finish() == nil)
        #expect(ledger.writeKeptPlaces().isEmpty)
        #expect(try Data(contentsOf: file) == unreadable)
        try FileManager.default.removeItem(at: file)
        #expect(ledger.writeKeptPlaces() == [book: .init(place: place, progress: 0.05)])
        #expect(try store.loadChecked(for: book) == place)
    }

    /// A deleted book's kept place is not written: it would leave a position file for no book.
    @Test func aDeletedBooksKeptPlaceIsNotWritten() throws {
        let ledger = ReadingPlaceWriter.Ledger()
        let writer = ReadingPlaceWriter(store: store, bookID: book, ledger: ledger)
        #expect(!writer.write(CoreTextReadingPosition(spineIndex: 2, charOffset: 4125), arrival: .read, progress: 0.05))
        ledger.forget(book)
        try letWritesThrough()
        #expect(writer.finish() == nil)
        #expect(ledger.writeKeptPlaces().isEmpty)
        #expect(try store.loadChecked(for: book) == nil)
    }
}
