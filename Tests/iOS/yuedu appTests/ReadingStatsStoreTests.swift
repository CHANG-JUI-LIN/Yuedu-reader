import Foundation
import Testing
@testable import yuedu_app

struct ReadingStatsStoreTests {
    @Test("session tracker produces elapsed duration and positive character delta")
    func sessionTrackerProducesReadingSession() throws {
        var tracker = ReadingStatsSessionTracker(
            bookId: "book-1",
            bookTitle: "Test Book",
            startDate: Date(timeIntervalSince1970: 100),
            startPosition: .global(characterOffset: 20)
        )

        tracker.updateVisiblePosition(.global(characterOffset: 95))

        let session = try #require(
            tracker.finish(at: Date(timeIntervalSince1970: 160))
        )
        #expect(session.bookId == "book-1")
        #expect(session.bookTitle == "Test Book")
        #expect(session.startDate == Date(timeIntervalSince1970: 100))
        #expect(session.duration == 60)
        #expect(session.charactersRead == 75)
    }

    @Test("store loads sessions recorded to an injected file URL")
    @MainActor
    func storePersistsSessionsToInjectedFileURL() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }

        let fileURL = directory.appendingPathComponent("reading_stats.json")
        let session = ReadingSession(
            id: UUID(),
            bookId: "book-1",
            bookTitle: "Test Book",
            startDate: Date(timeIntervalSince1970: 100),
            duration: 60,
            charactersRead: 75
        )

        let writer = ReadingStatsStore(fileURL: fileURL)
        writer.recordSession(session)

        let reader = ReadingStatsStore(fileURL: fileURL)
        #expect(reader.sessions.map(\.id) == [session.id])
        #expect(reader.totalDuration(in: reader.sessions) == 60)
        #expect(reader.totalCharacters(in: reader.sessions) == 75)
    }

    private func makeSession(_ bookId: String) -> ReadingSession {
        ReadingSession(id: UUID(), bookId: bookId, bookTitle: bookId,
                       startDate: Date(timeIntervalSince1970: 100), duration: 60, charactersRead: 75)
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @Test("a history that could not be read at launch is kept, with what was read since")
    @MainActor
    func unreadableFileIsNotOverwritten() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("reading_stats.json")
        let earlier = makeSession("earlier")
        let history = try JSONEncoder().encode([earlier])
        // A directory in the file's place: it exists and reading it fails, as a file still
        // locked by data protection does.
        try FileManager.default.createDirectory(at: fileURL, withIntermediateDirectories: false)
        let store = ReadingStatsStore(fileURL: fileURL)
        let whileUnreadable = makeSession("while unreadable")
        store.recordSession(whileUnreadable)
        #expect(store.sessions.map(\.id) == [whileUnreadable.id])

        try FileManager.default.removeItem(at: fileURL)
        try history.write(to: fileURL)
        let later = makeSession("later")
        store.recordSession(later)

        let expected = [earlier.id, whileUnreadable.id, later.id]
        #expect(store.sessions.map(\.id) == expected)
        #expect(ReadingStatsStore(fileURL: fileURL).sessions.map(\.id) == expected)
    }

    @Test("a history that does not decode keeps its bytes beside the new one")
    @MainActor
    func undecodableFileIsMovedAside() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("reading_stats.json")
        let damaged = Data("[{\"bookId\":".utf8)
        try damaged.write(to: fileURL)

        let store = ReadingStatsStore(fileURL: fileURL)
        let session = makeSession("after")
        store.recordSession(session)

        #expect(ReadingStatsStore(fileURL: fileURL).sessions.map(\.id) == [session.id])
        let kept = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(".corrupt-") }
        #expect(kept.count == 1)
        #expect(try kept.first.map { try Data(contentsOf: $0) } == damaged)
    }
}
