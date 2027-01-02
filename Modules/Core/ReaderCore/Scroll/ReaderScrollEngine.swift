import Combine
import CoreText
import Foundation
import UIKit
import YueduCoreText
import YueduCoreTextTypography

/// A lightweight value that captures where the reader stopped scrolling.
/// Committed once on scroll-end — never inside scrollViewDidScroll.
struct ScrollProgress {
    let chapter: Int
    let charOffset: Int
    let percentage: Double
}

/// Continuous host data: the browser engine's paint tiles for each laid-out chapter, and a
/// placeholder row for a chapter without its content (`ScrollChapterPlaceholder`).
/// Operates alongside the page-oriented engine without interfering with it.
@MainActor
final class ReaderScrollEngine: ObservableObject, ScrollReaderEngine {

    // MARK: - Published

    /// Every item in scroll order, tiles and placeholder rows; UICollectionView maps 1:1 to cells
    @Published private(set) var chunks: [ReaderScrollItem] = [] {
        didSet { geometryStoreIsStale = true }
    }
    /// chapter → index range within chunks (inclusive start, exclusive end)
    @Published private(set) var chapterRanges: [Int: Range<Int>] = [:]
    @Published private(set) var isReady: Bool = false
    /// Annotations as the reader stores them, in each chapter's own text, where the tiles draw them.
    @Published var textAnnotations: [CoreTextTextAnnotation] = []

    /// Scroll-only chapters need not exist in the paged engine's layout cache.
    /// A laid-out chapter's text, in canonical UTF-16 offset space; nil for one on its placeholder.
    func chapterText(forSpine spine: Int) -> String? {
        browserChapter(at: spine)?.attributedString.string
    }

    /// The text 整章翻譯 sends for a chapter, and where in it a reader at `readingOffset` of
    /// its own text is: the chapter's units of text, what its translations are laid out by
    /// (`BrowserReaderTranslation.serviceText`).
    func chapterTranslationText(forSpine spine: Int, readingOffset: Int) -> (text: String, readingOffset: Int)? {
        guard let chapter = browserChapter(at: spine) else { return nil }
        return BrowserReaderTranslation.serviceText(chapter.textUnits, readingOffset: readingOffset)
    }

    /// UTF-16 character counts retained independently of rendered chunks so
    /// scroll positions can be converted to stable book-wide content units.
    private var chapterCharacterCounts: [Int: Int] = [:]
    /// Anchor id → offset, in the chapter's own text, for the chapters this engine laid out:
    /// what a 目錄 entry's `#fragment` resolves against in scroll mode.
    private var chapterAnchorOffsets: [Int: [String: Int]] = [:]

    // MARK: - Scroll geometry

    /// Owns the collection geometry derived from current tiles/chunks. Browser
    /// tiles include estimated offscreen extent; viewport commits replace their
    /// geometry after demand has been measured.
    private let geometryStore = FragmentGeometryStore()

    /// Derived, never incrementally maintained. `insert` alone has three branches that each
    /// re-derive the chunk list, and a store updated in lockstep with them would be a second
    /// bookkeeping path free to drift. The `didSet` on `chunks` makes it structurally impossible
    /// for a mutation to skip invalidation.
    ///
    /// Deliberately keyed off `chunks` only. It used to also watch `chapterRanges`, which was
    /// worse than redundant: the store *read* both, and the two are assigned one after the other,
    /// so a rebuild triggered in between saw a chunk list its ranges did not cover.
    private var geometryStoreIsStale = true

    private func rebuiltGeometryStore() -> FragmentGeometryStore {
        guard geometryStoreIsStale else { return geometryStore }
        geometryStoreIsStale = false
        geometryStore.removeAll()
        let isVertical = renderSettings.writingMode.isVertical

        // Grouped from `chunks` alone — see `ChapterOutline.grouped`.
        //
        // The first version derived the grouping from `chapterRanges` instead, and that was a
        // real defect: `chunks` and `chapterRanges` are two separately `@Published` properties
        // that `insert` assigns one after the other, so any observer running between the two
        // assignments — a SwiftUI update, a Combine subscriber, a layout pass — rebuilt the store
        // from ranges that no longer covered every chunk. The uncovered chunks fell off the end
        // of the flat index and reported an extent of zero, which the next pass then corrected.
        // That is what made a restored reading position visibly bounce before settling.
        for outline in ChapterOutline.grouped(chunks: chunks, extent: {
            isVertical ? $0.width : $0.height
        }) {
            geometryStore.setOutline(outline)
        }
        return geometryStore
    }

    /// Extent of the item at `index` along the scroll axis, as the geometry store reports it.
    ///
    /// `nil` means the index is past the end of the loaded content — the same condition the
    /// caller already has to handle when indexing `chunks`.
    func scrollExtent(at index: Int) -> CGFloat? {
        rebuiltGeometryStore().height(atFlatIndex: index)
    }

    /// Total extent of everything loaded. Stage 2's custom layout reads `contentSize` from here
    /// instead of summing `sizeForItemAt` over every item, which is what forces eager layout today.
    var loadedScrollExtent: CGFloat {
        rebuiltGeometryStore().totalHeight
    }

    /// Diagnostics only. Must always equal `chunks.count`; anything else means the geometry store
    /// and the chunk list disagree about how many items exist, which shows up on screen as items
    /// with zero extent and a reading position that lands in the wrong place.
    var geometryFragmentCount: Int {
        rebuiltGeometryStore().flatFragmentCount
    }

    /// Diagnostics only: chapter order as the geometry store sees it, which is the order the flat
    /// index walks. A mismatch with the on-screen chapter order misplaces every item after the
    /// first divergence.
    var geometryChapterOrder: [Int] {
        rebuiltGeometryStore().chapterOrder
    }

    /// Change event stream: VC subscribes to perform insertRows / contentOffset compensation
    enum Event {
        case reset(restorePosition: CoreTextReadingPosition?)
        /// Chunks landed at `range` in `chunks`. There is no top/bottom distinction any more:
        /// position is now re-derived from the reading position after every structural change,
        /// so the view never needs to know which side content arrived on in order to compensate.
        case chunksInserted(range: Range<Int>, chapter: Int)
    }
    let events = PassthroughSubject<Event, Never>()
    var onChapterContentRequired: ((Int) -> Void)?

    // MARK: - Inputs

    /// Lays every chapter out (`BrowserLayoutPageEngine.makeScrollChapter`): the book's engine.
    let pages: BrowserLayoutPageEngine
    /// A publisher EPUB's chapter modes (`BookWritingModes`), the resolver the paged engines ask. The
    /// engine shows one *segment*, consecutive chapters laid out in `renderSettings.writingMode`, and
    /// never loads a chapter of another mode: one collection view has one scroll axis. `nil` for a
    /// book laid out in one mode.
    var writingModes: BookWritingModes?
    private(set) var renderSettings: ReaderRenderSettings
    private(set) var contentWidth: CGFloat = 0
    /// Along-scroll size of one viewport: what a chapter is laid out against, how long a chapter's
    /// placeholder is, and in vertical writing how wide its tiles are.
    private var viewportExtent: CGFloat = 0

    /// Chapters currently being laid out (deduplication)
    private var slicingChapters: [Int: UUID] = [:]
    /// Relayouts of this engine still preparing.
    private var reslicesUnderWay = 0
    /// Resumed when the last in-flight `loadChapter` returns, so `waitForViewportIdle`
    /// covers a chapter that is still arriving — from a boundary, a restart or a
    /// retry — not only one that is already laying out.
    private var loadIdleWaiters: [CheckedContinuation<Void, Never>] = []
    private var inFlightLoads = 0
    /// Chapters whose tiles or placeholder rows have been prepared
    private var loadedChapters: Set<Int> = []
    /// Chapters that could not be laid out because their online content was not cached yet.
    /// Was `[Int: Bool]`, where the Bool recorded a prepend direction that no longer decides
    /// anything now that `insert` places by chapter index.
    private var pendingMissingChapters: Set<Int> = []
    /// Chapters currently standing in for real content with a 載入中 placeholder row.
    /// Paged mode renders a placeholder page for these; scroll mode used to render
    /// nothing at all, which is why an uncached chapter appeared as a blank screen.
    private var placeholderChapters: Set<Int> = []
    /// Chapters whose build threw: they stand on a 章節載入失敗 placeholder (also in
    /// `placeholderChapters`) and are not loaded again until a reslice builds a new
    /// layout — a failure is reported, never retried on every scroll frame.
    private var failedChapters: Set<Int> = []
    /// Chapters found to be laid out in another mode than this segment's: where it ends.
    private var segmentBoundaries: Set<Int> = []
    /// Latest-wins guard for overlapping settings/content reslices.
    private var resliceGeneration: UInt64 = 0

    // MARK: - Init

    init(pages: BrowserLayoutPageEngine, renderSettings: ReaderRenderSettings) {
        self.pages = pages
        self.renderSettings = renderSettings
    }

    var chapterCount: Int { pages.chapterCount }

    func chapterTitle(at index: Int) -> String { pages.chapterTitle(at: index) }

    // MARK: - Lifecycle

    /// Prepare the starting chapter and adjacent content; Browser text remains demand-driven.
    /// `isStillWanted` false: a newer relayout took this start's place, or is to come with settings
    /// this engine does not hold. It prepares no more.
    /// - Returns: false where the starting chapter's preparation was retired: nothing is shown.
    @discardableResult
    func start(
        initialChapter: Int,
        contentWidth: CGFloat,
        viewportExtent: CGFloat = 0,
        loadAdjacentChapters: Bool = true,
        isStillWanted: () -> Bool = { true }
    ) async -> Bool {
        let generation = resliceGeneration
        self.contentWidth = contentWidth
        self.viewportExtent = viewportExtent
        let clamped = max(0, min(initialChapter, max(0, chapterCount - 1)))
        guard await loadChapterThroughRetirement(clamped, isStillWanted: isStillWanted) == .ended else { return false }
        guard generation == resliceGeneration, !Task.isCancelled else { return true }
        if segmentBoundaries.contains(clamped) {
            // Whoever started this engine skipped `EPUBPageRenderer.enterScrollSegment`, the one way
            // to scroll to a chapter of another mode. Laying it out in this segment's mode would be
            // wrong, so nothing is shown and the reslice reports the failure.
            AppLogger.render("Scroll engine started on a chapter outside its segment", context: [
                "spine": clamped, "segmentMode": String(describing: renderSettings.writingMode),
            ], level: .error)
            return true
        }
        isReady = true
        guard loadAdjacentChapters else { return true }
        if clamped + 1 < chapterCount {
            await loadChapter(clamped + 1)
        }
        guard generation == resliceGeneration, !Task.isCancelled else { return true }
        if clamped - 1 >= 0 {
            await loadChapter(clamped - 1)
        }
        return true
    }

    /// Called when near the bottom; appends the next chapter
    /// A chapter already known to be uncached is skipped: it is standing on a loading
    /// placeholder and its fetch is already requested, so `retryChapterIfNeeded` owns
    /// resuming it. Without this guard the caller — `scrollViewDidScroll`, i.e. every
    /// frame near a boundary — kept re-entering the build only to hit `contentNotCached`
    /// again, re-requesting the same chapter on every frame.
    func ensureChapterAhead(of chapterIndex: Int) {
        let next = chapterIndex + 1
        guard next < chapterCount,
              !loadedChapters.contains(next),
              !failedChapters.contains(next),
              slicingChapters[next] == nil,
              !pendingMissingChapters.contains(next),
              !segmentBoundaries.contains(next) else { return }
        Task { await loadChapter(next) }
    }

    /// Called when near the top; loads the previous chapter. The view re-applies the reading
    /// position afterwards, so there is no offset compensation for the caller to handle.
    func ensureChapterBehind(of chapterIndex: Int) {
        let prev = chapterIndex - 1
        guard prev >= 0,
              !loadedChapters.contains(prev),
              !failedChapters.contains(prev),
              slicingChapters[prev] == nil,
              !pendingMissingChapters.contains(prev),
              !segmentBoundaries.contains(prev) else { return }
        Task { await loadChapter(prev) }
    }

    /// The chapter after `chapter` when it is known to be in another mode: the next segment starts
    /// there. `nil` while it is unresolved, in this segment, or past the end of the book.
    func segmentBoundary(after chapter: Int) -> Int? {
        segmentBoundaries.contains(chapter + 1) ? chapter + 1 : nil
    }

    /// The chapter before `chapter` when it is known to be in another mode: the previous segment
    /// ends there.
    func segmentBoundary(before chapter: Int) -> Int? {
        segmentBoundaries.contains(chapter - 1) ? chapter - 1 : nil
    }

    /// Reslice (settings changed): drop every item and lay the book out again from the specified chapter
    @discardableResult
    func reslice(
        restoreAt chapterIndex: Int,
        contentWidth: CGFloat,
        viewportExtent: CGFloat? = nil,
        restorePosition: CoreTextReadingPosition? = nil
    ) async -> Bool {
        resliceGeneration &+= 1
        reslicesUnderWay += 1
        defer { reslicesUnderWay -= 1 }
        let generation = resliceGeneration
        let resolvedViewportExtent = viewportExtent ?? self.viewportExtent

        let replacement = ReaderScrollEngine(pages: pages, renderSettings: renderSettings)
        replacement.writingModes = writingModes
        replacement.onChapterContentRequired = onChapterContentRequired
        let prepared = await replacement.start(
            initialChapter: chapterIndex,
            contentWidth: contentWidth,
            viewportExtent: resolvedViewportExtent,
            loadAdjacentChapters: false,
            // New settings reach this engine, not the replacement: prepared again, it would give
            // its old ones back to the page engine.
            isStillWanted: { generation == self.resliceGeneration && self.renderSettings == replacement.renderSettings }
        )

        guard generation == resliceGeneration, !Task.isCancelled else {
            return false
        }
        // Its preparation was retired: it holds nothing, and the text on screen stays.
        guard prepared else { return false }
        // Loads may start on the displayed engine while the replacement is building.
        // They also belong to the old viewport, even though they began after this reslice.
        resliceGeneration &+= 1
        self.contentWidth = contentWidth
        self.viewportExtent = resolvedViewportExtent
        chunks = replacement.chunks
        chapterRanges = replacement.chapterRanges
        // The replacement bound its chapters to itself; this engine owns them now.
        for spine in chapterRanges.keys {
            if let chapter = browserChapter(at: spine) { bindViewportSnapshots(of: chapter) }
        }
        chapterCharacterCounts = replacement.chapterCharacterCounts
        chapterAnchorOffsets = replacement.chapterAnchorOffsets
        loadedChapters = replacement.loadedChapters
        slicingChapters = [:]
        pendingMissingChapters = replacement.pendingMissingChapters
        placeholderChapters = replacement.placeholderChapters
        failedChapters = replacement.failedChapters
        segmentBoundaries = replacement.segmentBoundaries
        isReady = replacement.isReady
        events.send(.reset(restorePosition: restorePosition))
        return chapterRanges[chapterIndex]?.isEmpty == false
    }

    func updateRenderSettings(_ settings: ReaderRenderSettings) {
        renderSettings = settings
    }

    /// Drops the chapter's scroll layout, so its next load lays it out again.
    func invalidateChapterDocument(at chapterIndex: Int) {
        guard chapterIndex >= 0, chapterIndex < chapterCount else { return }
        pages.discardScrollChapter(at: chapterIndex)
    }

    /// Only the colors change. The settings are copied rather than rebuilt field by field: the
    /// rebuild listed its fields by hand and silently dropped the five added after it (dialogue
    /// bubbles, 繁簡轉換, translation, the book, bottom justify).
    func applyThemeChange(textColor: UIColor, backgroundColor: UIColor) {
        var settings = renderSettings
        settings.textColor = textColor
        settings.backgroundColor = backgroundColor
        renderSettings = settings
    }

    func setTextAnnotations(_ annotations: [CoreTextTextAnnotation]) {
        textAnnotations = annotations
    }

    /// In the chapter's own text, like every position.
    func characterCount(forChapter chapterIndex: Int) -> Int? {
        chapterCharacterCounts[chapterIndex]
    }

    /// The chapter's anchors, in its own text; nil until the chapter is laid out here.
    func anchorOffsets(forChapter chapterIndex: Int) -> [String: Int]? {
        chapterAnchorOffsets[chapterIndex]
    }

    @discardableResult
    func retryChapterIfNeeded(_ chapterIndex: Int) async -> Bool {
        // Read, never consume: `loadChapter` clears this entry once the chapter is
        // actually laid out and re-arms it when the content is still uncached. Removing it
        // up front lost the chapter permanently whenever the load below threw for any
        // other reason, because nothing else records that it is still missing — and with
        // the loading placeholder in place that strands a visible 載入中 block.
        guard pendingMissingChapters.contains(chapterIndex),
              !loadedChapters.contains(chapterIndex),
              slicingChapters[chapterIndex] == nil
        else { return false }

        // The boundary-order repair that used to live here is gone: `insert` now places by
        // chapter index, which is the general form of what it was approximating for the two
        // cases where the pending chapter had drifted outside the rendered range.
        ChapterRetryLog.record(
            .scrollPlaceholderStuck,
            chapter: chapterIndex,
            bookId: nil,
            detail: "still on its placeholder after the first load"
        )
        // Its content arrived once, and nothing asks for the chapter again: the scroll host asks
        // for the chapters past the rows there are, and its 載入中 placeholder is one.
        await loadChapterThroughRetirement(chapterIndex)
        return loadedChapters.contains(chapterIndex)
    }

    // MARK: - Internal load

    private enum LoadEnd {
        /// Laid out, on a placeholder, or no longer this load's to place.
        case ended
        /// Its preparation was retired under it (`cancelPendingWork`, new settings).
        case retired
    }

    /// `loadChapter`, again for as long as its preparation is retired and it is still wanted.
    ///
    /// The page engine retires every preparation when the app leaves the foreground and at every
    /// refresh (`cancelPendingWork`), whoever still waits for one: the chapter is prepared again,
    /// under this engine's settings. The page engine's may differ from them: a refresh carries
    /// the book's writing mode, and the segment on screen may be of the other. Taken for new
    /// settings, a neighbour's arrival there left the reader on 載入中. Not once the reader closed,
    /// nor under a relayout: at another size, each would retire the other's preparation in turn, and
    /// the relayout, or the one that takes its place, replaces every row this engine shows.
    @discardableResult
    private func loadChapterThroughRetirement(_ chapterIndex: Int, isStillWanted: () -> Bool = { true }) async -> LoadEnd {
        let generation = resliceGeneration
        var end: LoadEnd
        repeat { end = await loadChapter(chapterIndex) } while end == .retired
            && generation == resliceGeneration && !Task.isCancelled && isStillWanted()
            && reslicesUnderWay == 0 && !pages.isReaderClosed
        return end
    }

    /// Lays a single chapter out, placing it in chapter order (see `insertionIndex`).
    @discardableResult
    private func loadChapter(_ chapterIndex: Int) async -> LoadEnd {
        guard chapterIndex >= 0, chapterIndex < chapterCount else { return .ended }
        guard !Task.isCancelled,
              !loadedChapters.contains(chapterIndex), !failedChapters.contains(chapterIndex),
              slicingChapters[chapterIndex] == nil else { return .ended }
        let generation = resliceGeneration
        let loadID = UUID()
        slicingChapters[chapterIndex] = loadID
        inFlightLoads += 1
        defer {
            // Reslice can replace this chapter's owner while the old layout is suspended.
            // Only the task that installed this entry may release it.
            if slicingChapters[chapterIndex] == loadID {
                slicingChapters.removeValue(forKey: chapterIndex)
            }
            inFlightLoads -= 1
            if inFlightLoads == 0 {
                let waiters = loadIdleWaiters
                loadIdleWaiters.removeAll()
                for waiter in waiters { waiter.resume() }
            }
        }

        if let writingModes {
            // A segment's mode changes only by a reslice, whose new engine finds its own boundaries:
            // the chapters it was asked to load and are of another mode.
            let mode = await writingModes.scrollWritingMode(forSpine: chapterIndex)
            guard generation == resliceGeneration, !Task.isCancelled else { return .ended }
            guard mode == renderSettings.writingMode else {
                segmentBoundaries.insert(chapterIndex)
                return .ended
            }
            segmentBoundaries.remove(chapterIndex)
        }

        let loadStart = SourcePerfTrace.now
        do {
            let chapter = try await pages.makeScrollChapter(
                at: chapterIndex, settings: renderSettings,
                contentSize: renderSettings.writingMode.isVertical
                    ? CGSize(width: max(1, viewportExtent), height: contentWidth)
                    : CGSize(width: contentWidth, height: max(1, viewportExtent)))
            guard generation == resliceGeneration, !Task.isCancelled else { return .ended }
            chapterCharacterCounts[chapterIndex] = (chapter.document.sourceText as NSString).length
            chapterAnchorOffsets[chapterIndex] = chapter.facts?.anchorOffsets ?? chapter.document.anchorOffsets
            let vacatedIndex = removeLoadingPlaceholder(for: chapterIndex)
            bindViewportSnapshots(of: chapter)
            insert(items: chapter.tiles(width: contentWidth, heightCap: renderSettings.writingMode.isVertical
                                            ? max(1, viewportExtent) : browserPaintTileHeight),
                   chapterIndex: chapterIndex, at: vacatedIndex)
            loadedChapters.insert(chapterIndex)
            pendingMissingChapters.remove(chapterIndex)
            SourcePerfTrace.record("browser.scroll.loadChapter", "spine=\(chapterIndex) height=\(chapter.document.contentHeight)",
                                   since: loadStart, thresholdMs: 0)
        } catch is BrowserChapterContentPending {
            guard generation == resliceGeneration, !Task.isCancelled else { return .ended }
            requireContent(of: chapterIndex)
        } catch is CancellationError {
            // A superseded preparation (a newer layout generation took over), not a failure.
            return .retired
        } catch {
            guard generation == resliceGeneration, !Task.isCancelled else { return .ended }
            AppLogger.render("[ScrollEngine] buildChapter error chapter=\(chapterIndex) error=\(error)")
            insertFailurePlaceholder(for: chapterIndex)
        }
        return .ended
    }

    /// The chapter's content has not arrived: it stands on its 載入中 placeholder, and the
    /// reader is asked for it (`retryChapterIfNeeded` loads it once supplied).
    private func requireContent(of chapterIndex: Int) {
        pendingMissingChapters.insert(chapterIndex)
        AppLogger.render("[ScrollEngine] chapter content missing chapter=\(chapterIndex)")
        insertLoadingPlaceholder(for: chapterIndex)
        onChapterContentRequired?(chapterIndex)
    }

    // MARK: - Loading placeholder

    enum ChapterPlaceholder { case loading, failed }

    /// What a chapter stands on while it has no content: its 載入中 placeholder, or its
    /// 章節載入失敗 one. nil for a chapter with its content.
    func placeholder(ofChapter chapterIndex: Int) -> ChapterPlaceholder? {
        guard placeholderChapters.contains(chapterIndex) else { return nil }
        return failedChapters.contains(chapterIndex) ? .failed : .loading
    }

    /// Stands a chapter up as "title + 載入中" while its content is fetched, matching what
    /// paged mode already does with a placeholder page. Without this a chapter whose
    /// content has not arrived contributes no items, so jumping into it — or scrolling
    /// to a chapter boundary — showed a blank surface with nothing to indicate a fetch was
    /// running. Replaced in place by `loadChapter` as soon as the real content is laid out.
    private func insertLoadingPlaceholder(for chapterIndex: Int) {
        insertPlaceholder(.loading, for: chapterIndex)
    }

    /// Stands a chapter whose build threw up as "title + 章節載入失敗", in the slot its
    /// 載入中 placeholder held if it had one — the scroll counterpart of the paged
    /// engine's failure page. Without it the chapter contributed no items: a blank
    /// gap the reader scrolled straight past with nothing saying a chapter was missing.
    private func insertFailurePlaceholder(for chapterIndex: Int) {
        let vacatedIndex = removeLoadingPlaceholder(for: chapterIndex)
        pendingMissingChapters.remove(chapterIndex)
        failedChapters.insert(chapterIndex)
        insertPlaceholder(.failed, for: chapterIndex, at: vacatedIndex)
    }

    private func insertPlaceholder(_ kind: ChapterPlaceholder, for chapterIndex: Int, at index: Int? = nil) {
        guard contentWidth > 0,
              !placeholderChapters.contains(chapterIndex),
              !loadedChapters.contains(chapterIndex)
        else { return }
        let placeholder = ScrollChapterPlaceholder(chapterIndex: chapterIndex, kind: kind,
                                                   title: chapterTitle(at: chapterIndex),
                                                   settings: renderSettings, contentWidth: contentWidth,
                                                   minimumExtent: viewportExtent)
        placeholderChapters.insert(chapterIndex)
        insert(items: [.placeholder(placeholder)], chapterIndex: chapterIndex, at: index)
    }

    /// Removes a chapter's placeholder rows and closes the gap, returning the index the
    /// placeholder occupied so the real content can take exactly that slot. Deliberately
    /// does not publish an event: the caller inserts the real tiles immediately
    /// afterwards, and the resulting row-count mismatch routes the collection view
    /// through its position-preserving reload.
    @discardableResult
    private func removeLoadingPlaceholder(for chapterIndex: Int) -> Int? {
        guard placeholderChapters.remove(chapterIndex) != nil,
              let range = chapterRanges.removeValue(forKey: chapterIndex),
              !range.isEmpty
        else { return nil }
        chunks.removeSubrange(range)
        let delta = range.count
        var newRanges: [Int: Range<Int>] = [:]
        for (chapter, existing) in chapterRanges {
            newRanges[chapter] = existing.lowerBound >= range.upperBound
                ? (existing.lowerBound - delta)..<(existing.upperBound - delta)
                : existing
        }
        chapterRanges = newRanges
        return range.lowerBound
    }

    /// Where a chapter's chunks belong in `chunks` — decided by **chapter order**, never by
    /// arrival order.
    ///
    /// `loadChapter` runs concurrently and finishes out of order. A device log captured
    /// `order=[256, 258]` → `[256, 258, 257]` → `[256, 258, 257, 259]`: chapter 258's text sat
    /// physically above 257's, so scrolling down from 256 reached 258 and only then 257. The book
    /// itself was out of order.
    ///
    /// The cause was placing by a `prepend` flag that recorded the direction a chapter was first
    /// *requested* in, not where it belonged once its neighbours arrived. `retryChapterIfNeeded`
    /// carried a hand-rolled repair for the two boundary cases; deciding position from the chapter
    /// index covers those and every case between them, so that repair is gone.
    private func insertionIndex(forChapter chapterIndex: Int) -> Int {
        chunks.firstIndex { $0.chapterIndex > chapterIndex } ?? chunks.endIndex
    }

    private func insert(
        items newChunks: [ReaderScrollItem],
        chapterIndex: Int,
        at vacatedIndex: Int? = nil
    ) {
        guard !newChunks.isEmpty else {
            let slot = insertionIndex(forChapter: chapterIndex)
            chapterRanges[chapterIndex] = slot..<slot
            return
        }
        // A loading placeholder already reserved this chapter's slot, so the real content takes
        // exactly that slot. Otherwise chapter order decides.
        let insertAt = vacatedIndex.map { min(max(0, $0), chunks.endIndex) }
            ?? insertionIndex(forChapter: chapterIndex)
        chunks.insert(contentsOf: newChunks, at: insertAt)
        let delta = newChunks.count
        var newRanges: [Int: Range<Int>] = [:]
        for (chapter, existing) in chapterRanges {
            newRanges[chapter] = existing.lowerBound >= insertAt
                ? (existing.lowerBound + delta)..<(existing.upperBound + delta)
                : existing
        }
        newRanges[chapterIndex] = insertAt..<(insertAt + delta)
        chapterRanges = newRanges
        events.send(.chunksInserted(range: insertAt..<(insertAt + delta), chapter: chapterIndex))
    }

    // MARK: - Lookup

    func browserChapter(at spine: Int) -> BrowserScrollChapter? {
        guard let index = chapterRanges[spine]?.first, chunks.indices.contains(index),
              case .browser(let tile) = chunks[index] else { return nil }
        return tile.chapter
    }

    /// Asks a viewport-driven chapter to lay out `bounds` on its layout thread.
    /// Never waits: the snapshot arrives later through `onViewportSnapshot`.
    func requestViewport(chapter spine: Int, bounds: CGRect, anchorOffset: Int? = nil) {
        browserChapter(at: spine)?.requestViewport(bounds, anchorOffset: anchorOffset)
    }

    /// The scroll host's geometry transaction for an arriving snapshot: read the
    /// visible anchor, call `install`, then commit. Without a host, snapshots are
    /// installed as they arrive.
    var onViewportSnapshot: ((_ spine: Int, _ install: () -> Void) -> Void)?

    private func bindViewportSnapshots(of chapter: BrowserScrollChapter) {
        guard chapter.isViewportDriven else { return }
        chapter.onSnapshot = { [weak self, weak chapter] snapshot in
            guard let self, let chapter else { return }
            receiveViewportSnapshot(snapshot, for: chapter)
        }
    }

    private func receiveViewportSnapshot(_ snapshot: BrowserViewportSnapshot, for chapter: BrowserScrollChapter) {
        // A replaced chapter's late result must never enter the current layout.
        guard browserChapter(at: chapter.spineIndex) === chapter else { return }
        let install: () -> Void = { [weak self] in self?.installViewportSnapshot(snapshot, for: chapter) }
        if let onViewportSnapshot {
            onViewportSnapshot(chapter.spineIndex, install)
        } else {
            install()
        }
    }

    /// Installs the snapshot and re-tiles its chapter.
    private func installViewportSnapshot(_ snapshot: BrowserViewportSnapshot, for chapter: BrowserScrollChapter) {
        let spine = chapter.spineIndex
        guard browserChapter(at: spine) === chapter, let range = chapterRanges[spine] else { return }
        chapter.apply(snapshot)
        let tiles = chapter.tiles(width: contentWidth, heightCap: browserPaintTileHeight)
        // Restoring evicted CTLines changes paint, not necessarily collection
        // geometry. Reverse scrolling must not invalidate every cell for that.
        if tiles.count != range.count || zip(chunks[range], tiles).contains(where: {
            $0.height != $1.height || $0.width != $1.width
        }) {
            viewportGeometryRevision &+= 1
        }
        chunks.replaceSubrange(range, with: tiles)
        let delta = tiles.count - range.count
        chapterRanges = chapterRanges.mapValues { old in
            old.lowerBound > range.lowerBound ? (old.lowerBound + delta)..<(old.upperBound + delta) : old
        }
        chapterRanges[spine] = range.lowerBound..<(range.lowerBound + tiles.count)
    }

    /// Tests and explicit readiness checks only: no chapter load is in flight and
    /// every inserted chapter's layout requests have been answered and installed.
    /// A load counts until its tiles are inserted, so the geometry is complete
    /// when this returns.
    func waitForViewportIdle() async {
        while true {
            if inFlightLoads > 0 {
                await withCheckedContinuation { loadIdleWaiters.append($0) }
                continue
            }
            if let busy = chapterRanges.keys.compactMap({ browserChapter(at: $0) }).first(where: \.hasViewportWork) {
                await busy.waitForViewportIdle()
                continue
            }
            return
        }
    }

    private(set) var viewportGeometryRevision: UInt64 = 0

    /// Paint boundaries only: shaping, prefetch distance and source anchors are
    /// unchanged. A new cell must not rasterize several screens in one frame.
    /// Integral point boundaries preserve the pixel phase across tile seams.
    private var browserPaintTileHeight: CGFloat {
        viewportExtent > 0 ? max(1, min(2000, ceil(viewportExtent))) : 2000
    }

    func trimViewportChapters(keeping chapters: Set<Int>) {
        for spine in chapterRanges.keys where !chapters.contains(spine) {
            browserChapter(at: spine)?.discardViewportResources()
        }
    }

    /// The row showing `charOffset` of `chapter`: a placeholder's one row for a chapter on it.
    func chunkIndex(forChapter chapter: Int, charOffset: Int) -> Int? {
        guard let range = chapterRanges[chapter] else { return nil }
        guard let first = range.first, case .browser(let tile) = chunks[first] else { return range.last }
        if charOffset <= 0 { return first }
        let document = tile.chapter.document
        if tile.chapter.writingMode.isVertical {
            guard let point = document.documentPoint(forCharOffset: charOffset) else { return range.last }
            return range.first { index in
                guard case .browser(let candidate) = chunks[index] else { return false }
                return point.x > candidate.documentRect.minX && point.x <= candidate.documentRect.maxX
            } ?? range.last
        }
        let y = tile.chapter.documentY(for: charOffset)
        return range.first { index in
            guard case .browser(let candidate) = chunks[index] else { return false }
            return y >= candidate.documentRect.minY && y < candidate.documentRect.maxY
        } ?? range.last
    }
}
