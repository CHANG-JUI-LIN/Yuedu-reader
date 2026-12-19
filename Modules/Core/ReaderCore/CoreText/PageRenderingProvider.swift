import UIKit
import YueduCoreText

// MARK: - PageIndexProviding / CoreTextReadingPositionProviding

/// A UIViewController that tracks its position in the global page sequence.
@MainActor
protocol PageIndexProviding: AnyObject {
    var globalPageIndex: Int { get }
}

@MainActor
protocol CoreTextReadingPositionProviding: AnyObject {
    var coreTextReadingPosition: CoreTextReadingPosition? { get }
}

// MARK: - Capability-Based Reader Engine Contracts

@MainActor
protocol LayoutLifecycle: AnyObject {
    var totalPages: Int { get }
    var currentPage: Int { get }
    var layouts: [Int: CoreTextPaginator.ChapterLayout] { get }
    var renderSize: CGSize { get }
    var offsetStore: CharOffsetStore { get }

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

@MainActor
protocol StablePositionResolving: AnyObject {
    /// Chapter + charOffset -> global page index.
    func pageIndex(forSpine spineIndex: Int, charOffset: Int) -> Int
    /// Stable position -> exact global page index when the layout is ready.
    func pageIndex(for position: CoreTextReadingPosition) -> Int?
    /// Stable position -> best available global page estimate.
    func estimatedGlobalPage(for position: CoreTextReadingPosition) -> Int?
    /// Global page -> stable position when the layout is ready.
    func readingPosition(forPage page: Int) -> CoreTextReadingPosition?
    /// Global page -> (spineIndex, charOffset).
    func charOffset(forPage page: Int) -> (spineIndex: Int, charOffset: Int)
    /// Char offset of an in-spine anchor (a TOC fragment / element id), or nil when the spine
    /// isn't laid out or the anchor is unknown. Lets callers fall back to the spine start.
    func charOffset(forSpine spineIndex: Int, fragment: String) -> Int?
    /// Global page -> (spineIndex, localPage).
    func localPosition(for globalPage: Int) -> (spineIndex: Int, localPage: Int)
    /// Global page index of the last page of a chapter.
    func lastPageIndex(ofChapter spineIndex: Int) -> Int?

    /// Where `charOffset` sits in its chapter's pages — and, by returning nil,
    /// the single honest answer to "is this chapter laid out yet".
    ///
    /// Ask this instead of testing `layouts[spineIndex] != nil`: an engine is
    /// free to keep its layouts somewhere other than the legacy paginator's
    /// dictionary, and the browser engine does.
    func chapterPagination(forSpine spineIndex: Int, charOffset: Int) -> ChapterPagination?

    /// The chapter's plain text in the same offset space as `charOffset`, or
    /// nil when the chapter is not laid out.
    ///
    /// Materialises the whole chapter, so callers that only need "is it laid
    /// out" or a page number must use `chapterPagination` instead.
    func chapterText(forSpine spineIndex: Int) -> String?
    /// The text 整章翻譯 sends for the chapter, and where in it a reader at `readingOffset` of
    /// `chapterText` is; nil when the chapter is not laid out.
    func chapterTranslationText(forSpine spineIndex: Int, readingOffset: Int) -> (text: String, readingOffset: Int)?
    func chapterPronunciationHints(forSpine spineIndex: Int) -> [TTSPronunciationHint]

    /// Element id → char offset for one chapter (TOC fragments, EPUB CFI), or
    /// nil when the chapter is not laid out.
    func chapterAnchorOffsets(forSpine spineIndex: Int) -> [String: Int]?
}

extension StablePositionResolving {
    /// Default: the chapter's own text, which the CoreText path cuts its translations from.
    func chapterTranslationText(forSpine spineIndex: Int, readingOffset: Int) -> (text: String, readingOffset: Int)? {
        chapterText(forSpine: spineIndex).map { ($0, readingOffset) }
    }
    func chapterPronunciationHints(forSpine spineIndex: Int) -> [TTSPronunciationHint] { [] }
    /// Default: engines without in-spine anchors fall back to the spine start.
    func charOffset(forSpine spineIndex: Int, fragment: String) -> Int? { nil }
}

extension StablePositionResolving where Self: LayoutLifecycle {
    /// Default for every engine whose page space IS `layouts` — the CoreText
    /// paged, TXT and fixed-layout engines. `BrowserLayoutPageEngine` overrides
    /// all three, because its chapters live outside that dictionary.
    func chapterPagination(forSpine spineIndex: Int, charOffset: Int) -> ChapterPagination? {
        guard let layout = layouts[spineIndex], !layout.pageRanges.isEmpty else { return nil }
        return ChapterPagination(
            localPageIndex: layout.pageIndex(for: layout.displayOffset(forSource: charOffset)),
            displayPageCount: layout.displayPageCount
        )
    }

    /// The chapter's own text: with 整章翻譯 on, the text without its translations, since
    /// that is the space `charOffset` counts in.
    func chapterText(forSpine spineIndex: Int) -> String? {
        layouts[spineIndex]?.sourceText
    }

    func chapterAnchorOffsets(forSpine spineIndex: Int) -> [String: Int]? {
        layouts[spineIndex]?.anchorOffsets
    }
}

extension PagePositionWalking where Self: StablePositionResolving & LayoutLifecycle {
    /// Index-derived fallback for engines whose page space is not driven by
    /// `ChapterLayout.pageRanges` — today the fixed-layout and browser-layout
    /// engines. Fixed layout never renumbers, so the derivation is exact there.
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

@MainActor
protocol ProgressResolving: AnyObject {
    func plainText(forPage page: Int) -> String
    func totalProgress(forSpine spineIndex: Int, charOffset: Int) -> Double
    func position(forProgress progress: Double) -> (spineIndex: Int, charOffset: Int)
    func contentMetrics(
        forSpine spineIndex: Int,
        charOffset: Int,
        currentChapterCharacterCount: Int?
    ) -> ReaderContentMetrics?
}

extension ProgressResolving {
    func contentMetrics(
        forSpine spineIndex: Int,
        charOffset: Int,
        currentChapterCharacterCount: Int?
    ) -> ReaderContentMetrics? {
        nil
    }
}

@MainActor
protocol InternalLinkResolving: AnyObject {
    func resolveInternalLink(_ href: String, fromSpineIndex spineIndex: Int) async -> Int?
}

/// Engines that surface link taps to the reader. The reader binds this callback
/// through this protocol (cast at CoreTextPagedView), so non-CoreText engines
/// (browser-layout) can drive link navigation too.
///
/// Footnotes are deliberately NOT here. A note is shown as a popover anchored to
/// the marker that was tapped, which only the view that owns the tap can do —
/// routing the text up to SwiftUI could only produce an unanchored sheet, and
/// that sheet was retired.
@MainActor
protocol LinkNavigationProviding: AnyObject {
    var onLinkNavigate: ((Int) -> Void)? { get set }
}

@MainActor
protocol ThemeUpdatable: AnyObject {
    func applyThemeChange(textColor: UIColor, backgroundColor: UIColor)
    func updateRenderSettings(_ settings: ReaderRenderSettings)
}

@MainActor
protocol AnnotationApplying: AnyObject {
    func setTextAnnotations(_ annotations: [CoreTextTextAnnotation])
}

/// Rasterised pixels of a page, for animation overlays — the cover transition's
/// incoming/outgoing image views and the curl back face — and, for an engine that
/// offers it, a live page's own pixels drawn ahead of time.
/// Deliberately NOT a way to stand in for a page in the data source: a page's
/// identity is its reading position, and an image cannot carry one.
@MainActor
protocol SnapshotRenderable: AnyObject {
    /// False for an engine whose `renderSnapshot` is always nil: a 覆蓋 or 水波紋 drag has
    /// nothing to draw with there, so the reader turns its pages without a picture.
    var rendersPageSnapshots: Bool { get }
    func renderSnapshot(forPage globalPage: Int) -> UIImage?
    /// Draws the pages around `globalPage` off the main thread before a turn
    /// needs them. Engines that draw a page cheaply, or not at all, ignore it.
    func prefetchPageImages(around globalPage: Int)
}

extension SnapshotRenderable {
    var rendersPageSnapshots: Bool { true }
    func renderSnapshot(forPage globalPage: Int) -> UIImage? { nil }
    func prefetchPageImages(around globalPage: Int) {}
}

/// Engines that draw 頁眉／頁腳 as part of the page.
///
/// CoreText and BrowserLayout both carry bars in page views and snapshots.
/// Fixed-layout readers retain their separate overlay presentation.
@MainActor
protocol PageBarsProviding: AnyObject {
    /// Global page index → the bars that page should carry.
    var pageBarsProvider: ((Int) -> ReaderPageBars?)? { get set }
    /// The bars' *content* changed (clock tick, battery, style) without the
    /// pagination changing. Drops baked snapshots so a curl back-page cannot show
    /// last minute's clock.
    func refreshPageBars()
}

@MainActor
protocol PageViewControllerVending: AnyObject {
    func pageViewController(at index: Int) -> UIViewController
    func pageViewController(for position: CoreTextReadingPosition) -> UIViewController
}

extension PageViewControllerVending where Self: StablePositionResolving {
    func pageViewController(for position: CoreTextReadingPosition) -> UIViewController {
        if let page = pageIndex(for: position) {
            return pageViewController(at: page)
        }
        return pageViewController(at: 0)
    }
}

typealias PagedReaderEngine =
    LayoutLifecycle
    & StablePositionResolving
    & PagePositionWalking
    & ProgressResolving
    & InternalLinkResolving
    & ThemeUpdatable
    & AnnotationApplying
    & SnapshotRenderable
    & PageViewControllerVending

typealias ScrollReaderEngine =
    ThemeUpdatable
    & AnnotationApplying

typealias PageRenderingProvider = PagedReaderEngine
