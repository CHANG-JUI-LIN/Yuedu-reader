import Combine
import Foundation
import Observation

/// An online book's chapters in a reader window: fetched as the reader comes to them, with the ones
/// around, and handed to the engine as they arrive. The fetching, its cache and its limits are the
/// iOS reader's own (`ReaderViewModel`); what the reader does about an outcome follows
/// `ReaderView+OnlineChapterLoading`.
@MainActor
@Observable
final class MacReaderOnlineChapters {
    /// Why a chapter did not load, by chapter: the page says so in its place.
    private(set) var failures: [Int: String] = [:]

    @ObservationIgnored private let record: MacReadingRecord
    @ObservationIgnored private let engine: BrowserLayoutPageEngine
    @ObservationIgnored private weak var session: MacReaderSession?
    @ObservationIgnored let chapters = ReaderViewModel()
    @ObservationIgnored private let dependencies = AppDependencies.live
    /// The chapter the reader is in.
    @ObservationIgnored private var current: Int?
    @ObservationIgnored private var states: [Int: ChapterLoadState] = [:]
    /// Chapters whose text is to replace the one laid out: fetched again on purpose.
    @ObservationIgnored private var replaced: Set<Int> = []
    /// Chapters fetched again once because they said ready with nothing to read.
    @ObservationIgnored private var recovered: Set<Int> = []
    /// 更新目錄 is under way.
    @ObservationIgnored private(set) var isRefreshingContents = false
    /// Chapters that failed since the contents list was last known good.
    @ObservationIgnored private var failedSinceContentsCheck: Set<Int> = []
    @ObservationIgnored private var observation: AnyCancellable?

    init(record: MacReadingRecord, engine: BrowserLayoutPageEngine, session: MacReaderSession) {
        self.record = record
        self.engine = engine
        self.session = session
        observation = chapters.$chapterStates.sink { [weak self] states in
            // Sent before the value is in place.
            Task { @MainActor in self?.statesChanged(to: states) }
        }
    }

    func failure(of chapter: Int) -> String? { failures[chapter] }

    /// The source the book is read from, when it asks its readers to sign in.
    var sourceToSignIn: BookSource? {
        guard let id = record.book?.bookSourceId, let source = BookSourceStore.shared.sources.first(where: { $0.id == id }),
              !source.loginUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return source
    }

    /// The source, when what `chapter` failed for is likely the device id it was not given.
    func sourceMissingDeviceID(for chapter: Int) -> BookSource? {
        guard let message = failures[chapter], let source = AndroidIdentityRecovery.source(withId: record.book?.bookSourceId),
              AndroidIdentityRecovery.canRepair(source, failureMessage: message) else { return nil }
        return source
    }

    // MARK: - Fetching

    /// The reader is in `chapter` now: it is fetched unless it is at hand, then the ones around it.
    func enter(_ chapter: Int) {
        guard chapter != current else { return }
        current = chapter
        fetch(chapter)
    }

    /// Fetches `chapter` to be read aloud, unless it is at hand.
    /// - Returns: whether its text is there.
    func bring(_ chapter: Int) async -> Bool {
        if chapters.isChapterContentAvailable(at: chapter) { return true }
        fetch(chapter, priority: .jump)
        // The first value is how the chapter stood before it was asked for.
        for await states in chapters.$chapterStates.dropFirst().values {
            switch states[chapter] {
            case .ready:
                // Told a turn before `hasArrived` hands it to the engine.
                _ = await ReaderChapterContentUpdate.available.supply(to: engine, chapterIndex: chapter)
                return true
            case .failed: return false
            case .cancelled where chapter != current: fetch(chapter, priority: .jump)
            default: continue
            }
        }
        return false
    }

    /// 重試: the chapter's bad copy goes, and it is fetched again whatever failed before.
    func retry(_ chapter: Int, reason: ChapterRetryLog.Reason = .userTapped) {
        recovered.remove(chapter)
        ChapterRetryLog.record(reason, chapter: chapter, bookId: record.bookID.uuidString)
        Task {
            // The book's run of failures is over: the reader asked again.
            await dependencies.chapterFetcher.resetFailureBudget(for: record.bookID)
            record.library.clearAutomaticQuarantine(bookId: record.bookID)
            fetchAgain(chapter)
        }
    }

    /// 提供裝置識別碼並重試.
    func giveDeviceID(to source: BookSource, andRetry chapter: Int) {
        AndroidIdentityRecovery.enable(source)
        retry(chapter, reason: .androidIdentityEnabled)
    }

    /// Fetches `chapter` anew, over the copy at hand.
    func fetchAgain(_ chapter: Int) {
        replaced.insert(chapter)
        dependencies.bookSourceFetcher.clearChapterCache(bookId: record.bookID, chapterIndex: chapter)
        record.library.clearCachedChapter(bookId: record.bookID, chapterIndex: chapter)
        chapters.resetChapterState(for: chapter)
        failures[chapter] = nil
        fetch(chapter, priority: .jump)
    }

    /// The chapter's text in the cache is another one now (只換本章, a new 淨化 rule): it is laid out again.
    func textReplaced(in chapter: Int) {
        replaced.insert(chapter)
        chapters.resetChapterState(for: chapter)
        fetch(chapter, priority: .jump)
    }

    /// 移除下載 emptied the cache under the open book: what is on the page is fetched again.
    func cacheWasCleared() {
        replaced.formUnion(0..<(record.book?.onlineChapters?.count ?? 0))
        chapters.resetAllChapterStates()
        recovered.removeAll()
        if let current { fetch(current, priority: .jump) }
    }

    /// The window closed the book: what is still on its way for it stops. Its downloads go on.
    func close() {
        observation = nil
        chapters.readerClosed()
        let (chapters, id) = (chapters, record.bookID)
        Task { await chapters.cancelAll(for: id) }
    }

    private func fetch(_ chapter: Int, priority: ChapterFetchPriority = .immediate) {
        guard let book = record.book else { return }
        // A chapter already at hand publishes no change, and its neighbours are still wanted.
        let wasReady = chapters.chapterState(for: chapter) == .ready
        Task {
            await chapters.ensureChapterReady(book: book, chapterIndex: chapter, priority: priority, store: record.library)
            if wasReady, chapters.chapterState(for: chapter) == .ready { fetchNeighbours(of: chapter) }
        }
    }

    private func fetchNeighbours(of chapter: Int) {
        guard chapter == current, let book = record.book else { return }
        Task { await chapters.prefetchAround(book: book, center: chapter, store: record.library) }
    }

    // MARK: - Outcomes

    private func statesChanged(to newStates: [Int: ChapterLoadState]) {
        let old = states
        states = newStates
        for (chapter, state) in newStates where old[chapter] != state {
            switch state {
            case .ready:
                failedSinceContentsCheck.removeAll()
                fetchNeighbours(of: chapter)
                hasArrived(chapter)
            case .failed(let message):
                hasFailed(chapter, message: message)
            case .cancelled:
                // Nothing answered: the chapter on the page is still wanted.
                if chapter == current {
                    ChapterRetryLog.record(.fetchCancelled, chapter: chapter, bookId: record.bookID.uuidString, detail: "waiter=reader")
                    fetch(chapter, priority: .jump)
                }
            case .idle, .loading:
                failures[chapter] = nil
            }
        }
    }

    private func hasArrived(_ chapter: Int) {
        guard chapters.isChapterContentAvailable(at: chapter) else {
            // Ready, with nothing to read: fetched again once, and then it is a failure.
            if recovered.insert(chapter).inserted {
                ChapterRetryLog.record(.cacheInconsistent, chapter: chapter, bookId: record.bookID.uuidString,
                                       detail: "state=.ready but nothing readable on disk")
                fetchAgain(chapter)
            } else {
                failures[chapter] = "資料不一致，請點擊重試"
                session?.chapterOutcomeChanged()
            }
            return
        }
        recovered.remove(chapter)
        failures[chapter] = nil
        let update: ReaderChapterContentUpdate = replaced.remove(chapter) == nil ? .available : .replaced
        Task {
            // The engine reports the chapter once it is laid out, and the page follows.
            _ = await update.supply(to: engine, chapterIndex: chapter)
            session?.chapterOutcomeChanged()
        }
    }

    private func hasFailed(_ chapter: Int, message: String) {
        failures[chapter] = message
        session?.chapterOutcomeChanged()
        failedSinceContentsCheck.insert(chapter)
        guard StaleTOCSuspicion.decide(distinctFailedChapters: failedSinceContentsCheck.count, alreadyRevalidated: session?.hasCheckedContents != false)
                == .revalidateTableOfContents else { return }
        checkContents()
    }

    /// Several chapters failed: the contents list may hold addresses the site no longer has. It is
    /// read again, once per reading, and the chapters are fetched from the new one.
    private func checkContents() {
        session?.hasCheckedContents = true
        AppLogger.network("Several chapters failed: reading the contents list again",
                          context: ["bookId": record.bookID.uuidString, "failedChapters": failedSinceContentsCheck.count])
        Task {
            do {
                try await refreshContents()
            } catch {
                AppLogger.network("Contents list could not be read again", error: error, context: ["bookId": record.bookID.uuidString])
            }
        }
    }

    /// 更新目錄: the book's information and contents, from its source. The book is opened again on
    /// the new list, and fetches the reader's chapter from it.
    func refreshContents() async throws {
        isRefreshingContents = true
        defer { isRefreshingContents = false }
        _ = try await record.library.refreshOnlineBookMetadata(
            bookId: record.bookID, forceInfoRefresh: true, bookSourceFetcher: dependencies.bookSourceFetcher,
            offlineChapterStore: dependencies.offlineChapterStore, positionStore: dependencies.readingPositionStore
        )
        await dependencies.chapterFetcher.resetFailureBudget(for: record.bookID)
        await session?.contentsChanged()
    }
}
