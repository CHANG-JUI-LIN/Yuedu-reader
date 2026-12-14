import Foundation
import Testing
@testable import yuedu_app

/// A store whose file is there but does not read or decode must not replace it with its next
/// save (`StoredFile`). Each test leaves the user's bytes in a file the store could not read,
/// makes the edit that used to write over them, and looks for those bytes afterwards.
@Suite("Stores keep a file they could not read", .serialized)
@MainActor
struct StoredFileOverwriteTests {
    private let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("StoredFileOverwriteTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // MARK: 來源配置

    @Test("a source library that cannot be read is not written over by the next edit")
    func unreadableSourceLibraryIsNotWrittenOver() async throws {
        let file = directory.appendingPathComponent("book_sources.json")
        let original = try JSONEncoder().encode([Self.source(1), Self.source(2)])
        try original.write(to: file)
        try Self.makeUnreadable(file)
        defer { Self.makeReadable(file) }

        let store = BookSourceStore(directory: directory)
        await store.waitUntilLoaded()
        store.add(Self.source(3))
        store.waitForQueuedWrites()

        Self.makeReadable(file)
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("a source library that does not decode is kept aside before the next edit writes")
    func undecodableSourceLibraryIsKeptAside() async throws {
        let file = directory.appendingPathComponent("book_sources.json")
        let original = Data(#"[{"bookSourceUrl": 42}"#.utf8)
        try original.write(to: file)

        let store = BookSourceStore(directory: directory)
        await store.waitUntilLoaded()
        store.add(Self.source(3))
        store.waitForQueuedWrites()

        #expect(try keptCopies(of: "book_sources") == [original])
    }

    @Test("source pins that cannot be read are not pruned or written over")
    func unreadablePinsAreNotWrittenOver() async throws {
        let library = directory.appendingPathComponent("book_sources.json")
        let pinned = Self.source(1)
        try JSONEncoder().encode([pinned]).write(to: library)
        let pins = directory.appendingPathComponent("book_source_pins.json")
        let original = Data(#"{"not": "pins"#.utf8)
        try original.write(to: pins)
        try Self.makeUnreadable(pins)
        defer { Self.makeReadable(pins) }

        let store = BookSourceStore(directory: directory)
        await store.waitUntilLoaded()
        store.pinToTop(id: pinned.id)

        Self.makeReadable(pins)
        #expect(try Data(contentsOf: pins) == original)
    }

    // MARK: RSS

    @Test("RSS subscriptions that cannot be read are not written over by the next edit")
    func unreadableRSSSubscriptionsAreNotWrittenOver() throws {
        let file = directory.appendingPathComponent("rss_sources.json")
        let original = try JSONEncoder().encode([
            RSSSource(id: "kept", name: "Kept", url: "https://kept.example/rss"),
        ])
        try original.write(to: file)
        try Self.makeUnreadable(file)
        defer { Self.makeReadable(file) }

        let store = RSSStore(storageDirectory: directory)
        store.addSource(RSSSource(id: "new", name: "New", url: "https://new.example/rss"))

        Self.makeReadable(file)
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("RSS read states that do not decode are kept aside before the next edit writes")
    func undecodableRSSStatusesAreKeptAside() throws {
        let file = directory.appendingPathComponent("rss_article_status.json")
        let original = Data(#"{"article": "not a status"}"#.utf8)
        try original.write(to: file)

        let store = RSSStore(storageDirectory: directory)
        store.markAllRead(articleIDs: ["article"])

        #expect(try keptCopies(of: "rss_article_status") == [original])
    }

    // MARK: StoredFile

    @Test("a second read of the same undecodable bytes reuses the copy it made")
    func secondReadReusesTheKeptCopy() throws {
        let file = directory.appendingPathComponent("store.json")
        let original = Data("not json".utf8)
        try original.write(to: file)

        let first = StoredFile.load([String].self, from: file, named: "Test store")
        let second = StoredFile.load([String].self, from: file, named: "Test store")

        #expect(first.writesAllowed && second.writesAllowed)
        #expect(first.lostContents && second.lostContents)
        #expect(try keptCopies(of: "store") == [original])
    }

    @Test("only a missing file is an empty store that lost nothing")
    func missingFileIsQuietlyEmpty() {
        let load = StoredFile.load([String].self, from: directory.appendingPathComponent("none.json"),
                                   named: "Test store")
        #expect(load.value == nil)
        #expect(load.writesAllowed)
        #expect(!load.lostContents)
    }

    // MARK: Helpers

    private func keptCopies(of name: String) throws -> [Data] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("\(name).corrupt-") }
            .map { try Data(contentsOf: $0) }
    }

    private static func source(_ index: Int) -> BookSource {
        var source = BookSource()
        source.bookSourceName = "Source \(index)"
        source.bookSourceUrl = "https://example.com/source-\(index)"
        return source
    }

    /// The file stays where it is, with its bytes, but cannot be opened for reading.
    private static func makeUnreadable(_ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        #expect(throws: (any Error).self) { try Data(contentsOf: url) }
    }

    private static func makeReadable(_ url: URL) {
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        } catch {
            Issue.record("could not make \(url.lastPathComponent) readable again: \(error)")
        }
    }
}
