import Foundation
import YueduCoreText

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
    /// Every caller that asks "is this chapter laid out" asks this: an engine
    /// keeps its layouts where it likes.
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
    /// The paragraphs of `chapterText`, which has nothing between two of them: what tells
    /// narration where one ends. Empty when the chapter is not laid out.
    func chapterParagraphRanges(forSpine spineIndex: Int) -> [NSRange]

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
    func chapterParagraphRanges(forSpine spineIndex: Int) -> [NSRange] { [] }
    /// Default: engines without in-spine anchors fall back to the spine start.
    func charOffset(forSpine spineIndex: Int, fragment: String) -> Int? { nil }
}
