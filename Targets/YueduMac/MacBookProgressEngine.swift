import CoreGraphics
import YueduCoreText

/// The engine behind `BrowserLayoutPageEngine` on the Mac.
///
/// The Mac has no legacy engine, so this one lays out no chapter: the browser engine lays out
/// every chapter, and one under 整章翻譯, which only the legacy engine shows, stands on its own
/// placeholder page (`RefusedChapterHandling.placeholderPage`). Every page the reader shows is
/// the browser engine's. What it keeps is what the browser
/// engine asks of the engine behind for every chapter: reading progress by chapter size, through
/// the same `BookContentUnits` the iOS engine keeps, so a place reads as the same percentage on
/// the Mac and on the phone.
@MainActor
final class MacBookProgressEngine: BrowserFallbackEngine {
    var pageBarsProvider: ((Int) -> ReaderPageBars?)?
    var onChapterReady: ((Int?) -> Void)?
    var onNavigateToPage: ((Int) -> Void)?
    var onLinkNavigate: ((Int) -> Void)?
    var writingModes: BookWritingModes?

    private let chapterCount: Int
    private let chapterDataSize: @Sendable (Int) async -> Int
    private var contentUnits = BookContentUnits()
    private var scanTask: Task<Void, Never>?

    /// `chapterDataSize` is a chapter's source size in bytes, as the iOS engine reads it
    /// (`PublicationSession.chapterDataSize`).
    init(chapterCount: Int, chapterDataSize: @escaping @Sendable (Int) async -> Int) {
        self.chapterCount = chapterCount
        self.chapterDataSize = chapterDataSize
    }

    // MARK: Lifecycle

    /// Reads every chapter's size in the background; progress counts by chapter until it lands.
    func start(renderSize: CGSize, bookId: String, preloadingFirstChapter: Bool) async {
        scanTask?.cancel()
        contentUnits = BookContentUnits()
        let count = chapterCount
        let size = chapterDataSize
        scanTask = Task { [weak self] in
            guard let sizes = await BookContentUnits.scan(chapterCount: count, size: size),
                  let self, !Task.isCancelled else {
                AppLogger.cache("[MacProgress] chapter size scan stopped", level: .notice)
                return
            }
            self.contentUnits = BookContentUnits(scanned: sizes)
            self.onChapterReady?(nil)
        }
    }

    /// Never asked on the Mac: a chapter under 整章翻譯 stands on its placeholder page.
    func preloadChapter(at spineIndex: Int) async -> ChapterLayoutOutcome { .contentUnavailable }
    func invalidateLayout(newSize: CGSize) async {}
    func warmUpNext(currentGlobalPage: Int) {}
    /// The book closed: the size scan stops. Only then: nothing starts it again.
    func cancelPendingWork(cause: LayoutInvalidationCause) {
        guard cause == .readerTeardown else { return }
        scanTask?.cancel()
        scanTask = nil
    }
    func notifyChapterDataChanged(at spineIndex: Int) async {}
    /// An EPUB chapter's size is its archive entry's: comments and translations added to it
    /// leave it as it is.
    func updateChapterDataSize(at spineIndex: Int) async {}
    func updateReadingPosition(_ position: CoreTextReadingPosition) {}
    func updateRenderSettings(_ settings: ReaderRenderSettings) {}
    func applyThemeChange(textColor: PlatformColor, backgroundColor: PlatformColor) {}
    func setTextAnnotations(_ annotations: [CoreTextTextAnnotation]) {}
    func refreshPageBars() {}
    func prefetchPageImages(around globalPage: Int) {}

    // MARK: Pages: it holds none

    func localPosition(for globalPage: Int) -> (spineIndex: Int, localPage: Int) { (0, 0) }
    func readingPosition(forPage page: Int) -> CoreTextReadingPosition? { nil }
    func pageIndex(for position: CoreTextReadingPosition) -> Int? { nil }
    func pageIndex(forSpine spineIndex: Int, charOffset: Int) -> Int { 0 }
    func lastPageIndex(ofChapter spineIndex: Int) -> Int? { nil }
    func charOffset(forPage page: Int) -> (spineIndex: Int, charOffset: Int) { (0, 0) }
    func charOffset(forSpine spineIndex: Int, fragment: String) -> Int? { nil }
    func chapterPagination(forSpine spineIndex: Int, charOffset: Int) -> ChapterPagination? { nil }
    func chapterText(forSpine spineIndex: Int) -> String? { nil }
    func chapterPronunciationHints(forSpine spineIndex: Int) -> [TTSPronunciationHint] { [] }
    func chapterAnchorOffsets(forSpine spineIndex: Int) -> [String: Int]? { nil }
    func plainText(forPage page: Int) -> String { "" }

    // MARK: Progress

    func totalProgress(forSpine spineIndex: Int, charOffset: Int, characterCount: Int?) -> Double {
        contentUnits.progress(spineIndex: spineIndex, charOffset: charOffset,
                              chapterCount: chapterCount, characterCount: characterCount).fraction
    }

    func contentMetrics(
        forSpine spineIndex: Int,
        charOffset: Int,
        currentChapterCharacterCount: Int?
    ) -> ReaderContentMetrics? {
        contentUnits.metrics(spineIndex: spineIndex, charOffset: charOffset,
                             currentChapterCharacterCount: currentChapterCharacterCount)
    }

    func position(forProgress progress: Double, characterCount: (Int) -> Int?) -> (spineIndex: Int, charOffset: Int) {
        contentUnits.place(forProgress: progress, chapterCount: chapterCount, characterCount: characterCount)
    }
}
