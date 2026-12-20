import CoreGraphics
import YueduCoreText

/// What `BrowserLayoutPageEngine` asks of the engine behind it: the one that lays out the
/// chapters under 整章翻譯, and that keeps the book-wide figures (reading progress by
/// chapter size, the saved character offsets) for every chapter.
///
/// The browser engine places that engine's pages among its own: such a chapter's pages
/// are found through `pageIndex(forSpine:charOffset:)` and `localPosition(for:)` and
/// rebased into the browser engine's page space. On iOS it is `CoreTextPageEngine`, which
/// also vends those pages' view controllers (`BrowserFallbackPageVending`).
@MainActor
protocol BrowserFallbackEngine: AnyObject {
    var pageBarsProvider: ((Int) -> ReaderPageBars?)? { get set }
    func refreshPageBars()
    var onChapterReady: ((Int?) -> Void)? { get set }
    var onNavigateToPage: ((Int) -> Void)? { get set }
    var onLinkNavigate: ((Int) -> Void)? { get set }
    var writingModes: BookWritingModes? { get set }

    func start(renderSize: CGSize, bookId: String, preloadingFirstChapter: Bool) async
    @discardableResult
    func preloadChapter(at spineIndex: Int) async -> ChapterLayoutOutcome
    func invalidateLayout(newSize: CGSize) async
    func warmUpNext(currentGlobalPage: Int)
    func cancelPendingWork(cause: LayoutInvalidationCause)
    func notifyChapterDataChanged(at spineIndex: Int) async
    /// A chapter's content arrived or changed: the book-wide unit map reads its size again.
    /// Lays nothing out.
    func updateChapterDataSize(at spineIndex: Int) async
    func updateReadingPosition(_ position: CoreTextReadingPosition)
    func updateRenderSettings(_ settings: ReaderRenderSettings)
    func applyThemeChange(textColor: PlatformColor, backgroundColor: PlatformColor)
    func setTextAnnotations(_ annotations: [CoreTextTextAnnotation])

    func localPosition(for globalPage: Int) -> (spineIndex: Int, localPage: Int)
    func readingPosition(forPage page: Int) -> CoreTextReadingPosition?
    func pageIndex(for position: CoreTextReadingPosition) -> Int?
    func pageIndex(forSpine spineIndex: Int, charOffset: Int) -> Int
    func lastPageIndex(ofChapter spineIndex: Int) -> Int?
    func charOffset(forPage page: Int) -> (spineIndex: Int, charOffset: Int)
    func charOffset(forSpine spineIndex: Int, fragment: String) -> Int?
    func chapterPagination(forSpine spineIndex: Int, charOffset: Int) -> ChapterPagination?
    func chapterText(forSpine spineIndex: Int) -> String?
    func chapterPronunciationHints(forSpine spineIndex: Int) -> [TTSPronunciationHint]
    func chapterAnchorOffsets(forSpine spineIndex: Int) -> [String: Int]?
    func plainText(forPage page: Int) -> String

    /// `characterCount`: the chapter's, as the browser engine laid it out; nil where it did not.
    func totalProgress(forSpine spineIndex: Int, charOffset: Int, characterCount: Int?) -> Double
    func contentMetrics(
        forSpine spineIndex: Int,
        charOffset: Int,
        currentChapterCharacterCount: Int?
    ) -> ReaderContentMetrics?
    /// `characterCount`: each chapter's, as the browser engine laid it out; nil where it did not.
    func position(forProgress progress: Double, characterCount: (Int) -> Int?) -> (spineIndex: Int, charOffset: Int)

    func prefetchPageImages(around globalPage: Int)
}

#if os(iOS)
/// On iOS the engine behind is the legacy CoreText engine, whose pages the browser engine
/// hands out as view controllers.
typealias BrowserFallbackDelegate = BrowserFallbackEngine & BrowserFallbackPageVending
#else
typealias BrowserFallbackDelegate = BrowserFallbackEngine
#endif
