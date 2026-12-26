import Foundation

// MARK: - Auto-Update Latest Chapters

/// When the last automatic "check for new chapters" ran, kept across launches.
///
/// It used to be a static in memory, so every cold launch re-walked every online book's
/// table of contents however recently the last launch had — the field timeline showed two
/// full refreshes (and two 90 s CPU exceptions) seven minutes apart, one per launch.
struct AutoRefreshThrottle {
    static let defaultsKey = "yd_last_auto_chapter_refresh"
    let defaults: UserDefaults
    let minimumInterval: TimeInterval

    /// True, and records `now`, when the last refresh is older than the interval. A stored
    /// time in the future (the clock was moved back) does not block refreshing forever.
    func consume(now: Date = Date()) -> Bool {
        if let last = defaults.object(forKey: Self.defaultsKey) as? Date,
           last <= now, now.timeIntervalSince(last) < minimumInterval {
            return false
        }
        defaults.set(now, forKey: Self.defaultsKey)
        return true
    }
}

/// At most one "check for new chapters" pass at a time.
///
/// A pass walks every online book's table of contents a few at a time, so on a large shelf it
/// outlives the throttle window: on 3.0.0 (140) a 258-book shelf took 25–67 min from start to
/// end (suspensions included), and every return to the foreground after five minutes started
/// another pass beside the running one — five at once, each refetching the same lists.
@MainActor
final class ChapterRefreshPass {
    private var running: Task<Void, Never>?

    /// Runs `pass` when none is running and `admit` allows it. While one runs, nothing new
    /// starts: an automatic check returns at once, the running pass already covers it; a
    /// pull-to-refresh (`waitForRunning`) waits for that pass, so its spinner lasts until the
    /// check it asked for is done.
    func run(
        waitForRunning: Bool,
        admit: () -> Bool = { true },
        _ pass: @escaping @Sendable () async -> Void
    ) async {
        if let running {
            if waitForRunning { await running.value }
            return
        }
        guard admit() else { return }
        // Detached: the walk stays off the main thread, at the caller's priority (`.utility`
        // for the automatic check, so a chapter the reader opens is not queued behind it).
        let task = Task.detached(priority: Task.currentPriority) { await pass() }
        running = task
        await task.value
        running = nil
    }
}

enum ChapterUpdater {
    @MainActor private static let pass = ChapterRefreshPass()

    /// Returns true (and records the time) when an automatic refresh is allowed
    /// under the throttle window; false when one ran too recently. Manual
    /// pull-to-refresh bypasses it.
    @MainActor private static func consumeAutoRefreshAllowance() -> Bool {
        AutoRefreshThrottle(defaults: .standard, minimumInterval: AppConfig.autoRefreshMinInterval).consume()
    }

    /// Scans all online books on the bookshelf and refreshes their table of contents (adds new chapters).
    /// - Parameter auto: `true` for launch / foreground refreshes (throttled by
    ///   `AppConfig.autoRefreshMinInterval`); `false` for explicit pull-to-refresh,
    ///   which always runs. Either way only one pass runs at a time (`ChapterRefreshPass`).
    @MainActor static func refreshAll(bookStore: BookStore, auto: Bool = false) async {
        await pass.run(waitForRunning: !auto, admit: { !auto || consumeAutoRefreshAllowance() }) {
            await refreshEveryOnlineBook(bookStore: bookStore, auto: auto)
        }
    }

    private static func refreshEveryOnlineBook(bookStore: BookStore, auto: Bool) async {
        // Every refreshed book looks its source up on the main thread; wait for the library
        // read here, off it, rather than there. Without it only a module's book can be asked.
        let sourcesAreRead = await BookSourceStore.shared.readIfNeeded()
        let onlineBooks = await MainActor.run {
            bookStore.books.filter { $0.isOnline && (sourcesAreRead || $0.module != nil) }
        }
        guard !onlineBooks.isEmpty else { return }
        // Bracketed in the Crashlytics log: a hang, CPU or disk-write report that arrives
        // during or after it shows the refresh was running and how big it was.
        let started = SourcePerfTrace.now
        CrashContext.breadcrumb("refresh.all start books=\(onlineBooks.count) auto=\(auto)")
        defer {
            CrashContext.breadcrumb(
                "refresh.all end books=\(onlineBooks.count) ms=\(Int((SourcePerfTrace.now - started) * 1000))"
            )
        }

        // legado-E / MD3: each listening source among the refreshed books hears the refresh start
        // and end (`SourceCallBack.START_SHELF_REFRESH` / `END_SHELF_REFRESH`).
        await MainActor.run { SourceCallBackService.notifyShelfRefresh(.startShelfRefresh, books: onlineBooks) }

        let maxConcurrentTasks = AppConfig.startupRefreshMaxConcurrentTasks
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<min(maxConcurrentTasks, onlineBooks.count) {
                group.addTask {
                    await refreshBook(book: onlineBooks[i], bookStore: bookStore)
                }
            }
            
            var index = maxConcurrentTasks
            for await _ in group {
                if index < onlineBooks.count {
                    let nextBook = onlineBooks[index]
                    group.addTask {
                        await refreshBook(book: nextBook, bookStore: bookStore)
                    }
                    index += 1
                }
            }
        }
        await MainActor.run { SourceCallBackService.notifyShelfRefresh(.endShelfRefresh, books: onlineBooks) }
    }

    private static func refreshBook(book: ReadingBook, bookStore: BookStore) async {
        do {
            let needInfoRefresh = (book.tocURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                || (book.totalChapterNum ?? 0) == 0
            _ = try await bookStore.refreshOnlineBookMetadata(
                bookId: book.id,
                forceInfoRefresh: needInfoRefresh,
                bookSourceFetcher: AppDependencies.live.bookSourceFetcher,
                offlineChapterStore: AppDependencies.live.offlineChapterStore,
                positionStore: AppDependencies.live.readingPositionStore
            )
        } catch {
            AppLogger.network(
                "Failed to auto-update book TOC",
                error: error,
                context: ["bookId": book.id.uuidString, "title": book.title]
            )
        }
    }
}
