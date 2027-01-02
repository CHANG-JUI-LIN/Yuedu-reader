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

// Books read through a book source or a module: adding them, their chapter lists and
// caches, switching and refreshing their source, and covers downloaded with a source's headers.
extension BookStore {
    @discardableResult
    func addOnlineBook(
        name: String, author: String,
        sourceId: UUID, bookInfoURL: String, tocURL: String? = nil,
        coverUrl: String = "",
        runtimeVariables: [String: String]? = nil,
        contentKind: OnlineBookContentKind? = nil,
        chapters: [OnlineChapterRef],
        isInBookshelf: Bool = true
    ) -> ReadingBook {
        var book = ReadingBook(
            title: name, author: author, source: bookInfoURL, contentFilename: "")
        book.isOnline = true
        book.isInBookshelf = isInBookshelf
        let inferredKind = Self.inferredOnlineContentKind(
            explicit: contentKind, sourceId: sourceId, runtimeVariables: runtimeVariables,
            bookInfoURL: bookInfoURL, tocURL: tocURL
        )
        book.contentPipelineKind = inferredKind.pipelineKind
        book.bookSourceId = sourceId
        book.bookInfoURL = bookInfoURL
        book.tocURL = tocURL
        book.runtimeVariables = runtimeVariables
        if !coverUrl.isEmpty { book.coverUrl = coverUrl }
        book.onlineChapters = chapters.map { chapter in
            var sanitized = chapter
            sanitized.title = ReaderHTMLUtilities.displayText(fromHTMLFragment: chapter.title)
            return sanitized
        }
        records.insert(book, at: 0)
        saveMeta()
        downloadCoverIfNeeded(bookId: book.id, coverUrl: coverUrl, sourceId: sourceId)
        return book
    }

    @discardableResult
    func updateOnlineBookContentKind(bookId: UUID, kind: OnlineBookContentKind) -> Bool {
        guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return false }
        guard records[idx].isOnline else { return false }
        let pipelineKind = kind.pipelineKind
        guard records[idx].contentPipelineKind != pipelineKind else { return false }
        records[idx].contentPipelineKind = pipelineKind
        saveMeta()
        return true
    }

    /// Returns to the text reader every online book stored as a comic whose installed source
    /// declares text, at the chapter the image reader was at.
    ///
    /// Legado, Sigma and MD3 pick the image reader from the book's type alone, and so does this
    /// app now: a comic is a book its source declares one. Through 3.0.2 a single image-only
    /// chapter moved a book there for good, and a light novel's 插圖 chapter turned the whole
    /// novel into a comic (feedback #251). Such a book is the only kind stored as a comic whose
    /// source declares text — `addOnlineBook` stores what the source declares — so every one is
    /// moved back. Idempotent; runs at each launch once sources are read, which also catches a
    /// record an older build syncs back.
    ///
    /// - Parameter positionStore: where the text reader keeps its place.
    /// - Returns: how many books moved.
    @discardableResult
    func returnTextDeclaredComicsToTextReader(
        positionStore: any ReadingPositionStore = JSONFileReadingPositionStore()
    ) async -> Int {
        let moved = records.filter { $0.isOnline && $0.contentPipelineKind == .manga && declaresText($0) }
        guard !moved.isEmpty else { return 0 }
        for book in moved {
            await positionStore.save(CoreTextReadingPosition(spineIndex: book.mangaChapterIndex, charOffset: 0),
                                     for: book.id.uuidString)
        }
        var count = 0
        for book in moved {
            guard let idx = records.firstIndex(where: { $0.id == book.id }),
                  records[idx].contentPipelineKind == .manga else { continue }
            records[idx].contentPipelineKind = OnlineBookContentKind.text.pipelineKind
            count += 1
        }
        guard count > 0 else { return 0 }
        saveMeta()
        AppLogger.info("⟐ reader kind: text-declared books stored as comics back to the text reader", context: [
            "count": count, "books": moved.map(\.id.uuidString).joined(separator: ","),
        ])
        return count
    }

    /// Whether `book`'s source, still installed, declares it text — what `addOnlineBook` stores
    /// it as, inferred the same way. A book without a source on this device, or read through a
    /// module, is never taken as declared text. Nor is one from an aggregate source that keeps a
    /// 类型／搜索模式 (`sourceRuntimeModeMarkers`): what it declares is the mode it is in now,
    /// and a comic added in its 漫画 mode is still one after the source is switched to 小说.
    private func declaresText(_ book: ReadingBook) -> Bool {
        guard book.module == nil, let sourceId = book.bookSourceId,
              let source = BookSourceStore.shared.source(id: sourceId),
              OnlineBookContentInference.sourceRuntimeModeMarkers(for: source).isEmpty else { return false }
        return Self.inferredOnlineContentKind(
            explicit: nil, sourceId: sourceId, runtimeVariables: book.runtimeVariables,
            bookInfoURL: book.bookInfoURL ?? book.source, tocURL: book.tocURL
        ) == .text
    }

    /// Download a remote cover (with source headers) and store it on the book.
    /// No-op when the URL is empty or the book already shows a saved cover.
    func downloadCoverIfNeeded(bookId: UUID, coverUrl: String, sourceId: UUID?) {
        Task { [weak self] in
            await self?.downloadCover(bookId: bookId, coverUrl: coverUrl, sourceId: sourceId)
        }
    }

    /// `downloadCoverIfNeeded`, returning once the cover is saved or the download failed
    /// (`BookCoverLoader` logs each failure where it happens).
    ///
    /// A downloaded cover whose file is gone — 快取管理 deleted it (feedback #116) — is
    /// downloaded again under the name its record already has, so the record does not change
    /// and sync has nothing to send.
    func downloadCover(bookId: UUID, coverUrl: String, sourceId: UUID?) async {
        let trimmed = coverUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let book = records.first(where: { $0.id == bookId }),
              !Self.showsSavedCover(book.coverImagePath) else { return }

        let source = sourceId.flatMap { id in BookSourceStore.shared.source(id: id) }
        CoverDecodeService.shared.registerIfNeeded(coverUrl: trimmed, source: source)
        let filename = book.coverImagePath.flatMap { $0.isEmpty ? nil : $0 } ?? "\(bookId.uuidString)_cover.jpg"
        let headers = BookCoverLoader.headers(
            sourceBaseURL: source?.bookSourceUrl,
            sourceHeaders: await source?.resolvedHeaders() ?? [:]
        )
        guard let saved = await BookCoverLoader.downloadAndSave(
            urlString: trimmed, headers: headers, filename: filename
        ) else { return }
        guard records.first(where: { $0.id == bookId })?.coverImagePath != saved else { return }
        setCoverImagePath(bookId: bookId, filename: saved)
    }

    /// Download a cover the user picked in 書籍資訊 (封面搜索 result or a pasted
    /// address) and make it this book's cover.
    ///
    /// `sourceId` is the book source the cover URL came from — its headers are
    /// what make hotlink-protected CDN covers load at all, so a cover found in
    /// source B is downloaded with B's headers, not with the book's own source.
    /// Returns false when the image could not be fetched or decoded, so the
    /// caller can tell the user instead of silently keeping the old cover.
    @discardableResult
    @MainActor
    func applyCustomCover(bookId: UUID, coverUrl: String, sourceId: UUID?) async -> Bool {
        let trimmed = coverUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, records.contains(where: { $0.id == bookId }) else { return false }

        let source = sourceId.flatMap { id in BookSourceStore.shared.source(id: id) }
        let headers = BookCoverLoader.headers(
            sourceBaseURL: source?.bookSourceUrl,
            sourceHeaders: await source?.resolvedHeaders() ?? [:]
        )
        CoverDecodeService.shared.registerIfNeeded(coverUrl: trimmed, source: source)
        guard let image = await BookCoverLoader.loadImage(urlString: trimmed, headers: headers) else {
            AppLogger.network("[Cover] custom cover download failed url=\(trimmed)")
            return false
        }
        return storeCustomCover(bookId: bookId, image: image, customCoverUrl: trimmed)
    }

    @discardableResult
    func addWebBrowsedBook(
        name: String, author: String,
        sourceURL: String,
        chapters: [OnlineChapterRef]
    ) -> ReadingBook {
        var book = ReadingBook(title: name, author: author, source: sourceURL, contentFilename: "")
        book.isOnline = true
        book.contentPipelineKind = .html
        book.bookSourceId = nil  // nil indicates browser-converted book, independent of book sources
        book.bookInfoURL = sourceURL
        book.onlineChapters = chapters.map { chapter in
            var sanitized = chapter
            sanitized.title = ReaderHTMLUtilities.displayText(fromHTMLFragment: chapter.title)
            return sanitized
        }
        records.insert(book, at: 0)
        saveMeta()
        return book
    }

    /// Through `ModuleBookShelf`, which reads the table of contents first.
    @discardableResult
    func addModuleBook(_ moduleBook: ModuleBook, chapters: [OnlineChapterRef], isInBookshelf: Bool) -> ReadingBook {
        let reference = moduleBook.reference
        var book = ReadingBook(title: moduleBook.title, author: moduleBook.author.isEmpty ? "未知作者" : moduleBook.author,
                               source: reference.bookURL, contentFilename: "")
        book.isOnline = true
        book.isInBookshelf = isInBookshelf
        book.contentPipelineKind = moduleBook.contentKind == .comic ? .manga : .html
        book.module = reference
        book.bookInfoURL = reference.bookURL
        book.tocURL = reference.bookURL
        book.onlineChapters = chapters
        book.applyChapterSummary(from: chapters)
        if let coverURL = moduleBook.coverURL, !coverURL.isEmpty { book.coverUrl = coverURL }
        records.insert(book, at: 0)
        saveMeta()
        if let coverURL = book.coverUrl { downloadCoverIfNeeded(bookId: book.id, coverUrl: coverURL, sourceId: nil) }
        return readingBook(id: book.id) ?? book
    }

    func clearCachedChapter(bookId: UUID, chapterIndex: Int) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }),
            var chapters = chapterStore.chapters(for: bookId)
        else { return }
        if let ci = chapters.firstIndex(where: { $0.index == chapterIndex }) {
            chapters[ci].cachedFilename = nil
            records[idx].onlineChapters = chapters
            saveMeta()
        }
    }

    /// Clears all cachedFilename markers for a book without affecting offlineDownloadState.
    /// Used alongside `clearAllChapterCache` during refresh to reset the book's cache state.
    func clearAllCachedChapterFilenames(bookId: UUID) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }),
            var chapters = chapterStore.chapters(for: bookId)
        else { return }
        var changed = false
        for i in chapters.indices where chapters[i].cachedFilename != nil {
            chapters[i].cachedFilename = nil
            changed = true
        }
        guard changed else { return }
        records[idx].onlineChapters = chapters
        saveMeta()
    }

    // Called from OfflineDownloadManager's actor. Both publications and the cache-clear
    // notification can synchronously rebuild a mounted reader, including UIKit constraints.
    @MainActor
    func clearOnlineDownload(
        bookId: UUID,
        offlineChapterStore: any OfflineChapterStoring = OfflineChapterStore()
    ) async throws {
        guard let removing = records.first(where: { $0.id == bookId }) else { return }
        // Every chapter is about to go back to the network for the first time since the
        // download was made. Doing that against a table of contents the cache has been
        // replaying unchanged — it is keyed by `(sourceId, url)` and outlives the book — is
        // what turned 移除下載 into "the whole book fails and only 換源 fixes it".
        if let sourceId = removing.bookSourceId,
           let source = BookSourceStore.shared.source(id: sourceId) {
            BookSourceFetcher.shared.clearTOCAndBookInfoCache(
                tocUrl: removing.tocURL,
                bookURL: removing.bookInfoURL,
                source: source
            )
        }
        try await offlineChapterStore.removeBook(bookId: bookId)
        // `records` can be mutated while the artifact removal is in flight (imports
        // insert at 0, deletions remove rows), so the row has to be located again:
        // an index resolved before the await could now address a different book,
        // or be past the end of the array.
        guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return }
        if var chapters = chapterStore.chapters(for: bookId) {
            for chapterIndex in chapters.indices {
                chapters[chapterIndex].cachedFilename = nil
            }
            records[idx].onlineChapters = chapters
        }
        records[idx].offlineDownloadState = .none
        records[idx].downloadedChapterCount = 0
        records[idx].offlineDownloadTask = nil
        DownloadLiveActivityController.refresh(books: books)
        // The cache was already removed from disk; persist the matching state
        // now so a quick relaunch cannot resurrect a stale completed download.
        saveMetaImmediately()
        // An open reader still holds `.ready` chapter states for the files just deleted, and
        // nothing else would tell it otherwise: no load state changed and no chapter was
        // entered, so neither of the reader's mismatch checks runs. Left alone it renders
        // 資料不一致 over a chapter it could simply refetch.
        NotificationCenter.default.post(
            name: .onlineChapterCacheDidClear,
            object: nil,
            userInfo: ["bookId": bookId]
        )
    }

    func updateOnlineChapters(
        bookId: UUID,
        chapters: [OnlineChapterRef],
        runtimeVariables: [String: String]? = nil
    ) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return }
        records[idx].onlineChapters = chapters
        if let runtimeVariables, !runtimeVariables.isEmpty {
            records[idx].runtimeVariables = runtimeVariables
        }
        saveMeta()
    }

    /// Switches the book to a new source: fetches new TOC, updates book-source metadata,
    /// replaces onlineChapters, and clears the chapter cache.
    /// 設置書籍變量 editor: replaces the book's runtime-variable map (the values
    /// a source's JS reads back as book variables on subsequent fetches).
    func updateBookRuntimeVariables(bookId: UUID, variables: [String: String]?) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return }
        let normalized = (variables?.isEmpty ?? true) ? nil : variables
        records[idx].runtimeVariables = normalized
        saveMeta()
    }

    /// Commits a source switch. `preparedTOC` is the table of contents the caller already
    /// fetched — the reader resolves it up front so it can show progress and stay cancellable,
    /// and passing it here is what stops the switch from fetching the same TOC a second time
    /// (Legado hands the toc to `changeTo(source, book, toc)` for the same reason).
    nonisolated func updateOnlineBookSource(
        bookId: UUID,
        origin: BookOrigin,
        preparedTOC: TOCPackage? = nil,
        bookSourceFetcher: any BookSourceFetching = LiveBookSourceFetcher(bookSourceFetcher: BookSourceFetcher.shared),
        offlineChapterStore: any OfflineChapterStoring = OfflineChapterStore()
    ) async throws {
        guard let source = BookSourceStore.shared.source(id: origin.sourceId)
        else {
            throw NSError(
                domain: "BookStore", code: -1, userInfo: [NSLocalizedDescriptionKey: "找不到來源配置"])
        }
        let tocPackage: TOCPackage
        if let preparedTOC {
            tocPackage = preparedTOC
        } else {
            tocPackage = try await bookSourceFetcher.fetchTOCPackage(
                tocUrl: origin.tocUrl, source: source, runtimeVariables: origin.runtimeVariables)
        }
        // `fetchTOCPackage` returns an empty package instead of throwing when a source's TOC
        // rules match nothing, and committing that wipes `onlineChapters`: the book loses its
        // chapter list, the reader's 刷新 action disappears (it is gated on a non-empty list),
        // and only a reopen — which re-runs `refreshOnlineBookMetadata` — brings it back.
        // A switch that cannot produce chapters has failed; leave the old source intact.
        guard !tocPackage.chapters.isEmpty else {
            throw NSError(
                domain: "BookStore", code: -5,
                userInfo: [NSLocalizedDescriptionKey: localized("此來源配置取不到目錄")])
        }
        let oldRefs = await MainActor.run {
            chapterStore.chapters(for: bookId) ?? []
        }
        try await SourcePerfTrace.spanAsync(
            "changeSource.reconcileOffline", "\(max(oldRefs.count, tocPackage.chapters.count))ch"
        ) {
            try await offlineChapterStore.reconcileBook(
                bookId: bookId,
                oldRefs: oldRefs,
                newRefs: tocPackage.chapters,
                // A confirmed rebinding to a different source: the old source's chapter
                // bytes are genuinely worthless here, and the user asked for it.
                disposition: .deleteMismatched
            )
        }
        await MainActor.run {
            guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return }
            records[idx].bookSourceId = origin.sourceId
            records[idx].bookInfoURL = origin.bookUrl
            records[idx].tocURL = origin.tocUrl
            records[idx].runtimeVariables = origin.runtimeVariables
            records[idx].onlineChapters = tocPackage.chapters
            // A source switch is a user-confirmed metadata transaction. It must
            // survive leaving the reader or immediate app suspension; the normal
            // debounce is reserved for high-frequency progress/TOC updates.
            saveMetaImmediately()
        }
        let staleIndices = await Task.detached(priority: .userInitiated) {
            Self.changedChapterIdentities(oldRefs: oldRefs, newRefs: tocPackage.chapters)
        }.value
        await SourcePerfTrace.spanAsync("changeSource.reconcileTask") {
            await reconcileOfflineTaskMetadata(
                bookId: bookId,
                oldRefs: oldRefs,
                newRefs: tocPackage.chapters,
                staleIndices: staleIndices
            )
        }
    }

    @discardableResult
    nonisolated func refreshOnlineBookMetadata(
        bookId: UUID,
        forceInfoRefresh: Bool = false,
        bookSourceFetcher: any BookSourceFetching = LiveBookSourceFetcher(bookSourceFetcher: BookSourceFetcher.shared),
        offlineChapterStore: any OfflineChapterStoring = OfflineChapterStore(),
        positionStore: any ReadingPositionStore = JSONFileReadingPositionStore(),
        moduleReader: ModuleBookReader = .live,
        onFirstChaptersReady: (@MainActor @Sendable (ReadingBook) -> Void)? = nil
    ) async throws -> ReadingBook {
        guard let snapshot = await MainActor.run(body: {
            records.first(where: { $0.id == bookId }).flatMap { $0.isOnline ? $0 : nil }
        }) else {
            throw NSError(
                domain: "BookStore", code: -2, userInfo: [NSLocalizedDescriptionKey: "找不到線上書籍"])
        }

        // Snapshot of what the user has already seen, so the final merge can tell
        // whether this refresh actually brought in newer chapters (drives the
        // "更新" badge on the bookshelf). Read off the main thread: the list of a
        // 2000-chapter book is a 2MB file, and the launch refresh walks the whole shelf.
        // (Detached on purpose — with approachable concurrency an `async` function runs on
        // its caller's actor, and the launch refresh is called from the main actor.)
        let (originalChapterCount, originalLatestTitle) = await Task.detached(priority: .utility) { [chapterStore] in
            let originalChapters = chapterStore.chapters(for: bookId) ?? []
            return (originalChapters.count, Self.normalizeChapterTitle(originalChapters.last?.title ?? ""))
        }.value

        // A module's book: online with no source, so before the browser import's return. Its
        // list is the book's page, read again; the merge is a source book's.
        if let reference = snapshot.module {
            let refreshed = try await moduleReader.chapters(of: reference, title: snapshot.title)
            return try await commitRefreshedChapters(
                refreshed, snapshot: snapshot, originalChapterCount: originalChapterCount,
                originalLatestTitle: originalLatestTitle, offlineChapterStore: offlineChapterStore,
                positionStore: positionStore
            ) { index, plan in
                self.commitRefreshedList(
                    at: index, plan: plan, sourceID: nil, bookURL: reference.bookURL, tocURL: reference.bookURL,
                    runtimeVariables: nil, infoPackage: nil
                )
            }
        }

        guard let sourceId = snapshot.bookSourceId else {
            return snapshot
        }
        guard let source = await MainActor.run(body: {
            BookSourceStore.shared.source(id: sourceId)
        }) else {
            throw NSError(
                domain: "BookStore", code: -3, userInfo: [NSLocalizedDescriptionKey: localized("找不到來源配置")])
        }

        let bookURL = normalizedOnlineValue(snapshot.bookInfoURL ?? snapshot.source)
        guard !bookURL.isEmpty else {
            throw NSError(
                domain: "BookStore", code: -4, userInfo: [NSLocalizedDescriptionKey: "缺少書籍詳情頁 URL"])
        }

        var runtimeVariables = snapshot.runtimeVariables
        var tocURL = normalizedOnlineValue(snapshot.tocURL)
        var infoPackage: BookInfoPackage?

        if forceInfoRefresh || tocURL.isEmpty {
            // The shelf already knows this book — hand that over so a detail page that omits a
            // field leaves the stored value alone. Most sources' `ruleBookInfo.name` is empty
            // (they rely on the caller keeping the title it already had, as legado's
            // `analyzeBookInfo` does), and a refresh must never blank a shelved book's title.
            let knownBook = OnlineBook(
                name: snapshot.title,
                author: snapshot.author,
                intro: "",   // ReadingBook does not store an intro; nothing to preserve here
                coverUrl: snapshot.coverUrl ?? "",
                bookUrl: bookURL,
                tocUrl: normalizedOnlineValue(snapshot.tocURL),
                wordCount: "",
                lastChapter: snapshot.onlineChapters?.last?.title ?? "",
                kind: "",
                sourceId: sourceId,
                sourceName: source.bookSourceName,
                runtimeVariables: runtimeVariables
            )
            let fetchedInfo = try await bookSourceFetcher.fetchBookInfoPackage(
                url: bookURL,
                source: source,
                runtimeVariables: runtimeVariables,
                knownBook: knownBook
            )
            infoPackage = fetchedInfo
            if let fetchedRuntime = fetchedInfo.runtimeVariables, !fetchedRuntime.isEmpty {
                runtimeVariables = fetchedRuntime
            }
            let discoveredTOC = normalizedOnlineValue(fetchedInfo.tocUrl)
            if !discoveredTOC.isEmpty {
                tocURL = discoveredTOC
            }
        }

        if tocURL.isEmpty {
            tocURL = bookURL
        }

        let progressiveTOCURL = tocURL
        let progressiveRuntimeVariables = runtimeVariables
        let progressiveInfoPackage = infoPackage
        // The first page's commit runs on its own; the final merge waits for it so it plans
        // from the list that commit left (the runtime fetch hands the whole list over as
        // the first page, so this is every refresh, not only multi-page ones).
        let firstPageCommit = TaskBox()

        let tocPackage = try await bookSourceFetcher.fetchTOCPackage(
            tocUrl: tocURL,
            source: source,
            runtimeVariables: runtimeVariables,
            onFirstPageReady: { [weak self] firstChapters in
                guard let self else { return }
                firstPageCommit.set(Task.detached(priority: .utility) {
                    guard OnlineTOCCommitPolicy.decide(
                        refreshedCount: firstChapters.count
                    ) == .commit else {
                        AppLogger.network("⟐ TOC first page came back empty, not committing", context: [
                            "bookId": bookId.uuidString,
                        ])
                        return
                    }
                    // Merging and comparing 2000-chapter lists normalizes every title; done
                    // here, off the main thread, and the record is replaced once below.
                    let existingChapters = self.chapterStore.chapters(for: bookId) ?? []
                    let (mergedChapters, moves) = Self.mergeOnlineChapters(
                        existing: existingChapters,
                        refreshed: firstChapters,
                        preservingExistingTail: true
                    )
                    // The first page never raises the new-chapter badge or re-pends cached
                    // chapters; the final merge decides both.
                    let plan = MergePlan(
                        existing: existingChapters,
                        merged: mergedChapters,
                        chaptersChanged: Self.chapterListChanged(existing: existingChapters, refreshed: firstChapters),
                        listChanged: mergedChapters != existingChapters,
                        gainedChapters: false,
                        staleIndices: [],
                        // The runtime fetch hands the whole list over as this first page, so
                        // this commit is usually the one that moves chapters.
                        moves: moves
                    )
                    await MainActor.run {
                        guard let idx = self.records.firstIndex(where: { $0.id == bookId }) else { return }
                        let book = self.commitRefreshedList(
                            at: idx, plan: plan, sourceID: source.id, bookURL: bookURL, tocURL: progressiveTOCURL,
                            runtimeVariables: progressiveRuntimeVariables, infoPackage: progressiveInfoPackage
                        )
                        onFirstChaptersReady?(book)
                    }
                    await self.carryReadingPlace(bookId: bookId, moves: moves, positionStore: positionStore)
                })
            },
            // Always hit the network here: this is the "check for new chapters"
            // path, so the stale cached TOC must be bypassed or serial novels
            // never pick up newly-published chapters.
            forceRefresh: true,
            // A detail page read just now (a stored package carries none) is the TOC's when the
            // TOC is the book's own page: Legado's refresh reads `tocHtml` too.
            detailPage: infoPackage?.onlineBook.detailPage,
            // The list lands in `chapterStore` below; a second copy in the TOC cache doubled
            // every changed list's bytes (≈690 KB per 2000-chapter list, 3.0.1 (146) 1 GB/day
            // disk-write report). Nothing opens a shelved book from the TOC cache.
            writesCache: false
        )
        if let fetchedRuntime = tocPackage.runtimeVariables, !fetchedRuntime.isEmpty {
            runtimeVariables = fetchedRuntime
        }

        let finalTOCURL = tocURL
        let finalRuntimeVariables = runtimeVariables
        let finalInfoPackage = infoPackage
        await firstPageCommit.value?.value
        return try await commitRefreshedChapters(
            tocPackage.chapters, snapshot: snapshot, originalChapterCount: originalChapterCount,
            originalLatestTitle: originalLatestTitle, offlineChapterStore: offlineChapterStore,
            positionStore: positionStore
        ) { index, plan in
            self.commitRefreshedList(
                at: index, plan: plan, sourceID: source.id, bookURL: bookURL, tocURL: finalTOCURL,
                runtimeVariables: finalRuntimeVariables, infoPackage: finalInfoPackage
            )
        }
    }

    /// A refreshed table of contents into the record: planned off the main thread, written
    /// once by `commit` on the list it was planned from, then reconciled with the offline
    /// download. Both refreshes, a source's and a module's, end here.
    nonisolated private func commitRefreshedChapters(
        _ refreshed: [OnlineChapterRef],
        snapshot: ReadingBook,
        originalChapterCount: Int,
        originalLatestTitle: String,
        offlineChapterStore: any OfflineChapterStoring,
        positionStore: any ReadingPositionStore,
        commit: @escaping @MainActor @Sendable (Int, MergePlan) -> ReadingBook
    ) async throws -> ReadingBook {
        let bookId = snapshot.id

        // Returning early here leaves `onlineChapters` — and therefore the reconcile that
        // reads it — completely untouched. See `OnlineTOCCommitPolicy`.
        guard OnlineTOCCommitPolicy.decide(
            refreshedCount: refreshed.count
        ) == .commit else {
            AppLogger.network("⟐ TOC refresh came back empty, keeping existing chapters", context: [
                "bookId": bookId.uuidString,
                "existing": chapterStore.chapters(for: bookId)?.count ?? 0,
            ])
            return snapshot
        }

        // The merge, the comparison and the stale-chapter scan each normalize every title
        // of both lists — on a 2000-chapter book that was ~100ms on the main thread per
        // refreshed book, with the launch refresh walking the whole shelf. All of it runs
        // here; the main thread only replaces the record, once, and only for a change.
        // Detached, and through a static helper: with approachable concurrency this function
        // and any local function of it run on the caller's actor, which for the launch
        // refresh is the main one.
        @Sendable func detachedPlan(existing: [OnlineChapterRef]?) async -> MergePlan {
            await Self.detachedMergePlan(
                existing: existing, chapterStore: chapterStore, bookId: bookId, refreshed: refreshed,
                originalChapterCount: originalChapterCount, originalLatestTitle: originalLatestTitle
            )
        }
        enum CommitOutcome {
            case gone
            case listMoved([OnlineChapterRef])
            case committed(ReadingBook, MergePlan)
        }
        var prepared = await detachedPlan(existing: nil)
        // A chapter cached while the plan was being made (a download marks one per chapter)
        // changes the list under it. The commit only lands on the list it was planned from;
        // otherwise it is planned again from what is there now — off the main thread, a few
        // times, before giving in and planning there.
        var replans = 0
        var result: (updated: ReadingBook, committed: MergePlan)?
        while result == nil {
            let outcome = await MainActor.run { [prepared, replans] () -> CommitOutcome in
                guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return .gone }
                let current = chapterStore.chapters(for: bookId) ?? []
                let plan: MergePlan
                if current == prepared.existing {
                    plan = prepared
                } else if replans < 3 {
                    return .listMoved(current)
                } else {
                    AppLogger.cache("⟐ TOC merge planned on the main thread: the list kept changing underneath", context: [
                        "bookId": bookId.uuidString,
                    ])
                    plan = Self.mergePlan(
                        existing: current, refreshed: refreshed,
                        originalChapterCount: originalChapterCount, originalLatestTitle: originalLatestTitle
                    )
                }
                let updated = commit(idx, plan)
                return .committed(updated, plan)
            }
            switch outcome {
            case .gone:
                return snapshot
            case .listMoved(let current):
                replans += 1
                prepared = await detachedPlan(existing: current)
            case .committed(let book, let plan):
                result = (book, plan)
            }
        }
        guard let result else {
            return snapshot
        }
        let updated = result.updated
        let committed = result.committed
        let oldRefs = committed.existing
        let newRefs = committed.merged
        let staleIndices = committed.staleIndices
        await carryReadingPlace(bookId: bookId, moves: committed.moves, positionStore: positionStore)

        do {
            try await offlineChapterStore.reconcileBook(
                bookId: bookId,
                oldRefs: oldRefs,
                newRefs: newRefs,
                // A refresh asks about chapter *lists*; it is never a request to discard
                // chapter *bytes*. `reconcileOfflineTaskMetadata` below still nulls
                // `cachedFilename` and re-pends every mismatched index, so those chapters
                // are refetched on demand — the files just stop being deleted behind the
                // user's back.
                disposition: .preserveContent
            )
        } catch {
            await reconcileOfflineTaskMetadata(
                bookId: bookId,
                oldRefs: oldRefs,
                newRefs: newRefs,
                staleIndices: staleIndices
            )
            throw error
        }
        await reconcileOfflineTaskMetadata(
            bookId: bookId,
            oldRefs: oldRefs,
            newRefs: newRefs,
            staleIndices: staleIndices
        )

        return updated
    }

    /// Writes a planned refresh into the record at `index`: one assignment, and only for a
    /// change, because every assignment publishes the store to every view on it.
    @MainActor
    private func commitRefreshedList(
        at index: Int,
        plan: MergePlan,
        sourceID: UUID?,
        bookURL: String,
        tocURL: String,
        runtimeVariables: [String: String]?,
        infoPackage: BookInfoPackage?
    ) -> ReadingBook {
        var updated = records[index]
        let tocChanged = normalizedOnlineValue(updated.tocURL) != tocURL
        let runtimeChanged = (updated.runtimeVariables ?? [:]) != (runtimeVariables ?? [:])

        // The id the refresh began with can have gone since: a sync kept the source under
        // another (`BookSourceStore.currentID(for:)`). Where the record names the same source,
        // under either id, its own stays: written here, it would pass at the next sync for an
        // edit made on this device, and win over a bookmark another one added. That sync moves
        // the record itself.
        let sources = BookSourceStore.shared
        let currentSourceID = sourceID.map { sources.currentID(for: $0) }
        if updated.bookSourceId.map({ sources.currentID(for: $0) }) != currentSourceID {
            updated.bookSourceId = currentSourceID
        }
        updated.bookInfoURL = bookURL
        updated.tocURL = tocURL
        updated.runtimeVariables = runtimeVariables
        updated.onlineChapters = plan.merged
        // In the same record write as the list, so no save ever pairs the new list with
        // bookmarks that still name the old indices.
        if !plan.moves.isEmpty {
            ChapterRenumbering(bookId: updated.id, moves: plan.moves).applyToRecordPlaces(&updated)
        }

        if let infoPackage {
            let resolvedName = normalizedOnlineValue(infoPackage.name)
            let resolvedAuthor = normalizedOnlineValue(infoPackage.author)
            // Unified library 1d: a title or author the reader locked stays; the chapters, TOC
            // and runtime variables of this refresh still land. Both commits of a refresh (the
            // first page and the final list) come through here.
            if !resolvedName.isEmpty, resolvedName != updated.title {
                if workDecisions.isLocked(.title, anchor: .copy(updated.id)) {
                    AppLogger.cache("⟐ locked title kept", context: ["copy": updated.id.uuidString, "path": "onlineRefresh"])
                } else {
                    updated.title = resolvedName
                }
            }
            if !resolvedAuthor.isEmpty, resolvedAuthor != updated.author {
                if workDecisions.isLocked(.authors, anchor: .copy(updated.id)) {
                    AppLogger.cache("⟐ locked author kept", context: ["copy": updated.id.uuidString, "path": "onlineRefresh"])
                } else {
                    updated.author = resolvedAuthor
                }
            }
        }
        if plan.gainedChapters {
            updated.hasNewChapterUpdate = true
        }

        let titleChanged = updated.title != records[index].title
        let authorChanged = updated.author != records[index].author
        let sourceChanged = updated.bookSourceId != records[index].bookSourceId
            || updated.bookInfoURL != records[index].bookInfoURL
        let badgeChanged = updated.hasNewChapterUpdate != records[index].hasNewChapterUpdate

        if runtimeChanged || plan.chaptersChanged || plan.listChanged || tocChanged
            || titleChanged || authorChanged || sourceChanged || badgeChanged {
            records[index] = updated
        }
        if runtimeChanged || plan.chaptersChanged || tocChanged || titleChanged || authorChanged || plan.gainedChapters {
            saveMeta()
        }
        return readingBook(id: updated.id) ?? records[index]
    }

    /// The text readers' place lives in the position store, not on the record
    /// (`ReadingChapterPlace`), so it moves here, after the list it is read against has landed.
    /// An open reader holds its own place against the list it opened with; it answers
    /// `chapterRenumberings` by moving that place the same way and reloading.
    nonisolated private func carryReadingPlace(
        bookId: UUID, moves: [Int: Int], positionStore: any ReadingPositionStore
    ) async {
        guard !moves.isEmpty else { return }
        let renumbering = ChapterRenumbering(bookId: bookId, moves: moves)
        let key = bookId.uuidString
        let stored = await positionStore.load(for: key)
        if let stored, moves[stored.spineIndex] != nil {
            // The offset is carried as it was counted.
            await positionStore.save(renumbering.position(for: stored), for: key, arrival: .resting,
                                     offsetSpace: positionStore.offsetSpace(for: key))
        }
        AppLogger.cache("⟐ TOC refresh moved chapters", context: [
            "bookId": key,
            "moved": moves.count,
            "storedSpine": stored?.spineIndex ?? -1,
            "carriedTo": stored.map { renumbering.position(for: $0).spineIndex } ?? -1,
        ])
        await MainActor.run {
            chapterRenumberings.send(renumbering)
            readingPlaceWritten.send(bookId)
        }
    }

    private struct MergePlan {
        let existing: [OnlineChapterRef]
        let merged: [OnlineChapterRef]
        let chaptersChanged: Bool
        let listChanged: Bool
        let gainedChapters: Bool
        let staleIndices: Set<Int>
        /// `mergeOnlineChapters`' old index → new index of every chapter that moved.
        let moves: [Int: Int]
    }

    /// Everything a table-of-contents refresh decides from the two lists. Normalizes every
    /// title of both several times over; call it off the main thread.
    /// `mergePlan` on a detached utility task, with the stored list read there too.
    nonisolated private static func detachedMergePlan(
        existing: [OnlineChapterRef]?, chapterStore: BookChapterStore, bookId: UUID, refreshed: [OnlineChapterRef],
        originalChapterCount: Int, originalLatestTitle: String
    ) async -> MergePlan {
        await Task.detached(priority: .utility) {
            mergePlan(
                existing: existing ?? chapterStore.chapters(for: bookId) ?? [], refreshed: refreshed,
                originalChapterCount: originalChapterCount, originalLatestTitle: originalLatestTitle
            )
        }.value
    }

    nonisolated private static func mergePlan(
        existing: [OnlineChapterRef],
        refreshed: [OnlineChapterRef],
        originalChapterCount: Int,
        originalLatestTitle: String
    ) -> MergePlan {
        let (merged, moves) = mergeOnlineChapters(existing: existing, refreshed: refreshed)
        // Surface newly-arrived chapters on the bookshelf. Only flag when the
        // book already had chapters (avoids marking a first-time population)
        // and the latest chapter moved on — more chapters, or a new tail title.
        let gained = originalChapterCount > 0
            && (merged.count > originalChapterCount
                || normalizeChapterTitle(merged.last?.title ?? "") != originalLatestTitle)
        return MergePlan(
            existing: existing,
            merged: merged,
            chaptersChanged: chapterListChanged(existing: existing, refreshed: refreshed),
            listChanged: merged != existing,
            gainedChapters: gained,
            staleIndices: changedChapterIdentities(oldRefs: existing, newRefs: merged),
            moves: moves
        )
    }

    /// Indices present in both lists whose chapter is no longer the same one (different
    /// URL or title), so a cached file under that index belongs to another chapter.
    /// Normalizes every title of both lists; call it off the main thread.
    nonisolated private static func changedChapterIdentities(
        oldRefs: [OnlineChapterRef],
        newRefs: [OnlineChapterRef]
    ) -> Set<Int> {
        var changed: Set<Int> = []
        for index in 0..<min(oldRefs.count, newRefs.count) {
            let sameURL = normalizedOnlineValue(oldRefs[index].url)
                == normalizedOnlineValue(newRefs[index].url)
            let sameTitle = normalizeChapterTitle(oldRefs[index].title)
                == normalizeChapterTitle(newRefs[index].title)
            if !sameURL || !sameTitle {
                changed.insert(index)
            }
        }
        return changed
    }

    /// - Parameter staleIndices: `changedChapterIdentities(oldRefs:newRefs:)`, computed off
    ///   the main thread; this runs on it and only walks the list.
    @MainActor
    private func reconcileOfflineTaskMetadata(
        bookId: UUID,
        oldRefs: [OnlineChapterRef],
        newRefs: [OnlineChapterRef],
        staleIndices: Set<Int>
    ) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return }
        var invalidatedIndices: Set<Int> = []
        if var chapters = chapterStore.chapters(for: bookId) {
            var listChanged = false
            for index in chapters.indices {
                let inBothLists = oldRefs.indices.contains(index) && newRefs.indices.contains(index)
                let stale = !inBothLists || staleIndices.contains(index)
                if stale, oldRefs.indices.contains(index) {
                    invalidatedIndices.insert(index)
                }
                if stale, chapters[index].cachedFilename != nil {
                    chapters[index].cachedFilename = nil
                    listChanged = true
                }
            }
            if listChanged {
                records[idx].onlineChapters = chapters
            }
        }
        if var task = records[idx].offlineDownloadTask?.clamped(to: newRefs.count) {
            for index in invalidatedIndices where task.requestedIndices.contains(index) {
                task.markPending(index)
            }
            replaceOfflineDownloadTask(bookId: bookId, task: task, isRunning: false)
        } else if records[idx].offlineDownloadTask != nil {
            records[idx].offlineDownloadTask = nil
            records[idx].offlineDownloadState = .none
            records[idx].downloadedChapterCount = 0
            saveMetaImmediately()
        } else {
            saveMeta()
        }
    }

    func replaceOfflineDownloadTask(
        bookId: UUID,
        task: BookOfflineDownloadTask,
        isRunning: Bool
    ) {
        guard let idx = records.firstIndex(where: { $0.id == bookId }) else { return }
        let previousRequestedIndices = records[idx].offlineDownloadTask?.requestedIndices
        let state = task.derivedState(isRunning: isRunning)
        // Every table-of-contents refresh reconciles each downloaded book's task, almost
        // always to what it already is. That used to publish the store and write the whole
        // shelf at once, per downloaded book, on every launch.
        if records[idx].offlineDownloadTask == task,
           records[idx].offlineDownloadState == state,
           records[idx].downloadedChapterCount == task.completedChapterCount {
            return
        }
        // One assignment: each one publishes the store to every view on it.
        var updated = records[idx]
        updated.offlineDownloadTask = task
        updated.offlineDownloadState = state
        updated.downloadedChapterCount = task.completedChapterCount
        records[idx] = updated
        let targetsChanged = previousRequestedIndices != task.requestedIndices
        switch state {
        case .available, .partial, .paused, .failed:
            saveMetaImmediately()
        case .none, .downloading:
            targetsChanged ? saveMetaImmediately() : saveMeta()
        }
        // The single write funnel for download progress, and therefore the only place the
        // Live Activity needs to hear from. Observing `$records` instead would fire for every
        // unrelated shelf edit.
        DownloadLiveActivityController.refresh(books: books)
    }

    /// Finds a shelf book by its source-qualified online identity — or, `onShelf: false`, a
    /// book only read: what 立即閱讀 keeps while its reader is open, and leaves behind when
    /// the app ends before the reader closes.
    ///
    /// A detail URL is not globally unique: aggregation sources can expose the
    /// same site URL under different source rules. Keeping `bookSourceId` in the
    /// key lets those source variants coexist, matching the MD3 shelf model,
    /// while repeated opens of the same source reuse one shelf item.
    func onlineBook(sourceId: UUID?, bookInfoURL: String?, onShelf: Bool = true) -> ReadingBook? {
        let urlKey = OnlineBookURLKey.normalize(bookInfoURL)
        guard !urlKey.isEmpty else { return nil }
        return records.first { book in
            guard book.isInBookshelf == onShelf, book.isOnline, book.bookSourceId == sourceId else { return false }
            return OnlineBookURLKey.normalize(book.bookInfoURL ?? book.source) == urlKey
        }
    }

    nonisolated private static func normalizedOnlineValue(_ value: String?) -> String {
        value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    nonisolated private func normalizedOnlineValue(_ value: String?) -> String {
        Self.normalizedOnlineValue(value)
    }

    /// - Parameter preservingExistingTail: keep chapters the refreshed list does not reach.
    ///   Required for the progressive `onFirstPageReady` commit, which carries **only the
    ///   first page** of the table of contents: replacing a 3000-chapter list with those 50
    ///   truncates the book, and any `saveMetaImmediately()` racing that window — every
    ///   completed download chapter issues one — persists the truncation. A later reconcile
    ///   then reads the short list as "these chapters are gone". The final commit passes
    ///   false, because by then the refreshed list is the whole thing and a genuine deletion
    ///   upstream should be reflected.
    ///
    /// A stored chapter is the same chapter in the refreshed list when it has the same URL, or
    /// — for a site that moved its chapter URLs — when it sits at the same index under the same
    /// title. Until 2026-10-27 it was matched by index alone, so a source that inserted one
    /// entry ahead of the reader (a 作品相关 notice, a new 卷 header) handed every later
    /// chapter its predecessor's identity while the reading place and bookmarks stayed on the
    /// old index: the book reopened one chapter back (feedback #95).
    /// - Returns: the merged list, and `moves`: old index → new index of every matched chapter
    ///   whose index changed (`ChapterRenumbering`).
    nonisolated private static func mergeOnlineChapters(
        existing: [OnlineChapterRef],
        refreshed: [OnlineChapterRef],
        preservingExistingTail: Bool = false
    ) -> (chapters: [OnlineChapterRef], moves: [Int: Int]) {
        // Sources repeat URLs and 卷 headers have none, so a URL names a queue of stored
        // chapters, each claimed at most once: no two refreshed chapters share an `id`.
        var existingByURL: [String: [OnlineChapterRef]] = [:]
        for chapter in existing {
            let url = normalizedOnlineValue(chapter.url)
            guard !url.isEmpty else { continue }
            existingByURL[url, default: []].append(chapter)
        }
        let existingByIndex = Dictionary(existing.map { ($0.index, $0) }, uniquingKeysWith: { first, _ in first })
        var claimed: Set<Int> = []
        var matches: [OnlineChapterRef?] = Array(repeating: nil, count: refreshed.count)
        for (position, chapter) in refreshed.enumerated() {
            let url = normalizedOnlineValue(chapter.url)
            guard !url.isEmpty, let candidates = existingByURL[url] else { continue }
            // A repeated URL is claimed in list order, so its chapters keep their order.
            if let match = candidates.first(where: { !claimed.contains($0.index) }) {
                claimed.insert(match.index)
                matches[position] = match
            }
        }
        for (position, chapter) in refreshed.enumerated() where matches[position] == nil {
            guard let current = existingByIndex[chapter.index], !claimed.contains(current.index),
                  normalizeChapterTitle(current.title) == normalizeChapterTitle(chapter.title) else { continue }
            claimed.insert(current.index)
            matches[position] = current
        }

        var moves: [Int: Int] = [:]
        var merged = refreshed.enumerated().map { position, chapter in
            var merged = chapter
            guard let current = matches[position] else {
                return merged
            }
            // A parser gives every ref a fresh `id`, and the synthesized `==` compares it:
            // without carrying the stored one over, an unchanged list never compared equal,
            // so every launch refresh replaced every record and rewrote every list on disk.
            merged.id = current.id
            if current.index != chapter.index {
                moves[current.index] = chapter.index
            } else if normalizedOnlineValue(current.url) == normalizedOnlineValue(chapter.url) {
                // Cached files are named by index (`OfflineChapterStore`), so they stay with
                // the index: a moved chapter is fetched again under its new one.
                merged.cachedFilename = current.cachedFilename
            }
            if (merged.runtimeVariables == nil || merged.runtimeVariables?.isEmpty == true),
                let currentRuntime = current.runtimeVariables,
                !currentRuntime.isEmpty
            {
                merged.runtimeVariables = currentRuntime
            }
            return merged
        }
        if preservingExistingTail, existing.count > merged.count {
            merged.append(contentsOf: existing[merged.count...])
        }
        return (merged, moves)
    }

    nonisolated private static func chapterListChanged(
        existing: [OnlineChapterRef],
        refreshed: [OnlineChapterRef]
    ) -> Bool {
        guard existing.count == refreshed.count else { return true }
        for (left, right) in zip(existing, refreshed) {
            if left.index != right.index { return true }
            if normalizedOnlineValue(left.url) != normalizedOnlineValue(right.url) { return true }
            if normalizeChapterTitle(left.title) != normalizeChapterTitle(right.title) { return true }
        }
        return false
    }

    nonisolated private static func normalizeChapterTitle(_ title: String) -> String {
        ReaderHTMLUtilities.compactTitle(title)
    }
}

extension OnlineBookContentKind {
    var pipelineKind: BookPipelineKind {
        switch self {
        case .audio:
            return .audio
        case .manga:
            return .manga
        case .video:
            return .video
        case .text:
            return .html
        }
    }
}

/// A task handle set from one thread and awaited from another.
private final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    func set(_ task: Task<Void, Never>) { lock.lock(); self.task = task; lock.unlock() }
    var value: Task<Void, Never>? { lock.lock(); defer { lock.unlock() }; return task }
}
