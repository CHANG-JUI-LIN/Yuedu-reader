import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreText
import YueduCoreTextTypography

/// Reader adapter for the browser-layout engine. Implements the FULL
/// `PageRenderingProvider` contract: every chapter renders with the browser engine, one the
/// capability scan reports laid out with less than its CSS asks (degraded, logged by feature
/// name); a chapter it cannot lay out shows its failure page. The book's reading progress is
/// its own too (`BookReadingProgress`).
///
/// The browser engine depends only on `BrowserLayoutResourceProviding` and
/// reader MODEL types — never on ReaderView/GlobalSettings/Readium UI.
@MainActor
final class BrowserLayoutPageEngine {
    var pageBarsProvider: ((Int) -> ReaderPageBars?)? {
        didSet { refreshPageBars() }
    }

    func refreshPageBars() {
        #if canImport(UIKit)
        for page in annotationPages.allObjects {
            if let position = page.readingPositionForBars,
               let index = pageIndex(for: position) {
                page.pageBars = pageBarsProvider?(index)
            }
        }
        #endif
    }


    // MARK: - Protocol state

    private(set) var totalPages: Int = 0
    private(set) var currentPage: Int = 0
    private(set) var renderSize: CGSize = .zero

    var onChapterReady: ((Int?) -> Void)?
    /// A browser chapter's source text and picture characters, on the main actor, before
    /// `onChapterReady` and before anything on screen reads a position in it: what moves the
    /// chapter's bookmarks saved before pictures took up source text. Only for a chapter
    /// that has pictures.
    var onBrowserChapterPictures: ((_ spine: Int, _ sourceText: String, _ pictures: BrowserPictureOffsets) -> Void)?
    /// Every browser chapter's source text as it is laid out, on the main actor, before
    /// `onBrowserChapterPictures` and `onChapterReady`: what moves an online chapter's bookmarks
    /// saved in the legacy engine's offsets (`LegacyBookmarks`). Every layout, since such
    /// a bookmark can arrive by sync after the chapter's first.
    var onBrowserChapterText: ((_ spine: Int, _ sourceText: String) -> Void)?
    var onChapterLayoutUnresolved: ((Int, ChapterLayoutOutcome) -> Void)?
    var onNavigateToPage: ((Int) -> Void)?
    var onLinkNavigate: ((Int) -> Void)?
    /// Where a link in the book leads, for a host that shows places and not page numbers (the Mac's
    /// reader). Set, it is told in place of `onLinkNavigate`.
    var onLinkPlace: ((CoreTextReadingPosition) -> Void)?

    // MARK: - Dependencies

    private let resource: any BrowserLayoutResourceProviding
    /// The book's reading progress, for every chapter laid out or not.
    private let readingProgress: BookReadingProgress
    private var settings: ReaderRenderSettings
    /// The settings chapters are laid out with now.
    var renderSettings: ReaderRenderSettings { settings }
    /// Each chapter's writing mode in a publisher EPUB. Nil lays every chapter out in
    /// `settings.writingMode`, the user's 排版方向 or the mode a test fixes. Scroll mode lays chapters
    /// out in its own settings' mode.
    var writingModes: BookWritingModes?
    /// 整章翻譯's translations for the book (`browserTranslation`). Nil lays chapters out without.
    var translationSource: (any ReaderTranslationSource)?
    /// The pages' colours are baked at layout and a theme change does not lay out again
    /// (`applyThemeChange`); what it cannot recolour — regex-highlight decorations and a
    /// formula or svg drawn in the theme's text colour — asks for a layout instead.
    private(set) var appearanceNeedsRelayout = false
    /// Chapters laid out with a picture drawn in the theme's text colour
    /// (`BrowserExternalRenderRequest.usesThemeTextColor`, `drawsInThemeColors`).
    private var themedEmbedSpines: Set<Int> = []
    private var themeTextColor: PlatformColor
    private var themeBackgroundColor: PlatformColor
    private var cachedReaderBackgroundKey: ReaderBackgroundKey?
    private var cachedReaderBackgroundImage: PlatformImage?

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
    /// Chapters whose last read found no content yet (`BrowserChapterContentPending`). They
    /// have no state above: unsettled, on their 載入中 page, until a read finds the content.
    private var contentPendingSpines: Set<Int> = []
    /// The chapter the reader last settled on (`updateReadingPosition`).
    private var readingSpine: Int?
    /// Chapters held laid out either side of the one being read: five in all, as the legacy
    /// engine held. Every chapter read stayed laid out before (simulator,
    /// 2026-12-20: 2.8 MB a chapter of Project Hail Mary, 113 MB after 40 chapters; 0.5 MB a
    /// chapter of a web novel, read hundreds of chapters at a sitting). A chapter let go is laid
    /// out again when it is next shown, on its 載入中 page like one never laid out.
    static let heldChapterRadius = 2
    /// What the capability scan reported for a chapter the browser engine lays out
    /// anyway (degraded): the debug status names it, and so does the chapter's failure
    /// page should its layout fail.
    private var degradedFeatures: [Int: [UnsupportedFeature]] = [:]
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
    /// Chapters with some of their pages published whose layout was cancelled before the rest
    /// (`cancelPendingWork`): laid out again when next asked for, and not whole until then.
    private var cutShortSpines: Set<Int> = []
    /// Chapters whose layout was asked for and retired before it settled (`cancelPendingWork`, a
    /// relayout cut short). Whoever asked is not asking again, so `layOutOwedChapters` does:
    /// an online book's neighbours arrive while the opening refreshes still run, and one lost
    /// to them was laid out only as the reader turned into it, its page placed again under
    /// their eyes (FB-374).
    private var owedSpines: Set<Int> = []
    /// Each chapter's source text length as last laid out, kept once the layout is let go: the
    /// reader goes on showing a scrolled chapter `cancelPendingWork` discarded, and progress is
    /// counted in it by this. By its bytes instead, a Chinese book's half read as a sixth.
    private var sourceLengths: [Int: Int] = [:]
    /// Those waiting for a chapter's text (`prepareText`).
    private var textWaiters: [Int: [CheckedContinuation<ChapterLayoutOutcome, Never>]] = [:]
    /// The reader left for good (`.readerTeardown`): work it retired is not started again.
    private(set) var isReaderClosed = false
    private var backgroundFinishTasks: [Int: Task<Void, Never>] = [:]
    private var spinePageOffsets: [Int] = []
    private var chapterPageCounts: [Int] = []
    var usesViewportScrolling = false
    private var startBookID: String?
    /// Whether paged reading has started: a book opened in horizontal scroll mode lays out no
    /// page until it does.
    private var pagedLayoutStarted = false
    private var scrollChapters: [Int: BrowserScrollChapter] = [:]
    private var scrollSizes: [Int: CGSize] = [:]
    private var scrollPreparationIDs: [Int: UUID] = [:]
    private var scrollPreparations: [Int: Task<Void, Error>] = [:]

    func activatePagedLayout() async {
        usesViewportScrolling = false
        if !pagedLayoutStarted, startBookID != nil {
            pagedLayoutStarted = true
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
    #if canImport(UIKit)
    /// The page views this engine vended, so new bars and annotations reach them in place.
    private let annotationPages = NSHashTable<BrowserLayoutPageView>.weakObjects()
    #endif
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
    /// A page by its chapter and its page in the chapter. Not by its page in the book: a chapter
    /// laid out later moves every page after it, and the number would then name another page.
    private struct ChapterPage: Hashable {
        let spine: Int
        let local: Int
    }
    private var displayListCache: [ChapterPage: PageArtifacts] = [:]
    private var displayListCacheBytes: [ChapterPage: Int64] = [:]

    /// Engine mode for THIS engine, fixed at construction.
    ///
    /// Read from an instance field rather than `BrowserLayoutFeature.mode` on
    /// every decision: the global is a mutable `var` in DEBUG (launch arguments
    /// set it once at startup), and a decision path that re-reads it can be
    /// changed underneath itself. That is not hypothetical — two tests in one
    /// suite, one flipping the global to `.browserForced` while the other
    /// asserted the capability fallback (since retired), raced and made that
    /// test fail intermittently.
    /// The app sets the mode before any engine exists, so pinning it at init
    /// changes nothing at runtime.
    private let mode: EPUBLayoutEngineMode
    private let showDebugOverlay: Bool

    init(
        resource: any BrowserLayoutResourceProviding,
        settings: ReaderRenderSettings,
        mode: EPUBLayoutEngineMode = BrowserLayoutFeature.mode,
        showDebugOverlay: Bool = BrowserLayoutFeature.showDebugOverlay
    ) {
        self.resource = resource
        readingProgress = BookReadingProgress(resource: resource)
        self.settings = settings
        self.mode = mode
        self.showDebugOverlay = showDebugOverlay
        self.themeTextColor = settings.textColor
        self.themeBackgroundColor = settings.backgroundColor
        // Pages counted by chapter until now may read as other percentages: the reader shows
        // them again.
        readingProgress.onSizesRead = { [weak self] in
            self?.rebuildOffsets()
            self?.onChapterReady?(nil)
        }
    }

    /// Which engine a chapter uses (decided once, cached).
    func choice(for spineIndex: Int) -> ChapterEngineChoice? {
        choices[spineIndex]
    }

    /// The videos, sounds and web pages in the chapter's text, by the node each stands for.
    func mediaAttachments(inChapter spineIndex: Int) -> [Int: EPUBMediaAttachment] {
        browserChapters[spineIndex]?.mediaAttachments ?? [:]
    }

    // MARK: - LayoutLifecycle

    func start(renderSize: CGSize, bookId: String) async {
        self.renderSize = renderSize
        startBookID = bookId
        isReaderClosed = false
        // Scrolled or paged: the shelf's progress is written from it in both. Counted only once
        // pages were laid out, a book scrolled from the start was saved at its chapter's index,
        // a TXT of one chapter at 0% wherever it was read to.
        readingProgress.start(bookID: bookId)
        if usesViewportScrolling { rebuildOffsets(); return }
        pagedLayoutStarted = true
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
                _ = try await makeScrollChapter(at: spineIndex, settings: settings,
                    contentSize: CGSize(width: contentWidth, height: contentHeight))
                return Task.isCancelled ? .cancelled : .laidOut
            } catch is BrowserChapterContentPending {
                return .contentUnavailable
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
            owedSpines.remove(spineIndex)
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
            self.owedSpines.remove(spineIndex)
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

    /// Whether this chapter has a layout: what `ChapterLayoutOutcome.isReady` reports for it.
    private func isLaidOut(_ spineIndex: Int) -> Bool {
        chapterPagination(forSpine: spineIndex, charOffset: 0) != nil
    }

    private func isCurrentWork(_ generation: Int) -> Bool {
        layoutGeneration == generation && !Task.isCancelled
    }

    private func preloadChapterInternal(_ spineIndex: Int, generation: Int) async {
        let admission: ChapterAdmission
        do {
            guard let decided = try await decideEngine(for: spineIndex, generation: generation),
                  isCurrentWork(generation) else { return }
            admission = decided
        } catch {
            noteContentPending(spineIndex)
            return
        }
        if let failure = admission.failure {
            // The chapter could not be read or parsed: it shows its failure page.
            publishFailurePage(spineIndex, reason: failure)
            return
        }
        choices[spineIndex] = admission.choice
        await layoutBrowserChapter(spineIndex, admitted: admission.evaluation)
        guard isCurrentWork(generation) else { return }
        rebuildOffsets()
        // Its content was gone when the layout read it: it waits as above, and is not ready.
        guard chapterLayoutStates[spineIndex] != nil else { return }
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

    /// Throws for a chapter whose content has not arrived: no choice is made and nothing is
    /// kept, so the chapter is decided afresh once the content is supplied.
    private func decideEngine(
        for spineIndex: Int, generation: Int
    ) async throws(BrowserChapterContentPending) -> sending ChapterAdmission? {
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
        } catch let pending as BrowserChapterContentPending {
            guard isCurrentWork(generation) else { return nil }
            throw pending
        } catch {
            guard isCurrentWork(generation) else { return nil }
            AppLogger.parse("Browser admission could not read the chapter", context: [
                "spine": spineIndex, "error": String(describing: error),
            ])
            return ChapterAdmission(choice: .browser, failure: .resourceFailure("chapterHTML"))
        }
        guard isCurrentWork(generation) else { return nil }
        contentPendingSpines.remove(spineIndex)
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
        // Every chapter is the browser engine's. One the scan reports is laid out with less
        // than its CSS asks (YueduCoreText lays out what admission reports, every character
        // kept): the report is a diagnostic, kept for the debug status and a failure page,
        // and logged by feature name only.
        let decision = ChapterEngineChoice.browser
        if !scan.supported {
            degradedFeatures[spineIndex] = scan.unsupportedFeatures
            BrowserLayoutDeviceDiagnostic.summary("\(BrowserLayoutDeviceDiagnostic.prefix) degraded=\(scan.unsupportedFeatures.map(\.description).joined(separator: ",")) spine=\(spineIndex)")
        }
        chapterFontRequests[spineIndex] = scan.fontRequests
        BrowserLayoutDeviceDiagnostic.log(
            .engineDecision(spine: spineIndex, generation: layoutGeneration),
            spine: spineIndex, generation: layoutGeneration,
            message: "engineDecision mode=\(mode) scanSupported=\(scan.supported) "
                + "unsupported=\(scan.unsupportedFeatures.map(\.description)) selectedEngine=\(decision.debugLabel)"
        )
        return ChapterAdmission(choice: decision, evaluation: evaluation)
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
            contentPendingSpines.remove(spineIndex)
            let input = await styleInput(forChapter: spineIndex, html: html)
            guard isCurrentWork(generation) else { return }
            await prepareBrowserFonts(at: spineIndex)
            guard isCurrentWork(generation) else { return }
            let store = BrowserLayoutImageStore(await resource.prefetchImages(
                forChapter: spineIndex, html: html, renderWidth: contentWidth
            ))
            guard isCurrentWork(generation) else { return }
            if resource.drawsInThemeColors(forChapter: spineIndex) { themedEmbedSpines.insert(spineIndex) }

            // The configuration is made after the fonts are prepared so its resolver
            // sees them; its cascade inputs are the admission configuration's.
            let writingMode = await chapterWritingMode(spineIndex)
            guard isCurrentWork(generation) else { return }
            // The colours the chapter's text is laid out in, for a theme change to replace: one
            // that comes before its first page is published has not touched them.
            var laidOutTextColor = themeTextColor, laidOutBackgroundColor = themeBackgroundColor
            let insets = settings.contentInsets
            let illustrated = await illustratedInput(
                forChapter: spineIndex, input: input, store: store,
                page: CGSize(width: contentWidth + insets.left + insets.right,
                             height: contentHeight + insets.top + insets.bottom))
            guard isCurrentWork(generation) else { return }
            let evaluation = try await chapterEvaluation(for: spineIndex, input: illustrated ?? input, writingMode: writingMode,
                                                         admitted: illustrated == nil ? admitted : nil) { bodyInlineStyle in
                (laidOutTextColor, laidOutBackgroundColor) = (themeTextColor, themeBackgroundColor)
                return browserConfigInputs(html: html, bodyInlineStyle: bodyInlineStyle, writingMode: writingMode)
            }
            guard isCurrentWork(generation) else { return }
            await loadBackgroundImages(evaluation.backgroundImageSources, forChapter: spineIndex,
                                       renderWidth: contentWidth, into: store)
            guard isCurrentWork(generation) else { return }
            await BrowserExternalEmbedPreparer.prepare(evaluation.externalRenderRequests, renderWidth: contentWidth,
                                                       displayScale: settings.displayScale, into: store)
            guard isCurrentWork(generation) else { return }
            if evaluation.externalRenderRequests.contains(where: \.usesThemeTextColor) {
                themedEmbedSpines.insert(spineIndex)
            }
            if settings.regexHighlightConfiguration.isEnabled {
                await ReaderStyleAssetStore.shared.prewarmRegexHighlightAssets(
                    configuration: settings.regexHighlightConfiguration,
                    appearance: settings.readerStyleAppearance
                )
                guard isCurrentWork(generation) else { return }
            }
            // 對話氣泡's skins and avatars: drawing reads them from the cache only.
            if settings.dialogueBubbleStyle.isEnabled {
                await ReaderStyleAssetStore.shared.prewarmDialogueBubbleAssets(style: settings.dialogueBubbleStyle)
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

            // No step is timed out: each runs off the main thread while the chapter's
            // 載入中 page shows, and stops once this task is cancelled. A limit in
            // seconds sent exactly the largest chapters, on exactly the slowest devices,
            // to an engine that builds them more slowly still.
            let prepareStart = SourcePerfTrace.now
            let facts = try await owner.prepare()
            SourcePerfTrace.record("browser.prepare", "spine=\(spineIndex)", since: prepareStart, thresholdMs: 0)
            guard isCurrentWork(generation) else { return }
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
            cutShortSpines.remove(spineIndex)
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
                textUnits: facts.textUnits,
                pictureOffsets: facts.pictureOffsets,
                fontSize: settings.fontSize,
                themeTextColor: laidOutTextColor,
                themeBackgroundColor: laidOutBackgroundColor
            )
            layout.diagnosticGeneration = generation
            layout.recordLifecycleBytes(nodeCount: facts.nodeCount, boxCount: facts.boxCount)
            browserChapters[spineIndex] = layout
            sourceLengths[spineIndex] = (layout.sourceText as NSString).length
            resumeTextWaiters(ofSpine: spineIndex, .laidOut)
            chapterLayoutStates[spineIndex] = .ready
            engineStatus[spineIndex] = degradedFeatures[spineIndex].map {
                "browser (degraded: \($0.map(\.description).joined(separator: ",")))"
            } ?? "browser"
            // Before the offsets are rebuilt: the chapters let go reach the reader with this one's
            // `onChapterReady`, which finds the page on screen again by its position.
            releaseDistantChapters(keeping: spineIndex)
            rebuildOffsets()
            onBrowserChapterText?(spineIndex, layout.sourceText)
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
        } catch is BrowserChapterContentPending {
            // A chapter whose choice was kept and whose content is gone again (移除下載, then a
            // relayout): back to unsettled, on its 載入中 page.
            guard isCurrentWork(generation) else { return }
            chapterLayoutStates.removeValue(forKey: spineIndex)
            if cutShortSpines.remove(spineIndex) != nil {
                // The pages it was cut short at go too: the rest cannot follow, and taken for the
                // chapter they answered every request for one of its later pages as laid out.
                browserChapters.removeValue(forKey: spineIndex)?.releaseLifecycleBytes()
                evictAllDisplayLists()
            }
            noteContentPending(spineIndex)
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
        // A chapter whose owner is gone has every page laid out already, or was cut short and is
        // laid out again when one of its pages is asked for.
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
        let textIsPrepared = resource.preparesChapterText
        // The same decision the legacy builders reach from their rendered text: what the
        // reader will show, after 繁簡轉換.
        let sample = CJKTypographyStyleResolver.textSample(fromHTML: html)
        let cjkTypographyStyle = CJKTypographyStyleResolver.shared.style(
            for: textIsPrepared ? sample : sample.converted(to: settings.textConversion),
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
                && PublicationPageAlignment.centresSinglePage(bodyInlineStyle: bodyInlineStyle),
            honorsPageBreaks: resource.honorsPageBreaks,
            translation: browserTranslation(settings),
            textIsPrepared: textIsPrepared
        )
    }

    /// 整章翻譯 for a chapter laid out now: the book's translations as they stand, so a batch that
    /// lands later lays the chapter out again (`notifyChapterDataChanged`, the scroll refresh).
    private func browserTranslation(_ settings: ReaderRenderSettings) -> BrowserReaderTranslation? {
        let presentation = settings.translation
        guard presentation.isActive, let translationSource else { return nil }
        return BrowserReaderTranslation(mode: presentation.mode, language: presentation.language,
                                        translations: translationSource.translations(language: presentation.language))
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
    /// The chapter's stylesheets as the book ships them, then the reader's own sheet
    /// (`ReaderStyleSheet`). Every layout path asks here, so the admission scan and the layout
    /// read the same sheets.
    private func styleInput(forChapter spineIndex: Int, html: String) async -> CSSFrontendInput {
        let input = await resource.cssFrontendInput(forChapter: spineIndex, html: html)
        return ReaderStyleSheet.applying(to: input, settings: settings, readerChapters: resource.preparesChapterText)
    }

    /// `input` with the chapter's illustrations out of its lines of text, now that its pictures'
    /// sizes are known; nil when it has none. Admission reads the chapter before they are, so
    /// its evaluation does not serve a chapter that has one. `page`: what the source's `@media`
    /// asks about, margins included, as the package's (`BrowserLayoutConfig.mediaEnvironment`).
    private func illustratedInput(forChapter spineIndex: Int, input: CSSFrontendInput,
                                  store: BrowserLayoutImageStore, page: CGSize) async -> CSSFrontendInput? {
        await ReaderStyleSheet.settingIllustrations(
            resource.picturesInText(forChapter: spineIndex), in: input, settings: settings,
            media: CSSMediaEnvironment(viewportWidth: page.width, viewportHeight: page.height)
        ) { store.image(for: $0) }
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
            unsupportedFeatures: degradedFeatures[spineIndex] ?? []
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
        appearanceNeedsRelayout = false
        themedEmbedSpines.removeAll()
        let restore = readingPosition(forPage: currentPage)
        layoutGeneration += 1
        discardScrollPreparation()
        let generation = layoutGeneration
        renderSize = newSize
        // Rebuild browser chapters from scratch (settings may have changed).
        // Background finish tasks observe the bumped generation and drop.
        // Every chapter decided or laid out is laid out again.
        var spinesToReload = Set(choices.keys).union(browserChapters.keys).union(preloadTasks.keys)
        if let ensuringSpine, (0..<resource.chapterCount).contains(ensuringSpine) {
            spinesToReload.insert(ensuringSpine)
        }
        let loadedSpines = spinesToReload.sorted()
        // A relayout cut short has let go of every chapter and begun only some again.
        owedSpines.formUnion(spinesToReload)
        for layout in browserChapters.values { layout.releaseLifecycleBytes() }
        browserChapters.removeAll()
        browserSessions.removeAll()
        cutShortSpines.removeAll()
        evictAllDisplayLists()
        for task in backgroundFinishTasks.values { task.cancel() }
        backgroundFinishTasks.removeAll()
        choices.removeAll()
        chapterFontRequests.removeAll()
        engineStatus.removeAll()
        chapterLayoutStates.removeAll()
        degradedFeatures.removeAll()
        sessionEnsureCounts.removeAll()
        for task in preloadTasks.values { task.cancel() }
        preloadTasks.removeAll()
        if !usesViewportScrolling { await activatePagedLayout() }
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
        // Those an earlier relayout still owed: after the page on screen, which waits for none of them.
        layOutOwedChapters()
    }

    /// Lays out the chapters around the reader whose layout was retired before it settled, nearest
    /// first. Called once what retired them is done; one retired again on the way stays owed.
    func layOutOwedChapters() {
        guard !isReaderClosed, !usesViewportScrolling, !owedSpines.isEmpty else { return }
        // The chapter last jumped to and the one on the page last shown, as `releaseDistantChapters`
        // has them: a page turned to moves only the second.
        let shown = localPosition(for: currentPage).spineIndex
        let jumped = readingSpine ?? shown
        func distance(_ spine: Int) -> Int { min(abs(spine - shown), abs(spine - jumped)) }
        // One the reader has left behind is laid out when it is next asked for.
        owedSpines = owedSpines.filter { distance($0) <= Self.heldChapterRadius }
        let spines = owedSpines.filter { preloadTasks[$0] == nil }
            .sorted { (distance($0), -$0) < (distance($1), -$1) }
        guard !spines.isEmpty else { return }
        let generation = layoutGeneration
        Task { [weak self] in
            for spine in spines {
                guard let self, self.isCurrentWork(generation) else { return }
                await self.preloadChapter(at: spine)
            }
        }
    }

    func warmUpNext(currentGlobalPage: Int) {
        let (spine, _) = localPosition(for: currentGlobalPage)
        if spine + 1 < resource.chapterCount, choices[spine + 1] == nil {
            Task { [weak self] in
                await self?.preloadChapter(at: spine + 1)
            }
        }
        // The app leaving the foreground retires layouts with no refresh to follow.
        layOutOwedChapters()
    }

    func cancelPendingWork(cause: LayoutInvalidationCause = .unspecified) {
        // Cancelling a restore/refresh retires this generation. Resource providers
        // may finish after cancellation; their result must never install a choice
        // or clear the replacement generation's task/session.
        layoutGeneration += 1
        discardScrollPreparation()
        // A chapter still holding a session had pages left to lay out; cancelling ends that,
        // so it must be laid out again.
        let unfinishedSpines = Set(browserSessions.keys)
        for session in browserSessions.values { session.cancel() }
        browserSessions.removeAll()
        cutShortSpines.formUnion(unfinishedSpines)
        if cause == .readerTeardown {
            isReaderClosed = true
            readingProgress.stop()
        }
        owedSpines.formUnion(preloadTasks.keys)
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
        degradedFeatures.removeValue(forKey: spineIndex)
        sessionEnsureCounts.removeValue(forKey: "\(layoutGeneration):\(spineIndex)")
        contentPendingSpines.remove(spineIndex)
        // The book's progress is unchanged: comments and translations add nothing to a
        // chapter's source size, and an online book counts by chapter.
        await preloadChapter(at: spineIndex)
    }

    /// The chapter's content arrived (an online chapter downloaded): this engine lays it out.
    /// An online book's progress counts by chapter, so its size changes nothing.
    func notifyChapterDataAvailable(at spineIndex: Int) async -> ChapterLayoutOutcome {
        await preloadChapter(at: spineIndex)
    }

    /// Lets go of every finished chapter farther than `heldChapterRadius` from the one being
    /// read, back to the state of one never laid out. Kept: `spine`, the chapter just laid out
    /// (a jump lays its target out before the reader settles there); the chapters around the
    /// page last shown, which a jump shows before the reader settles and whose neighbours are
    /// laid out meanwhile; and a chapter still laying out pages, until it finishes.
    private func releaseDistantChapters(keeping spine: Int) {
        // `currentPage` and the offsets are from before this chapter's pages are counted.
        let centers = [readingSpine ?? spine, localPosition(for: currentPage).spineIndex]
        let distant = browserChapters.keys.filter { other in
            other != spine && browserSessions[other] == nil
                && centers.allSatisfy { abs(other - $0) > Self.heldChapterRadius }
        }
        guard !distant.isEmpty else { return }
        for other in distant {
            browserChapters.removeValue(forKey: other)?.releaseLifecycleBytes()
            choices.removeValue(forKey: other)
            chapterFontRequests.removeValue(forKey: other)
            chapterLayoutStates.removeValue(forKey: other)
            degradedFeatures.removeValue(forKey: other)
            engineStatus.removeValue(forKey: other)
            sessionEnsureCounts.removeValue(forKey: "\(layoutGeneration):\(other)")
        }
        // Global pages after a chapter let go moved: no cached artifact keyed by one still
        // names what it drew.
        evictAllDisplayLists()
    }

    /// A chapter whose content has not arrived. `notice`, as the legacy engine logs it: for an
    /// online book it is the ordinary state of a neighbour preloaded ahead of its fetch.
    private func noteContentPending(_ spineIndex: Int) {
        contentPendingSpines.insert(spineIndex)
        // The first chapter asked for, and nothing laid out yet: every chapter counts as its one
        // 載入中 page, so a reader whose first chapter fails to load can turn past it.
        if spinePageOffsets.isEmpty { rebuildOffsets() }
        AppLogger.render("⟐ browser preload contentUnavailable spine=\(spineIndex) generation=\(layoutGeneration)",
                         level: .notice)
    }

    // MARK: - StablePositionResolving

    func updateReadingPosition(_ position: CoreTextReadingPosition) {
        readingSpine = position.spineIndex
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
    /// position. A chapter with no layout is one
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
    /// the rest of its pages are still to be laid out (`hasPagesToCome`) — the pages published
    /// so far reach the offset.
    private func layoutReaches(_ position: CoreTextReadingPosition) -> Bool {
        let spine = position.spineIndex
        if chapterLayoutStates[spine]?.diagnosticPage != nil { return true }
        guard let layout = browserChapters[spine], !layout.pages.isEmpty else { return false }
        guard hasPagesToCome(spine) else { return true }
        let coveredEnd = layout.pageSourceRanges.last.map { $0.location + $0.length } ?? 0
        return position.charOffset < coveredEnd
    }

    /// Whether chapter `spine` has pages published and more to come: its layout is under way
    /// (`browserSessions` holds its owner until `finishBrowserChapter`) or was cut short.
    fileprivate func hasPagesToCome(_ spine: Int) -> Bool {
        browserChapters[spine] != nil && (browserSessions[spine] != nil || cutShortSpines.contains(spine))
    }

    func readingPosition(forPage page: Int) -> CoreTextReadingPosition? {
        let (spine, local) = localPosition(for: page)
        let offset = charOffset(forPage: page).charOffset
        var added: Int?
        if let starts = browserChapters[spine]?.pageAddedStarts, starts.indices.contains(local) {
            added = starts[local]
        }
        return CoreTextReadingPosition(spineIndex: spine, charOffset: offset, translationOffset: added)
    }

    func charOffset(forPage page: Int) -> (spineIndex: Int, charOffset: Int) {
        let (spine, local) = localPosition(for: page)
        guard let layout = browserChapters[spine],
              layout.pageSourceRanges.indices.contains(local) else {
            return (spine, 0)
        }
        return (spine, layout.pageSourceRanges[local].location)
    }

    func charOffset(forSpine spineIndex: Int, fragment: String) -> Int? {
        scrollChapters[spineIndex]?.document.anchorOffsets[fragment] ?? browserChapters[spineIndex]?.anchorOffsets[fragment]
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
        guard chapterPageCounts.indices.contains(spineIndex) else { return nil }
        let count = chapterPageCounts[spineIndex]
        guard count > 0 else { return nil }
        let base = spinePageOffsets.indices.contains(spineIndex) ? spinePageOffsets[spineIndex] : 0
        return base + count - 1
    }

    // MARK: - Position walking

    /// One page on. A chapter still laying out the rest of its pages counts only the pages
    /// published so far, so the index after its last one is the next chapter's start: a tap
    /// in that window skipped the rest of the chapter (回饋中心 #140's shape). The first
    /// character not laid out yet is where the next page starts; it shows as 載入中 until
    /// that page lands. Only when it is ahead of `position`: handed back to a reader standing
    /// on it, the next page would be the page on screen. With text left and no such place,
    /// the turn waits for the chapter (nil), as the legacy engine's walker did. A chapter whose
    /// text is all laid out goes on to the next one, unless 整章翻譯 is on: a translation takes
    /// no source text, so the last one's pages can be still to come, and the turn waits.
    func positionAfter(_ position: CoreTextReadingPosition) -> CoreTextReadingPosition? {
        guard let page = pageIndex(for: position) else { return nil }
        let spine = position.spineIndex
        if hasPagesToCome(spine), page == lastPageIndex(ofChapter: spine), let layout = browserChapters[spine] {
            let coveredEnd = layout.pageSourceRanges.last.map { $0.location + $0.length } ?? 0
            if coveredEnd < layout.sourceText.utf16.count {
                return coveredEnd > position.charOffset ? CoreTextReadingPosition(spineIndex: spine, charOffset: coveredEnd) : nil
            }
            if settings.translation.isActive {
                // Nothing else lays out a chapter cut short while the reader stands in it.
                if cutShortSpines.contains(spine) { Task { [weak self] in await self?.preloadChapter(at: spine) } }
                return nil
            }
        }
        guard page + 1 < totalPages else { return nil }
        return readingPosition(forPage: page + 1)
    }

    /// One page back. Into a chapter not laid out to its end, the page before is that
    /// chapter's end: a chapter not laid out counts as one page, which names its start, and
    /// one still laying out counts only its first pages. `.chapterEnd` resolves once the
    /// chapter lands; until then the turn shows its 載入中 page.
    func positionBefore(_ position: CoreTextReadingPosition) -> CoreTextReadingPosition? {
        guard let page = pageIndex(for: position), page > 0 else { return nil }
        let previous = localPosition(for: page - 1).spineIndex
        if previous != position.spineIndex, !layoutReaches(.chapterEnd(previous)) {
            return .chapterEnd(previous)
        }
        return readingPosition(forPage: page - 1)
    }

    /// From `browserChapters`. The protocol default reads `layouts[spineIndex]`, which this
    /// engine leaves empty: inheriting it would report every chapter as "not laid out".
    func chapterPagination(forSpine spineIndex: Int, charOffset: Int) -> ChapterPagination? {
        guard let layout = browserChapters[spineIndex], !layout.pages.isEmpty else { return nil }
        return ChapterPagination(
            localPageIndex: layout.pageIndex(forCharOffset: charOffset),
            // A chapter publishes its first page before the rest are laid
            // out, so this grows as `finishBrowserChapter` completes — the
            // same "estimate now, exact later" contract as the legacy
            // engine's `displayPageCount`.
            displayPageCount: layout.pages.count
        )
    }

    func chapterText(forSpine spineIndex: Int) -> String? {
        if let chapter = scrollChapters[spineIndex] { return chapter.document.sourceText }
        guard let layout = browserChapters[spineIndex], !layout.pages.isEmpty else { return nil }
        return layout.sourceText
    }

    /// A browser chapter is sent to 整章翻譯 as its units of text, what its translations are laid
    /// out by (`BrowserReaderTranslation.serviceText`); none without translation on.
    func chapterTranslationText(forSpine spineIndex: Int, readingOffset: Int) -> (text: String, readingOffset: Int)? {
        if let chapter = scrollChapters[spineIndex] {
            return BrowserReaderTranslation.serviceText(chapter.textUnits, readingOffset: readingOffset)
        }
        guard let layout = browserChapters[spineIndex], !layout.pages.isEmpty else { return nil }
        return BrowserReaderTranslation.serviceText(layout.textUnits, readingOffset: readingOffset)
    }

    func chapterPronunciationHints(forSpine spineIndex: Int) -> [TTSPronunciationHint] {
        if let facts = scrollChapters[spineIndex]?.facts { return facts.pronunciationHints }
        return browserChapters[spineIndex]?.pronunciationHints ?? []
    }

    func chapterParagraphRanges(forSpine spineIndex: Int) -> [NSRange] {
        if let chapter = scrollChapters[spineIndex] { return chapter.paragraphRanges }
        return browserChapters[spineIndex]?.paragraphRanges ?? []
    }

    func chapterAnchorOffsets(forSpine spineIndex: Int) -> [String: Int]? {
        if let chapter = scrollChapters[spineIndex] { return chapter.document.anchorOffsets }
        guard let layout = browserChapters[spineIndex], !layout.pages.isEmpty else { return nil }
        return layout.anchorOffsets
    }

    // MARK: - ProgressResolving

    func plainText(forPage page: Int) -> String {
        let (spine, local) = localPosition(for: page)
        guard let layout = browserChapters[spine],
              layout.pageSourceRanges.indices.contains(local) else { return "" }
        let range = layout.pageSourceRanges[local]
        let ns = layout.sourceText as NSString
        guard range.location >= 0, range.location + range.length <= ns.length else { return "" }
        return ns.substring(with: range)
    }

    func totalProgress(forSpine spineIndex: Int, charOffset: Int) -> Double {
        readingProgress.fraction(forSpine: spineIndex, charOffset: charOffset,
                                 characterCount: characterCount(ofSpine: spineIndex))
    }

    /// The chapter's source text length as this engine laid it out; nil for one it never did.
    private func characterCount(ofSpine spineIndex: Int) -> Int? { sourceLengths[spineIndex] }

    func contentMetrics(
        forSpine spineIndex: Int,
        charOffset: Int,
        currentChapterCharacterCount: Int?
    ) -> ReaderContentMetrics? {
        readingProgress.metrics(forSpine: spineIndex, charOffset: charOffset,
                                characterCount: currentChapterCharacterCount ?? characterCount(ofSpine: spineIndex))
    }

    func position(forProgress progress: Double) -> (spineIndex: Int, charOffset: Int) {
        readingProgress.place(forProgress: progress, characterCount: { self.characterCount(ofSpine: $0) })
    }

    /// The count of a chapter never laid out is taken from its bytes, three to a Chinese character,
    /// and that of one let go (`releaseDistantChapters`) is of its text before the settings changed.
    func resolvePosition(forProgress progress: Double) async -> (spineIndex: Int, charOffset: Int)? {
        let spineIndex = position(forProgress: progress).spineIndex
        var outcome = ChapterLayoutOutcome.supersededByGeneration
        // Retired when the app leaves the foreground and at every refresh, the jump still wanted: as in
        // `ReaderScrollEngine.loadChapterThroughRetirement`.
        while browserChapters[spineIndex] == nil, outcome == .supersededByGeneration || outcome == .cancelled {
            guard !isReaderClosed, !Task.isCancelled else { return nil }
            outcome = await prepareText(ofSpine: spineIndex)
        }
        return isReaderClosed ? nil : position(forProgress: progress)
    }

    /// Returns once the chapter's text is known, its first page laid out, or its preparation ended
    /// without it. The rest of a long chapter is not waited for.
    private func prepareText(ofSpine spineIndex: Int) async -> ChapterLayoutOutcome {
        await withCheckedContinuation { waiter in
            textWaiters[spineIndex, default: []].append(waiter)
            Task { resumeTextWaiters(ofSpine: spineIndex, await preloadChapter(at: spineIndex)) }
        }
    }

    private func resumeTextWaiters(ofSpine spineIndex: Int, _ outcome: ChapterLayoutOutcome) {
        for waiter in textWaiters.removeValue(forKey: spineIndex) ?? [] { waiter.resume(returning: outcome) }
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

    /// A one-entry cache: the placeholder page needs the
    /// artwork a laid-out page draws for itself, and decoding it per page turn is not
    /// something a loading screen should pay for.
    private func currentReaderBackgroundImage() -> PlatformImage? {
        let key = ReaderBackgroundKey(url: settings.readerBackgroundImageURL, pageSize: renderSize,
                                      scale: settings.displayScale)
        guard cachedReaderBackgroundKey != key else { return cachedReaderBackgroundImage }
        cachedReaderBackgroundKey = key
        cachedReaderBackgroundImage = key.url.flatMap { PlatformImage(contentsOfFile: $0.path) }
        #if canImport(UIKit)
        // A photo is kept as imported, and scaling twelve megapixels down took longer than
        // the rest of the page, for every page and every snapshot of a turn.
        cachedReaderBackgroundImage = cachedReaderBackgroundImage.map {
            ReaderPageBackground.fitted($0, toPage: key.pageSize, scale: key.scale)
        }
        #endif
        return cachedReaderBackgroundImage
    }

    private struct ReaderBackgroundKey: Equatable {
        let url: URL?
        let pageSize: CGSize
        let scale: CGFloat
    }

    func applyThemeChange(textColor: PlatformColor, backgroundColor: PlatformColor) {
        if textColor != themeTextColor || backgroundColor != themeBackgroundColor { discardScrollPreparation() }
        if textColor != themeTextColor, !themedEmbedSpines.isEmpty { appearanceNeedsRelayout = true }
        themeTextColor = textColor
        themeBackgroundColor = backgroundColor
        // Browser fragment colors are baked at layout time; DisplayList builds
        // substitute the new theme color where a fragment carried the layout's
        // ORIGINAL theme color (layout.themeTextColor stays unchanged, exactly
        // like the legacy engine's color-only relayout).
        //
        // Which means the cached display lists are the OLD colours: their key
        // is the page, not the theme, so without this the ±2 pages around the
        // reader kept the previous theme's text — switching to night mode left
        // black text on a dark page until the reader turned far enough for the
        // window to roll over.
        evictAllDisplayLists()
        onChapterReady?(nil)
    }

    func updateRenderSettings(_ settings: ReaderRenderSettings) {
        if self.settings != settings { discardScrollPreparation() }
        // Admission owns font demand.
        if self.settings.fontPostScriptName != settings.fontPostScriptName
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
            appearanceNeedsRelayout = true
        }
        // 對話氣泡's skins and avatars are drawn from the cache a layout fills
        // (`ReaderStyleAssetStore.prewarmDialogueBubbleAssets`).
        if self.settings.dialogueBubbleStyle.isEnabled || settings.dialogueBubbleStyle.isEnabled,
           self.settings.readerStyleAssetRevision != settings.readerStyleAssetRevision {
            appearanceNeedsRelayout = true
        }
        self.settings = settings
    }

    /// Appearance refresh is awaited by the same reader refresh transaction as
    /// pagination. Rule decorations and dark variants are baked into CTLines, and a
    /// formula's colour into its picture; evicting display lists alone cannot replace
    /// those immutable attributes.
    func refreshAppearanceRelayoutIfNeeded() async {
        guard appearanceNeedsRelayout else { return }
        await invalidateLayout(newSize: renderSize)
    }

    func setTextAnnotations(_ annotations: [CoreTextTextAnnotation]) {
        textAnnotations = annotations
        // Each page vended redraws its annotations in place
        // (`BrowserTextInteractionController.annotations`).
        #if canImport(UIKit)
        for page in annotationPages.allObjects { page.textInteraction?.annotations = annotations }
        #endif
    }

    #if canImport(UIKit)
    func renderSnapshot(forPage globalPage: Int) -> PlatformImage? {
        let (spine, local) = localPosition(for: globalPage)
        guard let layout = browserChapters[spine] else { return nil }
        let list = layout.displayList(forPage: local, themeTextColor: themeTextColor, oldThemeColor: layout.themeTextColor)
        return SourcePerfTrace.span(
            "reader.pageSnapshot", "page=\(globalPage) scale=\(settings.displayScale)", thresholdMs: 16
        ) {
            DisplayListRenderer.render(
                list,
                size: renderSize,
                scale: settings.displayScale,
                backgroundColor: themeBackgroundColor,
                readerBackgroundImage: currentReaderBackgroundImage(),
                bars: pageBarsProvider?(globalPage)
            )
        }
    }
    #endif

    /// Nothing to prefetch: a chapter's pictures are loaded with its layout, and its pages draw
    /// from display lists.
    func prefetchPageImages(around globalPage: Int) {}

    #if canImport(UIKit)
    // MARK: - PageViewControllerVending

    func pageViewController(at index: Int) -> UIViewController {
        let (spine, local) = localPosition(for: index)
        currentPage = index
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
                $0.hasPrefix("legacy") || $0.hasPrefix("failed") || $0.hasPrefix("browser (degraded") ? $0 : nil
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
    }

    /// Placeholder for a page whose chapter layout has not reached it yet.
    ///
    /// It MUST carry `globalPage` and, where known, a reading position. A
    /// placeholder built with the memberwise defaults reports
    /// `globalPageIndex == 0` and `coreTextReadingPosition == nil`; when the
    /// turn settles, `CoreTextPageEngineView.Coordinator.readingPosition(from:)`
    /// falls back to that 0 and resolves it to spine 0 / offset 0, so turning a
    /// page inside a still-paginating chapter threw the reader back to the front
    /// cover. It also kicks the chapter's layout: nothing else drives layout for a
    /// chapter entered through the page-index path.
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
            let outcome = await self.preloadChapter(at: spine)
            guard self.browserChapters[spine] != nil
                    || self.chapterLayoutStates[spine]?.isTerminal == true else {
                // Bookkeeping for the stuck-placeholder report, as the legacy engine does.
                self.onChapterLayoutUnresolved?(spine, outcome)
                return
            }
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
            let outcome = await self.preloadChapter(at: spine)
            guard self.choices[spine] != nil, self.browserChapters[spine] != nil else {
                if self.chapterLayoutStates[spine]?.isTerminal != true {
                    self.onChapterLayoutUnresolved?(spine, outcome)
                }
                return
            }
            self.onChapterReady?(spine)
        }
        return placeholder
    }
    #endif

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
            #if canImport(UIKit)
            UIApplication.shared.open(url)
            #else
            NSWorkspace.shared.open(url)
            #endif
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
                if let onLinkPlace = self.onLinkPlace {
                    onLinkPlace(CoreTextReadingPosition(spineIndex: target, charOffset: offset))
                } else {
                    self.onLinkNavigate?(self.pageIndex(forSpine: target, charOffset: offset))
                }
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
        guard range.length > 0, let layout = browserChapters[spineIndex] else { return [] }
        return BrowserPageGeometry.rects(pages: layout.pages, sourceText: layout.sourceText, range: range)
    }

    // MARK: - Pictures in the source text

    private func reportPictures(_ spine: Int, sourceText: String, pictures: BrowserPictureOffsets) {
        guard !pictures.offsets.isEmpty else { return }
        onBrowserChapterPictures?(spine, sourceText, pictures)
    }

    /// `spine`'s picture characters as this engine reads the chapter (`chapterSource`).
    func pictureOffsets(forSpine spine: Int, renderSize size: CGSize) async -> BrowserPictureOffsets? {
        await chapterSource(forSpine: spine, renderSize: size)?.pictures
    }

    /// `spine`'s source text and picture characters as this engine reads the chapter — the
    /// admission real layout makes, then the box tree alone. Lays out, publishes and keeps
    /// nothing, so a position saved in other offsets (before 0.11, or by the legacy engine) can
    /// be moved before the reader restores it. Nil for an online chapter not downloaded.
    func chapterSource(forSpine spine: Int, renderSize size: CGSize) async
        -> (text: String, pictures: BrowserPictureOffsets)? {
        if renderSize == .zero { renderSize = size }
        let generation = layoutGeneration
        let decided: ChapterAdmission?
        do {
            decided = try await decideEngine(for: spine, generation: generation)
        } catch {
            // Only an online chapter not downloaded has no content: nothing to count yet.
            AppLogger.render("[ChapterSource] no content yet spine=\(spine)", level: .notice)
            return nil
        }
        guard let admission = decided, isCurrentWork(generation) else { return nil }
        guard let evaluation = admission.evaluation else {
            // Only a choice cached by an earlier layout comes without its evaluation, and
            // that layout is kept.
            if let layout = browserChapters[spine] { return (layout.sourceText, layout.pictureOffsets) }
            if let chapter = scrollChapters[spine] { return (chapter.document.sourceText, chapter.pictureOffsets) }
            return nil
        }
        do {
            // The same box tree as a layout, so it is built on a layout owner too.
            let owner = try Self.makePageLayoutOwner(evaluation, store: BrowserLayoutImageStore(),
                                                     generation: generation, spine: spine)
            let facts = try await owner.prepare()
            return (facts.sourceText, facts.pictureOffsets)
        } catch {
            AppLogger.render("[ChapterSource] box tree failed spine=\(spine): \(error)")
            return nil
        }
    }

    // MARK: - Internal helpers

    /// Every `background-image` the chapter names — its page's and its elements' — into
    /// `store` before anything is laid out: a page or scroll document draws the bitmaps
    /// its image loader holds when it is made. A source that does not load was logged by
    /// `loadImage`; its box keeps its color.
    private func loadBackgroundImages(_ sources: [String], forChapter spine: Int, renderWidth: CGFloat,
                                      into store: BrowserLayoutImageStore) async {
        for source in sources where store.image(for: source) == nil {
            store.set(await resource.loadImage(forChapter: spine, source: source, renderWidth: renderWidth),
                      for: source)
        }
    }

    private var contentWidth: CGFloat {
        max(1, renderSize.width - settings.contentInsets.left - settings.contentInsets.right)
    }

    private var contentHeight: CGFloat {
        max(1, renderSize.height - settings.contentInsets.top - settings.contentInsets.bottom)
    }

    private func localPageIndex(in spineIndex: Int, charOffset: Int, addedIndex: Int? = nil) -> Int {
        browserChapters[spineIndex]?.pageIndex(forCharOffset: charOffset, addedIndex: addedIndex) ?? 0
    }

    /// Every chapter's page count and where it starts in the book's page space. Only the
    /// chapters this engine holds something for are looked up: the rest count as the one page
    /// below in a pass over plain integers, where a dictionary read per chapter cost a
    /// 30,000-chapter book 6 ms a call, three calls for every chapter laid out (PLAN 4-0d).
    private func rebuildOffsets() {
        // Laid out → real page count. NOT laid out yet → estimate 1 page (legacy-engine
        // semantics) so spinePageOffsets stays contiguous and pageForward's
        // `globalPage < totalPages-1` guard lets the reader cross INTO the chapter,
        // triggering its preload via pageViewController(for:). A 0 here pins the reader
        // at the last laid-out chapter with no way forward.
        var counts = [Int](repeating: 1, count: resource.chapterCount)
        for (spine, layout) in browserChapters where counts.indices.contains(spine) {
            counts[spine] = layout.pages.count
        }
        var offsets: [Int] = []
        offsets.reserveCapacity(counts.count)
        var running = 0
        for count in counts {
            offsets.append(running)
            running += count
        }
        spinePageOffsets = offsets
        chapterPageCounts = counts
        totalPages = running
        // Chapter counts change the composite page space: update visible bars after that
        // mapping becomes valid.
        refreshPageBars()
    }

    // MARK: - DisplayList window cache

    private func cachedArtifacts(globalPage: Int, spine: Int, local: Int, layout: BrowserChapterLayout) -> PageArtifacts {
        let key = ChapterPage(spine: spine, local: local)
        if let cached = displayListCache[key] { return cached }
        let list = layout.displayList(forPage: local, themeTextColor: themeTextColor, oldThemeColor: layout.themeTextColor)
        // Regions are derived from the display list this page will actually
        // draw, so a hit region can never disagree with what the reader sees.
        let artifacts = PageArtifacts(
            displayList: list,
            interactionRegions: LinkInteractionRegionSet.build(
                from: list, spineIndex: spine, anchors: layout.linkAnchors
            )
        )
        displayListCache[key] = artifacts
        let bytes = Int64(list.items.count) * 96
        displayListCacheBytes[key] = bytes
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
    /// Empty for diagnostic pages and chapters not laid out yet.
    func interactionRegions(forGlobalPage globalPage: Int) -> LinkInteractionRegionSet {
        let (spine, local) = localPosition(for: globalPage)
        guard let layout = browserChapters[spine],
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
        for (page, bytes) in displayListCacheBytes {
            let base = spinePageOffsets.indices.contains(page.spine) ? spinePageOffsets[page.spine] : 0
            guard abs(base + page.local - globalPage) > window else { continue }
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
    /// The book's chapters, as its resource lists them.
    var chapterCount: Int { resource.chapterCount }

    func chapterTitle(at index: Int) -> String { resource.chapterTitle(at: index) }

    /// A chapter laid out as one continuous column for the scroll host. Throws
    /// `BrowserChapterContentPending` for content not fetched yet, `CancellationError` for
    /// retired work, and any other error for a chapter that cannot be read or laid out.
    func makeScrollChapter(at spine: Int, settings: ReaderRenderSettings,
                           contentSize: CGSize) async throws -> BrowserScrollChapter {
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
                self.sourceLengths[spine] = (chapter.document.sourceText as NSString).length
                self.scrollPreparations.removeValue(forKey: spine)
                self.onBrowserChapterText?(spine, chapter.document.sourceText)
                self.reportPictures(spine, sourceText: chapter.document.sourceText, pictures: chapter.pictureOffsets)
            }
            scrollPreparations[spine] = task
        }
        do {
            try await task.value
            try Task.checkCancellation()
            // The preparation that installed it also discards it, by a new generation or owner.
            guard generation == layoutGeneration, scrollPreparationIDs[spine] == owner,
                  let chapter = scrollChapters[spine] else { throw CancellationError() }
            return chapter
        } catch HTMLLayoutError.cancelled {
            // Retired inside the layout, which says so in its own error: retired work all the same.
            // Passed on as it is, the chapter stood on its 章節載入失敗 row.
            if scrollPreparationIDs[spine] == owner { scrollPreparations.removeValue(forKey: spine) }
            throw CancellationError()
        } catch {
            if scrollPreparationIDs[spine] == owner { scrollPreparations.removeValue(forKey: spine) }
            throw error
        }
    }

    private func prepareScrollChapter(at spine: Int, settings: ReaderRenderSettings,
                           contentSize: CGSize) async throws -> BrowserScrollChapter {
        let trace = ReaderPerfTrace.begin(.chapterLoad, metadata: ReaderPerfMetadata(
            resourceID: "continuous", spineIndex: spine, executor: "main", generation: layoutGeneration))
        defer { ReaderPerfTrace.end(trace) }
        let admitted: BrowserChapterEvaluation?
        if settings.writingMode.isVertical {
            let outcome = await preloadChapter(at: spine)
            // The scroll engine stands the chapter on its 載入中 placeholder and asks for it.
            if contentPendingSpines.contains(spine) { throw BrowserChapterContentPending(spineIndex: spine) }
            switch outcome {
            case .cancelled, .supersededByGeneration:
                // Retired work, not a chapter that failed: nothing stands in its place.
                throw CancellationError()
            case .alreadyLaidOut, .laidOut, .contentUnavailable, .buildFailed, .outOfRange:
                break
            }
            admitted = nil
        } else {
            guard let admission = try await decideEngine(for: spine, generation: layoutGeneration) else { throw CancellationError() }
            choices[spine] = admission.choice
            admitted = admission.evaluation
        }
        // A vertical chapter that could not be read or laid out stands on its failure page,
        // decided nothing (`preloadChapterInternal`); the scroll engine stands it on its
        // 章節載入失敗 row.
        guard choice(for: spine) != nil else { throw BrowserScrollChapterUnavailable(spineIndex: spine) }
        let html = try await resource.chapterHTML(at: spine)
        let input = await styleInput(forChapter: spine, html: html)
        await prepareBrowserFonts(at: spine)
        try Task.checkCancellation()
        let store = BrowserLayoutImageStore(await resource.prefetchImages(
            forChapter: spine, html: html, renderWidth: contentSize.width))
        let illustrated = await illustratedInput(forChapter: spine, input: input, store: store, page: contentSize)
        try Task.checkCancellation()
        let evaluation = try await chapterEvaluation(for: spine, input: illustrated ?? input, writingMode: settings.writingMode,
                                                     admitted: illustrated == nil ? admitted : nil) { bodyInlineStyle in
            var inputs = browserConfigInputs(html: html, bodyInlineStyle: bodyInlineStyle,
                                             writingMode: settings.writingMode,
                                             scrollSettings: settings, scrollSize: contentSize)
            // The scroll host owns the reader's outer margins and fixed bars.
            inputs.contentInsets = .zero
            return inputs
        }
        await loadBackgroundImages(evaluation.backgroundImageSources, forChapter: spine,
                                   renderWidth: contentSize.width, into: store)
        // A theme change discards scroll preparation, so its pictures are drawn again here
        // in the new colour.
        await BrowserExternalEmbedPreparer.prepare(evaluation.externalRenderRequests, renderWidth: contentSize.width,
                                                   displayScale: settings.displayScale, into: store)
        if settings.regexHighlightConfiguration.isEnabled {
            await ReaderStyleAssetStore.shared.prewarmRegexHighlightAssets(
                configuration: settings.regexHighlightConfiguration, appearance: settings.readerStyleAppearance)
        }
        if settings.dialogueBubbleStyle.isEnabled {
            await ReaderStyleAssetStore.shared.prewarmDialogueBubbleAssets(style: settings.dialogueBubbleStyle)
        }
        try Task.checkCancellation()
        if settings.writingMode == .horizontal {
            // Session creation (CSS cascade, box tree) and every layout transaction
            // run on the chapter's owner, never on the main thread.
            let createStart = SourcePerfTrace.now
            let owner = try await Self.makeViewportLayoutOwner(evaluation, store: store)
            SourcePerfTrace.record("browser.viewport.content", "spine=\(spine)", since: createStart, thresholdMs: 0)
            // The host shows the page background the moment the chapter appears; a
            // `PlatformImage(data:)` would decode during that commit, on the main thread.
            // A prepared copy when the system can make one (nil is documented for
            // images it cannot prepare), otherwise the image as loaded.
            let loadedBackground = owner.facts.backgroundImageSource.flatMap { store.image(for: $0) }
            #if canImport(UIKit)
            let pageBackgroundImage = await loadedBackground?.byPreparingForDisplay() ?? loadedBackground
            #else
            let pageBackgroundImage = loadedBackground
            #endif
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
        try Task.checkCancellation()
        FootnoteStore.index(notes: prepared.footnotes, spineIndex: spine)
        // Read before the layout moves to the display-list stage; nothing reads it after.
        let paragraphRanges = prepared.paragraphRanges
        let textUnits = prepared.textUnits
        let pictureOffsets = prepared.pictureOffsets
        let mediaAttachments = prepared.mediaAttachments.mapValues {
            resource.resolveMediaAttachment(forChapter: spine, media: $0)
        }
        let document = await Self.makeScrollDocument(prepared, spine: spine)
        return BrowserScrollChapter(spineIndex: spine, document: document, writingMode: settings.writingMode,
            backgroundColor: settings.backgroundColor,
            usesReaderBackground: settings.readerBackgroundImageURL != nil,
            paragraphRanges: paragraphRanges, textUnits: textUnits,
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

    // The package's layout results are not Sendable. Each stage below runs on a layout
    // thread (`LayoutStack`: its stack holds a chapter nested as deeply as markup may reach,
    // a Swift concurrency thread's does not) and takes its input as `sending`, so the
    // compiler checks that the main actor no longer holds what it hands over. Image loaders
    // are formed here, not on the main actor: a closure formed in this class's methods
    // would belong to the main actor and bind the document to it.

    /// Creates the chapter's layout owner: session creation (CSS cascade, box tree).
    private nonisolated static func makeViewportLayoutOwner(
        _ evaluation: sending BrowserChapterEvaluation, store: BrowserLayoutImageStore
    ) async throws -> BrowserViewportLayoutOwner {
        try await LayoutStack.run(evaluation) { evaluation in
            let document = try HTMLLayoutDocument(evaluation: evaluation, imageLoader: { store.image(for: $0) })
            return try BrowserViewportLayoutOwner(document: document, validateCapabilities: false)
        }
    }

    /// Lays out a vertical chapter in full.
    private nonisolated static func prepareContinuousLayout(
        _ evaluation: sending BrowserChapterEvaluation, store: BrowserLayoutImageStore, spine: Int
    ) async throws -> sending BrowserContinuousLayout {
        try await LayoutStack.run(evaluation) { evaluation in
            let document = try HTMLLayoutDocument(evaluation: evaluation, imageLoader: { store.image(for: $0) })
            return try ReaderPerfTrace.span(.layoutPageRanges, metadata: ReaderPerfMetadata(
                resourceID: "continuous", spineIndex: spine, executor: "background")) {
                try document.prepareContinuous(validateCapabilities: false)
            }
        }
    }

    /// Paints a laid-out vertical chapter into its display list.
    private nonisolated static func makeScrollDocument(
        _ prepared: sending BrowserContinuousLayout, spine: Int
    ) async -> sending BrowserScrollDocument {
        await LayoutStack.perform(prepared) { prepared in
            ReaderPerfTrace.span(.layoutDisplayList, metadata: ReaderPerfMetadata(
                resourceID: "continuous", spineIndex: spine, executor: "background")) {
                prepared.makeDocument()
            }
        }
    }
}

/// What one page of the book shows, for a page view that draws it itself: the Mac's. iOS
/// shows the same pages through `pageViewController(at:)`.
enum BrowserPageContent {
    /// A laid-out page, and the place it starts at.
    case page(DisplayList, position: CoreTextReadingPosition)
    /// A chapter that stands on one page saying why (`BrowserChapterFailurePage`).
    case message(chapterTitle: String, text: String, position: CoreTextReadingPosition)
    /// The chapter is not laid out this far yet; `onChapterReady` reports when it is.
    case loading(chapterTitle: String, position: CoreTextReadingPosition?)
}

extension BrowserLayoutPageEngine {
    /// Whether chapter `spineIndex` is laid out to its end, or stands on its failure page. Its
    /// first page is published (`onChapterReady`) before the rest is laid out.
    func chapterIsLaidOut(_ spineIndex: Int) -> Bool {
        chapterLayoutStates[spineIndex]?.diagnosticPage != nil
            || (browserChapters[spineIndex] != nil && !hasPagesToCome(spineIndex))
    }

    /// What VoiceOver reads for global page `index`, as iOS reads its page
    /// (`BrowserLayoutPageView.accessibilityPageText`): the source text with a line for each
    /// paragraph that starts on the page and a list item's counter where the item starts.
    func spokenText(forPage index: Int) -> String {
        let (spine, local) = localPosition(for: index)
        guard case .browser = choices[spine] ?? .browser, let layout = browserChapters[spine],
              layout.pages.indices.contains(local) else { return plainText(forPage: index) }
        let list = cachedArtifacts(globalPage: index, spine: spine, local: local, layout: layout).displayList
        return list.spokenText(pageText: plainText(forPage: index), pageRange: layout.pageSourceRanges[local],
                               paragraphRanges: layout.paragraphRanges, alternatives: list.pictureAlternatives)
    }

    /// The content of global page `index`. A page not laid out yet starts its chapter's
    /// layout, as `pageViewController(at:)` does on iOS.
    func pageContent(at index: Int) -> BrowserPageContent {
        let (spine, local) = localPosition(for: index)
        currentPage = index
        let title = resource.chapterTitle(at: spine)
        if let diagnostic = chapterLayoutStates[spine]?.diagnosticPage {
            return .message(chapterTitle: title, text: diagnostic.message,
                            position: CoreTextReadingPosition(spineIndex: spine, charOffset: 0))
        }
        guard let layout = browserChapters[spine], layout.pages.indices.contains(local) else {
            Task { [weak self] in
                guard let self else { return }
                await self.preloadChapter(at: spine)
                guard self.browserChapters[spine] != nil
                        || self.chapterLayoutStates[spine]?.isTerminal == true else { return }
                self.onChapterReady?(spine)
            }
            return .loading(chapterTitle: title, position: local == 0 ? .chapterStart(spine) : nil)
        }
        let list = cachedArtifacts(globalPage: index, spine: spine, local: local, layout: layout).displayList
        let added = layout.pageAddedStarts.indices.contains(local) ? layout.pageAddedStarts[local] : nil
        return .page(list, position: CoreTextReadingPosition(
            spineIndex: spine, charOffset: layout.pageSourceRanges[local].location, translationOffset: added))
    }
}

#if canImport(UIKit)
extension BrowserLayoutPageEngine: PageRenderingProvider, LinkNavigationProviding, PageBarsProviding {}
#else
extension BrowserLayoutPageEngine: LayoutLifecycle, StablePositionResolving, PagePositionWalking {}
#endif
