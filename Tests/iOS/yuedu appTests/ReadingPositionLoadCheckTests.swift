import Foundation
import Testing
@testable import yuedu_app

/// A reader that saves each page it turns to (the Mac reader) tells "no place saved" from "a place
/// it cannot read", and learns when a save did not reach the file: either, taken for the other,
/// writes over a place the reader could still have restored.
@Suite("Reading position load check", .serialized)
struct ReadingPositionLoadCheckTests {
    private let folder: URL
    private let store: JSONFileReadingPositionStore

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReadingPositionLoadCheckTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = JSONFileReadingPositionStore(baseURL: folder)
    }

    @Test func noFileIsNoPlace() throws {
        #expect(try store.loadChecked(for: UUID().uuidString) == nil)
    }

    @Test func aSavedPlaceIsRead() throws {
        let book = UUID().uuidString
        let place = CoreTextReadingPosition(spineIndex: 3, charOffset: 1293)
        #expect(store.saveNow(place, for: book, arrival: .read))
        #expect(try store.loadChecked(for: book) == place)
    }

    @Test func anUnreadablePlaceThrowsAndIsLeftAsItWas() throws {
        let book = UUID().uuidString
        let file = folder.appendingPathComponent("\(book).json")
        let bytes = Data("{\"spineIndex\": \"three\"".utf8)
        try bytes.write(to: file)
        #expect(throws: (any Error).self) { try store.loadChecked(for: book) }
        // The forgiving load still reads it as no place, as iOS always has.
        #expect(store.loadSync(for: book) == nil)
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func aSaveThatCannotBeWrittenSaysSo() throws {
        let missing = folder.appendingPathComponent("removed", isDirectory: true)
        let refusing = JSONFileReadingPositionStore(baseURL: missing)
        #expect(!refusing.saveNow(CoreTextReadingPosition(spineIndex: 1, charOffset: 0), for: UUID().uuidString,
                                  arrival: .read))
    }
}
