import CoreGraphics

/// How the reader drives a page engine: opening it, laying chapters out, and hearing of them.
@MainActor
protocol LayoutLifecycle: AnyObject {
    var totalPages: Int { get }
    var currentPage: Int { get }
    var renderSize: CGSize { get }

    func start(renderSize: CGSize, bookId: String) async
    @discardableResult
    func preloadChapter(at spineIndex: Int) async -> ChapterLayoutOutcome
    func invalidateLayout(newSize: CGSize) async
    func warmUpNext(currentGlobalPage: Int)
    func cancelPendingWork(cause: LayoutInvalidationCause)
    func notifyChapterDataChanged(at spineIndex: Int) async
    func notifyChapterDataAvailable(at spineIndex: Int) async -> ChapterLayoutOutcome
    /// The reader's authoritative stable destination/settled position, before loading.
    func updateReadingPosition(_ position: CoreTextReadingPosition)

    var onChapterReady: ((Int?) -> Void)? { get set }
    var onNavigateToPage: ((Int) -> Void)? { get set }

    /// An attempt to lay a chapter out ended without one, while a placeholder for that
    /// chapter is what the reader is looking at.
    ///
    /// The counterpart to `onChapterReady`, and needed for the same reason: a layout
    /// that never arrives is as much a fact about the chapter as one that does, and
    /// without this the paged view could see the 載入中 page but never learn that the
    /// attempt behind it had already given up.
    var onChapterLayoutUnresolved: ((Int, ChapterLayoutOutcome) -> Void)? { get set }
}

extension LayoutLifecycle {
    func updateReadingPosition(_ position: CoreTextReadingPosition) {}

    func notifyChapterDataAvailable(at spineIndex: Int) async -> ChapterLayoutOutcome {
        await preloadChapter(at: spineIndex)
    }
}

extension PagePositionWalking where Self: StablePositionResolving & LayoutLifecycle {
    /// Index-derived fallback for engines whose page space is not driven by
    /// `ChapterLayout.pageRanges` — today the fixed-layout engine, which never
    /// renumbers, so the derivation is exact there. The browser-layout engine walks
    /// its own: a chapter counts only its first page until the rest are laid out.
    /// The result is still converted straight back to a position, so nothing
    /// outside this method ever holds an index.
    func positionAfter(_ position: CoreTextReadingPosition) -> CoreTextReadingPosition? {
        guard let page = pageIndex(for: position), page + 1 < totalPages else { return nil }
        return readingPosition(forPage: page + 1)
    }

    func positionBefore(_ position: CoreTextReadingPosition) -> CoreTextReadingPosition? {
        guard let page = pageIndex(for: position), page > 0 else { return nil }
        return readingPosition(forPage: page - 1)
    }
}
