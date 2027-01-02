import YueduCoreText
import os
import AVKit
import Combine
import SwiftUI
import UIKit

/// UICollectionView-backed continuous reader.
/// Horizontal books scroll vertically; vertical-rl books scroll horizontally right-to-left.
final class ReaderScrollViewController: UIViewController, UIGestureRecognizerDelegate {

    private static let emptyCellIdentifier = "ReaderScrollEmptyCell"
    static let chapterGap: CGFloat = 24
    static let verticalRTLChapterGap: CGFloat = 72

    private let engine: ReaderScrollEngine
    private(set) var scrollAxis: ReaderScrollAxis
    /// The page's left and right margins on screen, safe area included. They differ where the
    /// window's safe area does: a folded iPhone Duo has its status bar down the right side only.
    private var sideInsets: ReaderSideInsets
    private var verticalInset: CGFloat
    /// Vertical axis only. The bands come out of the collection view's frame so
    /// the text is genuinely clipped at the bars; the margins are ordinary
    /// `contentInset` inside what is left.
    private var barInsets: ReaderScrollBarInsets = .zero
    private var collectionTopConstraint: NSLayoutConstraint?
    private var collectionBottomConstraint: NSLayoutConstraint?
    var bottomMargin: CGFloat = 0
    var onProgressCommit: ((CoreTextReadingPosition) -> Void)?
    /// The text moved into another chapter at the top of the page, and where in it: for what names
    /// the chapter on screen. Nothing is saved from it; the place is saved at rest (`onProgressCommit`).
    var onChapterShown: ((CoreTextReadingPosition) -> Void)?
    var onTap: (() -> Void)?
    /// The reader's finger started scrolling (never an app-driven scroll).
    var onUserScrollBegan: (() -> Void)?
    var onInternalLinkTap: ((String) -> Void)?
    /// The reader scrolled past the segment on screen into a chapter of another writing mode
    /// (`ReaderScrollEngine.segmentBoundary`). The reader goes there the way 目錄 does.
    var onSegmentBoundary: ((Int) -> Void)?
    private(set) var lastAppliedRefreshTransactionID: UInt64 = 0

    private let collectionView: UICollectionView
    let fragmentHost = ReaderViewportFragmentHost(frame: .zero)
    private var frameDiagnostics: ReaderScrollFrameDiagnostics?
    /// FB-173 diagnostic: logs where a touch went that the page never answered.
    private var pageTouchProbe: ReaderPageTouchProbe?
    /// The one selection of the page: tiles come and go under it.
    private(set) lazy var textSelection = BrowserTextSelectionController(view: collectionView) { [weak self] in
        guard let self else { return [] }
        return collectionView.visibleCells.compactMap { ($0 as? BrowserScrollTileCell)?.interactiveView.textInteraction }
    }
    /// Scrolls the text under a handle held near an end of the page.
    private(set) var selectionScrollLink: CADisplayLink?
    /// The held handle's finger, in `view`, which does not scroll.
    private var selectionDragPoint: CGPoint?
    private var hasScrolledForSelection = false
    private var lastBridgeViewportSize: CGSize = .zero
    private var cancellables: Set<AnyCancellable> = []
    /// The latest explicit navigation target or settled reading checkpoint.
    ///
    /// Explicit restores derive `contentOffset` from this. Geometry changes during
    /// scrolling instead preserve the live painted anchor, including its fractional
    /// screen position. Only four things write this checkpoint: the
    /// handover from paged mode / cold start, a scroll the *user* performed, a TTS follow, and a
    /// navigation request. Chapter loads deliberately do not — that was the compensation model,
    /// and it could not be made to work. Two overlapping `performBatchUpdates` completions each
    /// computed their offset delta against geometry the other had already changed, which a device
    /// log caught red-handed: `insertCompensation … applied=27195.3` immediately followed by
    /// `… applied=13908.3`, a whole chapter down and back up again.
    /// Read freely; write only through `setReadingPosition`.
    ///
    /// The invariant above was documented and unenforced: four places assigned this and
    /// one of them told the sentry. Naming the writer at each site is what turns the
    /// comment into something the log can check — in particular the engine-reset write,
    /// which is the chapter-load path the invariant says must not move anyone.
    private var storedReadingPosition: CoreTextReadingPosition?
    private var readingPosition: CoreTextReadingPosition? { storedReadingPosition }

    private enum ReadingPositionWrite {
        var label: String {
            switch self {
            case .handoff: return "handoff"
            case .reslice: return "reslice"
            case .engineReset: return "engineReset"
            case .settle: return "settle"
            }
        }

        /// Opening the book, or arriving from paged mode. Declared upstream by
        /// `moveReaderSession`, so it is not re-reported here.
        case handoff
        /// Re-asserting the same position across a re-slice; not a move.
        case reslice
        /// The engine overriding what this controller held. The one write the invariant
        /// above says should not be able to move anyone — so it is checked, not trusted.
        case engineReset
        /// The reader came to rest.
        case settle(readerDriven: Bool)
    }

    private func setReadingPosition(
        _ position: CoreTextReadingPosition?,
        _ write: ReadingPositionWrite
    ) {
        let previous = storedReadingPosition
        storedReadingPosition = position

        switch write {
        case .handoff, .reslice:
            posTrace(
                "position.\(write.label)",
                "to=\(position.map(Self.describe) ?? "nil")"
            )
        case .engineReset:
            posTrace(
                "position.engineReset",
                "from=\(previous.map(Self.describe) ?? "nil") to=\(position.map(Self.describe) ?? "nil")"
            )
            // A reset is allowed to *hold* the position; it is not allowed to *change* it.
            if let previous, let position, previous != position {
                ReaderPositionSentry.shared.observeScrollGeometryChange(
                    expected: previous,
                    landed: position,
                    cause: .reload
                )
            }
        case let .settle(readerDriven):
            guard let position else { return }
            ReaderPositionSentry.shared.observeCommit(
                position, source: .scrollSettle, readerDriven: readerDriven
            )
        }
    }
    /// Whether `readingPosition` has been put on screen at least once. Until it has, the reader is
    /// showing whatever the collection view happened to lay out, not a position anyone chose.
    private var hasAppliedReadingPosition = false
    /// Set while we are writing an offset ourselves, so scroll callbacks do not turn our own
    /// programmatic scroll back into a "the user moved" signal. Without it the restore overwrote
    /// the position it had just restored: the device log shows the saved offset flipping
    /// `off253 → off0 → off253` across successive reader instances.
    private var isApplyingReadingPosition = false
    /// Where the reader was when the app last left the foreground, held until the next
    /// layout pass after it comes back. Coming back must not move anyone; this is what
    /// turns that sentence into something the log can check.
    private var positionAtResignActive: CoreTextReadingPosition?
    private var awaitingForegroundVerification = false
    /// The chapter last named as the one at the top of the page (`showChapter`).
    private var shownChapter: Int?
    /// Last observed content offset on the scrolling axis, for attributing movement.
    private var lastObservedAxisOffset: CGFloat?
    /// 自動閱讀 movement asked for but not yet shown: less than a pixel, which the scroll
    /// view rounds away until enough frames add up (`autoScroll(by:)`).
    private var autoScrollRemainder: CGFloat = 0
    /// The previous committed position, so each commit can record how far it moved.
    private var lastCommittedPosition: CoreTextReadingPosition?
    /// The position last put on screen and how far the viewport then stood from the row
    /// holding it, from each of the row's ends. While either distance stands, the reader is
    /// where they were put, and their position is the one applied, not the start of the line
    /// it fell in (`positionForPersistence`). From the row, not as an offset: a chapter
    /// loading behind changes neither, and one inserted in front, until the reader is put
    /// back, leaves the offset and moves the row. From both ends: a chapter arriving in front
    /// gives the row a chapter gap at its head, and a layout arriving late grows it at its
    /// tail; a reader who moved changed both.
    private var appliedLanding: (target: CoreTextReadingPosition, fromRow: (head: CGFloat, tail: CGFloat))?
    private var hasKickedOffEngine = false
    private var pendingInitialChapter: Int = 0
    /// A relayout asked for before the first layout pass: the first layout of the book is this one.
    private var resliceBeforeLayout: (position: CoreTextReadingPosition, completion: ((Bool) -> Void)?)?
    /// Set once a gesture has crossed into another segment, until the next gesture begins.
    private var hasCrossedSegmentThisGesture = false
    /// The chapter a backward crossing enters: it opens at its end, not its start.
    private var pendingSegmentEnd: Int?
    /// A crossing on its way, for `⏱ scroll.segmentCross`. Until it lands, what is on screen is the
    /// segment being left, so no position is taken from it.
    private var segmentCrossStart: (spine: Int, time: TimeInterval)?
    /// From an axis change to the engine's next reset. The engine's chunks are laid out for the old
    /// axis until then, so none is shown, the offset is not read against them, and a chapter
    /// arriving for them is left for the reset to replace.
    private var awaitsAxisReset = false
    /// A row's identity across geometry commits: its chapter, its place in the chapter, and
    /// what stands there. A browser tile keeps its cell through new layout snapshots. A chapter
    /// arriving onto its 載入中 placeholder replaces that row with another kind of cell: kept
    /// under the same identity, the placeholder's cell stayed in the list under the painted
    /// text, and VoiceOver read 載入中 over an online chapter in scroll mode.
    private struct ViewportItemID: Hashable {
        enum Content: Hashable {
            case loading, failed, browser
            var isPlaceholder: Bool { self == .loading || self == .failed }
        }
        let spine: Int
        let ordinal: Int
        let content: Content
    }
    private struct ViewportAnchor {
        let spine: Int
        let offset: Int
        let screenY: CGFloat
        /// `screenY` is the top of the chapter, a placeholder's, not of the line showing `offset`.
        var isChapterTop = false
    }
    private var displayedViewportIDs: [ViewportItemID] = []
    private var displayedCount: Int = 0 {
        didSet { displayedViewportIDs = viewportItemIDs() }
    }
    private func viewportItemIDs() -> [ViewportItemID] {
        var ordinals: [Int: Int] = [:]
        return engine.chunks.map { item in
            let ordinal = ordinals[item.chapterIndex, default: 0]
            ordinals[item.chapterIndex] = ordinal + 1
            let content: ViewportItemID.Content
            switch engine.placeholder(ofChapter: item.chapterIndex) {
            case .loading: content = .loading
            case .failed: content = .failed
            case nil: content = .browser
            }
            return ViewportItemID(spine: item.chapterIndex, ordinal: ordinal, content: content)
        }
    }
    private var isResolvingViewport = false
    /// A restore whose target was not laid out yet: the arriving layout re-applies
    /// it exactly. Dropped as soon as the user starts scrolling.
    private var restoreAwaitingLayout: CoreTextReadingPosition?
    /// The content offset the last restore left, moved along with each geometry commit since: the
    /// offset while nobody has scrolled.
    private var restingOffsetY: CGFloat?
    /// Layout is requested ahead of the viewport in the direction of travel.
    private var lastViewportRequestY: CGFloat?
    private var viewportRequestDirection: CGFloat = 1
    private(set) var viewportCommitDiagnostics = ViewportCommitDiagnostics()
    private var awaitingMomentumOffset: CGFloat?
    #if DEBUG
    var onViewportDiagnostics: ((ViewportCommitDiagnostics) -> Void)?
    var onDeceleratingScroll: (() -> Void)?
    #endif
    private var resliceTask: Task<Void, Never>?
    private var pendingVisibleRefreshCompletion: ((Bool) -> Void)?

    private var playbackHighlight: ReaderPlaybackHighlight?
    /// True while a TTS-follow auto-scroll animation is in flight, so it isn't
    /// mistaken for the user manually scrolling away from the narration.
    private var isAutoScrollingPlayback = false
    private var textAnnotations: [CoreTextTextAnnotation] = []
    /// Live views (video players, `<iframe>` pages) over the visible chunks' placeholders.
    private lazy var liveViews = InlineLiveViewHost(owner: self)
    var inlineVideoControllerCountForTesting: Int { liveViews.count }
    private lazy var tapGesture: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        return tap
    }()

    init(
        engine: ReaderScrollEngine,
        axis: ReaderScrollAxis,
        sideInsets: ReaderSideInsets,
        verticalInset: CGFloat,
        backgroundColor: UIColor
    ) {
        self.engine = engine
        self.scrollAxis = axis
        self.sideInsets = sideInsets
        self.verticalInset = verticalInset

        let layout: UICollectionViewLayout
        if axis == .vertical {
            layout = ReaderScrollLayout()
        } else {
            let flow = ReaderScrollFlowLayout()
            flow.scrollDirection = axis.collectionScrollDirection
            flow.minimumLineSpacing = 0
            flow.minimumInteritemSpacing = 0
            layout = flow
        }
        self.collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)

        super.init(nibName: nil, bundle: nil)
        (layout as? ReaderScrollLayout)?.extentProvider = { [weak self] index in
            guard let self else { return 0 }
            return (self.engine.scrollExtent(at: index) ?? 0) + self.chapterGap(for: index)
        }
        view.backgroundColor = backgroundColor
        collectionView.backgroundColor = backgroundColor
        let isTransparent = backgroundColor.cgColor.alpha < 0.999
        view.isOpaque = !isTransparent
        collectionView.isOpaque = !isTransparent
        collectionView.semanticContentAttribute = axis.semanticContentAttribute
        applyBounce(for: axis)
    }

    /// A segment shorter than the screen (the table of contents a conversion appends) must still move
    /// under a drag, or nothing could scroll out of it into the next segment.
    private func applyBounce(for axis: ReaderScrollAxis) {
        collectionView.alwaysBounceVertical = axis == .vertical
        collectionView.alwaysBounceHorizontal = axis == .horizontalRTL
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()

        // Leaving and returning is a structural change like any other: chapters may be
        // re-sliced, cells rebuilt, the viewport re-laid-out. The reader must come back to
        // the same place. Verified on the next layout pass rather than after a delay —
        // that pass is the real signal that the rebuild finished.
        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.positionAtResignActive = self.visibleCanonicalPosition()
                self.posTrace(
                    "phase.resign",
                    "at=\(self.positionAtResignActive.map(Self.describe) ?? "unresolved")"
                )
            }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.awaitingForegroundVerification = self.positionAtResignActive != nil
                self.posTrace("phase.active", "verifying=\(self.awaitingForegroundVerification)")
            }
        }

        // `ReaderScrollLayout` snaps every item to the window's pixel grid, which a view that has
        // not reached a window yet does not have, and which changes with the display the window
        // is on.
        registerForTraitChanges([UITraitDisplayScale.self]) { (self: Self, _) in
            self.collectionView.collectionViewLayout.invalidateLayout()
        }

        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.showsVerticalScrollIndicator = false
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.contentInsetAdjustmentBehavior = .never
        // A tap on the status bar must not move the reading position. UIKit's scroll-to-top
        // takes any tap that lands on it while the reading menu has it showing, and sends the
        // page to the top of the loaded window — chapters back, the book's first chapter
        // when the window starts there (FB-178, reported on 條漫, the same in 滾動).
        collectionView.scrollsToTop = false
        // 上下滑動 is the only reading mode whose canvas is a real scroll view, so iOS
        // 26 paints its scroll-edge effect over the top of the page — an opaque band
        // under the toolbar that 翻頁 never gets, because a paged canvas is not a
        // scroll view. The reader owns every pixel of its surface; the two modes have
        // to read the same, with the text running under the glass controls.
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            collectionView.topEdgeEffect.isHidden = true
        }
        #endif
        collectionView.register(UICollectionViewCell.self, forCellWithReuseIdentifier: Self.emptyCellIdentifier)
        collectionView.register(BrowserScrollTileCell.self, forCellWithReuseIdentifier: BrowserScrollTileCell.reuseIdentifier)
        collectionView.register(ScrollChapterPlaceholderCell.self,
                                forCellWithReuseIdentifier: ScrollChapterPlaceholderCell.reuseIdentifier)
        collectionView.contentInset = contentInset

        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.allowsSelection = false
        view.addSubview(collectionView)
        collectionView.insertSubview(fragmentHost, at: 0)
        let topConstraint = collectionView.topAnchor.constraint(
            equalTo: view.topAnchor,
            constant: barInsets.topBand
        )
        let bottomConstraint = view.bottomAnchor.constraint(
            equalTo: collectionView.bottomAnchor,
            constant: barInsets.bottomBand
        )
        collectionTopConstraint = topConstraint
        collectionBottomConstraint = bottomConstraint
        NSLayoutConstraint.activate([
            topConstraint,
            bottomConstraint,
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])

        collectionView.addGestureRecognizer(tapGesture)

        configureTapPriority()
        // The handles' pan takes only touches on a handle, so no other scroll waits for it.
        collectionView.panGestureRecognizer.require(toFail: textSelection.handlePan)
        textSelection.onHandleDrag = { [weak self] point in self?.selectionHandleMoved(to: point) }
        textSelection.onHeldSelectionCleared = { [weak self] in self?.stopSelectionScroll() }
        pageTouchProbe = ReaderPageTouchProbe(
            page: collectionView,
            answering: [collectionView.panGestureRecognizer, tapGesture, textSelection.handlePan],
            owner: self,
            isMenuShowing: { [weak self] in self?.textSelection.menuVisible ?? false },
            describePage: { [weak self] in self?.pageTouchProbeState ?? "gone" }
        )
        bindEngine()
        if scrollAxis == .vertical { frameDiagnostics = ReaderScrollFrameDiagnostics(scrollView: collectionView) }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        pageTouchProbe?.install(on: view.window)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        pageTouchProbe?.uninstall()
        selectionHandleMoved(to: nil)
    }

    /// What `ReaderPageTouchProbe` logs about the page beside the touch: whether it was moving,
    /// and every flag that holds its position or its gestures back.
    private var pageTouchProbeState: String {
        "tracking=\(collectionView.isTracking) dragging=\(collectionView.isDragging)"
            + " decelerating=\(collectionView.isDecelerating) resolving=\(isResolvingViewport)"
            + " applying=\(isApplyingReadingPosition) applied=\(hasAppliedReadingPosition)"
            + " awaitsAxisReset=\(awaitsAxisReset) segmentCross=\(segmentCrossStart != nil)"
            + " \(geometrySnapshot)"
    }

    // MARK: - Gesture priority

    /// As `BrowserLayoutPageView` does for a page: makes all other tap recognizers
    /// in the view hierarchy require the link-tap gesture to fail first.
    private func configureTapPriority() {
        // Walk up from the collection view through its superview chain
        var current: UIView? = collectionView
        while let view = current {
            for recognizer in view.gestureRecognizers ?? [] {
                guard recognizer !== tapGesture,
                      recognizer is UITapGestureRecognizer
                else { continue }
                recognizer.require(toFail: tapGesture)
            }
            current = view.superview
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let point = touch.location(in: collectionView)
        if gestureRecognizer === tapGesture, let index = collectionView.indexPathForItem(at: point),
           let cell = collectionView.cellForItem(at: index) as? BrowserScrollTileCell {
            return !cell.ownsTap(at: touch.location(in: cell))
        }
        return true
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        kickoffEngineIfNeeded()
        applyReadingPositionIfPossible(cause: .initialLayout)
        resolveVisibleViewport()
        verifyForegroundRestoreIfNeeded()
        reconcileInlineLiveViews()
    }

    /// The first layout pass after returning to the foreground, compared against where the
    /// reader was when the app left it.
    private func verifyForegroundRestoreIfNeeded() {
        guard awaitingForegroundVerification, let before = positionAtResignActive else { return }
        awaitingForegroundVerification = false
        positionAtResignActive = nil
        ReaderPositionSentry.shared.observeScrollGeometryChange(
            expected: before,
            landed: visibleCanonicalPosition(),
            cause: .foregroundResume
        )
    }

    private static func describe(_ position: CoreTextReadingPosition) -> String {
        "(ch\(position.spineIndex),off\(position.charOffset))"
    }

    func setInitialPosition(chapter: Int, charOffset: Int) {
        // Entry point for both "open the book" and "switch from paged to scroll" — the two cases
        // that land wrong. If the target logged here is already wrong, the fault is upstream in
        // whoever computed the handover position, not in this controller.
        posTrace("setInitialPosition", "target=(ch\(chapter),off\(charOffset))")
        setReadingPosition(
            CoreTextReadingPosition(spineIndex: chapter, charOffset: charOffset), .handoff
        )
        hasAppliedReadingPosition = false
        pendingInitialChapter = chapter
        pendingSegmentEnd = nil
        segmentCrossStart = nil
        applyReadingPositionIfPossible(cause: .initialLayout)
    }

    func update(
        axis: ReaderScrollAxis,
        sides: ReaderSideInsets,
        vertical: CGFloat,
        bottomMargin: CGFloat = 0,
        barInsets: ReaderScrollBarInsets = .zero
    ) {
        let viewportSize = collectionView.bounds.size
        defer { lastBridgeViewportSize = viewportSize }
        // SwiftUI also updates this host for progress/chrome and engine publishes.
        // Engine events own content insertion/reset; unchanged vertical geometry
        // must not invalidate flow layout, reload cells, and redraw their tiles.
        // Keep the horizontal-RTL path unchanged in this scroll performance fix.
        if axis == .vertical, scrollAxis == .vertical,
           viewportSize == lastBridgeViewportSize,
           sides == sideInsets, vertical == verticalInset,
           bottomMargin == self.bottomMargin, barInsets == self.barInsets {
            return
        }
        let oldExtent = currentContentExtent
        let oldTileExtent = currentTileExtent
        let restoreChapter = visibleProgressChapter()
        let axisChanged = axis != scrollAxis
        scrollAxis = axis
        if axis != .vertical { fragmentHost.reset() }
        sideInsets = sides
        verticalInset = vertical
        self.bottomMargin = bottomMargin
        applyBarInsets(axis == .vertical ? barInsets : .zero)
        collectionView.contentInset = contentInset
        collectionView.semanticContentAttribute = axis.semanticContentAttribute
        if axisChanged {
            applyBounce(for: axis)
            let layout: UICollectionViewLayout
            if axis == .vertical {
                let vertical = ReaderScrollLayout()
                vertical.extentProvider = { [weak self] index in
                    guard let self else { return 0 }
                    return (self.engine.scrollExtent(at: index) ?? 0) + self.chapterGap(for: index)
                }
                layout = vertical
            } else {
                let flow = ReaderScrollFlowLayout()
                flow.scrollDirection = axis.collectionScrollDirection
                flow.minimumLineSpacing = 0
                flow.minimumInteritemSpacing = 0
                layout = flow
            }
            collectionView.setCollectionViewLayout(layout, animated: false)
        }
        if let layout = collectionView.collectionViewLayout as? UICollectionViewFlowLayout {
            layout.scrollDirection = axis.collectionScrollDirection
            layout.invalidateLayout()
        }

        let newExtent = currentContentExtent
        let newTileExtent = currentTileExtent
        if axisChanged {
            // Only a change of writing mode turns the axis (排版方向, or entering another segment), and
            // the reader's refresh for that change reslices at the reading position. Reslicing here
            // too laid the chapter out twice, the first time at its start. Until that reset nothing is
            // shown (`awaitsAxisReset`): the old axis's chunks showed the segment being left, its
            // cover first, on the new one. The offset across the new axis was the old axis's, and a
            // deceleration still running moved it on, which pushed the next segment's text off the
            // side of the screen; setting it stops the deceleration.
            awaitsAxisReset = true
            lastObservedAxisOffset = nil
            displayedCount = 0
            collectionView.reloadData()
            setScrollOffset(
                CGPoint(x: -collectionView.adjustedContentInset.left, y: -collectionView.adjustedContentInset.top),
                source: .restore,
                detail: "axisChange"
            )
        } else if abs(newExtent - oldExtent) > 0.5 || abs(newTileExtent - oldTileExtent) > 0.5 {
            // Before the first layout pass there is nothing to lay out again, and a refresh may wait for it.
            if hasKickedOffEngine { requestReslice(at: restoreChapter) }
        } else if !awaitsAxisReset {
            displayedCount = engine.chunks.count
            collectionView.reloadData()
            reconcileInlineLiveViews()
        }
    }

    func updateBackgroundColor(_ color: UIColor) {
        view.backgroundColor = color
        collectionView.backgroundColor = color
        let isTransparent = color.cgColor.alpha < 0.999
        view.isOpaque = !isTransparent
        collectionView.isOpaque = !isTransparent
    }

    func setTextAnnotations(_ annotations: [CoreTextTextAnnotation]) {
        textAnnotations = annotations
        for cell in collectionView.visibleCells.compactMap({ $0 as? BrowserScrollTileCell }) {
            cell.applyAnnotations(annotations)
        }
    }

    func setPlaybackHighlight(_ highlight: ReaderPlaybackHighlight?) {
        let changed = highlight != playbackHighlight
        playbackHighlight = highlight
        for cell in collectionView.visibleCells.compactMap({ $0 as? BrowserScrollTileCell }) {
            cell.applyPlaybackHighlight(playbackHighlight)
        }
        if changed, highlight != nil {
            // Defer one runloop so cells finish recomputing their highlight rects.
            DispatchQueue.main.async { [weak self] in self?.autoScrollToPlaybackHighlightIfNeeded() }
        }
    }

    /// Auto page-turn for scroll mode: keep the sentence TTS is speaking on screen.
    /// Only nudges when the highlight has drifted into the lower part of the viewport,
    /// and only when it's already on screen — if the user has scrolled away to browse,
    /// the highlight isn't visible so nothing is yanked.
    private func autoScrollToPlaybackHighlightIfNeeded() {
        guard scrollAxis == .vertical,
              collectionView.window != nil,
              !isAutoScrollingPlayback
        else { return }

        guard let rect = collectionView.visibleCells.lazy
            .compactMap({ ($0 as? BrowserScrollTileCell)?.playbackHighlightBounds(in: self.collectionView) }).first
        else { return }

        let topInset = collectionView.adjustedContentInset.top
        let viewportTop = collectionView.contentOffset.y + topInset
        let viewportHeight = collectionView.bounds.height - topInset - collectionView.adjustedContentInset.bottom
        guard viewportHeight > 0 else { return }

        // Nudge only once the spoken line passes ~72% down the screen, then place it
        // ~30% from the top so there's read-ahead context below it.
        let triggerY = viewportTop + viewportHeight * 0.72
        guard rect.maxY > triggerY else { return }

        let desiredOffset = rect.minY - topInset - viewportHeight * 0.3
        let clamped = clampedScrollOffset(CGPoint(x: collectionView.contentOffset.x, y: desiredOffset))
        // Only ever nudge forward: if the clamp pulls the target back to where we already are (or
        // above it), the highlight is close enough and moving would fight the reader.
        guard clamped.y > collectionView.contentOffset.y + 1 else { return }

        isAutoScrollingPlayback = true
        setScrollOffset(clamped, source: .ttsFollow, animated: true)
    }

    func requestReslice(at chapter: Int, charOffset: Int = 0) {
        // A command goes where it says, never to the end a crossing on its way was opening.
        pendingSegmentEnd = nil
        segmentCrossStart = nil
        requestReslice(at: chapter, charOffset: charOffset, completion: nil)
    }

    private func requestReslice(
        at chapter: Int,
        charOffset: Int = 0,
        completion: ((Bool) -> Void)?
    ) {
        requestReslice(to: CoreTextReadingPosition(spineIndex: chapter, charOffset: charOffset), completion: completion)
    }

    /// Keeps the whole position, including a place inside a translation (整章翻譯).
    private func requestReslice(
        to position: CoreTextReadingPosition,
        completion: ((Bool) -> Void)?
    ) {
        let chapter = position.spineIndex
        let extent = currentContentExtent
        let viewportExtent = currentViewportExtent
        guard extent > 0 else { return }
        guard hasKickedOffEngine else {
            // SwiftUI updates the host before laying it out: the view still has the screen's size,
            // which is not its own in Split View or Stage Manager.
            resliceBeforeLayout = (position, completion)
            return
        }
        resliceTask?.cancel()
        // Not `completion` yet: until the relayout is done, the reader is placed on the chapters the
        // engine still holds (the first layout pass, a chapter arriving), which would report it.
        pendingVisibleRefreshCompletion = nil
        resliceTask = Task { [weak self] in
            guard let self = self else { return }
            self.hasAppliedReadingPosition = false
            self.setReadingPosition(position, .reslice)
            let succeeded = await self.engine.reslice(
                restoreAt: chapter,
                contentWidth: extent,
                viewportExtent: viewportExtent
            )
            guard !Task.isCancelled else { return }
            guard succeeded else {
                completion?(false)
                self.resliceTask = nil
                return
            }
            self.pendingVisibleRefreshCompletion = completion
            self.applyReadingPositionIfPossible(force: true, cause: .refresh)
            self.resliceTask = nil
        }
    }

    func applyVisibleRefresh(
        _ commit: ReaderVisibleRefreshCommit,
        completion: @escaping (UInt64, ReaderVisibleRefreshOutcome) -> Void
    ) {
        guard commit.mode == .scroll,
              commit.transactionID != lastAppliedRefreshTransactionID
        else { return }
        guard currentContentExtent > 0 else {
            completion(
                commit.transactionID,
                .failed(.scrollViewportUnavailable)
            )
            return
        }

        requestReslice(to: commit.position) { [weak self] succeeded in
            guard let self else { return }
            guard succeeded else {
                completion(
                    commit.transactionID,
                    .failed(.scrollLayoutUnavailable(commit.position.spineIndex))
                )
                return
            }
            self.lastAppliedRefreshTransactionID = commit.transactionID
            completion(commit.transactionID, .applied)
        }
    }

    private var contentInset: UIEdgeInsets {
        switch scrollAxis {
        case .vertical:
            // Only the 上下邊距. The header/footer bands are gone from the frame,
            // not padded around inside it — padding does not clip, and text that
            // scrolled into a padded region drew straight over the bars.
            return UIEdgeInsets(
                top: barInsets.topMargin,
                left: 0,
                bottom: barInsets.bottomMargin,
                right: 0
            )
        case .horizontalRTL:
            // UIKit draws a right-to-left collection view mirrored (`readingEdge`), so its own
            // left inset lands on the screen's right, where the first column stands.
            return UIEdgeInsets(top: 0, left: sideInsets.right, bottom: 0, right: sideInsets.left)
        }
    }

    private var currentContentExtent: CGFloat {
        switch scrollAxis {
        case .vertical:
            return max(0, view.bounds.width - sideInsets.left - sideInsets.right)
        case .horizontalRTL:
            return max(0, view.bounds.height - verticalInset - bottomMargin)
        }
    }

    /// The other size the engine lays a chapter out by: in vertical writing its tiles are one
    /// screen wide (`ReaderScrollEngine.loadChapter`), so a new width lays it out again.
    private var currentTileExtent: CGFloat {
        scrollAxis == .horizontalRTL ? currentViewportExtent : 0
    }

    /// What one "page" is worth in 捲動 mode: the visible band between the bars,
    /// which is what the reader actually sees move.
    var autoScrollViewportHeight: CGFloat {
        collectionView.bounds.height
    }

    /// 自動閱讀 in 捲動 mode: legado's `ContentTextView.scroll(-scrollOffset)`.
    ///
    /// Goes through `setScrollOffset` like everything else — six call sites once
    /// wrote `contentOffset` with their own clamping and two of them disagreed,
    /// which is how a restore could land 16pt off.
    ///
    /// Frames are accumulated, not applied one by one. At 80–120 s/頁 a frame asks for
    /// 0.07–0.17pt, less than half a pixel, and the scroll view places its offset on whole
    /// pixels, so a single frame moves nothing. Reading "this frame did not move" as "the
    /// content ended" quit the mode on its first frame at every slow speed (FB-159).
    ///
    /// - Returns: false once the offset has reached the end of the scrollable range — the
    ///   book's or the segment's — which ends the mode the way legado's `fillPage` returning
    ///   false does. How far a frame moved never decides it.
    @discardableResult
    func autoScroll(by points: CGFloat) -> Bool {
        guard scrollAxis == .vertical, points > 0, points.isFinite else { return true }
        let before = collectionView.contentOffset
        autoScrollRemainder += points
        setScrollOffset(
            CGPoint(x: before.x, y: before.y + max(0, autoScrollRemainder)),
            source: .autoRead,
            animated: false
        )
        let after = collectionView.contentOffset.y
        // What was actually applied. The scroll view rounds to the nearest pixel, so this can
        // overshoot the request; the remainder then goes negative and the next frames repay it
        // — dropping that debt ran 600 slow frames 68% fast.
        autoScrollRemainder -= after - before.y
        // Same tolerance as `crossSegmentIfAtEdge`'s notion of "at the edge".
        return after < scrollableAxisRange.upperBound - 0.5
    }

    /// Assigned before the view loads; `viewDidLoad` builds the constraints from it.
    func setInitialBarInsets(_ insets: ReaderScrollBarInsets) {
        guard !isViewLoaded else {
            applyBarInsets(insets)
            collectionView.contentInset = contentInset
            return
        }
        barInsets = insets
    }

    /// Moves the two bands in or out of the collection view's frame.
    ///
    /// A frame change here alters the visible height, so the layout has to be
    /// invalidated: cells are sized against `collectionView.bounds`.
    private func applyBarInsets(_ newValue: ReaderScrollBarInsets) {
        guard newValue != barInsets else { return }
        barInsets = newValue
        collectionTopConstraint?.constant = newValue.topBand
        collectionBottomConstraint?.constant = newValue.bottomBand
        collectionView.collectionViewLayout.invalidateLayout()
        view.setNeedsLayout()
    }

    /// One screen along the scroll axis: what the engine lays a chapter out against.
    private var currentViewportExtent: CGFloat {
        switch scrollAxis {
        case .vertical:
            return view.bounds.height
        case .horizontalRTL:
            return view.bounds.width
        }
    }

    private func kickoffEngineIfNeeded() {
        guard !hasKickedOffEngine else { return }
        let extent = currentContentExtent
        let viewportExtent = currentViewportExtent
        guard extent > 0 else { return }
        hasKickedOffEngine = true
        if let first = resliceBeforeLayout {
            resliceBeforeLayout = nil
            requestReslice(to: first.position, completion: first.completion)
            return
        }
        Task { [weak self] in
            guard let self = self else { return }
            await self.engine.start(
                initialChapter: self.pendingInitialChapter,
                contentWidth: extent,
                viewportExtent: viewportExtent
            )
        }
    }

    private func bindEngine() {
        // The engine publishes these events on MainActor after committing both
        // chunks and chapterRanges. Commit the collection outline in the same
        // transaction: RunLoop.main's Combine scheduler waits for default mode
        // during a drag, leaving displayedCount stale and suspending viewport
        // layout until the finger lifts (Fixed Viewport.trace: 25.936–32.073s).
        engine.events
            .sink { [weak self] event in
                self?.handle(event: event)
            }
            .store(in: &cancellables)
        engine.onViewportSnapshot = { [weak self] spine, install in
            guard let self else { install(); return }
            viewportSnapshotArrived(spine: spine, install: install)
        }

        engine.$textAnnotations
            .receive(on: RunLoop.main)
            .sink { [weak self] annotations in self?.setTextAnnotations(annotations) }
            .store(in: &cancellables)

        displayedCount = engine.chunks.count
        if !engine.chunks.isEmpty {
            collectionView.reloadData()
        }
    }

    /// The selected range counts characters of one chapter's text. Once that chapter is gone, or
    /// laid out again with other text (整章翻譯), the range means nothing.
    private func dropSelectionOfReplacedText() {
        guard textSelection.selection.hasSelection,
              engine.browserChapter(at: textSelection.spineIndex)?.document.sourceText != textSelection.sourceText
        else { return }
        textSelection.invalidate()
    }

    private func handle(event: ReaderScrollEngine.Event) {
        dropSelectionOfReplacedText()
        switch event {
        case .reset(let restorePosition):
            fragmentHost.reset()
            posTrace(
                "event.reset",
                "restore=\(restorePosition.map { "(ch\($0.spineIndex),off\($0.charOffset))" } ?? "nil") "
                    + "held=\(readingPosition.map { "(ch\($0.spineIndex),off\($0.charOffset))" } ?? "nil")"
            )
            // A reset with no position is no longer destructive. The engine used to be the only
            // thing that knew where the reader was, so `restore=nil` — which is what every reslice
            // outside this controller sends — meant the position was simply gone and whatever
            // offset survived the rebuild was an accident. The controller now holds it, so an
            // engine reset can only ever *override* it, never erase it.
            if let restorePosition {
                setReadingPosition(restorePosition, .engineReset)
            }
            hasAppliedReadingPosition = false
            awaitsAxisReset = false
            displayedCount = engine.chunks.count
            collectionView.reloadData()
            applyReadingPositionIfPossible(force: true, cause: .reload)
        case .chunksInserted(let range, _):
            applyChunkInsertion(range)
        }

        reconcileInlineLiveViews()
    }

    /// Commit new items and the live anchor correction together, for both paint
    /// backends. Only an initial/unresolved viewport uses the saved restore target.
    private func applyChunkInsertion(_ range: Range<Int>) {
        guard !awaitsAxisReset else {
            posTrace("insert", "range=\(range.lowerBound)..<\(range.upperBound) held for the axis change's reset")
            return
        }
        if hasAppliedReadingPosition, scrollAxis == .vertical,
           let anchor = visibleVerticalAnchor() {
            if let target = readingPosition,
               displayedViewportIDs.contains(where: { $0.spine == target.spineIndex && $0.content.isPlaceholder }),
               (!collectionView.isTracking && !collectionView.isDecelerating) || placeInsideArrives(target) {
                // The reader's chapter stood on its 載入中 placeholder, which holds none of the
                // chapter's places. Kept by the anchor, the chapter arriving left the reader at
                // its top, and a neighbour arriving first put the neighbour on screen instead.
                // The reading position still says where the reader asked to be (a saved place
                // or a bookmark in a chapter not downloaded yet): put them there.
                isResolvingViewport = true
                commitViewportGeometry(cause: "placeholderReplaced")
                isResolvingViewport = false
                applyReadingPositionIfPossible(force: true, cause: .chunkInsertion)
                resolveVisibleViewport()
                return
            }
            if restsBelowAnotherChapter() {
                isResolvingViewport = true
                commitViewportGeometry(cause: "restingBelow")
                isResolvingViewport = false
                applyReadingPositionIfPossible(force: true, cause: .chunkInsertion)
                resolveVisibleViewport()
                return
            }
            // A chapter arriving while the finger is moving must preserve the
            // live cell's source position, not the last scroll-end checkpoint.
            // Read the old cell itself: engine indices already include the insertion.
            // The anchor's chapter keeps its committed snapshot; a region it
            // still lacks is requested below and arrives as its own transaction.
            isResolvingViewport = true
            commitViewportGeometry(anchor: anchor, cause: "chapterInsertion")
            isResolvingViewport = false
            resolveVisibleViewport()
            return
        }
        let total = engine.chunks.count
        let actualOld = displayedCount
        let expectedOld = max(0, total - range.count)
        posTrace(
            "insert",
            "range=\(range.lowerBound)..<\(range.upperBound) actualOld=\(actualOld) "
                + "expectedOld=\(expectedOld) applied=\(hasAppliedReadingPosition)"
        )

        // Count desync: concurrent chapter loads leave `displayedCount` out of step with
        // `engine.chunks`, so an incremental `insertItems(at:)` would raise. A full reload is
        // correct here precisely because the position no longer rides on the offset.
        if actualOld == expectedOld, actualOld > 0, collectionView.window != nil {
            // Never animated, as in `commitViewportGeometry`: a row that moves for one inserted
            // before it slid through it, one chapter's title drawn over the other's (FB-399), and
            // the reader was put back only once the animation ended.
            UIView.performWithoutAnimation {
                collectionView.performBatchUpdates {
                    self.displayedCount = total
                    self.collectionView.insertItems(
                        at: range.map { IndexPath(item: $0, section: 0) }
                    )
                }
                collectionView.layoutIfNeeded()
            }
            applyReadingPositionIfPossible(force: true, cause: .chunkInsertion)
            return
        }

        displayedCount = total
        collectionView.reloadData()
        collectionView.layoutIfNeeded()
        applyReadingPositionIfPossible(force: true, cause: .chunkInsertion)
    }

    /// The text of the chapter whose placeholder the reader stands on is here, and the place they
    /// asked for is inside it. They go there under a moving finger too: the placeholder's top,
    /// kept as the anchor of what is on screen, is the chapter's start, which the end of the
    /// gesture then saved over that place.
    private func placeInsideArrives(_ target: CoreTextReadingPosition) -> Bool {
        target.charOffset > 0 && engine.placeholder(ofChapter: target.spineIndex) == nil
            && placeholderCellAtReader()?.placeholder?.chapterIndex == target.spineIndex
    }

    /// The reader is where the last restore put them, and another chapter is at the top of the page:
    /// the text asked for is the book's last few lines, which cannot scroll up to it. Kept by what
    /// is at the top, the chapter before arriving took the reader to its start and their own text
    /// off the screen. Read off the cells, as in `placeholderCellAtReader`.
    private func restsBelowAnotherChapter() -> Bool {
        guard let target = readingPosition, let resting = restingOffsetY,
              abs(collectionView.contentOffset.y - resting) <= 1,
              engine.browserChapter(at: target.spineIndex) != nil else { return false }
        let edge = visibleAnchorPoint
        guard let top = collectionView.visibleCells.first(where: { $0.frame.contains(edge) }) else { return false }
        let chapter = (top as? ScrollChapterPlaceholderCell)?.placeholder?.chapterIndex
            ?? (top as? BrowserScrollTileCell)?.currentTile?.chapter.spineIndex
        return chapter.map { $0 != target.spineIndex } ?? false
    }

    /// Puts `readingPosition` back on screen.
    ///
    /// Called after **every** structural change — initial layout, chapter insertion, reset,
    /// reload. That is the whole model: rather than working out how far the content moved and
    /// compensating, the reader is simply put where it belongs again. The answer does not depend
    /// on what changed, or on the order changes arrived in, so overlapping chapter loads cannot
    /// produce a wrong result the way overlapping compensations did.
    ///
    /// - Parameter force: re-apply even if the position is already on screen. Structural changes
    ///   pass `true`; idle layout passes pass `false` so the user's own scrolling is left alone.
    @discardableResult
    private func applyReadingPositionIfPossible(
        force: Bool = false,
        cause: ReaderPositionSentry.ScrollGeometryCause = .unspecified
    ) -> Bool {
        guard !isResolvingViewport, force || !hasAppliedReadingPosition else { return false }
        guard let target = readingPosition else { return false }
        defer { updateFragmentSurfaces() }
        if scrollAxis == .vertical, let chapter = engine.browserChapter(at: target.spineIndex),
           chapter.isViewportDriven {
            // Laid out on the chapter's thread. Until it arrives the reader lands on
            // the estimated position; the arriving layout re-applies this target.
            let bounds = CGRect(x: 0, y: chapter.documentY(for: target.charOffset),
                                width: engine.contentWidth, height: max(1, collectionView.bounds.height))
            let laidOut = chapter.materializedBounds.contains(bounds)
                && chapter.hasLaidOutLine(showing: target.charOffset)
            restoreAwaitingLayout = laidOut ? nil : target
            engine.requestViewport(chapter: target.spineIndex, bounds: bounds, anchorOffset: target.charOffset)
        }
        let targetOffset = target.charOffset
        guard let row = engine.chunkIndex(
            forChapter: target.spineIndex,
            charOffset: targetOffset
        ), row < engine.chunks.count else {
            // Called from `viewDidLayoutSubviews` too, so deferring is normal early on. It matters
            // only if it keeps deferring — or if it resolves once content has *changed* under it.
            posTrace(
                "restore.deferred",
                "target=(ch\(target.spineIndex),off\(target.charOffset)) chunks=\(engine.chunks.count)"
            )
            return false
        }
        let chunk = engine.chunks[row]
        posTrace(
            "restore.resolve",
            "target=(ch\(target.spineIndex),off\(target.charOffset)) row=\(row) force=\(force) "
                + "chunkChapter=\(chunk.chapterIndex) chunkStart=\(chunk.charRange.location) "
                + "withinChunkChars=\(targetOffset - chunk.charRange.location)"
        )
        var expected = target
        let landsAtSegmentEnd = pendingSegmentEnd == target.spineIndex
        if landsAtSegmentEnd {
            guard scrollToContentEnd() else { return false }
            pendingSegmentEnd = nil
            // From here the reader is where the crossing put them; later insertions keep them there.
            if let landed = visibleCanonicalPosition() {
                expected = landed
                setReadingPosition(landed, .settle(readerDriven: true))
            }
        } else {
            guard scrollToRow(row, charOffset: targetOffset) else { return false }
        }
        // The whole contract of this method is that the reader ends up where they were.
        // Checking it here rather than at each caller is deliberate: every structural
        // change funnels through this one call, so a new one cannot be added without
        // being covered.
        appliedLanding = viewportDistances(fromRowHolding: expected).map { (expected, $0) }
        restingOffsetY = collectionView.contentOffset.y
        ReaderPositionSentry.shared.observeScrollGeometryChange(
            expected: expected,
            landed: visibleCanonicalPosition(),
            cause: cause
        )
        ReaderPositionSentry.shared.observeChunkOrder(
            engine.chunks.map(\.chapterIndex),
            cause: cause
        )
        hasAppliedReadingPosition = true
        showChapter(at: expected)
        if let crossing = segmentCrossStart {
            // The first position applied after a crossing is its landing, or a command that replaced it.
            segmentCrossStart = nil
            if crossing.spine == target.spineIndex {
                SourcePerfTrace.record("scroll.segmentCross", "spine=\(crossing.spine) end=\(landsAtSegmentEnd)",
                                       since: crossing.time, thresholdMs: 0)
            }
        }
        let completion = pendingVisibleRefreshCompletion
        pendingVisibleRefreshCompletion = nil
        completion?(true)
        if landsAtSegmentEnd { commitProgress(readerDriven: true, reason: "segmentEnd") }
        return true
    }

    /// A backward crossing opens the previous segment's last chapter at its end: its last line, or in
    /// vertical writing its last column, at the trailing edge. The reslice that opens it lays out that
    /// chapter alone, so its end is the content's.
    private func scrollToContentEnd() -> Bool {
        guard !isApplyingReadingPosition,
              collectionView.window != nil,
              collectionView.bounds.width > 0,
              collectionView.bounds.height > 0
        else { return false }
        isApplyingReadingPosition = true
        defer { isApplyingReadingPosition = false }
        collectionView.layoutIfNeeded()
        let end = scrollableAxisRange.upperBound
        setScrollOffset(
            scrollAxis == .vertical
                ? CGPoint(x: collectionView.contentOffset.x, y: end)
                : CGPoint(x: end, y: collectionView.contentOffset.y),
            source: .restore,
            detail: "segmentEnd"
        )
        // The landing is read back from the cells at the end. Until a layout pass puts them there
        // none is, the position stayed the chapter's start, and the refresh's own apply and the next
        // chapter's insertion took the reader back to it (simulator, 2026-11-02).
        collectionView.layoutIfNeeded()
        return true
    }

    /// Puts `charOffset` — not the chunk that contains it — at the viewport's leading edge: its top,
    /// or in vertical writing its right margin.
    ///
    /// This is where "switching from paged to scroll runs away" came from. The handover position is
    /// character-granular, but the restore was `scrollToItem(at: .top)`, which can only express
    /// *rows*: it pinned the chunk's upper edge to the viewport top and silently discarded
    /// `charOffset - chunk.charRange.location`. Rows were up to 2000pt tall against a viewport
    /// nearer 800pt, so the discard was worth up to roughly two and a half screens. The quantity was already being
    /// logged, as `restore.resolve`'s `lostWithinChunk`.
    @discardableResult
    private func scrollToRow(_ row: Int, charOffset: Int) -> Bool {
        // Re-entrancy guard, not a delay. Writing `contentOffset` can provoke another layout pass,
        // and this is called from `viewDidLayoutSubviews`; the old code sidestepped that with a
        // `DispatchQueue.main.async` hop, which also decoupled the write from the change that
        // caused it. Refusing re-entry is the same protection without the timing dependency.
        guard !isApplyingReadingPosition else { return false }
        guard collectionView.window != nil,
              collectionView.bounds.width > 0,
              collectionView.bounds.height > 0,
              collectionView.numberOfItems(inSection: 0) > row
        else {
            posTrace("restore.blocked", "row=\(row) bounds=\(collectionView.bounds.size)")
            return false
        }
        isApplyingReadingPosition = true
        defer { isApplyingReadingPosition = false }

        let path = IndexPath(item: row, section: 0)
        collectionView.layoutIfNeeded()

        // The frame we are aiming at, and what the offset actually became. If `targetFrame`
        // disagrees with the item's real position the geometry is wrong; if it agrees but the
        // final offset does not follow it, something moved us after the fact.
        let targetFrame = collectionView.layoutAttributesForItem(at: path)?.frame

        guard let frame = targetFrame, row < engine.chunks.count else {
            collectionView.scrollToItem(
                at: path,
                at: scrollAxis.initialScrollPosition,
                animated: false
            )
            posTrace(
                "offset.restore",
                "row=\(row) viaScrollToItem=yes axis=\(scrollAxis) "
                    + "targetFrame=\(targetFrame.map { "\($0)" } ?? "nil")"
            )
            return true
        }
        let chunk = engine.chunks[row]

        if scrollAxis == .horizontalRTL {
            // The column holding `charOffset` goes to the right margin. A chunk's text starts at
            // its right edge on screen, past the gap that stands before a chapter's first chunk,
            // and the column stands `withinChunk` left of that. Both edges are taken on screen and
            // converted, like `readingEdge`: `scrollToItem(at: .right)` aimed at the collection's
            // own right, which is the screen's left, and opened a chapter at 0% on its last
            // columns; and with no `withinChunk`, a book left mid-chapter reopened on its chunk's
            // first column, the footer still reading where the reader had been (2026-10-15).
            let withinChunk = chunk.rightOffset(forCharacterIndex: charOffset) ?? 0
            let onScreen = collectionView.convert(frame, to: collectionView.superview)
            let column = collectionView.convert(
                CGPoint(x: onScreen.maxX - chapterGap(for: row) - withinChunk, y: onScreen.midY),
                from: collectionView.superview
            )
            setScrollOffset(
                CGPoint(
                    x: collectionView.contentOffset.x + column.x - readingEdge(inset: 0).x,
                    y: collectionView.contentOffset.y
                ),
                source: .restore,
                detail: "row=\(row) off=\(charOffset) chunkStart=\(chunk.charRange.location) "
                    + "withinChunk=\(String(format: "%.1f", withinChunk)) "
                    + "frameX=\(String(format: "%.1f", frame.minX))"
            )
            return true
        }

        // `nil` from `topOffset` is an answer, not a failure: an image-only chunk, or an offset
        // sitting on the chunk's first character, both belong at the chunk's own top edge.
        //
        // The landed offset can differ from the one computed here by up to half a device pixel —
        // `contentOffset` is quantised, measured at 1/6pt on a 3x screen. That is the resolution
        // of the API, not slack in the arithmetic, which `ScrollOffsetEquivalenceTests` pins
        // separately and exactly.
        let withinChunk = chunk.topOffset(forCharacterIndex: charOffset) ?? 0
        setScrollOffset(
            CGPoint(
                x: collectionView.contentOffset.x,
                y: frame.minY + chapterGap(for: row) + withinChunk - collectionView.adjustedContentInset.top
            ),
            source: .restore,
            detail: "row=\(row) off=\(charOffset) chunkStart=\(chunk.charRange.location) "
                + "withinChunk=\(String(format: "%.1f", withinChunk)) "
                + "frameY=\(String(format: "%.1f", frame.minY))"
        )
        return true
    }

    /// A tap the tile under it did not take (a link, a picture, a note: `BrowserScrollTileCell.ownsTap`).
    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        onTap?()
    }

    private func presentEPUBMedia(_ media: EPUBMediaAttachment) {
        present(EPUBMediaPlayerView.sheet(for: media), animated: true)
    }

    func handleMediaTap(_ media: EPUBMediaAttachment) {
        if let content = InlineLiveContent(media: media) {
            startInline(content)
        } else {
            presentEPUBMedia(media)
        }
    }

    private func startInline(_ content: InlineLiveContent) {
        guard let visible = visibleLiveAttachments().first(where: { $0.content.key == content.key }) else {
            if case InlineLiveContent.video(let media) = content { presentEPUBMedia(media) }
            return
        }
        liveViews.start(content, frame: visible.frame)
    }

    private func reconcileInlineLiveViews() {
        liveViews.reconcile(visibleLiveAttachments())
    }

    private func visibleLiveAttachments() -> [(content: InlineLiveContent, frame: CGRect)] {
        let browserCards = collectionView.visibleCells.compactMap { $0 as? BrowserScrollTileCell }
            .flatMap { cell -> [(content: InlineLiveContent, frame: CGRect)] in
                guard let tile = cell.currentTile else { return [] }
                return cell.interactiveView.displayList.items.compactMap { item -> (content: InlineLiveContent, frame: CGRect)? in
                    guard case .image(let image) = item, let media = tile.chapter.mediaAttachments[image.nodeID],
                          let content = InlineLiveContent(media: media) else { return nil }
                    let frame = cell.interactiveView.convert(image.rect.rawValue, to: view)
                    guard frame.intersects(view.bounds.insetBy(dx: -32, dy: -32)) else { return nil }
                    return (content: content, frame: frame)
                }
            }
        return browserCards
    }

    private func visibleProgressRow() -> Int {
        guard let row = visibleProgressIndexPath()?.item, row < engine.chunks.count else { return 0 }
        return row
    }

    private func visibleProgressChapter() -> Int {
        let chunks = engine.chunks
        guard !chunks.isEmpty else { return pendingInitialChapter }
        let row = visibleProgressRow()
        return chunks.indices.contains(row) ? chunks[row].chapterIndex : (chunks.first?.chapterIndex ?? 0)
    }

    /// **The one definition of "where the reader is": the character under the viewport's leading
    /// edge.**
    ///
    /// Three definitions used to coexist, and no clamp or compensation can reconcile them. Chapter
    /// tracking and insert anchoring read the leading edge (here). The position that actually gets
    /// *saved*, `visibleCanonicalPosition`, read `bounds.midY` — the centre. The restore put its
    /// target back at the leading edge. Paged mode's position is the page's first character, so it
    /// is a leading edge too. Saving the centre and restoring the top cannot round-trip: every
    /// paged↔scroll switch moved the reader by half a viewport, on top of the chunk-granularity
    /// loss that `scrollToInitialRow` documents.
    private var visibleAnchorPoint: CGPoint {
        switch scrollAxis {
        case .vertical:
            let visibleY = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
            return CGPoint(x: collectionView.bounds.midX, y: max(0, visibleY))
        case .horizontalRTL:
            // Vertical writing flows right to left, so the leading edge is the right margin *on
            // screen*. It is placed there and converted (`readingEdge`); reading it off the
            // collection's own right inset put the anchor on the screen's left margin instead.
            let edge = readingEdge(inset: 1)
            return CGPoint(x: max(0, edge.x), y: collectionView.bounds.midY)
        }
    }

    /// The right margin of the screen, `inset` points into the text, in the collection view's
    /// coordinates: where vertical writing starts.
    ///
    /// Never computed from the collection's own x. UIKit draws a right-to-left collection view
    /// mirrored, and each cell mirrored back, so its x runs leftwards on screen: its *right* inset
    /// is the screen's left margin. Measured on iOS 17.5, 26.5 and 27 (2026-10-15), where the code
    /// that assumed otherwise opened a chapter at 0% on its last columns and saved the column at
    /// the left of the screen as the reading position. A point placed on screen and converted is
    /// right whichever way UIKit draws it.
    private func readingEdge(inset: CGFloat) -> CGPoint {
        let frame = collectionView.frame
        return collectionView.convert(
            CGPoint(x: frame.maxX - sideInsets.right - inset, y: frame.midY),
            from: collectionView.superview
        )
    }

    private func visibleProgressIndexPath() -> IndexPath? {
        guard !engine.chunks.isEmpty else { return nil }
        return collectionView.indexPathForItem(at: visibleAnchorPoint)
    }

    // MARK: - Scroll offset: the single writer

    /// Who is moving the reader. Appears in `⟲ scrollpos`, so a wrong position can be attributed
    /// to one writer instead of guessed at.
    ///
    /// Down to two. `insertCompensation`, `reload` and `reloadFallback` are gone with the
    /// compensation model: every structural change now ends in `restore`, because the reader is
    /// put back at their reading position rather than nudged by however much the content moved.
    private enum ScrollOffsetSource: String {
        case restore
        case ttsFollow
        /// 自動閱讀's continuous scroll. Sixty writes a second, so it is the one
        /// source that does not trace — see `setScrollOffset`.
        case autoRead
        /// The text moving under a selection handle held at an end of the page: every frame too.
        case selectionDrag
    }

    /// **The only place `contentOffset` is written.**
    ///
    /// Six call sites used to set it independently, each with its own clamping — and two of those
    /// clamps disagreed, which is how a restore could land 16pt below the true top. Funnelling
    /// them here is the first step of making the reading position, not the scroll offset, the
    /// thing that decides where the reader is: a single writer is what later lets that position
    /// be re-applied instead of compensated for.
    private func setScrollOffset(
        _ proposed: CGPoint,
        source: ScrollOffsetSource,
        animated: Bool = false,
        detail: String = ""
    ) {
        let clamped = clampedScrollOffset(proposed)
        let before = collectionView.contentOffset
        // 自動閱讀's sub-pixel remainder belongs to the offset it was accumulated on; anything
        // else moving the reader (restore, TTS follow, layout) starts it over.
        if source != .autoRead { autoScrollRemainder = 0 }
        if animated {
            UIView.animate(
                withDuration: 0.35,
                delay: 0,
                options: [.curveEaseInOut, .allowUserInteraction],
                animations: { self.collectionView.contentOffset = clamped },
                completion: { [weak self] _ in self?.didFinishAnimatedScroll(source: source) }
            )
        } else {
            collectionView.setContentOffset(clamped, animated: false)
        }
        // A per-frame source would fill the log with sixty identical lines a
        // second and drown the traces that exist to explain position bugs.
        guard source != .autoRead, source != .selectionDrag else { return }
        posTrace(
            "offset.\(source.rawValue)",
            "from=\(String(format: "%.1f", scrollAxis == .vertical ? before.y : before.x)) "
                + "proposed=\(String(format: "%.1f", scrollAxis == .vertical ? proposed.y : proposed.x)) "
                + "applied=\(String(format: "%.1f", scrollAxis == .vertical ? clamped.y : clamped.x)) "
                + "clamped=\(clamped != proposed) animated=\(animated) \(detail)"
        )
    }

    /// Keeps the offset inside the scrollable range.
    ///
    /// Vertical uses the content-inset-aware bounds. The reader's natural resting offset at the
    /// top of the content is `-contentInset.top`, not zero: `reloadPreservingVisiblePosition`
    /// used to clamp to zero and so pushed the reader 16pt down from the top whenever a restore
    /// proposed anything negative — visible in device logs as `proposedY=-167.7 → 0.0`.
    ///
    /// Horizontal RTL has the range of any horizontal scroll view, measured rather than reasoned
    /// (2026-10-15): UIKit mirrors a right-to-left collection view on screen but leaves its
    /// offsets alone, so a chapter opens at `-contentInset.left`. The range that stood here,
    /// `-(content - width)...0`, assumed negative offsets; nothing horizontal came through this
    /// writer until the vertical-writing restore did, which it would have pinned to 0.
    private func clampedScrollOffset(_ proposed: CGPoint) -> CGPoint {
        let range = scrollableAxisRange
        switch scrollAxis {
        case .vertical:
            return CGPoint(x: proposed.x, y: min(max(range.lowerBound, proposed.y), range.upperBound))
        case .horizontalRTL:
            return CGPoint(x: min(max(range.lowerBound, proposed.x), range.upperBound), y: proposed.y)
        }
    }

    /// The offsets on the scroll axis between the content's start and its end. They grow toward the
    /// end on both axes: UIKit mirrors a right-to-left collection view on screen and leaves its offsets
    /// alone.
    private var scrollableAxisRange: ClosedRange<CGFloat> {
        switch scrollAxis {
        case .vertical:
            let minY = -collectionView.adjustedContentInset.top
            return minY...max(
                minY,
                collectionView.contentSize.height - collectionView.bounds.height
                    + collectionView.adjustedContentInset.bottom
            )
        case .horizontalRTL:
            let minX = -collectionView.adjustedContentInset.left
            return minX...max(
                minX,
                collectionView.contentSize.width - collectionView.bounds.width
                    + collectionView.adjustedContentInset.right
            )
        }
    }

    private func didFinishAnimatedScroll(source: ScrollOffsetSource) {
        guard source == .ttsFollow else { return }
        isAutoScrollingPlayback = false
        // Narration moved the reader, not their finger — and narration declares itself as
        // an intent, so this is accounted for without claiming the reader did it.
        commitProgress(readerDriven: false, reason: "programmatic")
    }

    // MARK: - Selecting past the screen

    /// How close to an end of the page a held handle starts the text moving.
    private static let selectionScrollZone: CGFloat = 60

    private func selectionHandleMoved(to point: CGPoint?) {
        selectionDragPoint = point.map { collectionView.convert($0, to: view) }
        if selectionDragPoint != nil, selectionScrollSpeed != 0 {
            guard selectionScrollLink == nil else { return }
            // The reader now decides the position, as when a drag begins.
            restoreAwaitingLayout = nil
            hasScrolledForSelection = true
            let link = CADisplayLink(target: self, selector: #selector(selectionScrollTick(_:)))
            link.add(to: .main, forMode: .common)
            selectionScrollLink = link
        } else {
            stopSelectionScroll()
            if point == nil, hasScrolledForSelection {
                hasScrolledForSelection = false
                commitProgress(readerDriven: true, reason: "selectionDrag")
            }
        }
    }

    /// Stops the text without saving the place: a selection can go away in the middle of an engine
    /// event (`dropSelectionOfReplacedText`), when the engine's rows are not yet the ones on
    /// screen. The finger lifting saves it.
    private func stopSelectionScroll() {
        selectionDragPoint = nil
        selectionScrollLink?.invalidate()
        selectionScrollLink = nil
    }

    @objc private func selectionScrollTick(_ link: CADisplayLink) {
        scrollForSelection(seconds: link.targetTimestamp - link.timestamp)
    }

    /// One frame of it: move the text, then select up to what is now under the finger.
    func scrollForSelection(seconds: TimeInterval) {
        guard let point = selectionDragPoint else { return }
        let distance = selectionScrollSpeed * seconds
        guard distance != 0 else { return }
        let offset = collectionView.contentOffset
        // Offsets grow toward the content's end on both axes (`scrollableAxisRange`).
        setScrollOffset(scrollAxis == .vertical ? CGPoint(x: offset.x, y: offset.y + distance)
                                                : CGPoint(x: offset.x + distance, y: offset.y), source: .selectionDrag)
        collectionView.layoutIfNeeded()
        textSelection.moveHandle(to: collectionView.convert(point, from: view))
    }

    /// Points per second toward the content's end (negative toward its start), faster the nearer
    /// the finger is to the edge; 0 away from the edges, and once the selected chapter's own end is
    /// on screen, since a selection stays in its chapter.
    private var selectionScrollSpeed: CGFloat {
        guard let point = selectionDragPoint, let rows = engine.chapterRanges[textSelection.spineIndex],
              let first = rows.first, let last = rows.last else { return 0 }
        let page = collectionView.frame
        // Vertical writing reads right to left: its end is the left edge.
        let toEnd = scrollAxis == .vertical ? page.maxY - point.y : point.x - page.minX
        let toStart = scrollAxis == .vertical ? point.y - page.minY : page.maxX - point.x
        let depth: CGFloat, row: Int
        if toEnd < Self.selectionScrollZone { (depth, row) = (Self.selectionScrollZone - toEnd, last) }
        else if toStart < Self.selectionScrollZone { (depth, row) = (toStart - Self.selectionScrollZone, first) }
        else { return 0 }
        if let cell = collectionView.cellForItem(at: IndexPath(item: row, section: 0)) {
            let tile = cell.convert(cell.bounds, to: view)
            let isWhollyShown = switch (scrollAxis, depth > 0) {
            case (.vertical, true): tile.maxY <= page.maxY
            case (.vertical, false): tile.minY >= page.minY
            case (.horizontalRTL, true): tile.minX >= page.minX
            case (.horizontalRTL, false): tile.maxX <= page.maxX
            }
            if isWhollyShown { return 0 }
        }
        let share = min(1, abs(depth) / Self.selectionScrollZone)
        return (depth > 0 ? 1 : -1) * (120 + 600 * share * share)
    }

    // MARK: - Position diagnostics
    //
    // Reading position on entering scroll mode has been reported wrong from a device — both when
    // reopening a book and, intermittently, when switching from paged to scroll (switching back is
    // fine). Three attempts at reasoning from the code picked the wrong cause, so this traces the
    // actual sequence instead. Filter Console on `⟲ scrollpos`.
    //
    // Deliberately event-scoped, never per scroll tick: restore, insert, reload and the mode
    // handover are the only places the position is decided.

    private func posTrace(_ event: String, _ detail: String = "") {
        AppLogger.render("⟲ scrollpos.\(event) \(detail) \(geometrySnapshot)")
    }

    /// The numbers that distinguish "we aimed at the wrong place" from "we aimed correctly and
    /// something moved us afterwards".
    private var geometrySnapshot: String {
        let axisOffset = scrollAxis == .vertical
            ? collectionView.contentOffset.y
            : collectionView.contentOffset.x
        let axisContent = scrollAxis == .vertical
            ? collectionView.contentSize.height
            : collectionView.contentSize.width
        // `chunks` vs `fragments` must match; a gap means the geometry store lost items and every
        // index after the gap resolves to the wrong chunk.
        return String(
            format: "| chunks=%d displayed=%d fragments=%d order=%@ extent=%.1f content=%.1f offset=%.1f window=%@",
            engine.chunks.count,
            displayedCount,
            engine.geometryFragmentCount,
            "\(engine.geometryChapterOrder)",
            engine.loadedScrollExtent,
            axisContent,
            axisOffset,
            collectionView.window == nil ? "no" : "yes"
        )
    }

    /// The chapter the reader is at, while it stands on its placeholder: the row at the leading
    /// edge, as long as it covers the middle of the screen; with less of it left, the reader has
    /// gone past it. A placeholder is a screen long, so there can be no text on screen at all.
    /// Read off the cells: at an insertion the engine's rows are already the new ones.
    private func placeholderCellAtReader() -> ScrollChapterPlaceholderCell? {
        let edge = visibleAnchorPoint
        let middle = CGPoint(x: collectionView.bounds.midX, y: collectionView.bounds.midY)
        return collectionView.visibleCells.lazy.compactMap { $0 as? ScrollChapterPlaceholderCell }
            .first { $0.frame.contains(edge) && $0.frame.contains(middle) }
    }

    private func visibleVerticalAnchor() -> ViewportAnchor? {
        if let cell = placeholderCellAtReader(), let placeholder = cell.placeholder {
            return ViewportAnchor(spine: placeholder.chapterIndex, offset: 0,
                                  screenY: cell.frame.minY + cell.leadingSpacing - collectionView.contentOffset.y,
                                  isChapterTop: true)
        }
        if let painted = fragmentHost.textAnchor(in: collectionView, visible: collectionView.bounds) {
            return ViewportAnchor(spine: painted.spine, offset: painted.offset,
                                  screenY: painted.lineY - collectionView.contentOffset.y)
        }
        // A cold jump or image-only viewport may have no painted text yet.
        // Keep the existing source/estimated geometry route for that case.
        let top = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        let cells = collectionView.visibleCells.compactMap { $0 as? BrowserScrollTileCell }
            .sorted { $0.frame.minY < $1.frame.minY }
        guard let cell = cells.first(where: { $0.frame.maxY > top }), let tile = cell.currentTile,
              tile.chapter.isViewportDriven else { return nil }
        let local = cell.interactiveView.convert(CGPoint(x: 0, y: top), from: collectionView)
        let offset = tile.chapter.sourceOffset(at: tile.documentRect.minY + max(0, cell.tileLocalPoint(fromRenderingPoint: local).y))
        let point = collectionView.convert(CGPoint(x: 0, y: tile.chapter.documentY(for: offset) - cell.renderingDocumentRect.minY),
                                           from: cell.interactiveView)
        return ViewportAnchor(spine: tile.chapter.spineIndex, offset: offset, screenY: point.y - collectionView.contentOffset.y)
    }

    /// Commit only after all demanded chapters have stable geometry. Existing
    /// cells keep their interaction owner; a snapshot revision refreshes paint.
    private(set) var viewportLayoutInvalidationCount = 0
    private static let viewportSignposter = OSSignposter(
        subsystem: Bundle.main.bundleIdentifier ?? "com.zhangruilin.yuedureader",
        category: "ReaderPerformance")

    private func commitViewportGeometry(geometryChanged: Bool = true,
                                        anchor: ViewportAnchor? = nil,
                                        cause: String = "viewport") {
        let start = SourcePerfTrace.now
        var paintUpdates = 0
        let oldIDs = displayedViewportIDs
        let newIDs = viewportItemIDs()
        let outlineChanged = oldIDs != newIDs
        let oldSize = collectionView.contentSize
        let before = collectionView.contentOffset
        let wasResting = restingOffsetY.map { abs(before.y - $0) <= 1 } ?? false
        let wasDragging = collectionView.isDragging
        let wasDecelerating = collectionView.isDecelerating
        var correction: CGFloat = 0
        var anchorY: CGFloat?
        let oldCount = displayedCount
        if let layout = collectionView.collectionViewLayout as? ReaderScrollLayout {
            // Resolve the new anchor from the new extents before UIKit changes any
            // cell or offset. Never consult an old index path after chapter insertion.
            let extents = engine.chunks.indices.map {
                (engine.scrollExtent(at: $0) ?? 0) + chapterGap(for: $0)
            }
            if let anchor,
               let row = engine.chunkIndex(forChapter: anchor.spine, charOffset: anchor.offset) {
                let origin = layout.snappedOrigin(extents.prefix(row).reduce(0, +))
                let within = anchor.isChapterTop ? 0 : engine.chunks[row].anchorTop(forCharacterIndex: anchor.offset) ?? 0
                let y = origin + chapterGap(for: row) + within
                anchorY = y
                correction = y - anchor.screenY - before.y
            }
            if geometryChanged || outlineChanged || abs(correction) > 0.01 {
                let newSize = CGSize(width: collectionView.bounds.width, height: extents.reduce(0, +))
                let invalidate = {
                    self.viewportLayoutInvalidationCount += 1
                    layout.commitViewportGeometry(offsetAdjustment: CGPoint(x: 0, y: correction),
                                                  oldSize: oldSize, newSize: newSize)
                }
                UIView.performWithoutAnimation {
                    if outlineChanged {
                        let oldSet = Set(oldIDs), newSet = Set(newIDs)
                        let deletes = oldIDs.indices.filter { !newSet.contains(oldIDs[$0]) }
                            .map { IndexPath(item: $0, section: 0) }
                        let inserts = newIDs.indices.filter { !oldSet.contains(newIDs[$0]) }
                            .map { IndexPath(item: $0, section: 0) }
                        collectionView.performBatchUpdates {
                            self.displayedCount = self.engine.chunks.count
                            self.collectionView.deleteItems(at: deletes)
                            self.collectionView.insertItems(at: inserts)
                            invalidate()
                        }
                    } else {
                        invalidate()
                    }
                    collectionView.layoutIfNeeded()
                }
            }
        }
        // Whatever this commit moved the offset by, keeping the anchor in place or the
        // offset inside a resized content, is the host's doing, not the reader's: move
        // the demand's baseline with it. Read as travel, a 0.3 pt correction turned the
        // demand around and laid out a whole screen nobody asked for.
        if let last = lastViewportRequestY {
            lastViewportRequestY = last + (collectionView.contentOffset.y - before.y)
        }
        if wasResting { restingOffsetY = collectionView.contentOffset.y }
        if wasDecelerating, abs(correction) > 0.01 {
            awaitingMomentumOffset = collectionView.contentOffset.y
        }
        if let anchor, let anchorY {
            let error = anchorY - collectionView.contentOffset.y - anchor.screenY
            viewportCommitDiagnostics.record(correction: correction, screenError: error,
                wasDecelerating: wasDecelerating, isDecelerating: collectionView.isDecelerating,
                countChanged: oldCount != displayedCount, cause: cause)
            if Self.viewportSignposter.isEnabled {
                Self.viewportSignposter.emitEvent("viewport.anchorCommit",
                    "cause=\(cause) revision=\(self.engine.viewportGeometryRevision) spine=\(anchor.spine) anchor=\(anchor.offset) before=\(before.y) after=\(self.collectionView.contentOffset.y) correction=\(correction) screenError=\(error) oldTiles=\(oldCount) newTiles=\(self.displayedCount) dragBefore=\(wasDragging) dragAfter=\(self.collectionView.isDragging) decelBefore=\(wasDecelerating) decelAfter=\(self.collectionView.isDecelerating)")
            }
        }
        #if DEBUG
        onViewportDiagnostics?(viewportCommitDiagnostics)
        #endif
        for path in collectionView.indexPathsForVisibleItems {
            guard engine.chunks.indices.contains(path.item) else { continue }
            if case .placeholder(let placeholder) = engine.chunks[path.item],
               let cell = collectionView.cellForItem(at: path) as? ScrollChapterPlaceholderCell {
                // The first retained chapter gains its inter-chapter gap when its predecessor
                // arrives: its paint origin moves in the same transaction.
                cell.configure(placeholder, horizontalInset: sideInsets.left,
                               leadingSpacing: chapterGap(for: path.item), verticalInset: verticalInset)
                continue
            }
            guard case .browser(let tile) = engine.chunks[path.item],
                  let cell = collectionView.cellForItem(at: path) as? BrowserScrollTileCell else { continue }
            let previousPaintUpdates = cell.paintUpdateCount
            cell.configure(tile: tile, horizontalInset: sideInsets.left,
                           leadingSpacing: chapterGap(for: path.item), verticalInset: verticalInset,
                           bottomInset: bottomMargin,
                           rendersContentExternally: scrollAxis == .vertical && tile.chapter.isViewportDriven)
            paintUpdates += cell.paintUpdateCount - previousPaintUpdates
            cell.applyAnnotations(textAnnotations)
            cell.applyPlaybackHighlight(playbackHighlight)
        }
        SourcePerfTrace.record("browser.viewport.commit",
            "geometry=\(geometryChanged || outlineChanged) visibleRepaints=\(paintUpdates) tiles=\(displayedCount) offsetY=\(Int(collectionView.contentOffset.y))",
            since: start, thresholdMs: 0)
    }

    private func chapterOrigin(_ spine: Int) -> CGFloat? {
        guard let row = engine.chapterRanges[spine]?.first,
              let frame = collectionView.layoutAttributesForItem(at: IndexPath(item: row, section: 0))?.frame else { return nil }
        return frame.minY + chapterGap(for: row)
    }

    /// 捲動 mode has no pages, so one visible band between the bars counts as one —
    /// the same "page" 自動閱讀 advances by (`autoScrollViewportHeight`). Which of
    /// those pages of `spine` the top of the band is on, and how many the chapter
    /// spans. Estimated geometry (text not laid out yet) counts as it stands, so
    /// the total can settle while reading. Vertical axis only: nil for
    /// right-to-left vertical writing.
    func screenPagination(forChapter spine: Int) -> ChapterPagination? {
        let page = autoScrollViewportHeight
        guard scrollAxis == .vertical, page > 0 else { return nil }
        // A placeholder's length says nothing of the chapter's: it is one page, as in paged mode.
        if engine.placeholder(ofChapter: spine) != nil {
            return ChapterPagination(localPageIndex: 0, displayPageCount: 1)
        }
        guard let top = chapterOrigin(spine),
              let last = engine.chapterRanges[spine]?.last,
              let bottom = collectionView.layoutAttributesForItem(at: IndexPath(item: last, section: 0))?.frame.maxY,
              bottom > top else { return nil }
        // Half a point of slack: a chapter exactly one screen tall is one page.
        let count = max(1, Int(ceil((bottom - top - 0.5) / page)))
        let visibleTop = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        let index = min(count - 1, max(0, Int(floor((visibleTop - top + 0.5) / page))))
        return ChapterPagination(localPageIndex: index, displayPageCount: count)
    }

    /// Asks each visible viewport-driven chapter for its demand plus one screen
    /// ahead in the direction of travel. Never lays out: each chapter lays out on
    /// its own thread and its snapshot arrives as its own geometry transaction
    /// (`viewportSnapshotArrived`). Never restores the last *saved* position.
    private func resolveVisibleViewport() {
        guard scrollAxis == .vertical, !isResolvingViewport, !isApplyingReadingPosition,
              collectionView.bounds.height > 0, displayedCount == engine.chunks.count else { return }
        isResolvingViewport = true
        defer {
            updateFragmentSurfaces()
            isResolvingViewport = false
        }
        let visible = collectionView.bounds
        let movement = visible.minY - (lastViewportRequestY ?? visible.minY)
        lastViewportRequestY = visible.minY
        if movement != 0 { viewportRequestDirection = movement > 0 ? 1 : -1 }
        let attributes = collectionView.collectionViewLayout.layoutAttributesForElements(in: visible) ?? []
        // Content fragments own paint. Crossing an interaction cell boundary
        // no longer demands that cell's entire screen-sized backing store.
        let paintWindow = visible.insetBy(dx: 0, dy: -1)
        let lead = visible.height
        let demandWindow = viewportRequestDirection > 0
            ? CGRect(x: paintWindow.minX, y: paintWindow.minY, width: paintWindow.width, height: paintWindow.height + lead)
            : CGRect(x: paintWindow.minX, y: paintWindow.minY - lead, width: paintWindow.width, height: paintWindow.height + lead)
        let demandAttributes = collectionView.collectionViewLayout.layoutAttributesForElements(in: demandWindow) ?? []
        let spines = Set(demandAttributes.compactMap { attr -> Int? in
            guard engine.chunks.indices.contains(attr.indexPath.item) else { return nil }
            return engine.chunks[attr.indexPath.item].chapterIndex
        })
        let anchorY = visible.minY + collectionView.adjustedContentInset.top
        let painted = fragmentHost.textAnchor(in: collectionView, visible: visible)
        let anchorSpine = painted?.spine ?? attributes.first { $0.frame.minY <= anchorY && $0.frame.maxY > anchorY }
            .flatMap { engine.chunks.indices.contains($0.indexPath.item) ? engine.chunks[$0.indexPath.item].chapterIndex : nil }
        let chapter = anchorSpine.flatMap { engine.browserChapter(at: $0) }
        let origin = anchorSpine.flatMap { chapterOrigin($0) }
        // Keeps the text under the viewport top in place while estimates converge.
        let anchor = painted?.offset ?? chapter.flatMap { chapter in
            origin.map { chapter.sourceOffset(at: anchorY - $0) }
        }
        for spine in spines.sorted() {
            guard let origin = chapterOrigin(spine), let chapter = engine.browserChapter(at: spine),
                  chapter.isViewportDriven else { continue }
            let demand = CGRect(x: 0, y: max(0, demandWindow.minY - origin), width: engine.contentWidth,
                                height: max(1, min(chapter.document.contentHeight, demandWindow.maxY - origin) - max(0, demandWindow.minY - origin)))
            engine.requestViewport(chapter: spine, bounds: demand, anchorOffset: spine == anchorSpine ? anchor : nil)
        }
        // Residency is separate from demand. Keep the previous reversal
        // window without forcing every retained chapter to lay out now.
        let retention = collectionView.collectionViewLayout.layoutAttributesForElements(
            in: collectionView.bounds.insetBy(dx: 0, dy: -2000)) ?? []
        let retainedSpines = Set(retention.compactMap { attr -> Int? in
            guard engine.chunks.indices.contains(attr.indexPath.item) else { return nil }
            return engine.chunks[attr.indexPath.item].chapterIndex
        })
        engine.trimViewportChapters(keeping: retainedSpines.union(spines))
    }

    /// A chapter's layout arrived from its thread: one geometry transaction.
    /// The anchor is read before the new geometry is installed — the text on
    /// screen, or, while a restore still waits for its layout, the restore target.
    private func viewportSnapshotArrived(spine: Int, install: () -> Void) {
        guard scrollAxis == .vertical, collectionView.bounds.height > 0,
              displayedCount == engine.chunks.count else {
            install()
            return
        }
        let restoring = restoreAwaitingLayout?.spineIndex == spine || !hasAppliedReadingPosition
            || restsBelowAnotherChapter()
        let anchor = restoring ? nil : visibleVerticalAnchor()
        let revision = engine.viewportGeometryRevision
        isResolvingViewport = true
        install()
        commitViewportGeometry(geometryChanged: revision != engine.viewportGeometryRevision,
                               anchor: anchor, cause: "viewportLayout")
        isResolvingViewport = false
        if restoring {
            applyReadingPositionIfPossible(force: true, cause: .viewportLayout)
        } else {
            updateFragmentSurfaces()
        }
    }

    private func updateFragmentSurfaces() {
        guard scrollAxis == .vertical else { fragmentHost.reset(); return }
        let retained = collectionView.bounds.insetBy(dx: 0, dy: -collectionView.bounds.height)
        let inputs = engine.chapterRanges.keys.sorted().compactMap { spine -> ReaderViewportFragmentHost.Input? in
            guard let chapter = engine.browserChapter(at: spine), chapter.isViewportDriven,
                  !chapter.writingMode.isVertical, let origin = chapterOrigin(spine),
                  CGRect(x: 0, y: origin, width: collectionView.bounds.width,
                         height: chapter.document.contentHeight).intersects(retained) else { return nil }
            return .init(chapter: chapter, origin: CGPoint(x: sideInsets.left, y: origin), width: engine.contentWidth)
        }
        fragmentHost.frame = CGRect(origin: .zero, size: collectionView.contentSize)
        collectionView.sendSubviewToBack(fragmentHost)
        fragmentHost.update(inputs, viewport: collectionView.bounds, scale: collectionView.window?.screen.scale ?? collectionView.traitCollection.displayScale)
    }

    private func chapterGap(for row: Int) -> CGFloat {
        guard row > 0, row < engine.chunks.count else { return 0 }
        guard engine.chunks[row].chapterIndex != engine.chunks[row - 1].chapterIndex else { return 0 }
        return scrollAxis == .horizontalRTL ? Self.verticalRTLChapterGap : Self.chapterGap
    }
}

extension ReaderScrollViewController: UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        displayedCount
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard engine.chunks.indices.contains(indexPath.item) else {
            // Asked past the engine's rows, between a change to them and its commit.
            return collectionView.dequeueReusableCell(withReuseIdentifier: Self.emptyCellIdentifier, for: indexPath)
        }
        switch engine.chunks[indexPath.item] {
        case .placeholder(let placeholder):
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ScrollChapterPlaceholderCell.reuseIdentifier,
                                                         for: indexPath) as! ScrollChapterPlaceholderCell
            cell.onAccessibilityMenu = { [weak self] in self?.onTap?() }
            cell.configure(placeholder, horizontalInset: sideInsets.left,
                           leadingSpacing: chapterGap(for: indexPath.item), verticalInset: verticalInset)
            return cell
        case .browser(let tile):
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: BrowserScrollTileCell.reuseIdentifier,
                                                         for: indexPath) as! BrowserScrollTileCell
            if cell.interactiveView.sharedTextSelection == nil {
                cell.interactiveView.sharedTextSelection = textSelection
                pageTouchProbe?.countAnswers(of: cell.interactiveView.textGestures)
            }
            cell.onAccessibilityMenu = { [weak self] in self?.onTap?() }
            cell.onLinkActivate = { [weak self, weak cell] region in
                guard let self, let cell else { return }
                if let note = FootnoteStore.text(spineIndex: region.spineIndex, href: region.href) {
                    FootnotePopoverHost.present(text: note, from: self, sourceView: cell.interactiveView,
                                                sourceRect: region.pageLocalRect)
                } else { onInternalLinkTap?(region.href) }
            }
            cell.onImageTap = { [weak self] item in
                guard let self else { return }
                if let media = tile.chapter.mediaAttachments[item.nodeID] {
                    handleMediaTap(media)
                    return
                }
                guard let image = item.image else { return }
                let attachment = RenderedAttachment(rect: item.rect.rawValue, image: image,
                    opacity: 1, sourceHref: item.source, alt: item.alt, linkHref: item.linkTarget,
                    originalSize: image.size)
                let preview = ReaderImagePreviewController(attachment: attachment, pageColor: view.backgroundColor)
                present(preview, animated: true)
            }
            cell.configure(tile: tile, horizontalInset: sideInsets.left, leadingSpacing: chapterGap(for: indexPath.item), verticalInset: verticalInset,
                           bottomInset: bottomMargin,
                           rendersContentExternally: scrollAxis == .vertical && tile.chapter.isViewportDriven)
            return cell
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        guard indexPath.item < engine.chunks.count else { return .zero }
        let chunk = engine.chunks[indexPath.item]
        let gap = chapterGap(for: indexPath.item)
        switch scrollAxis {
        case .vertical:
            return CGSize(width: collectionView.bounds.width, height: chunk.height + gap)
        case .horizontalRTL:
            return CGSize(width: chunk.width + gap, height: collectionView.bounds.height)
        }
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard indexPath.item < engine.chunks.count else { return }
        if let tileCell = cell as? BrowserScrollTileCell {
            // UIKit can prefetch this cell before a viewport commit changes
            // measured heights or restores drawing resources. Offscreen cells
            // are deliberately absent from commitViewportGeometry's refresh.
            // Rebind at the visibility boundary so old source coordinates never
            // become visible and then snap to the next snapshot.
            if case .browser(let tile) = engine.chunks[indexPath.item] {
                let stale = tileCell.currentTile?.chapter !== tile.chapter
                    || tileCell.boundRevision != tile.chapter.layoutRevision
                    || tileCell.currentTile?.documentRect != tile.documentRect
                tileCell.configure(tile: tile, horizontalInset: sideInsets.left,
                                   leadingSpacing: chapterGap(for: indexPath.item), verticalInset: verticalInset,
                                   bottomInset: bottomMargin,
                           rendersContentExternally: scrollAxis == .vertical && tile.chapter.isViewportDriven)
                if stale, Self.viewportSignposter.isEnabled {
                    Self.viewportSignposter.emitEvent("viewport.visibleRebind",
                        "spine=\(tile.chapter.spineIndex) row=\(indexPath.item) revision=\(tile.chapter.layoutRevision)")
                }
            }
            tileCell.applyPlaybackHighlight(playbackHighlight)
            tileCell.applyAnnotations(textAnnotations)
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isResolvingViewport, !awaitsAxisReset else { return }
        let interval = Self.viewportSignposter.beginInterval("viewport.didScroll")
        defer { Self.viewportSignposter.endInterval("viewport.didScroll", interval) }
        #if DEBUG
        if scrollView.isDecelerating { onDeceleratingScroll?() }
        #endif
        if let offset = awaitingMomentumOffset, scrollView.isDecelerating,
           abs(scrollView.contentOffset.y - offset) > 0.01 {
            viewportCommitDiagnostics.continuedDecelerations += 1
            awaitingMomentumOffset = nil
            #if DEBUG
            onViewportDiagnostics?(viewportCommitDiagnostics)
            #endif
        }
        resolveVisibleViewport()
        crossSegmentIfAtEdge(scrollView)
        noteScrollAttribution(scrollView)

        let chunks = engine.chunks
        guard !chunks.isEmpty else { return }
        showChapterAtTop()

        let remainingVertical = scrollView.contentSize.height - (scrollView.contentOffset.y + scrollView.bounds.height)
        let remainingHorizontal = scrollView.contentSize.width - (scrollView.contentOffset.x + scrollView.bounds.width)
        if scrollAxis == .vertical, remainingVertical < scrollView.bounds.height * 1.5,
           let lastChapter = chunks.last?.chapterIndex {
            engine.ensureChapterAhead(of: lastChapter)
        }
        if scrollAxis == .vertical, scrollView.contentOffset.y < scrollView.bounds.height * 1.5,
           let firstChapter = chunks.first?.chapterIndex {
            engine.ensureChapterBehind(of: firstChapter)
        }
        if scrollAxis == .horizontalRTL, min(scrollView.contentOffset.x, remainingHorizontal) < scrollView.bounds.width * 1.5,
           let visible = visibleProgressIndexPath(), visible.item < chunks.count {
            engine.ensureChapterAhead(of: chunks[visible.item].chapterIndex)
            engine.ensureChapterBehind(of: chunks[visible.item].chapterIndex)
        }

        reconcileInlineLiveViews()
    }

    /// Names the chapter at the top of the page while the text moves, under a finger, after a flick
    /// or in 自動閱讀. The header read the saved position, which waits for the text to come to rest,
    /// so it kept the name of the chapter being left until then (FB-391).
    private func showChapterAtTop() {
        // As in `positionForPersistence`: before the first restore, and on the way to another
        // segment or axis, what is on screen is not where the reader is.
        guard hasAppliedReadingPosition, !isApplyingReadingPosition, segmentCrossStart == nil, !awaitsAxisReset,
              displayedCount == engine.chunks.count,
              let row = visibleProgressIndexPath()?.item, engine.chunks.indices.contains(row) else { return }
        let chapter = engine.chunks[row].chapterIndex
        guard chapter != shownChapter else { return }
        // The place is read from the row's cell, and a row scrolled back in at the top gets its cell
        // in the layout pass this movement is about to have.
        collectionView.layoutIfNeeded()
        let place = visibleCanonicalPosition().flatMap { $0.spineIndex == chapter ? $0 : nil }
        // A placeholder has no characters.
        showChapter(at: place ?? .chapterStart(chapter))
    }

    private func showChapter(at position: CoreTextReadingPosition) {
        guard position.spineIndex != shownChapter else { return }
        shownChapter = position.spineIndex
        onChapterShown?(position)
    }

    /// Scrolling forward to the segment's end opens the next segment at its first chapter's start;
    /// scrolling backward to its start opens the previous one at its last chapter's end. No threshold
    /// and no button (maintainer, 2026-11-02). Only the reader's own drag, or the deceleration it
    /// started, crosses, once per gesture: layout, insertion, restore, TTS follow and 自動閱讀 move the
    /// offset without crossing, so 自動閱讀 stops at the segment's end as at the book's.
    private func crossSegmentIfAtEdge(_ scrollView: UIScrollView) {
        guard scrollView.isDragging || scrollView.isDecelerating,
              !hasCrossedSegmentThisGesture,
              !isApplyingReadingPosition,
              let previous = lastObservedAxisOffset,
              let first = engine.chunks.first?.chapterIndex,
              let last = engine.chunks.last?.chapterIndex
        else { return }
        let offset = scrollAxis == .vertical ? scrollView.contentOffset.y : scrollView.contentOffset.x
        let range = scrollableAxisRange
        let target: Int
        if offset > previous, offset >= range.upperBound - 0.5, let next = engine.segmentBoundary(after: last) {
            target = next
        } else if offset < previous, offset <= range.lowerBound + 0.5,
                  let previousChapter = engine.segmentBoundary(before: first) {
            target = previousChapter
            pendingSegmentEnd = previousChapter
        } else {
            return
        }
        hasCrossedSegmentThisGesture = true
        segmentCrossStart = (target, SourcePerfTrace.now)
        posTrace("segment.cross", "to=ch\(target) end=\(pendingSegmentEnd == target)")
        onSegmentBoundary?(target)
    }

    /// Records movement nobody admits to causing.
    ///
    /// Three things may legitimately move the offset: the reader's finger (dragging or the
    /// momentum after it), and our own restore. Anything else is UIKit adjusting the offset
    /// because the content around the reader changed — which is exactly the mechanism
    /// behind a jump, and the one thing the old logs never showed. Narration, not a report:
    /// UIKit does this for benign reasons too, and its value is being the line immediately
    /// before an S1 anomaly that says *when* the content slid.
    private func noteScrollAttribution(_ scrollView: UIScrollView) {
        let offset = scrollAxis == .vertical
            ? scrollView.contentOffset.y
            : scrollView.contentOffset.x
        defer { lastObservedAxisOffset = offset }
        guard let previous = lastObservedAxisOffset else { return }

        let delta = offset - previous
        // Sub-point adjustments are device-pixel quantisation, not movement.
        guard abs(delta) > 1 else { return }
        guard !isApplyingReadingPosition,
              selectionScrollLink == nil,
              !scrollView.isDragging,
              !scrollView.isDecelerating
        else { return }

        ReaderPositionSentry.shared.noteUnattributedScroll(delta: delta, offset: offset)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        hasCrossedSegmentThisGesture = false
        // The reader now decides the position; a layout arriving later must
        // keep what is on screen instead of returning to the restore target.
        restoreAwaitingLayout = nil
        onUserScrollBegan?()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        // Momentum from the reader's own flick.
        commitProgress(readerDriven: true, reason: "decelerationEnded")
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { commitProgress(readerDriven: true, reason: "dragEnded") }
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        // An animation the app started, not a finger. If this lands somewhere nobody
        // asked for, that is exactly what the sentry should say.
        commitProgress(readerDriven: false, reason: "programmatic")
    }

    /// The only place the screen is allowed to redefine `readingPosition`.
    ///
    /// Guarded against our own writes. Without the guard the cycle closes on itself:
    /// `applyReadingPositionIfPossible` → `setContentOffset` → a scroll callback →
    /// `commitProgress` → `readingPosition` overwritten with wherever the restore happened to
    /// land. That is how a precise saved offset degraded to the chapter start between reader
    /// instances (`off253 → off0` in the device log).
    /// Lifecycle saves sample the same live anchor as a settled gesture. Leaving
    /// during a drag/auto-scroll must not flush an older gesture's checkpoint.
    func positionForPersistence() -> CoreTextReadingPosition? {
        guard hasAppliedReadingPosition, !isApplyingReadingPosition, !isResolvingViewport else { return nil }
        // On the way to another segment or axis: the reader's session already holds where they are going.
        guard segmentCrossStart == nil, !awaitsAxisReset else { return nil }
        let visible = visibleCanonicalPosition()
        // A saved offset falls inside a line at another width, and the line's start is what
        // the screen reads back. Reported as the reader's place, a book opened and closed
        // unread was saved somewhere new each time, and went to the other devices as read
        // (FB-296). Nothing moved while the screen reads what the restore left on it.
        // Sub-point differences are device-pixel quantisation, as in `noteScrollAttribution`.
        if visible != nil, let applied = appliedLanding, applied.target == readingPosition,
           let now = viewportDistances(fromRowHolding: applied.target),
           abs(applied.fromRow.head - now.head) <= 1 || abs(applied.fromRow.tail - now.tail) <= 1 {
            return applied.target
        }
        return visible
    }

    private func commitProgress(readerDriven: Bool, reason: String) {
        if isResolvingViewport { viewportCommitDiagnostics.progressDuringGeometry += 1 }
        if Self.viewportSignposter.isEnabled {
            Self.viewportSignposter.emitEvent("viewport.progressCommit",
                "reason=\(reason) geometryCommit=\(self.isResolvingViewport) dragging=\(self.collectionView.isDragging) decelerating=\(self.collectionView.isDecelerating)")
        }
        guard let pos = positionForPersistence() else { return }
        setReadingPosition(pos, .settle(readerDriven: readerDriven))
        // The displacement, not just the destination: reading a jump out of a column of
        // absolute offsets means subtracting them by hand, and the interesting ones are
        // exactly those a reader could not have scrolled through.
        let moved = lastCommittedPosition.map { previous -> String in
            previous.spineIndex == pos.spineIndex
                ? "\(pos.charOffset - previous.charOffset)"
                : "ch\(previous.spineIndex)→ch\(pos.spineIndex)"
        } ?? "first"
        lastCommittedPosition = pos
        AppLogger.render(
            "[ProgressTrace][ScrollVC] commit spine=\(pos.spineIndex)"
                + " charOffset=\(pos.charOffset) moved=\(moved)"
        )
        let apply = Self.viewportSignposter.beginInterval("viewport.progressApply",
            "spine=\(pos.spineIndex) offset=\(pos.charOffset)")
        showChapter(at: pos)
        onProgressCommit?(pos)
        Self.viewportSignposter.endInterval("viewport.progressApply", apply)
    }

    /// The scroll offset measured from each end of the row holding `position`.
    private func viewportDistances(fromRowHolding position: CoreTextReadingPosition) -> (head: CGFloat, tail: CGFloat)? {
        guard let row = engine.chunkIndex(forChapter: position.spineIndex, charOffset: position.charOffset),
              row < collectionView.numberOfItems(inSection: 0),
              let frame = collectionView.layoutAttributesForItem(at: IndexPath(item: row, section: 0))?.frame
        else { return nil }
        switch scrollAxis {
        case .vertical:
            return (collectionView.contentOffset.y - frame.minY, collectionView.contentOffset.y - frame.maxY)
        case .horizontalRTL:
            return (collectionView.contentOffset.x - frame.maxX, collectionView.contentOffset.x - frame.minX)
        }
    }

    private func visibleCanonicalPosition() -> CoreTextReadingPosition? {
        guard !engine.chunks.isEmpty else { return nil }

        // A chapter on its placeholder holds no character. The reader is where they were going in
        // it, or at its start when they scrolled into it, where its text arriving puts them.
        if let chapter = placeholderCellAtReader()?.placeholder?.chapterIndex {
            if let held = readingPosition, held.spineIndex == chapter { return held }
            return CoreTextReadingPosition(spineIndex: chapter, charOffset: 0)
        }

        // Anchored on `visibleAnchorPoint` — the same edge the restore aims at — so that saving
        // and restoring are inverses of each other. This used to read `bounds.midY`, half a
        // viewport away from where it would later be put back.
        //
        // The hazard the old comment recorded is still live and still worth knowing:
        // `collectionView.bounds` already has its origin shifted by `contentOffset` (UIScrollView
        // semantics), so adding `contentOffset` to anything derived from `bounds` double-counts
        // it, throws the hit test past the content, and drops every caller into the fallback
        // below — which is what made `reloadPreservingVisiblePosition` snap to the chunk start
        // and produced the "scroll down, stop, jump back" symptom.
        if let index = collectionView.indexPathForItem(at: visibleAnchorPoint),
           let cell = collectionView.cellForItem(at: index) as? BrowserScrollTileCell,
           index.item < engine.chunks.count {
            let item = engine.chunks[index.item]
            let local = cell.tileLocalPoint(
                fromRenderingPoint: collectionView.convert(visibleAnchorPoint, to: cell.interactiveView)
            )
            // The line (or, in vertical writing, the column) at the leading edge, by y (or x)
            // alone. A hit test at the anchor's x saved the
            // character in the middle of that line, and where the anchor fell in a paragraph's
            // margin, the nearest character was the previous paragraph's: each save then
            // restored a line higher (2026-10-27).
            let offset = scrollAxis == .horizontalRTL
                ? item.readingOffset(atHorizontalOffset: local.x)
                : item.readingOffset(atVerticalOffset: local.y)
            if let char = offset {
                return CoreTextReadingPosition(spineIndex: item.chapterIndex, charOffset: char)
            }
        }
        // Deliberately no chunk-start fallback. Returning the chunk's first character when the
        // hit test fails looks harmless and is not: it is a *fabricated* position that then gets
        // saved over the real one, which is how the reader's progress walked backwards to the
        // chapter start. Not knowing where the reader is means not writing anything down.
        posTrace("commit.unresolved", "anchor=\(visibleAnchorPoint)")
        return nil
    }
}


private final class ReaderScrollFlowLayout: UICollectionViewFlowLayout {
    override var flipsHorizontallyInOppositeLayoutDirection: Bool { true }
}
