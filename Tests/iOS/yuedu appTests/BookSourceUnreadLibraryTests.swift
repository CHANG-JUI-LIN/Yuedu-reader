import Foundation
import os
import Testing
import UIKit
@testable import yuedu_app

/// The source library and its pins while their files are there and do not read or decode.
/// Each test leaves the user's bytes in such a file, does what used to write over them, and
/// looks for those bytes afterwards.
@Suite("來源配置 whose file cannot be read", .serialized)
@MainActor
final class BookSourceUnreadLibraryTests {
    private let directory: URL
    private var library: URL { directory.appendingPathComponent("book_sources.json") }
    private var pins: URL { directory.appendingPathComponent("book_source_pins.json") }

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BookSourceUnread-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        for name in ["book_sources.json", "book_source_pins.json"] {
            _ = chmod(directory.appendingPathComponent(name).path, 0o644)
        }
        do { try FileManager.default.removeItem(at: directory) } catch {}
    }

    // MARK: Unreadable

    @Test("nothing is written over a library that cannot be read, and what adds to it is refused")
    func unreadLibraryIsKept() async throws {
        let original = try write([Self.source(1), Self.source(2)])
        let originalPins = try writePins([Self.source(1).id: SourcePinRecord(position: .top, originalIndex: 0)])
        setReadable(library, false)
        let store = BookSourceStore(directory: directory)

        #expect(await !store.readIfNeeded())
        #expect(store.isUnread)
        #expect(!store.isLoaded)
        #expect(throws: BookSourceStore.ImportError.self) { try store.add(Self.source(3)) }
        #expect(throws: BookSourceStore.ImportError.self) { try store.importSelected([Self.source(4)], options: .direct, route: .direct) }
        #expect(!store.replaceSourcesFromSync([Self.source(5)]))
        store.toggle(id: Self.source(1).id)
        store.delete(id: Self.source(1).id)
        store.groupByDomain()
        store.waitForQueuedWrites()

        #expect(store.sources.isEmpty)
        setReadable(library, true)
        #expect(try Data(contentsOf: library) == original)
        #expect(try Data(contentsOf: pins) == originalPins)
    }

    @Test("adding a source during a first read that fails is refused")
    func additionDuringTheFirstRead() throws {
        let gate = DispatchSemaphore(value: 0)
        let waited = OSAllocatedUnfairLock(initialState: false)
        let store = BookSourceStore(directory: directory) { _ in
            gate.wait()
            return .unreadable
        }
        // Released only after `add` below is on its way: the main thread is held by it.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
            waited.withLock { $0 = !store.isUnreadable }
            gate.signal()
        }
        #expect(throws: BookSourceStore.ImportError.self) { try store.add(Self.source(1)) }
        #expect(waited.withLock { $0 }, "the read must still have been running")
        store.waitForQueuedWrites()
        #expect(!FileManager.default.fileExists(atPath: library.path))
    }

    @Test("unlocking or returning to the app reads the library again, for everyone waiting",
          arguments: [UIApplication.protectedDataDidBecomeAvailableNotification, UIApplication.didBecomeActiveNotification])
    func recoversOnSignal(_ signal: Notification.Name) async throws {
        let sources = [Self.source(1), Self.source(2)]
        try write(sources)
        try writePins([sources[1].id: SourcePinRecord(position: .top, originalIndex: 1)])
        setReadable(library, false)
        setReadable(pins, false)
        let store = BookSourceStore(directory: directory)
        var told: [Int] = []
        store.whenLoaded { told.append($0.count) }
        #expect(await !store.readIfNeeded())
        #expect(told.isEmpty)

        setReadable(library, true)
        setReadable(pins, true)
        NotificationCenter.default.post(name: signal, object: nil)
        await store.waitUntilLoaded()

        #expect(told == [2])
        #expect(!store.isUnread)
        #expect(store.pinRecord(for: sources[1].id)?.position == .top)
        try store.add(Self.source(3))
        store.waitForQueuedWrites()
        #expect(try Set(savedSources().map(\.bookSourceUrl)) == Set((1...3).map { Self.source($0).bookSourceUrl }))
    }

    @Test("a sync gets no library to merge while the file cannot be read, and the whole of it after")
    func syncIsLeftOut() async throws {
        try write([Self.source(1)])
        setReadable(library, false)
        let store = BookSourceStore(directory: directory)
        await #expect(throws: BookSourceStore.ImportError.self) { _ = try await store.loadedSnapshot() }
        setReadable(library, true)
        #expect(try await store.loadedSnapshot().sources.count == 1)
    }

    @Test("a sync gets no library whose last write failed, and writes it first once it can")
    func syncWaitsForTheFile() async throws {
        let bytes = Data("[broken".utf8)
        try bytes.write(to: library)
        let store = BookSourceStore(directory: directory)
        #expect(await store.readIfNeeded())
        #expect(chmod(directory.path, 0o555) == 0)
        #expect(store.replaceSourcesFromSync([Self.source(1)]))
        await #expect(throws: (any Error).self) { try await store.writesLanded() }
        await #expect(throws: (any Error).self) { _ = try await store.loadedSnapshot() }
        #expect(store.contentsWereLost, "the file still holds what did not decode")
        #expect(try Data(contentsOf: library) == bytes)

        #expect(chmod(directory.path, 0o755) == 0)
        #expect(try await store.loadedSnapshot().sources.count == 1)
        #expect(!store.contentsWereLost)
        #expect(try savedSources().count == 1)
    }

    // MARK: Undecodable, missing

    @Test("a library that does not decode is kept aside, and its synced sources are forgotten before it counts as loaded")
    func undecodableLibrary() async throws {
        let original = Data(#"[{"bookSourceUrl": "https://a"}"#.utf8)
        try original.write(to: library)
        let pinned = try writePins([UUID(): SourcePinRecord(position: .top, originalIndex: 0)])
        let forgotten = OSAllocatedUnfairLock(initialState: 0)
        let store = BookSourceStore(directory: directory, onContentsMissing: { forgotten.withLock { $0 += 1 } })
        #expect(await store.readIfNeeded())
        #expect(forgotten.withLock { $0 } == 1)
        #expect(store.contentsWereLost)
        #expect(try Data(contentsOf: pins) == pinned, "the sources may come back, and their pins with them")

        try store.add(Self.source(3))
        store.waitForQueuedWrites()
        #expect(!store.contentsWereLost)
        #expect(try keptCopies() == [original])
        #expect(try savedSources().count == 1)

        // Opened again before a sync has brought the sources back.
        let reopened = BookSourceStore(directory: directory)
        #expect(await reopened.readIfNeeded())
        #expect(try Data(contentsOf: pins) == pinned)
    }

    @Test("an edit made before the library just read is published stays")
    func editBeforePublication() async throws {
        let sources = [Self.source(1), Self.source(2)]
        try write(sources)
        let store = BookSourceStore(directory: directory)
        #expect(store.sources.count == 2)
        store.delete(id: sources[0].id)
        await store.waitUntilLoaded()
        store.waitForQueuedWrites()
        #expect(store.sources.map(\.id) == [sources[1].id])
        #expect(try savedSources().map(\.id) == [sources[1].id])
    }

    @Test("a missing library is an empty one that takes additions")
    func missingLibrary() async throws {
        let store = BookSourceStore(directory: directory)
        #expect(await store.readIfNeeded())
        #expect(!store.contentsWereLost)
        try store.add(Self.source(1))
        store.waitForQueuedWrites()
        #expect(try savedSources().count == 1)
    }

    @Test("forgetting what was synced keeps the deletions; the next merge then deletes nothing and brings the cloud's back")
    func forgottenSourcesComeBack() throws {
        let defaults = try #require(UserDefaults(suiteName: "BookSourceUnread-\(UUID().uuidString)"))
        let old = Date(timeIntervalSince1970: 1_000)
        let shadow = ["1": SyncShadowEntry(updatedAt: old, hash: "a", deleted: false),
                      "2": SyncShadowEntry(updatedAt: old, hash: "", deleted: true)]
        let remote = [FirestoreSyncRecord(id: "1", value: Optional("a"), updatedAt: old, deleted: false)]
        func merge(_ shadow: [String: SyncShadowEntry]) -> (values: [String], shadow: [String: SyncShadowEntry], shouldApplyLocally: Bool) {
            ICloudSyncManager.resolveMerge(local: [String](), remote: remote, shadow: shadow, id: { _ in "1" },
                                           hash: { $0 }, fallbackUpdatedAt: { _ in old })
        }
        #expect(merge(shadow).values.isEmpty, "what happens to an empty library that still has its record")

        let key = ICloudSyncManager.shadowBookSources
        SyncShadowStore.save(key, shadow, defaults: defaults)
        ICloudSyncManager.forgetSyncedBookSources(in: defaults)
        let kept = SyncShadowStore.load(key, defaults: defaults)
        #expect(Set(kept.keys) == ["2"])
        let merged = merge(kept)
        #expect(merged.values == ["a"])
        #expect(merged.shouldApplyLocally)
        #expect(merged.shadow["1"]?.deleted == false)
        #expect(merged.shadow["2"]?.deleted == true)
    }

    // MARK: Restore

    @Test("a restore is the way out of an unread library, and a save asked for meanwhile does not land over it")
    func restore() async throws {
        try write([Self.source(1)])
        setReadable(library, false)
        let unread = BookSourceStore(directory: directory)
        #expect(await !unread.readIfNeeded())
        try await unread.restoreLibrary([Self.source(2), Self.source(2, name: "copy")])
        #expect(unread.isLoaded)
        #expect(!unread.isUnread)
        #expect(try savedSources().map(\.bookSourceUrl) == [Self.source(2).bookSourceUrl])

        // The save is asked for while the restore waits to write.
        let release = BookSourceStore.holdWrites()
        let restoring = Task { try await unread.restoreLibrary([Self.source(4)]) }
        await Task.yield()
        try unread.add(Self.source(3))
        release()
        try await restoring.value
        unread.waitForQueuedWrites()
        #expect(unread.sources.map(\.bookSourceUrl) == [Self.source(4).bookSourceUrl])
        #expect(try savedSources().map(\.bookSourceUrl) == [Self.source(4).bookSourceUrl])
    }

    // MARK: Pins

    @Test("pins that cannot be read are not written over, and a pin is refused with the order left as it was")
    func unreadPins() async throws {
        let sources = (1...3).map { Self.source($0) }
        try write(sources)
        let original = try writePins([sources[0].id: SourcePinRecord(position: .top, originalIndex: 0)])
        setReadable(pins, false)
        let store = BookSourceStore(directory: directory)
        #expect(await store.readIfNeeded())
        #expect(throws: BookSourceStore.ImportError.self) { try store.pinToTop(id: sources[1].id) }
        #expect(throws: BookSourceStore.ImportError.self) { try store.pinToBottom(id: sources[1].id) }
        #expect(store.sources.map(\.id) == sources.map(\.id))
        store.delete(id: sources[2].id)
        try store.add(Self.source(4))
        store.waitForQueuedWrites()
        setReadable(pins, true)
        #expect(try Data(contentsOf: pins) == original)

        // The refused pin asked for another read; what was added above the pinned source moves
        // below it once the pins are back.
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        let deadline = Date().addingTimeInterval(5)
        while store.sources.first?.id != sources[0].id, Date() < deadline { await Task.yield() }
        try store.pinToTop(id: sources[1].id)
        #expect(store.sources.map(\.bookSourceName) == ["2", "1", "4"])
    }

    // MARK: The list

    @Test("來源配置管理 tells an unread library from an empty one, and lists it once it is read")
    func listRecovers() async throws {
        try write([Self.source(1), Self.source(2)])
        setReadable(library, false)
        let store = BookSourceStore(directory: directory)
        #expect(await !store.readIfNeeded())
        let model = BookSourceManagementModel(store: store)
        #expect(model.libraryIsUnread)

        setReadable(library, true)
        #expect(await store.readIfNeeded())
        let deadline = Date().addingTimeInterval(5)
        while model.libraryIsUnread, Date() < deadline { await Task.yield() }
        #expect(!model.libraryIsUnread)
        #expect(model.counts.total == 2)
    }

    // MARK: Imports

    @Test("an import list is not built against an unread library, and a refused confirmation keeps the list")
    func importList() async throws {
        let mine = Self.source(1, name: "mine")
        try write([mine])
        setReadable(library, false)
        let store = BookSourceStore(directory: directory)
        #expect(await !store.readIfNeeded())
        let flow = BookSourceAddFlow(store: store)
        flow.showsImport = true
        let pack = String(decoding: try JSONEncoder().encode([Self.source(1, name: "pack")]), as: UTF8.self)
        flow.importJSON = pack
        flow.importText(pack)
        #expect(await !store.readIfNeeded())
        #expect(flow.importCoordinator.pending == nil)
        #expect(flow.showsImport)
        #expect(flow.importJSON == pack)
        #expect(flow.message?.isError == true)
        #expect(flow.messageHost == .importSheet)

        setReadable(library, true)
        #expect(await store.readIfNeeded())
        flow.importText(pack)
        flow.presentQueuedImportReview()
        let plan = try #require(flow.importCoordinator.pending?.plan)
        #expect(plan.entries.allSatisfy { $0.state != .new })
    }

    // MARK: Kept copies

    @Test("a partial copy under the name does not stop the bytes from being kept, and the same bytes are kept once")
    func keepAside() throws {
        let bytes = Data("[broken".utf8)
        try bytes.write(to: library)
        let modified = try #require(try library.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        let partial = directory.appendingPathComponent("book_sources.corrupt-\(Int(modified.timeIntervalSince1970)).json")
        try Data("[bro".utf8).write(to: partial)

        #expect(StoredFileBackup.keepAside(bytes, of: library, named: "test"))
        #expect(StoredFileBackup.keepAside(bytes, of: library, named: "test"))
        #expect(try Set(keptCopies()) == [Data("[bro".utf8), bytes])
        #expect(try keptCopies().count == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).allSatisfy { !$0.hasSuffix(".tmp") })
    }

    // MARK: Helpers

    private static let ids = (0..<10).map { _ in UUID() }

    private static func source(_ number: Int, name: String? = nil) -> BookSource {
        var source = BookSource()
        source.id = ids[number]
        source.bookSourceName = name ?? "\(number)"
        source.bookSourceUrl = "https://example.com/unread-\(number)"
        return source
    }

    @discardableResult
    private func write(_ sources: [BookSource]) throws -> Data {
        let data = try JSONEncoder().encode(sources)
        try data.write(to: library)
        return data
    }

    @discardableResult
    private func writePins(_ records: [UUID: SourcePinRecord]) throws -> Data {
        let data = try JSONEncoder().encode(records)
        try data.write(to: pins)
        return data
    }

    private func setReadable(_ url: URL, _ readable: Bool) {
        #expect(chmod(url.path, readable ? 0o644 : 0) == 0)
    }

    private func savedSources() throws -> [BookSource] {
        try JSONDecoder().decode([BookSource].self, from: Data(contentsOf: library))
    }

    private func keptCopies() throws -> [Data] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(".corrupt-") }.map { try Data(contentsOf: $0) }
    }
}
