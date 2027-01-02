import Foundation
import Combine
import CryptoKit
import os
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - Pin State

/// Where a user explicitly pinned a source (置頂／置底). Unlike a plain move, a pin is a
/// deliberate claim on the head/tail region: the list shows a pin icon, and 取消置頂／取消置底
/// drops the pin and puts the source back where it was.
enum SourcePinPosition: String, Codable, Equatable {
    case top
    case bottom
}

struct SourcePinRecord: Codable, Equatable {
    var position: SourcePinPosition
    /// The source's array index when it was pinned, so unpinning can restore it
    /// (clamped to the current list size — later insertions/deletions shift everything).
    var originalIndex: Int
    /// When the pin was set, newest-first within each pin group. Pre-multi-pin files
    /// carry no timestamp and decode as `.distantPast`, sorting last — i.e. bottom of
    /// their pin group — instead of jumping the order.
    var pinnedAt: Date

    init(position: SourcePinPosition, originalIndex: Int, pinnedAt: Date = Date()) {
        self.position = position
        self.originalIndex = originalIndex
        self.pinnedAt = pinnedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        position = try container.decode(SourcePinPosition.self, forKey: .position)
        originalIndex = try container.decode(Int.self, forKey: .originalIndex)
        pinnedAt = try container.decodeIfPresent(Date.self, forKey: .pinnedAt) ?? .distantPast
    }
}

// MARK: - Book Source Management (ObservableObject)

/// Main-actor owned (the `@Published` library SwiftUI observes, and every write) with a
/// lock-guarded snapshot that background readers use: parsing, search and sync read the
/// library from any thread and must not hop to the main actor to do it.
@MainActor
class BookSourceStore: @MainActor ObservableObject {
    nonisolated static let shared: BookSourceStore = {
        #if DEBUG
        // Profiling/UI-test hook: `-book-source-store-dir <path>` points the shared store at a
        // scratch directory, so a 50,000-source fixture never overwrites the simulator's real
        // library (or its pins). Compiled out of Release.
        if let directory = debugStoreDirectory {
            return BookSourceStore(directory: directory)
        }
        #endif
        return BookSourceStore(
            fileURL: StorageLocations.bookSourcesFile,
            pinsFileURL: StorageLocations.support.appendingPathComponent("book_source_pins.json"),
            onContentsMissing: ICloudSyncManager.forgetSyncedBookSources
        )
    }()

    #if DEBUG
    private nonisolated static var debugStoreDirectory: URL? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-book-source-store-dir"),
              arguments.indices.contains(index + 1) else { return nil }
        return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
    }
    #endif

    /// Monotonic local mutation token used to prevent an in-flight cloud merge from writing an
    /// older snapshot over a deletion (or another user edit) that completed while the network
    /// request was running. Counts changes only: the file's library being published is none.
    nonisolated var mutationRevision: Int { snapshot.withLock { $0.mutationRevision } }

    /// What SwiftUI and `sourcesPublisher` observe. Its `didSet` is the library's single
    /// write point: every change lands in `snapshot` there, in the same main-actor turn.
    @Published private var library: [BookSource] = [] {
        didSet {
            let library = self.library
            let positions = Self.positions(of: library)
            let isChange = !isPublishingRead
            snapshot.withLock {
                $0.library = library
                $0.positions = positions
                if isChange { $0.mutationRevision += 1 }
            }
        }
    }

    /// `library` is being set to what its file holds.
    private var isPublishingRead = false

    /// The library as every reader sees it, on any thread. It shares `library`'s buffer: a
    /// copy-on-write handle, not a second copy of 50 000 sources.
    private struct Snapshot: Sendable {
        var library: [BookSource] = []
        /// Position of each source in `library`. Lookups by id used to scan the array —
        /// `sources.first { $0.id == id }` — in 40 places, some of them per bookshelf cover per
        /// render: 200 covers took 3.06 s against 50 000 sources (Debug simulator).
        /// Nil between the file read and its apply on the main thread, which builds it; a
        /// background lookup in that window scans, as it did before.
        var positions: [UUID: Int]? = [:]
        var mutationRevision = 0
    }
    private nonisolated let snapshot = OSAllocatedUnfairLock(initialState: Snapshot())

    private nonisolated static func positions(of library: [BookSource]) -> [UUID: Int] {
        var positions: [UUID: Int] = [:]
        positions.reserveCapacity(library.count)
        for (position, source) in library.enumerated() where positions[source.id] == nil {
            positions[source.id] = position
        }
        return positions
    }

    /// The source with this id, without scanning the library.
    nonisolated func source(id: UUID) -> BookSource? {
        waitForRead()
        let (library, positions) = snapshot.withLock { ($0.library, $0.positions) }
        guard let positions else { return library.first { $0.id == id } }
        guard let position = positions[id], library.indices.contains(position),
              library[position].id == id else { return nil }
        return library[position]
    }

    /// Every source, in display order.
    ///
    /// The file is read on `loadQueue` as soon as the store exists: at 50 000 sources it is
    /// ~290 MB of JSON, and reading it inline in `App.init` held the main thread 1.3 s
    /// (Debug simulator) on every launch. Reading this property before that read finishes
    /// waits for it — never longer than what is left of the read, and never returning the
    /// empty placeholder, so no caller can mistake "not read yet" for "no sources". A wait on
    /// the main thread is a `bookSources.waitOnMain` span, which `MainThreadMonitor` names:
    /// it shows which reader still runs before the read is done. Writing always waits.
    ///
    /// Empty when that first read found a file it could not read (`isLoaded` stays false).
    nonisolated var sources: [BookSource] {
        waitForRead()
        return snapshot.withLock { $0.library }
    }

    /// Every edit of the library. Publishes a read that has landed first: published later, it
    /// would put the file's library back over the edit.
    private func setLibrary(_ edited: [BookSource]) {
        ensureLoaded()
        library = edited
    }

    #if DEBUG
    /// Tests only: replaces the whole library in memory, without saving. The app replaces it
    /// through `restoreLibrary`, `replaceSourcesFromSync` or a mutator, which save.
    func replaceSources(_ newValue: [BookSource]) {
        ensureLoaded()
        library = newValue
    }

    /// Tests only: `replaceSources`, saved as an edit is.
    func replaceSourcesAndSave(_ newValue: [BookSource]) {
        setLibrary(Self.normalized(newValue))
        save(reason: "test")
        prunePins()
    }
    #endif

    /// `$sources`, for subscribers. Emits the placeholder `[]` until the library is read;
    /// use `whenLoaded` for anything that must not treat that as "no sources".
    var sourcesPublisher: Published<[BookSource]>.Publisher { $library }

    // MARK: Loading

    //
    // One read covers both files, and there are three ways it can end for the library:
    // - missing, or read: `isLoaded`, for good — nothing takes the library back to unread;
    // - not decodable: its bytes are kept aside, and the library is loaded and empty;
    // - not readable (before the first unlock, an I/O error): `isUnread`. The library is empty
    //   in memory only. Nothing is written over the file, and nothing waiting for the library is
    //   told it is empty. It is read again on unlock, on the app becoming active, and whenever
    //   something needs it (`readIfNeeded`).

    private nonisolated let loadQueue = DispatchQueue(label: "com.yuedu.bookSourceStore.load", qos: .userInitiated)
    private nonisolated let firstReadDone = DispatchGroup()
    private struct LoadState {
        /// The first read has ended, whatever it found: synchronous readers wait no more.
        var firstReadEnded = false
        var isReading = false
        /// The files may have become readable while a read was running that may have tried them
        /// before that.
        var readsAgain = false
        /// A library read and not published yet.
        var unapplied: [BookSource]?
        /// The library is what its file holds, and may be written over it.
        var applied = false
        /// The pins are what their file holds, and may be written over it.
        var pinsRead = false
        var contentsWereLost = false
        /// The library was read from where an older build kept it; its own file is not there yet.
        var needsOwnFile = false
        /// Why the last write of the library failed: the file holds an older library than memory.
        var writeError: Error?
        /// `writeSequence` of the library the file holds.
        var writtenSequence = 0
    }
    private nonisolated let loadState = OSAllocatedUnfairLock(initialState: LoadState())
    private var loadWaiters: [([BookSource]) -> Void] = []
    private var readWaiters: [(Bool) -> Void] = []
    /// Reads the files again while one of them is unread.
    private var recoverySignals: Set<AnyCancellable> = []
    private nonisolated let readLibrary: @Sendable (URL) -> StoredFile<[BookSource]>
    /// Told, off the main thread and before the library counts as loaded, that the library
    /// starts empty without the user having emptied it: its file is missing or did not decode.
    private nonisolated let onContentsMissing: @Sendable () -> Void

    /// The library has been read and published. Never goes back to false.
    nonisolated var isLoaded: Bool { loadState.withLock { $0.applied } }

    /// The library's file is there and could not be read.
    @Published private(set) var isUnread = false

    /// `isUnread` for any thread.
    nonisolated var isUnreadable: Bool {
        loadState.withLock { $0.firstReadEnded && !$0.applied && $0.unapplied == nil }
    }

    /// The library's file did not decode and nothing has been saved over it since: the library
    /// is empty without the user having emptied it.
    nonisolated var contentsWereLost: Bool { loadState.withLock { $0.contentsWereLost } }

    /// Reads what is still unread on `loadQueue`, one read at a time. The library goes straight
    /// into `snapshot`, so a background reader never waits for the main thread; the main thread
    /// then publishes it.
    private nonisolated func startReading() {
        let needs: (library: Bool, pins: Bool)? = loadState.withLock { state in
            guard !state.isReading, !state.applied || !state.pinsRead else { return nil }
            state.isReading = true
            return (!state.applied, !state.pinsRead)
        }
        guard let needs else { return }
        loadQueue.async { [weak self] in
            guard let self else { return }
            if needs.pins { readPinsFile() }
            if needs.library { readLibraryFile() }
            let isFirst = loadState.withLock { state in
                defer { state.firstReadEnded = true }
                return !state.firstReadEnded
            }
            if isFirst { firstReadDone.leave() }
            DispatchQueue.main.async { [weak self] in self?.finishReading() }
        }
    }

    /// A sign that the files can be read now. During a read it is kept for the end of it: that
    /// read may have failed just before, and no other sign need follow.
    private func readAgain() {
        let isReading = loadState.withLock { state in
            if state.isReading { state.readsAgain = true }
            return state.isReading
        }
        if !isReading { startReading() }
    }

    private nonisolated func readLibraryFile() {
        let (read, lost, isMissing): ([BookSource], Bool, Bool)
        switch readLibrary(fileURL) {
        case .unreadable: return
        case .read(let sources): (read, lost, isMissing) = (sources, false, false)
        case .missing: (read, lost, isMissing) = ([], false, true)
        case .undecodable: (read, lost, isMissing) = ([], true, true)
        }
        if isMissing { onContentsMissing() }
        loadState.withLock { state in
            // A restore that finished meanwhile is newer than what this read found.
            guard !state.applied else { return }
            state.unapplied = read
            state.contentsWereLost = lost
            state.needsOwnFile = !isMissing && !FileManager.default.fileExists(atPath: fileURL.path)
            snapshot.withLock {
                $0.library = read
                $0.positions = nil
            }
        }
    }

    private nonisolated func readPinsFile() {
        let read = StoredFile<[UUID: SourcePinRecord]>.load(pinsFileURL, named: "Book source pins") {
            try JSONDecoder().decode([UUID: SourcePinRecord].self, from: $0)
        }
        switch read {
        case .unreadable: return
        case .read(let records): pins.withLock { $0 = records }
        case .missing, .undecodable: break
        }
        guard readMovedIDsFile() else { return }
        loadState.withLock { $0.pinsRead = true }
    }

    private func finishReading() {
        applyLoadedLibrary()
        var (loaded, pinsRead, readsAgain) = loadState.withLock { state in
            defer { state.readsAgain = false }
            state.isReading = false
            return (state.applied, state.pinsRead, state.readsAgain)
        }
        if isUnread == loaded { isUnread = !loaded }
        if loaded, pinsRead {
            if !recoverySignals.isEmpty {
                recoverySignals.removeAll()
                gatherPinned()
            }
        } else if recoverySignals.isEmpty {
            for signal in [Notification.Name.platformProtectedDataDidBecomeAvailable,
                           .platformAppDidBecomeActive] {
                NotificationCenter.default.publisher(for: signal)
                    .sink { [weak self] _ in self?.readAgain() }
                    .store(in: &recoverySignals)
            }
            // An unlock between the failed read and the lines above was heard by nobody.
            if PlatformApp.isProtectedDataAvailable { readsAgain = true }
        }
        if readsAgain { startReading() }
        // Who waits for the library is told what that read finds.
        if readsAgain, !loaded { return }
        let waiters = readWaiters
        readWaiters.removeAll()
        for waiter in waiters { waiter(loaded) }
    }

    /// Waits for the first read when it has not finished. A wait on the main thread is a
    /// `bookSources.waitOnMain` span.
    private nonisolated func waitForRead() {
        if loadState.withLock({ $0.firstReadEnded }) { return }
        if Thread.isMainThread {
            SourcePerfTrace.span("bookSources.waitOnMain", thresholdMs: 1) { firstReadDone.wait() }
        } else {
            firstReadDone.wait()
        }
    }

    /// Before a write: the first read has landed and been published, so the write cannot be
    /// overwritten by the read's late apply. False when the library could not be read.
    @discardableResult
    func ensureLoaded() -> Bool {
        waitForRead()
        applyLoadedLibrary()
        return isLoaded
    }

    /// Before anything is added to the library, or compared with it.
    func requireLibrary() throws {
        guard ensureLoaded() else {
            startReading()
            throw ImportError.libraryUnreadable
        }
    }

    private func applyLoadedLibrary() {
        let applied: (read: [BookSource], needsOwnFile: Bool)? = loadState.withLock { state in
            guard !state.applied, let read = state.unapplied else { return nil }
            state.applied = true
            state.unapplied = nil
            return (read, state.needsOwnFile)
        }
        guard let applied else { return }
        isPublishingRead = true
        library = applied.read
        isPublishingRead = false
        // A backup and the iCloud copy take the file, so what is on screen has to be in it.
        if applied.needsOwnFile { save(reason: "migration") }
        releaseLoadWaiters()
    }

    private func releaseLoadWaiters() {
        let waiters = loadWaiters
        loadWaiters.removeAll()
        for waiter in waiters { waiter(library) }
    }

    /// Calls `body` on the main thread with the library once it is read — immediately when it
    /// already is. For decisions that must not run on the "not read yet" placeholder. Not
    /// called while the file cannot be read; what must not wait that long uses `whenRead`.
    @MainActor
    func whenLoaded(_ body: @escaping ([BookSource]) -> Void) {
        DispatchQueue.main.async { [self] in
            if isLoaded { body(library) } else { loadWaiters.append(body) }
        }
    }

    /// Returns once the library file has been read and applied.
    @MainActor
    func waitUntilLoaded() async {
        await withCheckedContinuation { continuation in
            whenLoaded { _ in continuation.resume() }
        }
    }

    /// Calls `body` with whether the library is loaded: at once when it is, otherwise after a
    /// read — the one running, or a new one.
    func whenRead(_ body: @escaping (Bool) -> Void) {
        // A library read and not published yet is there to be had.
        applyLoadedLibrary()
        guard !isLoaded else { return body(true) }
        readWaiters.append(body)
        startReading()
    }

    /// `whenRead`, suspending.
    @discardableResult
    func readIfNeeded() async -> Bool {
        await withCheckedContinuation { continuation in
            whenRead { continuation.resume(returning: $0) }
        }
    }

    /// The library with its mutation token and the time, read together once the file read has
    /// landed, for a sync merge. What is not in it was deleted before `readAt`, and a source
    /// added again later is newer than that deletion: `readAt` is the millisecond before, since a
    /// source's own clock counts in whole ones. The wait suspends: reading `sources` on the main thread first waited there
    /// for the whole read — a launch sync held it 6.6 s on a 93 MB library (Crashlytics
    /// 3b861b2c, `bookSources.waitOnMain`).
    ///
    /// Throws when the file cannot be read, or does not take the library as it is now. A merge
    /// takes a source it synced before and does not see here for one deleted here, and deletes
    /// it on every device: neither an unread library nor, on the next launch, a file behind
    /// what was recorded as synced may come to that.
    func loadedSnapshot() async throws -> (sources: [BookSource], mutationRevision: Int, readAt: Date) {
        guard await readIfNeeded() else { throw ImportError.libraryUnreadable }
        let snapshot = (sources: sources, mutationRevision: mutationRevision,
                        readAt: Date(timeIntervalSince1970: TimeInterval(Self.currentMillis() - 1) / 1000))
        try await writesLanded()
        return snapshot
    }

    /// Returns once every save asked for so far is in the file; one that failed is tried again.
    func writesLanded() async throws {
        for retries in [true, false] {
            await withCheckedContinuation { continuation in
                Self.persistQueue.async { continuation.resume() }
            }
            guard let error = loadState.withLock({ $0.writeError }) else { return }
            guard retries else { throw error }
            save(reason: "retry")
        }
    }

    /// Reads the file and repairs what it holds twice (`normalized`); off the main thread. The
    /// repair is the same on every read, so nothing has to be written for it to last.
    nonisolated static func readLibrary(at url: URL) -> StoredFile<[BookSource]> {
        SourcePerfTrace.span("bookSources.load", "main=\(Thread.isMainThread)", thresholdMs: 1) {
            StoredFile.load(url, named: "Book sources") { data in
                // Clean up any duplicates a previous buggy sync, or an import before ids were
                // checked (FB-400), may have persisted to disk.
                normalized(try JSONDecoder().decode([BookSource].self, from: data))
            }
        }
    }

    /// The shared store's read. While `StorageMigration` has not managed to move the library out
    /// of Documents, a missing file means it is still there; starting empty would write a new
    /// file, and the next launch's migration deletes the one in Documents as a stale copy.
    /// Delete this with `StorageMigration`.
    nonisolated static func readMigratingLibrary(at url: URL) -> StoredFile<[BookSource]> {
        let read = readLibrary(at: url)
        guard case .missing = read, !StorageMigration.isComplete else { return read }
        return readLibrary(at: StorageMigration.legacyBookSourcesFile)
    }

    /// Persisted 置頂／置底 pin state, keyed by source id. Kept OUT of `BookSource` (and thus
    /// out of the exported/synced source JSON) so pinning never looks like a content edit:
    /// it must not advance `lastUpdateTime` or churn the sync merge (same contract as the
    /// ordering — array position is the display order, and pins are management state).
    nonisolated var pinRecords: [UUID: SourcePinRecord] {
        waitForRead()
        return pins.withLock { $0 }
    }
    /// Written by the file read and on the main actor, each write there announced
    /// through `objectWillChange` as `@Published` did.
    private nonisolated let pins = OSAllocatedUnfairLock<[UUID: SourcePinRecord]>(initialState: [:])

    private func updatePins(_ body: (inout [UUID: SourcePinRecord]) -> Void) {
        objectWillChange.send()
        // In one turn of the lock: `readPinsFile` may put the saved pins here meanwhile.
        pins.withLockUnchecked { body(&$0) }
    }

    /// The shared store's file lives under Application Support, not Documents: Documents is
    /// user-visible in the Files app and this is app-internal. `StorageMigration` moves the
    /// legacy file.
    private nonisolated let fileURL: URL
    private nonisolated let pinsFileURL: URL

    /// A store on its own directory — tests and profiling fixtures, never the user's library.
    /// `readLibrary` lets a test hold the file read open, to ask for the library while it is
    /// still being read.
    nonisolated convenience init(
        directory: URL,
        readLibrary: @escaping @Sendable (URL) -> StoredFile<[BookSource]> = BookSourceStore.readLibrary(at:),
        onContentsMissing: @escaping @Sendable () -> Void = {}
    ) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            AppLogger.cache("BookSourceStore could not create \(directory.path)", error: error)
        }
        self.init(
            fileURL: directory.appendingPathComponent("book_sources.json"),
            pinsFileURL: directory.appendingPathComponent("book_source_pins.json"),
            readLibrary: readLibrary,
            onContentsMissing: onContentsMissing
        )
    }

    private nonisolated init(
        fileURL: URL,
        pinsFileURL: URL,
        readLibrary: @escaping @Sendable (URL) -> StoredFile<[BookSource]> = BookSourceStore.readMigratingLibrary(at:),
        onContentsMissing: @escaping @Sendable () -> Void
    ) {
        self.fileURL = fileURL
        self.pinsFileURL = pinsFileURL
        self.readLibrary = readLibrary
        self.onContentsMissing = onContentsMissing
        firstReadDone.enter()
        startReading()
    }

    // MARK: CRUD
    //
    // `@Published` has no in-place accessor, so `sources[i].x = y` reads the whole array
    // out, mutates a copy that shares its buffer — the first write copies every source —
    // and assigns it back with a change notification. Once per edit that is one O(n) copy;
    // in a loop it is quadratic: measured on a simulator, `setRespondTimes` over 10,000
    // sources took 27.9 s and `setEnabledByUser` 55.8 s, and a finished validation run
    // over 50,000 sources would have spent minutes there. Every method below edits one
    // local copy and assigns it once — one copy, one notification, one save.
    //
    // While the library is unread it is empty, so an edit that names a source finds none and
    // changes nothing; what adds to the library or replaces it asks `ensureLoaded` first.

    func add(_ source: BookSource) throws {
        try requireLibrary()
        var stamped = source
        // Stamp the local-modification clock so this creation wins the iCloud sync merge
        // (see importSources for why lastUpdateTime doubles as the last-write-wins clock).
        stamped.lastUpdateTime = Self.currentMillis()
        var updated = sources
        // A source of this URL is that source, as in `importSources`: it is replaced where it
        // stands, under its own id. Beside it, the two lasted until the next read, where
        // `dedupedByURL` keeps the newer: this one, and the id the shelf's books, the pins and
        // the sync know the source by went with the other (FB-400).
        if !stamped.bookSourceUrl.isEmpty,
           let index = updated.firstIndex(where: { $0.bookSourceUrl == stamped.bookSourceUrl }) {
            stamped.id = updated[index].id
            updated[index] = stamped
            setLibrary(updated)
            save(reason: "add")
            return
        }
        let heldIDs = Set(updated.map(\.id))
        if heldIDs.contains(stamped.id) {
            stamped.id = Self.unusedID(for: stamped, taken: heldIDs)
        }
        // New sources appear at the head of the list — but below the whole 置頂 group,
        // or the pin markers would no longer match the head region.
        if let lastTopPinned = updated.lastIndex(where: { pinRecords[$0.id]?.position == .top }) {
            updated.insert(stamped, at: lastTopPinned + 1)
        } else {
            updated.insert(stamped, at: 0)
        }
        setLibrary(updated)
        save(reason: "add")
    }

    /// Throws when the edit gives the source the URL of another one here. One of the two would be
    /// gone at the next read, which keeps one source of each URL, and the books on the shelf that
    /// know it by its id would have no source (FB-400: 複製源 on one, 貼上 over another).
    func update(_ source: BookSource) throws {
        var current = sources
        if let idx = current.firstIndex(where: { $0.id == source.id }) {
            // Nothing to save when only the clock would move: the save rewrites the whole
            // library, and the clock would churn the sync.
            guard !source.hasSameContent(as: current[idx]) else { return }
            if !source.bookSourceUrl.isEmpty, source.bookSourceUrl != current[idx].bookSourceUrl,
               let holder = current.first(where: { $0.id != source.id && $0.bookSourceUrl == source.bookSourceUrl }) {
                throw ImportError.urlInUse(holder.bookSourceName)
            }
            var updated = source
            // Advance the sync clock so an in-app edit wins the last-write-wins merge and isn't
            // resurrected to the cloud copy on the next sync.
            updated.lastUpdateTime = Self.currentMillis()
            current[idx] = updated
            setLibrary(current)
            save(reason: "update")
        }
    }

    @discardableResult
    func delete(id: UUID) -> Int {
        delete(ids: Set([id]))
    }

    @discardableResult
    func delete(ids: Set<UUID>) -> Int {
        guard !ids.isEmpty else { return 0 }
        var updated = sources
        let removedCount = Self.remove(ids, from: &updated)
        if removedCount > 0 {
            setLibrary(updated)
            dropPins(of: ids)
            save(reason: "delete")
        }
        return removedCount
    }

    private static func remove(_ ids: Set<UUID>, from sources: inout [BookSource]) -> Int {
        let originalCount = sources.count
        sources.removeAll { ids.contains($0.id) }
        return originalCount - sources.count
    }

    private func dropPins(of ids: Set<UUID>) {
        updatePins { records in
            for id in ids {
                records.removeValue(forKey: id)
            }
        }
        savePins()
    }

    func toggle(id: UUID) {
        var current = sources
        if let idx = current.firstIndex(where: { $0.id == id }) {
            current[idx].enabled.toggle()
            // The user's enable/disable must win the iCloud sync merge (advance the clock).
            current[idx].lastUpdateTime = Self.currentMillis()
            setLibrary(current)
            save(reason: "toggle")
        }
    }

    /// Moves a source to the head of the list and marks it 置頂. Any number of sources can
    /// be pinned: the 置頂 group orders newest-first, so a re-pin refreshes the timestamp
    /// and moves the source to the group's head. The management list and `enabledSources`
    /// both render `sources` in array order — there is no sort key, so array position *is*
    /// the display and search order (Legado's `customOrder` field is only mirrored to the
    /// JS bridge, never consulted here).
    ///
    /// Deliberately does NOT advance `lastUpdateTime`: position isn't part of a source's
    /// content, the sync merge hashes the encoded source, and seeding the merge from the
    /// local array already preserves this device's order — so a reorder must not register
    /// as an edit and churn the sync.
    func pinToTop(id: UUID) throws {
        try requirePins()
        guard let idx = sources.firstIndex(where: { $0.id == id }) else { return }
        let originalIndex = pinRecords[id]?.originalIndex ?? idx
        var reordered = sources
        let source = reordered.remove(at: idx)
        if let firstTop = reordered.firstIndex(where: { pinRecords[$0.id]?.position == .top }) {
            reordered.insert(source, at: firstTop)
        } else {
            reordered.insert(source, at: 0)
        }
        setLibrary(reordered)
        updatePins { $0[id] = SourcePinRecord(position: .top, originalIndex: originalIndex) }
        savePins()
        save(reason: "pinToTop")
    }

    /// Moves a source to the tail of the list and marks it 置底. Newest-first like 置頂:
    /// the newest bottom pin sits at the group's head, right against the rest of the list.
    /// See `pinToTop(id:)` for the ordering and sync-clock contract.
    func pinToBottom(id: UUID) throws {
        try requirePins()
        guard let idx = sources.firstIndex(where: { $0.id == id }) else { return }
        let originalIndex = pinRecords[id]?.originalIndex ?? idx
        var reordered = sources
        let source = reordered.remove(at: idx)
        if let firstBottom = reordered.firstIndex(where: { pinRecords[$0.id]?.position == .bottom }) {
            reordered.insert(source, at: firstBottom)
        } else {
            reordered.append(source)
        }
        setLibrary(reordered)
        updatePins { $0[id] = SourcePinRecord(position: .bottom, originalIndex: originalIndex) }
        savePins()
        save(reason: "pinToBottom")
    }

    /// 取消置頂／取消置底: drops the pin and returns the source to the position it held when
    /// pinned — inserted before the first unpinned source at or after the recorded index,
    /// or after the last unpinned source when everything else is pinned. Pins ahead in the
    /// array shift indices, so the position clamps naturally when the list shrank meanwhile.
    func unpin(id: UUID) throws {
        try requirePins()
        guard let record = pinRecords[id],
              let idx = sources.firstIndex(where: { $0.id == id }) else { return }
        updatePins { $0.removeValue(forKey: id) }
        var reordered = sources
        let source = reordered.remove(at: idx)

        var insertIndex: Int?
        for (index, candidate) in reordered.enumerated() {
            guard pinRecords[candidate.id] == nil, index >= record.originalIndex else { continue }
            insertIndex = index
            break
        }
        if let insertIndex {
            reordered.insert(source, at: insertIndex)
        } else if let lastUnpinned = reordered.lastIndex(where: { pinRecords[$0.id] == nil }) {
            reordered.insert(source, at: lastUnpinned + 1)
        } else if let firstBottom = reordered.firstIndex(where: { pinRecords[$0.id]?.position == .bottom }) {
            reordered.insert(source, at: firstBottom)
        } else {
            reordered.append(source)
        }
        setLibrary(reordered)
        savePins()
        save(reason: "unpin")
    }

    nonisolated func pinRecord(for id: UUID) -> SourcePinRecord? {
        pinRecords[id]
    }

    // MARK: Pin Persistence

    /// Before a pin changes: a pin set while the saved ones are unread would replace them all.
    private func requirePins() throws {
        ensureLoaded()
        guard loadState.withLock({ $0.pinsRead }) else {
            startReading()
            throw ImportError.libraryUnreadable
        }
    }

    private func savePins() {
        // Unread pins are still in the file.
        guard loadState.withLock({ $0.pinsRead }) else { return }
        do {
            try JSONEncoder().encode(pinRecords).write(to: pinsFileURL, options: .atomic)
        } catch {
            AppLogger.error("Book source pins could not be saved", error: error, context: [
                "count": pinRecords.count,
            ])
        }
    }

    /// `sources` with the 置頂 ones first and the 置底 ones last, each group newest pin first, as
    /// pinning leaves them. A list from a sync or a backup knows nothing of this device's pins.
    private func arrangedByPins(_ sources: [BookSource], pins: [UUID: SourcePinRecord]? = nil) -> [BookSource] {
        let records = pins ?? pinRecords
        guard !records.isEmpty else { return sources }
        func pinned(_ position: SourcePinPosition) -> [BookSource] {
            sources.enumerated()
                .compactMap { offset, source in
                    records[source.id].flatMap { $0.position == position ? (offset, source, $0.pinnedAt) : nil }
                }
                .sorted { ($1.2, $0.0) < ($0.2, $1.0) }
                .map(\.1)
        }
        return pinned(.top) + sources.filter { records[$0.id] == nil } + pinned(.bottom)
    }

    /// After the pins were read later than the library: a source added meanwhile went to an end
    /// of the list the pinned ones hold.
    private func gatherPinned() {
        objectWillChange.send()
        let current = sources
        let gathered = arrangedByPins(current)
        guard gathered.map(\.id) != current.map(\.id) else { return }
        setLibrary(gathered)
        save(reason: "pinsRead")
    }

    /// `records` with each pin under the id its source has in `held`: a sync or a restore may
    /// have kept a source of `library` under another copy's id (`dedupedByURL`).
    ///
    /// Also where the id a source had is now another's, when the source got one made from it: two
    /// devices that left a shared id to different sources agree on one of them, and on the other
    /// device the pin would pass to the source that has the id now.
    private static func pins(
        _ records: [UUID: SourcePinRecord], movedFrom library: [BookSource], arriving: [BookSource], to held: [BookSource]
    ) -> [UUID: SourcePinRecord] {
        guard !records.isEmpty else { return records }
        let heldIDs = Set(held.map(\.id))
        let here = Set(library.map(\.id))
        // A source that only arrived: its pin is waiting for it, the library having been lost.
        let pinned = library.filter { records[$0.id] != nil }
            + arriving.filter { records[$0.id] != nil && !here.contains($0.id) && !heldIDs.contains($0.id) }
        let pinnedURLs = Set(pinned.map(\.bookSourceUrl)).subtracting([""])
        var idByURL: [String: UUID] = [:]
        for source in held where pinnedURLs.contains(source.bookSourceUrl) { idByURL[source.bookSourceUrl] = source.id }
        let moves = pinned.compactMap { source -> (from: UUID, to: UUID)? in
            guard let id = idByURL[source.bookSourceUrl], id != source.id,
                  !heldIDs.contains(source.id) || isMade(id, from: source) else { return nil }
            return (source.id, id)
        }
        var moved = records
        for move in moves { moved[move.from] = nil }
        for move in moves where moved[move.to] == nil { moved[move.to] = records[move.from] }
        return moved
    }

    private func movePins(from replaced: [BookSource], arriving: [BookSource]) {
        let moved = Self.pins(pinRecords, movedFrom: replaced, arriving: arriving, to: library)
        guard moved != pinRecords else { return }
        updatePins { $0 = moved }
        savePins()
    }

    // MARK: Ids that went

    /// The id each source that went from the library had, and the id its URL's source has now.
    /// A sync keeps one copy of a URL (`dedupedByURL`), and the shelf's books here, and those
    /// another device still sends, name the source by the other copy's id. Kept in a file: such
    /// a book can arrive after a relaunch.
    private nonisolated let movedIDs = OSAllocatedUnfairLock<[UUID: UUID]>(initialState: [:])

    private nonisolated var movedIDsFileURL: URL {
        pinsFileURL.deletingLastPathComponent().appendingPathComponent("book_source_moved_ids.json")
    }

    /// Notes the ids of a merge that had nothing to change here. Not once the library has changed
    /// since `expectedMutationRevision`: where the merge kept another device's copy of a URL and
    /// this library still has its own, the move noted would be the other way round, and the
    /// shelf's merge would send the books to the id about to go.
    func noteMovedIDs(of merged: [BookSource], expectedMutationRevision: Int) {
        guard expectedMutationRevision == mutationRevision else { return }
        noteMovedIDs(of: merged)
    }

    /// Notes the sources of `merged` whose id is not in the library while their URL is, under
    /// another id.
    private func noteMovedIDs(of merged: [BookSource]) {
        let live = snapshot.withLock { $0.positions } ?? Self.positions(of: library)
        let gone = merged.filter { live[$0.id] == nil && !$0.bookSourceUrl.isEmpty }
        guard !gone.isEmpty else { return }
        let goneURLs = Set(gone.map(\.bookSourceUrl))
        let idByURL = Dictionary(library.filter { goneURLs.contains($0.bookSourceUrl) }.map { ($0.bookSourceUrl, $0.id) },
                                 uniquingKeysWith: { first, _ in first })
        let isChanged = movedIDs.withLock { moved in
            let before = moved
            for source in gone {
                if let id = idByURL[source.bookSourceUrl] { moved[source.id] = id }
            }
            return moved != before
        }
        // Unread, they are still in the file; what was noted here is saved once it is read.
        if isChanged, loadState.withLock({ $0.pinsRead }) { saveMovedIDs() }
    }

    private nonisolated func saveMovedIDs() {
        let moved = movedIDs.withLock { $0 }
        do {
            try JSONEncoder().encode(moved).write(to: movedIDsFileURL, options: .atomic)
        } catch {
            AppLogger.error("Book source moved ids could not be saved", error: error, context: ["count": moved.count])
        }
    }

    /// False when the file is there and cannot be read yet.
    private nonisolated func readMovedIDsFile() -> Bool {
        let read = StoredFile<[UUID: UUID]>.load(movedIDsFileURL, named: "Book source moved ids") {
            try JSONDecoder().decode([UUID: UUID].self, from: $0)
        }
        switch read {
        case .unreadable: return false
        case .read(let saved):
            // What was noted before this read is newer.
            let hasNew = movedIDs.withLock { moved in
                let noted = moved
                moved = saved.merging(noted) { _, new in new }
                return !noted.isEmpty
            }
            if hasNew { saveMovedIDs() }
        case .missing, .undecodable:
            if !movedIDs.withLock({ $0.isEmpty }) { saveMovedIDs() }
        }
        return true
    }

    /// The id the source that had `id` has now: `id` itself while a source here has it, or when
    /// none is known to have taken its place.
    nonisolated func currentID(for id: UUID) -> UUID {
        let moved = movedIDs.withLock { $0 }
        guard moved[id] != nil else { return id }
        var current = id
        var passed: Set<UUID> = []
        while source(id: current) == nil {
            guard passed.insert(current).inserted, let next = moved[current] else { return id }
            current = next
        }
        return current
    }

    /// Drops pins whose source no longer exists, once a sync or a restore has replaced the
    /// library. Not when the files are read: a library whose file was missing or did not decode
    /// gets its sources back from the next sync, under the same ids, and their pins with them.
    /// Until then a pin without a source is looked up by nothing.
    private func prunePins() {
        guard loadState.withLock({ $0.applied && $0.pinsRead && !$0.contentsWereLost }) else { return }
        let liveIDs = Set(sources.map(\.id))
        let staleIDs = pinRecords.keys.filter { !liveIDs.contains($0) }
        guard !staleIDs.isEmpty else { return }
        updatePins { records in
            for id in staleIDs {
                records.removeValue(forKey: id)
            }
        }
        savePins()
    }

    /// Records the health checker's measured response time (ms), using Legado's persisted
    /// values: elapsed on success, timeout+elapsed on failure. Deliberately does NOT advance
    /// `lastUpdateTime`: an automated measurement
    /// shouldn't win the sync merge (same contract as `setEnabled`).
    func setRespondTime(id: UUID, ms: Int64) {
        setRespondTimes([id: ms])
    }

    /// Bulk form used by the health checker, which finishes one source at a time but
    /// has no reason to persist between them.
    ///
    /// The per-source form was quadratic in the worst case that matters: validating
    /// a 3000-source pack ran a linear `firstIndex` scan, re-encoded and rewrote the
    /// **entire** source file, and republished the whole `@Published` array — three
    /// thousand times. One pass, one save.
    func setRespondTimes(_ times: [UUID: Int64]) {
        recordCheckResults(respondTimes: times, marks: [:])
    }

    /// The results of the sources a 書源驗證 has finished so far: respond times, and the groups
    /// and `// Error:` comment Legado writes onto a checked source (`BookSourceCheckMarks`).
    /// One change and one save, with no `lastUpdateTime` bump, like `setRespondTimes`.
    func recordCheckResults(respondTimes: [UUID: Int64], marks: [UUID: BookSourceCheckMarks]) {
        guard !respondTimes.isEmpty || !marks.isEmpty else { return }
        var updated = sources
        let timed = Self.applyRespondTimes(respondTimes, to: &updated)
        let marked = Self.applyCheckMarks(marks, to: &updated)
        guard timed || marked else { return }
        setLibrary(updated)
        save(reason: "checkResults")
    }

    private static func applyCheckMarks(
        _ marks: [UUID: BookSourceCheckMarks],
        to sources: inout [BookSource]
    ) -> Bool {
        guard !marks.isEmpty else { return false }
        var changed = false
        for idx in sources.indices {
            guard let mark = marks[sources[idx].id] else { continue }
            if sources[idx].applyCheckMarks(mark) { changed = true }
        }
        return changed
    }

    private static func applyRespondTimes(_ times: [UUID: Int64], to sources: inout [BookSource]) -> Bool {
        guard !times.isEmpty else { return false }
        var changed = false
        for idx in sources.indices {
            guard let ms = times[sources[idx].id], sources[idx].respondTime != ms else {
                continue
            }
            sources[idx].respondTime = ms
            changed = true
        }
        return changed
    }

    /// Sets a source's enabled flag to an explicit value (no-op if already set). Used by the
    /// health checker to disable bad/slow sources without risk of accidentally re-enabling.
    /// Deliberately does NOT advance `lastUpdateTime`: an automated, possibly-transient disable
    /// shouldn't win the sync merge and propagate to other devices (unlike a user toggle above).
    func setEnabled(id: UUID, enabled: Bool) {
        setEnabled(ids: [id], enabled: enabled)
    }

    /// Bulk form of the above, for the health checker's post-run 停用 policy. Same
    /// contract — no `lastUpdateTime` bump — but one save instead of one per source,
    /// which matters when a run disables hundreds of sources out of a large pack.
    func setEnabled(ids: Set<UUID>, enabled: Bool) {
        guard !ids.isEmpty else { return }
        var updated = sources
        guard Self.applyEnabled(enabled, to: ids, in: &updated) else { return }
        setLibrary(updated)
        save(reason: "setEnabled")
    }

    /// The automated form: no `lastUpdateTime` bump (see `setEnabled(id:enabled:)`).
    private static func applyEnabled(_ enabled: Bool, to ids: Set<UUID>, in sources: inout [BookSource]) -> Bool {
        guard !ids.isEmpty else { return false }
        var changed = false
        for idx in sources.indices
        where ids.contains(sources[idx].id) && sources[idx].enabled != enabled {
            sources[idx].enabled = enabled
            changed = true
        }
        return changed
    }

    /// Everything a finished 書源驗證 run writes back — the measured respond times, the 停用
    /// of bad or slow sources, the 刪除 of bad ones — as one change and one save. Called one
    /// after another, `setRespondTimes`, `setEnabled` and `delete` were three saves, and
    /// coalescing did not fold them into one: the persist queue picks the first snapshot up at
    /// once, so the later saves queued another whole-library write (≈290 MB of JSON at 50,000
    /// sources) of their own.
    ///
    /// Same contracts as those three: no `lastUpdateTime` bump, and a source in both sets is
    /// deleted. Returns how many sources were deleted.
    @discardableResult
    func applyCheckOutcome(
        respondTimes: [UUID: Int64],
        marks: [UUID: BookSourceCheckMarks] = [:],
        disable: Set<UUID>,
        delete: Set<UUID>
    ) -> Int {
        var updated = sources
        let timed = Self.applyRespondTimes(respondTimes, to: &updated)
        let marked = Self.applyCheckMarks(marks, to: &updated)
        let disabled = Self.applyEnabled(false, to: disable.subtracting(delete), in: &updated)
        let removedCount = delete.isEmpty ? 0 : Self.remove(delete, from: &updated)
        guard timed || marked || disabled || removedCount > 0 else { return 0 }
        setLibrary(updated)
        if removedCount > 0 {
            dropPins(of: delete)
        }
        save(reason: "checkOutcome")
        return removedCount
    }

    /// Bulk enable/disable driven by the user (全部啟用／停用, 啟用選中, and the group menu).
    /// Advances `lastUpdateTime` exactly like `toggle(id:)` — a deliberate user action has to
    /// win the iCloud sync merge — and saves once instead of once per source, which is what
    /// separates it from the health checker's `setEnabled(id:enabled:)`.
    func setEnabledByUser(ids: Set<UUID>, enabled: Bool) {
        guard !ids.isEmpty else { return }
        let now = Self.currentMillis()
        var updated = sources
        var changed = false
        for idx in updated.indices
        where ids.contains(updated[idx].id) && updated[idx].enabled != enabled {
            updated[idx].enabled = enabled
            updated[idx].lastUpdateTime = now
            changed = true
        }
        guard changed else { return }
        setLibrary(updated)
        save(reason: "enabledByUser")
    }

    /// Swaps one group for another in each source's `bookSourceGroup`, keeping the source's
    /// other groups — 重命名分組, 合併到其他分組, 移動到分組, 加入分組 and 移出分組 all write
    /// through here. The field holds several groups (`BookSourceCheckMarks.groups(in:)`) and a
    /// 書源驗證 adds its own (搜索失效, …), so writing the whole field would drop them. This is
    /// Legado's `upGroup` (and, with an empty side, its `addGroup` / `removeGroup`).
    ///
    /// - Parameters:
    ///   - old: The group the sources leave. Empty leaves nothing — the built-in 默認分組,
    ///     whose members have no group, or a source that is only joining one.
    ///   - new: The group they join, split like the field, so typing 「甲,乙」 joins both.
    ///     Empty joins nothing, which returns a source with no other group to 默認分組.
    ///
    /// Group membership is source content, so this advances the sync clock — otherwise the
    /// last-write-wins merge would resurrect the old group name from another device.
    func replaceGroup(_ old: String, with new: String, ids: Set<UUID>) {
        let old = old.trimmingCharacters(in: .whitespacesAndNewlines)
        changeGroups(joining: new, ids: ids, reason: "replaceGroup") { _ in old }
    }

    /// 移動到分組 for 來源配置管理's 選取 selection, which names no group to leave. Each leaves
    /// its only group for `new`; one in several joins `new` and keeps them, since none of them
    /// is the one to leave. The groups a 書源驗證 adds (搜索失效, …) are neither counted nor
    /// left. An empty `new` only leaves.
    func moveToGroup(_ new: String, ids: Set<UUID>) {
        changeGroups(joining: new, ids: ids, reason: "moveToGroup") { $0.onlyGroup ?? "" }
    }

    private func changeGroups(joining new: String, ids: Set<UUID>, reason: String,
                              leaving: (BookSource) -> String) {
        guard !ids.isEmpty else { return }
        let joining = BookSourceCheckMarks.groups(in: new)
        let now = Self.currentMillis()
        var updated = sources
        var changed = false
        for idx in updated.indices where ids.contains(updated[idx].id) {
            guard updated[idx].replaceGroup(leaving(updated[idx]), with: joining) else { continue }
            updated[idx].lastUpdateTime = now
            changed = true
        }
        guard changed else { return }
        setLibrary(updated)
        save(reason: reason)
    }

    /// Every distinct group with how many sources it holds, in first-appearance order — the
    /// destinations 移動到分組 / 合併到其他分組 offer. A source counts once in each of its
    /// groups (`BookSourceCheckMarks.groups(in:)`), so 「玄幻,搜索失效」 adds to both.
    ///
    /// Call this when a picker opens, never per row: it is a full pass over `sources` with a
    /// split per entry, and the group menus used to run one such pass each (see the note in
    /// `BookSourceRowViews.swift`).
    ///
    /// - Parameter excluded: Groups to leave out — the one the sources are moving away from,
    ///   or every group a source joining another already holds.
    nonisolated func groupCounts(excluding excluded: Set<String> = []) -> [(name: String, count: Int)] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for source in sources where !source.bookSourceGroup.isEmpty {
            let names = BookSourceCheckMarks.groups(in: source.bookSourceGroup)
            for (position, name) in names.enumerated()
            where !excluded.contains(name) && !names[..<position].contains(name) {
                if counts[name] == nil { order.append(name) }
                counts[name, default: 0] += 1
            }
        }
        return order.map { (name: $0, count: counts[$0] ?? 0) }
    }

    nonisolated var enabledSources: [BookSource] {
        sources.filter { $0.enabled }
    }

    /// 按域名分組 (Legado's menu action): rewrites every source's `bookSourceGroup`
    /// to the host of its `bookSourceUrl`, so imported packs sort themselves by site.
    /// Group membership is source content, so this advances the sync clock (same
    /// contract as `setGroup`). Returns how many sources changed group.
    @discardableResult
    func groupByDomain() -> Int {
        let now = Self.currentMillis()
        var updated = sources
        var changed = 0
        for idx in updated.indices {
            let domain = Self.domain(of: updated[idx].bookSourceUrl)
            guard updated[idx].bookSourceGroup != domain else { continue }
            updated[idx].bookSourceGroup = domain
            updated[idx].lastUpdateTime = now
            changed += 1
        }
        if changed > 0 {
            setLibrary(updated)
            save(reason: "groupByDomain")
        }
        return changed
    }

    /// The domain used by 按域名分組: the URL host when one exists; for non-URL rules
    /// (`@js:`, relative paths, …) the authority-ish segment after `://`; otherwise
    /// 無域名 (Legado's 无域名 fallback for URLs without a scheme).
    nonisolated static func domain(of url: String) -> String {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let host = URLComponents(string: trimmed)?.host, !host.isEmpty {
            return host
        }
        if let schemeRange = trimmed.range(of: "://") {
            let afterScheme = trimmed[schemeRange.upperBound...]
            if let slash = afterScheme.firstIndex(of: "/") {
                return String(afterScheme[..<slash])
            }
            if let colon = afterScheme.firstIndex(of: ":") {
                return String(afterScheme[..<colon])
            }
            return String(afterScheme)
        }
        return "無域名"
    }

    // MARK: Import (Legado Compatible)

    /// Import from raw Data, using the file extension to choose the right parser.
    @discardableResult
    func importFromData(_ data: Data, fileExtension ext: String) throws -> Int {
        try importSources(parseForImport(data: data, fileExtension: ext))
    }

    @discardableResult
    func importFromJSON(_ json: String) throws -> Int {
        try importSources(parseForImport(json: json))
    }

    /// The largest import read. A Legado source is 3–6 KB, so this holds about 100,000 of
    /// them; a larger file is not a source file, and turning one into text aborted the app
    /// (Crashlytics 4a7e76ac: a 2.4 GB file).
    nonisolated static let maxImportBytes = 512 * 1024 * 1024

    /// An import file's bytes, refusing a file over `maxImportBytes` before reading any of
    /// it. Foundation reads File Provider and iCloud Drive files in full even when asked
    /// to map them, so the size has to be checked first.
    nonisolated static func importData(contentsOf url: URL) throws -> Data {
        // A file system that reports no size is read; `parseForImport` checks the bytes.
        if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > maxImportBytes {
            throw ImportError.tooLarge(size)
        }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    /// Parses without writing anything, so the import confirmation list can show what a file
    /// holds before the user commits to it. The importers above are this plus a merge — there
    /// is no second decoder for the preview.
    nonisolated func parseForImport(data: Data, fileExtension ext: String) throws -> [BookSource] {
        guard data.count <= Self.maxImportBytes else { throw ImportError.tooLarge(data.count) }
        let lower = ext.lowercased()
        switch lower {
        case "yds":
            return try parseYDS(data)
        case "mrs":
            throw ImportError.encryptedFormat(lower.uppercased())
        default:
            // .txt, .json, or unknown → try as Legado JSON, which is UTF-8 as Legado reads it.
            guard let text = String(data: data, encoding: .utf8) else {
                throw ImportError.notUTF8
            }
            return try parseForImport(json: text)
        }
    }

    nonisolated func parseForImport(json: String) throws -> [BookSource] {
        guard let data = json.data(using: .utf8) else {
            throw ImportError.invalidData
        }
        if let imported = Self.parseSources(json) {
            return imported
        }
        // Produce useful diagnostic messages
        let decoder = JSONDecoder()
        let detail: String
        do {
            _ = try decoder.decode([BookSource].self, from: data)
            detail = ""
        } catch let DecodingError.typeMismatch(type, ctx) {
            detail = "Type mismatch: expected \(type), path: \(ctx.codingPath.map(\.stringValue).joined(separator: "."))"
        } catch let DecodingError.keyNotFound(key, ctx) {
            detail = "Missing key: \(key.stringValue), path: \(ctx.codingPath.map(\.stringValue).joined(separator: "."))"
        } catch let DecodingError.dataCorrupted(ctx) {
            detail = "Data corrupted: \(ctx.debugDescription)"
        } catch {
            detail = error.localizedDescription
        }
        throw ImportError.parseErrorDetail(detail)
    }

    /// Parses Legado book-source JSON (single `{}`, array `[]`, or `{"bookSources":[...]}`
    /// backup format) WITHOUT touching the store. Returns nil when nothing decodes.
    /// Single parse path shared by 本地導入 / 粘貼源 / deep links — importers should
    /// never re-implement their own decoder.
    nonisolated static func parseSources(_ json: String) -> [BookSource]? {
        guard let data = json.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        // Three accepted shapes, tried in order. Each failure is kept so that, when none of
        // them fits, the log names the reason for the shape the text actually has.
        let arrayError: Error
        do {
            return try decoder.decode([BookSource].self, from: data)
        } catch {
            arrayError = error
        }
        let singleError: Error
        do {
            return [try decoder.decode(BookSource.self, from: data)]
        } catch {
            singleError = error
        }
        var backupError: Error?
        do {
            if let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let raw = dict["bookSources"] {
                let subData = try JSONSerialization.data(withJSONObject: raw)
                return try decoder.decode([BookSource].self, from: subData)
            }
        } catch {
            backupError = error
        }
        let head = json.drop { $0.isWhitespace }.prefix(1)
        let error = head == "[" ? arrayError : (backupError ?? singleError)
        AppLogger.parse("Text is not book-source JSON", error: error, context: [
            "bytes": data.count,
            "head": String(json.drop { $0.isWhitespace }.prefix(80)),
        ], level: .warning)
        return nil
    }

    // MARK: Private: Merge Book Sources

    /// Imports the rows the user ticked in the confirmation list. Shares the single merge
    /// implementation below with every other import route; the only difference is the
    /// `options` that decide what an overwrite keeps from the local copy.
    @discardableResult
    func importSelected(
        _ sources: [BookSource],
        options: BookSourceImportOptions,
        route: BookSourceImportRoute
    ) throws -> Int {
        try importSources(sources, options: options, route: route)
    }

    /// `lastUpdateTime` per `bookSourceUrl`, for building an import confirmation list's
    /// 新增/更新/已有 states. Built as one map because the alternative — a lookup per
    /// incoming source — is the quadratic scan that made importing a pack crawl.
    nonisolated func existingUpdateClocks() -> [String: Int64] {
        var clocks: [String: Int64] = .init(minimumCapacity: sources.count)
        for source in sources where !source.bookSourceUrl.isEmpty {
            // Keep the newest when the library somehow holds the same URL twice, so a
            // duplicate can never make an incoming source look newer than it is.
            if let existing = clocks[source.bookSourceUrl] {
                clocks[source.bookSourceUrl] = max(existing, source.lastUpdateTime)
            } else {
                clocks[source.bookSourceUrl] = source.lastUpdateTime
            }
        }
        return clocks
    }

    @discardableResult
    private func importSources(
        _ imported: [BookSource],
        options: BookSourceImportOptions = .direct,
        route: BookSourceImportRoute = .direct
    ) throws -> Int {
        guard !imported.isEmpty else { throw ImportError.parseError }
        try requireLibrary()
        // iCloud/Firestore sync merges book sources last-write-wins, using `lastUpdateTime` as
        // the per-item clock (ties/older-remote win). A source's author-declared `lastUpdateTime`
        // is baked into the JSON — it is NOT a "modified locally now" time — so a freshly imported
        // version whose `lastUpdateTime` happens to be ≤ the cloud copy's would be silently
        // resurrected to the OLD version on the next sync (reported: import a new 大灰狼 source, it
        // reverts after one read). Stamp the import moment onto `lastUpdateTime` so the deliberate
        // local import wins the merge. Only bump when content actually changed, so re-importing an
        // identical list doesn't churn the sync. `lastUpdateTime` is otherwise only a sync clock /
        // cache key / display value — nothing compares it against a remote source to gate updates.
        let nowMillis = Self.currentMillis()
        // Work on a local array and index the existing sources by URL first: the per-source
        // `firstIndex(where:)` scan made importing a pack quadratic (a 3000-source pack over
        // 3000 existing sources spent ~86 ms just re-scanning), and mutating `sources`
        // in the loop republished the whole `@Published` array once per imported source.
        var merged = sources
        var indexByURL: [String: Int] = .init(minimumCapacity: merged.count)
        for (index, source) in merged.enumerated() where !source.bookSourceUrl.isEmpty {
            if indexByURL[source.bookSourceUrl] == nil { indexByURL[source.bookSourceUrl] = index }
        }
        // Genuinely new sources are collected and inserted in one go. Inserting them one at a
        // time would shift every index behind the 置底 group per source — quadratic again.
        var additions: [BookSource] = []
        var additionIndexByURL: [String: Int] = [:]
        // Our own export writes each source's id, so a pack can bring one that a source under
        // another URL already has: exported, its URL edited here, then imported again; or copied
        // inside the pack by hand. The source already here keeps it (FB-400).
        var takenIDs = Set(merged.map(\.id))
        // What the import changed in sources the library already had: how many, and which
        // fields — their names only, read from the first few (`changedFieldSampleLimit`).
        var changedCount = 0
        var changedFields = Set<String>()
        for src in imported {
            let localIndex = src.bookSourceUrl.isEmpty ? nil : indexByURL[src.bookSourceUrl]
            // Apply the import options once, here, for both the overwrite and the insert
            // path: the keep-switches need the local copy (absent for a genuine addition),
            // while 匯入到分組 applies to every selected source either way. Doing it before
            // the content comparison below means keeping the local name/group doesn't
            // register as a change and needlessly bump the sync clock.
            var candidate = options.merged(
                incoming: src,
                local: localIndex.map { merged[$0] }
            )
            if let idx = localIndex {
                candidate.id = merged[idx].id
                if candidate.hasSameContent(as: merged[idx]) {
                    candidate.lastUpdateTime = merged[idx].lastUpdateTime
                } else {
                    candidate.lastUpdateTime = nowMillis
                    if changedCount < Self.changedFieldSampleLimit {
                        changedFields.formUnion(candidate.differingKeyPaths(from: merged[idx]))
                    }
                    changedCount += 1
                }
                merged[idx] = candidate
            } else if !candidate.bookSourceUrl.isEmpty,
                      let idx = additionIndexByURL[candidate.bookSourceUrl] {
                // The same URL twice inside one imported pack: the later entry wins, exactly
                // as it did when each addition was written into `sources` immediately.
                candidate.id = additions[idx].id
                candidate.lastUpdateTime = nowMillis
                additions[idx] = candidate
            } else {
                candidate.lastUpdateTime = nowMillis
                if !candidate.bookSourceUrl.isEmpty {
                    additionIndexByURL[candidate.bookSourceUrl] = additions.count
                }
                if !takenIDs.insert(candidate.id).inserted {
                    candidate.id = Self.unusedID(for: candidate, taken: takenIDs)
                    takenIDs.insert(candidate.id)
                }
                additions.append(candidate)
            }
        }
        // Nothing added and nothing changed: the library is what it was, so there is nothing
        // to publish or write. The write is the whole library, and confirming a pack the
        // library already holds used to cost one every time.
        guard changedCount > 0 || !additions.isEmpty else { return imported.count }
        // Which route wrote, and which fields of existing sources it changed — never their
        // values. Build 3.0.2 (151) logged a library rewrite under `import` within 1.5 s of
        // five returns to the foreground in a row, each a different size, each uploaded by
        // the next sync (triage organizer_5d3dffd3…), and nothing in the log said which of
        // the import screens had confirmed it or what differed from the stored copy.
        let fields = changedFields.sorted()
        let line = "⟐ import route=\(route.rawValue) incoming=\(imported.count) added=\(additions.count)"
            + " changed=\(changedCount) fields=\(fields.prefix(Self.changedFieldLogLimit).joined(separator: ","))"
            + (fields.count > Self.changedFieldLogLimit ? ",+\(fields.count - Self.changedFieldLogLimit)" : "")
        AppLogger.cache(line, level: .notice)
        CrashContext.breadcrumb(line)
        if !additions.isEmpty {
            // New imports append at the tail — but above the whole 置底 group,
            // so the pin markers keep matching the tail region.
            let insertionIndex = merged.firstIndex(
                where: { pinRecords[$0.id]?.position == .bottom }) ?? merged.count
            merged.insert(contentsOf: additions, at: insertionIndex)
        }
        setLibrary(merged)
        save(reason: "import.\(route.rawValue)")
        return imported.count
    }

    /// How many changed sources an import reads field names from: enough to name what a
    /// pack update touches without a second pass over a pack of thousands.
    private nonisolated static let changedFieldSampleLimit = 20
    /// How many field names one import's breadcrumb carries.
    private nonisolated static let changedFieldLogLimit = 12

    /// Current wall-clock time in milliseconds — the unit `BookSource.lastUpdateTime` (and the
    /// iCloud/Firestore sync last-write-wins merge clock) is expressed in.
    private nonisolated static func currentMillis() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    /// Collapses sources sharing a `bookSourceUrl` to one newest entry. Legado source JSON carries
    /// no stable `id`, so each device decodes an imported source under a fresh random UUID; the
    /// iCloud merge keys on that UUID and can't tell two devices' copies of the *same* source apart,
    /// letting the cloud's older copy resurface — read by the user as a version revert / duplicate.
    /// `bookSourceUrl` is the real identity (importSources already dedupes on it), so normalize
    /// merged- and loaded-in source lists the same way, keeping the most recently updated copy.
    ///
    /// Which copy is kept depends on the copies alone, never on their order: on the same
    /// `lastUpdateTime` the smaller `id` (as the string the sync keys on) wins. Every device
    /// runs this on what the iCloud merge brings, and the merge lists that device's own copies
    /// first, so a tie left to position kept each device's own copy; the next sync read the
    /// other device's copy — the one that device kept — as deleted here and tombstoned it.
    /// Two devices with the same pack on the same clock emptied each other's libraries by their
    /// third sync. The tie is real: imports before 2026-07-16 kept the pack's own clock, the same
    /// on every device that imported it, and an unchanged re-import keeps the clock it has.
    ///
    /// Which id it is kept under is decided apart from that: where its id was made from another
    /// copy's (`withUniqueIDs`), that other id. Two devices that held the same two sources under
    /// one id, in the other order, each left that id to another source; the sync then brings both
    /// ids for one URL, and by the clock or the smaller id the first could go from both devices,
    /// with the books on the shelf and the pin under it (FB-400). The sync uploads the copy put
    /// together here (`resolveMerge(keptIsUploaded:)`).
    nonisolated static func dedupedByURL(_ input: [BookSource]) -> [BookSource] {
        var indexByURL: [String: Int] = .init(minimumCapacity: input.count)
        // The copies of each URL that has several, in no matter what order.
        var copiesByURL: [String: [BookSource]] = [:]
        var result: [BookSource] = []
        result.reserveCapacity(input.count)
        for source in input {
            let key = source.bookSourceUrl
            guard !key.isEmpty else {
                result.append(source)   // no URL to key on — keep as-is
                continue
            }
            if let idx = indexByURL[key] {
                let kept = result[idx]
                copiesByURL[key, default: [kept]].append(source)
                if source.lastUpdateTime > kept.lastUpdateTime
                    || (source.lastUpdateTime == kept.lastUpdateTime && source.id.uuidString < kept.id.uuidString) {
                    result[idx] = source   // keep the winning copy in the earlier slot
                }
            } else {
                indexByURL[key] = result.count
                result.append(source)
            }
        }
        for (url, copies) in copiesByURL {
            guard let idx = indexByURL[url] else { continue }
            // More than once: an id can be made from a made one.
            while let original = copies.first(where: { isMade(result[idx].id, from: $0) }) {
                if original.lastUpdateTime == result[idx].lastUpdateTime {
                    result[idx] = original
                } else {
                    result[idx].id = original.id
                }
            }
        }
        return result
    }

    /// A list of sources as the store holds it, whatever it came from: one copy of each URL
    /// (`dedupedByURL`), each under an id of its own (`withUniqueIDs`).
    nonisolated static func normalized(_ input: [BookSource]) -> [BookSource] {
        withUniqueIDs(dedupedByURL(input))
    }

    /// Gives a source that shares its `id` with one before it an id of its own. No source is
    /// removed.
    ///
    /// Two sources under two URLs could end up with one id (see `importSources`), and
    /// `dedupedByURL` keys on the URL only. The search that a work's page starts by itself then
    /// trapped on the second of them (FB-400), and the iCloud merge, which keys on the id, kept
    /// one of the two and dropped the other.
    ///
    /// The first in the list keeps the id: it is the one `source(id:)` has been answering with, so
    /// every book on the shelf, pin and cache under that id goes on meaning the same source. The
    /// other's new id comes from its old id and its URL, so each launch, and each device that
    /// holds the same two, gives it the same one.
    nonisolated static func withUniqueIDs(_ input: [BookSource]) -> [BookSource] {
        var takenIDs = Set(input.map(\.id))
        guard takenIDs.count < input.count else { return input }
        let repeats = input.count - takenIDs.count
        var seenIDs = Set<UUID>(minimumCapacity: input.count)
        var result = input
        for index in result.indices where !seenIDs.insert(result[index].id).inserted {
            let id = unusedID(for: result[index], taken: takenIDs)
            takenIDs.insert(id)
            seenIDs.insert(id)
            result[index].id = id
        }
        AppLogger.cache("⟐ book sources: \(repeats) shared an id with another source and got their own", level: .notice)
        return result
    }

    /// The id a source gets when its own is another's: from its id and its URL, never random (see
    /// `withUniqueIDs`), the first one not in `taken`.
    private nonisolated static func unusedID(for source: BookSource, taken: Set<UUID>) -> UUID {
        var attempt = 0
        while true {
            let id = madeID(for: source, attempt: attempt)
            if !taken.contains(id) { return id }
            attempt += 1
        }
    }

    private nonisolated static func madeID(for source: BookSource, attempt: Int) -> UUID {
        madeID(seed: madeIDSeed(for: source), attempt: attempt)
    }

    private nonisolated static func madeIDSeed(for source: BookSource) -> SHA256 {
        var hasher = SHA256()
        hasher.update(data: Data("bookSource/\(source.id.uuidString)/\(source.bookSourceUrl)/".utf8))
        return hasher
    }

    private nonisolated static func madeID(seed: SHA256, attempt: Int) -> UUID {
        var hasher = seed
        hasher.update(data: Data("\(attempt)".utf8))
        let digest = Array(hasher.finalize())
        return UUID(uuid: (digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
                           digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]))
    }

    /// Whether `id` is one `withUniqueIDs` or an import makes for `source`.
    ///
    /// Any attempt, not the first alone: a source under the first made id whose URL is then edited
    /// keeps that id, and the next import of the URL it had gets the second. Each attempt takes
    /// one more such source, made from the same id and URL and edited away since.
    private nonisolated static func isMade(_ id: UUID, from source: BookSource) -> Bool {
        guard id != source.id else { return false }
        let seed = madeIDSeed(for: source)
        return (0..<madeIDAttempts).contains { madeID(seed: seed, attempt: $0) == id }
    }

    private nonisolated static let madeIDAttempts = 16

    // MARK: YDS (.yds) Format Parsing

    /// .yds is a JSON dictionary keyed by source display name.
    /// Each value uses different field names from Legado; convert to BookSource.
    private nonisolated func parseYDS(_ data: Data) throws -> [BookSource] {
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: data)
        } catch {
            AppLogger.parse(".yds file is not JSON", error: error, context: ["bytes": data.count], level: .warning)
            throw ImportError.invalidData
        }
        guard let root = parsed as? [String: Any] else {
            AppLogger.parse(".yds root is not a dictionary", context: [
                "type": String(describing: type(of: parsed)),
            ], level: .warning)
            throw ImportError.invalidData
        }
        var results: [BookSource] = []
        for (_, value) in root {
            guard let obj = value as? [String: Any] else { continue }
            var bs = BookSource()
            bs.bookSourceName  = obj["siteName"] as? String ?? ""
            bs.bookSourceUrl   = obj["host"] as? String ?? ""
            bs.bookSourceType  = obj["siteType"] as? Int ?? 0
            bs.enabled         = obj["enable"] as? Bool ?? true
            bs.loginUrl        = obj["loginUrl"] as? String ?? ""

            let host = bs.bookSourceUrl

            // ── searchRule ──────────────────────────────
            if let sr = obj["searchRule"] as? [String: Any] {
                bs.searchUrl          = ydsResolveUrl(sr["requestUrl"], host: host)
                bs.ruleSearch.bookList  = sr["list"]      as? String ?? ""
                bs.ruleSearch.name      = sr["title"]     as? String ?? ""
                bs.ruleSearch.author    = sr["author"]    as? String ?? ""
                bs.ruleSearch.coverUrl  = sr["cover"]     as? String ?? ""
                bs.ruleSearch.kind      = sr["tags"]      as? String ?? ""
                bs.ruleSearch.intro     = sr["desc"]      as? String ?? ""
                bs.ruleSearch.bookUrl   = sr["detailUrl"] as? String ?? ""
            }

            // ── detailRule → ruleBookInfo ────────────────
            if let dr = obj["detailRule"] as? [String: Any] {
                bs.ruleBookInfo.initScript = dr["requestUrl"] as? String ?? ""
                // detailRule.url is the identifier extracted from detail response
                // chapterRule.requestUrl then builds the actual TOC URL from that
                let chapterRequestUrl = (obj["chapterRule"] as? [String: Any])?["requestUrl"] as? String ?? ""
                if !chapterRequestUrl.isEmpty {
                    // Compose: extract detailRule.url, then pipe into chapterRule.requestUrl
                    let detailUrl = dr["url"] as? String ?? ""
                    bs.ruleBookInfo.tocUrl = ydsComposeTocUrl(detailUrl: detailUrl,
                                                               chapterRequestUrl: chapterRequestUrl)
                }
            }

            // ── chapterRule → ruleToc ────────────────────
            if let cr = obj["chapterRule"] as? [String: Any] {
                bs.ruleToc.chapterList = cr["list"]  as? String ?? ""
                bs.ruleToc.chapterName = cr["title"] as? String ?? ""
                bs.ruleToc.chapterUrl  = cr["url"]   as? String ?? ""
            }

            // ── contentRule → ruleContent ────────────────
            if let cont = obj["contentRule"] as? [String: Any] {
                bs.ruleContent.content = cont["content"] as? String ?? ""
                // contentRule.requestUrl: store as a init/preUpdate comment
                if let reqUrl = cont["requestUrl"] as? String, !reqUrl.isEmpty {
                    bs.ruleContent.webJs = reqUrl
                }
            }

            if !bs.bookSourceName.isEmpty || !bs.bookSourceUrl.isEmpty {
                results.append(bs)
            }
        }
        return results
    }

    /// Resolve a .yds `requestUrl` to the actual URL string used in Legado.
    /// The requestUrl is either:
    ///   - A JSON string like `{"url": "/path?$keyWord..."}` → combine with host
    ///   - A `@js:` expression → use as-is
    ///   - A plain URL → use as-is
    private nonisolated func ydsResolveUrl(_ raw: Any?, host: String) -> String {
        guard let raw else { return "" }
        let s: String
        if let str = raw as? String { s = str.trimmingCharacters(in: .whitespacesAndNewlines) }
        else { return "" }

        if s.hasPrefix("@js:") || s.hasPrefix("@JS:") { return s }

        // Try JSON object with "url" key
        if s.hasPrefix("{"), let dict = ydsJSONObject(s),
           let path = dict["url"] as? String {
            let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedPath.hasPrefix("http") { return trimmedPath }
            return host + trimmedPath
        }
        // Plain URL or template
        if s.hasPrefix("http") { return s }
        return host + s
    }

    /// A .yds URL field written as a `{"url": …}` object. One that does not parse is logged
    /// and then read as a plain path, as it always was.
    private nonisolated func ydsJSONObject(_ text: String) -> [String: Any]? {
        do {
            return try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        } catch {
            AppLogger.parse(".yds URL object is not JSON; read as a path", error: error, context: [
                "head": String(text.prefix(80)),
            ], level: .warning)
            return nil
        }
    }

    /// Compose a Legado `ruleBookInfo.tocUrl` from the .yds two-step chain:
    /// 1. `detailUrl` is a template/JSONPath applied to the detail response
    /// 2. `chapterRequestUrl` (@js:) builds the chapter list URL from that
    /// If detailUrl is empty, just return chapterRequestUrl directly.
    private nonisolated func ydsComposeTocUrl(detailUrl: String, chapterRequestUrl: String) -> String {
        let det = detailUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let chap = chapterRequestUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        // If the chapterRequestUrl is pure @js:, wrap both into a single @js: that:
        //   1. evaluates the detailUrl rule against `result` (the raw response)
        //   2. passes that to the chapterRequestUrl JS
        if det.isEmpty { return chap }
        if chap.hasPrefix("@js:") {
            let jsBody = String(chap.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
            return "@js:\n// step 1: extract detail intermediate value\nvar _result = result;\n// step 2: build chapter URL\n\(jsBody)"
        }
        return det.isEmpty ? chap : det
    }

    // MARK: Export

    nonisolated func exportToJSON() -> String {
        Self.exportJSON(sources)
    }

    nonisolated func exportToJSON(ids: [UUID]) -> String {
        // Set, not `Array.contains`: 匯出選中／匯出該分組 over a large pack was O(sources × ids).
        let wanted = Set(ids)
        let selected = sources.filter { wanted.contains($0.id) }
        return Self.exportJSON(selected)
    }

    /// The export text for `sources`, or `[]` with the reason logged when they do not encode.
    private nonisolated static func exportJSON(_ sources: [BookSource]) -> String {
        do {
            return String(decoding: try JSONEncoder().encode(sources), as: UTF8.self)
        } catch {
            AppLogger.error("Book source export did not encode", error: error, context: [
                "count": sources.count,
            ])
            return "[]"
        }
    }

    /// Puts what a sync merged in the file and in memory. False, changing neither, when the
    /// library changed since `expectedMutationRevision`; throws, changing neither, when the file
    /// cannot be written: memory ahead of what is recorded as synced would pass, on the next
    /// sync, for an edit made here, and go over a newer one from another device.
    func replaceSourcesFromSync(
        _ syncedSources: [BookSource],
        expectedMutationRevision: Int
    ) async throws -> Bool {
        try requireLibrary()
        guard expectedMutationRevision == mutationRevision else { return false }
        // Collapse any cross-device duplicates (same bookSourceUrl, different random id) the merge
        // couldn't unify, so an old cloud copy can't resurface next to a freshly imported one.
        let synced = SourcePerfTrace.span("sync.prepare.sources", "count=\(syncedSources.count)") {
            let held = Self.normalized(syncedSources)
            return arrangedByPins(held, pins: Self.pins(pinRecords, movedFrom: sources, arriving: syncedSources, to: held))
        }
        return try await replaceLibrary(with: synced, from: syncedSources, reason: "sync",
                                        expectedMutationRevision: expectedMutationRevision)
    }

    /// The sources, when nothing changed them since `revision`.
    func unchangedSources(since revision: Int) -> [BookSource]? {
        mutationRevision == revision ? sources : nil
    }

    /// The library changed while a restore that must not replace an edit was running.
    struct ChangedDuringRestore: Error {}

    /// Puts a backup's library in place of this one. When the user asked for it, the whole of it
    /// is replaced, so this is also the way out of an unread library. Throws, changing nothing,
    /// when the file cannot be written.
    /// - Parameter expectedMutationRevision: for a restore nobody asked for: the library stays,
    ///   and it throws, when the file cannot be read (`libraryUnreadable`) or the library has
    ///   changed since (`ChangedDuringRestore`).
    func restoreLibrary(_ backup: [BookSource], expectedMutationRevision: Int? = nil) async throws {
        if let expectedMutationRevision {
            try requireLibrary()
            guard expectedMutationRevision == mutationRevision else { throw ChangedDuringRestore() }
        }
        let held = Self.normalized(backup)
        let restored = arrangedByPins(held, pins: Self.pins(pinRecords, movedFrom: sources, arriving: backup, to: held))
        guard try await replaceLibrary(with: restored, from: backup, reason: "restore", expectedMutationRevision: expectedMutationRevision) else {
            throw ChangedDuringRestore()
        }
    }

    /// Writes `replacement` beside the library's file, then, in one turn of the main actor,
    /// checks that the library is still the one it was made for, puts it in the file's place and
    /// publishes it: no edit falls between the check and either. False, with file and memory as
    /// they were, when it is not.
    /// - Parameter arriving: what `replacement` was made of, a source's other copies included.
    private func replaceLibrary(with replacement: [BookSource], from arriving: [BookSource], reason: String, expectedMutationRevision: Int?) async throws -> Bool {
        let url = fileURL
        let (temporaryURL, bytes): (URL, Int) = try await withCheckedThrowingContinuation { continuation in
            Self.persistQueue.async {
                continuation.resume(with: Result { try Self.writeTemporaryLibrary(replacement, for: url) })
            }
            #if DEBUG
            onReplacementQueued?()
            #endif
        }
        guard expectedMutationRevision == nil || expectedMutationRevision == mutationRevision else {
            Self.removeTemporaryLibrary(temporaryURL)
            return false
        }
        writeSequence += 1
        // A save asked for before this one and not written yet is refused from here on.
        _ = try Self.commit(temporaryURL, to: url, sequence: writeSequence, state: loadState)
        DiskWriteTally.record(Self.diskWriteTallyName, reason: "\(reason) sources=\(replacement.count)", bytes: bytes)
        // Timed: when this turn of the main thread also encoded and wrote the file, it killed a
        // device.
        SourcePerfTrace.span("sources.replace", "\(reason) count=\(replacement.count)") {
            let replaced = library
            library = replacement
            if isUnread { isUnread = false }
            noteMovedIDs(of: replaced + arriving)
            movePins(from: replaced, arriving: arriving)
            prunePins()
        }
        releaseLoadWaiters()
        return true
    }

    #if DEBUG
    /// Tests only: called once a sync's or a restore's write is queued.
    var onReplacementQueued: (() -> Void)?
    #endif

    // MARK: Persistence

    /// Serialises persistence so writes land in the order they were requested, and so a
    /// burst of `save()` calls cannot overlap on the file.
    private nonisolated static let persistQueue = DispatchQueue(
        label: "com.yuedu.bookSourceStore.persist", qos: .utility
    )

    /// Encodes and writes off the calling thread.
    ///
    /// This used to encode and write inline. `save()` is reached from
    /// `replaceSourcesFromSync`, which iCloud sync calls inside `await MainActor.run`, so a
    /// full-library sync did a ~3 MB `JSONEncoder` pass and a synchronous file write **on the
    /// main thread** — with five more main-actor applies queued behind it in the same sync.
    /// A device came back with `0x8BADF00D`: the scene-update watchdog killing the app for
    /// exhausting its 10-second wall-clock budget.
    ///
    /// Only the in-memory assignment has to be on the main actor (`sources` is `@Published`);
    /// the encode and the write do not. The snapshot is taken on the caller's thread so the
    /// background write can never observe a half-updated array.
    ///
    /// `flushPendingWrites()` exists because of what this trade costs: the write is no longer
    /// guaranteed to have landed when the caller returns.
    ///
    /// Writes coalesce. Each one writes the whole library — about 290 MB of JSON at 50,000
    /// sources — and a burst of edits (switches flipped in a row, or a finished validation
    /// run writing respond times, then 停用, then 刪除) used to queue one full encode per
    /// edit, each holding its own snapshot of the library. Now the queue writes whatever
    /// snapshot is newest when it gets there; edits that land meanwhile only replace it.
    ///
    /// `reason` names the mutator, and each write is counted under it (`DiskWriteTally`):
    /// a write is the whole library, so how often one runs is what decides the disk it costs.
    private func save(reason: String) {
        guard isLoaded else {
            AppLogger.error("Book sources were not saved: their file has not been read", context: ["reason": reason])
            return
        }
        writeSequence += 1
        guard pendingWrite.replace(with: sources, sequence: writeSequence, reason: reason) else { return }
        let url = fileURL
        let pendingWrite = self.pendingWrite
        let loadState = self.loadState
        Self.persistQueue.async {
            guard let (snapshot, sequence, reason) = pendingWrite.take() else { return }
            do {
                let (temporaryURL, bytes) = try Self.writeTemporaryLibrary(snapshot, for: url)
                guard try Self.commit(temporaryURL, to: url, sequence: sequence, state: loadState) else { return }
                DiskWriteTally.record(
                    Self.diskWriteTallyName,
                    reason: "\(reason) sources=\(snapshot.count)",
                    bytes: bytes
                )
            } catch {
                loadState.withLock {
                    if sequence > $0.writtenSequence { $0.writeError = error }
                }
                AppLogger.cache("BookSourceStore could not write book_sources.json", error: error)
            }
        }
    }

    /// The writer `save()` counts its writes under.
    nonisolated static let diskWriteTallyName = "bookSources"

    private nonisolated let pendingWrite = PendingSourceWrite()

    /// Numbers the libraries asked to be written, in the order they were made.
    private var writeSequence = 0

    /// Puts a written library in the file's place, unless the file already holds a later one.
    /// The lock keeps two of them from passing the check together.
    private nonisolated static func commit(_ temporaryURL: URL, to url: URL, sequence: Int,
                                           state: OSAllocatedUnfairLock<LoadState>) throws -> Bool {
        do {
            let isLatest = try state.withLock { state in
                guard sequence > state.writtenSequence else { return false }
                try replaceFile(at: url, with: temporaryURL)
                state.writtenSequence = sequence
                state.contentsWereLost = false
                state.writeError = nil
                // Only a loaded library is saved and a replacement takes the file's place, so a
                // read still under way has nothing left to say: it must not report the old bytes.
                state.applied = true
                state.unapplied = nil
                return true
            }
            if !isLatest { removeTemporaryLibrary(temporaryURL) }
            return isLatest
        } catch {
            removeTemporaryLibrary(temporaryURL)
            throw error
        }
    }

    /// How much encoded JSON is gathered before it goes to the file.
    private nonisolated static let libraryWriteChunkBytes = 1 << 20

    /// Writes `sources` as the JSON array `JSONEncoder().encode(sources)` produces, one
    /// source at a time, and swaps it in atomically the way `Data.write(options: .atomic)`
    /// did.
    ///
    /// Encoding the array in one call held the library's whole JSON in memory until the write
    /// landed: a 50,000-source save grew the process by 738 MB (100,000: 1.37 GB) — most of
    /// the headroom a 3 GB iPhone leaves the app. Here the extra memory is one chunk of
    /// encoded sources.
    /// Returns how many bytes it wrote.
    @discardableResult
    nonisolated static func writeLibrary(_ sources: [BookSource], to url: URL) throws -> Int {
        let (temporaryURL, bytes) = try writeTemporaryLibrary(sources, for: url)
        do {
            try replaceFile(at: url, with: temporaryURL)
        } catch {
            removeTemporaryLibrary(temporaryURL)
            throw error
        }
        return bytes
    }

    /// rename(2) replaces the old file in one step: a crash mid-write leaves the previous
    /// library in place, never half a file.
    private nonisolated static func replaceFile(at url: URL, with temporaryURL: URL) throws {
        guard rename(temporaryURL.path, url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private nonisolated static func removeTemporaryLibrary(_ temporaryURL: URL) {
        do {
            try FileManager.default.removeItem(at: temporaryURL)
        } catch {
            AppLogger.cache("BookSourceStore could not remove a partial library write", error: error)
        }
    }

    /// Writes the library's JSON to a new file beside `url`.
    private nonisolated static func writeTemporaryLibrary(_ sources: [BookSource], for url: URL) throws -> (URL, bytes: Int) {
        let fileManager = FileManager.default
        let temporaryURL = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard fileManager.createFile(atPath: temporaryURL.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: temporaryURL.path])
        }
        do {
            let handle = try FileHandle(forWritingTo: temporaryURL)
            let written = Result { try writeLibraryJSON(sources, to: handle) }
            let closed = Result { try handle.close() }
            let bytes = try written.get()
            try closed.get()
            return (temporaryURL, bytes)
        } catch {
            removeTemporaryLibrary(temporaryURL)
            throw error
        }
    }

    private nonisolated static func writeLibraryJSON(_ sources: [BookSource], to handle: FileHandle) throws -> Int {
        let encoder = JSONEncoder()
        var chunk = Data()
        var written = 0
        chunk.reserveCapacity(libraryWriteChunkBytes)
        chunk.append(UInt8(ascii: "["))
        for index in sources.indices {
            try autoreleasepool {
                if index > 0 { chunk.append(UInt8(ascii: ",")) }
                chunk.append(try encoder.encode(sources[index]))
                if chunk.count >= libraryWriteChunkBytes {
                    try handle.write(contentsOf: chunk)
                    written += chunk.count
                    chunk.removeAll(keepingCapacity: true)
                }
            }
        }
        chunk.append(UInt8(ascii: "]"))
        try handle.write(contentsOf: chunk)
        return written + chunk.count
    }

    /// Keeps the app running until every queued write has landed.
    ///
    /// Call before the app can be suspended. Persistence became asynchronous to keep it off
    /// the main thread, which means a save issued moments before the app goes away is still
    /// in flight — and book sources are user data, not a cache that can be refetched. It used
    /// to wait on the main thread; a 50 000-source save in flight then held the scene
    /// transition past the background watchdog. A background task holds the app instead.
    /// A write that failed is made again: the app may be ended before the next edit would.
    func flushPendingWrites() {
        let hold = BackgroundTaskHold(name: "bookSources.persist")
        if loadState.withLock({ $0.writeError }) != nil { save(reason: "retry") }
        Self.persistQueue.async { hold.release() }
    }

    /// Waits on the calling thread for queued writes. Tests only; never from UI code.
    nonisolated func waitForQueuedWrites() {
        Self.persistQueue.sync {}
    }

    #if DEBUG
    /// Tests only: holds every store's writes until the returned closure is called.
    nonisolated static func holdWrites() -> () -> Void {
        persistQueue.suspend()
        return { persistQueue.resume() }
    }
    #endif


    // MARK: Errors

    enum ImportError: LocalizedError, DiagnosableError {
        case invalidData
        case parseError
        case parseErrorDetail(String)
        case encryptedFormat(String)
        case tooLarge(Int)
        case notUTF8
        /// This device's own library (or its pins) is there and cannot be read right now.
        case libraryUnreadable
        /// Sources the import list had ticked were changed while it was open.
        case importListOutdated
        /// An edit gave a source the URL of another one, named here.
        case urlInUse(String)

        var errorDescription: String? {
            switch self {
            case .tooLarge(let bytes):
                return String(
                    format: localized("檔案有 %@，超過來源配置檔的上限 %@。"),
                    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file),
                    ByteCountFormatter.string(fromByteCount: Int64(BookSourceStore.maxImportBytes), countStyle: .file)
                )
            case .notUTF8: return localized("檔案不是 UTF-8 編碼，無法讀取來源配置。")
            case .libraryUnreadable: return localized("BookSource.Error.LibraryUnreadable")
            case .importListOutdated: return localized("BookSource.Error.ImportListOutdated")
            case .urlInUse(let name): return String(format: localized("BookSource.Error.URLInUse"), name)
            case .invalidData: return localized("無法讀取來源配置資料")
            case .parseError: return localized("無法解析來源配置資料")
            // The decoder's own words name the key or value a source's author has to fix.
            case .parseErrorDetail(let detail):
                return String(format: localized("無法解析來源配置資料：%@"), detail)
            case .encryptedFormat(let fmt):
                return String(format: localized("%@ 格式經過加密，無法直接匯入。請用原本的 App 匯出成 JSON 或 TXT。"), fmt)
            }
        }

        var diagnosticDescription: String { String(describing: self) }
    }
}

extension BookSource {
    /// `BookSourceStore.replaceGroup` for one source: `old` leaves and `joining` takes its
    /// place, every other group keeps its position, and nothing is added twice. The field is
    /// rewritten joined with `,` (as Legado does) only when the groups changed, so a source
    /// whose groups were already right keeps its original separators.
    /// - Parameters:
    ///   - old: Already trimmed. Empty leaves nothing and appends `joining`.
    ///   - joining: Already split.
    /// - Returns: whether `bookSourceGroup` changed. A source that no longer holds a
    ///   non-empty `old` — edited after the menu that names it was opened — is left alone.
    mutating func replaceGroup(_ old: String, with joining: [String]) -> Bool {
        var groups = BookSourceCheckMarks.groups(in: bookSourceGroup)
        let before = groups
        var position = groups.endIndex
        if !old.isEmpty {
            guard let index = groups.firstIndex(of: old) else { return false }
            // Every copy: a hand-edited 「甲,乙,甲」 would otherwise keep 甲 after leaving it.
            groups.removeAll { $0 == old }
            position = index
        }
        for name in joining where !groups.contains(name) {
            groups.insert(name, at: position)
            position += 1
        }
        guard groups != before else { return false }
        bookSourceGroup = groups.joined(separator: ",")
        return true
    }
}

/// Lock-guarded hand-off of the newest library snapshot from `save()` to the persist queue.
private final class PendingSourceWrite: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot: [BookSource]?
    private var sequence = 0
    /// Why the saves folded into the waiting write were asked for, in the order first asked,
    /// each with how many times — counted, not listed, so a burst of saves stays a short
    /// breadcrumb and does not push the rest out of Crashlytics' log tail.
    private var reasons: [(name: String, count: Int)] = []

    /// Stores the newest snapshot. True when no write was waiting for one, so the caller
    /// has to queue it.
    func replace(with newSnapshot: [BookSource], sequence: Int, reason: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let needsWrite = snapshot == nil
        snapshot = newSnapshot
        self.sequence = sequence
        if let index = reasons.firstIndex(where: { $0.name == reason }) {
            reasons[index].count += 1
        } else {
            reasons.append((reason, 1))
        }
        return needsWrite
    }

    /// The waiting snapshot and why it was saved: `sync`, `delete×3+sync`.
    func take() -> ([BookSource], sequence: Int, reason: String)? {
        lock.lock()
        defer { lock.unlock() }
        guard let current = snapshot else { return nil }
        let reason = reasons
            .map { $0.count > 1 ? "\($0.name)×\($0.count)" : $0.name }
            .joined(separator: "+")
        snapshot = nil
        reasons = []
        return (current, sequence, reason)
    }
}
