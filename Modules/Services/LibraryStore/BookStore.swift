import Combine
import Foundation
import OSLog
import os
import SwiftSoup
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import WidgetKit
import ReadiumShared
import YueduCoreText

// Widget data model — matched with Widget target's BookProgress
struct WidgetBookProgress: Codable {
    var title: String
    var author: String
    var progress: Double
    var coverImagePath: String?
    var lastReadDate: Date
}

private struct PersistedPositionSnapshot: Equatable {
    let currentPosition: Double
    let mangaChapterIndex: Int
    let mangaPage: Int
    let audioChapterIndex: Int
    let audioTimeSeconds: Double

    init(book: ReadingBook) {
        currentPosition = book.currentPosition
        mangaChapterIndex = book.mangaChapterIndex
        mangaPage = book.mangaPage
        audioChapterIndex = book.audioChapterIndex
        audioTimeSeconds = book.audioTimeSeconds
    }
}

/// Owns the single record array and its data publisher. Data subscribers (sync)
/// must still receive progress while the full-screen reader observes its session.
private final class BookRecordStorage {
    @Published var values: [ReadingBook] = []
}

@MainActor
class BookStore: @MainActor ObservableObject {
    let objectWillChange = ObservableObjectPublisher()
    private let recordStorage = BookRecordStorage()
    /// Every refresh that moved chapters to other indices. An event, not state: the full-screen
    /// reader does not observe the store, so it takes this with `onReceive`.
    let chapterRenumberings = PassthroughSubject<ChapterRenumbering, Never>()
    var records: [ReadingBook] {
        get { recordStorage.values }
        set { replaceRecords(newValue) }
    }

    func replaceRecords(_ value: [ReadingBook], notifyLibraryViews: Bool = true) {
        if notifyLibraryViews { objectWillChange.send() }
        recordStorage.values = movingChapterListsToStore(value)
        mutationRevision &+= 1
    }

    /// A record never holds its table of contents, as legado's `Book` has none: a list
    /// attached to one — a book built with its chapters, or read through `readingBook(id:)`
    /// and saved back — moves to `chapterStore`, and the record keeps its summary. A record
    /// without one leaves the stored list alone.
    private func movingChapterListsToStore(_ value: [ReadingBook]) -> [ReadingBook] {
        guard value.contains(where: { $0.onlineChapters != nil }) else { return value }
        return value.map { book in
            guard let chapters = book.onlineChapters else { return book }
            var record = book
            record.onlineChapters = nil
            record.applyChapterSummary(from: chapters)
            chapterStore.setChapters(chapters, for: book.id)
            return record
        }
    }

    /// The network may finish after an import, deletion or reading-position edit.
    /// A result may replace the shelf only while its input snapshot is current.
    private(set) var mutationRevision: UInt64 = 0

    /// The shelf and its groups as derived from `records` at `revision`. `books` used to be a
    /// `records.filter` on every access and `allGroups` a filter + Set + sort, both read many
    /// times per bookshelf body (and by sync, the widget, search): with 300 books one store
    /// publish cost the shelf ~13 ms on the main thread (Debug simulator). Derived once per
    /// change of `records`, whose only write point bumps `mutationRevision` — a memo of a
    /// value, not a second store.
    private struct ShelfDerivation {
        let revision: UInt64
        let books: [ReadingBook]
        var groups: [String]?
    }
    /// Locked: `books` is also read off the main thread (sync encoding, downloads), and a
    /// getter that fills a memo must not race itself.
    private let shelfDerivation = OSAllocatedUnfairLock<ShelfDerivation?>(initialState: nil)

    private var derivedShelf: ShelfDerivation {
        let revision = mutationRevision
        if let derived = shelfDerivation.withLock({ $0 }), derived.revision == revision { return derived }
        let derived = ShelfDerivation(revision: revision, books: records.filter(\.isInBookshelf))
        shelfDerivation.withLock { $0 = derived }
        return derived
    }

    // Copies in remote libraries, which the Mac app does not have yet
    // (Technotes/MacAppPlan-2026-12-14.md).
    #if os(iOS)
    /// `CopyLookup` (unified library 2c), memoized like `derivedShelf`: per `mutationRevision`
    /// and the remote library connections it was keyed with.
    private struct CopyLookupDerivation {
        let revision: UInt64
        let connections: [String]
        let lookup: CopyLookup
    }
    private let copyLookupDerivation = OSAllocatedUnfairLock<CopyLookupDerivation?>(initialState: nil)

    func copyLookupMemo(fingerprint connections: [String], build: () -> CopyLookup) -> CopyLookup {
        let revision = mutationRevision
        if let derived = copyLookupDerivation.withLock({ $0 }), derived.revision == revision, derived.connections == connections {
            return derived.lookup
        }
        let lookup = build()
        copyLookupDerivation.withLock { $0 = CopyLookupDerivation(revision: revision, connections: connections, lookup: lookup) }
        return lookup
    }
    #endif

    /// Only explicit shelf members are exposed to shelf, widget and sync clients.
    var books: [ReadingBook] {
        get { derivedShelf.books }
        set {
            let ids = Set(newValue.map(\.id))
            records = newValue.map { book in
                var book = book
                book.isInBookshelf = true
                return book
            } + records.filter { !$0.isInBookshelf && !ids.contains($0.id) }
        }
    }

    var shelfPublisher: AnyPublisher<[ReadingBook], Never> {
        recordStorage.$values.map { $0.filter(\.isInBookshelf) }.eraseToAnyPublisher()
    }

    var readingBooks: [ReadingBook] { records }

    /// What the cloud syncs: the shelf, and the versions kept beside its books
    /// (`ReadingBook.versionOf`, maintainer 2026-10-26: a version switched from on one device
    /// is there to switch back to on every device). Copies only read stay on this device.
    var syncedBooks: [ReadingBook] { records.filter { $0.isInBookshelf || $0.versionOf != nil } }

    /// The book with its table of contents, which is read from `chapterStore` the first
    /// time it is asked for — legado's `getChapterList(bookUrl)` for the book being opened.
    func readingBook(id: UUID) -> ReadingBook? {
        guard var book = records.first(where: { $0.id == id }) else { return nil }
        book.onlineChapters = chapterStore.chapters(for: id)
        return book
    }

    /// A shelf book's record — its summary, without the table of contents — found without
    /// building `books`, which filters every record on each access.
    func shelfRecord(id: UUID) -> ReadingBook? {
        guard let book = records.first(where: { $0.id == id }), book.isInBookshelf else { return nil }
        return book
    }

    /// A book's table of contents (legado's `getChapterList`). The shelf's records carry
    /// only its summary (`totalChapterNum`, `latestChapterTitle`). Safe off the main thread:
    /// `chapterStore` has its own lock.
    nonisolated func chapters(for bookId: UUID) -> [OnlineChapterRef]? {
        chapterStore.chapters(for: bookId)
    }

    func saveReadingBook(_ book: ReadingBook) {
        if let index = records.firstIndex(where: { $0.id == book.id }) {
            records[index] = book
        } else {
            records.append(book)
        }
        saveMetaImmediately()
    }

    @discardableResult
    func addReadingBookToShelf(id: UUID) -> ReadingBook? {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return nil }
        records[index].isInBookshelf = true
        // On the shelf, a copy is no version of another book: the launch merge decides which
        // of the two stays (`ShelfWorkMerger`).
        records[index].versionOf = nil
        saveMetaImmediately()
        return records[index]
    }

    nonisolated private var readingMetadataFileURL: URL {
        Self.readingMetadataFileURL(forShelf: metadataFileURL)
    }

    /// Where the records of books not on the shelf are kept, beside the shelf's file.
    nonisolated static func readingMetadataFileURL(forShelf shelfURL: URL) -> URL {
        shelfURL.deletingPathExtension().appendingPathExtension("reading.json")
    }
    private var lastPersistedReadingData: Data?
    /// Set when the reading-record file could not be read, or did not decode and could not be
    /// copied aside. The books only read (立即閱讀 copies, remote references taken off the
    /// shelf) are in no other file; writing would replace them with the few this launch knows.
    private var readingRecordsWritesBlocked = false
    /// The bytes of a library file that decoded with values left out, or not at all, and could
    /// not be copied aside at load: copied before the next write (`keepBlockedFilesAsideAgain`).
    private var shelfBytesToKeep: Data?
    private var readingBytesToKeep: Data?

    /// Thrown by a write that must land when `metadataWritesBlocked` or
    /// `readingRecordsWritesBlocked` keeps it from its file.
    struct MetadataFileUnwritable: Error {}

    // Legacy UserDefaults key kept only for one-time migration.
    private let legacyMetaKey = "yd_books_meta"
    private var saveWorkItem: DispatchWorkItem?
    /// When the oldest still-unwritten edit was requested. Drives the debounce ceiling.
    private var firstPendingSaveRequestedAt: Date?
    private var saveGeneration = 0
    private let metadataFileURL: URL
    private var lastPersistedMetadataData: Data?
    /// Set when the shelf file could not be read, or did not decode and could not be copied
    /// aside. Writing would replace the only copy of data nobody has seen.
    private var metadataWritesBlocked = false
    /// A sync's books are applied only while both files may be written: the shelf it brings
    /// is taken as stored here, and one that is not would read as deleted next launch.
    var syncAppliesAreStored: Bool {
        keepBlockedFilesAsideAgain()
        return !metadataWritesBlocked && !readingRecordsWritesBlocked
    }
    private var lastPersistedPositionSnapshots: [UUID: PersistedPositionSnapshot] = [:]
    private var lastPersistedPositionSaveUptimeByBook: [UUID: TimeInterval] = [:]

    private static let minimumProgressDeltaForMetadataWrite = 0.0025
    private static let minimumAudioTimeDeltaForMetadataWrite: TimeInterval = 30
    private static let maximumPositionMetadataWriteInterval: TimeInterval = 60

    /// Persistent storage location for the book-library JSON.
    /// Kept out of the UserDefaults domain plist (which is loaded synchronously at
    /// launch into memory in its entirety) and under Application Support rather than
    /// Documents: this file *is* the bookshelf, and Documents is user-visible in the
    /// Files app, where deleting it would empty the shelf. Still backed up.
    /// `StorageMigration` moves it out of the legacy Documents location.
    static var booksMetaFileURL: URL {
        StorageLocations.booksMetadataFile
    }

    /// Per-book reader settings. Kept beside the shelf file, as the reading records are, so
    /// a store opened on any other shelf (every test's temporary one) never reads or
    /// rewrites the app's own.
    let readerSettings: BookReaderSettingsStore

    /// Every book's table of contents, one file per book beside the shelf file — legado's
    /// chapters table. The shelf file holds the books and a summary of each list.
    let chapterStore: BookChapterStore
    /// Identifiers and metadata each import read beyond title and author, one sidecar per
    /// copy beside the shelf file (unified library 1b). Never part of a `ReadingBook`.
    let importedMetadata: ImportedMetadataStore
    /// Unified library 1d: the reader's decisions, `Works/decisions.json`. Its title and
    /// author locks are checked before the online refresh writes either.
    let workDecisions: WorkDecisionsStore
    /// Unified library 2d: what WebDAV indexing found, `Works/remote/<connection id>.json`.
    let remoteRecords: RemoteRecordStore
    /// Unified library 5c-4: the one work index of this shelf, `Works/index.json`, refreshed
    /// when a reader of it asks (`WorkIndexService.current()`). Here, beside the stores it is
    /// built from, so Explore's home and the bookshelf's 作品詳情 (5f) share it.
    // The work index and the metadata filler read book sources and remote libraries, which
    // the Mac app does not have yet (Technotes/MacAppPlan-2026-12-14.md).
    #if os(iOS)
    @MainActor lazy var workIndex = WorkIndexService(
        store: self,
        directory: metadataFileURL.deletingLastPathComponent().appendingPathComponent("Works", isDirectory: true)
    )
    /// Unified library 5d-6b: reads the local EPUB copies' series numbers once, for 系列下一本.
    @MainActor lazy var seriesNumberBackfill = SeriesNumberBackfill(
        store: self,
        worksDirectory: metadataFileURL.deletingLastPathComponent().appendingPathComponent("Works", isDirectory: true)
    )
    /// Unified library Phase 3: which provider was asked about which copy (`Works/metadata-fill.json`).
    @MainActor lazy var metadataFillLedger = MetadataFillLedger(
        worksDirectory: metadataFileURL.deletingLastPathComponent().appendingPathComponent("Works", isDirectory: true)
    )
    /// Phase 3a-2: the covers the filler gave copies with none, for the shelf's cover slots.
    @MainActor lazy var filledCovers = FilledCoverIndex()
    /// Phase 3d: when the filler runs. Idle until the app marks it active.
    @MainActor lazy var metadataFill = MetadataFillCoordinator(store: self)
    #endif
    /// Whether the last load read both the shelf and the reading records. Only then may a
    /// book missing from `records` be taken as gone, and its list and settings removed.
    private(set) var recordsLoadedCompletely = false

    /// Where a book read and then taken off the shelf leaves its name for 搜索's 最近閱讀
    /// (`OffShelfReadRecords`). Nil for a store on any shelf but the app's own, which then
    /// leaves no names behind.
    private let offShelfReadRecordsDefaults: UserDefaults?
    /// Where opening a book records its genres for AI 推薦 (Discovery Phase 7a-2). Nil for a
    /// store on any shelf but the app's own.
    private let readingGenres: (any BookOpenRecording)?

    /// - Parameter legacyReaderSettingsDefaults: where builds before
    ///   `BookReaderSettingsStore` kept the fixed-page reading mode. Only the app's own
    ///   store passes one; a store opened on any other shelf must not claim those keys.
    /// - Parameter offShelfReadRecordsDefaults: where removed books leave their names.
    ///   Only the app's own store passes one, so a test's shelf never writes the app's list.
    /// - Parameter readingGenres: where opened books' genres go; only the app's own store passes one.
    init(
        metadataFileURL: URL = BookStore.booksMetaFileURL,
        legacyReaderSettingsDefaults: UserDefaults? = nil,
        offShelfReadRecordsDefaults: UserDefaults? = nil,
        readingGenres: (any BookOpenRecording)? = nil
    ) {
        self.metadataFileURL = metadataFileURL
        self.offShelfReadRecordsDefaults = offShelfReadRecordsDefaults
        self.readingGenres = readingGenres
        readerSettings = BookReaderSettingsStore(
            fileURL: metadataFileURL.deletingPathExtension().appendingPathExtension("reader-settings.json")
        )
        chapterStore = BookChapterStore(
            directoryURL: metadataFileURL.deletingPathExtension().appendingPathExtension("chapters")
        )
        importedMetadata = ImportedMetadataStore(besideShelfFile: metadataFileURL)
        workDecisions = WorkDecisionsStore(besideShelfFile: metadataFileURL)
        remoteRecords = RemoteRecordStore(besideShelfFile: metadataFileURL)
        // A store reads the files only after writes already queued to them have landed
        // (the queue is shared by every instance). At launch it is empty; it matters for a
        // store opened on files another instance has just saved. Waits on the calling (main)
        // thread; kept because reopening right after a queued merge relies on it, and timed
        // so a field report shows it if the queue is ever busy here.
        SourcePerfTrace.span("library.persist.wait", "site=init main=\(Thread.isMainThread)", thresholdMs: 5) {
            Self.persistQueue.sync {}
        }
        let shelfLoaded = loadMeta()
        let readingRecordsLoaded = loadReadingRecords()
        finishLoadingChapterLists(complete: shelfLoaded && readingRecordsLoaded)
        // One book per work (feedback #16): the app's own shelf — its file, and the store that
        // takes its off-shelf records — merges copies of one work once per launch. A store on
        // any other shelf (every test's) never does.
        #if os(iOS)
        // Not on the Mac yet: merging copies of one work reads the work index
        // (Technotes/MacAppPlan-2026-12-14.md).
        if shelfLoaded && readingRecordsLoaded, metadataFileURL == Self.booksMetaFileURL,
           offShelfReadRecordsDefaults != nil {
            ShelfWorkLaunchMerge.schedule(store: self)
        }
        #endif
        if let legacyReaderSettingsDefaults {
            readerSettings.migrateLegacyFixedPageReadingModes(
                from: legacyReaderSettingsDefaults,
                knownBookIDs: Set(records.map(\.id)),
                // Only a shelf that really loaded can say a book no longer exists.
                removesUnknownKeys: shelfLoaded && readingRecordsLoaded
            )
        }
    }

    nonisolated func package(forLocalBook book: ReadingBook) throws -> BookPackage {
        switch book.resolvedPipelineKind {
        case .epub:
            let epubFilename = book.contentFilename.hasSuffix(".epub")
                ? book.contentFilename
                : book.contentFilename.replacingOccurrences(of: "_epub.json", with: ".epub")
            let epubURL = documentsURL(for: epubFilename)
            let placeholder = EPUBParsedBook.placeholder(
                title: book.title,
                author: book.author,
                basePath: epubURL.deletingLastPathComponent()
            )
            return placeholder.makePackage(pipelineKind: .epub, originalSourceURL: epubURL)
        case .html:
            throw ReaderError.unsupportedFormat("HTML 渲染尚待 CoreText 遷移完成，目前不支援")
        case .txt:
            throw ReaderError.unsupportedFormat("TXT 渲染尚待 CoreText 遷移完成，目前不支援")
        case .manga:
            throw ReaderError.unsupportedFormat("漫畫使用獨立的圖片閱讀器，無 CoreText 套件")
        case .fixedPage:
            throw ReaderError.unsupportedFormat("固定頁面文件使用獨立的固定頁面閱讀器，無 CoreText 套件")
        case .audio:
            throw ReaderError.unsupportedFormat("有聲書使用獨立的音訊播放器，無 CoreText 套件")
        case .video:
            throw ReaderError.unsupportedFormat("影片使用獨立的影片播放器，無 CoreText 套件")
        }
    }

    // MARK: Import EPUB File

    @discardableResult
    /// - Parameter isInBookshelf: false for a copy made to be read, which joins the shelf only
    ///   when the reader adds it (a 青空文庫 work read from its 作品詳情).
    nonisolated func importEpub(url: URL, title: String? = nil, author: String? = nil, requireValidPublication: Bool = false,
                    isInBookshelf: Bool = true) async throws -> ReadingBook {
        let uuid = UUID().uuidString
        let filename = "\(uuid).epub"
        let destURL = documentsURL(for: filename)
        var coverFilename: String? = nil

        func cleanupImportedFiles() {
            if FileManager.default.fileExists(atPath: destURL.path) {
                do {
                    try FileManager.default.removeItem(at: destURL)
                } catch {
                    AppLogger.cache("Failed to remove item at \(destURL): \(error)")
                }
            }
            if let coverFilename {
                let coverURL = StorageLocations.coverFile(coverFilename)
                if FileManager.default.fileExists(atPath: coverURL.path) {
                    do {
                        try FileManager.default.removeItem(at: coverURL)
                    } catch {
                        AppLogger.cache("Failed to remove cover image at \(coverURL): \(error)")
                    }
                }
            }
        }

        do {
            try Task.checkCancellation()

            // 1. Copy EPUB to Documents
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try BookFileProtection.copy(from: url, to: destURL)
            try Task.checkCancellation()

            // 2. Extract cover and metadata (merged to avoid redundant EPUB ZIP/XML parsing)
            let session: PublicationSession?
            if requireValidPublication {
                // A received file must be readable before the transfer is
                // committed. Reuse this metadata open instead of parsing twice.
                do {
                    session = try await PublicationSession.open(sourceURL: destURL)
                } catch let error as PublicationSessionError {
                    throw error
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // Readium's own errors say nothing a reader can use, and the import
                    // alerts show this one; what Readium said goes to the log.
                    throw PublicationSessionError.parsingFailed(String(describing: error))
                }
            } else {
                session = try? await PublicationSession.open(sourceURL: destURL)
            }
            try Task.checkCancellation()

            if let coverResult = await session?.publication.cover(), case .success(let optionalImage) = coverResult, let coverImage = optionalImage {
                let coverName = "\(uuid)_cover.jpg"
                let coverURL = StorageLocations.coverFile(coverName)
                // Convert cover to JPEG for space efficiency
                if let jpegData = coverImage.jpegData(compressionQuality: 0.85) {
                    do {
                        try jpegData.write(to: coverURL)
                        coverFilename = coverName
                    } catch {
                        AppLogger.cache("Failed to write cover image at \(coverURL): \(error)")
                    }
                }
            }
            try Task.checkCancellation()

            // 3. Build book model
            let fallbackTitle = title ?? url.deletingPathExtension().lastPathComponent
            let parsedTitle = session?.bookTitle.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let parsedAuthor = session?.author.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let bookTitle = parsedTitle.isEmpty ? fallbackTitle : parsedTitle
            let author = parsedAuthor.isEmpty ? "未知" : parsedAuthor
            var book = ReadingBook(
                title: bookTitle,
                author: author,
                source: "local_epub",
                contentFilename: filename
            )
            if let session, session.layoutMode == .prePaginated {
                book.contentPipelineKind = .fixedPage
                book.onlineChapters = FixedLayoutEPUBPageProvider.chapterRefs(from: session)
            } else {
                book.contentPipelineKind = .epub
            }
            book.coverImagePath = coverFilename
            book.isInBookshelf = isInBookshelf
            let finalBook = book

            try Task.checkCancellation()
            if let session {
                // Unified library 1b: what the OPF says beyond title and author, beside the copy.
                // Queued before the copy joins the shelf, so anything the shelf change sets off
                // (the metadata filler, 3d) reads it: the sidecar store's reads wait for its
                // queued writes. A cancelled import leaves it behind until the next complete
                // load removes it (`remove(notIn:)`).
                let metadata = session.publication.metadata
                importedMetadata.write(ImportedMetadataCapture.epub(
                    copy: finalBook,
                    sourceItem: .copy(finalBook.id),
                    identifiers: session.opfIdentifiers,
                    languages: metadata.languages,
                    description: metadata.description,
                    subjects: metadata.subjects.map(\.name),
                    publishers: metadata.publishers.map(\.name),
                    published: metadata.published,
                    series: ImportedMetadataCapture.EPUBSeries(metadata),
                    colophon: ImportedMetadataCapture.EPUBColophon(metadata)
                ))
            }
            try await MainActor.run {
                try Task.checkCancellation()
                self.records.insert(finalBook, at: 0)
                self.saveMeta()
            }
            return finalBook
        } catch is CancellationError {
            cleanupImportedFiles()
            throw CancellationError()
        } catch {
            cleanupImportedFiles()
            throw error
        }
    }

    // MARK: Import Web Text

    @discardableResult
    func importWeb(
        content: String,
        title: String,
        author: String = "網路書籍",
        sourceURL: String,
        format: ImportedBookContentFormat = .plainText
    ) throws -> ReadingBook {
        return try saveBook(
            title: title,
            author: author,
            content: content,
            source: sourceURL,
            format: format
        )
    }

    // MARK: Update Reading Progress

    /// Writes a position only when it moves something, or when the library views
    /// have yet to see an earlier silent write.
    ///
    /// A notifying write invalidates every `@EnvironmentObject store` — `ContentView`,
    /// `HomeView` and `BookReaderView` all hold one — and re-evaluates the whole
    /// bookshelf behind the open reader. Reading re-sends the same position
    /// routinely: `saveProgress()` forces a save straight after an auto-save, and a
    /// scroll that settles back on the chapter it started in reports the same
    /// fraction. Those writes move nothing on screen, so they no longer publish.
    /// Persistence is asked either way — a forced save has to be able to flush a
    /// value that is already in memory but not yet on disk.
    ///
    /// `notifyLibraryViews` affects observation only: records, sync, mutation
    /// ownership and the existing disk-write policy always receive the position.
    /// The continuous reader's bars observe ReaderSessionStore instead, and its
    /// lifecycle save publishes the latest summary before the library reappears —
    /// by writing that same position again with notification, which must therefore
    /// publish even though the value did not change.
    private func applyPositionUpdate(
        bookId: UUID,
        force: Bool,
        notifyLibraryViews: Bool = true,
        _ mutate: (inout ReadingBook) -> Void
    ) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return }
        var book = records[idx]
        mutate(&book)
        let moved = PersistedPositionSnapshot(book: book) != PersistedPositionSnapshot(book: records[idx])
        if moved || (notifyLibraryViews && unpublishedPositionBookIDs.contains(bookId)) {
            var updated = records
            updated[idx] = book
            replaceRecords(updated, notifyLibraryViews: notifyLibraryViews)
            if notifyLibraryViews {
                unpublishedPositionBookIDs.remove(bookId)
            } else {
                unpublishedPositionBookIDs.insert(bookId)
            }
        }
        persistPositionUpdateIfNeeded(bookId: bookId, updatedBook: records[idx], force: force)
    }

    /// Books whose position was written without notifying the library views.
    private var unpublishedPositionBookIDs: Set<UUID> = []

    func updatePosition(
        bookId: UUID, position: Double, forceSave: Bool = false, notifyLibraryViews: Bool = true
    ) {
        applyPositionUpdate(bookId: bookId, force: forceSave, notifyLibraryViews: notifyLibraryViews) { book in
            book.currentPosition = position
        }
    }

    /// Persist manga reading position (chapter index + page) plus an overall
    /// progress fraction so the bookshelf progress bar stays meaningful.
    /// - Parameter pageProgress: how far through the *current* chapter the reader is
    ///   (0...1). Books whose whole content is a single chapter — a local PDF — have
    ///   no chapter-level progress to report, so they pass this instead; leaving it
    ///   nil keeps the chapter-count behaviour every other fixed-page book has.
    /// - Parameter notifyLibraryViews: false for the saves made while the reader is on
    ///   screen, as `updatePosition`'s: the position is written, and the shelf behind the
    ///   reader is not rebuilt for it until a notifying save (leaving the reader).
    func updateMangaPosition(
        bookId: UUID,
        chapter: Int,
        page: Int,
        totalChapters: Int,
        pageProgress: Double? = nil,
        forceSave: Bool = false,
        notifyLibraryViews: Bool = true
    ) {
        applyPositionUpdate(bookId: bookId, force: forceSave, notifyLibraryViews: notifyLibraryViews) { book in
            book.mangaChapterIndex = chapter
            book.mangaPage = page
            if totalChapters > 0 {
                let progress = (Double(chapter) + (pageProgress ?? 0)) / Double(totalChapters)
                book.currentPosition = min(1.0, max(0, progress))
            }
        }
    }

    /// Persist audiobook playback position (chapter index + elapsed seconds) plus
    /// an overall progress fraction so the bookshelf progress bar stays meaningful.
    func updateAudioPosition(
        bookId: UUID,
        chapter: Int,
        time: Double,
        totalChapters: Int,
        forceSave: Bool = false
    ) {
        applyPositionUpdate(bookId: bookId, force: forceSave) { book in
            book.audioChapterIndex = chapter
            book.audioTimeSeconds = max(0, time)
            if totalChapters > 0 {
                book.currentPosition = min(1.0, Double(chapter) / Double(totalChapters))
            }
        }
    }

    /// 置頂 / 取消置頂 on the shelf (feedback #17). A pinned book comes first in every shelf
    /// order, the latest pinned on top (`BookSortOrder.pinnedFirst`).
    func setPinned(_ pinned: Bool, bookId: UUID) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }),
              records[idx].isPinned != pinned else { return }
        records[idx].pinnedAt = pinned ? Date() : nil
        saveMeta()
    }

    /// The audiobook player's play mode for this book (legado-E / MD3 `Book.setPlayMode`).
    func setAudioPlayMode(bookId: UUID, mode: AudiobookPlayMode) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }),
              records[idx].audiobookPlayMode != mode else { return }
        records[idx].audiobookPlayMode = mode
        saveMeta()
    }

    /// Seconds of opening and closing credits the audiobook player skips in every chapter
    /// of this book (legado-E / MD3 `Book.setOpenCredits` / `setCloseCredits`).
    func setAudioSkipCredits(bookId: UUID, openSeconds: Int, closeSeconds: Int) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }),
              records[idx].audiobookOpeningCreditsSeconds != openSeconds
                || records[idx].audiobookClosingCreditsSeconds != closeSeconds
        else { return }
        records[idx].audiobookOpeningCreditsSeconds = openSeconds
        records[idx].audiobookClosingCreditsSeconds = closeSeconds
        saveMeta()
    }

    func updateLastOpened(bookId: UUID) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return }
        records[idx].lastOpenedDate = Date()
        // Opening the book counts as acknowledging any new chapters.
        records[idx].hasNewChapterUpdate = false
        saveMeta()
        readingGenres?.bookOpened(records[idx], metadata: importedMetadata)
    }

    /// 從繼續閱讀移除 (unified library 5d-3c): out of 繼續閱讀 until the book is opened again.
    /// The shelf, its 最近閱讀 order and the book's progress are untouched.
    func removeFromContinueReading(bookId: UUID) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return }
        records[idx].continueReadingHiddenAt = Date()
        saveMeta()
    }

    /// 標記為已讀完 (unified library 5d-3c): 已讀完 wherever progress shows, and out of 繼續閱讀,
    /// as Apple Books' Mark as Finished. The reader keeps its own position, so opening the
    /// book again resumes where it was and its next save writes the real progress back.
    func markFinished(bookId: UUID) {
        updatePosition(bookId: bookId, position: 1, forceSave: true)
        removeFromContinueReading(bookId: bookId)
    }

    func setRendererPreference(bookId: UUID, preference: BookRendererPreference) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return }
        records[idx].rendererPreference = preference
        saveMeta()
    }

    /// Lifts an automatic quarantine, leaving every deliberate choice alone.
    ///
    /// `.quarantined` is written by the chapter fetcher after five cumulative failures and
    /// persisted, and nothing ever wrote it back — so a burst of failures (cancelling a
    /// download cancels many chapters at once) downgraded the book's renderer for good.
    /// Only the automatic value is cleared: `.forcedLegacy` / `.forcedWeb` are the user's.
    func clearAutomaticQuarantine(bookId: UUID) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }),
              records[idx].compatibilityState == .quarantined
        else { return }
        records[idx].compatibilityState = .defaultWeb
        saveMeta()
    }

    func setCompatibilityState(bookId: UUID, state: BookCompatibilityState) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return }
        records[idx].compatibilityState = state
        saveMeta()
    }

    func setOfflineDownloadState(
        bookId: UUID,
        state: BookOfflineDownloadState,
        downloadedChapterCount: Int? = nil,
        offlineDownloadTask: BookOfflineDownloadTask? = nil
    ) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return }
        records[idx].offlineDownloadState = state
        if let downloadedChapterCount {
            records[idx].downloadedChapterCount = downloadedChapterCount
        }
        if let offlineDownloadTask {
            records[idx].offlineDownloadTask = offlineDownloadTask
        }
        // Download terminal states must survive an immediate app suspension or
        // termination. Progress updates remain debounced to avoid rewriting the
        // full library metadata once per chapter.
        switch state {
        case .available, .partial, .paused, .failed:
            saveMetaImmediately()
        case .none, .downloading:
            saveMeta()
        }
    }

    func clearOfflineDownloadTask(bookId: UUID) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return }
        records[idx].offlineDownloadTask = nil
        saveMeta()
    }

    @discardableResult
    func ensureOnlineBookForDownload(_ book: ReadingBook) -> ReadingBook {
        guard book.isOnline else { return book }
        if var stored = readingBook(id: book.id) {
            // Only a shelf book's chapters download (`OfflineDownloadManager.runBook`). One
            // only read — 立即閱讀's, which stays off the shelf — goes on it as its download
            // starts, and stays there.
            if !stored.isInBookshelf, addReadingBookToShelf(id: book.id) != nil {
                stored.isInBookshelf = true
            }
            return stored
        }
        var libraryBook = book
        libraryBook.addedDate = Date()
        records.insert(libraryBook, at: 0)
        saveMeta()
        return libraryBook
    }

    // MARK: Bookmark Management

    func addBookmark(bookId: UUID, bookmark: Bookmark) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return }
        var bookmark = bookmark
        if bookmark.textVersion == nil {
            bookmark.textVersion = ConvertedTextVersions.shared.version(for: bookId.uuidString)
        }
        if bookmark.txtIndex == nil {
            bookmark.txtIndex = TXTIndexIdentities.shared.stamp(for: bookId.uuidString)
        }
        // Prevent duplicate bookmarks at the same stable position.
        // Top-bar bookmarks write chapter-start positions, so they share one per chapter.
        // One of another text version or chapter index stands at other words: no duplicate of it.
        if records[idx].bookmarks.indexingReadText(of: bookId).contains(where: { $0.hasSameStableLocation(as: bookmark) }) { return }
        records[idx].bookmarks.append(bookmark)
        records[idx].bookmarks = records[idx].bookmarks.sortedByStablePosition()
        saveMeta()
    }

    func removeBookmark(bookId: UUID, bookmarkId: UUID) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return }
        records[idx].bookmarks.removeAll { $0.id == bookmarkId }
        saveMeta()
    }

    /// 一頁一個書籤：這一頁上已有的書籤，由早到晚。Another converted text version's bookmarks
    /// mark other words, and belong to no page here.
    func pageBookmarks(bookId: UUID, in range: ReaderPageBookmarkRange) -> [Bookmark] {
        guard let book = records.first(where: { $0.id == bookId }) else { return [] }
        return range.pageBookmarks(in: book.bookmarks.indexingReadText(of: bookId))
    }

    /// 一頁一個書籤：這頁沒有就加一個（位置記在頁首），已經有就把整頁範圍內的書籤都移除。
    ///
    /// 用範圍而不是位置相等來判斷，換過字級／邊距之後舊書籤仍然屬於它原本那一頁，
    /// 不會在同一頁上疊出第二個，也刪得掉。
    /// - Returns: `true` 代表這次是加入書籤，`false` 代表移除。
    @discardableResult
    func togglePageBookmark(
        bookId: UUID, chapterIndex: Int, chapterTitle: String,
        range: ReaderPageBookmarkRange, excerpt: String
    ) -> Bool {
        guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return false }
        let existing = range.pageBookmarks(in: records[idx].bookmarks.indexingReadText(of: bookId))
        if existing.isEmpty {
            records[idx].bookmarks.append(Bookmark(
                chapterIndex: chapterIndex,
                chapterTitle: chapterTitle,
                position: range.bookmarkPosition,
                excerpt: excerpt,
                textVersion: ConvertedTextVersions.shared.version(for: bookId.uuidString),
                txtIndex: TXTIndexIdentities.shared.stamp(for: bookId.uuidString)
            ))
            records[idx].bookmarks = records[idx].bookmarks.sortedByStablePosition()
            saveMeta()
            return true
        }
        let removedIDs = Set(existing.map(\.id))
        records[idx].bookmarks.removeAll { removedIDs.contains($0.id) }
        saveMeta()
        return false
    }

    /// Moves the bookmarks of `spine` saved before pictures took up source text
    /// (`PictureOffsetMigration`), once the chapter's browser layout exists.
    /// - Returns: whether any moved.
    @discardableResult
    func movePictureOffsets(bookId: UUID, spine: Int, sourceText: String, pictures: BrowserPictureOffsets) -> Bool {
        guard let idx = records.firstIndex(where: { $0.id == bookId }),
              let moved = PictureOffsetMigration.moved(records[idx].bookmarks, spine: spine,
                                                        sourceText: sourceText, pictures: pictures) else { return false }
        let count = zip(records[idx].bookmarks, moved).filter { $0.position != $1.position || $0.length != $1.length }.count
        records[idx].bookmarks = moved
        saveMeta()
        AppLogger.cache("[PictureOffsets] bookmarks bookId=\(bookId) spine=\(spine) moved=\(count)")
        return true
    }

    /// 找出涵蓋指定範圍的標註書籤。
    ///
    /// 新增標註後範圍可能被 `AnnotationStore.merge` 併大，呼叫端不能拿自己送出去的
    /// range 當結果用——筆記要掛在合併後那一條上，否則下次開啟會對不到。
    func textAnnotationBookmark(bookId: UUID, spineIndex: Int, range: NSRange) -> Bookmark? {
        guard let book = records.first(where: { $0.id == bookId }) else { return nil }
        let start = range.location
        let end = range.location + range.length
        return book.bookmarks.indexingReadText(of: bookId).first { bm in
            guard bm.kind == .underline || bm.kind == .highlight else { return false }
            guard bm.position.spineIndex == spineIndex else { return false }
            return bm.position.charOffset <= start
                && bm.position.charOffset + bm.length >= end
        }
    }

    /// 寫入／清空一條標註的筆記。傳空字串等於「只刪筆記、保留標註」。
    func setTextAnnotationNote(bookId: UUID, bookmarkId: UUID, note: String) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }),
              let bmIdx = records[idx].bookmarks.firstIndex(where: { $0.id == bookmarkId })
        else { return }
        records[idx].bookmarks[bmIdx].note = note
        saveMeta()
    }

    func isBookmark(bookId: UUID, position: CoreTextReadingPosition) -> Bool {
        records.first(where: { $0.id == bookId })?.bookmarks.indexingReadText(of: bookId).contains(where: {
            $0.position == position
        }) ?? false
    }

    /// 一頁一個書籤：這一頁上有沒有書籤。
    func isPageBookmarked(bookId: UUID, range: ReaderPageBookmarkRange) -> Bool {
        !pageBookmarks(bookId: bookId, in: range).isEmpty
    }

    // MARK: Incremental Content Update (download interruption protection)

    func updateBookContent(bookId: UUID, rawText: String) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return }
        let filename = records[idx].contentFilename
        let fileURL = documentsURL(for: filename)
        do {
            try rawText.write(to: fileURL, atomically: true, encoding: .utf8)
        } catch {
            AppLogger.cache("Failed to write raw text chapter to \(fileURL): \(error)")
        }
    }

    // MARK: Edit Book Info

    func updateBook(bookId: UUID, title: String, author: String) {
        if let idx = records.firstIndex(where: { $0.id == bookId }) {
            records[idx].title = title.isEmpty ? records[idx].title : title
            records[idx].author = author.isEmpty ? records[idx].author : author
            saveMeta()
        }
    }

    /// The author the 來源配置 agreed on for a copy that names none (a TXT with no 「作者：」
    /// line): written only over 未知作者, never over an author the reader typed.
    func nameUnknownAuthor(_ author: String, for bookId: UUID) {
        let name = author.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let idx = records.firstIndex(where: { $0.id == bookId }),
              WorkMatchKey.knownAuthors([records[idx].author]).isEmpty else { return }
        records[idx].author = name
        AppLogger.info("metadata.fill author named from agreeing sources copy=\(bookId.uuidString)")
        saveMeta()
    }

    /// The reader's own description, from 編輯資訊; empty clears it, and the page shows the
    /// book's own again.
    func setCustomIntro(_ text: String, for bookId: UUID) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let intro = trimmed.isEmpty ? nil : trimmed
        guard let idx = records.firstIndex(where: { $0.id == bookId }), records[idx].customIntro != intro else { return }
        records[idx].customIntro = intro
        saveMeta()
    }

    // MARK: Bookshelf Grouping

    var allGroups: [String] {
        var derived = derivedShelf
        if let groups = derived.groups { return groups }
        let groups = Array(Set(derived.books.compactMap { $0.group.isEmpty ? nil : $0.group })).sorted()
        derived.groups = groups
        shelfDerivation.withLock { [derived] in if $0?.revision == derived.revision { $0 = derived } }
        return groups
    }

    /// The shelf's groups in the group bar's order, each with how many books it holds.
    var groupBookCounts: [(name: String, count: Int)] {
        let counts = Dictionary(grouping: books.filter { !$0.group.isEmpty }, by: \.group)
            .mapValues(\.count)
        return allGroups.map { (name: $0, count: counts[$0] ?? 0) }
    }

    func setGroup(_ group: String, for bookId: UUID) {
        setGroups([bookId: group])
    }

    /// Moves several books at once and saves once — AI 整理書架 applies a whole proposal.
    func setGroups(_ assignments: [UUID: String]) {
        var updated = records
        var changed = false
        for index in updated.indices {
            guard let group = assignments[updated[index].id], updated[index].group != group else { continue }
            updated[index].group = group
            changed = true
        }
        guard changed else { return }
        records = updated
        saveMeta()
    }

    /// 重命名分組: every book in `group` moves to `newName`, trimmed. A name another group
    /// already has merges the two; an empty or unchanged one leaves the shelf as it is.
    func renameGroup(_ group: String, to newName: String) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !group.isEmpty, !name.isEmpty, name != group else { return }
        setGroups(assignments(movingBooksOf: group, to: name))
    }

    /// 解散分組: the group's books stay on the shelf, in no group.
    func dissolveGroup(_ group: String) {
        guard !group.isEmpty else { return }
        setGroups(assignments(movingBooksOf: group, to: ""))
    }

    private func assignments(movingBooksOf group: String, to name: String) -> [UUID: String] {
        Dictionary(records.filter { $0.group == group }.map { ($0.id, name) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Delete Book

    /// Moves the records with the given `ids` before `targetId`.
    /// If `targetId` is nil, moves them to the end. Preserves relative order.
    func moveBooks(ids: [UUID], before targetId: UUID?) {
        guard !ids.isEmpty else { return }
        let idSet = Set(ids)
        let moving = records.filter { idSet.contains($0.id) }
        var rest = records.filter { !idSet.contains($0.id) }
        if let targetId, let idx = rest.firstIndex(where: { $0.id == targetId }) {
            rest.insert(contentsOf: moving, at: idx)
        } else {
            rest.append(contentsOf: moving)
        }
        records = rest
        saveMeta()
    }

    /// Keeps the name of `book`, read and now off the shelf — removed, or read from its detail
    /// page and not added (`ShelfWorkService.leaveReadCopyOffShelf`) — for 搜索's 最近閱讀, as
    /// legado's 閱讀記錄 outlives the book.
    func recordOffShelfRead(_ book: ReadingBook) {
        guard let offShelfReadRecordsDefaults, let lastRead = book.lastOpenedDate else { return }
        OffShelfReadRecords.record(
            title: book.title,
            author: book.author,
            coverUrl: book.coverUrl ?? "",
            at: lastRead,
            defaults: offShelfReadRecordsDefaults
        )
    }

    func delete(bookId: UUID) {
        // The versions kept beside a shelf book (`ShelfVersionSwitch`) are the same work, and only
        // its 換源 lists them: deleting the book deletes them. A merge relinks them first
        // (`ShelfWorkMerger.absorb`).
        for version in records where version.versionOf == bookId {
            delete(bookId: version.id)
        }
        #if os(iOS)
        // The AI and 朗讀 features keep data per book; the Mac app has neither yet.
        Task { @MainActor in
            do { try await AICharacterMemoryService.shared.clear(book: bookId) }
            catch { AppLogger.error("Character memory cleanup failed") }
        }
        #endif
        if let idx = records.firstIndex(where: { $0.id == bookId }) {
            let book = records[idx]
            recordOffShelfRead(book)
            if book.remoteSource != nil {
                // Removing a remote shelf reference keeps the same reading record
                // and explicit offline copy available from its library detail.
                records[idx].isInBookshelf = false
                persistReadingRecords()
                saveMetaImmediately()
                return
            }
            if book.isOnline {
                // Delete cache directory
                let cacheDir = StorageLocations.onlineCache.appendingPathComponent(bookId.uuidString)
                do {
                    try FileManager.default.removeItem(at: cacheDir)
                } catch {
                    AppLogger.cache("Failed to remove cache directory \(cacheDir): \(error)")
                }
            } else {
                do {
                    let fileUrl = documentsURL(for: book.contentFilename)
                    try FileManager.default.removeItem(at: fileUrl)
                } catch {
                    AppLogger.cache("Failed to remove document file \(book.contentFilename): \(error)")
                }
                // A book converted at import keeps its original beside the EPUB.
                if let original = book.convertedOriginalFilename {
                    do {
                        try FileManager.default.removeItem(at: documentsURL(for: original))
                    } catch {
                        AppLogger.cache("Failed to remove the converted book's original \(original): \(error)")
                    }
                }
                #if os(iOS)
                // Manga and TXT books are not on the Mac yet.
                if book.resolvedPipelineKind == .manga || book.resolvedPipelineKind == .fixedPage {
                    // Pages extracted at import by builds up to 2.0.7, if this book has any.
                    LocalMangaArchive.removeLegacyExtractedPages(bookId: book.id)
                }
                TXTChapterParser.deleteCachedIndexes(bookId: bookId)
                #endif
                // Also delete EPUB font resource directory
                if book.isLegacyParsedEPUB {
                    let assetsDir = book.contentFilename.replacingOccurrences(
                        of: "_epub.json", with: "_epub_assets")
                    do {
                        let assetsUrl = documentsURL(for: assetsDir)
                        try FileManager.default.removeItem(at: assetsUrl)
                    } catch {
                        AppLogger.cache("Failed to remove assets directory \(assetsDir): \(error)")
                    }
                }
            }
            readerSettings.removeSettings(for: bookId)
            // legado's chapters go with their book (`ForeignKey.CASCADE`); so does the list here.
            chapterStore.removeChapters(for: bookId)
            importedMetadata.remove(copyID: bookId)
            #if os(iOS)
            // The 多角色朗讀 cast is keyed by book id and would otherwise outlive the book.
            let globalSettings = GlobalSettings.shared
            let remainingRoleVoices = TTSRoleVoiceCast.clearing(bookID: bookId, in: globalSettings.ttsRoleVoices)
            if remainingRoleVoices.count != globalSettings.ttsRoleVoices.count {
                globalSettings.ttsRoleVoices = remainingRoleVoices
            }
            // So is the AI's analysis of its chapters and the voices it picked.
            Task { @MainActor in await AIDialogueCastService.shared.clear(book: bookId) }
            // Nothing draws this book's covers any more: release their bitmaps. The
            // files themselves stay where deletion has always left them. The Mac app does
            // not draw covers through this pipeline yet (Technotes/MacAppPlan-2026-12-14.md).
            let coverSources = [book.coverImagePath, book.originalCoverImagePath]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .map { CoverImageSource.bookCover(filename: $0) }
            CoverImagePipeline.shared.invalidate(Set(coverSources))
            #endif
            records.remove(at: idx)
            // Its files are gone already: a debounced save lost to an app kill brought the
            // record back with nothing behind it.
            saveMetaImmediately()
        }
    }

    // MARK: Covers

    /// Whether the saved cover `path` names is there to show: one the user picked, or a
    /// download still on disk. A picked cover whose file is gone is not replaced by the
    /// source's.
    nonisolated static func showsSavedCover(_ path: String?) -> Bool {
        guard let path, !path.isEmpty else { return false }
        return StorageLocations.isCustomCoverFilename(path)
            || FileManager.default.fileExists(atPath: StorageLocations.coverFileLocation(path).path)
    }

    /// Puts back each saved cover a book shows whose file is gone: after 快取管理 cleared the
    /// covers, and at launch for what an earlier clear (3.0.0 (143), feedback #116), a failed
    /// download or a lost file left behind. A download is downloaded again; an imported book's
    /// own cover is read again from its file. Returns once each is back or has failed.
    func restoreMissingCovers() async {
        let saved = records.compactMap(SavedCovers.init)
        guard !saved.isEmpty else { return }
        // A file check per cover, off the main thread: a shelf can hold hundreds.
        let missing = await Task.detached(priority: .utility) {
            saved.compactMap { $0.missing() }
        }.value
        guard !missing.isEmpty else { return }
        AppLogger.cache("⟐ restoring missing covers", context: ["books": missing.count], level: .notice)
        await withTaskGroup(of: Void.self) { group in
            var reads: [SavedCovers] = []
            for covers in missing {
                guard case .download(let url, let sourceId) = covers.origin else {
                    reads.append(covers)
                    continue
                }
                #if os(iOS)
                group.addTask { await self.downloadCover(bookId: covers.id, coverUrl: url, sourceId: sourceId) }
                #else
                // A downloaded cover comes from a book source, which the Mac app does not read yet.
                _ = (url, sourceId)
                #endif
            }
            // One book file at a time: opening one is memory-heavy, and there is no network to wait on.
            group.addTask { [reads] in
                for covers in reads { await self.readCoverAgain(covers) }
            }
        }
    }

    /// Reads an imported book's own cover again from its file, into each name whose file is gone.
    nonisolated private func readCoverAgain(_ covers: SavedCovers) async {
        guard case .file(let format, let contentFilename) = covers.origin else { return }
        let file: URL? = switch format {
        case .epub: localEPUBURL(forContent: contentFilename)
        case .pdf, .comic: documentsURL(for: contentFilename)
        case .audio: chapters(for: covers.id)?.first.map { documentsURL(for: $0.url) }
        }
        guard let file, FileManager.default.fileExists(atPath: file.path) else {
            AppLogger.cache(
                "⟐ cover not restored: the book's file is not on this device",
                context: ["format": format.rawValue],
                level: .notice
            )
            return
        }
        guard let data = await ImportedBookCover.read(format, from: file) else { return }
        for name in covers.names {
            do {
                try BookCoverFileStore.live.write(data, filename: name)
            } catch {
                AppLogger.cache("⟐ restored cover could not be saved", error: error)
            }
        }
    }

    /// A book's saved cover names, and where they come back from.
    private struct SavedCovers: Sendable {
        enum Origin: Sendable {
            case download(url: String, sourceId: UUID?)
            case file(ImportedBookCover.Format, contentFilename: String)
        }

        let id: UUID
        let names: [String]
        let origin: Origin

        init?(_ book: ReadingBook) {
            let names: [String?]
            if book.downloadsItsCover {
                // Not the original kept for 重設封面, which downloads it again itself.
                names = [book.coverImagePath]
                origin = .download(url: book.coverUrl ?? "", sourceId: book.bookSourceId)
            } else if let format = ImportedBookCover.format(of: book) {
                names = [book.coverImagePath, book.originalCoverImagePath]
                origin = .file(format, contentFilename: book.contentFilename)
            } else {
                return nil
            }
            id = book.id
            self.names = names.compactMap { $0 }.filter { !$0.isEmpty }
            guard !self.names.isEmpty else { return nil }
        }

        nonisolated private init(id: UUID, names: [String], origin: Origin) {
            self.id = id
            self.names = names
            self.origin = origin
        }

        /// The same, with only the names whose file is gone; nil when none is.
        nonisolated func missing() -> SavedCovers? {
            let gone = names.filter { !BookStore.showsSavedCover($0) }
            return gone.isEmpty ? nil : SavedCovers(id: id, names: gone, origin: origin)
        }
    }

    /// Assign a downloaded cover filename to a book and persist.
    func setCoverImagePath(bookId: UUID, filename: String) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return }
        records[idx].coverImagePath = filename
        saveMeta()
    }

    // MARK: - Custom cover (封面搜索 / 相簿 / 手動網址)

    #if os(iOS)
    // Picking a cover is not on the Mac yet: the decode shares the network cover loader
    // (Technotes/MacAppPlan-2026-12-14.md).
    /// Make a locally picked image (相簿 / 檔案) this book's cover. Downsampled on
    /// the way in, like every network cover, so a 12MP photo does not become a
    /// full-size decode in each shelf row.
    @discardableResult
    @MainActor
    func applyCustomCover(bookId: UUID, imageData: Data) -> Bool {
        guard let image = BookCoverLoader.decodedCover(from: imageData) else {
            AppLogger.render("[Cover] custom cover pick could not be decoded")
            return false
        }
        return storeCustomCover(
            bookId: bookId,
            image: image,
            customCoverUrl: ReadingBook.localCustomCoverMarker
        )
    }
    #endif

    /// Writes the chosen image to the custom-cover directory and points the book
    /// at it.
    ///
    /// Each custom cover lands under a fresh filename rather than overwriting
    /// `<id>_cover.jpg`: the bookshelf reads covers straight off disk keyed by
    /// that filename, so reusing it leaves every already-rendered row showing the
    /// previous image until the app restarts.
    @MainActor
    func storeCustomCover(bookId: UUID, image: PlatformImage, customCoverUrl: String) -> Bool {
        guard let idx = records.firstIndex(where: { $0.id == bookId }),
              let jpeg = image.jpegData(compressionQuality: 0.85) else { return false }

        // The marker routes the file to `StorageLocations.customCovers`, which
        // 快取管理 does not wipe — a photo-library pick has no second source.
        let filename =
            "\(bookId.uuidString)\(StorageLocations.customCoverFilenameMarker)"
            + "\(UUID().uuidString.prefix(8)).jpg"
        do {
            try BookCoverFileStore.live.write(jpeg, filename: filename)
        } catch {
            AppLogger.render("[Cover] could not write custom cover: \(error.localizedDescription)")
            return false
        }

        let previousPath = records[idx].coverImagePath
        // First customization only: keep whatever the source or the EPUB gave us
        // so 重設封面 has something to restore. Later changes replace each other.
        if records[idx].originalCoverImagePath == nil {
            records[idx].originalCoverImagePath = previousPath
        } else if let previousPath, previousPath != records[idx].originalCoverImagePath {
            removeCoverFile(previousPath)
        }
        records[idx].coverImagePath = filename
        records[idx].customCoverUrl = customCoverUrl
        // Picking a cover is a user-confirmed metadata transaction, like a source
        // switch: it must survive leaving 書籍資訊 and an immediate suspension. The
        // 2-second debounce is for high-frequency progress/TOC writes.
        saveMetaImmediately()
        return true
    }

    /// Drop the user's cover and go back to the source's / EPUB's own.
    ///
    /// The preserved original is not synced by iCloud (only `coverImagePath` is),
    /// so on a restored device the file can be gone — that case re-downloads from
    /// `coverUrl` instead of leaving the book with no cover at all.
    @MainActor
    func resetCover(bookId: UUID) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return }
        let customPath = records[idx].coverImagePath
        let originalPath = records[idx].originalCoverImagePath

        records[idx].customCoverUrl = nil
        records[idx].originalCoverImagePath = nil

        if let originalPath,
           FileManager.default.fileExists(atPath: StorageLocations.coverFileLocation(originalPath).path) {
            records[idx].coverImagePath = originalPath
            if let customPath, customPath != originalPath { removeCoverFile(customPath) }
            // Immediate for the same reason as `storeCustomCover`, and because the
            // custom file is already deleted — a lost write would leave the book
            // pointing at a cover that no longer exists.
            saveMetaImmediately()
            return
        }

        records[idx].coverImagePath = nil
        if let customPath { removeCoverFile(customPath) }
        saveMetaImmediately()
        #if os(iOS)
        // Book sources are not on the Mac yet (Technotes/MacAppPlan-2026-12-14.md).
        downloadCoverIfNeeded(
            bookId: bookId,
            coverUrl: records[idx].coverUrl ?? "",
            sourceId: records[idx].bookSourceId
        )
        #endif
    }

    private func removeCoverFile(_ filename: String) {
        BookCoverFileStore.live.remove(filename: filename)
    }

    // MARK: Private Methods

    private func saveBook(
        title: String,
        author: String,
        content: String,
        source: String,
        format: ImportedBookContentFormat = .plainText
    ) throws -> ReadingBook {
        let filename = "\(UUID().uuidString).\(format.fileExtension)"
        let fileURL = documentsURL(for: filename)
        try content.write(to: fileURL, atomically: true, encoding: .utf8)
        var book = ReadingBook(
            title: title, author: author, source: source, contentFilename: filename)
        book.contentPipelineKind = (format == .html) ? .html : .txt
        records.insert(book, at: 0)
        saveMeta()
        return book
    }

    /// Book content files stay in Documents: they are the user's own files, and being
    /// visible in the Files app is the point.
    nonisolated func documentsURL(for filename: String) -> URL {
        StorageLocations.bookFile(filename)
    }

    nonisolated func localEPUBURL(for book: ReadingBook) -> URL {
        localEPUBURL(forContent: book.contentFilename)
    }

    nonisolated private func localEPUBURL(forContent contentFilename: String) -> URL {
        let epubFilename = contentFilename.hasSuffix(".epub")
            ? contentFilename
            : contentFilename.replacingOccurrences(of: "_epub.json", with: ".epub")
        return documentsURL(for: epubFilename)
    }

    /// The on-disk book file to hand to a share sheet (the EPUB/TXT itself), or nil for online books
    /// (no local file) and missing files.
    nonisolated func shareableFileURL(for book: ReadingBook) -> URL? {
        guard !book.isOnline, !book.contentFilename.isEmpty else { return nil }
        // EPUB-derived records may store an `_epub.json` sidecar; share the real `.epub`.
        if book.contentFilename.hasSuffix(".epub") || book.contentFilename.hasSuffix("_epub.json") {
            let epubURL = localEPUBURL(for: book)
            if FileManager.default.fileExists(atPath: epubURL.path) {
                return epubURL
            }
        }
        let direct = documentsURL(for: book.contentFilename)
        return FileManager.default.fileExists(atPath: direct.path) ? direct : nil
    }

    /// Longest a pending metadata write may be deferred, however many times the debounce is
    /// re-armed. Cancel-and-reschedule with no ceiling starves the write entirely whenever
    /// edits arrive faster than the debounce window — a download completing a chapter every
    /// second never persisted a single one, so an app kill lost the whole run.
    private static let metadataSaveMaximumDelay: TimeInterval = 10

    func saveMeta() {
        saveWorkItem?.cancel()
        saveGeneration += 1
        let generation = saveGeneration

        let now = Date()
        if firstPendingSaveRequestedAt == nil {
            firstPendingSaveRequestedAt = now
        }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.saveGeneration == generation else { return }
            self.saveWorkItem = nil
            self.firstPendingSaveRequestedAt = nil
            self.persistMetadataIfChanged(inBackground: true)
        }

        saveWorkItem = workItem
        // Debounce writes by 2 seconds to avoid frequent UI stalls, but never let the oldest
        // unwritten edit sit longer than `metadataSaveMaximumDelay`.
        let elapsed = now.timeIntervalSince(firstPendingSaveRequestedAt ?? now)
        let delay = max(0, min(2.0, Self.metadataSaveMaximumDelay - elapsed))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    /// Every book this device holds a record of, on the shelf or only read.
    var recordIDs: Set<UUID> { Set(records.map(\.id)) }

    func cancelPendingMetadataSave() {
        saveWorkItem?.cancel()
        saveGeneration += 1
        saveWorkItem = nil
        firstPendingSaveRequestedAt = nil
    }

    /// Starts the write now instead of after the debounce, on `persistQueue` like every other
    /// write, and keeps the app running in the background until it has landed.
    ///
    /// It used to wait for the write on the calling (main) thread. The write first flushes
    /// every changed table of contents, so on a large shelf the main thread stood still for
    /// seconds — on the way into the background long enough for the 10 s scene-update
    /// watchdog to kill the app ("聽書息屏秒崩"; MetricKit `scene-update watchdog`, 169 users
    /// in 30 days up to build 2.0.7 (127)).
    func saveMetaImmediately() {
        cancelPendingMetadataSave()
        persistMetadataIfChanged(inBackground: true)
        // After the write is queued: the hold covers what is queued when it is taken, and
        // taken first it was released before this write ran.
        holdAppUntilQueuedWritesLand()
    }

    /// Writes a debounced save now. The scene calls this on its way out of the
    /// foreground: an app killed from the app switcher, or while suspended, never ran
    /// the pending write, and a book added to the shelf just before was gone.
    /// Never waits: the write runs on `persistQueue` under a background task.
    func flushPendingMetadataSave() {
        guard saveWorkItem != nil else {
            // A background write already in flight finishes before the app is suspended.
            holdAppUntilQueuedWritesLand()
            return
        }
        saveMetaImmediately()
    }

    /// Keeps the app from being suspended until everything queued on `persistQueue` so far
    /// has run. Without it, a write handed to the queue as the app leaves the foreground can
    /// be frozen half-way.
    private func holdAppUntilQueuedWritesLand() {
        let hold = BackgroundTaskHold(name: "library.persist")
        Self.persistQueue.async { hold.release() }
    }

    /// Lets tests and file-replacing callers see what was handed to the write queue. Waits on
    /// the calling thread; never call it from UI code.
    func waitForQueuedWrites() {
        Self.persistQueue.sync {}
    }

    /// Resumes once every write queued so far has landed, without blocking any thread. For
    /// code that reads the shelf files themselves (WebDAV backup, iCloud file upload): a save
    /// is queued, not finished, when it returns.
    nonisolated static func queuedWritesLanded() async {
        await withCheckedContinuation { continuation in
            persistQueue.async { continuation.resume() }
        }
    }

    #if os(iOS)
    // TXT books are not on the Mac yet (Technotes/MacAppPlan-2026-12-14.md).
    /// Reindexing changes the meaning of chapter numbers. Publish bookmark changes
    /// only after their full metadata snapshot is durably written, and reject edits
    /// made while the migration was measuring source/rendered correspondence.
    ///
    /// Returns once the write has landed, without holding the main thread behind the writes
    /// queued before it (it used to wait for them there). The store holds the moved bookmarks
    /// from the start, so a save made while the write is in flight carries them too: one
    /// queued behind it with the old bookmarks would put them back on disk after the caller
    /// has published the new index. A failed write takes them back out.
    @MainActor
    func commitTXTBookmarks(bookId: UUID, original: [Bookmark], migrated: [Bookmark]) async throws {
        guard let index = records.firstIndex(where: { $0.id == bookId }),
              records[index].bookmarks == original || records[index].bookmarks == migrated else {
            throw TXTLocationMigration.Failure.missingSourceIdentity
        }
        var updated = records[index]
        updated.bookmarks = migrated
        keepBlockedFilesAsideAgain()
        let output = records.map { $0.id == bookId ? updated : $0 }
        let isShelf = updated.isInBookshelf
        let thisFile = output.filter { $0.isInBookshelf == isShelf }
        // While the other file may not be written, a book that left this one for it stays here
        // (`carryingMovedBooks`).
        let otherFile = (isShelf ? readingRecordsWritesBlocked : metadataWritesBlocked)
            ? output.filter { $0.isInBookshelf != isShelf } : nil
        records[index] = updated
        persistSequence &+= 1
        let sequence = persistSequence
        // Changed lists become durable with this write, as when they rode inside the shelf.
        // On `persistQueue`, after any background write in flight.
        let files = persistedFiles
        let url = isShelf ? metadataFileURL : readingMetadataFileURL
        let data: Data
        do {
            // The caller publishes the new chapter index only once these bookmarks are durable.
            if isShelf ? metadataWritesBlocked : readingRecordsWritesBlocked { throw MetadataFileUnwritable() }
            data = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, any Error>) in
                Self.persistQueue.async { [self] in
                    do {
                        let books = otherFile.map {
                            Self.carryingMovedBooks(thisFile, movedTo: $0, from: isShelf ? files.shelfData : files.readingData,
                                                    onShelf: isShelf)
                        } ?? thisFile
                        let encoder = JSONEncoder()
                        encoder.outputFormatting = [.sortedKeys]
                        let data = try encoder.encode(books)
                        chapterStore.flush()
                        try data.write(to: url, options: .atomic)
                        if isShelf { files.shelfData = data } else { files.readingData = data }
                        continuation.resume(returning: data)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } catch {
            if let current = records.firstIndex(where: { $0.id == bookId }), records[current].bookmarks == migrated {
                records[current].bookmarks = original
                // A save made meanwhile may have written the moved ones.
                saveMeta()
            }
            AppLogger.error("TXT bookmarks moved to the new chapter index could not be saved", error: error)
            throw error
        }
        // A save queued while this one was in flight has landed after it, with its own bookkeeping.
        guard sequence > lastAppliedPersistSequence else { return }
        lastAppliedPersistSequence = sequence
        if isShelf { markMetadataPersisted(data, records: output, queueKnows: true); syncWidgetData() }
        else { notePersistedReadingData(data, queueKnows: true) }
    }
    #endif

    private func persistPositionUpdateIfNeeded(
        bookId: UUID,
        updatedBook: ReadingBook,
        force: Bool
    ) {
        guard shouldPersistPositionUpdate(bookId: bookId, updatedBook: updatedBook, force: force) else {
            return
        }
        if force {
            saveMetaImmediately()
        } else {
            saveMeta()
        }
    }

    private func shouldPersistPositionUpdate(
        bookId: UUID,
        updatedBook: ReadingBook,
        force: Bool
    ) -> Bool {
        if force { return true }

        let snapshot = PersistedPositionSnapshot(book: updatedBook)
        guard let persisted = lastPersistedPositionSnapshots[bookId] else {
            return true
        }

        if abs(snapshot.currentPosition - persisted.currentPosition) >= Self.minimumProgressDeltaForMetadataWrite {
            return true
        }
        // A page turned inside one chapter moves only `mangaPage`: an online comic's
        // progress is counted by chapter, so `currentPosition` stays put. Left to the
        // 60-second ceiling, the pages read in the first minute after opening (which
        // writes the shelf) were never written, and an app killed then reopened the
        // comic where it was opened (FB-183). `saveMeta`'s debounce still bounds the writes.
        if snapshot.mangaChapterIndex != persisted.mangaChapterIndex
            || snapshot.mangaPage != persisted.mangaPage {
            return true
        }
        if snapshot.audioChapterIndex != persisted.audioChapterIndex {
            return true
        }
        if abs(snapshot.audioTimeSeconds - persisted.audioTimeSeconds) >= Self.minimumAudioTimeDeltaForMetadataWrite {
            return true
        }

        guard snapshot != persisted else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        let lastSave = lastPersistedPositionSaveUptimeByBook[bookId] ?? now
        return now - lastSave >= Self.maximumPositionMetadataWriteInterval
    }

    // MARK: - Writing the shelf
    //
    // Every write goes through `persistQueue`, in order. A debounced save — what a download's
    // chapter marks and the launch refresh's table-of-contents updates ask for, every few
    // seconds for as long as either runs — is written in the background: encoding 100 books
    // and a changed 2000-chapter list took 30–120ms on the main thread each time. An
    // immediate save (a source switch, a download's state change, the scene leaving the
    // foreground, an iCloud merge) is queued without the debounce, on the same queue, so it
    // lands after any write already in flight, and holds the app until it has. legado writes
    // its books and chapters through Room on its IO dispatcher for the same reason.
    /// Not private so a test can hold the queue and show what the main thread waits for.
    nonisolated static let persistQueue = DispatchQueue(label: "com.yuedu.library.persist", qos: .utility)
    /// Order of the writes handed to `persistQueue`; a write's bookkeeping is applied only if
    /// no later write's has been.
    private var persistSequence: UInt64 = 0
    private var lastAppliedPersistSequence: UInt64 = 0

    /// What the two files last received from this store. Read and written on `persistQueue`
    /// only, so a write sees the one before it even while that one's main-thread bookkeeping
    /// is still queued; the main thread sets it when it reads or writes the files itself.
    /// The lock is never contended (every access is on that one serial queue); it is what
    /// lets the compiler check that the queue's closures may share this object.
    private final class PersistedFiles: Sendable {
        private struct Contents {
            var shelfData: Data?
            var readingData: Data?
        }
        private let contents = OSAllocatedUnfairLock(initialState: Contents())
        var shelfData: Data? {
            get { contents.withLock { $0.shelfData } }
            set { contents.withLock { $0.shelfData = newValue } }
        }
        var readingData: Data? {
            get { contents.withLock { $0.readingData } }
            set { contents.withLock { $0.readingData = newValue } }
        }
    }
    private let persistedFiles = PersistedFiles()

    private struct MetadataWriteInput {
        enum Payload {
            case records(shelf: [ReadingBook], reading: [ReadingBook])
            case encoded(shelf: Data, reading: Data)
        }
        let payload: Payload
        let writesBlocked: Bool
        let readingWritesBlocked: Bool
        /// The records the shelf data describes, for the position bookkeeping.
        let records: [ReadingBook]
    }

    private struct MetadataWritten {
        var shelfData: Data?
        var readingData: Data?
    }

    private func persistMetadataIfChanged(inBackground: Bool) {
        keepBlockedFilesAsideAgain()
        persist(
            MetadataWriteInput(
                payload: .records(shelf: books, reading: records.filter { !$0.isInBookshelf }),
                writesBlocked: metadataWritesBlocked,
                readingWritesBlocked: readingRecordsWritesBlocked,
                records: records
            ),
            inBackground: inBackground
        )
    }

    func persistMetadata(_ data: Data, readingData: Data, inBackground: Bool) {
        keepBlockedFilesAsideAgain()
        persist(
            MetadataWriteInput(
                payload: .encoded(shelf: data, reading: readingData),
                writesBlocked: metadataWritesBlocked,
                readingWritesBlocked: readingRecordsWritesBlocked,
                records: records
            ),
            inBackground: inBackground
        )
        if inBackground { holdAppUntilQueuedWritesLand() }
    }

    private func persist(_ input: MetadataWriteInput, inBackground: Bool) {
        persistSequence &+= 1
        let sequence = persistSequence
        if inBackground {
            Self.persistQueue.async { [self] in
                let written = writeMetadata(input)
                DispatchQueue.main.async { self.noteMetadataWritten(written, from: input, sequence: sequence) }
            }
        } else {
            let written = Self.persistQueue.sync { writeMetadata(input) }
            noteMetadataWritten(written, from: input, sequence: sequence)
        }
    }

    /// Runs on `persistQueue`. Touches no store state beyond `chapterStore`, which has its own lock.
    nonisolated private func writeMetadata(_ input: MetadataWriteInput) -> MetadataWritten {
        let shelfData: Data?
        let readingData: Data?
        let files = persistedFiles
        switch input.payload {
        case .records(var shelf, var reading):
            if input.readingWritesBlocked {
                shelf = Self.carryingMovedBooks(shelf, movedTo: reading, from: files.shelfData, onShelf: true)
            }
            if input.writesBlocked {
                reading = Self.carryingMovedBooks(reading, movedTo: shelf, from: files.readingData, onShelf: false)
            }
            shelfData = Self.encodeShelf(shelf)
            readingData = Self.encodeShelf(reading)
        case .encoded(let shelf, let reading):
            // A sync's or a restore's shelf: applied only while both files may be written
            // (`syncAppliesAreStored`).
            shelfData = shelf
            readingData = reading
        }
        var written = MetadataWritten()
        SourcePerfTrace.span(
            "library.shelf.save",
            "books=\(input.records.count) bytes=\((written.shelfData?.count ?? 0) + (written.readingData?.count ?? 0)) main=\(Thread.isMainThread)",
            thresholdMs: 5
        ) {
            do {
                // Write the shelf first: a crash while promoting a reading record must
                // leave at least one durable copy. Loading gives shelf IDs precedence.
                if input.writesBlocked {
                    // What is on disk is the only copy of a shelf this launch could not read.
                    AppLogger.cache("Bookshelf metadata is unreadable and was not kept aside; leaving it as it is")
                } else {
                    // The lists go before the shelf that no longer carries them: a shelf moved out
                    // of an older build's file must not be written until its lists are on disk.
                    chapterStore.flush()
                    if let shelfData, shelfData != files.shelfData {
                        // A restore (iCloud, WebDAV) replaces the file from outside the store and
                        // reloads it afterwards. A write queued before that must not put the old
                        // shelf back over it: the file is only overwritten while it still holds
                        // what this store last wrote.
                        if Self.file(metadataFileURL, holds: files.shelfData) {
                            try shelfData.write(to: metadataFileURL, options: .atomic)
                            DiskWriteTally.record("shelf", reason: "shelf books=\(input.records.count)", bytes: shelfData.count)
                            files.shelfData = shelfData
                            written.shelfData = shelfData
                        } else {
                            AppLogger.cache("Bookshelf file changed outside the store; keeping it")
                        }
                    }
                }
                if input.readingWritesBlocked {
                    // What is on disk is the only copy of the books only read, which this launch could not read.
                    AppLogger.cache("Reading records are unreadable and were not kept aside; leaving them as they are")
                } else if let readingData, readingData != files.readingData {
                    try readingData.write(to: readingMetadataFileURL, options: .atomic)
                    DiskWriteTally.record("shelf", reason: "reading", bytes: readingData.count)
                    files.readingData = readingData
                    written.readingData = readingData
                }
            } catch {
                AppLogger.cache("Failed to write metadata: \(error)")
            }
        }
        return written
    }

    /// The books one of the two library files is written with while the other may not be
    /// written (`metadataWritesBlocked`, `readingRecordsWritesBlocked`). A book moves between
    /// them — a remote book taken off the shelf stays as a reading record, one read again goes
    /// back — and one that left this file (`old`, what it holds) for the other would be on
    /// disk nowhere. It stays in this one, as one of its books: the next launch finds it where
    /// it was before it moved, with its edits, and every other book here is saved as usual.
    nonisolated static func carryingMovedBooks(_ books: [ReadingBook], movedTo other: [ReadingBook],
                                               from old: Data?, onShelf: Bool) -> [ReadingBook] {
        // What this launch could not decode, it holds none of (`StoredFile.keepAside`).
        guard let old, let placements = placements(in: old) else { return books }
        let here = Set(books.map(\.id))
        let moved = other.compactMap { book -> ReadingBook? in
            guard let versionOf = placements[book.id], !here.contains(book.id) else { return nil }
            var book = book
            book.isInBookshelf = onShelf
            // As it stood in this file: a copy kept as another's version (`ShelfWorkMerger.keep`)
            // stays a shelf book of its own. Left a version on the shelf, the next merge of the
            // work's copies could make it a version of itself, which `delete` follows forever.
            book.versionOf = versionOf
            return book
        }
        return books + moved
    }

    private struct BookPlacement: Decodable {
        let id: UUID
        let versionOf: UUID?
    }

    /// Each book the file holds, with the book it is a version of.
    nonisolated private static func placements(in data: Data) -> [UUID: UUID?]? {
        do {
            let books = try JSONDecoder().decode([BookPlacement].self, from: data)
            return Dictionary(books.map { ($0.id, $0.versionOf) }, uniquingKeysWith: { first, _ in first })
        } catch {
            AppLogger.cache("Library file books could not be listed", context: ["error": "\(error)"])
            return nil
        }
    }

    nonisolated private static func file(_ url: URL, holds data: Data?) -> Bool {
        guard let data else { return !FileManager.default.fileExists(atPath: url.path) }
        return (try? Data(contentsOf: url)) == data
    }

    /// Main thread: records what the files now hold. A write that an immediate one has
    /// already overtaken changes nothing here; the files hold the later one.
    private func noteMetadataWritten(_ written: MetadataWritten, from input: MetadataWriteInput, sequence: UInt64) {
        guard sequence > lastAppliedPersistSequence else { return }
        lastAppliedPersistSequence = sequence
        if let shelfData = written.shelfData {
            markMetadataPersisted(shelfData, records: input.records, queueKnows: true)
            syncWidgetData()
        }
        if let readingData = written.readingData {
            lastPersistedReadingData = readingData
        }
    }

    /// - Parameter queueKnows: the write happened on `persistQueue`, which recorded it there.
    ///   Otherwise the queue is told asynchronously: it is serial, so every write handed to it
    ///   later sees this, and the main thread never waits for one in flight.
    private func notePersistedReadingData(_ data: Data, queueKnows: Bool = false) {
        lastPersistedReadingData = data
        guard !queueKnows else { return }
        let files = persistedFiles
        Self.persistQueue.async { files.readingData = data }
    }

    nonisolated private static func encodeShelf(_ books: [ReadingBook]) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(books)
    }

    private func encodeBooksMetadata() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            return try encoder.encode(books)
        } catch {
            AppLogger.error("Bookshelf metadata could not be encoded", error: error, context: ["books": books.count])
            return nil
        }
    }

    /// - Parameter records: the records `data` was encoded from — on a background write,
    ///   the store may have moved on by the time this runs.
    ///   `queueKnows`: see `notePersistedReadingData`. A background write's bookkeeping must
    ///   not tell the queue again: by the time it runs here a later write may already have
    ///   landed, and telling the queue the older bytes made the next write believe the file
    ///   had been replaced from outside, and skip it.
    private func markMetadataPersisted(_ data: Data, records: [ReadingBook], queueKnows: Bool = false) {
        lastPersistedMetadataData = data
        if !queueKnows {
            let files = persistedFiles
            Self.persistQueue.async { files.shelfData = data }
        }
        let now = ProcessInfo.processInfo.systemUptime
        lastPersistedPositionSnapshots = Dictionary(
            uniqueKeysWithValues: records.map { ($0.id, PersistedPositionSnapshot(book: $0)) }
        )
        lastPersistedPositionSaveUptimeByBook = Dictionary(
            uniqueKeysWithValues: records.map { ($0.id, now) }
        )
    }

    // MARK: - Widget Data Sync

    private static let widgetAppGroupID = "group.com.zhangruilin.yuedureader"
    private static let widgetDataKey = "widget_last_book"

    private func syncWidgetData() {
        guard let defaults = UserDefaults(suiteName: Self.widgetAppGroupID) else { return }
        guard let lastBook = books
            .sorted(by: { ($0.lastOpenedDate ?? $0.addedDate) > ($1.lastOpenedDate ?? $1.addedDate) })
            .first
        else {
            defaults.removeObject(forKey: Self.widgetDataKey)
            return
        }

        let entry = WidgetBookProgress(
            title: lastBook.title,
            author: lastBook.author,
            progress: min(1, max(0, lastBook.currentPosition)),
            coverImagePath: lastBook.coverImagePath,
            lastReadDate: lastBook.lastOpenedDate ?? lastBook.addedDate
        )

        if let data = try? JSONEncoder().encode(entry) {
            defaults.set(data, forKey: Self.widgetDataKey)
            WidgetCenter.shared.reloadTimelines(ofKind: "BookProgressWidget")
        }
    }

    /// Re-reads `books_meta.json` into memory. Used after an iCloud restore
    /// overwrites the file so the bookshelf reflects it without a relaunch.
    ///
    /// Waits for the writes already queued without holding the main thread behind them (it
    /// used to wait there).
    func reloadFromDisk() async {
        // Nothing of the shelf being replaced may be written over it: a pending save is
        // dropped, and a write already in flight finishes first (it keeps the restored
        // file, see `writeMetadata`).
        cancelPendingMetadataSave()
        await Self.queuedWritesLanded()
        // A save asked for while waiting would carry the shelf being replaced.
        cancelPendingMetadataSave()
        let shelfLoaded = loadMeta()
        let readingRecordsLoaded = loadReadingRecords()
        finishLoadingChapterLists(complete: shelfLoaded && readingRecordsLoaded)
    }

    /// Runs once the shelf and the reading records are read. Lists that came inside them —
    /// a file written before `chapterStore`, or by an older build since — are written out;
    /// a book whose summary is missing gets it back from its stored list; and when both
    /// files read completely, the lists of books that are in neither are removed.
    private func finishLoadingChapterLists(complete: Bool) {
        // A shelf without the summary has its lists on disk all the same: a backup restored
        // over it never carries the summary (`strippedForSync`), and a build from before it
        // drops the fields when it rewrites the file.
        var repaired = records
        var didRepair = false
        for index in repaired.indices where repaired[index].totalChapterNum == nil {
            let bookID = repaired[index].id
            guard chapterStore.hasStoredList(for: bookID),
                  let chapters = chapterStore.chapters(for: bookID) else { continue }
            repaired[index].applyChapterSummary(from: chapters)
            didRepair = true
        }
        if didRepair { records = repaired }
        recordsLoadedCompletely = complete
        if complete {
            let bookIDs = Set(records.map(\.id))
            chapterStore.removeChapters(notIn: bookIDs)
            importedMetadata.remove(notIn: bookIDs)
        }
        if didRepair || chapterStore.hasUnwrittenChanges { saveMetaImmediately() }
        #if os(iOS)
        // The metadata filler and TXT books are not on the Mac yet
        // (Technotes/MacAppPlan-2026-12-14.md).
        // Phase 3a-2: the covers the filler gave copies with none, for the shelf.
        Task { @MainActor [weak self] in await self?.refreshFilledCovers() }
        Task { @MainActor [weak self] in await self?.rereadTXTHeaders() }
        #endif
    }

    nonisolated static let txtHeadersReadKey = "yd_txt_headers_read"

    /// Whether the shelf is known to be complete: the file decoded, or there is no shelf
    /// file yet. A file that exists but does not decode leaves the shelf empty, and that
    /// must not be taken to mean the user has no books.
    ///
    /// Whether the file may be written is decided afresh on every load: a restore
    /// (`reloadFromDisk`) may bring a readable file.
    @discardableResult
    private func loadMeta() -> Bool {
        metadataWritesBlocked = false
        shelfBytesToKeep = nil
        let shelfFileExists: Bool
        // Prefer the file-based store.
        switch StoredFile.readBytes(metadataFileURL, named: "Bookshelf metadata") {
        case .missing:
            shelfFileExists = false
        case .unreadable:
            // Not even the bytes are in hand, so nothing may be written over them.
            shelfFileExists = true
            metadataWritesBlocked = true
        case .read(let data):
            shelfFileExists = true
            do {
                let losses = DecodeLosses()
                let decoded = try SourcePerfTrace.span("library.shelf.load", "bytes=\(data.count)", thresholdMs: 5) {
                    try JSONDecoder().recordingLosses(into: losses).decode([ReadingBook].self, from: data)
                }
                records = Self.sanitizingInlineChapterURLs(decoded)
                markMetadataPersisted(data, records: records)
                if !losses.isEmpty {
                    // The next save would write the left-out values out of the file.
                    metadataWritesBlocked = !keepAsideAfterLosses(losses, data: data, of: metadataFileURL,
                                                                 named: "Bookshelf metadata")
                    if metadataWritesBlocked { shelfBytesToKeep = data }
                }
                return true
            } catch {
                // The shelf opens empty when this happens, and nothing on screen says why.
                AppLogger.error(
                    "Bookshelf metadata could not be decoded",
                    error: error,
                    context: ["file": metadataFileURL.lastPathComponent]
                )
                metadataWritesBlocked = !StoredFile.keepAside(data, of: metadataFileURL, named: "Bookshelf metadata")
                if metadataWritesBlocked {
                    shelfBytesToKeep = data
                } else {
                    // The bytes are safe in their copy, so the file may be written over:
                    // the write queue is told what it holds now.
                    let files = persistedFiles
                    Self.persistQueue.async { files.shelfData = data }
                }
            }
        }

        // One-time migration: pull legacy data out of UserDefaults, write to disk,
        // then remove the UserDefaults entry so it no longer inflates the plist.
        if let data = UserDefaults.standard.data(forKey: legacyMetaKey) {
            let decoded: [ReadingBook]
            do {
                decoded = try JSONDecoder().decode([ReadingBook].self, from: data)
            } catch {
                // Left where it is: a later build that reads it can still move it.
                AppLogger.error("Legacy bookshelf in UserDefaults could not be decoded", error: error,
                                context: ["bytes": data.count])
                return !shelfFileExists
            }
            records = Self.sanitizingInlineChapterURLs(decoded)
            // The UserDefaults copy is the only one: it stays until a write lands.
            guard !metadataWritesBlocked, let migrated = encodeBooksMetadata() else { return true }
            chapterStore.flush()
            do {
                try migrated.write(to: metadataFileURL, options: .atomic)
                markMetadataPersisted(migrated, records: records)
            } catch {
                AppLogger.error("Legacy bookshelf could not be written to its file", error: error,
                                context: ["file": metadataFileURL.lastPathComponent])
                return true
            }
            UserDefaults.standard.removeObject(forKey: legacyMetaKey)
            return true
        }
        return !shelfFileExists
    }

    /// A library file whose bytes could not be copied aside at load — the disk was full — is
    /// tried again before each write: space freed since lets this launch's edits be stored,
    /// with the old bytes beside the file, as a load that could copy them leaves it. A file
    /// whose bytes could not be read at all is not: nothing of it is in hand to copy.
    private func keepBlockedFilesAsideAgain() {
        if metadataWritesBlocked, let data = shelfBytesToKeep,
           StoredFile.keepAside(data, of: metadataFileURL, named: "Bookshelf metadata") {
            metadataWritesBlocked = false
            shelfBytesToKeep = nil
            // The file still holds these bytes: nothing was written over it while blocked.
            let files = persistedFiles
            Self.persistQueue.async { files.shelfData = data }
        }
        if readingRecordsWritesBlocked, let data = readingBytesToKeep,
           StoredFile.keepAside(data, of: readingMetadataFileURL, named: "Remote reading records") {
            readingRecordsWritesBlocked = false
            readingBytesToKeep = nil
            notePersistedReadingData(data)
        }
    }

    /// Keeps a library file aside when its records decoded with values left out
    /// (`DecodeLosses`): its next save would write them out of the file. Returns whether the
    /// file may be written.
    private func keepAsideAfterLosses(_ losses: DecodeLosses, data: Data, of url: URL, named name: String) -> Bool {
        let fields = losses.all
        AppLogger.error("\(name) decoded with values left out", context: [
            "file": url.lastPathComponent, "count": fields.count, "fields": fields.prefix(20).joined(separator: ","),
        ])
        return StoredFile.keepAside(data, of: url, named: name)
    }

    /// Whether every reading-only record is known: the file decoded, or there is none.
    ///
    /// A file that exists but does not decode is kept aside before anything writes over it,
    /// as the shelf is; one whose bytes cannot be read or kept is not written this launch.
    /// Decided afresh on every load: a restore (`reloadFromDisk`) may bring a readable file.
    @discardableResult
    private func loadReadingRecords() -> Bool {
        readingRecordsWritesBlocked = false
        readingBytesToKeep = nil
        let data: Data
        switch StoredFile.readBytes(readingMetadataFileURL, named: "Remote reading records") {
        case .missing:
            return true
        case .unreadable:
            // Not even the bytes are in hand, so nothing may be written over them.
            readingRecordsWritesBlocked = true
            return false
        case .read(let bytes):
            data = bytes
        }
        do {
            let losses = DecodeLosses()
            let decoded = Self.sanitizingInlineChapterURLs(
                try JSONDecoder().recordingLosses(into: losses).decode([ReadingBook].self, from: data)
            )
            let shelfIDs = Set(records.map(\.id))
            records.append(contentsOf: decoded.filter { !$0.isInBookshelf && !shelfIDs.contains($0.id) })
            notePersistedReadingData(data)
            if !losses.isEmpty {
                readingRecordsWritesBlocked = !keepAsideAfterLosses(losses, data: data, of: readingMetadataFileURL,
                                                                   named: "Remote reading records")
                if readingRecordsWritesBlocked { readingBytesToKeep = data }
            }
            return true
        } catch {
            AppLogger.error(
                "Remote reading records could not be decoded",
                error: error,
                context: ["file": readingMetadataFileURL.lastPathComponent]
            )
            readingRecordsWritesBlocked = !StoredFile.keepAside(
                data, of: readingMetadataFileURL, named: "Remote reading records"
            )
            if readingRecordsWritesBlocked {
                readingBytesToKeep = data
            } else {
                // The bytes are safe in their copy, so the file may be written over: the
                // write queue is told what it holds now.
                notePersistedReadingData(data)
            }
            return false
        }
    }

    /// Queues the reading records' write ahead of the shelf save that follows it: a record
    /// taken off the shelf is in the reading file before the shelf file stops listing it.
    /// The caller's `saveMetaImmediately()` holds the app until both have landed. It used to
    /// wait for the write on the main thread, behind every write already queued.
    private func persistReadingRecords() {
        keepBlockedFilesAsideAgain()
        guard !readingRecordsWritesBlocked else {
            AppLogger.cache("Reading records are unreadable and were not kept aside; leaving them as they are")
            return
        }
        let reading = records.filter { !$0.isInBookshelf }
        let files = persistedFiles
        let url = readingMetadataFileURL
        // While the shelf may not be written, a book that left these records for it stays
        // here (`carryingMovedBooks`), against the file as the writes queued before this one
        // leave it.
        if metadataWritesBlocked {
            let shelf = books
            Self.persistQueue.async { [self] in
                let kept = Self.carryingMovedBooks(reading, movedTo: shelf, from: files.readingData, onShelf: false)
                let data: Data
                do {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.sortedKeys]
                    data = try encoder.encode(kept)
                } catch {
                    AppLogger.error("Remote reading records could not be saved", error: error)
                    return
                }
                guard data != files.readingData else { return }
                writeReadingRecords(data, to: url, files: files)
            }
            return
        }
        let data: Data
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            data = try encoder.encode(reading)
        } catch {
            AppLogger.error("Remote reading records could not be saved", error: error)
            return
        }
        guard data != lastPersistedReadingData else { return }
        Self.persistQueue.async { [self] in
            guard data != files.readingData else { return }
            writeReadingRecords(data, to: url, files: files)
        }
    }

    /// On `persistQueue`.
    nonisolated private func writeReadingRecords(_ data: Data, to url: URL, files: PersistedFiles) {
        do {
            try data.write(to: url, options: .atomic)
            files.readingData = data
            DispatchQueue.main.async { self.lastPersistedReadingData = data }
        } catch {
            AppLogger.error("Remote reading records could not be saved", error: error)
        }
    }

    /// Cleans the chapter URLs of lists read from inside a shelf file: replaces URLs
    /// containing HTML markup with sanitized href values. Lists written by `chapterStore`
    /// passed through here on their way out of the shelf, or came from a current parser.
    nonisolated private static func sanitizingInlineChapterURLs(_ books: [ReadingBook]) -> [ReadingBook] {
        books.map { book in
            guard book.isOnline, var chapters = book.onlineChapters else { return book }
            var bookChanged = false
            for j in chapters.indices {
                let original = chapters[j].url
                let sanitized = OnlineChapterRef.sanitizeExtractedURL(original)
                if sanitized != original {
                    chapters[j].url = sanitized
                    bookChanged = true
                }
            }
            guard bookChanged else { return book }
            var sanitized = book
            sanitized.onlineChapters = chapters
            return sanitized
        }
    }
}

// MARK: - 快取管理's covers

extension ReadingBook {
    /// The cover this book shows is downloaded from its own `coverUrl`
    /// (`BookStore.downloadCover`), so 快取管理 may delete the file and the book fetches it
    /// back. Only an online book's: an imported book's cover came out of its file, and a
    /// remote-library copy, which is not an online book, draws its address with the catalog's
    /// session (`BookshelfCoverPlan`).
    var downloadsItsCover: Bool {
        isOnline && coverUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }
}
