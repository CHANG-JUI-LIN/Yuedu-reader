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

    @Test func aPlaceInAFolderThatCannotBeSearchedIsNotNoPlace() throws {
        let book = UUID().uuidString
        #expect(store.saveNow(CoreTextReadingPosition(spineIndex: 2, charOffset: 411), for: book, arrival: .read))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(book).json").path))
        #expect(throws: (any Error).self) { try store.loadChecked(for: book) }
    }

    @Test func aSaveThatCannotBeWrittenSaysSo() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        #expect(!store.saveNow(CoreTextReadingPosition(spineIndex: 1, charOffset: 0), for: UUID().uuidString,
                               arrival: .read))
    }

    /// The store's folder could not be made when it was opened (a full disk) or was removed since:
    /// a place the Mac reader saves once it can be written lands, in the folder made again.
    @Test func aSaveIntoAFolderThatIsGoneMakesItAgain() throws {
        let gone = folder.appendingPathComponent("removed", isDirectory: true)
        let store = JSONFileReadingPositionStore(baseURL: gone)
        let book = UUID().uuidString
        let place = CoreTextReadingPosition(spineIndex: 1, charOffset: 0)
        #expect(store.saveNow(place, for: book, arrival: .read))
        #expect(try store.loadChecked(for: book) == place)
    }

    /// The iOS reader's saves leave a missing folder missing: it may be one `StorageMigration` has
    /// still to move in from Documents, whose places a new folder's would replace.
    @Test func aReaderSaveDoesNotMakeAMissingFolder() async throws {
        let gone = folder.appendingPathComponent("removed", isDirectory: true)
        let store = JSONFileReadingPositionStore(baseURL: gone)
        await store.save(CoreTextReadingPosition(spineIndex: 1, charOffset: 0), for: UUID().uuidString, arrival: .read)
        #expect(!FileManager.default.fileExists(atPath: gone.path))
    }
}
