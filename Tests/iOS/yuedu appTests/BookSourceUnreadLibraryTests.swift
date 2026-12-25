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
        await #expect(throws: BookSourceStore.ImportError.self) {
            _ = try await store.replaceSourcesFromSync([Self.source(5)], expectedMutationRevision: store.mutationRevision)
        }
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
            // Passed on: the store may read once more.
            gate.wait()
            gate.signal()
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

    @Test("what a sync merged and could not write is not in memory either, so it never passes for an edit made here")
    func unwrittenSyncIsNotKept() async throws {
        try write([Self.source(1, name: "V1")])
        let store = BookSourceStore(directory: directory)
        #expect(await store.readIfNeeded())
        #expect(chmod(directory.path, 0o555) == 0)
        await #expect(throws: (any Error).self) {
            _ = try await store.replaceSourcesFromSync([Self.source(1, name: "V2")], expectedMutationRevision: store.mutationRevision)
        }
        #expect(store.sources.map(\.bookSourceName) == ["V1"])
        #expect(chmod(directory.path, 0o755) == 0)
        #expect(try await store.replaceSourcesFromSync([Self.source(1, name: "V2")], expectedMutationRevision: store.mutationRevision))
        #expect(store.sources.map(\.bookSourceName) == ["V2"])
        #expect(try savedSources().map(\.bookSourceName) == ["V2"])
    }

    @Test("a source added while a sync writes is kept, here and in the file")
    func editDuringASync() async throws {
        try write([Self.source(1)])
        let store = BookSourceStore(directory: directory)
        #expect(await store.readIfNeeded())
        let applied = try await replacing(store, adding: Self.source(3)) {
            try await store.replaceSourcesFromSync([Self.source(2)], expectedMutationRevision: store.mutationRevision)
        }
        #expect(!applied)
        store.waitForQueuedWrites()
        #expect(store.sources.map(\.id) == [Self.source(3).id, Self.source(1).id])
        #expect(try savedSources().map(\.id) == [Self.source(3).id, Self.source(1).id])
    }

    @Test("a source added again while a sync runs is newer than the deletion that sync sends")
    func addedAgainDuringASync() async throws {
        let store = BookSourceStore(directory: directory)
        let snapshot = try await store.loadedSnapshot()
        try store.add(Self.source(1))
        let id = Self.source(1).id.uuidString
        let merge = ICloudSyncManager.resolveMerge(
            local: snapshot.sources, remote: [],
            shadow: [id: SyncShadowEntry(updatedAt: Date(timeIntervalSince1970: 1_000), hash: "a", deleted: false)],
            id: { $0.id.uuidString }, hash: { _ in "a" }, fallbackUpdatedAt: { _ in .distantPast }, now: snapshot.readAt
        )
        let deletion = try #require(merge.shadow[id])
        #expect(deletion.deleted)
        let added = try #require(store.sources.first)
        #expect(ICloudSyncManager.updatedShadowEntry(
            existing: deletion, currentHash: "a",
            fallbackUpdatedAt: Date(timeIntervalSince1970: TimeInterval(added.lastUpdateTime) / 1000)
        )?.deleted == false)
    }

    @Test("sources a sync brings back take their pinned places, newest pin first")
    func refilledSourcesAreArranged() async throws {
        try Data("[broken".utf8).write(to: library)
        let sources = (1...4).map { Self.source($0) }
        try writePins([
            sources[1].id: SourcePinRecord(position: .top, originalIndex: 0, pinnedAt: Date(timeIntervalSince1970: 1)),
            sources[3].id: SourcePinRecord(position: .top, originalIndex: 0, pinnedAt: Date(timeIntervalSince1970: 2)),
            sources[0].id: SourcePinRecord(position: .bottom, originalIndex: 0),
        ])
        let store = BookSourceStore(directory: directory)
        #expect(await store.readIfNeeded())
        #expect(try await store.replaceSourcesFromSync(sources, expectedMutationRevision: store.mutationRevision))
        #expect(store.sources.map(\.bookSourceName) == ["4", "2", "3", "1"])
        #expect(try savedSources().map(\.bookSourceName) == ["4", "2", "3", "1"])
    }

    @Test("a library read from where an older build kept it is written to its own file, for the backup to take")
    func libraryReadElsewhere() async throws {
        let sources = [Self.source(1)]
        let store = BookSourceStore(directory: directory) { _ in .read(sources) }
        _ = try await store.loadedSnapshot()
        #expect(try savedSources().map(\.id) == sources.map(\.id))
    }

    @Test("a sync gets no library whose last write failed, and writes it first once it can")
    func syncWaitsForTheFile() async throws {
        let bytes = Data("[broken".utf8)
        try bytes.write(to: library)
        let store = BookSourceStore(directory: directory)
        #expect(await store.readIfNeeded())
        #expect(chmod(directory.path, 0o555) == 0)
        store.replaceSourcesAndSave([Self.source(1)])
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

        try await replacing(unread, adding: Self.source(3)) {
            try await unread.restoreLibrary([Self.source(4)])
        }
        unread.waitForQueuedWrites()
        #expect(unread.sources.map(\.bookSourceUrl) == [Self.source(4).bookSourceUrl])
        #expect(try savedSources().map(\.bookSourceUrl) == [Self.source(4).bookSourceUrl])
    }

    @Test("a refused replacement never touches the file, so an app killed right then loses nothing")
    func refusedReplacementLeavesTheFile() async throws {
        let original = try write([Self.source(1)])
        let store = BookSourceStore(directory: directory)
        #expect(await store.readIfNeeded())
        // The edit is in memory only: what the file holds afterwards is the replacement's doing.
        let revision = store.mutationRevision
        store.onReplacementQueued = { store.replaceSources([Self.source(1), Self.source(3)]) }
        defer { store.onReplacementQueued = nil }
        #expect(try await !store.replaceSourcesFromSync([Self.source(2)], expectedMutationRevision: revision))
        #expect(try Data(contentsOf: library) == original)
        await #expect(throws: BookSourceStore.ChangedDuringRestore.self) {
            try await store.restoreLibrary([Self.source(2)], expectedMutationRevision: store.mutationRevision)
        }
        #expect(try Data(contentsOf: library) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["book_sources.json"])
    }

    @Test("a restore asked for while a sync that will be refused is writing is what the file keeps")
    func restoreDuringARefusedSync() async throws {
        try write([Self.source(1)])
        let store = BookSourceStore(directory: directory)
        #expect(await store.readIfNeeded())
        let release = BookSourceStore.holdWrites()
        var restore: Task<Void, Error>?
        var addition: Result<Void, Error>?
        store.onReplacementQueued = {
            store.onReplacementQueued = { release() }
            addition = Result { try store.add(Self.source(3)) }
            restore = Task { try await store.restoreLibrary([Self.source(4)]) }
        }
        let applied = try await store.replaceSourcesFromSync([Self.source(2)], expectedMutationRevision: store.mutationRevision)
        #expect(!applied)
        try #require(addition).get()
        try await #require(restore).value
        store.waitForQueuedWrites()
        #expect(store.sources.map(\.id) == [Self.source(4).id])
        #expect(try savedSources().map(\.id) == [Self.source(4).id])
    }

    @Test("a restore nobody asked for never replaces a library that cannot be read")
    func automaticRestoreLeavesAnUnreadFile() async throws {
        let original = try write([Self.source(1)])
        setReadable(library, false)
        let store = BookSourceStore(directory: directory)
        #expect(await !store.readIfNeeded())
        await #expect(throws: BookSourceStore.ImportError.self) {
            try await store.restoreLibrary([Self.source(4)], expectedMutationRevision: store.mutationRevision)
        }
        setReadable(library, true)
        #expect(try Data(contentsOf: library) == original)
    }

    @Test("a source added while the library is first read counts as a change, and the read itself does not")
    func revisionCountsChangesOnly() async throws {
        try write([Self.source(1)])
        let untouched = BookSourceStore(directory: directory)
        let before = untouched.mutationRevision
        #expect(await untouched.readIfNeeded())
        #expect(untouched.mutationRevision == before)

        let store = BookSourceStore(directory: directory)
        let revision = store.mutationRevision
        try store.add(Self.source(3))
        await #expect(throws: BookSourceStore.ChangedDuringRestore.self) {
            try await store.restoreLibrary([Self.source(4)], expectedMutationRevision: revision)
        }
        #expect(store.sources.count == 2)
        store.waitForQueuedWrites()
    }

    @Test("a restore nobody asked for gives way to a source added before or during it")
    func automaticRestoreKeepsAnEdit() async throws {
        try write([Self.source(1)])
        let store = BookSourceStore(directory: directory)
        #expect(await store.readIfNeeded())
        let revision = store.mutationRevision
        await #expect(throws: BookSourceStore.ChangedDuringRestore.self) {
            try await self.replacing(store, adding: Self.source(3)) {
                try await store.restoreLibrary([Self.source(4)], expectedMutationRevision: revision)
            }
        }
        store.waitForQueuedWrites()
        let kept = [Self.source(3).id, Self.source(1).id]
        #expect(store.sources.map(\.id) == kept)
        #expect(try savedSources().map(\.id) == kept)

        await #expect(throws: BookSourceStore.ChangedDuringRestore.self) {
            try await store.restoreLibrary([Self.source(4)], expectedMutationRevision: revision)
        }
        #expect(try savedSources().map(\.id) == kept)
        try await store.restoreLibrary([Self.source(4)], expectedMutationRevision: store.mutationRevision)
        #expect(store.sources.map(\.id) == [Self.source(4).id])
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

    @Test("a source the library got while the import list was open is not written over without another look")
    func libraryChangedUnderTheList() async throws {
        let store = BookSourceStore(directory: directory)
        #expect(await store.readIfNeeded())
        let flow = BookSourceAddFlow(store: store)
        flow.importText(String(decoding: try JSONEncoder().encode([Self.source(1, name: "pack"), Self.source(2, name: "pack")]), as: UTF8.self))
        let plan = try #require(flow.importCoordinator.pending?.plan)
        #expect(plan.selectedCount == 2)

        var mine = Self.source(1, name: "mine")
        mine.lastUpdateTime = 5_000
        #expect(try await store.replaceSourcesFromSync([mine], expectedMutationRevision: store.mutationRevision))
        #expect(throws: BookSourceStore.ImportError.self) { try flow.importCoordinator.confirmImport() }
        #expect(flow.importCoordinator.pending != nil)
        #expect(plan.selectedSources.map(\.bookSourceUrl) == [Self.source(2).bookSourceUrl])
        #expect(plan.entries.map(\.state) == [.existing, .new])
        #expect(try flow.importCoordinator.confirmImport() == 1)
        #expect(Set(store.sources.map(\.bookSourceName)) == ["mine", "pack"])
    }

    @Test("of two packs asked for while the library is read, the last one is listed")
    func lastPackWins() async throws {
        let gate = DispatchSemaphore(value: 0)
        let store = BookSourceStore(directory: directory) { url in
            gate.wait()
            return BookSourceStore.readLibrary(at: url)
        }
        let flow = BookSourceAddFlow(store: store)
        flow.showsImport = true
        for number in 1...2 {
            flow.importText(String(decoding: try JSONEncoder().encode([Self.source(number)]), as: UTF8.self))
        }
        gate.signal()
        #expect(await store.readIfNeeded())
        flow.presentQueuedImportReview()
        #expect(flow.importCoordinator.pending?.plan.entries.map(\.source.bookSourceName) == ["2"])
    }

    @Test("an import that waited for the library leaves what was typed since")
    func draftTypedWhileWaiting() async throws {
        try write([Self.source(1)])
        let gate = DispatchSemaphore(value: 0)
        let store = BookSourceStore(directory: directory) { url in
            gate.wait()
            return BookSourceStore.readLibrary(at: url)
        }
        let flow = BookSourceAddFlow(store: store)
        flow.showsImport = true
        flow.importJSON = String(decoding: try JSONEncoder().encode([Self.source(2)]), as: UTF8.self)
        flow.importText(flow.importJSON)
        flow.importJSON = "typed since"
        gate.signal()
        #expect(await store.readIfNeeded())
        #expect(flow.importJSON == "typed since")
        #expect(flow.showsImport)
        #expect(flow.importCoordinator.pending == nil)
    }

    @Test("a pasted pack that waited for the library is listed though a sheet was opened meanwhile")
    func pastedPackOutlivesAnOpenedSheet() async throws {
        let gate = DispatchSemaphore(value: 0)
        let store = BookSourceStore(directory: directory) { url in
            gate.wait()
            return BookSourceStore.readLibrary(at: url)
        }
        let flow = BookSourceAddFlow(store: store)
        flow.importText(String(decoding: try JSONEncoder().encode([Self.source(2)]), as: UTF8.self))
        flow.showsImport = true
        gate.signal()
        #expect(await store.readIfNeeded())
        #expect(!flow.showsImport)
        flow.presentQueuedImportReview()
        #expect(flow.importCoordinator.pending?.plan.entries.map(\.source.bookSourceName) == ["2"])
    }

    @Test("an edit that could not be written is written on the way to the background")
    func failedSaveIsRetriedOnTheWayOut() async throws {
        try write([Self.source(1)])
        let store = BookSourceStore(directory: directory)
        #expect(await store.readIfNeeded())
        #expect(chmod(directory.path, 0o555) == 0)
        try store.add(Self.source(3))
        store.waitForQueuedWrites()
        #expect(chmod(directory.path, 0o755) == 0)
        #expect(try savedSources().count == 1)
        store.flushPendingWrites()
        store.waitForQueuedWrites()
        #expect(try savedSources().count == 2)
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

    /// Runs `replacement`, with `source` added once its write is queued and before it runs.
    private func replacing<T>(_ store: BookSourceStore, adding source: BookSource,
                              _ replacement: () async throws -> T) async throws -> T {
        let release = BookSourceStore.holdWrites()
        var added: Result<Void, Error>?
        store.onReplacementQueued = {
            added = Result { try store.add(source) }
            release()
        }
        defer {
            store.onReplacementQueued = nil
            // The replacement never got as far as its write.
            if added == nil { release() }
        }
        let result = try await replacement()
        try #require(added).get()
        return result
    }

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
