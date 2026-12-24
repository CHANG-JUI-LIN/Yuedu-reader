import Combine
import SwiftUI
import UIKit
import YueduCoreText

// MARK: - 筆記路由

/// 開著的筆記編輯頁。`bookmarkID` 指向筆記真正要寫進去的那一條標註書籤——
/// 合併後的範圍可能比使用者選的大，所以不能用選取範圍當鍵。
struct ReaderNoteEditorRoute: Identifiable {
    let id = UUID()
    let bookmarkID: UUID
    let position: CoreTextReadingPosition
    let length: Int
    let excerpt: String
    let note: String
    let date: Date
    let style: AnnotationStyle
    let color: AnnotationColor
    /// Pro 過期又已經有筆記時為 false：內容讀得到，但不能改。
    let isEditable: Bool
}

/// 待使用者確認的筆記刪除。
struct ReaderNoteDeleteRoute: Identifiable {
    let id = UUID()
    let position: CoreTextReadingPosition
    let length: Int
    let style: AnnotationStyle
    let color: AnnotationColor
}

/// 筆記編輯頁關掉之後才能做的事。iOS 17 上 sheet 還在收的時候彈 alert／sheet 會被吃掉，
/// 所以一律等它真的 dismiss（見 Technotes/iOS17MenuModalPresentation.md）。
enum ReaderNoteEditorFollowUp {
    case confirmDelete(ReaderNoteDeleteRoute)
    case paywall
}

extension ReaderView {

    // MARK: - 筆記

    /// 預設的筆記標註樣式：黃色螢光筆。使用者之後可在選字選單改成其他顏色或下劃線，
    /// 筆記會跟著標註走。
    private static let defaultNoteAnnotationStyle = AnnotationStyle.highlight
    private static let defaultNoteAnnotationColor = AnnotationColor.yellow

    var readerPremiumVisibility: ReaderPremiumVisibilityPolicy {
        ReaderPremiumVisibilityPolicy(isProActive: subscriptionStore.isProActive)
    }

    /// 開啟筆記編輯頁。選取範圍上還沒有標註時先補一條預設標註——「有筆記的段落一定有標註」
    /// 是圓圈標記能畫出來的前提。
    ///
    /// Pro 的分流全部收在這裡（引擎層只送請求）：沒訂閱時**新增**筆記直接導向付費牆，
    /// 已經寫過的筆記則照常打開、只是唯讀。
    func openNoteEditor(_ request: CoreTextNoteEditRequest) {
        let position = request.position
        guard spineChapters.indices.contains(position.spineIndex), request.length > 0 else { return }

        let canEdit = readerPremiumVisibility.allowsParagraphNoteEditing
        let hasExistingNote = !request.existingNote
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
        guard canEdit || hasExistingNote else {
            paywallFeature = .paragraphNote
            return
        }

        let range = NSRange(location: position.charOffset, length: request.length)

        if canEdit, store.textAnnotationBookmark(
            bookId: bookId,
            spineIndex: position.spineIndex,
            range: range
        ) == nil {
            store.addTextAnnotation(
                bookId: bookId,
                chapterIndex: position.spineIndex,
                chapterTitle: chapterTitle(forSpineIndex: position.spineIndex),
                position: position,
                length: request.length,
                excerpt: request.excerpt.isEmpty ? currentPageExcerpt : String(request.excerpt.prefix(80)),
                style: request.style ?? Self.defaultNoteAnnotationStyle,
                color: request.color ?? Self.defaultNoteAnnotationColor
            )
            syncCoreTextTextAnnotations()
        }

        guard let bookmark = store.textAnnotationBookmark(
            bookId: bookId,
            spineIndex: position.spineIndex,
            range: range
        ) else {
            AppLogger.cache("筆記：新增標註後找不到對應書籤 spine=\(position.spineIndex) range=\(range)")
            return
        }

        let excerpt = request.excerpt.isEmpty ? bookmark.excerpt : request.excerpt
        noteEditorRoute = ReaderNoteEditorRoute(
            bookmarkID: bookmark.id,
            position: bookmark.position,
            length: bookmark.length,
            excerpt: excerpt,
            note: bookmark.note,
            date: bookmark.note.isEmpty ? Date() : bookmark.date,
            style: bookmark.annotationStyle ?? Self.defaultNoteAnnotationStyle,
            color: bookmark.annotationColor ?? Self.defaultNoteAnnotationColor,
            isEditable: canEdit
        )
    }

    func saveNote(_ text: String, for route: ReaderNoteEditorRoute) {
        store.setTextAnnotationNote(
            bookId: bookId,
            bookmarkId: route.bookmarkID,
            note: text.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        syncCoreTextTextAnnotations()
        noteEditorRoute = nil
    }

    /// `removesAnnotation` 為 true 時連標註一起刪；false 只清掉筆記，高亮留著。
    func deleteNote(_ route: ReaderNoteDeleteRoute, removesAnnotation: Bool) {
        defer { noteDeleteRoute = nil }
        if removesAnnotation {
            store.removeTextAnnotation(
                bookId: bookId,
                position: route.position,
                length: route.length,
                style: route.style,
                color: route.color
            )
        } else {
            guard let bookmark = store.textAnnotationBookmark(
                bookId: bookId,
                spineIndex: route.position.spineIndex,
                range: NSRange(location: route.position.charOffset, length: route.length)
            ) else { return }
            store.setTextAnnotationNote(bookId: bookId, bookmarkId: bookmark.id, note: "")
        }
        syncCoreTextTextAnnotations()
    }

    // MARK: - Logic

    /// The chapters in spine order: what reading positions, `localChapterText` and the
    /// engines count in. For an EPUB `chapters` is the TOC instead, which can hold several
    /// anchors in one spine item or leave one out, so its count bounds nothing positional.
    var spineChapters: [BookChapter] {
        activePublicationSession?.readingChapters ?? chapters
    }

    func findChapterFirstPage(_ chapterIdx: Int) -> Int? {
        return allPages.firstIndex(where: { $0.chapterIndex == chapterIdx })
    }

    func jumpToBookmark(_ bookmark: Bookmark) {
        let position = bookmark.position
        guard spineChapters.indices.contains(position.spineIndex) else { return }
        // Its offset indexes another converted text version, or another device's TXT chapter
        // index: here it would land on other words. The list shows such a bookmark greyed.
        guard bookmark.indexesReadText(of: bookId) else {
            AppLogger.cache("[ConvertedText] bookmark of another text version or chapter index not jumped to bookId=\(bookId) stamp=\(bookmark.textVersion.map(String.init) ?? "none")", level: .notice)
            return
        }
        if effectiveScrollMode, epubRenderer.scrollEngine != nil {
            let scroll = { (position: CoreTextReadingPosition) in
                currentChapterIndex = position.spineIndex
                scrollVisibleChapter = position.spineIndex
                pendingScrollJumpTarget = position
                moveReaderSession(to: position, source: .jump)
                requestScrollNavigation(to: position)
            }
            // One the legacy engine saved in an online, Markdown or TXT chapter moves before the jump reads it.
            // Scroll mode lays out no pages for the chapter's layout to move it (below).
            if bookmark.offsetSpace == nil, store.holdsLegacyBookmarks(bookId: bookId, spine: position.spineIndex) {
                Task {
                    await moveLegacyBookmarksApart(spine: position.spineIndex)
                    scroll(book?.bookmarks.first { $0.id == bookmark.id }?.position ?? position)
                }
                return
            }
            scroll(position)
            return
        }
        // A chapter not laid out yet may hold bookmarks saved before pictures took up source
        // text, or an online, Markdown or TXT one the legacy engine saved. Its layout moves them
        // (`bindBrowserChapterPictures`, `legacyChapterTextMover`); the jump reads the moved one.
        if let engine = epubRenderer.engine as? BrowserLayoutPageEngine,
           engine.chapterPagination(forSpine: position.spineIndex, charOffset: 0) == nil {
            Task {
                await engine.preloadChapter(at: position.spineIndex)
                let moved = book?.bookmarks.first { $0.id == bookmark.id }?.position ?? position
                jumpToChapter(moved.spineIndex, charOffset: moved.charOffset)
            }
            return
        }
        jumpToChapter(position.spineIndex, charOffset: position.charOffset)
    }

    /// 標註所在章節內的頁碼（1-based）；CoreText 引擎不可用時回傳 nil。
    func inChapterPageNumber(for bookmark: Bookmark) -> Int? {
        guard usesCoreTextEPUB, let engine = epubRenderer.engine else { return nil }
        let position = bookmark.position
        if let pagination = engine.chapterPagination(
            forSpine: position.spineIndex,
            charOffset: position.charOffset
        ) {
            return pagination.localPageIndex + 1
        }
        // 章節尚未排版：用引擎相同的保守估算（~400 字/頁）。
        return max(0, position.charOffset / 400) + 1
    }

    /// 從清單刪除一筆書籤或標註；標註需同步重繪 overlay。
    func deleteBookmarkEntry(_ bookmark: Bookmark) {
        store.removeBookmark(bookId: bookId, bookmarkId: bookmark.id)
        if bookmark.kind == .underline || bookmark.kind == .highlight {
            syncCoreTextTextAnnotations()
        }
    }

    /// Navigate to a TOC entry, honoring its in-spine anchor so sub-sections of one spine file
    /// land on their own page instead of the file's start.
    ///
    /// An anchor is known only once its spine item is laid out. For one that is not yet — a
    /// Project Gutenberg chapter in a file not read yet — the jump lands once it is: in paged
    /// mode after the item's layout, awaited as an internal link awaits it
    /// (`BrowserLayoutPageEngine.resolveInternalLink`); in scroll mode when the item enters the
    /// scroll window (`resolvePendingScrollTOCEntry`), since the scroll engine lays its chapters
    /// out itself as they come into view.
    func jumpToTOCEntry(_ chapter: BookChapter) {
        let position = tocPosition(for: chapter, engine: epubRenderer.engine)
        guard usesCoreTextEPUB, let engine = epubRenderer.engine,
              let fragment = chapter.fragment, !fragment.isEmpty,
              tocAnchorOffset(for: chapter, engine: engine) == nil else {
            jumpToChapter(position.spineIndex, charOffset: position.charOffset)
            return
        }
        if effectiveScrollMode, epubRenderer.scrollEngine != nil {
            jumpToChapter(position.spineIndex, charOffset: 0)
            pendingScrollTOCEntry = ReaderPendingTOCEntry(entry: chapter, generation: chapterJumpGeneration)
            return
        }
        // A jump from now on: one still waiting for its own chapter (the progress bar's) gives way to it.
        chapterJumpGeneration &+= 1
        let generation = chapterJumpGeneration
        Task { @MainActor in
            await engine.preloadChapter(at: position.spineIndex)
            // Another jump came while the spine item was laid out, or the reader rebuilt its engine.
            guard generation == chapterJumpGeneration, engine === epubRenderer.engine else { return }
            if tocAnchorOffset(for: chapter, engine: engine) == nil {
                logTOCAnchorMiss(chapter, anchorCount: engine.chapterAnchorOffsets(forSpine: position.spineIndex)?.count)
            }
            let resolved = tocPosition(for: chapter, engine: engine)
            jumpToChapter(resolved.spineIndex, charOffset: resolved.charOffset)
        }
    }

    /// The scroll window's chapters changed, on whichever scroll engine is current (a reslice
    /// replaces it). `@Published` announces in `willSet`, from inside the engine's insertion, so
    /// the jump it leads to is made on the next main-queue turn, after the insertion is done.
    var scrollChaptersInserted: AnyPublisher<Void, Never> {
        epubRenderer.$scrollEngine
            .compactMap { $0 }
            .map { $0.$chapterRanges.map { _ in () } }
            .switchToLatest()
            .receive(on: DispatchQueue.main)
            .eraseToAnyPublisher()
    }

    /// Scroll mode: a chapter entered the scroll window. The 目錄 entry waiting at its spine
    /// item's start goes on to its anchor once that is laid out — once.
    func resolvePendingScrollTOCEntry() {
        guard let pending = pendingScrollTOCEntry else { return }
        guard pending.generation == chapterJumpGeneration, let scrollEngine = epubRenderer.scrollEngine else {
            pendingScrollTOCEntry = nil
            AppLogger.render("⟐ tocJump superseded before its anchor was laid out spine=\(pending.entry.index)")
            return
        }
        // Its loading placeholder can enter the window first; the chapter's anchors come with
        // its content.
        guard let anchors = scrollEngine.anchorOffsets(forChapter: pending.entry.index) else { return }
        pendingScrollTOCEntry = nil
        if anchors[pending.entry.fragment ?? ""] == nil { logTOCAnchorMiss(pending.entry, anchorCount: anchors.count) }
        let resolved = tocPosition(for: pending.entry, engine: epubRenderer.engine)
        jumpToChapter(resolved.spineIndex, charOffset: resolved.charOffset)
    }

    /// Landing at the spine item's start when the entry named an anchor is a real miss.
    private func logTOCAnchorMiss(_ chapter: BookChapter, anchorCount: Int?) {
        AppLogger.render("⟐ tocJump anchor not found spine=\(chapter.index) fragment=\((chapter.fragment ?? "").prefix(80)) "
            + "anchors=\(anchorCount ?? -1)")
    }

    /// The opening restore has put the reader on `restoredSpine`: 作品詳情's 目錄 entry, if it
    /// opened the reader, is reached from there, once.
    func openAtOpeningTOCTarget(restoredSpine: Int) {
        guard let target = pendingOpeningTOCTarget else { return }
        pendingOpeningTOCTarget = nil
        guard target.spineIndex == restoredSpine else {
            // The saved position is the entry's spine item; another one means the reader was
            // read elsewhere since, and that position wins.
            AppLogger.render("⟐ openingTOCTarget dropped target=\(target.spineIndex) restored=\(restoredSpine)")
            return
        }
        jumpToTOCEntry(target.entry)
    }

    func jumpToChapter(_ idx: Int, charOffset: Int = 0) {
        guard spineChapters.indices.contains(idx) else { return }
        chapterJumpGeneration &+= 1
        if effectiveScrollMode, epubRenderer.scrollEngine != nil {
            let position = CoreTextReadingPosition(spineIndex: idx, charOffset: charOffset)
            currentChapterIndex = idx
            scrollVisibleChapter = idx
            pendingScrollJumpTarget = position
            moveReaderSession(to: position, source: .jump)
            requestScrollNavigation(to: position)
            ensureChapterReady(chapterIndex: idx, priority: .jump)
            return
        }
        if let engine = epubRenderer.engine, usesCoreTextEPUB {
            let position = CoreTextReadingPosition(spineIndex: idx, charOffset: charOffset)
            AppLogger.render("[FlipTrace] ReaderView.jumpToChapter request spine=\(idx) charOffset=\(charOffset) layoutReady=\(engine.chapterPagination(forSpine: idx, charOffset: charOffset) != nil)")
            ensureReaderNavigator(initialPosition: position)
            setCoreTextExternalTarget(position)
            _ = engine.pageViewController(for: position)
            currentChapterIndex = idx
            if let exactPage = engine.pageIndex(for: position) {
                currentPage = exactPage
                moveReaderSession(to: position, source: .jump, pageIndex: exactPage, totalPages: engine.totalPages)
                AppLogger.render("[FlipTrace] ReaderView.jumpToChapter exact spine=\(idx) page=\(exactPage)")
            } else if let estimatedPage = engine.estimatedGlobalPage(for: position) {
                currentPage = estimatedPage
                moveReaderSession(
                    to: position,
                    source: .jump,
                    pageIndex: estimatedPage,
                    totalPages: engine.totalPages,
                    isEstimated: true
                )
                AppLogger.render("[FlipTrace] ReaderView.jumpToChapter placeholder spine=\(idx) page=\(estimatedPage)")
            } else {
                moveReaderSession(to: position, source: .jump)
            }
            epubRenderer.currentEpubPage = currentPage
            let entryAction = ReaderChapterPresentation.entryRefreshAction(
                chapterIndex: idx,
                usesCoreText: usesCoreTextEPUB,
                loadState: readerViewModel.chapterState(for: idx),
                isContentAvailable: isChapterContentAvailable(at: idx),
                isLayoutAvailable: engine.chapterPagination(forSpine: idx, charOffset: charOffset) != nil
            )
            ensureChapterReady(chapterIndex: idx, priority: .jump)
            if case .notifyChapterDataChanged = entryAction {
                submitChapterContentRefresh(chapterIndex: idx, update: .available)
            }
            if idx > 0 { Task { await engine.preloadChapter(at: idx - 1) } }
            if idx < spineChapters.count - 1 { Task { await engine.preloadChapter(at: idx + 1) } }
        } else {
            currentChapterIndex = idx
            if let p = findChapterFirstPage(idx) { currentPage = p }
            moveReaderSession(to: CoreTextReadingPosition(spineIndex: idx, charOffset: charOffset), source: .jump)
            ensureChapterReady(chapterIndex: idx, priority: .jump)
        }
    }

    func beginReadingStatsSession() {
        guard readingStatsTracker == nil, let currentBook = book else { return }
        readingStatsTracker = ReadingStatsSessionTracker(
            bookId: currentBook.id.uuidString,
            bookTitle: currentBook.title,
            startPosition: currentReadingStatsPosition()
        )
    }

    func relocateReadingStatsPosition() {
        guard var tracker = readingStatsTracker else { return }
        tracker.relocate(to: currentReadingStatsPosition())
        readingStatsTracker = tracker
    }

    func recordReadingStatsPosition(
        _ position: CoreTextReadingPosition,
        source: ReaderLocation.Source
    ) {
        guard var tracker = readingStatsTracker else { return }
        let trackingPosition = readingStatsTrackingPosition(for: position)

        switch source {
        case .settledPage, .scrollCommit:
            tracker.updateVisiblePosition(trackingPosition)
        case .internalLink, .jump, .modeSwitch, .restored, .placeholder:
            tracker.relocate(to: trackingPosition)
        }
        readingStatsTracker = tracker
    }

    func finishReadingStatsSession() {
        guard let tracker = readingStatsTracker else { return }
        if let session = tracker.finish() {
            ReadingStatsStore.shared.recordSession(session)
        }
        readingStatsTracker = nil
    }

    func currentReadingStatsPosition() -> ReadingStatsTrackingPosition? {
        if let engine = epubRenderer.engine, usesCoreTextEPUB {
            if let location = readerSessionCoordinator?.state.location {
                return readingStatsTrackingPosition(
                    for: location.coreTextPosition,
                    engine: engine
                )
            }

            guard engine.totalPages > 0 else { return nil }
            let page = max(0, min(currentPage, engine.totalPages - 1))
            let position = engine.charOffset(forPage: page)
            return readingStatsTrackingPosition(
                for: CoreTextReadingPosition(
                    spineIndex: position.spineIndex,
                    charOffset: position.charOffset
                ),
                engine: engine
            )
        }

        guard !allPages.isEmpty else { return nil }
        let page = max(0, min(currentPage, allPages.count - 1))
        guard let offset = readerOverlayLegacyContentIndex.currentUnitOffset(forPageAt: page) else {
            return nil
        }
        return .global(
            characterOffset: offset,
            globalContentUnitOffset: offset
        )
    }

    func readingStatsTrackingPosition(
        for position: CoreTextReadingPosition
    ) -> ReadingStatsTrackingPosition? {
        if let engine = epubRenderer.engine, usesCoreTextEPUB {
            return readingStatsTrackingPosition(for: position, engine: engine)
        }
        guard !allPages.isEmpty else { return nil }
        let page = max(0, min(currentPage, allPages.count - 1))
        guard let offset = readerOverlayLegacyContentIndex.currentUnitOffset(forPageAt: page) else {
            return nil
        }
        return .global(
            characterOffset: offset,
            globalContentUnitOffset: offset
        )
    }

    func readingStatsTrackingPosition(
        for position: CoreTextReadingPosition,
        engine: any PagedReaderEngine
    ) -> ReadingStatsTrackingPosition {
        .spine(
            position.spineIndex,
            characterOffset: max(0, position.charOffset),
            globalContentUnitOffset: readerContentMetrics(
                for: position,
                engine: engine
            )?.currentUnitOffset
        )
    }

    func readerContentMetrics(
        for position: CoreTextReadingPosition,
        engine: any PagedReaderEngine
    ) -> ReaderContentMetrics? {
        let currentChapterCharacterCount = effectiveScrollMode
            ? epubRenderer.scrollEngine?.characterCount(forChapter: position.spineIndex)
            : nil
        return engine.contentMetrics(
            forSpine: position.spineIndex,
            charOffset: position.charOffset,
            currentChapterCharacterCount: currentChapterCharacterCount
        )
    }

    func rebuildReaderOverlayLegacyContentIndex() {
        readerOverlayLegacyContentIndex = ReaderLegacyContentIndex(
            pages: allPages.map {
                ReaderLegacyContentIndex.Page(
                    chapterIndex: $0.chapterIndex,
                    contentLength: $0.content.count
                )
            }
        )
    }

    func autoSaveProgress(force: Bool = false) {
        guard ReaderProgressSyncPolicy.canPublishIndexPosition(
            isTXT: book?.resolvedPipelineKind == .txt, indexReady: txtIndexReady
        ) else { return }
        guard !isRestoringPosition else { return }
        // The saved position is another device's chapter index's, and the book opened at its
        // start: until a place is read to here, the shelf's progress is that device's too.
        guard !TXTIndexIdentities.shared.positionIsApart(bookId: bookId.uuidString) else { return }

        // Only a laid-out book has a position to save. With no engine yet — a local EPUB
        // still opening, or one that failed to — the chapter and page lists are one-entry
        // placeholders, and the ratios once written from them replaced the real progress
        // with 0%, in either mode (2026-10-16).
        guard let engine = epubRenderer.engine else {
            AppLogger.render("autoSave skipped reason=noEngine")
            return
        }

        // The scroll host is on screen. A fixed-layout book pages whatever the scroll
        // setting says, as `buildBody` draws it, so it saves below from its page engine.
        if usesSessionLocalScrollProgress {
            guard let session = readerSessionCoordinator else {
                AppLogger.render("autoSave scroll skipped reason=noSession")
                return
            }
            // Preserve the actual character position in the library summary;
            // chapter-only progress would move the summary backwards at exit.
            session.synchronizeLibraryProgress(to: store, bookId: bookId, forceSave: force) { position in
                engine.totalProgress(forSpine: position.spineIndex, charOffset: position.charOffset)
            }
            notifySourceSaveRead(isPageTurn: !force)
            return
        }

        let total = engine.totalPages
        guard total > 0 else { return }
        let candidatePage: Int = {
            if currentPage == 0, engine.currentPage > 0 {
                return engine.currentPage
            }
            return currentPage
        }()
        guard let resolved = coreTextPositionIfLayoutReady(engine: engine, page: candidatePage) else {
            AppLogger.render("autoSave coreText skipped page=\(candidatePage) reason=layoutNotReady")
            return
        }
        let spineIndex = resolved.spineIndex
        let charOffset = resolved.charOffset
        currentChapterIndex = spineIndex
        let pct = engine.totalProgress(forSpine: spineIndex, charOffset: charOffset)
        let normalized = min(1.0, max(0.0, pct))
        AppLogger.render(
            "autoSave coreText page=\(candidatePage) spine=\(spineIndex) charOffset=\(charOffset) pct=\(String(format: "%.6f", normalized))"
        )
        store.updatePosition(bookId: bookId, position: normalized, forceSave: force)
        notifySourceSaveRead(isPageTurn: !force)
    }

    func saveProgress() {
        guard ReaderProgressSyncPolicy.canPublishIndexPosition(
            isTXT: book?.resolvedPipelineKind == .txt, indexReady: txtIndexReady
        ) else { return }
        // Where the session already is, there is nothing to commit: a commit is somewhere
        // the reader scrolled to, and one made of a book closed unread was saved as reading.
        if usesSessionLocalScrollProgress,
           let position = autoScrollHandle.positionForPersistence?(),
           position != readerSessionCoordinator?.state.location.coreTextPosition {
            moveReaderSession(to: position, source: .scrollCommit)
        }
        let wasRestoring = isRestoringPosition
        AppLogger.render("saveProgress begin wasRestoring=\(wasRestoring)")
        isRestoringPosition = false
        autoSaveProgress(force: true)
        isRestoringPosition = wasRestoring
        saveCalibreProgress()
        if let navigator = readerSessionCoordinator?.navigator {
            Task { [store, bookId] in
                await navigator.flush()
                store.readingPlaceWritten.send(bookId)
            }
        }
    }

    private func saveCalibreProgress() {
        guard !isRestoringPosition,
              let book = store.readingBook(id: bookId), book.remoteSource != nil,
              let session = activePublicationSession else { return }
        let position: CoreTextReadingPosition?
        let text: String?
        if effectiveScrollMode {
            position = readerSessionCoordinator?.state.location.coreTextPosition
            text = position.flatMap { epubRenderer.scrollEngine?.chapterText(forSpine: $0.spineIndex) }
        } else if let engine = epubRenderer.engine {
            position = coreTextPositionIfLayoutReady(engine: engine,
                page: currentPage == 0 && engine.currentPage > 0 ? engine.currentPage : currentPage)
                .map { CoreTextReadingPosition(spineIndex: $0.spineIndex, charOffset: $0.charOffset) }
            text = position.flatMap { engine.chapterText(forSpine: $0.spineIndex) }
        } else { return }
        guard let position, let text, session.chapters.indices.contains(position.spineIndex) else { return }
        let href = session.chapters[position.spineIndex].href
        let isVertical = (epubRenderer.cachedWritingMode(forSpine: position.spineIndex)
            ?? bookDirection.principalMode).isVertical
        let service = dependencies.calibreProgress
        Task {
            await service.save(book: book, chapterHref: href, position: position, renderedText: text, isVertical: isVertical)
        }
    }

    func refreshCurrentChapter() {
        if let currentBook = book, currentBook.isOnline {
            // Online refresh explicitly requests a new chapter copy. Keep the manual
            // loading surface visible until the active renderer consumes that copy.
            manuallyRefreshingChapterIndex = currentChapterIndex
            retryCurrentChapterLoad()
        } else if book != nil {
            // Local TXT/EPUB refresh rebuilds the current renderer from local content.
            submitChapterContentRefresh(chapterIndex: currentChapterIndex)
        }
    }

    var downloadButtonIcon: String {
        guard let b = book else { return "icloud.and.arrow.down" }
        switch b.offlineDownloadState {
        case .none, .failed:
            return "icloud.and.arrow.down"
        case .paused:
            return "arrow.clockwise.circle"
        case .downloading:
            return "pause.circle"
        case .available:
            return "checkmark.icloud"
        case .partial:
            return "exclamationmark.icloud"
        }
    }

    func handleDownloadAction() {
        guard book?.isOnline == true else { return }
        // All download interaction (range selection, progress, pause/resume, remove)
        // now lives inside the download sheet — open it for every state.
        showDownloadOptions = true
    }

    func startOfflineDownload(startChapterIndex: Int, chapterCount: Int) {
        guard let b = book, b.isOnline else { return }
        readerViewModel.handleDownloadAction(
            book: b,
            store: store,
            startChapterIndex: startChapterIndex,
            chapterCount: chapterCount
        )
    }

    func resumeOfflineDownload() {
        guard let b = book else { return }
        if b.offlineDownloadState == .partial || b.offlineDownloadState == .failed {
            readerViewModel.retryFailedOfflineDownload(book: b, store: store)
        } else {
            readerViewModel.resumeOfflineDownload(book: b, store: store)
        }
    }

    func pauseOfflineDownload() {
        guard let b = book else { return }
        readerViewModel.handleDownloadAction(
            book: b,
            store: store,
            startChapterIndex: 0,
            chapterCount: nil
        )
    }

    func skipFailedOfflineDownload() {
        guard let b = book else { return }
        readerViewModel.skipFailedOfflineDownload(bookId: b.id, store: store)
    }

    /// Source change search has been moved to ReaderViewModel.loadOtherOrigins. This method only triggers it and passes required data.
    /// Every book searches the sources (maintainer 2026-10-26: an imported book changes source
    /// like any other); only one read from a source has an origin to leave out.
    func loadOtherOrigins(forceRefresh: Bool = false) {
        guard let b = book else { return }
        readerViewModel.loadOtherOrigins(
            book: b,
            currentSourceId: ShelfWork.isSourceCopy(b) ? b.bookSourceId : nil,
            enabledSources: BookSourceStore.shared.enabledSources,
            store: store,
            forceRefresh: forceRefresh,
            readingChapter: changeSourceReadingChapter
        )
    }

    /// Display name of the source the book is currently being read from.
    var currentSourceName: String {
        guard let id = book?.bookSourceId,
              let source = BookSourceStore.shared.source(id: id),
              !source.bookSourceName.isEmpty else { return localized("未知來源配置") }
        return source.bookSourceName
    }

}
