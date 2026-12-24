import Foundation

/// The single cross-source "find this exact book in every enabled source" fan-out.
///
/// 換源 and 封面搜索 ask the same question of the same sources — Legado runs both
/// through `WebBook.searchBookAwait` for the same reason — so the search lives
/// here and each screen only decides what to do with the origins it receives.
/// A second copy of this loop is how the two would drift apart on matching,
/// dedup, timeout and health accounting.
///
/// Results stream per source rather than arriving as one array: a shelf with 400+
/// sources takes minutes to exhaust, and both screens fill in as matches arrive.
@MainActor
enum BookOriginSearchService {

    /// How a fan-out ended. Only `.completed` saw every source: a result cut short by
    /// `shouldStop` (搜索自動暫停) or by cancellation is partial and must not be cached as
    /// the book's full origin list (feedback #16: a 10-result pause was reused for 5 days).
    enum Outcome: Equatable {
        case completed
        case stopped
        case cancelled
    }

    /// Runs the fan-out until every source has answered, `shouldStop` reports that
    /// enough matches are in (搜索自動暫停), or the surrounding task is cancelled.
    ///
    /// - Parameters:
    ///   - title: the book's title; also the search query, as Legado does.
    ///   - author: used for same-book matching only, and only when `matchesAuthor`.
    ///   - matchesAuthor: keep only results whose author is compatible with `author`
    ///     (`SearchBook.isLikelySameBook`). Off for 換源: Legado's `ChangeBookSourceViewModel`
    ///     keeps every result with the book's name and compares the author only when the
    ///     reader turns on 校验作者, which is off by default. 換源 used to compare it always,
    ///     and a source that writes the author differently was never offered. On for
    ///     封面搜索 (Legado's `ChangeCoverViewModel` requires name and author) and the
    ///     metadata filler.
    ///   - secondsPerSource: how long one source may take; Legado gives 換源 and 封面搜索
    ///     60 s each (`NetworkSearchSettings.changeSourceSecondsPerSource`).
    ///   - concurrency: active sources at a time (網路設定 → 搜索並發數).
    ///   - excludingOriginKey: an origin to hide — 換源 excludes the one in use.
    ///   - sourceFilter: decides whether a source is worth querying at all;
    ///     封面搜索 skips sources whose search rule has no cover field.
    ///   - matchesPartOfTitle: also keep a book whose name contains `title`: 換源 under a name the
    ///     reader typed, which may be the part every source agrees on (feedback #258).
    ///   - requiresAuthor: keep only results whose source gave an author, so title and author
    ///     both match (the design's level B; the metadata filler, Phase 3b).
    ///   - shouldStop: given the running match count, returns true to stop early.
    ///   - onBatch: one source's matches, already deduped, on the main actor.
    ///   - onSourceAnswered: called for each source that answered within its time, matches
    ///     or not, so a caller can tell "nobody has it" from "nobody answered".
    ///   - onSourceFinished: called for each source that is done, answered, timed out or
    ///     failed alike — Legado's 换源 progress counts every finished source.
    @discardableResult
    static func stream(
        title: String,
        author: String,
        sources: [BookSource],
        concurrency: Int,
        fetcher: BookSourceFetching,
        excludingOriginKey: String? = nil,
        sourceFilter: ((BookSource) -> Bool)? = nil,
        matchesAuthor: Bool = false,
        matchesPartOfTitle: Bool = false,
        secondsPerSource: UInt64 = NetworkSearchSettings.changeSourceSecondsPerSource,
        requiresAuthor: Bool = false,
        shouldStop: (Int) -> Bool = { _ in false },
        onSourceAnswered: () -> Void = {},
        onSourceFinished: () -> Void = {},
        onBatch: ([BookOrigin]) -> Void
    ) async -> Outcome {
        let queried = sourceFilter.map { filter in sources.filter(filter) } ?? sources
        guard !queried.isEmpty else { return Task.isCancelled ? .cancelled : .completed }

        var seenOriginKeys = Set<String>()
        var emittedCount = 0
        var stopped = false
        // Folded once: each fold runs ICU transforms (4d).
        let target = SearchWorkKeys(name: title, author: author)

        await withTaskGroup(of: [OnlineBook]?.self) { group in
            var nextSourceIndex = 0
            let activeLimit = min(max(concurrency, 1), queried.count)

            func enqueueNextSource() {
                guard nextSourceIndex < queried.count else { return }
                let source = queried[nextSourceIndex]
                nextSourceIndex += 1
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    return await searchSourceWithTimeout(
                        query: title,
                        bookTitle: title,
                        bookAuthor: author,
                        matchesAuthor: matchesAuthor,
                        matchesPartOfTitle: matchesPartOfTitle,
                        source: source,
                        bookSourceFetcher: fetcher,
                        seconds: secondsPerSource
                    )
                }
            }

            for _ in 0..<activeLimit {
                enqueueNextSource()
            }

            while let list = await group.next() {
                if Task.isCancelled { break }
                onSourceFinished()
                guard let list else {
                    // Timed out or failed: its slot goes to the next source.
                    enqueueNextSource()
                    continue
                }
                onSourceAnswered()
                var shouldPause = false
                // Collect the whole source's matches and hand them over once:
                // per-book callbacks re-published (and re-diffed) the caller's
                // list for every single origin.
                var batchOrigins: [BookOrigin] = []
                for ob in list {
                    if requiresAuthor && ob.author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                    guard isSameBook(
                        target, SearchWorkKeys(name: ob.name, author: ob.author),
                        matchesAuthor: matchesAuthor, matchesPartOfTitle: matchesPartOfTitle
                    ) else { continue }
                    // Dedup only the same source + URL. Aggregation channels from
                    // different sources may share a URL but remain distinct rules.
                    let originKey = ChangeSourceCache.originKey(
                        sourceId: ob.sourceId, bookUrl: ob.bookUrl)
                    if !originKey.isEmpty {
                        if originKey == excludingOriginKey { continue }
                        guard seenOriginKeys.insert(originKey).inserted else { continue }
                    }
                    batchOrigins.append(
                        BookOrigin(
                            sourceId: ob.sourceId,
                            sourceName: ob.sourceName,
                            bookUrl: ob.bookUrl,
                            tocUrl: ob.tocUrl,
                            coverUrl: ob.coverUrl,
                            intro: ob.intro,
                            lastChapter: ob.lastChapter,
                            wordCount: ob.wordCount,
                            kind: ob.kind,
                            runtimeVariables: ob.runtimeVariables,
                            author: ob.author,
                            infoHtml: ob.infoHtml,
                            bookName: ob.name
                        )
                    )
                    if shouldStop(emittedCount + batchOrigins.count) {
                        shouldPause = true
                        break
                    }
                }
                if !batchOrigins.isEmpty {
                    emittedCount += batchOrigins.count
                    onBatch(batchOrigins)
                    // Asked again after the batch is handed over: a caller deciding by what
                    // the matches carry (the metadata filler stops at a description) knows
                    // only now.
                    if shouldStop(emittedCount) { shouldPause = true }
                }
                if shouldPause {
                    stopped = true
                    group.cancelAll()
                    break
                }
                enqueueNextSource()
            }
        }
        if stopped { return .stopped }
        return Task.isCancelled ? .cancelled : .completed
    }

    /// The book's name, compared folded (`SearchWorkKeys`: 三體／三体 are one name), and with
    /// `matchesAuthor` its author too. Legado compares the name as written; folding it keeps a
    /// source that writes the other script, which Legado would miss.
    nonisolated static func isSameBook(
        _ target: SearchWorkKeys, _ candidate: SearchWorkKeys, matchesAuthor: Bool,
        matchesPartOfTitle: Bool = false
    ) -> Bool {
        if matchesPartOfTitle {
            guard !target.title.isEmpty, candidate.title.contains(target.title) else { return false }
            guard matchesAuthor else { return true }
            return target.author.isEmpty || candidate.author.isEmpty
                || WorkMatchKey.compatible(target.author, candidate.author)
        }
        guard matchesAuthor else { return !target.title.isEmpty && target.title == candidate.title }
        return SearchBook.isLikelySameBook(target, candidate)
    }

    /// One source's search, abandoned after `seconds`. A source that never answers
    /// must not hold an active slot for the whole session.
    nonisolated static func searchSourceWithTimeout(
        query: String,
        bookTitle: String,
        bookAuthor: String,
        matchesAuthor: Bool,
        matchesPartOfTitle: Bool = false,
        source: BookSource,
        bookSourceFetcher: BookSourceFetching,
        seconds: UInt64
    ) async -> [OnlineBook]? {
        let startedAt = ProcessInfo.processInfo.systemUptime
        // Folded once per source, off the main actor; the filter runs per parsed item.
        let target = SearchWorkKeys(name: bookTitle, author: bookAuthor)
        let books: [OnlineBook]? = await withTaskGroup(of: [OnlineBook]?.self) { group in
            group.addTask {
                // Early filter (Legado BookList idea): reject non-matching items
                // right after their name/author rules run, so the remaining field
                // rules (cover/intro/kind/wordCount/lastChapter/bookUrl) are never
                // evaluated — both callers only keep exact same-book candidates.
                do {
                    return try await bookSourceFetcher.search(
                        query: query,
                        in: source,
                        earlyFilter: { name, author in
                            isSameBook(
                                target, SearchWorkKeys(name: name, author: author),
                                matchesAuthor: matchesAuthor, matchesPartOfTitle: matchesPartOfTitle
                            )
                        }
                    )
                } catch {
                    // A failed source still answers nil (its slot goes to the next source),
                    // but the reason is logged so a device can tell "failed" from "slow".
                    // Cancellation is the timeout or the caller stopping, not a failure.
                    if !(error is CancellationError) && !Task.isCancelled {
                        AppLogger.network(
                            "⟐ origin search failed",
                            error: error,
                            context: ["source": source.bookSourceName, "url": source.bookSourceUrl]
                        )
                    }
                    return nil
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        if books != nil {
            // Feed the response-time EMA so the 換源 list can rank fast sources first.
            let elapsedMs = (ProcessInfo.processInfo.systemUptime - startedAt) * 1000
            let sourceId = source.id
            await MainActor.run {
                SourceHealthStore.shared.recordSuccess(sourceId, responseMs: elapsedMs)
            }
        }
        return books
    }
}
