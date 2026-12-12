import Foundation
import UIKit
import YueduCoreText
import YueduCoreTextTypography

/// Precise reason the browser engine could not lay a chapter out, or (for
/// `readerTranslation`) why the chapter goes to the CoreText path.
/// Never a bare string — distinguishes capability, content and resource
/// causes so diagnostics can tell "unsupported" from "empty" from "failed".
enum BrowserChapterFailureReason: Equatable {
    case unsupportedSVG
    case unsupportedLayoutProperty(String)
    case imageOnlyDocument
    case emptyRenderableContent
    case resourceFailure(String)
    case layoutFailure(String)
    /// 整章翻譯 is on: translations are spliced into the chapter document, which only the
    /// CoreText path lays out.
    case readerTranslation

    var description: String {
        switch self {
        case .unsupportedSVG: return "unsupported-svg"
        case .unsupportedLayoutProperty(let p): return "unsupported-layout(\(p))"
        case .imageOnlyDocument: return "image-only-document"
        case .emptyRenderableContent: return "empty-renderable-content"
        case .resourceFailure(let r): return "resource-failure(\(r))"
        case .layoutFailure(let f): return "layout-failure(\(f))"
        case .readerTranslation: return "reader-translation"
        }
    }

    /// Content/capability-level reasons describe a chapter the browser engine
    /// *cannot render*; the rest are failures (resource or layout).
    /// Failure pages split accordingly (unsupported vs failed).
    var isUnsupportedKind: Bool {
        switch self {
        case .unsupportedSVG, .unsupportedLayoutProperty, .imageOnlyDocument, .emptyRenderableContent, .readerTranslation:
            return true
        case .resourceFailure, .layoutFailure:
            return false
        }
    }
}

/// A chapter's terminal failure page, published by the BROWSER engine itself
/// when the chapter cannot be shown: its HTML could not be read or parsed, its
/// layout threw, or — in `browserForced` mode only — it is unsupported or laid
/// out empty. It is a REAL page owned by the browser engine
/// (`effectiveEngine=browser`) — never a legacy fallback, and never a
/// placeholder that can re-trigger layout. The reader treats it as one page;
/// page turning past it proceeds to the next chapter.
struct BrowserChapterFailurePage: Equatable {
    let spineIndex: Int
    let reason: BrowserChapterFailureReason
    let unsupportedFeatures: [UnsupportedFeature]
}

/// Explicit per-chapter lifecycle state for browser-engine chapters. The state
/// is the SOURCE OF TRUTH for "what is happening" — `pages.isEmpty` is never
/// used to mean "not laid out yet" vs "laid out but empty" vs "unsupported"
/// vs "failed". Terminal states (ready / diagnostic) must not re-ensure.
enum ChapterLayoutState: Equatable {
    case idle            // not started, no session, no pages
    case loading         // a session is creating/inducing the chapter
    case ready           // browserChapters[spine] has >= 1 page
    case unsupportedDiagnostic(BrowserChapterFailurePage)
    case failedDiagnostic(BrowserChapterFailurePage)

    var isTerminal: Bool {
        switch self {
        case .ready, .unsupportedDiagnostic, .failedDiagnostic: return true
        case .idle, .loading: return false
        }
    }

    var label: String {
        switch self {
        case .idle: return "idle"
        case .loading: return "loading"
        case .ready: return "ready"
        case .unsupportedDiagnostic: return "unsupportedDiagnostic"
        case .failedDiagnostic: return "failedDiagnostic"
        }
    }

    var diagnosticPage: BrowserChapterFailurePage? {
        switch self {
        case .unsupportedDiagnostic(let page), .failedDiagnostic(let page): return page
        case .idle, .loading, .ready: return nil
        }
    }
}

/// Per-chapter engine choice with structured reasons (never book content).
///
/// A chapter the browser engine fails on stays `.browser` and shows its failure
/// page (`ChapterLayoutState.failedDiagnostic`); only admission (`legacyFallback`)
/// and 整章翻譯 (`legacyEngineFailure(.readerTranslation)`) hand one to the delegate.
enum ChapterEngineChoice {
    case browser
    case legacyFallback([UnsupportedFeature])
    case legacyEngineFailure(BrowserChapterFailureReason)

    var isBrowser: Bool {
        if case .browser = self { return true }
        return false
    }

    var debugLabel: String {
        switch self {
        case .browser: return "browser"
        case .legacyFallback(let reasons): return "legacy: capability \(reasons.map(\.description).joined(separator: ","))"
        case .legacyEngineFailure(let reason): return "legacy: engineFailure \(reason.description)"
        }
    }
}

/// One browser-laid-out chapter: pages, source text, anchors, and the
/// source-offset → page mapping.
struct BrowserChapterLayout {
    let spineIndex: Int
    var pages: [PageFragments] {
        didSet {
            pageSourceRanges = Self.buildPageRanges(pages, sourceText: sourceText)
            pageAddedStarts = Self.buildPageAddedStarts(pages, sourceText: sourceText)
        }
    }
    let sourceText: String
    let anchorOffsets: [String: Int]
    /// nodeID → owning `<a href>` (Phase 3A). Joined with page geometry to build
    /// `LinkInteractionRegionSet`; never consulted by layout.
    let linkAnchors: [Int: LinkAnchorInfo]
    let mediaAttachments: [Int: EPUBMediaAttachment]
    let pronunciationHints: [TTSPronunciationHint]
    let paragraphRanges: [NSRange]
    /// The picture characters of `sourceText`, and the map for offsets saved before they had one.
    let pictureOffsets: BrowserPictureOffsets
    /// Page-local source ranges (into `sourceText`), rebuilt whenever `pages`
    /// changes (incremental completion grows them).
    ///
    /// STORED, not computed. As a computed property it re-walked every fragment
    /// of every page on each access — and `pageIndex(forCharOffset:)` reads it
    /// INSIDE its binary-search loop, so one page-index lookup on a 40-page
    /// chapter cost ~7 full rebuilds (tens of thousands of fragment visits), on
    /// every page turn and every progress update.
    private(set) var pageSourceRanges: [NSRange]
    /// For a page of nothing but pictures added to the chapter (a module's comment cards), the
    /// picture it starts with; nil for every other page. Such a page shows no character of the
    /// source, so this is what its reading position is found by (`BrowserAddedContent`).
    private(set) var pageAddedStarts: [Int?] = []
    let fontSize: CGFloat
    let themeTextColor: UIColor
    let themeBackgroundColor: UIColor
    /// Lifecycle accounting: estimated retained bytes for this chapter's
    /// style tree / box tree / fragments (released on chapter eviction).
    var estimatedStyleBytes: Int64 = 0
    var estimatedBoxBytes: Int64 = 0
    var estimatedFragmentBytes: Int64 = 0
    /// Bytes of built DisplayLists for this chapter (released on eviction).
    var displayListBytes: Int64 = 0
    /// DEBUG-only: layout generation for on-device diagnostics.
    var diagnosticGeneration: Int = -1

    init(spineIndex: Int, pages: [PageFragments], sourceText: String, anchorOffsets: [String: Int],
         linkAnchors: [Int: LinkAnchorInfo] = [:],
         mediaAttachments: [Int: EPUBMediaAttachment] = [:],
         pronunciationHints: [TTSPronunciationHint] = [],
         paragraphRanges: [NSRange] = [],
         pictureOffsets: BrowserPictureOffsets = BrowserPictureOffsets([]),
         fontSize: CGFloat, themeTextColor: UIColor, themeBackgroundColor: UIColor) {
        self.spineIndex = spineIndex
        self.pictureOffsets = pictureOffsets
        self.pages = pages
        self.sourceText = sourceText
        self.anchorOffsets = anchorOffsets
        self.linkAnchors = linkAnchors
        self.mediaAttachments = mediaAttachments
        self.pronunciationHints = pronunciationHints
        self.paragraphRanges = paragraphRanges
        // `didSet` does not run during init.
        self.pageSourceRanges = Self.buildPageRanges(pages, sourceText: sourceText)
        self.pageAddedStarts = Self.buildPageAddedStarts(pages, sourceText: sourceText)
        self.fontSize = fontSize
        self.themeTextColor = themeTextColor
        self.themeBackgroundColor = themeBackgroundColor
    }

    static func buildPageRanges(_ pages: [PageFragments], sourceText: String) -> [NSRange] {
        BrowserPageGeometry.buildPageRanges(pages, sourceText: sourceText)
    }

    /// For each page, the added picture it starts with when it shows nothing of the book's
    /// (`BrowserChapterAdditions`): a page of cards alone is found by it.
    static func buildPageAddedStarts(_ pages: [PageFragments], sourceText: String) -> [Int?] {
        BrowserPageGeometry.buildPageAddedStarts(pages, sourceText: sourceText)
    }

    /// Page index containing `charOffset` (binary search, clamped to the page
    /// whose range is nearest — offsets from another engine's collapse space
    /// are approximate; the spec restores to *nearby* content). With `addedIndex`, the page
    /// of added pictures that holds that picture, when there is one.
    func pageIndex(forCharOffset charOffset: Int, addedIndex: Int? = nil) -> Int {
        BrowserPageGeometry.pageIndex(forCharOffset: charOffset, addedIndex: addedIndex, ranges: pageSourceRanges,
                                      addedStarts: pageAddedStarts, sourceText: sourceText)
    }

    func displayList(forPage localPage: Int, themeTextColor: UIColor, oldThemeColor: UIColor) -> DisplayList {
        guard pages.indices.contains(localPage) else { return .empty }
        return DisplayListBuilder.build(for: pages[localPage], sourceText: sourceText,
            themeTextColor: themeTextColor, oldThemeColor: oldThemeColor)
    }

    // MARK: - Lifecycle accounting

    /// Records this chapter's estimated style-tree / box-tree bytes (per
    /// chapter, so eviction can release them) and its current fragment bytes.
    mutating func recordLifecycleBytes(nodeCount: Int, boxCount: Int) {
        estimatedStyleBytes = Int64(nodeCount) * 120
        estimatedBoxBytes = Int64(boxCount) * 200
        refreshFragmentBytes()
        MemoryTracker.record(.domStyleTree, bytes: estimatedStyleBytes)
        MemoryTracker.record(.layoutBoxTree, bytes: estimatedBoxBytes)
    }

    /// Re-accounts fragment bytes after pages grew (incremental completion).
    mutating func refreshFragmentBytes() {
        let fragmentCount = pages.reduce(0) { total, page in
            total + Self.countFragments(page.fragments)
        }
        let delta = Int64(fragmentCount) * 60 - estimatedFragmentBytes
        if delta > 0 {
            MemoryTracker.record(.fragmentTree, bytes: delta)
        } else if delta < 0 {
            MemoryTracker.release(.fragmentTree, bytes: -delta)
        }
        estimatedFragmentBytes = Int64(fragmentCount) * 60
    }

    func releaseLifecycleBytes() {
        MemoryTracker.release(.domStyleTree, bytes: estimatedStyleBytes)
        MemoryTracker.release(.layoutBoxTree, bytes: estimatedBoxBytes)
        MemoryTracker.release(.fragmentTree, bytes: estimatedFragmentBytes)
        if displayListBytes > 0 {
            MemoryTracker.release(.displayList, bytes: displayListBytes)
        }
    }

    private static func countFragments(_ fragments: [Fragment]) -> Int {
        var count = 0
        for fragment in fragments {
            switch fragment {
            case .text, .fill, .image: count += 1
            case .group(let children): count += countFragments(children)
            }
        }
        return count
    }
}

/// Mutable image map shared between the chapter's prefetch and its layout
/// session. The session's `imageLoader` is synchronous, but the root
/// background-image can only be identified AFTER the style tree exists — the
/// store lets that late arrival reach the same loader instead of forcing a
/// second image path.
/// Deliberately NOT actor-isolated: the session's `imageLoader` is a plain
/// synchronous closure called from the (non-isolated) box tree and page walker,
/// exactly like the `[String: UIImage]` dictionary it replaces. Continuous
/// layout reads it on its own thread while the main actor may still add an
/// image that finished loading (a chapter background), so access is locked.
final class BrowserLayoutImageStore: @unchecked Sendable {
    private let lock = NSLock()
    private var images: [String: UIImage]

    init(_ images: [String: UIImage] = [:]) {
        self.images = images
    }

    func image(for source: String) -> UIImage? { lock.withLock { images[source] } }

    func set(_ image: UIImage?, for source: String) {
        guard let image else { return }
        lock.withLock { images[source] = image }
    }
}

/// What a chapter's `BrowserLayoutConfig` is made of: plain values the engine reads
/// on the main actor, and the publication's Sendable font resolver.
///
/// `BrowserChapterDocument.evaluate` takes the configuration as `sending`, so it must
/// be disconnected. One made in a main-actor method is not: the closures it forms there
/// (`fontResolver`, `textTransform`) belong to the main actor. `makeConfiguration()` is
/// nonisolated and reads only these Sendable inputs, so what it returns belongs to no one.
struct BrowserLayoutConfigInputs: Sendable {
    var settings: ReaderRenderSettings
    /// The chapter's writing mode, which `settings.writingMode` is not: a publisher EPUB's chapters each
    /// have their own (`BookWritingModes`). The cascade's inputs include it, so an admission evaluation
    /// rebinds only to a configuration in the same mode.
    var writingMode: ReaderWritingMode
    var fontScalePolicy: PublicationFontScalePolicy
    var contentWidth: CGFloat
    var contentHeight: CGFloat
    var textColor: UIColor
    var backgroundColor: UIColor
    var contentInsets: UIEdgeInsets
    var cjkTypographyStyle: CJKTypographyStyle?
    var publicationFontResolver: BrowserFontResolver?
    /// The chapter asks to sit in the middle of its page (`PublicationPageAlignment`). Paged only.
    var centresSinglePage = false

    func makeConfiguration() -> BrowserLayoutConfig {
        // Use the same reader-font policy as the EPUB builder before shaping.
        // Snapshot the selection; an in-flight chapter must not read mutable UI state.
        let selectedFont = settings.fontPostScriptName
        let publicationResolver = publicationFontResolver
        let bodyWeight = settings.fontWeight
        return BrowserLayoutConfig(
            renderWidth: contentWidth,
            renderHeight: contentHeight,
            rootFontSize: fontScalePolicy.rootFontSize(userSetting: settings.fontSize),
            fontFamilies: settings.fontPostScriptName.map { [$0] } ?? [],
            textColor: textColor,
            backgroundColor: backgroundColor,
            contentInsets: contentInsets,
            lineHeight: settings.lineHeightMultiple,
            lineSpacing: settings.lineSpacing,
            paragraphSpacing: settings.paragraphSpacing,
            letterSpacing: settings.letterSpacing,
            // The engine knows bold or not; 字重's finer steps move the weight each face is
            // resolved at below.
            isBold: bodyWeight >= 600,
            defaultTextAlignment: settings.bodyTextAlignment.nsTextAlignment,
            textTransform: BrowserReaderAttributes.transform(settings: settings),
            fontResolver: { families, weight, italic, size in
                let shiftedWeight = ReaderBodyFontWeight.shifted(weight, body: bodyWeight)
                return UserReaderFontResolver.epubOverride(postScriptName: selectedFont,
                    size: size, weight: shiftedWeight, italic: italic)
                ?? publicationResolver?(families, shiftedWeight, italic, size)
                ?? BrowserReaderBodyWeightFallback.systemFont(
                    families: families, weight: shiftedWeight, italic: italic, size: size, bodyWeight: bodyWeight)
            },
            writingMode: writingMode,
            cjkTypographyStyle: cjkTypographyStyle,
            // Scroll settings always carry false: a scroll column has no page bottom.
            bottomJustify: settings.bottomJustify,
            centersSinglePage: centresSinglePage
        )
    }
}

/// Reader adapter for the browser-layout engine. Implements the FULL
/// `PageRenderingProvider` contract with per-chapter dispatch: chapters that
/// pass the capability scan (or are forced in `browserForced` mode) render with
/// the browser engine; everything else — and any internal error — falls back to
/// a legacy `CoreTextPageEngine` delegate for the WHOLE chapter (atomic).
///
/// The browser engine depends only on `BrowserLayoutResourceProviding` and
/// reader MODEL types — never on ReaderView/GlobalSettings/Readium UI.
@MainActor
final class BrowserLayoutPageEngine: PageRenderingProvider, LinkNavigationProviding, PageBarsProviding {
    var pageBarsProvider: ((Int) -> ReaderPageBars?)? {
        didSet { refreshPageBars() }
    }

    func refreshPageBars() {
        delegate.pageBarsProvider = { [weak self] page in
            guard let self else { return nil }
            let (spine, local) = self.delegate.localPosition(for: page)
            guard self.spinePageOffsets.indices.contains(spine) else { return nil }
            return self.pageBarsProvider?(self.spinePageOffsets[spine] + local)
        }
        delegate.refreshPageBars()
        for page in annotationPages.allObjects {
            if let position = page.readingPositionForBars,
               let index = pageIndex(for: position) {
                page.pageBars = pageBarsProvider?(index)
            }
        }
    }


    // MARK: - Protocol state

    private(set) var totalPages: Int = 0
    private(set) var currentPage: Int = 0
    var layouts: [Int: CoreTextPaginator.ChapterLayout] { delegate.layouts }
    private(set) var renderSize: CGSize = .zero
    var offsetStore: CharOffsetStore { delegate.offsetStore }

    var onChapterReady: ((Int?) -> Void)?
    /// A browser chapter's source text and picture characters, on the main actor, before
    /// `onChapterReady` and before anything on screen reads a position in it: what moves the
    /// chapter's bookmarks saved before pictures took up source text. Only for a chapter
    /// that has pictures.
    var onBrowserChapterPictures: ((_ spine: Int, _ sourceText: String, _ pictures: BrowserPictureOffsets) -> Void)?
    var onChapterLayoutUnresolved: ((Int, ChapterLayoutOutcome) -> Void)?
    var onNavigateToPage: ((Int) -> Void)?
    var onLinkNavigate: ((Int) -> Void)?

    // MARK: - Dependencies

    private let resource: any BrowserLayoutResourceProviding
    private let delegate: CoreTextPageEngine
    private var settings: ReaderRenderSettings
    /// The settings chapters are laid out with now.
    var renderSettings: ReaderRenderSettings { settings }
    /// Each chapter's writing mode in a publisher EPUB. Handed to the legacy delegate too, so a chapter
    /// this engine refuses is laid out in the same mode. Nil lays every chapter out in
    /// `settings.writingMode`, the user's 排版方向 or the mode a test fixes. Scroll mode lays chapters
    /// out in its own settings' mode.
    var writingModes: BookWritingModes? {
        didSet { delegate.writingModes = writingModes }
    }
    private var regexHighlightNeedsRelayout = false
    private var themeTextColor: UIColor
    private var themeBackgroundColor: UIColor
    private var cachedReaderBackgroundImageURL: URL?
    private var cachedReaderBackgroundImage: UIImage?

    // MARK: - Per-chapter state

    private var choices: [Int: ChapterEngineChoice] = [:]
    /// Font demand belongs to the admitted chapter's scan, with the same lifetime
    /// as its engine choice. No second DOM/CSS parse is needed to discover faces.
    private var chapterFontRequests: [Int: Set<BrowserFontRequest>] = [:]
    private var browserChapters: [Int: BrowserChapterLayout] = [:]

    /// Per-chapter lifecycle state — the SOURCE OF TRUTH for "is this chapter
    /// waiting, laying out, ready, or terminally diagnostic". Terminal states
    /// (ready / diagnostic) MUST NOT re-ensure a session (livelock fix:
    /// `pages.isEmpty` no longer means "not laid out yet").
    private var chapterLayoutStates: [Int: ChapterLayoutState] = [:]
    /// Unsupported-feature list recorded by the forced-mode capability scan —
    /// preserved so the FORCED UNSUPPORTED diagnostic page shows WHAT the
    /// scanner rejected even though the browser engine attempted the layout.
    private var forcedUnsupportedFeatures: [Int: [UnsupportedFeature]] = [:]
    /// sessionEnsure attempts per "\(generation):\(spine)". Seal: a normal
    /// chapter ensures exactly ONCE per generation; >2 on a NON-terminal
    /// chapter is a retry storm (device fault log + debug assertion).
    private var sessionEnsureCounts: [String: Int] = [:]

    /// Test seam: current browser-mode chapter layout (precise-geometry
    /// verification for selection rects).
    /// Test seam: SOME laid-out chapter. `browserChapters` is a Dictionary, so
    /// `.first` is unordered — once a second chapter is laid out (the engine
    /// preloads chapter 0 in `start()`), which one this returns is arbitrary.
    /// Use `testLayout(for:)` whenever the caller means a SPECIFIC chapter.
    var testChapterLayout: (spine: Int, layout: BrowserChapterLayout)? {
        guard let spine = browserChapters.keys.min(),
              let layout = browserChapters[spine] else { return nil }
        return (spine, layout)
    }

    /// Test seam: the layout for ONE named chapter, deterministically.
    func testLayout(for spine: Int) -> BrowserChapterLayout? {
        browserChapters[spine]
    }

    /// Test seam: per-chapter lifecycle state (terminal checks, diagnostic
    /// publishing verification).
    var testChapterLayoutStates: [Int: ChapterLayoutState] { chapterLayoutStates }
    /// Test seam: sessionEnsure attempt counts per "\(generation):\(spine)".
    var testSessionEnsureCounts: [String: Int] { sessionEnsureCounts }
    /// Test seam: sessions created per spine over the engine's whole life. Unlike
    /// `testSessionEnsureCounts` it survives generation bumps, which is where a
    /// cross-generation re-layout loop hides.
    private(set) var testSessionEnsureTotals: [Int: Int] = [:]
    /// Test seam: chapters whose admission evaluation their layout could not reuse, in order. A
    /// configuration whose cascade inputs differ from admission's (a writing mode, say) parses again.
    private(set) var testStaleAdmissionSpines: [Int] = []
    /// Chapters with pages left to lay out, each on its own layout owner.
    private var browserSessions: [Int: BrowserPageLayoutOwner] = [:]
    private var backgroundFinishTasks: [Int: Task<Void, Never>] = [:]
    private var spinePageOffsets: [Int] = []
    private var chapterPageCounts: [Int: Int] = [:]
    var usesViewportScrolling = false
    private var startBookID: String?
    private var delegateStarted = false
    private var scrollChapters: [Int: BrowserScrollChapter] = [:]
    private var scrollSizes: [Int: CGSize] = [:]
    private var scrollPreparationIDs: [Int: UUID] = [:]
    private var scrollPreparations: [Int: Task<Void, Error>] = [:]

    func activatePagedLayout() async {
        usesViewportScrolling = false
        if !delegateStarted, let startBookID {
            await delegate.start(renderSize: renderSize, bookId: startBookID, preloadingFirstChapter: false)
            delegateStarted = true
            // Chapter 0 goes through admission like every other chapter; the
            // delegate lays it out only when admission hands it over.
            await preloadChapter(at: 0)
        }
    }

    /// One chapter's scroll layout is of content that changed (a module's comments arrived for a
    /// chapter off screen): it is prepared again when the chapter is next asked for.
    func discardScrollChapter(at spineIndex: Int) {
        scrollPreparations.removeValue(forKey: spineIndex)?.cancel()
        scrollPreparationIDs.removeValue(forKey: spineIndex)
        scrollChapters.removeValue(forKey: spineIndex)
        scrollSizes.removeValue(forKey: spineIndex)
    }

    private func discardScrollPreparation() {
        for task in scrollPreparations.values { task.cancel() }
        scrollPreparations.removeAll()
        scrollPreparationIDs.removeAll()
        scrollChapters.removeAll()
        scrollSizes.removeAll()
    }

    private var layoutGeneration = 0
    private var preloadTasks: [Int: Task<Void, Never>] = [:]
    /// Stored for future annotation/selection integration (data structures must
    /// not block later work).
    private var textAnnotations: [CoreTextTextAnnotation] = []
    private let annotationPages = NSHashTable<BrowserLayoutPageView>.weakObjects()
    private var engineStatus: [Int: String] = [:]
    /// Bounded page-artifact window cache: ±2 pages around the current page keep
    /// their paint artifacts; farther pages rebuild on demand (DisplayLists
    /// are cheap to rebuild from fragments).
    ///
    /// The link regions live in the SAME entry as the display list they were
    /// derived from — one cache, one eviction rule. A second cache keyed the
    /// same way is exactly how the two could ever describe different geometry.
    private struct PageArtifacts {
        let displayList: DisplayList
        let interactionRegions: LinkInteractionRegionSet
    }
    private var displayListCache: [Int: PageArtifacts] = [:]
    private var displayListCacheBytes: [Int: Int64] = [:]

    /// Engine mode for THIS engine, fixed at construction.
    ///
    /// Read from an instance field rather than `BrowserLayoutFeature.mode` on
    /// every decision: the global is a mutable `var` in DEBUG (launch arguments
    /// set it once at startup), and a decision path that re-reads it can be
    /// changed underneath itself. That is not hypothetical — two tests in one
    /// suite, one flipping the global to `.browserForced` while the other
    /// asserted the capability fallback, raced and made
    /// `capabilityFailureFallsBackWholeChapterToLegacy` fail intermittently.
    /// The app sets the mode before any engine exists, so pinning it at init
    /// changes nothing at runtime.
    private let mode: EPUBLayoutEngineMode
    private let showDebugOverlay: Bool

    init(
        resource: any BrowserLayoutResourceProviding,
        delegate: CoreTextPageEngine,
        settings: ReaderRenderSettings,
        mode: EPUBLayoutEngineMode = BrowserLayoutFeature.mode,
        showDebugOverlay: Bool = BrowserLayoutFeature.showDebugOverlay
    ) {
        self.resource = resource
        self.delegate = delegate
        self.settings = settings
        self.mode = mode
        self.showDebugOverlay = showDebugOverlay
        self.themeTextColor = settings.textColor
        self.themeBackgroundColor = settings.backgroundColor
        delegate.onChapterReady = { [weak self] spine in
            self?.rebuildOffsets()
            self?.onChapterReady?(spine)
        }
        delegate.onNavigateToPage = { [weak self] page in
            guard let self, let position = self.delegate.readingPosition(forPage: page),
                  let mapped = self.pageIndex(for: position) ?? self.estimatedGlobalPage(for: position) else { return }
            self.onNavigateToPage?(mapped)
        }
        delegate.onLinkNavigate = { [weak self] page in
            guard let self, let position = self.delegate.readingPosition(forPage: page),
                  let mapped = self.pageIndex(for: position) ?? self.estimatedGlobalPage(for: position) else { return }
            self.onLinkNavigate?(mapped)
        }
    }

    /// Which engine a chapter uses (decided once, cached).
    func choice(for spineIndex: Int) -> ChapterEngineChoice? {
        choices[spineIndex]
    }

    // MARK: - LayoutLifecycle

    func start(renderSize: CGSize, bookId: String) async {
        self.renderSize = renderSize
        startBookID = bookId
        if usesViewportScrolling { rebuildOffsets(); return }
        // The delegate starts without building chapter 0: admission below decides
        // its engine, and only a fallback asks the delegate to lay it out.
        await delegate.start(renderSize: renderSize, bookId: bookId, preloadingFirstChapter: false)
        delegateStarted = true
        await preloadChapter(at: 0)
        #if DEBUG
        // Diagnostics hook: `-warmup-chapters <N>` preloads chapters 0..<N at
        // launch so a run covers gallery/album chapters without manual page
        // turns (debug-only).
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-warmup-chapters"),
           args.indices.contains(idx + 1),
           let n = Int(args[idx + 1]) {
            for spine in 1..<min(n, resource.chapterCount) {
                await preloadChapter(at: spine)
            }
        }
        #endif
    }

    /// Reports cancellation/supersession separately from a chapter that cannot
    /// render, so restoration never treats retired work as a terminal fallback.
    @discardableResult
    func preloadChapter(at spineIndex: Int) async -> ChapterLayoutOutcome {
        guard !Task.isCancelled else { return .cancelled }
        if usesViewportScrolling, settings.writingMode == .horizontal {
            do {
                if try await makeScrollChapter(at: spineIndex, settings: settings,
                    contentSize: CGSize(width: contentWidth, height: contentHeight)) != nil {
                    return Task.isCancelled ? .cancelled : .laidOut
                }
                // Preserve the existing capability fallback for unsupported EPUB chapters.
                // Their legacy renderer still needs its own pagination/semantic content.
                if !delegateStarted, let startBookID {
                    await delegate.start(renderSize: renderSize, bookId: startBookID, preloadingFirstChapter: false)
                    delegateStarted = true
                }
                return await delegate.preloadChapter(at: spineIndex)
            } catch {
                AppLogger.render("[Viewport] content preparation failed spine=\(spineIndex): \(error)")
                return (error is CancellationError || Task.isCancelled) ? .cancelled : .buildFailed
            }
        }
        let generation = layoutGeneration
        // Terminal chapters (ready / diagnostic) never re-ensure a session —
        // the LIVELOCK FIX. `pages.isEmpty` is no longer treated as "not
        // finished": the per-chapter state machine is the source of truth, and
        // a terminal chapter must not trigger another ensure.
        if let state = chapterLayoutStates[spineIndex], state.isTerminal {
            BrowserLayoutDeviceDiagnostic.summary("\(BrowserLayoutDeviceDiagnostic.prefix) preloadSkip spine=\(spineIndex) state=\(state.label)")
            return settledOutcome(spineIndex, laidOut: .alreadyLaidOut)
        }
        if let existing = preloadTasks[spineIndex] {
            // In-flight dedupe for (generation, spine): await the existing
            // task instead of starting a parallel layout session.
            BrowserLayoutDeviceDiagnostic.summary("\(BrowserLayoutDeviceDiagnostic.prefix) preloadDedupe spine=\(spineIndex) awaitingInFlight")
            await existing.value
            guard !Task.isCancelled else { return .cancelled }
            guard generation == layoutGeneration else { return .supersededByGeneration }
            return settledOutcome(spineIndex, laidOut: .laidOut)
        }
        let task = Task { [weak self] in
            guard let self, self.isCurrentWork(generation) else { return }
            await self.preloadChapterInternal(spineIndex, generation: generation)
            // An older cancelled task must not erase a replacement preload.
            guard self.isCurrentWork(generation) else { return }
            self.preloadTasks[spineIndex] = nil
        }
        preloadTasks[spineIndex] = task
        await task.value
        guard !Task.isCancelled else { return .cancelled }
        guard generation == layoutGeneration else { return .supersededByGeneration }
        return settledOutcome(spineIndex, laidOut: .laidOut)
    }

    /// A settled chapter's outcome: laid out, or showing its failure page (`buildFailed`:
    /// the failure was logged where it was caught), or neither.
    private func settledOutcome(_ spineIndex: Int, laidOut: ChapterLayoutOutcome) -> ChapterLayoutOutcome {
        if isLaidOut(spineIndex) { return laidOut }
        return chapterLayoutStates[spineIndex]?.diagnosticPage != nil ? .buildFailed : .contentUnavailable
    }

    /// Whether this chapter has a layout on WHICHEVER engine owns it.
    ///
    /// `layouts[spine] != nil` answers only for the delegate, so a
    /// browser-rendered chapter reported `.contentUnavailable` no matter how
    /// well it had laid out — and every caller that branches on
    /// `ChapterLayoutOutcome.isReady` acted on that.
    private func isLaidOut(_ spineIndex: Int) -> Bool {
        chapterPagination(forSpine: spineIndex, charOffset: 0) != nil
    }

    private func isCurrentWork(_ generation: Int) -> Bool {
        layoutGeneration == generation && !Task.isCancelled
    }

    private func preloadChapterInternal(_ spineIndex: Int, generation: Int) async {
        guard let admission = await decideEngine(for: spineIndex, generation: generation),
              isCurrentWork(generation) else { return }
        if let failure = admission.failure {
            // The chapter could not be read or parsed: the delegate would read the same
            // bytes, so the chapter shows its failure page.
            publishFailurePage(spineIndex, reason: failure)
            return
        }
        let choice = admission.choice
        choices[spineIndex] = choice
        switch choice {
        case .browser:
            await layoutBrowserChapter(spineIndex, admitted: admission.evaluation)
        case .legacyFallback, .legacyEngineFailure:
            if mode == .browserForced {
                // Forced mode NEVER hands a chapter to the legacy engine.
                // Publish the browser engine's own terminal page instead.
                let reason: BrowserChapterFailureReason
                if case .legacyEngineFailure(let r) = choice {
                    reason = r
                } else {
                    reason = .unsupportedLayoutProperty("forced-scan-fallback")
                }
                publishFailurePage(spineIndex, reason: reason)
                return
            }
            await delegate.preloadChapter(at: spineIndex)
        }
        guard isCurrentWork(generation) else { return }
        rebuildOffsets()
        onChapterReady?(spineIndex)
    }

    /// A chapter's engine choice and, for a chapter admitted to the browser engine, the
    /// evaluation admission built: its parsed DOM and style tree. One parse then serves
    /// the verdict, the font-scale policy and the layout that follows.
    ///
    /// The evaluation goes straight to that layout as `sending`, never into the engine's
    /// state: anything read back from a property of this main-actor class belongs to the
    /// main actor for good, and the scroll path must move it to a layout owner. A cached
    /// choice carries none; its layout evaluates the chapter afresh.
    private struct ChapterAdmission {
        let choice: ChapterEngineChoice
        var evaluation: BrowserChapterEvaluation? = nil
        /// Set when the chapter's HTML could not be read or parsed: no engine can lay it
        /// out, and it shows its failure page.
        var failure: BrowserChapterFailureReason? = nil
    }

    private func decideEngine(for spineIndex: Int, generation: Int) async -> sending ChapterAdmission? {
        if settings.translation.isActive {
            return ChapterAdmission(choice: .legacyEngineFailure(.readerTranslation))
        }
        if let cached = choices[spineIndex] {
            BrowserLayoutDeviceDiagnostic.log(
                .engineDecision(spine: spineIndex, generation: layoutGeneration),
                spine: spineIndex, generation: layoutGeneration,
                message: "engineDecision cached=\(cached.debugLabel)"
            )
            return ChapterAdmission(choice: cached)
        }
        let html: String
        do {
            html = try await resource.chapterHTML(at: spineIndex)
        } catch {
            guard isCurrentWork(generation) else { return nil }
            AppLogger.parse("Browser admission could not read the chapter", context: [
                "spine": spineIndex, "error": String(describing: error),
            ])
            return ChapterAdmission(choice: .browser, failure: .resourceFailure("chapterHTML"))
        }
        guard isCurrentWork(generation) else { return nil }
        let input = await styleInput(forChapter: spineIndex, html: html)
        guard isCurrentWork(generation) else { return nil }
        // Parses the chapter's HTML and CSS: off the main thread, which a chapter
        // arriving mid-scroll would otherwise stall (14.trace: part of 235 ms).
        // The parse is kept: the font-scale policy reads the body from it, the
        // cascade below styles it with the layout configuration, and the layout
        // that follows an admission starts from that style tree instead of
        // parsing the chapter a second and third time.
        let parseStart = SourcePerfTrace.now
        // The package parses and evaluates on the global concurrent executor and hands
        // each result back as `sending`: nothing else holds it, so it may cross here.
        let document: BrowserChapterDocument
        do {
            document = try await BrowserChapterDocument.parse(input: input)
        } catch {
            AppLogger.parse("Browser admission could not parse the chapter", context: [
                "spine": spineIndex, "error": String(describing: error),
            ])
            guard isCurrentWork(generation) else { return nil }
            return ChapterAdmission(choice: .browser, failure: .resourceFailure("chapterParse"))
        }
        guard isCurrentWork(generation) else { return nil }
        // The chapter's mode, read from this parse: the resolver never parses an admitted chapter again.
        var writingMode = settings.writingMode
        if let writingModes {
            if let known = writingModes.writingModeWithoutParse(forSpine: spineIndex, input: input) {
                writingMode = known
            } else {
                let readStart = SourcePerfTrace.now
                let declared = document.principalWritingMode
                writingMode = writingModes.writingMode(forSpine: spineIndex, declared: declared)
                SourcePerfTrace.record("chapter.writingMode", "spine=\(spineIndex) source=admission",
                                       since: readStart, thresholdMs: 0)
            }
        }
        let config = browserConfigInputs(
            html: html, bodyInlineStyle: document.bodyInlineStyle, writingMode: writingMode
        ).makeConfiguration()
        let evaluation = await BrowserChapterDocument.evaluate(document, configuration: config, writingMode: writingMode)
        SourcePerfTrace.record("browser.admission", "spine=\(spineIndex)", since: parseStart, thresholdMs: 0)
        let scan = evaluation.capabilities
        guard isCurrentWork(generation) else { return nil }
        let decision: ChapterEngineChoice
        if scan.supported {
            decision = .browser
        } else if mode == .browserForced {
            // Forced mode: attempt the browser engine anyway; failures below
            // become engine failures, never silent capability fallbacks.
            // Preserve the scan findings so a forced diagnostic page can show
            // WHAT was rejected alongside WHY layout failed.
            forcedUnsupportedFeatures[spineIndex] = scan.unsupportedFeatures
            engineStatus[spineIndex] = "forced (unsupported: \(scan.unsupportedFeatures.map(\.description).joined(separator: ",")))"
            decision = .browser
        } else {
            decision = .legacyFallback(scan.unsupportedFeatures)
        }
        if decision.isBrowser {
            chapterFontRequests[spineIndex] = scan.fontRequests
        }
        let isBrowser: Bool
        switch decision {
        case .browser: isBrowser = true
        case .legacyFallback, .legacyEngineFailure: isBrowser = false
        }
        BrowserLayoutDeviceDiagnostic.log(
            .engineDecision(spine: spineIndex, generation: layoutGeneration),
            spine: spineIndex, generation: layoutGeneration,
            message: "engineDecision mode=\(mode) scanSupported=\(scan.supported) "
                + "unsupported=\(scan.unsupportedFeatures.map(\.description)) "
                + "selectedEngine=\(decision.debugLabel) effectiveEngine=\(isBrowser ? "browser" : "legacy") "
                + "fallbackReason=\(isBrowser ? "none" : scan.unsupportedFeatures.map(\.description).joined(separator: ","))"
        )
        if case .legacyFallback(let reasons) = decision {
            BrowserLayoutDeviceDiagnostic.summary("\(BrowserLayoutDeviceDiagnostic.prefix) fallbackReason=\(reasons.map(\.description).joined(separator: ",")) spine=\(spineIndex)")
        }
        return ChapterAdmission(choice: decision, evaluation: decision.isBrowser ? evaluation : nil)
    }

    private func layoutBrowserChapter(_ spineIndex: Int, admitted: sending BrowserChapterEvaluation?) async {
        let generation = layoutGeneration
        chapterLayoutStates[spineIndex] = .loading
        let traceID = BrowserLayoutDeviceDiagnostic.newTraceID(for: spineIndex, generation: generation)
        BrowserLayoutDeviceDiagnostic.log(
            .chapterConfig(spine: spineIndex, generation: generation),
            spine: spineIndex, generation: generation,
            message: "chapterLayoutStart trace=\(traceID) engineCreated=BrowserLayoutPageEngine "
                + "mode=\(mode)"
        )
        do {
            let html = try await resource.chapterHTML(at: spineIndex)
            guard isCurrentWork(generation) else { return }
            let input = await styleInput(forChapter: spineIndex, html: html)
            guard isCurrentWork(generation) else { return }
            await prepareBrowserFonts(at: spineIndex)
            guard isCurrentWork(generation) else { return }
            let store = BrowserLayoutImageStore(await resource.prefetchImages(
                forChapter: spineIndex, html: html, renderWidth: contentWidth
            ))
            guard isCurrentWork(generation) else { return }

            // The configuration is made after the fonts are prepared so its resolver
            // sees them; its cascade inputs are the admission configuration's.
            let writingMode = await chapterWritingMode(spineIndex)
            guard isCurrentWork(generation) else { return }
            let evaluation = try await chapterEvaluation(for: spineIndex, input: input, writingMode: writingMode,
                                                         admitted: admitted) { bodyInlineStyle in
                browserConfigInputs(html: html, bodyInlineStyle: bodyInlineStyle, writingMode: writingMode)
            }
            guard isCurrentWork(generation) else { return }
            if settings.regexHighlightConfiguration.isEnabled {
                await ReaderStyleAssetStore.shared.prewarmRegexHighlightAssets(
                    configuration: settings.regexHighlightConfiguration,
                    appearance: settings.readerStyleAppearance
                )
                guard isCurrentWork(generation) else { return }
            }
            // Retry-storm seal: count session creation per (generation, spine).
            // A chapter ensures at most once normally; more than twice on a
            // NON-terminal chapter is the livelock — fault loudly in debug.
            noteSessionEnsure(spineIndex: spineIndex, generation: generation)
            // Every layout step below runs on the chapter's owner, never on the main
            // thread: building the box tree of a 2.5 MB chapter took 3–5 s, and while it
            // ran here the reader froze (Crashlytics db641b67).
            let owner = try Self.makePageLayoutOwner(evaluation, store: store, generation: generation,
                                                     spine: spineIndex)

            // Build the style/box tree first, then fetch the root
            // background-image the COMPUTED tree actually resolved. Paint-only,
            // so it is not needed to lay anything out — and taking the source
            // from the style tree (instead of re-scanning the stylesheets) is
            // what makes the fetched key and the painted key the same string.
            //
            // No step is timed out: each runs off the main thread while the chapter's
            // 載入中 page shows, and stops once this task is cancelled. A limit in
            // seconds sent exactly the largest chapters, on exactly the slowest devices,
            // to an engine that builds them more slowly still.
            let prepareStart = SourcePerfTrace.now
            let facts = try await owner.prepare()
            SourcePerfTrace.record("browser.prepare", "spine=\(spineIndex)", since: prepareStart, thresholdMs: 0)
            guard isCurrentWork(generation) else { return }
            if let backgroundSource = facts.backgroundImageSource, store.image(for: backgroundSource) == nil {
                store.set(
                    await resource.loadImage(
                        forChapter: spineIndex, source: backgroundSource, renderWidth: contentWidth
                    ),
                    for: backgroundSource
                )
                guard isCurrentWork(generation) else { return }
            }
            // 多看 popup footnotes: publish to the SAME store the legacy engine
            // uses, so a tap on a 注 marker opens the note in place instead of
            // paging to the chapter tail.
            FootnoteStore.index(notes: facts.footnotes, spineIndex: spineIndex)

            // FIRST PAGE: publish immediately — the rest of the chapter is NOT
            // laid out yet.
            let firstPageStart = SourcePerfTrace.now
            let laidOutFirstPage = try await owner.layoutNextPage()
            SourcePerfTrace.record("browser.firstPage", "spine=\(spineIndex)", since: firstPageStart, thresholdMs: 0)
            guard isCurrentWork(generation) else { return }
            let firstPage: PageFragments
            if let laidOutFirstPage {
                firstPage = laidOutFirstPage
            } else {
                // A chapter with nothing in it to draw is one blank page, and it is this
                // engine's page — a cover whose `<svg>` was left empty, or one whose only
                // picture did not load (`loadImage` logged why: the corpus census of
                // 2026-11-23 found no chapter of 12,984 that laid out empty once its
                // pictures loaded). Forced mode reports on its own page instead, naming
                // what was unsupported.
                if mode == .browserForced {
                    let hasImageMarkup = html.contains("<img") || html.contains("<svg")
                    publishFailurePage(spineIndex, reason: hasImageMarkup ? .imageOnlyDocument : .emptyRenderableContent)
                    return
                }
                if html.contains("<img") || html.contains("<image") {
                    AppLogger.render("[BrowserLayout] chapter names a picture but laid out empty spine=\(spineIndex)")
                }
                firstPage = PageFragments(index: 0, pageRect: PageLocalRect(rawValue: CGRect(origin: .zero, size: renderSize)),
                                          fragments: [])
            }
            browserSessions[spineIndex] = owner
            var layout = BrowserChapterLayout(
                spineIndex: spineIndex,
                pages: [firstPage],
                sourceText: facts.sourceText,
                anchorOffsets: facts.anchorOffsets,
                linkAnchors: facts.linkAnchors,
                mediaAttachments: facts.mediaAttachments.mapValues {
                    resource.resolveMediaAttachment(forChapter: spineIndex, media: $0)
                },
                pronunciationHints: facts.pronunciationHints,
                paragraphRanges: facts.paragraphRanges,
                pictureOffsets: facts.pictureOffsets,
                fontSize: settings.fontSize,
                themeTextColor: self.themeTextColor,
                themeBackgroundColor: themeBackgroundColor
            )
            layout.diagnosticGeneration = generation
            layout.recordLifecycleBytes(nodeCount: facts.nodeCount, boxCount: facts.boxCount)
            browserChapters[spineIndex] = layout
            chapterLayoutStates[spineIndex] = .ready
            engineStatus[spineIndex] = "browser"
            rebuildOffsets()
            reportPictures(spineIndex, sourceText: layout.sourceText, pictures: layout.pictureOffsets)
            onChapterReady?(spineIndex)

            // REMAINING PAGES: generated after the first-page publish. The
            // caller already rendered page 1 via onChapterReady; preload
            // returns only when the chapter is complete (deterministic).
            await finishBrowserChapter(spineIndex, generation: generation)
        } catch is CancellationError {
            return
        } catch HTMLLayoutError.cancelled {
            return
        } catch {
            guard isCurrentWork(generation) else { return }
            AppLogger.render("[BrowserLayout] chapter layout failed spine=\(spineIndex): \(error)")
            publishFailurePage(spineIndex, reason: .layoutFailure(String(describing: error).prefix(80).description))
        }
    }

    /// Background completion of a chapter's remaining pages. On failure the
    /// WHOLE chapter shows its failure page (no chapter cut short part-way).
    private func finishBrowserChapter(_ spineIndex: Int, generation: Int) async {
        guard let owner = browserSessions[spineIndex] else { return }
        let finishStart = SourcePerfTrace.now
        let pages: [PageFragments]
        do {
            pages = try await owner.finish()
            SourcePerfTrace.record("browser.finish", "spine=\(spineIndex)", since: finishStart, thresholdMs: 0)
        } catch is CancellationError {
            return
        } catch HTMLLayoutError.cancelled {
            return
        } catch {
            guard layoutGeneration == generation else { return }
            AppLogger.render("[BrowserLayout] chapter layout failed after its first page spine=\(spineIndex): \(error)")
            publishFailurePage(spineIndex, reason: .layoutFailure(String(describing: error).prefix(80).description))
            return
        }
        guard isCurrentWork(generation), var layout = browserChapters[spineIndex] else { return }
        // A chapter with nothing to draw has no page of the session's: it keeps the
        // one blank page it was published with.
        if !pages.isEmpty { layout.pages = pages }
        layout.refreshFragmentBytes()
        browserChapters[spineIndex] = layout
        browserSessions.removeValue(forKey: spineIndex)
        rebuildOffsets()
        onChapterReady?(spineIndex)
    }

    /// Extends a browser chapter's layout to cover `sourceOffset` on demand
    /// (the caller may then resolve the offset to an exact page).
    func extendLayout(spineIndex: Int, toSourceOffset offset: Int) async {
        // A chapter whose owner is gone has every page laid out already.
        guard let owner = browserSessions[spineIndex] else { return }
        let pages: [PageFragments]
        do {
            pages = try await owner.layout(untilSourceOffset: offset)
        } catch HTMLLayoutError.cancelled {
            return
        } catch {
            // The chapter's own finish reports the same failure and falls back.
            AppLogger.render("[BrowserLayout] extendLayout failed spine=\(spineIndex): \(error)")
            return
        }
        guard layoutGeneration == owner.generation, var layout = browserChapters[spineIndex] else { return }
        layout.pages = pages
        layout.refreshFragmentBytes()
        browserChapters[spineIndex] = layout
        rebuildOffsets()
    }

    /// What the chapter's layout configuration is made of, read here on the main actor.
    /// `makeConfiguration()` builds the configuration from it off this class's isolation.
    /// `bodyInlineStyle` is the chapter's `<body style>`, where it asks for what CSS cannot say:
    /// a fixed font scale (`PublicationFontScalePolicy`) and, on a page, to sit in its middle
    /// (`PublicationPageAlignment`).
    private func browserConfigInputs(html: String, bodyInlineStyle: String,
        writingMode: ReaderWritingMode,
        scrollSettings: ReaderRenderSettings? = nil, scrollSize: CGSize? = nil) -> BrowserLayoutConfigInputs {
        let settings = scrollSettings ?? self.settings
        // The same decision the legacy builders reach from their rendered text: what the
        // reader will show, after 繁簡轉換.
        let cjkTypographyStyle = CJKTypographyStyleResolver.shared.style(
            for: CJKTypographyStyleResolver.textSample(fromHTML: html).converted(to: settings.textConversion),
            book: settings.bookID, conversion: settings.textConversion,
            declaredLanguage: resource.declaredLanguage)
        return BrowserLayoutConfigInputs(
            settings: settings,
            writingMode: writingMode,
            fontScalePolicy: PublicationFontScalePolicy.resolve(bodyInlineStyle: bodyInlineStyle),
            contentWidth: scrollSize?.width ?? self.contentWidth,
            contentHeight: scrollSize?.height ?? self.contentHeight,
            textColor: scrollSettings?.textColor ?? self.themeTextColor,
            backgroundColor: scrollSettings?.backgroundColor ?? self.themeBackgroundColor,
            contentInsets: settings.contentInsets,
            cjkTypographyStyle: cjkTypographyStyle,
            publicationFontResolver: resource.fontResolver(),
            // A scroll column has no page to sit in the middle of.
            centresSinglePage: scrollSettings == nil
                && PublicationPageAlignment.centresSinglePage(bodyInlineStyle: bodyInlineStyle)
        )
    }

    /// The mode a paged chapter is laid out in. Admission has usually resolved it already.
    private func chapterWritingMode(_ spine: Int) async -> ReaderWritingMode {
        guard let writingModes else { return settings.writingMode }
        return await writingModes.writingMode(forSpine: spine)
    }

    private func prepareBrowserFonts(at spine: Int) async {
        let start = SourcePerfTrace.now
        // The same override wins for every run in makeConfiguration. An invalid
        // selection still needs the publication faces; never infer this from
        // the selected name alone.
        let hasReaderOverride = UserReaderFontResolver.epubOverride(
            postScriptName: settings.fontPostScriptName, size: settings.fontSize,
            weight: 400, italic: false) != nil
        let requests: Set<BrowserFontRequest> = hasReaderOverride ? [] : (chapterFontRequests[spine] ?? [])
        await resource.prepareFonts(requests: requests)
        SourcePerfTrace.record("browser.font.prepare", "spine=\(spine) requests=\(requests.count)",
            since: start, thresholdMs: 0)
    }

    /// The chapter's evaluation for the layout about to run: the one admission
    /// built (`admitted`), when its cascade inputs are still the layout's; otherwise
    /// a fresh one (a cached choice, or a layout after a font-size change, say).
    /// `configurationInputs` reads the layout configuration's inputs for the
    /// chapter's `<body style>` — call it after the fonts are prepared, so the
    /// resolver it snapshots sees them. Either way the chapter is parsed once here,
    /// never again for this layout.
    ///
    /// The result is `sending`: built from `admitted` and a configuration made off
    /// this class's isolation, nothing on the main actor holds it, so the scroll
    /// path can move it to a layout owner.
    /// The chapter's stylesheets as the book ships them, then the reader's own sheet when
    /// 套用書本間距 is off. Every layout path asks here, so the admission scan and the layout
    /// read the same sheets.
    private func styleInput(forChapter spineIndex: Int, html: String) async -> CSSFrontendInput {
        let input = await resource.cssFrontendInput(forChapter: spineIndex, html: html)
        return ReaderBookSpacingStyleSheet.applying(to: input, settings: settings)
    }

    private func chapterEvaluation(
        for spineIndex: Int,
        input: CSSFrontendInput,
        writingMode: ReaderWritingMode,
        admitted: sending BrowserChapterEvaluation?,
        configurationInputs: (_ bodyInlineStyle: String) -> BrowserLayoutConfigInputs
    ) async throws -> sending BrowserChapterEvaluation {
        if let admitted {
            let configuration = configurationInputs(admitted.document.bodyInlineStyle).makeConfiguration()
            if let rebound = admitted.rebound(to: configuration) {
                return rebound
            }
            BrowserLayoutDeviceDiagnostic.summary("\(BrowserLayoutDeviceDiagnostic.prefix) admissionEvaluationStale spine=\(spineIndex)")
            testStaleAdmissionSpines.append(spineIndex)
        }
        let start = SourcePerfTrace.now
        let document = try await BrowserChapterDocument.parse(input: input)
        let configuration = configurationInputs(document.bodyInlineStyle).makeConfiguration()
        let evaluation = await BrowserChapterDocument.evaluate(document, configuration: configuration,
                                                               writingMode: writingMode)
        SourcePerfTrace.record("browser.evaluation", "spine=\(spineIndex)", since: start, thresholdMs: 0)
        return evaluation
    }

    /// A chapter the browser engine cannot show publishes ONE real page of its own: the
    /// failure page (never a legacy fallback, never a 0-page non-terminal state). The
    /// page count is exactly 1 so the reader can turn past it into the next chapter, and
    /// the state is terminal so position queries never re-ensure the session. A layout
    /// with other settings (`invalidateLayout`) or new content (`notifyChapterDataChanged`)
    /// tries the chapter again.
    ///
    /// Whatever the chapter had published is dropped with it: pages laid out before a
    /// later page failed belong to a chapter that cannot be shown whole.
    private func publishFailurePage(_ spineIndex: Int, reason: BrowserChapterFailureReason) {
        let page = BrowserChapterFailurePage(
            spineIndex: spineIndex,
            reason: reason,
            unsupportedFeatures: forcedUnsupportedFeatures[spineIndex] ?? []
        )
        let state: ChapterLayoutState = reason.isUnsupportedKind
            ? .unsupportedDiagnostic(page)
            : .failedDiagnostic(page)
        choices[spineIndex] = .browser
        if let dropped = browserChapters.removeValue(forKey: spineIndex) {
            dropped.releaseLifecycleBytes()
            // The chapter's pages are gone and every later page moved: no cached
            // artifact keyed by a global page index still names what it drew.
            evictAllDisplayLists()
        }
        browserSessions.removeValue(forKey: spineIndex)?.cancel()
        chapterLayoutStates[spineIndex] = state
        engineStatus[spineIndex] = "failed: \(reason.description)"
        BrowserLayoutDeviceDiagnostic.summary("\(BrowserLayoutDeviceDiagnostic.prefix) failurePagePublished spine=\(spineIndex) reason=\(reason.description) pageKind=\(state.label) effectiveEngine=browser")
        rebuildOffsets()
        onChapterReady?(spineIndex)
    }

    /// Retry-storm seal. Throwaway proof: a normal (generation, spine) creates
    /// exactly ONE session; repeated creation on a NON-terminal chapter means
    /// the reader is hammering ensure/layout — the livelock. Fault loudly in
    /// debug instead of spinning forever.
    private func noteSessionEnsure(spineIndex: Int, generation: Int) {
        testSessionEnsureTotals[spineIndex, default: 0] += 1
        let key = "\(generation):\(spineIndex)"
        let count = (sessionEnsureCounts[key] ?? 0) + 1
        sessionEnsureCounts[key] = count
        #if DEBUG
        guard count > 2 else { return }
        let state = chapterLayoutStates[spineIndex] ?? .idle
        if !state.isTerminal {
            BrowserLayoutDeviceDiagnostic.summary("\(BrowserLayoutDeviceDiagnostic.prefix) sessionEnsureRetryFault spine=\(spineIndex) gen=\(generation) count=\(count) state=\(state.label)")
            assertionFailure("BrowserLayoutPageEngine retry storm: spine=\(spineIndex) gen=\(generation) sessionEnsureCount=\(count) state=\(state.label)")
        }
        #endif
    }

    func invalidateLayout(newSize: CGSize) async {
        await invalidateLayout(newSize: newSize, ensuringSpine: nil)
    }

    func invalidateLayout(newSize: CGSize, ensuringSpine: Int?) async {
        guard !Task.isCancelled else { return }
        // Every caller relays the whole book out, and some reach here without a refresh
        // transaction (setFontSize, setPageMargins): name each in the Crashlytics log.
        CrashContext.breadcrumb("browser invalidateLayout size=\(newSize) ensuring=\(ensuringSpine.map(String.init) ?? "nil")")
        regexHighlightNeedsRelayout = false
        let restore = readingPosition(forPage: currentPage)
        layoutGeneration += 1
        discardScrollPreparation()
        let generation = layoutGeneration
        renderSize = newSize
        // Rebuild browser chapters from scratch (settings may have changed).
        // Background finish tasks observe the bumped generation and drop.
        // Every previously routed chapter must regain its choice, including
        // legacy chapters. Otherwise clearing choices sends those chapters to
        // the default browser route even though only the delegate has pages.
        var spinesToReload = Set(choices.keys).union(browserChapters.keys).union(preloadTasks.keys)
        if let ensuringSpine, (0..<resource.chapterCount).contains(ensuringSpine) {
            spinesToReload.insert(ensuringSpine)
        }
        let loadedSpines = spinesToReload.sorted()
        for layout in browserChapters.values { layout.releaseLifecycleBytes() }
        browserChapters.removeAll()
        browserSessions.removeAll()
        evictAllDisplayLists()
        for task in backgroundFinishTasks.values { task.cancel() }
        backgroundFinishTasks.removeAll()
        choices.removeAll()
        chapterFontRequests.removeAll()
        engineStatus.removeAll()
        chapterLayoutStates.removeAll()
        forcedUnsupportedFeatures.removeAll()
        sessionEnsureCounts.removeAll()
        for task in preloadTasks.values { task.cancel() }
        preloadTasks.removeAll()
        if !usesViewportScrolling { await activatePagedLayout(); await delegate.invalidateLayout(newSize: newSize) }
        guard isCurrentWork(generation) else { return }
        for spine in loadedSpines {
            await preloadChapter(at: spine)
            guard isCurrentWork(generation) else { return }
        }
        rebuildOffsets()
        if let restore, let page = pageIndex(for: restore) ?? estimatedGlobalPage(for: restore) {
            currentPage = page
            onNavigateToPage?(page)
        }
        onChapterReady?(nil)
    }

    func warmUpNext(currentGlobalPage: Int) {
        if let position = readingPosition(forPage: currentGlobalPage),
           let delegatePage = delegate.pageIndex(for: position) {
            delegate.warmUpNext(currentGlobalPage: delegatePage)
        }
        let (spine, _) = localPosition(for: currentGlobalPage)
        if spine + 1 < resource.chapterCount, choices[spine + 1] == nil {
            Task { [weak self] in
                await self?.preloadChapter(at: spine + 1)
            }
        }
    }

    func cancelPendingWork(cause: LayoutInvalidationCause = .unspecified) {
        // Cancelling a restore/refresh retires this generation. Resource providers
        // may finish after cancellation; their result must never install legacy
        // failure choices or clear the replacement generation's task/session.
        layoutGeneration += 1
        discardScrollPreparation()
        // A chapter still holding a session had pages left to lay out; cancelling ends that,
        // so it must be laid out again.
        let unfinishedSpines = Set(browserSessions.keys)
        for session in browserSessions.values { session.cancel() }
        browserSessions.removeAll()
        delegate.cancelPendingWork(cause: cause)
        for task in preloadTasks.values { task.cancel() }
        preloadTasks.removeAll()
        for task in backgroundFinishTasks.values { task.cancel() }
        backgroundFinishTasks.removeAll()
        // A finished chapter has nothing pending, so it keeps its terminal state. Dropping
        // it made the next preload lay the whole chapter out again — and every refresh
        // transaction cancels and then preloads the visible spine, so a large chapter was
        // re-laid out once per refresh (Crashlytics db641b67: 3–5 s of main thread every
        // ~4 s for two minutes).
        chapterLayoutStates = chapterLayoutStates.filter { spine, state in
            state.isTerminal && !unfinishedSpines.contains(spine)
        }
        sessionEnsureCounts.removeAll()
    }

    func notifyChapterDataChanged(at spineIndex: Int) async {
        CrashContext.breadcrumb("browser notifyChapterDataChanged spine=\(spineIndex)")
        // A preload still in flight was started from the chapter as it was, and `preloadChapter`
        // below joins a preload in flight: the old content's pages came back as the answer to
        // the new content, or nothing did (seen 2026-11-15: a chapter whose comments arrived
        // while its first layout ran kept its plain pages, the next stayed on 載入中). The old
        // preload is ended and waited for, so nothing of it is written after the state is cleared.
        if let inFlight = preloadTasks.removeValue(forKey: spineIndex) {
            inFlight.cancel()
            browserSessions[spineIndex]?.cancel()
            await inFlight.value
        }
        scrollPreparations.removeValue(forKey: spineIndex)?.cancel()
        scrollPreparationIDs.removeValue(forKey: spineIndex)
        scrollChapters.removeValue(forKey: spineIndex)
        scrollSizes.removeValue(forKey: spineIndex)
        browserChapters.removeValue(forKey: spineIndex)?.releaseLifecycleBytes()
        browserSessions.removeValue(forKey: spineIndex)
        evictAllDisplayLists()
        choices.removeValue(forKey: spineIndex)
        chapterFontRequests.removeValue(forKey: spineIndex)
        chapterLayoutStates.removeValue(forKey: spineIndex)
        forcedUnsupportedFeatures.removeValue(forKey: spineIndex)
        sessionEnsureCounts.removeValue(forKey: "\(layoutGeneration):\(spineIndex)")
        if !usesViewportScrolling { await delegate.notifyChapterDataChanged(at: spineIndex) }
        await preloadChapter(at: spineIndex)
    }

    // MARK: - StablePositionResolving

    func updateReadingPosition(_ position: CoreTextReadingPosition) {
        delegate.updateReadingPosition(position)
        if let page = pageIndex(for: position) ?? estimatedGlobalPage(for: position) {
            currentPage = max(0, min(page, max(totalPages - 1, 0)))
        }
    }

    func pageIndex(forSpine spineIndex: Int, charOffset: Int) -> Int {
        let base = spinePageOffsets.indices.contains(spineIndex) ? spinePageOffsets[spineIndex] : 0
        return base + localPageIndex(in: spineIndex, charOffset: charOffset)
    }

    /// A position inside pictures added to a browser chapter carries which one in
    /// `translationOffset`, as a position inside a translation does on the CoreText path: the
    /// page of nothing but such pictures is found by it (`BrowserChapterLayout.pageAddedStarts`).
    ///
    /// Exact, as `StablePositionResolving` asks: nil until the chapter's layout reaches the
    /// position, the same answer `CoreTextPageEngine` gives. A chapter with no layout is one
    /// 載入中 page and one with only its first page published clamps every offset to that
    /// page; answering for either named the chapter's start, so the reader settling there
    /// delivered the opening restore and a reopened book stayed on the chapter's first page
    /// (回饋中心 #256). `estimatedGlobalPage(for:)` keeps the estimate.
    func pageIndex(for position: CoreTextReadingPosition) -> Int? {
        guard layoutReaches(position) else { return nil }
        return composedPageIndex(for: position)
    }

    func estimatedGlobalPage(for position: CoreTextReadingPosition) -> Int? {
        composedPageIndex(for: position)
    }

    private func composedPageIndex(for position: CoreTextReadingPosition) -> Int {
        let base = spinePageOffsets.indices.contains(position.spineIndex) ? spinePageOffsets[position.spineIndex] : 0
        return base + localPageIndex(in: position.spineIndex, charOffset: position.charOffset,
                                     addedIndex: position.translationOffset)
    }

    /// Whether the chapter's layout covers `position`: laid out, or its failure page, or — while
    /// the rest of its pages are still being laid out (`browserSessions` holds its owner until
    /// `finishBrowserChapter`) — the pages published so far reach the offset.
    private func layoutReaches(_ position: CoreTextReadingPosition) -> Bool {
        let spine = position.spineIndex
        switch choices[spine] ?? .browser {
        case .browser:
            if chapterLayoutStates[spine]?.diagnosticPage != nil { return true }
            guard let layout = browserChapters[spine], !layout.pages.isEmpty else { return false }
            guard browserSessions[spine] != nil else { return true }
            let coveredEnd = layout.pageSourceRanges.last.map { $0.location + $0.length } ?? 0
            return position.charOffset < coveredEnd
        case .legacyFallback, .legacyEngineFailure:
            return delegate.pageIndex(for: position) != nil
        }
    }

    func readingPosition(forPage page: Int) -> CoreTextReadingPosition? {
        let (spine, local) = localPosition(for: page)
        let offset = charOffset(forPage: page).charOffset
        var added: Int?
        if case .browser = choices[spine] ?? .browser, let starts = browserChapters[spine]?.pageAddedStarts,
           starts.indices.contains(local) {
            added = starts[local]
        }
        return CoreTextReadingPosition(spineIndex: spine, charOffset: offset, translationOffset: added)
    }

    func charOffset(forPage page: Int) -> (spineIndex: Int, charOffset: Int) {
        let (spine, local) = localPosition(for: page)
        switch choices[spine] ?? .browser {
        case .browser:
            guard let layout = browserChapters[spine],
                  layout.pageSourceRanges.indices.contains(local) else {
                return (spine, 0)
            }
            return (spine, layout.pageSourceRanges[local].location)
        case .legacyFallback, .legacyEngineFailure:
            return delegate.charOffset(forPage: delegatePageIndex(for: spine, localPage: local))
        }
    }

    func charOffset(forSpine spineIndex: Int, fragment: String) -> Int? {
        switch choices[spineIndex] ?? .browser {
        case .browser:
            return scrollChapters[spineIndex]?.document.anchorOffsets[fragment] ?? browserChapters[spineIndex]?.anchorOffsets[fragment]
        case .legacyFallback, .legacyEngineFailure:
            return delegate.charOffset(forSpine: spineIndex, fragment: fragment)
        }
    }

    func localPosition(for globalPage: Int) -> (spineIndex: Int, localPage: Int) {
        guard !spinePageOffsets.isEmpty else { return (0, 0) }
        let target = max(0, globalPage)
        var low = 0
        var high = spinePageOffsets.count - 1
        var spine = 0
        while low <= high {
            let mid = (low + high) / 2
            if spinePageOffsets[mid] <= target {
                spine = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return (spine, max(0, target - spinePageOffsets[spine]))
    }

    func lastPageIndex(ofChapter spineIndex: Int) -> Int? {
        guard let count = chapterPageCounts[spineIndex], count > 0 else { return nil }
        let base = spinePageOffsets.indices.contains(spineIndex) ? spinePageOffsets[spineIndex] : 0
        return base + count - 1
    }

    /// Per-chapter dispatch, like every other query here: a browser chapter
    /// answers from `browserChapters`, a fallen-back chapter from the delegate.
    ///
    /// The protocol default reads `layouts[spineIndex]`, which for this engine
    /// is the DELEGATE's dictionary — a browser chapter has no entry there, so
    /// inheriting the default would report every browser-rendered chapter as
    /// "not laid out". That is exactly what the reader used to see.
    func chapterPagination(forSpine spineIndex: Int, charOffset: Int) -> ChapterPagination? {
        switch choices[spineIndex] ?? .browser {
        case .browser:
            guard let layout = browserChapters[spineIndex], !layout.pages.isEmpty else { return nil }
            return ChapterPagination(
                localPageIndex: layout.pageIndex(forCharOffset: charOffset),
                // A chapter publishes its first page before the rest are laid
                // out, so this grows as `finishBrowserChapter` completes — the
                // same "estimate now, exact later" contract as the legacy
                // engine's `displayPageCount`.
                displayPageCount: layout.pages.count
            )
        case .legacyFallback, .legacyEngineFailure:
            return delegate.chapterPagination(forSpine: spineIndex, charOffset: charOffset)
        }
    }

    func chapterText(forSpine spineIndex: Int) -> String? {
        if let chapter = scrollChapters[spineIndex] { return chapter.document.sourceText }
        switch choices[spineIndex] ?? .browser {
        case .browser:
            guard let layout = browserChapters[spineIndex], !layout.pages.isEmpty else { return nil }
            return layout.sourceText
        case .legacyFallback, .legacyEngineFailure:
            return delegate.chapterText(forSpine: spineIndex)
        }
    }

    func chapterPronunciationHints(forSpine spineIndex: Int) -> [TTSPronunciationHint] {
        if let facts = scrollChapters[spineIndex]?.facts { return facts.pronunciationHints }
        switch choices[spineIndex] ?? .browser {
        case .browser: return browserChapters[spineIndex]?.pronunciationHints ?? []
        case .legacyFallback, .legacyEngineFailure:
            return delegate.chapterPronunciationHints(forSpine: spineIndex)
        }
    }

    func chapterAnchorOffsets(forSpine spineIndex: Int) -> [String: Int]? {
        if let chapter = scrollChapters[spineIndex] { return chapter.document.anchorOffsets }
        switch choices[spineIndex] ?? .browser {
        case .browser:
            guard let layout = browserChapters[spineIndex], !layout.pages.isEmpty else { return nil }
            return layout.anchorOffsets
        case .legacyFallback, .legacyEngineFailure:
            return delegate.chapterAnchorOffsets(forSpine: spineIndex)
        }
    }

    // MARK: - ProgressResolving

    func plainText(forPage page: Int) -> String {
        let (spine, local) = localPosition(for: page)
        switch choices[spine] ?? .browser {
        case .browser:
            guard let layout = browserChapters[spine],
                  layout.pageSourceRanges.indices.contains(local) else { return "" }
            let range = layout.pageSourceRanges[local]
            let ns = layout.sourceText as NSString
            guard range.location >= 0, range.location + range.length <= ns.length else { return "" }
            return ns.substring(with: range)
        case .legacyFallback, .legacyEngineFailure:
            return delegate.plainText(forPage: delegatePageIndex(for: spine, localPage: local))
        }
    }

    func totalProgress(forSpine spineIndex: Int, charOffset: Int) -> Double {
        // Prefer the shared content-unit map, which needs the chapter's own
        // character count — the delegate would look that up in `layouts` and
        // find nothing for a browser chapter, then silently fall through to
        // scaling bytes as if they were characters.
        if let metrics = contentMetrics(
            forSpine: spineIndex,
            charOffset: charOffset,
            currentChapterCharacterCount: nil
        ), metrics.totalUnitCount > 0 {
            return min(1.0, Double(metrics.currentUnitOffset) / Double(metrics.totalUnitCount))
        }
        return delegate.totalProgress(forSpine: spineIndex, charOffset: charOffset)
    }

    /// The delegate owns the book-wide unit map; only the CURRENT chapter's
    /// character count has to come from whichever engine laid that chapter out.
    func contentMetrics(
        forSpine spineIndex: Int,
        charOffset: Int,
        currentChapterCharacterCount: Int?
    ) -> ReaderContentMetrics? {
        let characterCount = currentChapterCharacterCount
            ?? scrollChapters[spineIndex].map { ($0.document.sourceText as NSString).length }
            ?? browserChapters[spineIndex].map { ($0.sourceText as NSString).length }
        return delegate.contentMetrics(
            forSpine: spineIndex,
            charOffset: charOffset,
            currentChapterCharacterCount: characterCount
        )
    }

    func position(forProgress progress: Double) -> (spineIndex: Int, charOffset: Int) {
        delegate.position(forProgress: progress)
    }

    // MARK: - InternalLinkResolving

    /// href → global page. Shares `LinkResolver` with `activateLink`, so a link
    /// resolved through the protocol and a link the user tapped can never land
    /// on different chapters.
    func resolveInternalLink(_ href: String, fromSpineIndex spineIndex: Int) async -> Int? {
        guard case .internalTarget(let targetSpine, let fragment) =
                linkResolver.resolve(href: href, fromSpine: spineIndex) else { return nil }
        await preloadChapter(at: targetSpine)
        let offset = fragment.flatMap { charOffset(forSpine: targetSpine, fragment: $0) } ?? 0
        return pageIndex(forSpine: targetSpine, charOffset: offset)
    }

    // MARK: - ThemeUpdatable / AnnotationApplying / SnapshotRenderable

    /// Same one-entry cache as `CoreTextPageEngine`: the placeholder page needs the
    /// artwork a laid-out page draws for itself, and decoding it per page turn is not
    /// something a loading screen should pay for.
    private func currentReaderBackgroundImage() -> UIImage? {
        let url = settings.readerBackgroundImageURL
        guard cachedReaderBackgroundImageURL != url else { return cachedReaderBackgroundImage }
        cachedReaderBackgroundImageURL = url
        cachedReaderBackgroundImage = url.flatMap { UIImage(contentsOfFile: $0.path) }
        return cachedReaderBackgroundImage
    }

    func applyThemeChange(textColor: UIColor, backgroundColor: UIColor) {
        if textColor != themeTextColor || backgroundColor != themeBackgroundColor { discardScrollPreparation() }
        delegate.applyThemeChange(textColor: textColor, backgroundColor: backgroundColor)
        themeTextColor = textColor
        themeBackgroundColor = backgroundColor
        // Browser fragment colors are baked at layout time; DisplayList builds
        // substitute the new theme color where a fragment carried the layout's
        // ORIGINAL theme color (layout.themeTextColor stays unchanged, exactly
        // like the legacy engine's color-only relayout).
        //
        // Which means the cached display lists are the OLD colours: they are
        // keyed by global page alone, so without this the ±2 pages around the
        // reader kept the previous theme's text — switching to night mode left
        // black text on a dark page until the reader turned far enough for the
        // window to roll over.
        evictAllDisplayLists()
        onChapterReady?(nil)
    }

    func updateRenderSettings(_ settings: ReaderRenderSettings) {
        if self.settings != settings { discardScrollPreparation() }
        // Admission owns font demand as well as the translation routing choice.
        if self.settings.translation.isActive != settings.translation.isActive
            || self.settings.fontPostScriptName != settings.fontPostScriptName
            || self.settings.isBold != settings.isBold
            || self.settings.bodyFontWeight != settings.bodyFontWeight {
            choices.removeAll()
            chapterFontRequests.removeAll()
        }
        let regexActive = self.settings.regexHighlightConfiguration.isEnabled
            || settings.regexHighlightConfiguration.isEnabled
        if regexActive,
           self.settings.regexHighlightConfiguration != settings.regexHighlightConfiguration
            || self.settings.readerStyleAppearance != settings.readerStyleAppearance
            || self.settings.readerStyleAssetRevision != settings.readerStyleAssetRevision
            || self.settings.textColor != settings.textColor {
            regexHighlightNeedsRelayout = true
        }
        self.settings = settings
        delegate.updateRenderSettings(settings)
    }

    /// Appearance refresh is awaited by the same reader refresh transaction as
    /// pagination. Rule decorations and dark variants are baked into CTLines;
    /// evicting display lists alone cannot replace those immutable attributes.
    func refreshRegexHighlightAppearanceIfNeeded() async {
        guard regexHighlightNeedsRelayout else { return }
        await invalidateLayout(newSize: renderSize)
    }

    func setTextAnnotations(_ annotations: [CoreTextTextAnnotation]) {
        textAnnotations = annotations
        delegate.setTextAnnotations(annotations)
        for page in annotationPages.allObjects { page.textInteraction?.annotations = annotations }
    }

    func renderSnapshot(forPage globalPage: Int) -> UIImage? {
        let (spine, local) = localPosition(for: globalPage)
        switch choices[spine] ?? .browser {
        case .browser:
            guard let layout = browserChapters[spine] else { return nil }
            let list = layout.displayList(forPage: local, themeTextColor: themeTextColor, oldThemeColor: layout.themeTextColor)
            return DisplayListRenderer.render(
                list,
                size: renderSize,
                backgroundColor: themeBackgroundColor,
                readerBackgroundImage: currentReaderBackgroundImage(),
                bars: pageBarsProvider?(globalPage)
            )
        case .legacyFallback, .legacyEngineFailure:
            return delegate.renderSnapshot(forPage: delegatePageIndex(for: spine, localPage: local))
        }
    }

    /// Browser chapters draw from display lists and are left as they are; the
    /// CoreText chapters this engine hands to `delegate` prefetch there.
    func prefetchPageImages(around globalPage: Int) {
        let (spine, local) = localPosition(for: globalPage)
        switch choices[spine] ?? .browser {
        case .browser:
            return
        case .legacyFallback, .legacyEngineFailure:
            delegate.prefetchPageImages(around: delegatePageIndex(for: spine, localPage: local))
        }
    }

    // MARK: - PageViewControllerVending

    func pageViewController(at index: Int) -> UIViewController {
        let (spine, local) = localPosition(for: index)
        currentPage = index
        switch choices[spine] ?? .browser {
        case .browser:
            if let state = chapterLayoutStates[spine], let diag = state.diagnosticPage {
                // Terminal diagnostic chapter: ONE real page owned by the
                // browser engine (never a placeholder, never a re-ensure).
                return BrowserChapterFailureViewController(
                    globalPageIndex: index,
                    readingPosition: CoreTextReadingPosition(spineIndex: spine, charOffset: 0),
                    diagnosticPage: diag,
                    chapterTitle: resource.chapterTitle(at: spine),
                    themeBackgroundColor: themeBackgroundColor,
                    themeTextColor: themeTextColor,
                    readerBackgroundImage: currentReaderBackgroundImage(),
                    showOverlay: showDebugOverlay
                )
            }
            guard let layout = browserChapters[spine],
                  layout.pages.indices.contains(local) else {
                return notYetLaidOutPlaceholder(spine: spine, localPage: local, globalPage: index)
            }
            let artifacts = cachedArtifacts(globalPage: index, spine: spine, local: local, layout: layout)
            let list = artifacts.displayList
            let pageRange = layout.pageSourceRanges[local]
            let offset = pageRange.location
            // A page of nothing but added pictures is found by the one it starts with.
            let added = layout.pageAddedStarts.indices.contains(local) ? layout.pageAddedStarts[local] : nil
            let vc = BrowserLayoutPageViewController(
                globalPageIndex: index,
                readingPosition: CoreTextReadingPosition(spineIndex: spine, charOffset: offset, translationOffset: added),
                displayList: list,
                mediaAttachments: layout.mediaAttachments,
                backgroundColor: themeBackgroundColor,
                readerBackgroundImage: currentReaderBackgroundImage(),
                // VoiceOver reads this and the TTS wash searches it: both must
                // be the page's SOURCE text, in the same offset space as the
                // fragments' `sourceRange`.
                pageSourceText: plainText(forPage: index),
                pageSourceRange: pageRange,
                statusText: showDebugOverlay ? statusLabel(for: spine) : nil,
                interactionRegions: artifacts.interactionRegions,
                // The press wash follows the reader theme rather than the system
                // tint: on a sepia/night page a systemBlue flash is the only
                // non-themed thing on screen.
                pressedLinkColor: themeTextColor.withAlphaComponent(0.15)
            ) { _ in }
            vc.pageView.configureTextInteraction(sourceText: layout.sourceText, spineIndex: spine,
                                                annotations: textAnnotations, paragraphRanges: layout.paragraphRanges)
            vc.pageView.readingPositionForBars = CoreTextReadingPosition(spineIndex: spine, charOffset: offset, translationOffset: added)
            vc.pageView.pageBars = pageBarsProvider?(index)
            annotationPages.add(vc.pageView)
            // Bound after construction so the closure can reference THIS page's
            // controller — it is the presenter, and it must be the instance that
            // is actually on screen (vending a fresh one would present from a
            // detached view controller and show nothing).
            vc.pageView.onLinkActivate = { [weak self, weak vc] region in
                guard let self, let vc else { return }
                // A comment bubble or card (`ReaderHTMLUtilities.reviewHref`): its comments, as on
                // a CoreText page. No link of the book has this scheme.
                if let target = ReaderHTMLUtilities.reviewTarget(fromHref: region.href) {
                    vc.presentReview(target)
                    return
                }
                self.activateLink(region) { note in
                    vc.presentFootnote(note, anchor: region.pageLocalRect)
                }
            }
            // DEBUG: expose coordinate truth on the REAL page view (overlay
            // lines + superview chain + commit SHA). Never affects layout.
            let k1Rect = Self.k1PageLocalRect(in: list)
            let modeLabel: String
            switch mode {
            case .legacy: modeLabel = "legacy"
            case .browserAuto: modeLabel = "browserAuto"
            case .browserForced: modeLabel = "browserForced"
            }
            let spec = BrowserLayoutPageView.DebugSpec(
                commitSHA: Self.currentCommitSHA,
                engineMode: modeLabel,
                fallbackReason: engineStatus[spine].flatMap {
                    $0.hasPrefix("legacy") || $0.hasPrefix("failed") ? $0 : nil
                },
                k1PageLocalRect: k1Rect,
                traceID: BrowserLayoutDeviceDiagnostic.traceID(for: spine, generation: layoutGeneration),
                spine: spine,
                generation: layoutGeneration,
                pageContentRect: CGRect(
                    x: settings.contentInsets.left,
                    y: settings.contentInsets.top,
                    width: max(0, renderSize.width - settings.contentInsets.left - settings.contentInsets.right),
                    height: max(0, renderSize.height - settings.contentInsets.top - settings.contentInsets.bottom)
                ),
                bodyBorderRect: Self.genericBodyRect(in: list),
                firstLineBoxRect: Self.firstLineBoxRect(in: list)
            )
            vc.pageView.debugSpec = spec
            BrowserLayoutDeviceDiagnostic.log(
                .pageViewConfigure(spine: spine, generation: layoutGeneration),
                spine: spine, generation: layoutGeneration, page: local,
                message: "pageViewConfigure trace=\(spec.traceID) k1PageLocalRect=\(BrowserLayoutDeviceDiagnostic.rect(k1Rect, space: "coordinate=pageLocal"))"
            )
            return vc
        case .legacyFallback, .legacyEngineFailure:
            return rebaseDelegatePage(
                delegate.pageViewController(at: delegatePageIndex(for: spine, localPage: local)),
                globalPage: index
            )
        }
    }

    /// Placeholder for a page whose chapter layout has not reached it yet.
    ///
    /// It MUST carry `globalPage` and, where known, a reading position. A
    /// placeholder built with the memberwise defaults reports
    /// `globalPageIndex == 0` and `coreTextReadingPosition == nil`; when the
    /// turn settles, `CoreTextPagedView.Coordinator.readingPosition(from:)`
    /// falls back to that 0 and resolves it to spine 0 / offset 0, so turning a
    /// page inside a still-paginating chapter threw the reader back to the front
    /// cover. Same contract as `CoreTextPageEngine.pageViewController(at:)`,
    /// including the preload kick: nothing else drives layout for a chapter
    /// entered through the page-index path.
    private func notYetLaidOutPlaceholder(
        spine: Int,
        localPage: Int,
        globalPage: Int
    ) -> PlaceholderPageViewController {
        BrowserLayoutDeviceDiagnostic.summary("\(BrowserLayoutDeviceDiagnostic.prefix) pageVCIndex placeholder spine=\(spine) local=\(localPage) global=\(globalPage) state=\((chapterLayoutStates[spine] ?? .idle).label)")
        // Only page 0 has a position we can name exactly. For a later page the
        // offset is unknown until layout reaches it — nil lets the coordinator
        // ask `readingPosition(forPage:)`, which stays inside THIS chapter
        // instead of inventing one.
        let position: CoreTextReadingPosition? = localPage == 0
            ? .chapterStart(spine)
            : nil
        let placeholder = PlaceholderPageViewController(
            chapterTitle: resource.chapterTitle(at: spine),
            globalPage: globalPage,
            readingPosition: position,
            themeBackgroundColor: themeBackgroundColor,
            themeTextColor: themeTextColor,
            readerBackgroundImage: currentReaderBackgroundImage()
        )
        Task { [weak self] in
            guard let self else { return }
            await self.preloadChapter(at: spine)
            guard self.browserChapters[spine] != nil
                    || self.chapterLayoutStates[spine]?.isTerminal == true else { return }
            self.onChapterReady?(spine)
        }
        return placeholder
    }

    /// Position-driven page view. For a chapter the browser engine has NOT
    /// laid out yet, returns a titled placeholder AND kicks off the chapter
    /// preload so `onChapterReady` can replace it — the same contract the
    /// legacy engine follows. Without this, turning past a chapter boundary
    /// left the reader stuck on a bare placeholder (could not turn pages).
    func pageViewController(for position: CoreTextReadingPosition) -> UIViewController {
        let spine = position.spineIndex
        guard (0..<resource.chapterCount).contains(spine) else {
            return pageViewController(at: 0)
        }
        // Already decided/laid out → normal path.
        switch choices[spine] ?? .browser {
        case .browser:
            // Terminal diagnostic: return the real diagnostic page — the
            // reader can turn past it, and it never re-ensures the session.
            if let state = chapterLayoutStates[spine], let diag = state.diagnosticPage {
                BrowserLayoutDeviceDiagnostic.summary("\(BrowserLayoutDeviceDiagnostic.prefix) pageVCPosition diagnostic spine=\(spine) pageKind=\(state.label) reason=\(diag.reason.description)")
                let global = pageIndex(forSpine: spine, charOffset: 0)
                return BrowserChapterFailureViewController(
                    globalPageIndex: global,
                    readingPosition: position,
                    diagnosticPage: diag,
                    chapterTitle: resource.chapterTitle(at: spine),
                    themeBackgroundColor: themeBackgroundColor,
                    themeTextColor: themeTextColor,
                    readerBackgroundImage: currentReaderBackgroundImage(),
                    showOverlay: showDebugOverlay
                )
            }
            if let layout = browserChapters[spine], !layout.pages.isEmpty {
                if let page = pageIndex(for: position) {
                    return pageViewController(at: page)
                }
            }
            // Not laid out yet: placeholder + preload.
            let title = resource.chapterTitle(at: spine)
            let estimated = estimatedGlobalPage(for: position) ?? 0
            BrowserLayoutDeviceDiagnostic.summary("\(BrowserLayoutDeviceDiagnostic.prefix) pageVCPosition placeholder spine=\(spine) estimated=\(estimated) title=\(title)")
            let placeholder = PlaceholderPageViewController(
                chapterTitle: title,
                globalPage: estimated,
                readingPosition: position,
                themeBackgroundColor: themeBackgroundColor,
                themeTextColor: themeTextColor,
                readerBackgroundImage: currentReaderBackgroundImage()
            )
            Task { [weak self] in
                guard let self else { return }
                await self.preloadChapter(at: spine)
                let stillBrowser: Bool
                switch self.choices[spine] {
                case .browser: stillBrowser = true
                case .legacyFallback, .legacyEngineFailure, nil: stillBrowser = false
                }
                guard stillBrowser, self.browserChapters[spine] != nil else { return }
                self.onChapterReady?(spine)
            }
            return placeholder
        case .legacyFallback, .legacyEngineFailure:
            return rebaseDelegatePage(delegate.pageViewController(for: position),
                                      globalPage: pageIndex(forSpine: spine, charOffset: position.charOffset))
        }
    }

    /// UIKit tap/transition code consumes this adapter's global page sequence,
    /// never the delegate's. Leaking the delegate index can make "previous"
    /// equal the visible index and suppress a real cross-engine page turn.
    private func rebaseDelegatePage(_ controller: UIViewController, globalPage: Int) -> UIViewController {
        if let page = controller as? CoreTextPageViewController {
            page.rebaseGlobalPageIndex(to: globalPage)
        } else if let placeholder = controller as? PlaceholderPageViewController {
            placeholder.rebaseGlobalPageIndex(to: globalPage)
        }
        return controller
    }

    /// The ONE place a link activation turns into an action. Every kind of link
    /// — same-spine anchor, cross-spine anchor, note reference, backlink,
    /// external URL, text or image — arrives here and is dispatched from the
    /// resolved destination, never from what the markup looked like.
    /// - Parameter presentFootnote: shows a note anchored at the tapped marker.
    ///   The engine decides that a tap IS a note; the page view owns presenting
    ///   it, because only it has the presenter and the marker's on-screen rect.
    func activateLink(
        _ region: LinkInteractionRegion,
        presentFootnote: @escaping (String) -> Void
    ) {
        let spine = region.spineIndex
        let href = region.href

        // A note whose body this chapter already indexed shows in place instead
        // of paging to where the note lives. The decision is made by the TARGET
        // (an indexed note body exists) — never by the marker's class name.
        if let note = FootnoteStore.text(spineIndex: spine, href: href) {
            presentFootnote(note)
            return
        }

        switch linkResolver.resolve(href: href, fromSpine: spine) {
        case .external(let url):
            UIApplication.shared.open(url)
        case .unresolvable(let raw):
            AppLogger.render(
                "⟐ browserLink unresolvable href spine=\(spine) href=\(raw.prefix(120))"
            )
        case .internalTarget(let target, let fragment):
            Task { [weak self] in
                guard let self else { return }
                await self.preloadChapter(at: target)
                // Cross-spine note reference: the target chapter's notes are
                // only indexed once it has been laid out, so the popup lookup
                // repeats after the preload. Restricted to `noteref` — a plain
                // link to another chapter navigates even if its target happens
                // to be a note body.
                if region.semantic == .noteref,
                   let note = FootnoteStore.text(spineIndex: target, href: href) {
                    presentFootnote(note)
                    return
                }
                var offset = 0
                if let fragment {
                    if let resolved = self.charOffset(forSpine: target, fragment: fragment) {
                        offset = resolved
                    } else {
                        // Landing at the chapter top when the anchor was named
                        // is a real miss, not a normal outcome — say so instead
                        // of silently scrolling somewhere else.
                        AppLogger.render(
                            "⟐ browserLink anchor not found spine=\(target) fragment=\(fragment.prefix(80))"
                        )
                    }
                }
                self.onLinkNavigate?(self.pageIndex(forSpine: target, charOffset: offset))
            }
        }
    }

    /// Spine-href-driven href resolution. Rebuilt per use: the spine href list
    /// is a handful of strings and a link tap is a human-speed event, so there
    /// is no cache here to go stale when the book's resource changes.
    private var linkResolver: LinkResolver {
        LinkResolver(chapterHrefs: (0..<resource.chapterCount).map { resource.chapterSourceHref(at: $0) })
    }

    /// Selection/annotation/TTS contract: input a UTF-16 range in the
    /// chapter's sourceText, get per-page page-local rects (baseline-aligned
    /// text fragments intersecting the range). Rects remain source-range
    /// semantic across relayouts — the same range re-derives the same text.
    func rects(forSpine spineIndex: Int, range: NSRange) -> [(page: Int, rects: [CGRect])] {
        guard range.length > 0,
              case .browser = choices[spineIndex] ?? .browser,
              let layout = browserChapters[spineIndex] else {
            // Fallback chapters delegate selection to the legacy engine's own
            // mechanisms (out of scope for Phase 2B's browser contract).
            return []
        }
        return BrowserPageGeometry.rects(pages: layout.pages, sourceText: layout.sourceText, range: range)
    }

    // MARK: - Pictures in the source text

    private func reportPictures(_ spine: Int, sourceText: String, pictures: BrowserPictureOffsets) {
        guard !pictures.offsets.isEmpty else { return }
        onBrowserChapterPictures?(spine, sourceText, pictures)
    }

    /// `spine`'s picture characters as this engine reads the chapter — the admission real
    /// layout makes, then the box tree alone. Lays out, publishes and keeps nothing, so a
    /// position saved before 0.11 can be moved before the reader restores it. Nil for a
    /// chapter the legacy engine renders: its offsets have always counted every picture.
    func pictureOffsets(forSpine spine: Int, renderSize size: CGSize) async -> BrowserPictureOffsets? {
        if renderSize == .zero { renderSize = size }
        let generation = layoutGeneration
        guard let admission = await decideEngine(for: spine, generation: generation),
              isCurrentWork(generation), admission.choice.isBrowser else { return nil }
        guard let evaluation = admission.evaluation else {
            // Only a choice cached by an earlier layout comes without its evaluation, and
            // that layout reported its pictures.
            return browserChapters[spine]?.pictureOffsets ?? scrollChapters[spine]?.pictureOffsets
        }
        do {
            // The same box tree as a layout, so it is built on a layout owner too.
            let owner = try Self.makePageLayoutOwner(evaluation, store: BrowserLayoutImageStore(),
                                                     generation: generation, spine: spine)
            return try await owner.prepare().pictureOffsets
        } catch {
            AppLogger.render("[PictureOffsets] box tree failed spine=\(spine): \(error)")
            return nil
        }
    }

    // MARK: - Internal helpers

    private var contentWidth: CGFloat {
        max(1, renderSize.width - settings.contentInsets.left - settings.contentInsets.right)
    }

    private var contentHeight: CGFloat {
        max(1, renderSize.height - settings.contentInsets.top - settings.contentInsets.bottom)
    }

    private func localPageIndex(in spineIndex: Int, charOffset: Int, addedIndex: Int? = nil) -> Int {
        switch choices[spineIndex] ?? .browser {
        case .browser:
            return browserChapters[spineIndex]?.pageIndex(forCharOffset: charOffset, addedIndex: addedIndex) ?? 0
        case .legacyFallback, .legacyEngineFailure:
            let delegateBase = delegate.pageIndex(forSpine: spineIndex, charOffset: 0)
            return max(0, delegate.pageIndex(forSpine: spineIndex, charOffset: charOffset) - delegateBase)
        }
    }

    private func delegatePageIndex(for spineIndex: Int, localPage: Int) -> Int {
        delegate.pageIndex(forSpine: spineIndex, charOffset: 0) + localPage
    }

    private func rebuildOffsets() {
        var offsets: [Int] = []
        var counts: [Int: Int] = [:]
        var running = 0
        for spine in 0..<resource.chapterCount {
            offsets.append(running)
            let count: Int
            switch choices[spine] ?? .browser {
            case .browser:
                // Laid out → real page count. NOT laid out yet → estimate 1
                // page (legacy-engine semantics) so spinePageOffsets stays
                // contiguous and pageForward's `globalPage < totalPages-1`
                // guard lets the reader cross INTO the chapter, triggering its
                // preload via pageViewController(for:). A 0 here pins the
                // reader at the last laid-out chapter with no way forward.
                count = browserChapters[spine]?.pages.count ?? 1
            case .legacyFallback, .legacyEngineFailure:
                count = max(0, delegate.lastPageIndex(ofChapter: spine).map { $0 - delegate.pageIndex(forSpine: spine, charOffset: 0) + 1 } ?? 0)
            }
            counts[spine] = count
            running += count
        }
        spinePageOffsets = offsets
        chapterPageCounts = counts
        totalPages = running
        // Chapter counts change the composite page space. Invalidate delegate
        // snapshots and update visible bars after that mapping becomes valid.
        refreshPageBars()
    }

    // MARK: - DisplayList window cache

    private func cachedArtifacts(globalPage: Int, spine: Int, local: Int, layout: BrowserChapterLayout) -> PageArtifacts {
        if let cached = displayListCache[globalPage] { return cached }
        let list = layout.displayList(forPage: local, themeTextColor: themeTextColor, oldThemeColor: layout.themeTextColor)
        // Regions are derived from the display list this page will actually
        // draw, so a hit region can never disagree with what the reader sees.
        let artifacts = PageArtifacts(
            displayList: list,
            interactionRegions: LinkInteractionRegionSet.build(
                from: list, spineIndex: spine, anchors: layout.linkAnchors
            )
        )
        displayListCache[globalPage] = artifacts
        let bytes = Int64(list.items.count) * 96
        displayListCacheBytes[globalPage] = bytes
        if var stored = browserChapters[spine] {
            stored.displayListBytes += bytes
            browserChapters[spine] = stored
        }
        MemoryTracker.record(.displayList, bytes: bytes)
        evictDisplayLists(around: globalPage)
        return artifacts
    }

    // MARK: - Link interaction (Phase 3A)

    /// Every link region of one global page, in page-local coordinates.
    /// Empty for pages the browser engine does not own (legacy fallback,
    /// diagnostic pages, chapters not laid out yet).
    func interactionRegions(forGlobalPage globalPage: Int) -> LinkInteractionRegionSet {
        let (spine, local) = localPosition(for: globalPage)
        guard case .browser = choices[spine] ?? .browser,
              let layout = browserChapters[spine],
              layout.pages.indices.contains(local) else { return .empty }
        return cachedArtifacts(globalPage: globalPage, spine: spine, local: local, layout: layout)
            .interactionRegions
    }

    /// The link at a page-local point on a page. The view layer's ONLY question:
    /// it converts a touch to page-local coordinates and asks here.
    func hitTest(_ pageLocalPoint: CGPoint, onGlobalPage globalPage: Int) -> LinkInteractionRegion? {
        interactionRegions(forGlobalPage: globalPage).hitTest(pageLocalPoint)
    }

    private func evictDisplayLists(around globalPage: Int) {
        let window = 2
        for (page, bytes) in displayListCacheBytes where abs(page - globalPage) > window {
            displayListCache.removeValue(forKey: page)
            displayListCacheBytes.removeValue(forKey: page)
            MemoryTracker.release(.displayList, bytes: bytes)
        }
    }

    private func evictAllDisplayLists() {
        for bytes in displayListCacheBytes.values {
            MemoryTracker.release(.displayList, bytes: bytes)
        }
        displayListCache.removeAll()
        displayListCacheBytes.removeAll()
    }
}

// MARK: - ChapterEngineChoice helpers

extension BrowserLayoutPageEngine {
    /// Current engine + reason for the debug overlay.
    func statusLabel(for spineIndex: Int) -> String {
        if let status = engineStatus[spineIndex] { return status }
        return choices[spineIndex]?.debugLabel ?? "unknown"
    }

    /// Short commit SHA of the build (debug overlay label).
    static var currentCommitSHA: String {
        #if DEBUG
        // Best-effort from the Info.plist build metadata; falls back to a
        // compile-time marker when unavailable.
        if let sha = Bundle.main.object(forInfoDictionaryKey: "GitCommitSHA") as? String, !sha.isEmpty {
            return String(sha.prefix(7))
        }
        return "unknown"
        #else
        return "release"
        #endif
    }

    /// Expected k1 border top in page-local coordinates: 25% of the body
    /// containing-block width. The body content width is the engine's content
    /// width (contentWidth), which the RedChamber CSS resolves to 358.68 for a
    /// 390pt viewport — 25% → 89.67.
    static func k1ExpectedTop(contentWidth: CGFloat) -> CGFloat {
        contentWidth * 0.25
    }

    /// k1's actual top as painted by the DisplayList: the first large
    /// non-body fill (15em cover box). Falls back to -1 when absent.
    static func k1DisplayListTop(in list: DisplayList) -> CGFloat {
        for item in list.items {
            if case .fill(let f) = item,
               f.rect.width > 200, f.rect.width < 320, f.rect.height > 20 {
                return f.rect.minY
            }
        }
        return -1
    }

    /// k1's page-local rect from the DisplayList (for window conversion).
    static func k1PageLocalRect(in list: DisplayList) -> CGRect {
        for item in list.items {
            if case .fill(let f) = item,
               f.rect.width > 200, f.rect.width < 320, f.rect.height > 20 {
                return f.rect.rawValue
            }
        }
        return .null
    }

    /// The largest full-width fill in the page (body background / page-level
    /// fill) — the body border rect approximation for the overlay.
    static func genericBodyRect(in list: DisplayList) -> CGRect? {
        var best: CGRect? = nil
        for item in list.items {
            if case .fill(let f) = item,
               f.rect.width > 300, f.rect.height > 100 {
                if best == nil || f.rect.width > best!.width {
                    best = f.rect.rawValue
                }
            }
        }
        return best
    }

    /// The first text fragment's rect (first line box) for the overlay.
    static func firstLineBoxRect(in list: DisplayList) -> CGRect? {
        for item in list.items {
            if case .text(let t) = item {
                return t.rect.rawValue
            }
        }
        return nil
    }
}


extension BrowserLayoutPageEngine {
    /// Both hosts consult this engine's chapter decision. A rejected chapter
    /// keeps the existing Legacy route; supported chapters use continuous flow.
    func makeScrollChapter(at spine: Int, settings: ReaderRenderSettings,
                           contentSize: CGSize) async throws -> BrowserScrollChapter? {
        if self.settings != settings { updateRenderSettings(settings) }
        if let chapter = scrollChapters[spine], scrollSizes[spine] == contentSize { return chapter }
        // The preparation installs its own chapter, on the main actor, and its task
        // reports only completion: a Task's result must be Sendable, and a chapter is
        // main-actor state. A caller that joins it reads the installed chapter.
        let task: Task<Void, Error>
        let owner: UUID
        let generation = layoutGeneration
        if let pending = scrollPreparations[spine], scrollSizes[spine] == contentSize,
           let pendingID = scrollPreparationIDs[spine] {
            task = pending; owner = pendingID
        } else {
            scrollPreparations.removeValue(forKey: spine)?.cancel()
            owner = UUID()
            scrollPreparationIDs[spine] = owner
            scrollSizes[spine] = contentSize
            task = Task { @MainActor in
                let chapter = try await self.prepareScrollChapter(at: spine, settings: settings, contentSize: contentSize)
                // Superseded preparations install nothing.
                guard generation == self.layoutGeneration, self.scrollPreparationIDs[spine] == owner else {
                    throw CancellationError()
                }
                self.scrollChapters[spine] = chapter
                self.scrollPreparations.removeValue(forKey: spine)
                if let chapter {
                    self.reportPictures(spine, sourceText: chapter.document.sourceText, pictures: chapter.pictureOffsets)
                }
            }
            scrollPreparations[spine] = task
        }
        do {
            try await task.value
            try Task.checkCancellation()
            guard generation == layoutGeneration, scrollPreparationIDs[spine] == owner else { throw CancellationError() }
            return scrollChapters[spine]
        } catch {
            if scrollPreparationIDs[spine] == owner { scrollPreparations.removeValue(forKey: spine) }
            throw error
        }
    }

    private func prepareScrollChapter(at spine: Int, settings: ReaderRenderSettings,
                           contentSize: CGSize) async throws -> BrowserScrollChapter? {
        let trace = ReaderPerfTrace.begin(.chapterLoad, metadata: ReaderPerfMetadata(
            resourceID: "continuous", spineIndex: spine, executor: "main", generation: layoutGeneration))
        defer { ReaderPerfTrace.end(trace) }
        let admitted: BrowserChapterEvaluation?
        if settings.writingMode.isVertical {
            await preloadChapter(at: spine)
            admitted = nil
        } else {
            guard let admission = await decideEngine(for: spine, generation: layoutGeneration) else { throw CancellationError() }
            choices[spine] = admission.choice
            admitted = admission.evaluation
        }
        guard choice(for: spine)?.isBrowser == true else { return nil }
        let html = try await resource.chapterHTML(at: spine)
        let input = await styleInput(forChapter: spine, html: html)
        await prepareBrowserFonts(at: spine)
        try Task.checkCancellation()
        let store = BrowserLayoutImageStore(await resource.prefetchImages(
            forChapter: spine, html: html, renderWidth: contentSize.width))
        let evaluation = try await chapterEvaluation(for: spine, input: input, writingMode: settings.writingMode,
                                                     admitted: admitted) { bodyInlineStyle in
            var inputs = browserConfigInputs(html: html, bodyInlineStyle: bodyInlineStyle,
                                             writingMode: settings.writingMode,
                                             scrollSettings: settings, scrollSize: contentSize)
            // The scroll host owns the reader's outer margins and fixed bars.
            inputs.contentInsets = .zero
            return inputs
        }
        if settings.regexHighlightConfiguration.isEnabled {
            await ReaderStyleAssetStore.shared.prewarmRegexHighlightAssets(
                configuration: settings.regexHighlightConfiguration, appearance: settings.readerStyleAppearance)
        }
        try Task.checkCancellation()
        if settings.writingMode == .horizontal {
            // Session creation (CSS cascade, box tree) and every layout transaction
            // run on the chapter's owner, never on the main thread.
            let createStart = SourcePerfTrace.now
            let owner = try await Self.makeViewportLayoutOwner(evaluation, store: store)
            SourcePerfTrace.record("browser.viewport.content", "spine=\(spine)", since: createStart, thresholdMs: 0)
            if let source = owner.facts.backgroundImageSource, store.image(for: source) == nil {
                store.set(await resource.loadImage(forChapter: spine, source: source,
                    renderWidth: contentSize.width), for: source)
            }
            // The host shows the page background the moment the chapter appears; a
            // `UIImage(data:)` would decode during that commit, on the main thread.
            // A prepared copy when the system can make one (nil is documented for
            // images it cannot prepare), otherwise the image as loaded.
            let loadedBackground = owner.facts.backgroundImageSource.flatMap { store.image(for: $0) }
            let pageBackgroundImage = await loadedBackground?.byPreparingForDisplay() ?? loadedBackground
            try Task.checkCancellation()
            // The chapter's first screen, so a chapter entering from its top has
            // text. Geometry below it stays estimated until the host asks for it.
            let firstScreen = CGRect(origin: .zero, size: contentSize)
            let layoutStart = SourcePerfTrace.now
            let first = try await owner.layout(in: firstScreen.insetBy(dx: 0,
                dy: -min(900, max(300, contentSize.height * 0.5))), anchorOffset: nil)
            SourcePerfTrace.record("browser.viewport.firstLayout", "spine=\(spine)", since: layoutStart, thresholdMs: 0)
            try Task.checkCancellation()
            FootnoteStore.index(notes: owner.facts.footnotes, spineIndex: spine)
            return BrowserScrollChapter(spineIndex: spine, layoutOwner: owner, snapshot: first,
                backgroundColor: settings.backgroundColor, usesReaderBackground: settings.readerBackgroundImageURL != nil,
                pageBackgroundImage: pageBackgroundImage,
                mediaAttachments: owner.facts.mediaAttachments.mapValues { resource.resolveMediaAttachment(forChapter: spine, media: $0) })
        }
        // Vertical writing lays out the whole chapter, also off the main thread.
        let prepareStart = SourcePerfTrace.now
        let prepared = try await Self.prepareContinuousLayout(evaluation, store: store, spine: spine)
        SourcePerfTrace.record("browser.scroll.prepare", "spine=\(spine)", since: prepareStart)
        if let source = prepared.backgroundImageSource, store.image(for: source) == nil {
            store.set(await resource.loadImage(forChapter: spine, source: source,
                                              renderWidth: contentSize.width), for: source)
        }
        try Task.checkCancellation()
        FootnoteStore.index(notes: prepared.footnotes, spineIndex: spine)
        // Read before the layout moves to the display-list stage; nothing reads it after.
        let paragraphRanges = prepared.paragraphRanges
        let pictureOffsets = prepared.pictureOffsets
        let mediaAttachments = prepared.mediaAttachments.mapValues {
            resource.resolveMediaAttachment(forChapter: spine, media: $0)
        }
        let document = await Self.makeScrollDocument(prepared, spine: spine)
        return BrowserScrollChapter(spineIndex: spine, document: document, writingMode: settings.writingMode,
            backgroundColor: settings.backgroundColor,
            usesReaderBackground: settings.readerBackgroundImageURL != nil,
            paragraphRanges: paragraphRanges,
            mediaAttachments: mediaAttachments, pictureOffsets: pictureOffsets)
    }

    /// Creates a paged chapter's layout owner. Its image loader is formed here, off the
    /// main actor, for the reason given below.
    private nonisolated static func makePageLayoutOwner(
        _ evaluation: sending BrowserChapterEvaluation, store: BrowserLayoutImageStore, generation: Int, spine: Int
    ) throws -> BrowserPageLayoutOwner {
        try BrowserPageLayoutOwner(evaluation: evaluation, imageLoader: { store.image(for: $0) },
                                   generation: generation, diagnosticSpine: spine)
    }

    // The package's layout results are not Sendable. Each stage below runs on the global
    // concurrent executor (a nonisolated async function) and takes its input as `sending`,
    // so the compiler checks that the main actor no longer holds what it hands over.
    // Image loaders are formed here, not on the main actor: a closure formed in this
    // class's methods would belong to the main actor and bind the document to it.

    /// Creates the chapter's layout owner: session creation (CSS cascade, box tree).
    private nonisolated static func makeViewportLayoutOwner(
        _ evaluation: sending BrowserChapterEvaluation, store: BrowserLayoutImageStore
    ) async throws -> BrowserViewportLayoutOwner {
        let document = try HTMLLayoutDocument(evaluation: evaluation, imageLoader: { store.image(for: $0) })
        return try BrowserViewportLayoutOwner(document: document, validateCapabilities: false)
    }

    /// Lays out a vertical chapter in full.
    private nonisolated static func prepareContinuousLayout(
        _ evaluation: sending BrowserChapterEvaluation, store: BrowserLayoutImageStore, spine: Int
    ) async throws -> sending BrowserContinuousLayout {
        let document = try HTMLLayoutDocument(evaluation: evaluation, imageLoader: { store.image(for: $0) })
        return try ReaderPerfTrace.span(.layoutPageRanges, metadata: ReaderPerfMetadata(
            resourceID: "continuous", spineIndex: spine, executor: "background")) {
            try document.prepareContinuous(validateCapabilities: false)
        }
    }

    /// Paints a laid-out vertical chapter into its display list.
    private nonisolated static func makeScrollDocument(
        _ prepared: sending BrowserContinuousLayout, spine: Int
    ) async -> sending BrowserScrollDocument {
        ReaderPerfTrace.span(.layoutDisplayList, metadata: ReaderPerfMetadata(
            resourceID: "continuous", spineIndex: spine, executor: "background")) {
            prepared.makeDocument()
        }
    }
}

/// The system font at 字重's weight, for runs the browser engine would otherwise set in the
/// system font itself: it knows only regular and bold, so a body at 300 or 500 would draw at
/// one of those. Families the engine resolves on its own (an installed face, a generic family
/// it picks per language) stay its choice, and at a regular body nothing changes.
enum BrowserReaderBodyWeightFallback {
    private static let genericFamilies: Set<String> = [
        "serif", "sans-serif", "monospace", "cursive", "fantasy", "system-ui", "ui-serif",
        "ui-sans-serif", "ui-monospace", "ui-rounded", "math", "emoji", "fangsong",
    ]

    static func systemFont(families: [String], weight: Int, italic: Bool, size: CGFloat, bodyWeight: Int) -> UIFont? {
        guard ReaderBodyFontWeight.clamped(bodyWeight) != ReaderBodyFontWeight.regular else { return nil }
        let resolvesOnItsOwn = families.contains { family in
            let name = family.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "'\"")))
            return genericFamilies.contains(name.lowercased()) || UIFont(name: name, size: size) != nil
        }
        guard !resolvesOnItsOwn else { return nil }
        let font = UIFont.systemFont(ofSize: size, weight: ReaderBodyFontWeight.uiFontWeight(weight))
        guard italic,
              let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitItalic))
        else { return font }
        return UIFont(descriptor: descriptor, size: size)
    }
}
