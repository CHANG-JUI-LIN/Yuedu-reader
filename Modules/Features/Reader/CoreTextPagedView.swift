import SwiftUI
import UIKit

struct CoreTextPageEngineView: UIViewControllerRepresentable {
    let engine: any PageRenderingProvider
    let pageTurnStyle: PageTurnStyle
    let theme: ReaderTheme
    let playbackHighlight: ReaderPlaybackHighlight?
    let isRTL: Bool
    let isDoublePageSpread: Bool
    let spreadGutter: CGFloat
    let sessionCoordinator: ReaderSessionCoordinator?
    let externalTargetVersion: UInt
    let externalTargetPosition: CoreTextReadingPosition?
    let pageTurnCommand: ReaderPageTurnCommand?
    let clearExternalTargetPosition: () -> Void
    @Binding var currentPage: Int
    /// Changes when 頁眉／頁腳 say something new — a clock tick, the battery, a
    /// style edit — without the pagination changing. Pages already on screen were
    /// handed their bars when they were built, so they need telling.
    var pageBarsRevision: UInt = 0
    /// The reading menu, or a surface opened from it, is over the page
    /// (`ReaderView.pageIsCoveredBySurface`). VoiceOver is on that surface then, and a
    /// page coming on screen must not take it back (`ReaderPageVoiceOverFocus`).
    var pageIsCovered = false
    /// 自動閱讀's curtain: which page is being revealed over the current one.
    /// `nil` when the mode is off. Changes once per page, not once per frame —
    /// the reveal's *position* comes through `autoReadRevealHandle` instead.
    var autoReadRevealPage: Int?
    var autoReadRevealHandle: ReaderAutoReadRevealHandle?
    let onPageChanged: (Int, CoreTextReadingPosition?) -> Void
    let onTapZone: (TouchAction) -> Void
    /// A swipe or drag started turning the page. Never called for turns the app
    /// issues (taps go through `onTapZone`, and TTS or 自動閱讀 are programmatic).
    var onUserPageTurnBegan: () -> Void = {}
    var onSwipeUpExit: () -> Void = {}
    /// Read when the pull-down gesture begins, so the pill can say "加入" or
    /// "移除" before the finger has travelled far enough to commit.
    var isCurrentPageBookmarked: () -> Bool = { false }
    /// Adds or removes this page's bookmark. Same call as the top bar's button.
    var onPullDownBookmark: () -> Void = {}
    var visibleRefreshCommit: ReaderVisibleRefreshCommit?
    var onVisibleRefreshFinished: (UInt64, ReaderVisibleRefreshOutcome) -> Void = { _, _ in }
    /// Whether a chapter's fetch failed: it will not lay out until 重試 succeeds, so a
    /// turn from its 載入中 page steps over it (`Coordinator.steppedPosition`).
    var hasChapterFailedToLoad: (Int) -> Bool = { _ in false }

    /// How the page view controller is built. The spine it picks is fixed for the
    /// controller's life; `ReaderView.readerPageViewIdentity` builds a new one whenever
    /// the spread mode or the style changes.
    private var pagingAdapter: PageViewControllerPagingAdapterDescriptor {
        PageViewControllerPagingAdapterDescriptor(
            pageTurnStyle: pageTurnStyle,
            isDoublePageSpread: isDoublePageSpread,
            pairsOwnSpreads: engine is FixedLayoutSpreadPairingProviding,
            rendersSnapshots: engine.rendersPageSnapshots
        )
    }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let adapterDescriptor = context.coordinator.pagingAdapter
        let options: [UIPageViewController.OptionsKey: Any] = [
            .spineLocation: adapterDescriptor.spineLocation(isRTL: isRTL).rawValue
        ]
        let pvc = UIPageViewController(
            transitionStyle: adapterDescriptor.transitionStyle,
            navigationOrientation: .horizontal,
            options: options
        )
        pvc.isDoubleSided = adapterDescriptor.isDoubleSided
        // cover / ripple / none mode: disable built-in swipe gesture (use custom pan or tap for page turns).
        if adapterDescriptor.disablesBuiltInSwipe {
            pvc.dataSource = nil
            for case let sv as UIScrollView in pvc.view.subviews {
                sv.isScrollEnabled = false
            }
        } else {
            pvc.dataSource = context.coordinator
            adapterDescriptor.disableBuiltInTapToTurn(on: pvc)
            context.coordinator.pageTurnTrace.observeBuiltInGestures(of: pvc)
        }
        pvc.delegate = context.coordinator

        // RTL books: reverse swipe direction so left-to-right swipe = next page.
        if isRTL {
            pvc.view.semanticContentAttribute = .forceRightToLeft
            for subview in pvc.view.subviews {
                guard let scrollView = subview as? UIScrollView else { continue }
                scrollView.semanticContentAttribute = .forceRightToLeft
            }
        }

        // Prefer SwiftUI binding's currentPage to avoid jumping back to old coordinates when switching page styles.
        let initialPage = engine.totalPages > 0
            ? max(0, min(currentPage, engine.totalPages - 1))
            : 0
        let initialVC = context.coordinator.displayViewController(at: initialPage)
        context.coordinator.applyPlaybackHighlight(to: initialVC)
        context.coordinator.captureStablePosition(from: initialVC)
        pvc.setViewControllers(context.coordinator.viewControllerStack(startingWith: initialVC), direction: .forward, animated: false)
        // Absorb any stale page-turn command so a rebuilt controller (page-style
        // switch recreates the coordinator) never replays an old intent.
        context.coordinator.lastExecutedTurnVersion = pageTurnCommand?.version ?? 0
        // 自動閱讀 is holding its reveal for an answer to the absorbed turn. The page this
        // controller opens on is what is on screen now.
        if pageTurnCommand?.isAutoRead == true {
            autoReadRevealHandle?.onPageTurnResolved?()
        }
        // Sync the binding (display output) so ReaderView.currentPage aligns with
        // the engine-restored position.
        if initialPage != currentPage {
            let initialPosition = context.coordinator.currentCoreTextPosition
            DispatchQueue.main.async {
                self.currentPage = initialPage
                self.onPageChanged(initialPage, initialPosition)
            }
        }

        // Tap zone recognizer: left 30% → prev, right 30% → next, center → menu
        let tap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTap(_:))
        )
        tap.cancelsTouchesInView = false
        pvc.view.addGestureRecognizer(tap)

        // cover mode: add custom pan gesture + overlay
        if adapterDescriptor.usesCoverOverlay {
            context.coordinator.setupCoverOverlay(on: pvc.view)
            context.coordinator.coverPageViewController = pvc
            let pan = UIPanGestureRecognizer(
                target: context.coordinator,
                action: #selector(Coordinator.handleCoverPan(_:))
            )
            pan.maximumNumberOfTouches = 1
            pvc.view.addGestureRecognizer(pan)
        }
        // 水波紋: the same pan, drawn by a Metal view over the pages.
        if adapterDescriptor.usesRippleOverlay {
            context.coordinator.setupRippleOverlay(on: pvc.view)
            context.coordinator.coverPageViewController = pvc
            let pan = UIPanGestureRecognizer(
                target: context.coordinator,
                action: #selector(Coordinator.handleCoverPan(_:))
            )
            pan.maximumNumberOfTouches = 1
            pvc.view.addGestureRecognizer(pan)
        }
        if adapterDescriptor.usesInstantPan {
            context.coordinator.instantPanPageViewController = pvc
            let pan = UIPanGestureRecognizer(
                target: context.coordinator,
                action: #selector(Coordinator.handleInstantPan(_:))
            )
            pan.maximumNumberOfTouches = 1
            pan.cancelsTouchesInView = false
            pvc.view.addGestureRecognizer(pan)
        }

        // Swipe-up exit: only begins on a clearly upward drag (delegate-gated),
        // so page-turn pans/taps keep their behavior. Reads the setting at
        // begin time, so toggling it needs no controller rebuild.
        let exitPan = UIPanGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleSwipeUpExitPan(_:))
        )
        exitPan.maximumNumberOfTouches = 1
        exitPan.delegate = context.coordinator
        context.coordinator.swipeUpExitPanGesture = exitPan
        pvc.view.addGestureRecognizer(exitPan)

        // Pull-down bookmark: the exit gesture's mirror image, gated the same way
        // — it only begins on a clearly downward drag, and reads its setting at
        // begin time so toggling it needs no controller rebuild. The page itself
        // comes down, and its ribbon grows or retracts with the finger.
        let bookmarkPan = UIPanGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handlePullDownBookmarkPan(_:))
        )
        bookmarkPan.maximumNumberOfTouches = 1
        bookmarkPan.delegate = context.coordinator
        context.coordinator.pullDownBookmarkPanGesture = bookmarkPan
        context.coordinator.pullDownPageViewController = pvc
        pvc.view.addGestureRecognizer(bookmarkPan)

        // 仿真 only: on a page missing a neighbour, stops every drag not already clearly
        // heading for the neighbour that exists, before UIKit's curl pan can begin on it
        // (`ReaderCurlBoundaryGate`). The curl pan waits for it like it waits for the
        // vertical pans, and it fails at once everywhere else.
        if adapterDescriptor.transitionStyle == .pageCurl, !adapterDescriptor.disablesBuiltInSwipe {
            let gatePan = UIPanGestureRecognizer(
                target: context.coordinator,
                action: #selector(Coordinator.handleCurlBoundaryGatePan(_:))
            )
            gatePan.maximumNumberOfTouches = 1
            gatePan.delegate = context.coordinator
            context.coordinator.curlBoundaryGatePan = gatePan
            context.coordinator.curlBoundaryPageViewController = pvc
            pvc.view.addGestureRecognizer(gatePan)
        }

        context.coordinator.bindEngineCallbacks(to: engine, pageViewController: pvc)

        return pvc
    }

    /// Crashlytics 658b2c27 / 1e94b6ec, "The number of view controllers provided (0) doesn't
    /// match the number required (2)". A controller SwiftUI retires — a new
    /// `ReaderView.readerPageViewIdentity` (window size, spread mode, style), a source switch,
    /// closing the book — can outlive this Coordinator, its weak data source, while it is still
    /// on screen and taking touches (the reader fades it out). UIKit 27.2's
    /// `_handlePanGesture:` asks for the curl's incoming pages again at `.began` and hands them
    /// to the transition unchecked, and with the data source gone `_canHandleGestures` is false
    /// and that answer is empty without the data source ever being asked — so a curl pan that
    /// passed its begin check before the Coordinator went throws. (The reports' missing
    /// `curl no page` breadcrumb at the throw does not prove this path: `Crashlytics.log` lands
    /// a main-queue turn after the ask, so a same-turn throw drops it. The crash at the book's
    /// last page with the Coordinator alive is `ReaderCurlBoundaryGate`'s.)
    ///
    /// Disabling a recognizer cancels a recognition in flight synchronously, so no pan reaches
    /// `.began` here; the controller then takes no more touches and has no data source to lose.
    static func dismantleUIViewController(_ uiViewController: UIPageViewController, coordinator: Coordinator) {
        for recognizer in uiViewController.gestureRecognizers {
            recognizer.isEnabled = false
        }
        uiViewController.view.isUserInteractionEnabled = false
        uiViewController.dataSource = nil
        uiViewController.delegate = nil
    }

    func updateUIViewController(_ uiViewController: UIPageViewController, context: Context) {
        let updateTrace = context.coordinator.pageTurnTrace.beginUpdatePass()
        defer {
            context.coordinator.pageTurnTrace.endUpdatePass(updateTrace)
            context.coordinator.dropAnsweredRippleTap()
        }
        context.coordinator.currentEngine = engine
        context.coordinator.sessionCoordinator = sessionCoordinator
        // Ahead of anything below that places a page: the page's `viewDidAppear` reads it.
        context.coordinator.voiceOverFocus.isPageCovered = pageIsCovered
        // Refreshed every pass, ahead of the early returns below: these two read
        // live reader state (which page is showing, whether it is bookmarked), so
        // a copy captured once at makeCoordinator time would answer for the page
        // the book opened on.
        context.coordinator.isCurrentPageBookmarked = isCurrentPageBookmarked
        context.coordinator.hasChapterFailedToLoad = hasChapterFailedToLoad
        context.coordinator.onPullDownBookmark = onPullDownBookmark
        context.coordinator.currentPlaybackHighlight = playbackHighlight
        let spreadModeChanged = context.coordinator.isDoublePageSpread != isDoublePageSpread
        context.coordinator.isDoublePageSpread = isDoublePageSpread
        uiViewController.isDoubleSided = pagingAdapter.isDoubleSided
        context.coordinator.externalTargetPosition = externalTargetPosition
        context.coordinator.bindEngineCallbacks(to: engine, pageViewController: uiViewController)
        context.coordinator.applyAutoReadReveal(
            page: autoReadRevealPage,
            handle: autoReadRevealHandle,
            // `autoReadRevealPage` already names the page after the one being turned to
            // (the binding moves when the turn is issued). Until that turn has landed
            // the reveal is still the picture of the page it is turning to.
            turnArriving: pageTurnCommand.map {
                $0.isAutoRead && $0.version != context.coordinator.lastExecutedTurnVersion
            } ?? false,
            on: uiViewController
        )
        if context.coordinator.lastAppliedPageBarsRevision != pageBarsRevision {
            context.coordinator.lastAppliedPageBarsRevision = pageBarsRevision
            uiViewController.viewControllers?.forEach {
                context.coordinator.applyPageBars(to: $0)
            }
        }
        if let commit = visibleRefreshCommit,
           commit.mode == .paged,
           context.coordinator.lastAppliedRefreshTransactionID != commit.transactionID {
            // `applyVisibleRefresh` acknowledges synchronously, and this method runs
            // *inside* SwiftUI's view update. `onVisibleRefreshFinished` clears the
            // renderer's `@Published pendingVisibleRefreshCommit`, so completing inline
            // publishes mid-update — "Publishing changes from within view updates is not
            // allowed, this will cause undefined behavior." Hand the outcome back on the
            // next main-queue turn, the same treatment `clearExternalTargetPosition` gets
            // below; the UIKit page swap still happens now, so the page is right this
            // frame, and the coordinator's own transaction bookkeeping is unaffected.
            let finish = onVisibleRefreshFinished
            context.coordinator.applyVisibleRefresh(
                commit,
                on: uiViewController,
                completion: { transactionID, outcome in
                    DispatchQueue.main.async { finish(transactionID, outcome) }
                }
            )
            return
        }
        // Phase-2 executor model: this method no longer reconciles the currentPage
        // binding against the visible page (the old implicit channel that caused
        // correction-transition oscillation). It executes exactly three inputs:
        // appearance rebuilds (spread/theme), the Navigator-owned external target
        // (position command), and an explicit ReaderPageTurnCommand. The binding
        // is display output; between commands the PVC's visible page is truth.
        let displayFallbackPage = max(0, min(currentPage, max(engine.totalPages - 1, 0)))
        // A rebuilt page is the one the reader is on, named by its position: the binding
        // is a page number, and an index past the chapters laid out names whichever
        // chapter the estimates put there. The number is all there is before the first
        // page settles.
        let targetViewController = {
            if let externalTargetPosition {
                return context.coordinator.displayViewController(for: externalTargetPosition)
            }
            if let shown = context.coordinator.currentCoreTextPosition {
                return context.coordinator.displayViewController(for: shown)
            }
            return context.coordinator.displayViewController(at: displayFallbackPage)
        }

        if spreadModeChanged {
            context.coordinator.placeAfterAppearanceChange(targetViewController, on: uiViewController, layoutNow: true)
            return
        }
        if context.coordinator.currentTheme != theme {
            context.coordinator.currentTheme = theme
            engine.applyThemeChange(
                textColor: UIColor(theme.textColor),
                backgroundColor: UIColor(theme.backgroundColor)
            )
            context.coordinator.placeAfterAppearanceChange(targetViewController, on: uiViewController)
            return
        }

        guard let visible = context.coordinator.readingPage(of: uiViewController) as? (any PageIndexProviding & UIViewController) else {
            // No visible page yet (first layout race): align to the best-known target.
            _ = context.coordinator.setPage(targetViewController(), on: uiViewController)
            return
        }

        // 1) Position command: Navigator-owned external target (TOC jump, restore,
        //    mode switch, TTS anchor). One-shot — cleared once applied to a real page.
        if externalTargetPosition != nil {
            // A stack write on top of an in-flight transition — UIKit's interactive
            // one or ours — corrupts its pending state. Park the target and replay it
            // when the stack comes free.
            if context.coordinator.isStackWriteBlocked {
                context.coordinator.deferExternalTarget()
                return
            }
            let targetVC = targetViewController()
            // Flip to the destination immediately — INCLUDING its loading placeholder — so a jump
            // to an unfetched online chapter shows a「加载中」page at once instead of freezing on the
            // current page until the seconds-long 段評 fetch finishes (Legado's jump-then-load feel;
            // the user called out our load-then-jump as a big part of the perceived lag). The curl
            // path used to `return` here and stay put until content arrived. It's safe to show the
            // placeholder now: `setPage` is a non-animated `setViewControllers` (no curl animation
            // runs on it), the data source returns placeholders for neighbours during an interactive
            // curl (no NSInvalidArgumentException), and the one-shot clear below intentionally keeps
            // `externalTargetPosition` alive while a placeholder is showing so `handleChapterReady`
            // still swaps in the real content once the layout completes.
            _ = context.coordinator.setPage(targetVC, on: uiViewController, layoutNow: true)
            // One-shot: without this the target persists and every re-render snaps
            // back — the curl "animates then bounces back" bug after scroll→paged.
            if !context.coordinator.isPlaceholderDisplay(targetVC) {
                context.coordinator.completeExternalTarget()
            }
            return
        }

        // 2) Page-turn command (tap zones, volume keys). Executed exactly once per
        //    version; stale re-renders with the same command are no-ops.
        if let command = pageTurnCommand, command.version != context.coordinator.lastExecutedTurnVersion {
            context.coordinator.lastExecutedTurnVersion = command.version
            let rippleTapOrigin = context.coordinator.takeRippleTapOrigin()
            // One step from where the reader really is (see ReaderPageTurnCommand): the
            // page on screen, in the numbering live now, or — while turns are still
            // playing — the page they end on, so a burst of taps adds a page per tap.
            let visibleTarget = context.coordinator.turnTarget(showing: visible)
            let visiblePage = visibleTarget.page
            let base = context.coordinator.pageTurnDestination ?? visibleTarget
            let traceRefused = { (target: Int, route: StaticString) in
                context.coordinator.pageTurnTrace.commandExecuted(
                    version: command.version, target: target, visible: visiblePage,
                    speed: context.coordinator.activeTurnSpeed, base: base.page, route: route
                )
            }
            guard let target = context.coordinator.turnTarget(command.step, from: base) else {
                // A page nobody has measured (a 載入中 page) has no next page to name:
                // the turn waits for its layout, exactly as a swipe from it does.
                traceRefused(base.page, context.coordinator.isUnmeasured(base) ? "unmeasured" : "edge")
                if command.isAutoRead { context.coordinator.resolveAutoReadTurn() }
                return
            }
            guard !target.isSamePage(as: visibleTarget) else {
                traceRefused(target.page, "samePage")
                if command.isAutoRead { context.coordinator.resolveAutoReadTurn() }
                return
            }
            // Rapid-tap speed-up: register cadence now, before the cover / slide /
            // curl branches read activeTurnSpeed.
            let turnSpeed = context.coordinator.registerTurnSpeed()
            AppLogger.render("[CurlTrace] turnCommand v\(command.version) target=\(target.page) position=\(target.position.map { "\($0)" } ?? "nil") base=\(base.page) visible=\(visiblePage) speed=\(String(format: "%.2f", turnSpeed))")

            var direction: UIPageViewController.NavigationDirection =
                command.step == .forward ? .forward : .reverse
            // RTL: swap navigation direction to match data source swap (Before↔After).
            if isRTL {
                direction = direction == .forward ? .reverse : .forward
            }
            // 無, and 覆蓋 / 水波紋 over an engine with no page pictures (a fixed-layout
            // book), turn without a picture: the same test the swipe uses.
            let shouldAnimate = command.animated && !pagingAdapter.usesInstantPan
            let traceCommand = { (route: StaticString) in
                context.coordinator.pageTurnTrace.commandExecuted(
                    version: command.version, target: target.page, visible: visiblePage,
                    speed: turnSpeed, base: base.page, route: route
                )
            }

            if pageTurnStyle == .ripple, context.coordinator.isOverlayDragInFlight {
                // A finger is turning the page, or has just let go of it: the page
                // view's stack and the 水波紋 view are that turn's until it lands.
                traceCommand("dropped")
                if command.isAutoRead { context.coordinator.resolveAutoReadTurn() }
                return
            }

            context.coordinator.rippleTurnOrigin = shouldAnimate ? rippleTapOrigin : nil

            if pageTurnStyle == .cover {
                traceCommand("cover")
                if shouldAnimate {
                    context.coordinator.animateCoverTransition(
                        from: visiblePage,
                        to: target,
                        direction: direction,
                        on: uiViewController
                    )
                } else if !context.coordinator.isAnimatingTransition {
                    let targetVC = context.coordinator.displayViewController(for: target)
                    _ = context.coordinator.setPage(targetVC, on: uiViewController, direction: direction, layoutNow: true)
                }
                // Landed just above, or dropped behind a 覆蓋 turn still playing: either
                // way this command changes nothing further.
                if command.isAutoRead { context.coordinator.resolveAutoReadTurn() }
                return
            }

            if shouldAnimate {
                let effects = context.coordinator.requestPageTransition(
                    to: target,
                    visible: visibleTarget
                )
                // Deferred: the queue recorded the latest target; the running
                // transition's settle chains to it (latest intent wins).
                guard effects.contains(.requestPageTransition(target)) else {
                    traceCommand("queued")
                    // The turn on screen finishes before this one starts; draw its
                    // pages meanwhile.
                    context.coordinator.prefetchPages(around: target.page)
                    return
                }
            } else if context.coordinator.isPageTransitioning {
                _ = context.coordinator.requestPageTransition(
                    to: target,
                    visible: visibleTarget
                )
                if command.isAutoRead { context.coordinator.autoReadTurn = .queued }
                traceCommand("queued")
                context.coordinator.prefetchPages(around: target.page)
                return
            }

            traceCommand(shouldAnimate ? "start" : "instant")
            if command.isAutoRead { context.coordinator.autoReadTurn = .running }
            context.coordinator.performProgrammaticTransition(
                on: uiViewController,
                to: target,
                from: visiblePage,
                direction: direction,
                animated: shouldAnimate
            )
            return
        }

        // 3) No command: keep the playback highlight fresh and leave the PVC alone.
        // Every page on screen: around a mid spine the spoken sentence can be on the
        // spread's second page.
        uiViewController.viewControllers?.forEach {
            context.coordinator.applyPlaybackHighlight(to: $0)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            engine: engine,
            pageTurnStyle: pageTurnStyle,
            theme: theme,
            playbackHighlight: playbackHighlight,
            isRTL: isRTL,
            isDoublePageSpread: isDoublePageSpread,
            spreadGutter: spreadGutter,
            sessionCoordinator: sessionCoordinator,
            externalTargetPosition: externalTargetPosition,
            clearExternalTargetPosition: clearExternalTargetPosition,
            currentPage: $currentPage,
            onPageChanged: onPageChanged,
            onTapZone: onTapZone,
            onUserPageTurnBegan: onUserPageTurnBegan,
            onSwipeUpExit: onSwipeUpExit,
            isCurrentPageBookmarked: isCurrentPageBookmarked,
            onPullDownBookmark: onPullDownBookmark
        )
    }

    final class Coordinator: NSObject,
        UIPageViewControllerDataSource,
        UIPageViewControllerDelegate,
        UIGestureRecognizerDelegate
    {
        var currentEngine: any PageRenderingProvider
        let pageTurnStyle: PageTurnStyle
        /// Whether a page that comes on screen takes VoiceOver's focus; handed to every
        /// page by `installAccessibilityActions(on:)`.
        let voiceOverFocus = ReaderPageVoiceOverFocus()
        var currentTheme: ReaderTheme
        var currentPlaybackHighlight: ReaderPlaybackHighlight?
        var sessionCoordinator: ReaderSessionCoordinator?
        @Binding var currentPage: Int
        let onPageChanged: (Int, CoreTextReadingPosition?) -> Void
        let onTapZone: (TouchAction) -> Void
        let onUserPageTurnBegan: () -> Void
        let onSwipeUpExit: () -> Void
        var isCurrentPageBookmarked: () -> Bool
        /// Refreshed every update pass; see `CoreTextPageEngineView.hasChapterFailedToLoad`.
        var hasChapterFailedToLoad: (Int) -> Bool = { _ in false }
        var onPullDownBookmark: () -> Void
        let isRTL: Bool
        var isDoublePageSpread: Bool
        /// Decided once, with the spine `makeUIViewController` builds from it: UIKit
        /// cannot move a page view controller's spine, and every stack written to a mid
        /// spine must hold two pages.
        let pagingAdapter: PageViewControllerPagingAdapterDescriptor
        /// UIKit holds both pages of a spread and turns them one at a time around the
        /// centre spine (`PageViewControllerPagingAdapterDescriptor.usesMidSpine`).
        var usesMidSpine: Bool { pagingAdapter.usesMidSpine }
        private(set) var lastAppliedRefreshTransactionID: UInt64 = 0
        let spreadGutter: CGFloat
        let clearExternalTargetPosition: () -> Void
        var externalTargetPosition: CoreTextReadingPosition? {
            didSet {
                guard let externalTargetPosition else { return }
                setCurrentPosition(externalTargetPosition, .externalTarget)
                pendingNavigation = PendingNavigation(target: .position(externalTargetPosition))
            }
        }

        private enum NavigationTarget {
            case position(CoreTextReadingPosition)
            case page(Int)
        }

        private struct PendingNavigation {
            let target: NavigationTarget
        }

        /// The one owner of "may the page stack be rewritten right now?", shared by
        /// every page-turn style. See `ReaderStackWriteGate`.
        private var stackWriteGate = ReaderStackWriteGate()
        /// The chapters UIKit may be holding a 載入中 neighbour for. See
        /// `ReaderPlaceholderNeighbours`.
        private var placeholderNeighbours = ReaderPlaceholderNeighbours()
        /// Snapshot of the page count used by UIKit's cached double-sided neighbours.
        /// Hold a shrinking count until the next stack write so an in-flight curl
        /// never loses a controller that UIKit already requested.
        private var stackWriteTotalPages = 0
        // Cover animation overlay components
        private let coverOverlayView = UIView()
        private let coverCurrentImageView = UIImageView()
        private let coverDimView = UIView()
        private let coverShadowView = UIView()
        private let coverIncomingImageView = UIImageView()
        private var coverTarget: ReaderPageTurnTarget?
        private var coverDirection: ReaderCoverTurnDirection?
        /// 水波紋's picture of the turn, above every page. Nil in every other style.
        private var rippleTurnView: ReaderRippleTurnView?
        /// Where the tap asking for a 水波紋 turn landed, kept until the update pass
        /// that tap causes: its command takes it, or the pass ends without one (the
        /// menu was up and only closed) and it is dropped. `dispatched` turns true
        /// once `onTapZone` has run; a pass before that is not the tap's.
        private var rippleTapOrigin: (point: CGPoint, dispatched: Bool)?
        /// Where the ring of the next 水波紋 turn starts: the tap behind the latest
        /// turn command, nil for a command no tap asked for (volume keys, 自動閱讀).
        fileprivate var rippleTurnOrigin: CGPoint?
        /// Where the finger now dragging a 水波紋 turn first touched the page.
        private var rippleDragOrigin: CGPoint?
        /// A finger-driven 覆蓋 or 水波紋 turn has its overlay up and has not landed.
        fileprivate var isOverlayDragInFlight: Bool { coverTarget != nil }

        fileprivate func takeRippleTapOrigin() -> CGPoint? {
            defer { rippleTapOrigin = nil }
            return rippleTapOrigin?.point
        }

        fileprivate func dropAnsweredRippleTap() {
            if rippleTapOrigin?.dispatched == true { rippleTapOrigin = nil }
        }
        /// Version of the last ReaderPageTurnCommand this coordinator executed.
        /// updateUIViewController runs on every SwiftUI render; the version check
        /// makes each command fire exactly once.
        fileprivate var lastExecutedTurnVersion: UInt = 0
        /// Rapid-tap speed-up: the faster consecutive page turns arrive, the faster
        /// the flip animation plays (Legado-style). `ReaderTurnBurstPacer` turns the
        /// tap rhythm into a speed; chained catch-up transitions inherit the last
        /// value since they don't re-register a user tap.
        private var turnPacer = ReaderTurnBurstPacer()
        var activeTurnSpeed: Float { turnPacer.speed }
        /// The tapped turn now animating: the layer whose clock its animations run
        /// on, and the speed already built into those animations' durations. Nil
        /// for a finger-driven turn, which is never retimed.
        private var turnInFlight: (layer: CALayer, builtInSpeed: Float)?
        private static let slideTransitionKey = "readerSlideTurn"
        /// Instruments signposts for every turn, tapped or swiped.
        let pageTurnTrace: ReaderPageTurnTrace
        /// Held while any turn animates, tapped or swiped.
        private let turnFrameRate = ReaderTurnFrameRateRequest()
        /// UIKit pairs `willTransitionTo` with `didFinishAnimating`; this keeps an
        /// unpaired callback from releasing a hold a tapped turn still owns.
        private var nativeTurnHoldsFrameRate = false
        /// A native turn completed while a newer one was still in flight; the last one
        /// to finish owes the position for it (`nativeTurnDidFinish`).
        private var overlappedTurnLanded = false
        /// Where the reader is, and the only thing allowed to say so.
        ///
        /// `private(set)` is the point. Four separate places used to assign this directly
        /// and exactly **one** of them told the sentry, so every position guard — A1, G1,
        /// G2, G3 — was blind to the other three. The whole 覆蓋 page-turn style lived in
        /// that blind spot: turning pages with it reported nothing at all.
        ///
        /// Instrumenting the *paths* is what let that happen; a path can be added without
        /// anyone remembering. Instrumenting the *variable* cannot be bypassed, because
        /// assignment from outside `setCurrentPosition` no longer compiles.
        fileprivate private(set) var currentCoreTextPosition: CoreTextReadingPosition?

        /// Why the position is changing. A new caller has to choose, which is the job.
        enum PositionWrite {
            /// A turn that landed — any animation style, gesture or command.
            case settled(readerDriven: Bool, isPlaceholder: Bool)
            /// The navigator handed down a destination. Deliberately *not* a settle: the
            /// stack write that follows reports where it actually lands, and counting both
            /// would report one navigation twice.
            case externalTarget
        }

        func setCurrentPosition(_ position: CoreTextReadingPosition?, _ write: PositionWrite) {
            currentCoreTextPosition = position
            guard case let .settled(readerDriven, isPlaceholder) = write,
                  let position else { return }
            ReaderPositionSentry.shared.observeCommit(
                position,
                source: .pagedTurn,
                isPlaceholder: isPlaceholder,
                readerDriven: readerDriven
            )
        }
        private var pendingNavigation: PendingNavigation?
        weak var coverPageViewController: UIPageViewController?
        weak var instantPanPageViewController: UIPageViewController?
        // Swipe-up exit gesture state
        weak var swipeUpExitPanGesture: UIPanGestureRecognizer?
        private var swipeUpExitChipContainer: UIView?
        private weak var swipeUpExitChipIcon: UIImageView?
        private var swipeUpExitArmed = false
        private let swipeUpExitHaptic = UIImpactFeedbackGenerator(style: .medium)
        // Pull-down bookmark gesture state
        weak var pullDownBookmarkPanGesture: UIPanGestureRecognizer?
        weak var pullDownPageViewController: UIPageViewController?
        // 仿真 book-edge gate (`ReaderCurlBoundaryGate`)
        weak var curlBoundaryGatePan: UIPanGestureRecognizer?
        weak var curlBoundaryPageViewController: UIPageViewController?
        /// The hint in the gap the pulled page opens above itself. Parented to the
        /// page view controller's view just above its top edge, so it comes down
        /// with the page and shows in the gap the page leaves.
        private let pullDownHintLabel = UILabel()
        /// The page whose ribbon the finger is driving.
        private weak var pullDownRibbonHost: (any ReaderBookmarkRibbonHosting)?
        /// Read once at `.began`; the hint must not flip mid-drag because a
        /// neighbouring page settled underneath the finger.
        private var pullDownBookmarkWasBookmarked = false
        private var pullDownBookmarkPhase: ReaderPullDownBookmarkMotion.Phase = .pulling
        private let pullDownBookmarkHaptic = UIImpactFeedbackGenerator(style: .medium)
        private weak var callbackEngineObject: AnyObject?
        private var callbackEngineIdentifier: ObjectIdentifier?

        var isPageTransitioning: Bool {
            sessionCoordinator?.isPageTransitioning ?? false
        }

        var pageTurnDestination: ReaderPageTurnTarget? {
            sessionCoordinator?.pageTurnDestination
        }

        private var curlBackPageColor: UIColor {
            UIColor(currentTheme.backgroundColor)
        }

        fileprivate var pageStride: Int {
            isDoublePageSpread ? 2 : 1
        }

        private var fixedLayoutPairingProvider: FixedLayoutSpreadPairingProviding? {
            currentEngine as? FixedLayoutSpreadPairingProviding
        }

        private func nextDisplayPage(after page: Int) -> Int? {
            if isDoublePageSpread,
               let next = fixedLayoutPairingProvider?.nextFixedLayoutSpreadPage(after: page) {
                return next
            }
            guard isDoublePageSpread else {
                return page + 1 < currentEngine.totalPages ? page + 1 : nil
            }
            // The next spread opens after this one's last page: its partner, or the
            // spread's only page where its chapter ends on it.
            let start = currentEngine.spreadStart(containing: page)
            let last = currentEngine.spreadPartner(of: start, pageCount: currentEngine.totalPages) ?? start
            return last + 1 < currentEngine.totalPages ? last + 1 : nil
        }

        private func previousDisplayPage(before page: Int) -> Int? {
            if isDoublePageSpread,
               let previous = fixedLayoutPairingProvider?.previousFixedLayoutSpreadPage(before: page) {
                return previous
            }
            guard isDoublePageSpread else { return page > 0 ? page - 1 : nil }
            let start = currentEngine.spreadStart(containing: page)
            return start > 0 ? currentEngine.spreadStart(containing: start - 1) : nil
        }

        /// The page one turn away from `page`, nil at the book's edge. Spreads only: a
        /// spread is named by its pages' indices. Single pages turn by position
        /// (`turnTarget(_:from:)`).
        private func displayPage(_ step: ReaderPageTurnCommand.Step, from page: Int) -> Int? {
            switch step {
            case .forward: nextDisplayPage(after: page)
            case .backward: previousDisplayPage(before: page)
            }
        }

        /// Single pages turn the way the data source walks them: by position. A spread
        /// (and the mid spine's pairs) is named by its pages' indices.
        private var turnsByPosition: Bool {
            !isDoublePageSpread && !usesMidSpine
        }

        /// The page on screen, as the place a turn starts from.
        fileprivate func turnTarget(showing page: any PageIndexProviding & UIViewController) -> ReaderPageTurnTarget {
            ReaderPageTurnTarget(
                page: currentPageIndex(of: page),
                position: turnsByPosition ? committedReadingPosition(of: page) : nil
            )
        }

        /// The page one turn from `base`: nil at the book's edge, and nil from a page
        /// nobody has measured.
        ///
        /// A single page steps from its reading position, as `pageForward` /
        /// `pageBackward` do for a swipe. It used to step the global index by one, and
        /// a chapter that has not loaded is estimated at one page: from the last page of
        /// 第20章 a burst of taps (each stepping from the turn still playing) walked one
        /// index per chapter through 第21章 and 第22章 while they loaded and settled on
        /// 第23章 (回饋中心 #140, #119, #70). From a 載入中 page there is no next page to
        /// name until its chapter lands, so the turn is refused, as a swipe is.
        fileprivate func turnTarget(
            _ step: ReaderPageTurnCommand.Step,
            from base: ReaderPageTurnTarget
        ) -> ReaderPageTurnTarget? {
            guard turnsByPosition else {
                return displayPage(step, from: base.page).map(ReaderPageTurnTarget.page)
            }
            guard let position = base.position else { return nil }
            let next = switch step {
            case .forward: steppedPosition(.forward, from: position)
            case .backward: steppedPosition(.backward, from: position)
            }
            return next.flatMap(turnTarget(at:))
        }

        /// The page one step from `position` in reading order — the one walk every turn
        /// takes: a swipe, a tap, the curl's back, and the sentry's expectation of both.
        ///
        /// Nil from a page nobody has measured, so a turn waits for its chapter to land.
        /// One exception, for a real external failure: a chapter whose fetch failed
        /// never lands, and its 章節載入失敗 card offers only 重試, so waiting would leave
        /// the reader stuck there (the 晴天 half of 回饋中心 #70 is such a chapter). From
        /// its 載入中 page the turn steps over it, to the neighbouring chapter's edge —
        /// named by the chapter count, never by an estimate. Delete this once a failed
        /// chapter lays out a page of its own (its failure card as content).
        private func steppedPosition(
            _ step: ReaderPageTurnCommand.Step,
            from position: CoreTextReadingPosition
        ) -> CoreTextReadingPosition? {
            let walked = switch step {
            case .forward: currentEngine.positionAfter(position)
            case .backward: currentEngine.positionBefore(position)
            }
            if let walked { return walked }
            let spine = position.spineIndex
            guard currentEngine.chapterPagination(forSpine: spine, charOffset: 0) == nil,
                  hasChapterFailedToLoad(spine) else { return nil }
            let neighbour: CoreTextReadingPosition = switch step {
            case .forward: .chapterStart(spine + 1)
            case .backward: .chapterEnd(spine - 1)
            }
            // Out of the book's range at either edge. An engine may clamp an estimate
            // into range (TXT does), so the page it names must be in that chapter.
            guard neighbour.spineIndex >= 0,
                  let page = currentEngine.estimatedGlobalPage(for: neighbour),
                  currentEngine.localPosition(for: page).spineIndex == neighbour.spineIndex
            else { return nil }
            AppLogger.render("[FlipTrace] step over failed chapter=\(spine) to=\(neighbour)")
            return neighbour
        }

        /// A position as a turn target, numbered by the pagination live now.
        private func turnTarget(at position: CoreTextReadingPosition) -> ReaderPageTurnTarget? {
            (currentEngine.pageIndex(for: position) ?? currentEngine.estimatedGlobalPage(for: position))
                .map { ReaderPageTurnTarget(page: $0, position: position) }
        }

        /// A turn target renumbered against the pagination live now: a chapter landing
        /// while it waited in the queue renumbers every page after it.
        private func renumbered(_ target: ReaderPageTurnTarget) -> ReaderPageTurnTarget {
            target.position.flatMap(turnTarget(at:)) ?? target
        }

        /// Whether a turn would start from a page with nothing laid out to step through.
        fileprivate func isUnmeasured(_ base: ReaderPageTurnTarget) -> Bool {
            turnsByPosition && base.position.map {
                currentEngine.chapterPagination(forSpine: $0.spineIndex, charOffset: 0) == nil
            } ?? true
        }

        /// The page a turn lands on, built from its position when it has one.
        fileprivate func displayViewController(for target: ReaderPageTurnTarget) -> UIViewController {
            target.position.map { displayViewController(for: $0) } ?? displayViewController(at: target.page)
        }

        /// A turn target's snapshot. A position nobody has measured has nothing to draw.
        private func renderSnapshot(for target: ReaderPageTurnTarget) -> UIImage? {
            guard let position = target.position else { return renderSnapshotForDisplayPage(target.page) }
            return currentEngine.pageIndex(for: position).flatMap(renderSnapshotForDisplayPage)
        }

        private var usesCurlBackPages: Bool {
            pageTurnStyle == .curl && !isDoublePageSpread
        }

        /// Register a fresh user-initiated page turn and return the flip speed to
        /// use. Called once per user command; chained catch-up transitions read
        /// `activeTurnSpeed` without re-registering. A turn still on screen picks
        /// the new speed up at once, so a burst does not wait out a slow turn
        /// before the fast ones start.
        @discardableResult
        fileprivate func registerTurnSpeed() -> Float {
            let speed = turnPacer.registerTap(at: CACurrentMediaTime())
            speedUpTurnInFlight()
            return speed
        }

        /// Marks the tapped turn whose animations were just added under `layer`,
        /// their durations already divided by `builtInSpeed`.
        private func beginRetimableTurn(on layer: CALayer, builtInSpeed: Float) {
            endRetimableTurn()
            turnInFlight = (layer, max(builtInSpeed, 1))
        }

        /// Only ever faster: a turn that started quickly finishes quickly even if
        /// the tapping has eased off since.
        private func speedUpTurnInFlight() {
            guard let turn = turnInFlight else { return }
            let clockSpeed = activeTurnSpeed / turn.builtInSpeed
            guard clockSpeed > turn.layer.speed else { return }
            pageTurnTrace.speedUp(to: clockSpeed)
            ReaderTurnLayerClock.setSpeed(clockSpeed, on: turn.layer)
        }

        /// The turn has landed and nothing under its layer is animating any more.
        private func endRetimableTurn() {
            guard let turn = turnInFlight else { return }
            ReaderTurnLayerClock.reset(turn.layer)
            turnInFlight = nil
        }

        /// True while UIKit or one of our animations owns the page stack.
        fileprivate var isStackWriteBlocked: Bool { stackWriteGate.isBusy }
        fileprivate var isAnimatingTransition: Bool { stackWriteGate.isAnimatingTransition }

        fileprivate func beginAnimatedTransition() {
            stackWriteGate.beginTransition()
        }

        /// Ends the animation window and hands any owed stack write to `drainStackWrites`.
        fileprivate func endAnimatedTransition(on pageViewController: UIPageViewController) {
            stackWriteGate.endTransition()
            drainStackWrites(on: pageViewController)
        }

        fileprivate func deferExternalTarget() {
            _ = stackWriteGate.request(.externalTarget)
        }

        /// Replays the one write owed after UIKit gave the stack back.
        ///
        /// Always on the next runloop turn, never inline: a `setViewControllers` inside
        /// `didFinishAnimating` (or inside a transition completion) re-seeds
        /// `_UIQueuingScrollView` while it is still unwinding the just-finished scroll,
        /// which is how a slide page turn at a chapter boundary used to land a page too
        /// far. Same reasoning as `continueQueuedTransitionIfNeeded`.
        private func drainStackWrites(on pageViewController: UIPageViewController) {
            guard stackWriteGate.hasPendingWrites, !stackWriteGate.isBusy else { return }
            DispatchQueue.main.async { [weak self, weak pageViewController] in
                guard let self, let pageViewController else { return }
                guard let write = self.stackWriteGate.drain() else { return }
                AppLogger.render("[FlipTrace] stackWrite replay \(write)")
                switch write {
                case .chapterReady, .appearance:
                    // A deferred write is already owed; the spine that prompted it is not
                    // recorded because the placement is driven by the current position.
                    self.handleChapterReady(nil, on: pageViewController)
                case .link(let page):
                    self.applyLinkNavigation(to: page, on: pageViewController)
                case .externalTarget:
                    self.applyDeferredExternalTarget(on: pageViewController)
                case .visibleRefresh:
                    self.applyDeferredVisibleRefresh(on: pageViewController)
                }
            }
        }

        /// Applies an external target that arrived while the stack was owned elsewhere.
        /// A cancelled turn can settle on the page it started from, which publishes no
        /// binding change and therefore no further `updateUIViewController` pass —
        /// without this replay the jump would be stranded until the next unrelated
        /// re-render.
        private func applyDeferredExternalTarget(on pageViewController: UIPageViewController) {
            guard let position = externalTargetPosition else { return }
            let targetVC = displayViewController(for: position)
            setPage(targetVC, on: pageViewController, layoutNow: true)
            guard !isPlaceholderDisplay(targetVC) else { return }
            completeExternalTarget()
        }

        /// The external target is on screen as a real page, so nothing is owed for it any more.
        ///
        /// Setting the target parks a `pendingNavigation` (`externalTargetPosition.didSet`, and
        /// `init` for the opening position) for the case it lands on a 載入中 page, which
        /// `handleChapterReady` then swaps for the real one. Landing on a real page has to take
        /// that back. Left behind, it is replayed by the next chapter to lay out — a neighbour
        /// preloading after the opening transition, the next chapter's fetch — over every turn
        /// made since, and the reader is taken back to the page the book opened on (feedback #112).
        fileprivate func completeExternalTarget() {
            pendingNavigation = nil
            let clear = clearExternalTargetPosition
            DispatchQueue.main.async { clear() }
        }

        /// Applies a refresh that waited for a swipe. The commit's position is where the
        /// reader was when the refresh was requested; a swipe that landed since is the
        /// newer intent, and placing the old position would undo the turn.
        private func applyDeferredVisibleRefresh(on pageViewController: UIPageViewController) {
            guard let deferred = deferredVisibleRefresh else { return }
            deferredVisibleRefresh = nil
            var commit = deferred.commit
            if let shown = currentCoreTextPosition, shown != deferred.shownWhenDeferred {
                commit = ReaderVisibleRefreshCommit(
                    transactionID: commit.transactionID,
                    mode: commit.mode,
                    position: shown
                )
            }
            applyVisibleRefresh(commit, on: pageViewController, completion: deferred.completion)
        }

        /// Re-places the page after the theme or spread mode changed. Mid-swipe the write
        /// waits for the stack like every other (the same crash as a deferred refresh);
        /// a pending external target is owed instead when there is one, since that is
        /// where this placement would have gone.
        fileprivate func placeAfterAppearanceChange(
            _ target: () -> UIViewController,
            on pageViewController: UIPageViewController,
            layoutNow: Bool = false
        ) {
            let write: ReaderStackWrite = externalTargetPosition != nil ? .externalTarget : .appearance
            guard stackWriteGate.request(write) == .performNow else { return }
            let placed = target()
            setPage(placed, on: pageViewController, layoutNow: layoutNow)
            guard externalTargetPosition != nil else { return }
            guard !isPlaceholderDisplay(placed) else {
                // The one-shot is spent; `pendingNavigation` still carries the target to
                // the chapter's landing.
                let clear = clearExternalTargetPosition
                DispatchQueue.main.async { clear() }
                return
            }
            completeExternalTarget()
        }

        /// The single non-animated stack writer. Every code path that places a page
        /// without animation (appearance rebuilds, position commands, chapter-ready
        /// refreshes, snapshot swaps, initial alignment) goes through here, so the
        /// highlight/stack/sync sequence can't drift between call sites. Animated
        /// transitions go through performProgrammaticTransition instead.
        @discardableResult
        fileprivate func setPage(
            _ targetVC: UIViewController,
            on pageViewController: UIPageViewController,
            direction: UIPageViewController.NavigationDirection = .forward,
            layoutNow: Bool = false,
            notifyFallback: Bool = true
        ) -> Int? {
            let stackWriteTrace = pageTurnTrace.beginStackWrite(targetVC)
            defer { pageTurnTrace.endStep(stackWriteTrace) }
            applyPlaybackHighlight(to: targetVC)
            // UIKit drops the neighbours it holds and asks again for the new stack.
            placeholderNeighbours.neighboursReplaced()
            pageViewController.setViewControllers(
                viewControllerStack(startingWith: targetVC),
                direction: direction,
                animated: false
            )
            if layoutNow {
                pageViewController.view.layoutIfNeeded()
            }
            let shownPage = syncStablePosition(afterShowing: targetVC, notifyFallback: notifyFallback)
            // Opening, a jump or a chapter landing: no turn has settled to warm the
            // neighbours, so the first swipe would draw its page mid-gesture.
            if let page = (targetVC as? any PageIndexProviding)?.globalPageIndex {
                prefetchPages(around: page)
            }
            return shownPage
        }

        /// Draws the pages a turn from `page` will show before the turn asks for them.
        /// A spread turns two pages at a time, so the next spread is drawn too.
        fileprivate func prefetchPages(around page: Int) {
            currentEngine.prefetchPageImages(around: page)
            if isDoublePageSpread {
                currentEngine.prefetchPageImages(around: page + pageStride)
            }
        }

        /// A refresh that arrived while UIKit owned the stack, with the position showing
        /// when it first had to wait.
        private var deferredVisibleRefresh: (
            commit: ReaderVisibleRefreshCommit,
            shownWhenDeferred: CoreTextReadingPosition?,
            completion: (UInt64, ReaderVisibleRefreshOutcome) -> Void
        )?

        func applyVisibleRefresh(
            _ commit: ReaderVisibleRefreshCommit,
            on pageViewController: UIPageViewController,
            completion: @escaping (UInt64, ReaderVisibleRefreshOutcome) -> Void
        ) {
            guard commit.mode == .paged,
                  commit.transactionID != lastAppliedRefreshTransactionID
            else { return }
            // A setting changed here or synced from iCloud can re-lay out the book in the
            // middle of a swipe, and writing the stack then is "No view controller managing
            // visible view" (Crashlytics 86f0a957). The host re-delivers the commit on every
            // update pass until it is acknowledged, which only refreshes this slot.
            guard stackWriteGate.request(.visibleRefresh) == .performNow else {
                deferredVisibleRefresh = (
                    commit,
                    deferredVisibleRefresh.map { $0.shownWhenDeferred } ?? currentCoreTextPosition,
                    completion
                )
                return
            }

            let target = displayViewController(for: commit.position)
            guard !isPlaceholderDisplay(target) else {
                completion(
                    commit.transactionID,
                    .failed(.layoutUnavailable(commit.position.spineIndex))
                )
                return
            }
            _ = setPage(target, on: pageViewController, layoutNow: true)
            lastAppliedRefreshTransactionID = commit.transactionID
            completion(commit.transactionID, .applied)
        }

        fileprivate func viewControllerStack(startingWith viewController: UIViewController) -> [UIViewController] {
            stackWriteTotalPages = currentEngine.totalPages
            guard usesMidSpine else { return [viewController] }
            // Display controllers open a spread (`makeDisplayViewController`), so this is
            // the spread's first page in reading order.
            let firstPage = (viewController as? any PageIndexProviding & UIViewController)
                .map { currentPageIndex(of: $0) } ?? 0
            return midSpineStack(first: viewController, second: midSpinePartner(of: firstPage))
        }

        /// A spread's two pages as UIKit lays them out: left first. UIKit does not mirror a
        /// mid spine for right-to-left content — `semanticContentAttribute` leaves index 0
        /// on the left (measured 2026-10-27, iOS 27.1) — so an RTL book's earlier page is
        /// the second one.
        private func midSpineStack(first: UIViewController, second: UIViewController) -> [UIViewController] {
            isRTL ? [second, first] : [first, second]
        }

        /// The page the reader is on. Around a mid spine UIKit holds two, and the reader is
        /// on the spread's first page in reading order — on the right in an RTL book, where
        /// it is not `viewControllers.first`. Everything that asks "which page is showing"
        /// asks here.
        fileprivate func readingPage(of pageViewController: UIPageViewController) -> UIViewController? {
            readingPage(in: pageViewController.viewControllers ?? [])
        }

        private func readingPage(in viewControllers: [UIViewController]) -> UIViewController? {
            guard usesMidSpine else { return viewControllers.first }
            return viewControllers
                .compactMap { $0 as? any PageIndexProviding & UIViewController }
                .min { $0.globalPageIndex < $1.globalPageIndex }
        }

        /// The first page of the mid-spine spread holding `page`. Spreads pair within a
        /// chapter (`ReaderSpreadPairing`), as composed spreads do
        /// (`spreadViewController(containingPage:)`).
        private func midSpineSpreadStart(containing page: Int) -> Int {
            let totalPages = currentEngine.totalPages
            let clamped = totalPages > 0 ? max(0, min(page, totalPages - 1)) : 0
            return currentEngine.spreadStart(containing: clamped)
        }

        private func isSpreadStart(_ page: Int) -> Bool {
            currentEngine.spreadStart(containing: page) == page
        }

        private func midSpineBlank(facing page: Int) -> ReaderSpreadBlankPageViewController {
            ReaderSpreadBlankPageViewController(
                facingPage: page,
                backgroundColor: UIColor(currentTheme.backgroundColor)
            )
        }

        /// One page, as UIKit turns it around a mid spine. Not `displayViewController(at:)`,
        /// which opens the spread holding the page.
        private func midSpinePage(at index: Int) -> UIViewController {
            let page = installAccessibilityActions(on: currentEngine.pageViewController(at: index))
            applyPlaybackHighlight(to: page)
            return page
        }

        /// The page facing a spread's first page: the next page of its chapter, or a blank
        /// page where the chapter or the book ends on a spread's first page
        /// (`ReaderSpreadBlankPageViewController`).
        private func midSpinePartner(of firstPage: Int) -> UIViewController {
            guard let partner = currentEngine.spreadPartner(of: firstPage, pageCount: curlNeighbourPageCount) else {
                return midSpineBlank(facing: firstPage)
            }
            return midSpinePage(at: partner)
        }

        /// The data source around a mid spine, one page at a time in reading order: the
        /// back of the sheet UIKit lifts is the page after the one on its front.
        private func midSpinePage(after viewController: UIViewController) -> UIViewController? {
            // A blank closes its spread; the next spread opens on the next chapter.
            if let blank = viewController as? ReaderSpreadBlankPageViewController {
                let next = blank.facingPage + 1
                return next < curlNeighbourPageCount ? midSpinePage(at: next) : nil
            }
            guard let page = (viewController as? any PageIndexProviding & UIViewController)
                .map({ currentPageIndex(of: $0) }) else { return nil }
            // A spread's first page is always followed — by its partner, blank or not. UIKit
            // asks for a sheet's two sides in turn, and a nil for the second after a page
            // for the first is "number required (2)".
            if isSpreadStart(page) { return midSpinePartner(of: page) }
            guard page + 1 < curlNeighbourPageCount else { return nil }
            return midSpinePage(at: page + 1)
        }

        private func midSpinePage(before viewController: UIViewController) -> UIViewController? {
            if let blank = viewController as? ReaderSpreadBlankPageViewController {
                return midSpinePage(at: blank.facingPage)
            }
            guard let page = (viewController as? any PageIndexProviding & UIViewController)
                    .map({ currentPageIndex(of: $0) }),
                  page > 0 else { return nil }
            let previous = page - 1
            // Before a spread's first page is the previous spread's second side: a blank
            // where the previous chapter ended on a spread's first page.
            if isSpreadStart(page), isSpreadStart(previous) {
                return midSpineBlank(facing: previous)
            }
            return midSpinePage(at: previous)
        }

        private var curlNeighbourPageCount: Int {
            max(currentEngine.totalPages, stackWriteTotalPages)
        }

        /// The back of the sheet whose front shows `position`. A back is named by its front's
        /// reading position, never by an index: an earlier chapter landing with a different
        /// page count renumbers every page after it while the sheet is in UIKit's hands, and
        /// a back stepping from its build-time index turned onto the wrong page (回饋中心
        /// #118). The index below is only today's name for the page, for its snapshot.
        private func curlBackPage(behind position: CoreTextReadingPosition) -> PageBackViewController? {
            currentEngine.estimatedGlobalPage(for: position).map { curlBackPage(onPage: $0, behind: position) }
        }

        /// The back of the sheet a turn lifts. A 載入中 page inside a chapter nobody has
        /// measured has no position — `committedReadingPosition(of:)` refuses to guess
        /// one — so its back is named by the page it stands for, carries no position
        /// either, and like every page with nothing laid out shows the theme colour.
        private func curlBackPage(of sheet: UIViewController) -> PageBackViewController? {
            if let position = committedReadingPosition(of: sheet) {
                return curlBackPage(behind: position)
            }
            guard isPlaceholderDisplay(sheet), let placeholder = sheet as? any PageIndexProviding else { return nil }
            return curlBackPage(onPage: placeholder.globalPageIndex, behind: nil)
        }

        private func curlBackPage(onPage contentPage: Int, behind position: CoreTextReadingPosition?) -> PageBackViewController {
            let snapshotTrace = pageTurnTrace.beginCurlBack(page: contentPage)
            // An estimate names a page nobody has measured; it has nothing to draw.
            let renderedPageImage = position.flatMap { currentEngine.pageIndex(for: $0) }
                .flatMap { currentEngine.renderSnapshot(forPage: $0) }
            pageTurnTrace.endCurlBack(snapshotTrace, hasImage: renderedPageImage != nil)
            return PageBackViewController(
                virtualIndex: ReaderCurlVirtualIndex.backIndex(
                    forLogicalPage: contentPage,
                    isRTL: isRTL
                ),
                logicalPageIndex: contentPage,
                globalPageIndex: contentPage,
                backgroundColor: curlBackPageColor,
                // The back is the same fully composed page, mirrored by
                // PageBackViewController. This preserves dark mode, built-in/custom
                // colors, custom images, and text without leaking the next page.
                // If an unloaded/FXL provider cannot snapshot yet, the controller
                // keeps the effective theme/custom color as a crash-safe back. Remove
                // that fallback once every PageRenderingProvider supports snapshots.
                renderedPageImage: renderedPageImage,
                readingPosition: position
            )
        }

        /// The stack an animated curl turns onto: the target, and the back of the sheet
        /// UIKit lifts, named as the interactive curl names it (`pageForward`,
        /// `pageBackward`). Forward, the sheet is the page on screen; backward, it is the
        /// target. Both are at hand whether or not the target is laid out, and a sheet
        /// with no position still has a back (`curlBackPage(of:)`). The back used to be
        /// named from the page before the target, which a 載入中 page does not have: a tap
        /// that ran ahead of loading turned onto it without the curl, because UIKit cannot
        /// animate a double-sided curl without a back.
        fileprivate func transitionViewControllerStack(
            startingWith viewController: UIViewController,
            animated: Bool,
            lifting visibleViewController: UIViewController?,
            visiblePage: Int
        ) -> [UIViewController] {
            guard usesCurlBackPages,
                  animated,
                  let page = viewController as? any PageIndexProviding & UIViewController else {
                return viewControllerStack(startingWith: viewController)
            }
            let sheet = page.globalPageIndex >= visiblePage ? visibleViewController : viewController
            guard let backPage = sheet.flatMap(curlBackPage(of:)) else {
                return viewControllerStack(startingWith: viewController)
            }
            stackWriteTotalPages = currentEngine.totalPages
            return [viewController, backPage]
        }

        init(engine: any PageRenderingProvider,
             pageTurnStyle: PageTurnStyle,
             theme: ReaderTheme,
             playbackHighlight: ReaderPlaybackHighlight?,
             isRTL: Bool,
             isDoublePageSpread: Bool,
             spreadGutter: CGFloat,
             sessionCoordinator: ReaderSessionCoordinator?,
             externalTargetPosition: CoreTextReadingPosition?,
             clearExternalTargetPosition: @escaping () -> Void,
             currentPage: Binding<Int>,
             onPageChanged: @escaping (Int, CoreTextReadingPosition?) -> Void,
             onTapZone: @escaping (TouchAction) -> Void,
             onUserPageTurnBegan: @escaping () -> Void = {},
             onSwipeUpExit: @escaping () -> Void = {},
             isCurrentPageBookmarked: @escaping () -> Bool = { false },
             onPullDownBookmark: @escaping () -> Void = {}) {
            self.currentEngine = engine
            self.pageTurnStyle = pageTurnStyle
            self.pageTurnTrace = ReaderPageTurnTrace(pageTurnStyle: pageTurnStyle)
            self.currentTheme = theme
            self.currentPlaybackHighlight = playbackHighlight
            self.isRTL = isRTL
            self.isDoublePageSpread = isDoublePageSpread
            self.pagingAdapter = PageViewControllerPagingAdapterDescriptor(
                pageTurnStyle: pageTurnStyle,
                isDoublePageSpread: isDoublePageSpread,
                pairsOwnSpreads: engine is FixedLayoutSpreadPairingProviding,
                rendersSnapshots: engine.rendersPageSnapshots
            )
            self.spreadGutter = spreadGutter
            self.sessionCoordinator = sessionCoordinator
            self.externalTargetPosition = externalTargetPosition
            self.clearExternalTargetPosition = clearExternalTargetPosition
            self._currentPage = currentPage
            self.onPageChanged = onPageChanged
            self.onTapZone = onTapZone
            self.onUserPageTurnBegan = onUserPageTurnBegan
            self.onSwipeUpExit = onSwipeUpExit
            self.isCurrentPageBookmarked = isCurrentPageBookmarked
            self.onPullDownBookmark = onPullDownBookmark
            if let externalTargetPosition {
                // Direct, because a method call before `super.init` does not compile. Safe
                // to leave outside the funnel only because `.externalTarget` reports
                // nothing anyway — the stack write that follows is what lands and reports.
                self.currentCoreTextPosition = externalTargetPosition
                self.pendingNavigation = PendingNavigation(target: .position(externalTargetPosition))
            }
        }

        isolated deinit {
            clearEngineCallbacks()
        }

        func bindEngineCallbacks(to engine: any PageRenderingProvider, pageViewController: UIPageViewController) {
            let identifier = ObjectIdentifier(engine as AnyObject)
            if callbackEngineIdentifier == identifier {
                return
            }

            clearEngineCallbacks()
            callbackEngineObject = engine as AnyObject
            callbackEngineIdentifier = identifier

            engine.onChapterReady = { [weak self, weak pageViewController] spineIndex in
                DispatchQueue.main.async {
                    guard let self, let pageViewController else { return }
                    guard self.callbackEngineIdentifier == identifier else { return }
                    AppLogger.render(
                        "[StartupTrace][ReaderView.Coordinator] onChapterReady spine=\(spineIndex.map(String.init) ?? "all") currentPage=\(self.currentPage) enginePage=\(engine.currentPage) totalPages=\(engine.totalPages)"
                    )
                    if let spineIndex { self.unresolvedChapters.removeValue(forKey: spineIndex) }
                    let chapterReadyTrace = self.pageTurnTrace.beginChapterReady(spine: spineIndex)
                    self.handleChapterReady(spineIndex, on: pageViewController)
                    self.pageTurnTrace.endStep(chapterReadyTrace)
                }
            }

            engine.onChapterLayoutUnresolved = { [weak self] spineIndex, outcome in
                DispatchQueue.main.async {
                    guard let self else { return }
                    guard self.callbackEngineIdentifier == identifier else { return }
                    self.unresolvedChapters[spineIndex] = outcome
                }
            }

            engine.onNavigateToPage = { [weak self] page in
                DispatchQueue.main.async {
                    guard let self else { return }
                    guard self.callbackEngineIdentifier == identifier else { return }
                    self.handleNavigate(to: page)
                }
            }

            if let linkEngine = engine as? any LinkNavigationProviding {
                linkEngine.onLinkNavigate = { [weak self, weak pageViewController] page in
                    DispatchQueue.main.async {
                        guard let self, let pageViewController else { return }
                        guard self.callbackEngineIdentifier == identifier else { return }
                        self.handleLinkNavigate(to: page, on: pageViewController)
                    }
                }
            }

            if engine.currentPage > 0, currentPage == 0 {
                handleNavigate(to: engine.currentPage)
            }
        }

        private func clearEngineCallbacks() {
            if let engine = callbackEngineObject as? any PageRenderingProvider {
                engine.onChapterReady = nil
                engine.onChapterLayoutUnresolved = nil
                engine.onNavigateToPage = nil
            }
            if let linkEngine = callbackEngineObject as? any LinkNavigationProviding {
                linkEngine.onLinkNavigate = nil
            }
            callbackEngineObject = nil
            callbackEngineIdentifier = nil
            unresolvedChapters.removeAll()
        }

        fileprivate func displayViewController(at index: Int) -> UIViewController {
            installAccessibilityActions(on: makeDisplayViewController(at: index))
        }

        private func makeDisplayViewController(at index: Int) -> UIViewController {
            // Around a mid spine the spread is its first page; `viewControllerStack`
            // puts the partner beside it.
            if usesMidSpine {
                return currentEngine.pageViewController(at: midSpineSpreadStart(containing: index))
            }
            guard isDoublePageSpread else {
                return currentEngine.pageViewController(at: index)
            }

            let totalPages = currentEngine.totalPages
            let clamped = totalPages > 0 ? max(0, min(index, totalPages - 1)) : 0
            if let fixedLayoutPair = fixedLayoutPairingProvider?.fixedLayoutSpreadPair(containing: clamped),
               fixedLayoutPair.isSinglePage {
                return currentEngine.pageViewController(at: fixedLayoutPair.globalPageIndex)
            }
            return spreadViewController(containingPage: clamped)
        }

        fileprivate func displayViewController(for position: CoreTextReadingPosition) -> UIViewController {
            installAccessibilityActions(on: makeDisplayViewController(for: position))
        }

        private func makeDisplayViewController(for position: CoreTextReadingPosition) -> UIViewController {
            guard isDoublePageSpread || usesMidSpine else {
                return currentEngine.pageViewController(for: position)
            }

            if let page = currentEngine.pageIndex(for: position) {
                return makeDisplayViewController(at: page)
            }

            // The chapter is not laid out, so no spread can be paired yet. The 載入中 page
            // that carries `position` stands in for the spread until the chapter lands and
            // `handleChapterReady` pairs the real one. A spread built from the page's
            // estimated index named whatever the estimates put there — the previous
            // chapter's end, or its own start — and that became the saved position
            // (回饋中心 #182).
            let placeholder = currentEngine.pageViewController(for: position)
            if usesMidSpine { return placeholder }
            return ReaderSpreadPageViewController(
                globalPageIndex: (placeholder as? any PageIndexProviding)?.globalPageIndex
                    ?? currentEngine.estimatedGlobalPage(for: position)
                    ?? 0,
                primaryViewController: placeholder,
                secondaryViewController: nil,
                isRTL: isRTL,
                gutter: spreadGutter,
                backgroundColor: UIColor(currentTheme.backgroundColor)
            )
        }

        /// Single funnel for VoiceOver wiring: every page the coordinator hands to
        /// UIPageViewController — visible page, data-source neighbours, spread halves —
        /// passes through here, so a page can never reach the screen unreachable to
        /// VoiceOver. `onTapZone` is the same sink the tap zones use, so the
        /// accessibility commands and the touch commands stay one path.
        @discardableResult
        private func installAccessibilityActions(on viewController: UIViewController) -> UIViewController {
            switch viewController {
            case let page as CoreTextPageViewController:
                page.accessibilityUsesRTLPageOrder = isRTL
                page.voiceOverFocus = pageVoiceOverFocus(for: page.globalPageIndex)
                page.onAccessibilityAction = { [weak self] action in
                    self?.performAccessibilityAction(action)
                }
            case let page as BrowserLayoutPageViewController:
                page.accessibilityUsesRTLPageOrder = isRTL
                page.voiceOverFocus = pageVoiceOverFocus(for: page.globalPageIndex)
                page.onAccessibilityAction = { [weak self] action in
                    self?.performAccessibilityAction(action)
                }
            case let placeholder as PlaceholderPageViewController:
                placeholder.voiceOverFocus = pageVoiceOverFocus(for: placeholder.globalPageIndex)
                placeholder.onAccessibilityAction = { [weak self] action in
                    self?.performAccessibilityAction(action)
                }
            case let failure as BrowserChapterFailureViewController:
                failure.voiceOverFocus = pageVoiceOverFocus(for: failure.globalPageIndex)
                failure.onAccessibilityAction = { [weak self] action in
                    self?.performAccessibilityAction(action)
                }
            case let spread as ReaderSpreadPageViewController:
                spread.pageViewControllers.forEach { _ = installAccessibilityActions(on: $0) }
            default:
                break
            }
            return viewController
        }

        /// Around a mid spine both pages of a spread appear together, and whichever appeared
        /// last would take VoiceOver's focus — the later page in a left-to-right book. Only
        /// the spread's first page reports, so a turn lands on it; the other page is read by
        /// swiping on from there.
        private func pageVoiceOverFocus(for page: Int) -> ReaderPageVoiceOverFocus? {
            guard usesMidSpine else { return voiceOverFocus }
            return isSpreadStart(page) ? voiceOverFocus : nil
        }

        private func performAccessibilityAction(_ action: TouchAction) {
            DispatchQueue.main.async { self.onTapZone(action) }
        }

        /// Build the two-page spread that contains `page`, snapping to the chapter's own
        /// pairing (`ReaderSpreadPairing`) so the same page always opens the same spread
        /// whatever the entry (TOC jump, position restore) and whichever other chapters
        /// are laid out. A chapter ending on a spread's first page leaves its second side
        /// empty.
        private func spreadViewController(containingPage page: Int) -> UIViewController {
            if let fixedLayoutPair = fixedLayoutPairingProvider?.fixedLayoutSpreadPair(containing: page) {
                let left = fixedLayoutPair.leftPage.map { currentEngine.pageViewController(at: $0) }
                let right = fixedLayoutPair.rightPage.map { currentEngine.pageViewController(at: $0) }
                return ReaderSpreadPageViewController(
                    globalPageIndex: fixedLayoutPair.globalPageIndex,
                    leftViewController: left,
                    rightViewController: right,
                    gutter: spreadGutter,
                    backgroundColor: UIColor(currentTheme.backgroundColor)
                )
            }

            let pairStart = currentEngine.spreadStart(containing: page)
            let primary = currentEngine.pageViewController(at: pairStart)
            let secondary = currentEngine.spreadPartner(of: pairStart, pageCount: currentEngine.totalPages)
                .map { currentEngine.pageViewController(at: $0) }

            return ReaderSpreadPageViewController(
                globalPageIndex: pairStart,
                primaryViewController: primary,
                secondaryViewController: secondary,
                isRTL: isRTL,
                gutter: spreadGutter,
                backgroundColor: UIColor(currentTheme.backgroundColor)
            )
        }

        /// Chapters whose last layout attempt finished without one, and why.
        ///
        /// Written by `onChapterLayoutUnresolved`, cleared by `onChapterReady`. This is
        /// bookkeeping for the detector below and nothing else — it never triggers a
        /// re-layout. `Technotes/ReaderChapterSupply.md` rules out the self-healing poll
        /// that used to live here; observing is not repairing.
        fileprivate var unresolvedChapters: [Int: ChapterLayoutOutcome] = [:]

        /// A 載入中 page the reader is still looking at when they try to turn again.
        ///
        /// No timer: the trigger is the user's own next gesture, which is also the
        /// moment the symptom is real to them. Reported once per chapter — someone
        /// stuck on one swipes repeatedly, and an anomaly per swipe would bury the log
        /// it is supposed to make readable.
        private func reportStuckPlaceholderIfNeeded(showing viewController: UIViewController) {
            guard isPlaceholderDisplay(viewController),
                  let position = (viewController as? CoreTextReadingPositionProviding)?
                      .coreTextReadingPosition,
                  let outcome = unresolvedChapters[position.spineIndex]
            else { return }

            // Cleared so a run of swipes produces one report, not one each. The next
            // failed attempt on this chapter writes it back.
            unresolvedChapters.removeValue(forKey: position.spineIndex)

            AppLogger.anomaly(
                localized("章節停在載入中且沒有再次嘗試"),
                category: .reader,
                detail: [
                    "chapter=\(position.spineIndex)",
                    "charOffset=\(position.charOffset)",
                    "outcome=\(outcome.rawValue)",
                    "laidOut=\(currentEngine.chapterPagination(forSpine: position.spineIndex, charOffset: 0) != nil)",
                    "totalPages=\(currentEngine.totalPages)",
                ].joined(separator: "\n")
            )
        }

        fileprivate func isPlaceholderDisplay(_ viewController: UIViewController) -> Bool {
            if viewController is PlaceholderPageViewController { return true }
            if let spread = viewController as? ReaderSpreadPageViewController {
                return spread.containsPlaceholderPage
            }
            return false
        }

        private func renderSnapshotForDisplayPage(_ page: Int) -> UIImage? {
            guard isDoublePageSpread else {
                return currentEngine.renderSnapshot(forPage: page)
            }

            if let fixedLayoutPair = fixedLayoutPairingProvider?.fixedLayoutSpreadPair(containing: page) {
                guard !fixedLayoutPair.isSinglePage else {
                    return currentEngine.renderSnapshot(forPage: fixedLayoutPair.globalPageIndex)
                }
                let leftImage = fixedLayoutPair.leftPage.flatMap { currentEngine.renderSnapshot(forPage: $0) }
                let rightImage = fixedLayoutPair.rightPage.flatMap { currentEngine.renderSnapshot(forPage: $0) }
                guard leftImage != nil || rightImage != nil else { return nil }
                let reference = leftImage ?? rightImage!
                let pageWidth = reference.size.width
                let pageHeight = max(leftImage?.size.height ?? reference.size.height, rightImage?.size.height ?? reference.size.height)
                let resultSize = CGSize(width: pageWidth * 2 + spreadGutter, height: pageHeight)
                let renderer = UIGraphicsImageRenderer(size: resultSize)
                return renderer.image { context in
                    UIColor(currentTheme.backgroundColor).setFill()
                    context.fill(CGRect(origin: .zero, size: resultSize))
                    leftImage?.draw(in: CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight))
                    rightImage?.draw(in: CGRect(
                        x: pageWidth + spreadGutter,
                        y: 0,
                        width: pageWidth,
                        height: pageHeight
                    ))
                }
            }

            // The pages the spread on screen pairs (`displayViewController`): a chapter that
            // ends on an odd page leaves its last spread's second side blank, and the next
            // chapter's first page drawn there vanished when the turn landed.
            let pairStart = currentEngine.spreadStart(containing: page)
            guard let primary = currentEngine.renderSnapshot(forPage: pairStart) else { return nil }
            let secondary: UIImage?
            if let secondaryPage = currentEngine.spreadPartner(of: pairStart, pageCount: currentEngine.totalPages) {
                guard let image = currentEngine.renderSnapshot(forPage: secondaryPage) else { return nil }
                secondary = image
            } else {
                secondary = nil
            }

            let pageWidth = primary.size.width
            let pageHeight = max(primary.size.height, secondary?.size.height ?? primary.size.height)
            let resultSize = CGSize(width: pageWidth * 2 + spreadGutter, height: pageHeight)
            let renderer = UIGraphicsImageRenderer(size: resultSize)
            return renderer.image { context in
                UIColor(currentTheme.backgroundColor).setFill()
                context.fill(CGRect(origin: .zero, size: resultSize))

                let leftImage = isRTL ? secondary : primary
                let rightImage = isRTL ? primary : secondary
                leftImage?.draw(in: CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight))
                rightImage?.draw(in: CGRect(
                    x: pageWidth + spreadGutter,
                    y: 0,
                    width: pageWidth,
                    height: pageHeight
                ))
            }
        }

        /// `spineIndex` is the chapter whose layout landed, or nil for a change that
        /// affects the whole book (page offsets rebuilt, appearance applied).
        ///
        /// Every layout install announces itself, neighbours included, so most calls here
        /// concern a chapter the reader is not looking at. Such a chapter changes only where
        /// the visible page falls in the global numbering — `spinePageOffsets` shifted — so
        /// republish that index for the footer and leave the stack alone. Rewriting it would
        /// re-create the visible page controller once per preloaded chapter, while the reader
        /// is simply reading.
        ///
        /// A placeholder must never take that shortcut: `committedReadingPosition` refuses to
        /// guess a position for one, which is exactly the stuck-載入中 case this path exists
        /// to resolve. That holds for one UIKit holds off screen as well as one on screen: a
        /// 載入中 page the data source vended for this chapter is shown by the next turn
        /// unless the stack is re-placed now (`ReaderPlaceholderNeighbours`).
        private func handleChapterReady(
            _ spineIndex: Int?,
            on pageViewController: UIPageViewController
        ) {
            let replacesHeldPlaceholder = spineIndex.map {
                placeholderNeighbours.layoutLanded(forChapter: $0)
            } ?? false
            if let spineIndex,
               !replacesHeldPlaceholder,
               pendingNavigation == nil,
               externalTargetPosition == nil,
               let visible = readingPage(of: pageViewController),
               let visiblePosition = committedReadingPosition(of: visible),
               visiblePosition.spineIndex != spineIndex,
               // Around a mid spine the spread's other page is on screen too, and can
               // be the 載入中 page of the chapter that just landed.
               !(usesMidSpine && (pageViewController.viewControllers ?? []).contains {
                   committedReadingPosition(of: $0)?.spineIndex == spineIndex
               }) {
                // Another chapter landed; the reader's page is untouched, and so is where on it
                // they are. Its start would overwrite a restored place mid-page (回饋中心 #247).
                let position = settledPosition(of: visible, readerDriven: false) ?? visiblePosition
                if let page = currentEngine.pageIndex(for: position) {
                    publishCurrentPage(page, position: position, notify: true)
                }
                return
            }
            guard stackWriteGate.request(.chapterReady) == .performNow else { return }
            let engine = currentEngine
            let fallbackPage = max(0, min(currentPage, max(engine.totalPages - 1, 0)))
            let freshVC: UIViewController
            let targetPage: Int

            if let pendingNavigation,
               let resolved = resolvedNavigation(pendingNavigation.target) {
                freshVC = resolved.viewController
                targetPage = resolved.page
                self.pendingNavigation = nil
            } else if let position = currentCoreTextPosition {
                freshVC = displayViewController(for: position)
                targetPage = engine.pageIndex(for: position)
                    ?? (freshVC as? any PageIndexProviding)?.globalPageIndex
                    ?? fallbackPage
            } else {
                targetPage = fallbackPage
                freshVC = displayViewController(at: targetPage)
            }
            AppLogger.render(
                "[StartupTrace][ReaderView.Coordinator] handleChapterReady targetPage=\(targetPage) fallbackPage=\(fallbackPage)"
            )

            var direction: UIPageViewController.NavigationDirection
            if let first = readingPage(of: pageViewController) as? (any PageIndexProviding & UIViewController) {
                direction = targetPage >= currentPageIndex(of: first) ? .forward : .reverse
            } else {
                direction = .forward
            }
            if isRTL { direction = direction == .forward ? .reverse : .forward }

            let resolved = setPage(freshVC, on: pageViewController, direction: direction, notifyFallback: false)
            AppLogger.render(
                "[StartupTrace][ReaderView.Coordinator] handleChapterReady syncedPage=\(resolved ?? -1)"
            )
            if let target = externalTargetPosition,
               let resolved,
               currentEngine.pageIndex(for: target) == resolved {
                externalTargetPosition = nil
                clearExternalTargetPosition()
            }
        }

        private func publishCurrentPage(
            _ page: Int,
            position: CoreTextReadingPosition? = nil,
            notify: Bool
        ) {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }

                // Latest intent wins (Readium-style): while a page-turn burst is
                // still chaining (a queued transition was handed off and has not
                // settled yet), this settle is intermediate. Writing it back would
                // drag the binding behind the user's newest taps — eating them and
                // triggering reverse "correction" transitions. The final transition
                // in the chain publishes the real page.
                if self.isPageTransitioning, self.currentPage != page {
                    return
                }

                let didChange = self.currentPage != page
                let publishTrace = self.pageTurnTrace.beginPublish(page: page, changed: didChange)
                defer { self.pageTurnTrace.endStep(publishTrace) }

                if didChange {
                    self.currentPage = page
                }

                if notify, didChange || position != nil {
                    self.onPageChanged(page, position)
                }
            }
        }

        /// The engine renumbered its pages and says where the reading anchor is now.
        /// The page on screen has not moved, so the number goes out with its position.
        ///
        /// It used to go out alone, and the host read the chapter back off the number
        /// after two main-queue hops. A chapter landing in between renumbers the pages, and
        /// an index past the chapters laid out names whichever chapter the estimates put
        /// there: 目錄 to 第31章, then 第112章 landed and the number named 第112章, and the
        /// host moved the reader there (回饋中心 #140). With no position on screen yet there
        /// is nothing to report; the binding still follows.
        private func handleNavigate(to page: Int) {
            let clamped = max(0, min(page, max(currentEngine.totalPages - 1, 0)))
            publishCurrentPage(clamped, position: currentCoreTextPosition, notify: currentCoreTextPosition != nil)
        }

        /// A tapped in-content link (TOC table, cross-reference). Unlike `handleNavigate` —
        /// which only republishes the binding for pagination-offset corrections — a link tap
        /// must move the visible page itself: the executor model never reconciles the
        /// binding against the page view controller between commands.
        private func handleLinkNavigate(to page: Int, on pageViewController: UIPageViewController) {
            let clamped = max(0, min(page, max(currentEngine.totalPages - 1, 0)))
            guard stackWriteGate.request(.link(page: clamped)) == .performNow else { return }
            applyLinkNavigation(to: clamped, on: pageViewController)
        }

        private func applyLinkNavigation(to clamped: Int, on pageViewController: UIPageViewController) {
            let targetVC = displayViewController(at: clamped)
            guard !isPlaceholderDisplay(targetVC) else {
                // Chapter layout not ready yet — park the target; handleChapterReady
                // consumes pendingNavigation once the real page exists.
                pendingNavigation = PendingNavigation(target: .page(clamped))
                return
            }
            _ = setPage(targetVC, on: pageViewController, layoutNow: true)
        }

        @discardableResult
        func requestPageTransition(to target: ReaderPageTurnTarget, visible: ReaderPageTurnTarget) -> [ReaderEffect] {
            sessionCoordinator?.send(.pageTurnRequested(
                target: target,
                visible: visible
            )) ?? [.requestPageTransition(target)]
        }

        func warmUpNext(currentGlobalPage: Int) {
            let effects = sessionCoordinator?.send(.warmUpNext(currentGlobalPage: currentGlobalPage))
                ?? [.warmUpNext(currentGlobalPage: currentGlobalPage)]
            for effect in effects {
                guard case let .warmUpNext(page) = effect else { continue }
                Task { @MainActor in
                    let warmUpTrace = self.pageTurnTrace.beginWarmUp(page: page)
                    self.currentEngine.warmUpNext(currentGlobalPage: page)
                    self.pageTurnTrace.endStep(warmUpTrace)
                }
            }
        }

        private func applyTransitionEffects(
            _ effects: [ReaderEffect],
            on pageViewController: UIPageViewController,
            showing visiblePage: Int
        ) {
            for effect in effects {
                switch effect {
                case let .warmUpNext(currentGlobalPage):
                    warmUpNext(currentGlobalPage: currentGlobalPage)

                case let .requestPageTransition(queuedTarget):
                    let target = renumbered(queuedTarget)
                    var direction: UIPageViewController.NavigationDirection =
                        target.page >= visiblePage ? .forward : .reverse
                    if isRTL {
                        direction = direction == .forward ? .reverse : .forward
                    }
                    // Chained continuation of a tap burst (this path is only fed by
                    // queued page turns; TOC-style jumps never come through here).
                    // Animate it even when the accumulated target is non-adjacent —
                    // snapping here is why rapid tapping made animations vanish.
                    // The queue keeps only the latest target, so at most one
                    // animation of lag ever accumulates (Legado's abort-and-restart
                    // feel, within UIPageViewController's no-abort constraint).
                    // Cover keeps its own overlay animator path; .none stays instant.
                    let shouldAnimate = pageTurnStyle == .slide || pageTurnStyle == .curl
                        || pageTurnStyle == .ripple
                    performProgrammaticTransition(
                        on: pageViewController,
                        to: target,
                        from: visiblePage,
                        direction: direction,
                        animated: shouldAnimate,
                        chained: true
                    )

                default:
                    break
                }
            }
        }

        private func continueQueuedTransitionIfNeeded(
            on pageViewController: UIPageViewController,
            showing visiblePage: Int
        ) {
            let shown = ReaderPageTurnTarget(
                page: visiblePage,
                position: turnsByPosition
                    ? readingPage(of: pageViewController).flatMap(committedReadingPosition(of:))
                    : nil
            )
            let effects = sessionCoordinator?.send(.pageTransitionSettled(visible: shown)) ?? []
            let chains = effects.contains(where: { if case .requestPageTransition = $0 { true } else { false } })
            if chains {
                pageTurnTrace.queueChained(visible: visiblePage)
            } else if autoReadTurn == .queued {
                // The queue dropped 自動閱讀's turn (the turn that just settled already
                // shows its page): nothing further will land.
                resolveAutoReadTurn()
            }
            guard !effects.isEmpty else { return }
            // This runs inside the *completion* of the previous animated setViewControllers.
            // Starting the next animated transition synchronously here makes
            // _UIQueuingScrollView raise NSInternalInconsistencyException — it is still
            // settling the just-finished scroll. Hop to the next runloop so the page view
            // controller fully unwinds before the queued transition begins. (State was
            // already advanced synchronously by `send(.pageTransitionSettled:)` above.)
            DispatchQueue.main.async { [weak self] in
                self?.applyTransitionEffects(effects, on: pageViewController, showing: visiblePage)
            }
        }

        fileprivate func performProgrammaticTransition(
            on pageViewController: UIPageViewController,
            to target: ReaderPageTurnTarget,
            from visiblePage: Int,
            direction: UIPageViewController.NavigationDirection,
            animated: Bool,
            chained: Bool = false,
            readerDriven: Bool = false
        ) {
            let targetPage = target.page
            let turnTrace = pageTurnTrace.beginTapTurn(
                from: visiblePage, to: targetPage, speed: activeTurnSpeed,
                animated: animated, chained: chained
            )
            let buildTrace = pageTurnTrace.beginBuild(to: targetPage)
            let targetViewController = displayViewController(for: target)
            applyPlaybackHighlight(to: targetViewController)
            pageTurnTrace.endStep(buildTrace)
            // Rapid-tap speed-up (curl): UIKit's setViewControllers(animated:) has no
            // duration parameter, so the page-curl animation is scaled via the
            // container layer's timing. Set before the animation is added; reset to
            // 1× on settle so it never leaks into interactive swipes or later lone
            // taps. Chained catch-up turns re-apply activeTurnSpeed on their own call.
            // The speed is re-based, never assigned: assigning it is what left the curl
            // drawn every few refreshes — `ReaderTurnLayerClock` has the measurements.
            // UIKit's own slide can't use this — see `runsTimedSlide` below; the push
            // that replaces it carries its speed in its duration, and only a speed-up
            // arriving mid-turn goes through the layer clock (`speedUpTurnInFlight`).
            let scalesNativeTransition = animated && pageTurnStyle == .curl
            if scalesNativeTransition {
                beginRetimableTurn(on: pageViewController.view.layer, builtInSpeed: 1)
                ReaderTurnLayerClock.setSpeed(activeTurnSpeed, on: pageViewController.view.layer)
            }
            let runsTimedSlide = ReaderSlideTurnAnimation.runsTimedPush(
                pageTurnStyle: pageTurnStyle,
                animated: animated
            )
            let finishTransition: (UIViewController) -> Void = { shownViewController in
                self.endRetimableTurn()
                // The performer hands back `viewControllers.first`, which around an RTL
                // mid spine is the spread's second page.
                let landedViewController = self.usesMidSpine
                    ? self.readingPage(of: pageViewController) ?? shownViewController
                    : shownViewController
                let resolvedPage = self.syncStablePosition(
                    afterShowing: landedViewController,
                    notifyFallback: true,
                    readerDriven: readerDriven
                )
                // The session coordinator sends the warm-up after its own transitions. A
                // fixed-layout book has none, and its engine evicts off-screen pages
                // (each with a web view) only in `warmUpNext`.
                if self.sessionCoordinator == nil {
                    self.warmUpNext(currentGlobalPage: resolvedPage ?? targetPage)
                }
                // 自動閱讀's turn is on screen: its own transition, or the chained one its
                // queued turn became. (A turn that was already playing when it queued
                // ends here too, unchained, and is not the answer.)
                if self.autoReadTurn == .running || (chained && self.autoReadTurn == .queued) {
                    self.resolveAutoReadTurn()
                }
                self.continueQueuedTransitionIfNeeded(on: pageViewController, showing: resolvedPage ?? targetPage)
                self.endAnimatedTransition(on: pageViewController)
                if animated { self.turnFrameRate.end() }
                self.pageTurnTrace.endTapTurn(turnTrace, landed: resolvedPage)
            }
            if animated {
                beginAnimatedTransition()
                turnFrameRate.begin()
            }
            // Once the turn has started, draw the pages a following tap would turn
            // to while this one animates — the render server plays it, not the main
            // thread.
            defer { prefetchPages(around: targetPage) }

            func runTransition(
                animated animatedFlag: Bool,
                completion: @escaping (UIViewController) -> Void
            ) {
                let stack = self.transitionViewControllerStack(
                    startingWith: targetViewController,
                    animated: animatedFlag,
                    lifting: self.readingPage(of: pageViewController),
                    visiblePage: visiblePage
                )
                if let sessionCoordinator = self.sessionCoordinator {
                    sessionCoordinator.performProgrammaticPageTransition(
                        pageTurnStyle: self.pageTurnStyle,
                        on: pageViewController,
                        targetViewController: targetViewController,
                        targetViewControllers: stack,
                        direction: direction,
                        animated: animatedFlag,
                        completion: completion
                    )
                    return
                }
                ProgrammaticPageTransitionPerformer(pageTurnStyle: self.pageTurnStyle).perform(
                    on: pageViewController,
                    targetViewController: targetViewController,
                    targetViewControllers: stack,
                    direction: direction,
                    animated: animatedFlag,
                    completion: completion
                )
            }

            // A slide turn runs as an explicit CATransition instead of the page view
            // controller's own animation — `ReaderSlideTurnAnimation` says why. A push
            // moves two layer snapshots, the same visual (both pages translate
            // together) with a duration we own, and the page swap itself becomes
            // non-animated, so the stack is free again the moment the push lands and
            // a queued tap follows at once.
            let startTrace = pageTurnTrace.beginStart(to: targetPage)
            defer { pageTurnTrace.endStep(startTrace) }
            // 水波紋 draws the turn itself, over a page swap that is not animated: the
            // real page is under the picture from the first frame, and the stack is
            // free the moment the ring has passed.
            if animated, pageTurnStyle == .ripple {
                let turnDirection: ReaderCoverTurnDirection =
                    (direction == .forward) != isRTL ? .forward : .backward
                let origin = rippleTurnOrigin
                rippleTurnOrigin = nil
                guard let rippleTurnView,
                      beginRippleTurn(
                          from: renderSnapshotForDisplayPage(visiblePage),
                          to: renderSnapshot(for: target),
                          origin: origin,
                          direction: turnDirection,
                          in: pageViewController.view
                      )
                else {
                    // Nothing to draw: a page that is not laid out has no picture,
                    // and `beginRippleTurn` has logged a GPU that gave none. The turn
                    // lands without an animation. This stays for as long as 水波紋
                    // does: a GPU can refuse a texture at any time.
                    runTransition(animated: false, completion: finishTransition)
                    return
                }
                var settled: UIViewController?
                runTransition(animated: false) { settled = $0 }
                pageViewController.view.layoutIfNeeded()
                beginRetimableTurn(on: rippleTurnView.layer, builtInSpeed: activeTurnSpeed)
                let duration = UIAccessibility.isReduceMotionEnabled
                    ? ReaderRippleTurnMotion.reducedMotionDuration
                    : ReaderRippleTurnMotion.turnDuration
                rippleTurnView.run(to: 1, duration: duration / Double(activeTurnSpeed)) {
                    rippleTurnView.end()
                    finishTransition(settled ?? targetViewController)
                }
                return
            }
            guard runsTimedSlide else {
                runTransition(animated: animated, completion: finishTransition)
                return
            }
            var settled: UIViewController?
            CATransaction.begin()
            CATransaction.setCompletionBlock {
                finishTransition(settled ?? targetViewController)
            }
            beginRetimableTurn(on: pageViewController.view.layer, builtInSpeed: activeTurnSpeed)
            pageViewController.view.layer.add(
                ReaderSlideTurnAnimation.pushTransition(direction: direction, speed: activeTurnSpeed),
                forKey: Self.slideTransitionKey
            )
            runTransition(animated: false) { settled = $0 }
            // Commit the post-swap layout inside the same transaction so the
            // transition's "after" state is the new page, not a half-laid-out one.
            pageViewController.view.layoutIfNeeded()
            CATransaction.commit()
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended,
                  let view = recognizer.view else { return }
            let point = recognizer.location(in: view)
            let action: TouchAction
            if GlobalSettings.shared.readerTapBothSidesNextPage {
                let xFraction = point.x / max(view.bounds.width, 1)
                action = (0.3...0.7).contains(xFraction) ? .toggleMenu : .nextPage
            } else {
                let config = TouchZoneConfig.effective(
                    isProActive: SubscriptionStore.shared.isProActive,
                    isRTL: isRTL
                )
                action = config.action(at: point, in: view.bounds.size)
            }
            pageTurnTrace.tapRecognized(action, at: point, in: view.bounds.size)
            if pageTurnStyle == .ripple, action.readerCommand.turnsPage {
                rippleTapOrigin = (point, false)
            }
            DispatchQueue.main.async {
                self.onTapZone(action)
                self.rippleTapOrigin?.dispatched = true
                self.pageTurnTrace.tapDispatched()
            }
        }

        /// The landing of a 覆蓋 turn, and the initial stack.
        ///
        /// - Parameter readerDriven: 覆蓋 turns are all the reader asking — an interactive
        ///   drag, or a turn command from a tap or a volume key. The initial stack is not.
        func captureStablePosition(from viewController: UIViewController, readerDriven: Bool = false) {
            setCurrentPosition(
                settledPosition(of: viewController, readerDriven: readerDriven),
                .settled(readerDriven: readerDriven, isPlaceholder: isPlaceholderDisplay(viewController))
            )
        }

        /// The position `viewController` stands for once on screen: the reader's own position
        /// when the app re-placed the page it is on, else the page's start
        /// (`ReaderSettledPosition`, 回饋中心 #247).
        private func settledPosition(of viewController: UIViewController, readerDriven: Bool) -> CoreTextReadingPosition? {
            ReaderSettledPosition.resolve(
                pageStart: readingPosition(from: viewController),
                held: currentCoreTextPosition,
                readerDriven: readerDriven,
                isPlaceholder: isPlaceholderDisplay(viewController),
                pageCount: (viewController as? ReaderSpreadPageViewController)?.pageViewControllers.count ?? 1,
                pageIndex: { currentEngine.pageIndex(for: $0) }
            )
        }

        var lastAppliedPageBarsRevision: UInt = 0

        /// A subview of the page view controller's view, drawn above every page it
        /// holds (`AutoReadRevealView` says how). It never receives touches.
        let autoReadRevealView = AutoReadRevealView()

        /// A turn 自動閱讀 asked for that the executor has taken and that has not landed.
        enum AutoReadTurn {
            /// Its own stack write is in progress.
            case running
            /// Parked behind a turn still playing; the chained transition lands it.
            case queued
        }
        var autoReadTurn: AutoReadTurn?
        private var autoReadRevealPage: Int?
        private weak var autoReadHandle: ReaderAutoReadRevealHandle?

        /// Puts the next page over the current one and moves the clip line.
        ///
        /// The snapshot already carries 頁眉／頁腳 because it comes from
        /// `renderSnapshot` → `renderPage`, the same function that draws the live
        /// page — so the revealed page brings its own bars, as it does in legado.
        ///
        /// - Parameter turnArriving: this pass carries a 自動閱讀 turn the executor has not
        ///   run yet. The picture then waits for `resolveAutoReadTurn`, like one taken
        ///   and not landed (`autoReadTurn`).
        func applyAutoReadReveal(
            page: Int?,
            handle: ReaderAutoReadRevealHandle?,
            turnArriving: Bool,
            on pageViewController: UIPageViewController
        ) {
            autoReadRevealPage = page
            autoReadHandle = handle
            guard let page else {
                handle?.setProgress = nil
                // `autoReadTurn` stays: a host with no reveal (fixed layout) still owes
                // the answer to a turn parked behind one that is playing.
                autoReadRevealView.removeFromSuperview()
                autoReadRevealView.setPageImage(nil, pageIndex: nil)
                return
            }
            if autoReadRevealView.superview !== pageViewController.view {
                pageViewController.view.addSubview(autoReadRevealView)
            }
            autoReadRevealView.frame = pageViewController.view.bounds
            pageViewController.view.bringSubviewToFront(autoReadRevealView)
            autoReadRevealView.setEdgeColor(.tintColor)
            handle?.setProgress = { [weak autoReadRevealView] progress in
                autoReadRevealView?.setProgress(CGFloat(progress))
            }
            guard !turnArriving, autoReadTurn == nil else { return }
            if autoReadRevealView.imagePageIndex != page {
                // A page the reader turned to themselves, or the mode just starting:
                // the curtain starts closed, whatever the last frame left behind.
                autoReadRevealView.setProgress(0)
                showAutoReadRevealPicture(of: page)
            }
        }

        private func showAutoReadRevealPicture(of page: Int) {
            guard autoReadRevealView.imagePageIndex != page else { return }
            autoReadRevealView.setPageImage(
                currentEngine.renderSnapshot(forPage: page),
                pageIndex: page
            )
        }

        /// 自動閱讀's turn is settled: the page under the reveal is the one it turned to,
        /// or the turn was refused and nothing moved.
        ///
        /// Called only after the stack write, and the order below is the fix for 回饋中心
        /// #107. The reveal was the new page drawn in full over the old one. Each step
        /// leaves the screen showing one whole page however the steps are split across
        /// frames — measured, the reveal's reset reached the screen a frame or two ahead
        /// of the page change, and drawing the following page takes tens of milliseconds:
        /// 1. (done by the caller) the page beneath becomes the new page — identical to
        ///    the reveal over it;
        /// 2. the reveal goes back to the top, uncovering that same page;
        /// 3. the picture, now out of sight, becomes the page after.
        /// It used to run 2 → 3 → 1, and between 2 and 1 the page just read was back on
        /// screen for a frame or two.
        fileprivate func resolveAutoReadTurn() {
            autoReadTurn = nil
            autoReadHandle?.onPageTurnResolved?()
            if let page = autoReadRevealPage {
                showAutoReadRevealPicture(of: page)
            }
        }

        /// Re-hands a page its bars. New pages get theirs from the engine when they
        /// are built; this is only for the ones already on screen.
        func applyPageBars(to viewController: UIViewController) {
            guard let engine = currentEngine as? PageBarsProviding,
                  let provider = engine.pageBarsProvider
            else { return }
            if let spread = viewController as? ReaderSpreadPageViewController {
                spread.pageViewControllers.forEach { applyPageBars(to: $0) }
                return
            }
            guard let page = viewController as? CoreTextPageViewController else { return }
            page.pageBars = provider(page.globalPageIndex)
        }

        func applyPlaybackHighlight(to viewController: UIViewController) {
            guard !(viewController is PageBackViewController) else { return }
            if let spread = viewController as? ReaderSpreadPageViewController {
                spread.applyPlaybackHighlight(currentPlaybackHighlight)
                return
            }
            (viewController as? CoreTextPageViewController)?.setPlaybackHighlight(currentPlaybackHighlight)
            (viewController as? BrowserLayoutPageViewController)?.setPlaybackHighlight(currentPlaybackHighlight)
        }

        @discardableResult
        /// - Parameter readerDriven: true only when a swipe the reader made is what put
        ///   this page on screen. Every other caller here is the app re-placing the stack
        ///   — a chapter landing, a queued transition, a link — and those are precisely the
        ///   moves that have to justify themselves.
        func syncStablePosition(
            afterShowing viewController: UIViewController,
            notifyFallback: Bool,
            readerDriven: Bool = false
        ) -> Int? {
            let fallbackPage = (viewController as? any PageIndexProviding)?.globalPageIndex ?? currentPage

            if let position = settledPosition(of: viewController, readerDriven: readerDriven) {
                setCurrentPosition(
                    position,
                    .settled(
                        readerDriven: readerDriven,
                        isPlaceholder: isPlaceholderDisplay(viewController)
                    )
                )

                if let resolvedPage = currentEngine.pageIndex(for: position) {
                    publishCurrentPage(resolvedPage, position: position, notify: true)
                    return resolvedPage
                }

                publishCurrentPage(fallbackPage, position: position, notify: notifyFallback)

                if notifyFallback {
                    return fallbackPage
                }

                return nil
            }

            publishCurrentPage(fallbackPage, notify: notifyFallback)

            if notifyFallback {
                return fallbackPage
            }

            return nil
        }

        /// The position a page can be stepped from.
        ///
        /// Unlike `readingPosition(from:)` this refuses to guess: a placeholder that
        /// cannot name its own offset is a page nobody has measured, and stepping from
        /// the chapter-start fallback would walk to the wrong neighbour. UIKit reads
        /// nil as "no page that way", which is the honest answer while a chapter is
        /// still paginating.
        private func committedReadingPosition(of viewController: UIViewController) -> CoreTextReadingPosition? {
            if isPlaceholderDisplay(viewController) {
                return (viewController as? CoreTextReadingPositionProviding)?.coreTextReadingPosition
            }
            return readingPosition(from: viewController)
        }

        /// Where a page sits in the page numbering as it is now. A laid-out page's
        /// `globalPageIndex` is the number it was built under: an earlier chapter landing
        /// with a different page count renumbers every page after it, and the controller
        /// on screen is not told (回饋中心 #118). Its reading position does not move. A page
        /// with no committed position — a placeholder nobody has measured — has nothing
        /// better than its index, which was an estimate to begin with.
        fileprivate func currentPageIndex(of page: any PageIndexProviding & UIViewController) -> Int {
            committedReadingPosition(of: page).flatMap { currentEngine.pageIndex(for: $0) }
                ?? page.globalPageIndex
        }

        private func readingPosition(from viewController: UIViewController) -> CoreTextReadingPosition? {
            if let provider = viewController as? CoreTextReadingPositionProviding,
               let position = provider.coreTextReadingPosition {
                return position
            }
            if let provider = viewController as? (any PageIndexProviding & UIViewController) {
                return currentEngine.readingPosition(forPage: provider.globalPageIndex)
            }
            return nil
        }

        private func resolvedNavigation(_ target: NavigationTarget) -> (viewController: UIViewController, page: Int)? {
            switch target {
            case .position(let position):
                guard let page = currentEngine.pageIndex(for: position) else { return nil }
                let viewController = displayViewController(for: position)
                guard !isPlaceholderDisplay(viewController) else { return nil }
                return (viewController, page)
            case .page(let page):
                guard page >= 0, page < currentEngine.totalPages else { return nil }
                let viewController = displayViewController(at: page)
                guard !isPlaceholderDisplay(viewController) else { return nil }
                return (viewController, page)
            }
        }

        /// Vends a neighbour page for the data source.
        ///
        /// Deliberately free of coordinator state: UIKit calls this speculatively, at
        /// times of its own choosing, for pages the reader may never turn to. Recording
        /// navigation intent here made a prefetch indistinguishable from a commit.
        /// Intent is recorded where the turn actually lands — `didFinishAnimating`.
        ///
        /// A placeholder is returned rather than nil: the data source MUST NOT return
        /// nil during an interactive gesture, which raises NSInvalidArgumentException.
        /// It is replaced once the chapter layout completes.
        private func neighbourViewController(for target: NavigationTarget) -> UIViewController? {
            let viewController: UIViewController
            switch target {
            case .position(let position):
                viewController = displayViewController(for: position)
            case .page(let page):
                viewController = displayViewController(at: page)
            }
            applyPlaybackHighlight(to: viewController)
            return viewController
        }

        // MARK: - UIPageViewControllerDataSource

        func pageViewController(
            _ pvc: UIPageViewController,
            viewControllerBefore viewController: UIViewController
        ) -> UIViewController? {
            let neighbourTrace = pageTurnTrace.beginNeighbour("before")
            // RTL: swipe left-to-right = "before" in physical gesture, but should go to NEXT page.
            // So swap Before↔After for RTL books so the swipe direction matches the reading direction.
            let neighbour = SourcePerfTrace.span("reader.page.neighbour", "before", thresholdMs: 50) {
                isRTL ? pageForward(from: viewController) : pageBackward(from: viewController)
            }
            pageTurnTrace.endNeighbour(neighbourTrace, neighbour)
            if neighbour == nil { recordCurlBoundary(asked: "before", from: viewController, on: pvc) }
            recordVendedPlaceholders(neighbour)
            return neighbour
        }

        func pageViewController(
            _ pvc: UIPageViewController,
            viewControllerAfter viewController: UIViewController
        ) -> UIViewController? {
            let neighbourTrace = pageTurnTrace.beginNeighbour("after")
            let neighbour = SourcePerfTrace.span("reader.page.neighbour", "after", thresholdMs: 50) {
                isRTL ? pageBackward(from: viewController) : pageForward(from: viewController)
            }
            pageTurnTrace.endNeighbour(neighbourTrace, neighbour)
            if neighbour == nil { recordCurlBoundary(asked: "after", from: viewController, on: pvc) }
            recordVendedPlaceholders(neighbour)
            return neighbour
        }

        /// Notes which chapters a page UIKit now holds shows 載入中 for: one the data source
        /// vended, or the one a turn left. This is what UIKit holds, not navigation intent
        /// (`neighbourViewController` stays free of that):
        /// the chapter's layout landing has to re-place the stack, or the next turn shows
        /// the stale page.
        private func recordVendedPlaceholders(_ neighbour: UIViewController?) {
            guard let neighbour else { return }
            let chapters = placeholderChapters(in: neighbour)
            guard !chapters.isEmpty else { return }
            placeholderNeighbours.vended(placeholderFor: chapters)
        }

        private func placeholderChapters(in viewController: UIViewController) -> [Int] {
            if let spread = viewController as? ReaderSpreadPageViewController {
                return spread.pageViewControllers.flatMap { placeholderChapters(in: $0) }
            }
            guard let placeholder = viewController as? PlaceholderPageViewController else { return [] }
            return [placeholder.coreTextReadingPosition?.spineIndex
                ?? currentEngine.localPosition(for: placeholder.globalPageIndex).spineIndex]
        }

        /// Crashlytics c5efe011 / 658b2c27, "The number of view controllers provided (0) doesn't
        /// match the number required (2)". UIKit (26.6 through 27.2) checks the curl pair's count
        /// when its pan asks to begin, then re-derives the direction in the pan's `.began` action
        /// — velocity first, translation otherwise — and hands this data source's answer to the
        /// transition without checking it again. A nil at that moment is the crash. It has not
        /// been reproduced, so every curl nil leaves a breadcrumb saying which boundary it was
        /// (a real book end, or one the index walk below invented while chapters paginate) and
        /// what the pan was doing.
        ///
        /// What these breadcrumbs can and cannot show (UIKit 27.x, read 2026-11-19): the ask
        /// check treats a gesture whose direction is still undecided as backward, so at the
        /// last page it passes on "before" and logs nothing. The nil that throws is asked for
        /// in the same main-queue turn as the throw, and `Crashlytics.log` lands a turn later,
        /// so the breadcrumb of the fatal ask never reaches the report. The ones that do reach
        /// it are earlier, rejected asks: the 11-16 report shows two `asked=after` at the last
        /// page before the crash. The absence of a breadcrumb does not mean UIKit never asked.
        private func recordCurlBoundary(
            asked: String,
            from viewController: UIViewController,
            on pvc: UIPageViewController
        ) {
            // A mid spine also takes its pages in pairs, so its nils are the same family.
            guard usesCurlBackPages || usesMidSpine else { return }
            let kind: String
            let page: Int?
            if let back = viewController as? PageBackViewController {
                kind = "back"
                page = back.logicalPageIndex
            } else if let blank = viewController as? ReaderSpreadBlankPageViewController {
                kind = "blank"
                page = blank.facingPage
            } else {
                kind = isPlaceholderDisplay(viewController) ? "placeholder" : "front"
                page = (viewController as? any PageIndexProviding)?.globalPageIndex
            }
            let pan = pvc.gestureRecognizers.lazy.compactMap { $0 as? UIPanGestureRecognizer }.first
            let panDetail = pan.map { pan in
                let translation = pan.translation(in: pan.view)
                let velocity = pan.velocity(in: pan.view)
                return "\(pan.state.rawValue) tx=\(Int(translation.x)) ty=\(Int(translation.y))"
                    + " vx=\(Int(velocity.x)) vy=\(Int(velocity.y))"
            } ?? "none"
            CrashContext.breadcrumb(
                "curl no page: asked=\(asked) \(kind) page=\(page.map(String.init) ?? "nil")"
                + " total=\(currentEngine.totalPages) stackWrite=\(stackWriteTotalPages)"
                + " rtl=\(isRTL ? 1 : 0) pan=\(panDetail)"
            )
        }

        /// The book-edge gate's own action. It has nothing to do: beginning is the whole job,
        /// since that fails UIKit's curl pan, which waits for it.
        @objc func handleCurlBoundaryGatePan(_ gesture: UIPanGestureRecognizer) {}

        /// Whether the book-edge gate takes this drag away from UIKit's curl pan
        /// (`ReaderCurlBoundaryGate`).
        fileprivate func curlBoundaryGateStops(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard pageTurnStyle == .curl,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let pvc = curlBoundaryPageViewController,
                  pvc.dataSource != nil,
                  let neighbours = curlNeighbourSides(on: pvc) else { return false }
            // The view UIKit reads the pan in (`_shouldBeginNavigationInDirection:…`).
            let space = pvc.view.superview ?? pvc.view
            let stops = ReaderCurlBoundaryGate.blocks(
                hasAfter: neighbours.after,
                hasBefore: neighbours.before,
                afterSign: pvc.view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? 1 : -1,
                translation: pan.translation(in: space),
                velocity: pan.velocity(in: space)
            )
            if stops {
                AppLogger.render(
                    "[FlipTrace] curl edge gate stopped a drag after=\(neighbours.after) before=\(neighbours.before)"
                )
            }
            return stops
        }

        /// Which of UIKit's two neighbours the data source would vend for the pages on screen,
        /// answered by the same walk `pageForward` / `pageBackward` take, without building the
        /// pages. Nil when nothing is on screen.
        private func curlNeighbourSides(on pvc: UIPageViewController) -> (after: Bool, before: Bool)? {
            guard let shown = pvc.viewControllers, let first = shown.first, let last = shown.last else {
                return nil
            }
            if usesMidSpine {
                let forward = midSpinePage(after: last) != nil
                let backward = midSpinePage(before: first) != nil
                return isRTL ? (backward, forward) : (forward, backward)
            }
            // The sheet's front; its back, when UIKit holds one, carries the same position.
            let front = shown.first { !($0 is PageBackViewController) } ?? first
            guard let position = committedReadingPosition(of: front) else { return (false, false) }
            let forward = steppedPosition(.forward, from: position) != nil
            let backward = steppedPosition(.backward, from: position) != nil
            return isRTL ? (backward, forward) : (forward, backward)
        }

        private func pageBackward(from viewController: UIViewController) -> UIViewController? {
            if usesMidSpine { return midSpinePage(before: viewController) }
            // A back's front is the page before it in the turn's direction: going back,
            // the sheet's front is the page being turned to.
            if let backPage = viewController as? PageBackViewController {
                return backPage.coreTextReadingPosition.flatMap { neighbourViewController(for: .position($0)) }
            }

            guard let vc = viewController as? any PageIndexProviding & UIViewController else { return nil }

            if isDoublePageSpread {
                guard let targetPage = previousDisplayPage(before: currentPageIndex(of: vc)) else { return nil }
                return neighbourViewController(for: .page(targetPage))
            }

            // Position space from here down: see `PagePositionWalking`. The index the
            // page is showing under right now is not an identity UIKit may hold.
            guard let current = committedReadingPosition(of: vc),
                  let previous = steppedPosition(.backward, from: current) else { return nil }

            if usesCurlBackPages {
                return curlBackPage(behind: previous)
            }
            let previousVC = neighbourViewController(for: .position(previous))
            AppLogger.render("[FlipTrace] pageBackward from=\(current) to=\(previous) landingType=\(previousVC.map { "\(type(of: $0))" } ?? "nil")")
            return previousVC
        }

        private func pageForward(from viewController: UIViewController) -> UIViewController? {
            if usesMidSpine { return midSpinePage(after: viewController) }
            if let backPage = viewController as? PageBackViewController {
                guard let front = backPage.coreTextReadingPosition,
                      let next = steppedPosition(.forward, from: front) else { return nil }
                return neighbourViewController(for: .position(next))
            }

            guard let vc = viewController as? any PageIndexProviding & UIViewController else { return nil }

            if isDoublePageSpread {
                guard let targetPage = nextDisplayPage(after: currentPageIndex(of: vc)) else { return nil }
                return neighbourViewController(for: .page(targetPage))
            }

            // Position space from here down: see `PagePositionWalking`. Crossing a
            // chapter boundary no longer depends on `lastPageIndex(ofChapter:)` (which
            // goes silent while a chapter is partially paginated) or on `totalPages`
            // (which is re-derived every time any chapter's layout lands).
            guard let current = committedReadingPosition(of: vc),
                  let next = steppedPosition(.forward, from: current) else { return nil }

            if usesCurlBackPages {
                // Double-sided interactive curl asks for a back and then a front. A back
                // is only offered once the front after it exists: a back followed by a
                // nil is an incomplete pair, which UIKit rejects.
                return curlBackPage(behind: current)
            }
            let nextVC = neighbourViewController(for: .position(next))
            AppLogger.render("[FlipTrace] pageForward from=\(current) to=\(next) landingType=\(nextVC.map { "\(type(of: $0))" } ?? "nil")")
            return nextVC
        }

        // MARK: - UIPageViewControllerDelegate

        func pageViewController(
            _ pvc: UIPageViewController,
            spineLocationFor orientation: UIInterfaceOrientation
        ) -> UIPageViewController.SpineLocation {
            // The spine is the one the controller was built with, whatever the orientation:
            // a right-hand spine for an RTL curl, to match a physical book, and the centre
            // for a spread under 仿真. A window that changes shape enough to change the
            // spread mode gets a new controller (`ReaderView.readerPageViewIdentity`).
            // UIKit wants the stack re-set to match the spine it is told.
            guard pageTurnStyle == .curl else { return .min }
            let spine = pagingAdapter.spineLocation(isRTL: isRTL)
            if spine != .min, let current = readingPage(of: pvc) {
                pvc.setViewControllers(viewControllerStack(startingWith: current), direction: .forward, animated: false)
            }
            return spine
        }

        func pageViewController(
            _ pvc: UIPageViewController,
            willTransitionTo pendingViewControllers: [UIViewController]
        ) {
            // A paged-mode turn's main-thread steps are spans, so a stall in one is named:
            // the reader's recurring stalls (Crashlytics 6f607251, install 26DCAAAC) come every
            // 5–7 s, on that reader's page-turn rhythm, and said "no instrumented span".
            SourcePerfTrace.span("reader.page.willTransition", thresholdMs: 50) {
                nativeTurnWillTransition(pvc, to: pendingViewControllers)
            }
        }

        private func nativeTurnWillTransition(
            _ pvc: UIPageViewController,
            to pendingViewControllers: [UIViewController]
        ) {
            pageTurnTrace.beginNativeTurn(
                on: pvc,
                from: (readingPage(of: pvc) as? any PageIndexProviding & UIViewController)?.globalPageIndex,
                ourAnimationRunning: stackWriteGate.isAnimatingTransition
            )
            if !nativeTurnHoldsFrameRate {
                nativeTurnHoldsFrameRate = true
                turnFrameRate.begin()
            }
            stackWriteGate.beginGesture()
            // Which touch started this turn, and whether it began on top of another: the
            // reports of turns that go back or fall back have had no way to say (回饋中心 #282).
            AppLogger.render(
                "[CurlTrace] willTransition trigger=\(ReaderPageTurnTrace.nativeTurnTrigger(on: pvc))"
                + " inFlight=\(stackWriteGate.activeGestureCount)"
                + " ourAnimation=\(stackWriteGate.isAnimatingTransition ? 1 : 0)"
            )
            // The reader's swipe, not an animation of ours, puts the menu away.
            if !stackWriteGate.isAnimatingTransition { onUserPageTurnBegan() }
            if let visible = readingPage(of: pvc) {
                reportStuckPlaceholderIfNeeded(showing: visible)
            }
            // Invariant G1's start line. Recorded here rather than in the data source
            // on purpose: `viewControllerBefore/After` are speculative queries UIKit
            // makes for pages the reader may never reach, and writing coordinator
            // state from them is what invariant 3 of `Technotes/ReaderPagingContract.md`
            // forbids. `willTransitionTo` is a real transition starting.
            if let visible = readingPage(of: pvc),
               let start = committedReadingPosition(of: visible) {
                ReaderPositionSentry.shared.expectGesture(
                    from: start,
                    before: steppedPosition(.backward, from: start),
                    after: steppedPosition(.forward, from: start),
                    // The gate is already counting animations we started ourselves, so
                    // it is the one thing here that can tell a user's swipe apart from
                    // a `setViewControllers(animated: true)` the app issued.
                    isProgrammatic: stackWriteGate.isAnimatingTransition
                )
            }
            // Report the destination when it is exactly known, so a tap queued during
            // this swipe can be re-anchored against a real page rather than replayed as
            // a stale absolute index. Nil while the far side is still paginating — an
            // estimate would make the re-anchoring worse than not doing it.
            //
            // A single page is named by its position, which a chapter landing cannot
            // renumber, so a 載入中 destination is known too — and a tap stepping from it
            // is refused, as a swipe from it is. A spread is named by an exact index.
            let pendingPosition = (readingPage(in: pendingViewControllers) as? CoreTextReadingPositionProviding)?
                .coreTextReadingPosition
            let interactiveTarget = turnsByPosition
                ? pendingPosition.flatMap(turnTarget(at:))
                : pendingPosition.flatMap { currentEngine.pageIndex(for: $0) }.map(ReaderPageTurnTarget.page)
            sessionCoordinator?.beginInteractivePageTransition(target: interactiveTarget)
            // The page beyond the one coming in belongs to the next swipe. UIKit builds
            // it the moment this turn lands, and a fast reader is already dragging again
            // ~15ms later (2026-10-05 trace): a render started on landing finished
            // ~10ms after the page had to be drawn on the main thread. Started now, it
            // has the whole of this swipe.
            if let interactiveTarget {
                prefetchPages(around: interactiveTarget.page)
            }
        }

        func pageViewController(
            _ pvc: UIPageViewController,
            didFinishAnimating finished: Bool,
            previousViewControllers: [UIViewController],
            transitionCompleted completed: Bool
        ) {
            SourcePerfTrace.span("reader.page.didFinish", "completed=\(completed)", thresholdMs: 50) {
                nativeTurnDidFinish(pvc, completed: completed, previous: previousViewControllers)
            }
        }

        private func nativeTurnDidFinish(
            _ pvc: UIPageViewController,
            completed: Bool,
            previous: [UIViewController]
        ) {
            pageTurnTrace.endNativeTurn(
                completed: completed,
                landed: (readingPage(of: pvc) as? any PageIndexProviding & UIViewController)?.globalPageIndex
            )
            stackWriteGate.endGesture()
            AppLogger.render("[CurlTrace] didFinish completed=\(completed) visible=\((readingPage(of: pvc) as? (any PageIndexProviding & UIViewController))?.globalPageIndex ?? -1) binding=\(currentPage)")

            // 仿真 starts a second turn while the first is still animating to its end, and
            // UIKit reports will, will, did, did. Until the last one is over the stack is
            // the newer turn's: `viewControllers` already names the page that turn is
            // heading for, which it may yet abandon. Taking that as this turn's landing
            // saved a page the reader was never left on, and the write owed from the
            // gesture went into the running curl (回饋中心 #282, 15:04:26 in its report).
            // The last `didFinishAnimating` settles for all of them.
            guard !stackWriteGate.isGestureInProgress else {
                if completed {
                    overlappedTurnLanded = true
                    // The page this turn left is still a neighbour UIKit holds.
                    previous.forEach { recordVendedPlaceholders($0) }
                }
                return
            }
            if nativeTurnHoldsFrameRate {
                nativeTurnHoldsFrameRate = false
                turnFrameRate.end()
            }
            let earlierTurnLanded = overlappedTurnLanded
            overlappedTurnLanded = false

            // Any write owed while UIKit held the stack is replayed on the next
            // runloop turn — never inline here. See `drainStackWrites`.
            defer { drainStackWrites(on: pvc) }

            // An abandoned turn on top of one that landed still leaves the reader on a
            // new page: the one the earlier turn reached, which is what is showing now.
            if !completed, earlierTurnLanded {
                ReaderPositionSentry.shared.cancelExpectation()
            }
            guard completed || earlierTurnLanded else {
                // The swipe was abandoned and UIKit put the original page back. There
                // is no landing to judge.
                ReaderPositionSentry.shared.cancelExpectation()
                let settledPage = (readingPage(of: pvc) as? (any PageIndexProviding & UIViewController))?.globalPageIndex
                    ?? currentPage
                continueQueuedTransitionIfNeeded(on: pvc, showing: settledPage)
                return
            }

            // The turn landed. UIKit keeps the page it left as the neighbour on that side
            // without asking again (2026-11-23 trace: after a forward turn only the page
            // after was requested), and asks for the other side around the new page as the
            // position settles below. So what it holds is the page it left plus what it is
            // about to be vended: a 載入中 page the reader turned away from still owes a
            // re-place when its chapter lands.
            placeholderNeighbours.neighboursReplaced()
            previous.forEach { recordVendedPlaceholders($0) }

            if pvc.viewControllers?.first is PageBackViewController {
                if let resolvedPage = syncStablePosition(
                    afterShowing: pvc.viewControllers!.first!,
                    notifyFallback: false
                ) {
                    continueQueuedTransitionIfNeeded(on: pvc, showing: resolvedPage)
                } else {
                    continueQueuedTransitionIfNeeded(on: pvc, showing: currentPage)
                }
                return
            }

            // No stack write happens here. `setViewControllers` inside this delegate
            // callback re-seeds `_UIQueuingScrollView` while it is still unwinding the
            // just-finished scroll — the same hazard `continueQueuedTransitionIfNeeded`
            // hops a runloop to avoid. The chapter-boundary snapshot handoff that used
            // to force one is gone: a snapshot only ever existed once the chapter was
            // laid out, so the real page was always available anyway.
            guard let vc = readingPage(of: pvc) as? any PageIndexProviding & UIViewController else { return }
            AppLogger.render("[FlipTrace] didFinish landing type=\(type(of: vc)) page=\(vc.globalPageIndex)")
            // The turn committed, so this IS navigation intent — unlike the speculative
            // data-source queries that produced the page. Landing on a placeholder parks
            // the destination so `handleChapterReady` swaps in the real content instead
            // of snapping back to where the turn started.
            if isPlaceholderDisplay(vc),
               let settledPosition = (vc as? CoreTextReadingPositionProviding)?.coreTextReadingPosition {
                pendingNavigation = PendingNavigation(target: .position(settledPosition))
            } else {
                pendingNavigation = nil
            }
            if let resolvedPage = syncStablePosition(
                afterShowing: vc,
                notifyFallback: false,
                // The gate is counting animations we started ourselves, so it is what
                // separates the reader's swipe from a transition the app issued.
                readerDriven: !stackWriteGate.isAnimatingTransition
            ) {
                continueQueuedTransitionIfNeeded(on: pvc, showing: resolvedPage)
            } else {
                continueQueuedTransitionIfNeeded(on: pvc, showing: vc.globalPageIndex)
            }
        }

        // MARK: - Cover overlay setup

        func setupCoverOverlay(on view: UIView) {
            coverOverlayView.translatesAutoresizingMaskIntoConstraints = false
            coverOverlayView.isHidden = true
            coverOverlayView.isUserInteractionEnabled = false
            coverOverlayView.clipsToBounds = false
            coverOverlayView.backgroundColor = .clear
            view.addSubview(coverOverlayView)
            NSLayoutConstraint.activate([
                coverOverlayView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                coverOverlayView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                coverOverlayView.topAnchor.constraint(equalTo: view.topAnchor),
                coverOverlayView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])

            coverCurrentImageView.contentMode = .scaleAspectFill
            coverCurrentImageView.clipsToBounds = true
            coverCurrentImageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            coverOverlayView.addSubview(coverCurrentImageView)

            // Shadow view: placed below the incoming view, not clipped, allowing shadow overflow.
            coverShadowView.backgroundColor = .clear
            coverShadowView.layer.shadowColor = UIColor.black.cgColor
            coverShadowView.layer.shadowOpacity = 0.3
            coverShadowView.layer.shadowRadius = 14
            coverOverlayView.addSubview(coverShadowView)

            coverIncomingImageView.contentMode = .scaleAspectFill
            coverIncomingImageView.clipsToBounds = true
            coverIncomingImageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            coverOverlayView.addSubview(coverIncomingImageView)

            // Dimming overlay (backward): overlaid on the old page, gradually darkens as the previous page covers in.
            coverDimView.backgroundColor = .black
            coverDimView.alpha = 0
            coverDimView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            coverCurrentImageView.addSubview(coverDimView)
        }

        /// The incoming page's corners follow the corners of the screen the reader's window is
        /// on, read when the overlay goes up: at setup the page view is not in a window yet.
        private func showCoverOverlay() {
            let screenCornerRadius = (coverOverlayView.window?.windowScene?.screen
                .value(forKey: "displayCornerRadius") as? CGFloat) ?? 0
            coverIncomingImageView.layer.cornerRadius = screenCornerRadius > 0 ? screenCornerRadius : 12
            coverOverlayView.isHidden = false
        }

        // MARK: - Ripple overlay

        func setupRippleOverlay(on view: UIView) {
            let rippleView = ReaderRippleTurnView(frame: view.bounds)
            view.addSubview(rippleView)
            rippleTurnView = rippleView
            ReaderRippleTurnPipelineCache.prepare()
        }

        /// Puts the 水波紋 view up over the pages, showing the page being left.
        ///
        /// - Parameter origin: where the ring starts, in `view`; nil for a turn nobody
        ///   touched the page for.
        /// - Returns: false when there is no picture of either page, or nothing to
        ///   draw them with. The turn then happens without an animation.
        private func beginRippleTurn(
            from currentSnapshot: UIImage?,
            to targetSnapshot: UIImage?,
            origin: CGPoint?,
            direction: ReaderCoverTurnDirection,
            in view: UIView
        ) -> Bool {
            guard let rippleTurnView, let currentSnapshot, let targetSnapshot else { return false }
            rippleTurnView.frame = view.bounds
            let fallback = ReaderRippleTurnMotion.defaultOrigin(direction: direction, isRTL: isRTL)
            let start = origin ?? CGPoint(
                x: fallback.x * view.bounds.width,
                y: fallback.y * view.bounds.height
            )
            return rippleTurnView.begin(
                from: currentSnapshot,
                to: targetSnapshot,
                origin: start,
                reduceMotion: UIAccessibility.isReduceMotionEnabled
            )
        }

        // MARK: - Cover pan gesture
        
        private enum GestureConstants {
            static let initialTranslationThreshold: CGFloat = 18.0
            static let instantPanDistanceThreshold: CGFloat = 44.0
            static let instantPanVelocityThreshold: CGFloat = 420.0
            static let maxDimmingAlpha: CGFloat = 0.35
        }

        @objc func handleInstantPan(_ gesture: UIPanGestureRecognizer) {
            // 無, or 覆蓋 / 水波紋 over an engine with no page pictures to drag.
            guard pagingAdapter.usesInstantPan,
                  let pvc = instantPanPageViewController,
                  let view = gesture.view else { return }

            if gesture.state == .began && (isAnimatingTransition || isPageTransitioning) {
                gesture.state = .cancelled
                return
            }

            guard gesture.state == .ended else { return }

            let translationX = gesture.translation(in: view).x
            let velocityX = gesture.velocity(in: view).x
            let turnDirection: ReaderCoverTurnDirection?
            if abs(translationX) >= GestureConstants.instantPanDistanceThreshold {
                turnDirection = ReaderCoverPageMotion.direction(
                    for: translationX,
                    threshold: GestureConstants.instantPanDistanceThreshold,
                    isRTL: isRTL
                )
            } else if abs(velocityX) >= GestureConstants.instantPanVelocityThreshold {
                turnDirection = ReaderCoverPageMotion.direction(
                    for: velocityX,
                    threshold: GestureConstants.instantPanVelocityThreshold,
                    isRTL: isRTL
                )
            } else {
                turnDirection = nil
            }

            guard let turnDirection,
                  let visible = readingPage(of: pvc) as? (any PageIndexProviding & UIViewController) else { return }
            let visibleTarget = turnTarget(showing: visible)
            let visiblePage = visibleTarget.page
            guard let target = turnTarget(turnDirection == .forward ? .forward : .backward, from: visibleTarget) else {
                return
            }

            var navigationDirection: UIPageViewController.NavigationDirection =
                turnDirection == .forward ? .forward : .reverse
            if isRTL {
                navigationDirection = navigationDirection == .forward ? .reverse : .forward
            }

            onUserPageTurnBegan()
            // The reader's own swipe: the position sentry reads the landing as theirs.
            performProgrammaticTransition(
                on: pvc,
                to: target,
                from: visiblePage,
                direction: navigationDirection,
                animated: false,
                readerDriven: true
            )
        }

        @objc func handleCoverPan(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            if gesture.state == .began && isAnimatingTransition {
                gesture.state = .cancelled
                return
            }
            let width = max(view.bounds.width, 1)
            let translationX = gesture.translation(in: view).x
            let velocityX = gesture.velocity(in: view).x

            switch gesture.state {
            case .began:
                coverTarget = nil
                coverDirection = nil
                let location = gesture.location(in: view)
                rippleDragOrigin = CGPoint(
                    x: location.x - translationX,
                    y: location.y - gesture.translation(in: view).y
                )
                // Cancel any previous in-flight animation; don't show overlay until direction is confirmed.
                coverOverlayView.layer.removeAllAnimations()
                coverIncomingImageView.layer.removeAllAnimations()
                coverDimView.layer.removeAllAnimations()
                coverDimView.alpha = 0

            case .changed:
                if coverTarget == nil {
                    // A tapped turn that started after this drag began owns the stack
                    // and the overlay until it lands.
                    guard !isAnimatingTransition else { return }
                    guard let turnDirection = ReaderCoverPageMotion.direction(
                        for: translationX,
                        threshold: GestureConstants.initialTranslationThreshold,
                        isRTL: isRTL
                    ) else { return }
                    let motion = ReaderCoverPageMotion(direction: turnDirection, isRTL: isRTL)
                    // From the page on screen, by position, as every other turn steps.
                    guard let visible = coverPageViewController.flatMap(readingPage(of:))
                            as? (any PageIndexProviding & UIViewController) else { return }
                    let visibleTarget = turnTarget(showing: visible)
                    let startPage = visibleTarget.page

                    if turnDirection == .forward,
                       let target = turnTarget(.forward, from: visibleTarget) {
                        coverDirection = turnDirection
                        guard let targetSnapshot = renderSnapshot(for: target) else {
                            let targetVC = displayViewController(for: target)
                            if isPlaceholderDisplay(targetVC) {
                                pendingNavigation = PendingNavigation(target: target.position.map(NavigationTarget.position) ?? .page(target.page))
                                AppLogger.render("[FlipTrace] coverInteractive forward blocked placeholder targetPage=\(target.page) position=\(target.position.map { "\($0)" } ?? "nil")")
                            }
                            return
                        }
                        beginOverlayDrag(from: startPage, to: targetSnapshot, motion: motion, in: view)
                        coverTarget = target
                    } else if turnDirection == .backward,
                              let target = turnTarget(.backward, from: visibleTarget) {
                        // Don't start animation if snapshot is not ready (chapter not loaded).
                        guard let targetSnapshot = renderSnapshot(for: target) else { return }
                        coverDirection = turnDirection
                        beginOverlayDrag(from: startPage, to: targetSnapshot, motion: motion, in: view)
                        coverTarget = target
                    }
                    if coverTarget != nil { onUserPageTurnBegan() }
                }
                guard coverTarget != nil, let coverDirection else { return }
                let motion = ReaderCoverPageMotion(direction: coverDirection, isRTL: isRTL)
                let rawProgress = min(motion.dragProgress(translationX: translationX, width: width), 0.999)
                if let rippleTurnView {
                    rippleTurnView.setProgress(rawProgress)
                    return
                }
                let newX = motion.interactiveX(progress: rawProgress, width: width)
                coverIncomingImageView.frame.origin.x = newX
                coverShadowView.frame.origin.x = newX
                if coverDirection == .backward {
                    coverDimView.frame = coverCurrentImageView.bounds
                    coverDimView.alpha = rawProgress * GestureConstants.maxDimmingAlpha
                } else if coverDirection == .forward {
                    coverDimView.frame = coverCurrentImageView.bounds
                    coverDimView.alpha = (1 - rawProgress) * GestureConstants.maxDimmingAlpha
                }

            case .ended, .cancelled, .failed:
                guard let target = coverTarget, let coverDirection else {
                    resetCoverOverlay()
                    return
                }
                let motion = ReaderCoverPageMotion(direction: coverDirection, isRTL: isRTL)
                let shouldCommit = motion.shouldCommit(
                    translationX: translationX,
                    velocityX: velocityX,
                    width: width
                )
                beginAnimatedTransition()

                let land = {
                    if shouldCommit {
                        var settledPosition: CoreTextReadingPosition?
                        // Set the real VC immediately so updateUIViewController returns early, avoiding double animation.
                        let landing = self.renumbered(target)
                        if let pvc = self.coverPageViewController {
                            let realVC = self.displayViewController(for: landing)
                            AppLogger.render("[FlipTrace] coverInteractive commit targetPage=\(landing.page) realType=\(type(of: realVC))")
                            self.applyPlaybackHighlight(to: realVC)
                            pvc.setViewControllers([realVC], direction: .forward, animated: false)
                            pvc.view.layoutIfNeeded()
                            self.captureStablePosition(from: realVC, readerDriven: true)
                            settledPosition = self.readingPosition(from: realVC)
                        }
                        self.publishCurrentPage(
                            landing.page,
                            position: settledPosition,
                            notify: true
                        )
                        self.warmUpNext(currentGlobalPage: landing.page)
                    } else if let pvc = self.coverPageViewController,
                              let shown = pvc.viewControllers?.first,
                              let page = (shown as? any PageIndexProviding)?.globalPageIndex {
                        // The page stayed. A tap or volume-key turn that came in during the
                        // drag was dropped, but it had already moved the page binding on:
                        // put it back on the page shown, or 書籤 acts on the next page.
                        self.publishCurrentPage(page, notify: false)
                    }
                    self.resetCoverOverlay()
                    if let pvc = self.coverPageViewController {
                        self.endAnimatedTransition(on: pvc)
                    }
                }

                if let rippleTurnView {
                    let destination: CGFloat = shouldCommit ? 1 : 0
                    rippleTurnView.run(
                        to: destination,
                        duration: ReaderRippleTurnMotion.settleDuration(
                            from: motion.dragProgress(translationX: translationX, width: width),
                            to: destination
                        ),
                        completion: land
                    )
                    return
                }

                let destX = motion.settledX(width: width, shouldCommit: shouldCommit)
                UIView.animate(
                    withDuration: ReaderCoverPageMotion.settleDuration,
                    delay: 0,
                    usingSpringWithDamping: 1,
                    initialSpringVelocity: ReaderCoverPageMotion.settleSpringVelocity(
                        currentX: coverIncomingImageView.frame.origin.x,
                        destinationX: destX,
                        velocityX: velocityX
                    ),
                    options: []
                ) {
                    self.coverIncomingImageView.frame.origin.x = destX
                    self.coverShadowView.frame.origin.x = destX
                    if coverDirection == .backward {
                        self.coverDimView.alpha = shouldCommit ? GestureConstants.maxDimmingAlpha : 0
                    } else if coverDirection == .forward {
                        self.coverDimView.alpha = shouldCommit ? 0 : GestureConstants.maxDimmingAlpha
                    }
                } completion: { _ in
                    land()
                }

            default:
                break
            }
        }

        // MARK: - Cover programmatic transition (tap zone)

        func animateCoverTransition(
            from oldPage: Int,
            to target: ReaderPageTurnTarget,
            direction: UIPageViewController.NavigationDirection,
            on pvc: UIPageViewController
        ) {
            guard !isAnimatingTransition else { return }
            guard let view = pvc.view else { return }
            
            // Boundary protection
            let total = currentEngine.totalPages
            guard target.page >= 0, total == 0 || target.page < total else {
                resetCoverOverlay()
                return
            }
            let targetSnapshot = renderSnapshot(for: target)
            if targetSnapshot == nil {
                let targetVC = displayViewController(for: target)
                if isPlaceholderDisplay(targetVC) {
                    pendingNavigation = PendingNavigation(target: target.position.map(NavigationTarget.position) ?? .page(target.page))
                    AppLogger.render("[FlipTrace] coverProgrammatic blocked placeholder targetPage=\(target.page) position=\(target.position.map { "\($0)" } ?? "nil")")
                    return
                }
            }
            
            beginAnimatedTransition()
            let width = max(view.bounds.width, 1)

            // Clean up any lingering animation state.
            coverOverlayView.layer.removeAllAnimations()
            coverIncomingImageView.layer.removeAllAnimations()
            coverShadowView.layer.removeAllAnimations()
            coverDimView.layer.removeAllAnimations()

            coverOverlayView.frame = view.bounds
            coverCurrentImageView.frame = view.bounds
            showCoverOverlay()

            let turnDirection: ReaderCoverTurnDirection = target.page >= oldPage ? .forward : .backward
            let motion = ReaderCoverPageMotion(direction: turnDirection, isRTL: isRTL)

            // The turn lands on its target. It used to land on the page-number binding,
            // which the tap had set to the visible index ± 1: an index past the chapters
            // laid out names whichever chapter the estimates put there.
            let land = {
                let landing = self.renumbered(target)
                let realVC = self.displayViewController(for: landing)
                AppLogger.render("[FlipTrace] coverProgrammatic \(turnDirection) landing=\(landing.page) realType=\(type(of: realVC))")
                self.applyPlaybackHighlight(to: realVC)
                pvc.setViewControllers([realVC], direction: direction, animated: false)
                pvc.view.layoutIfNeeded()

                self.captureStablePosition(from: realVC, readerDriven: true)
                self.publishCurrentPage(
                    landing.page,
                    position: self.readingPosition(from: realVC),
                    notify: true
                )
                self.warmUpNext(currentGlobalPage: landing.page)

                self.resetCoverOverlay()
                self.endAnimatedTransition(on: pvc)
            }

            if turnDirection == .forward {
                setupForwardOutgoing(currentPageSnapshot: oldPage, newPageImage: targetSnapshot, motion: motion, in: view)
                coverDimView.alpha = 0.35
                beginRetimableTurn(on: coverOverlayView.layer, builtInSpeed: activeTurnSpeed)
                UIView.animate(withDuration: 0.25 / Double(activeTurnSpeed), delay: 0, options: [.curveEaseOut]) {
                    let destX = motion.settledX(width: width, shouldCommit: true)
                    self.coverIncomingImageView.frame.origin.x = destX
                    self.coverShadowView.frame.origin.x = destX
                    self.coverDimView.alpha = 0
                } completion: { _ in
                    self.endRetimableTurn()
                    land()
                }
            } else {
                guard let targetSnapshot else {
                    AppLogger.render("[FlipTrace] coverProgrammatic backward snapshotMiss targetPage=\(target.page)")
                    land()
                    return
                }
                coverCurrentImageView.image = renderSnapshotForDisplayPage(oldPage)
                setupIncomingView(snapshot: targetSnapshot, motion: motion, in: view)
                beginRetimableTurn(on: coverOverlayView.layer, builtInSpeed: activeTurnSpeed)
                UIView.animate(withDuration: 0.25 / Double(activeTurnSpeed), delay: 0, options: [.curveEaseOut]) {
                    let destX = motion.settledX(width: width, shouldCommit: true)
                    self.coverIncomingImageView.frame.origin.x = destX
                    self.coverShadowView.frame.origin.x = destX
                    self.coverDimView.alpha = 0.3
                } completion: { _ in
                    self.endRetimableTurn()
                    land()
                }
            }
        }

        private func showCurrentSnapshot(page: Int, on view: UIView) {
            coverOverlayView.frame = view.bounds
            coverCurrentImageView.frame = view.bounds
            coverCurrentImageView.image = renderSnapshotForDisplayPage(page)
            showCoverOverlay()
        }

        private func setupForwardOutgoing(
            currentPageSnapshot: Int,
            newPageImage: UIImage?,
            motion: ReaderCoverPageMotion,
            in view: UIView
        ) {
            let width = max(view.bounds.width, 1)
            let h = view.bounds.height
            // New page as static background.
            coverCurrentImageView.image = newPageImage
            coverCurrentImageView.frame = CGRect(x: 0, y: 0, width: width, height: h)
            coverIncomingImageView.layer.maskedCorners = motion.movingEdgeCorners
            coverIncomingImageView.image = renderSnapshotForDisplayPage(currentPageSnapshot)
            coverIncomingImageView.frame = CGRect(x: motion.initialX(width: width), y: 0, width: width, height: h)
            coverShadowView.layer.maskedCorners = motion.movingEdgeCorners
            coverShadowView.layer.shadowOffset = motion.shadowOffset
            coverShadowView.frame = CGRect(x: motion.initialX(width: width), y: 0, width: width, height: h)
            coverShadowView.layer.shadowPath = UIBezierPath(rect: CGRect(x: 0, y: 0, width: width, height: h)).cgPath
            coverDimView.frame = CGRect(x: 0, y: 0, width: width, height: h)
        }

        private func setupIncomingView(
            snapshot: UIImage?,
            motion: ReaderCoverPageMotion,
            in view: UIView
        ) {
            let width = max(view.bounds.width, 1)
            let h = view.bounds.height
            coverIncomingImageView.layer.maskedCorners = motion.movingEdgeCorners
            coverIncomingImageView.image = snapshot
            coverIncomingImageView.frame = CGRect(x: motion.initialX(width: width), y: 0, width: width, height: h)
            coverShadowView.layer.maskedCorners = motion.movingEdgeCorners
            coverShadowView.layer.shadowOffset = motion.shadowOffset
            coverShadowView.frame = CGRect(x: motion.initialX(width: width), y: 0, width: width, height: h)
            coverShadowView.layer.shadowPath = UIBezierPath(rect: CGRect(x: 0, y: 0, width: width, height: h)).cgPath
            coverDimView.frame = coverCurrentImageView.bounds
            coverDimView.alpha = 0
        }

        /// Puts the overlay up at the start of a finger-driven turn, on the page being
        /// left.
        private func beginOverlayDrag(
            from startPage: Int,
            to targetSnapshot: UIImage,
            motion: ReaderCoverPageMotion,
            in view: UIView
        ) {
            if pageTurnStyle == .ripple {
                // With nothing to draw with — the shader still compiling in the
                // reader's first moments, or a GPU that refused a texture, which
                // `beginRippleTurn` logged — the drag still turns the page: it lands
                // on release without a picture, as a tapped turn does, and stays for
                // as long as 水波紋 does.
                _ = beginRippleTurn(
                    from: renderSnapshotForDisplayPage(startPage),
                    to: targetSnapshot,
                    origin: rippleDragOrigin,
                    direction: motion.direction,
                    in: view
                )
                return
            }
            coverOverlayView.frame = view.bounds
            coverCurrentImageView.frame = view.bounds
            if motion.direction == .forward {
                showCoverOverlay()
                setupForwardOutgoing(currentPageSnapshot: startPage, newPageImage: targetSnapshot, motion: motion, in: view)
            } else {
                coverCurrentImageView.image = renderSnapshotForDisplayPage(startPage)
                showCoverOverlay()
                setupIncomingView(snapshot: targetSnapshot, motion: motion, in: view)
            }
        }

        private func resetCoverOverlay() {
            // Only a turn this drag put up: a tapped 水波紋 turn that began after the
            // drag did takes its own view down when it lands.
            if coverTarget != nil { rippleTurnView?.end() }
            coverOverlayView.isHidden = true
            coverCurrentImageView.frame.origin.x = 0
            coverCurrentImageView.image = nil
            coverIncomingImageView.image = nil
            coverShadowView.frame = .zero
            coverDimView.alpha = 0
            coverTarget = nil
            coverDirection = nil
        }

        // MARK: - Swipe-up exit gesture

        @objc func handleSwipeUpExitPan(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            let progress = ReaderSwipeUpExitMotion.progress(
                forTranslationY: gesture.translation(in: view).y
            )

            switch gesture.state {
            case .began:
                swipeUpExitArmed = false
                swipeUpExitHaptic.prepare()
                let chip = ensureSwipeUpExitChip(in: view)
                chip.layer.removeAllAnimations()
                chip.isHidden = false
                applySwipeUpExitChipLayout(progress: progress, in: view)

            case .changed:
                let armed = progress >= ReaderSwipeUpExitMotion.commitProgress
                if armed != swipeUpExitArmed {
                    swipeUpExitArmed = armed
                    if armed { swipeUpExitHaptic.impactOccurred() }
                }
                applySwipeUpExitChipLayout(progress: progress, in: view)

            case .ended, .cancelled, .failed:
                let shouldExit = gesture.state == .ended && ReaderSwipeUpExitMotion.shouldCommit(
                    progress: progress,
                    velocityY: gesture.velocity(in: view).y
                )
                swipeUpExitArmed = false
                if shouldExit {
                    UIView.animate(withDuration: ReaderSwipeUpExitMotion.commitFadeDuration) {
                        self.swipeUpExitChipContainer?.alpha = 0
                    } completion: { _ in
                        self.swipeUpExitChipContainer?.isHidden = true
                    }
                    onSwipeUpExit()
                } else {
                    UIView.animate(
                        withDuration: ReaderSwipeUpExitMotion.cancelSettleDuration,
                        delay: 0,
                        options: [.curveEaseOut, .beginFromCurrentState]
                    ) {
                        self.applySwipeUpExitChipLayout(progress: 0, in: view)
                    } completion: { _ in
                        self.swipeUpExitChipContainer?.isHidden = true
                    }
                }

            default:
                break
            }
        }

        /// Builds the ✕ chip lazily and keeps it parented to the gesture's view.
        /// A blur circle adapts to any reader background; the icon follows the
        /// current theme's text color.
        private func ensureSwipeUpExitChip(in view: UIView) -> UIView {
            let chip: UIView
            if let existing = swipeUpExitChipContainer {
                chip = existing
            } else {
                let size = ReaderSwipeUpExitMotion.chipDiameter
                let container = UIView(frame: CGRect(x: 0, y: 0, width: size, height: size))
                container.isUserInteractionEnabled = false
                container.layer.shadowColor = UIColor.black.cgColor
                container.layer.shadowOpacity = 0.18
                container.layer.shadowRadius = 10
                container.layer.shadowOffset = CGSize(width: 0, height: 4)

                let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
                blur.frame = container.bounds
                blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                blur.clipsToBounds = true
                blur.layer.cornerRadius = size / 2
                container.addSubview(blur)

                let icon = UIImageView(
                    image: UIImage(
                        systemName: "xmark",
                        withConfiguration: UIImage.SymbolConfiguration(
                            pointSize: ReaderSwipeUpExitMotion.chipIconPointSize,
                            weight: .semibold
                        )
                    )
                )
                icon.contentMode = .center
                icon.frame = container.bounds
                icon.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                container.addSubview(icon)

                swipeUpExitChipContainer = container
                swipeUpExitChipIcon = icon
                chip = container
            }
            swipeUpExitChipIcon?.tintColor = UIColor(currentTheme.textColor)
            if chip.superview !== view {
                chip.removeFromSuperview()
                view.addSubview(chip)
            }
            view.bringSubviewToFront(chip)
            return chip
        }

        private func applySwipeUpExitChipLayout(progress: CGFloat, in view: UIView) {
            guard let chip = swipeUpExitChipContainer else { return }
            var scale = ReaderSwipeUpExitMotion.chipScale(forProgress: progress)
            if swipeUpExitArmed { scale *= ReaderSwipeUpExitMotion.armedScaleBoost }
            chip.center = CGPoint(
                x: view.bounds.midX,
                y: ReaderSwipeUpExitMotion.chipCenterY(
                    forProgress: progress,
                    viewHeight: view.bounds.height,
                    bottomSafeInset: view.safeAreaInsets.bottom
                )
            )
            chip.transform = CGAffineTransform(scaleX: scale, y: scale)
            chip.alpha = ReaderSwipeUpExitMotion.chipAlpha(forProgress: progress)
        }

        // MARK: - Pull-down bookmark gesture

        @objc func handlePullDownBookmarkPan(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            let translationY = gesture.translation(in: view).y
            let progress = ReaderPullDownBookmarkMotion.progress(forTranslationY: translationY)

            switch gesture.state {
            case .began:
                pullDownBookmarkWasBookmarked = isCurrentPageBookmarked()
                pullDownBookmarkPhase = .pulling
                pullDownBookmarkHaptic.prepare()
                view.layer.removeAnimation(forKey: Self.pullDownSettleAnimationKey)
                preparePullDownHint(in: view)
                pullDownRibbonHost = bookmarkRibbonHost()
                pullDownRibbonHost?.beginInteractiveBookmarkRibbon()
                applyPullDown(translationY: translationY, progress: progress, in: view)

            case .changed:
                let phase = ReaderPullDownBookmarkMotion.phase(forProgress: progress)
                if phase != pullDownBookmarkPhase {
                    pullDownBookmarkPhase = phase
                    if phase == .armed { pullDownBookmarkHaptic.impactOccurred() }
                    updatePullDownHintText()
                }
                applyPullDown(translationY: translationY, progress: progress, in: view)

            case .ended, .cancelled, .failed:
                let wasBookmarked = pullDownBookmarkWasBookmarked
                let commits = gesture.state == .ended && ReaderPullDownBookmarkMotion.shouldCommit(
                    progress: progress,
                    velocityY: gesture.velocity(in: view).y
                )
                if commits {
                    // Also raises the 已加入／已移除 toast and its announcement — the
                    // same ones the top bar's button gets.
                    onPullDownBookmark()
                }
                // The ribbon settles on the outcome now rather than when the page's
                // bars next come round; those follow the store and say the same thing.
                pullDownRibbonHost?.endInteractiveBookmarkRibbon(
                    isBookmarked: commits ? !wasBookmarked : wasBookmarked
                )
                pullDownRibbonHost = nil
                settlePullDown(in: view)
                pullDownBookmarkPhase = .pulling

            default:
                break
            }
        }

        /// The page the reader is on — the one `isCurrentPageBookmarked` answers for.
        /// In a spread that is one of the two halves, not the spread.
        private func bookmarkRibbonHost() -> (any ReaderBookmarkRibbonHosting)? {
            if usesMidSpine {
                return pullDownPageViewController.flatMap(readingPage(of:)) as? any ReaderBookmarkRibbonHosting
            }
            for viewController in pullDownPageViewController?.viewControllers ?? [] {
                if let spread = viewController as? ReaderSpreadPageViewController {
                    let halves = spread.pageViewControllers
                    let current = halves.first {
                        ($0 as? any PageIndexProviding)?.globalPageIndex == currentPage
                    }
                    return (current ?? halves.first) as? any ReaderBookmarkRibbonHosting
                }
                if let host = viewController as? any ReaderBookmarkRibbonHosting {
                    return host
                }
            }
            return nil
        }

        /// Moves the whole page down through the container layer's `sublayerTransform`.
        ///
        /// Not a view transform on UIPageViewController's own subviews: its content
        /// view re-lays its queuing scroll view out on every frame, setting `frame`
        /// back to its bounds, and a frame set on a transformed view is taken out of
        /// `center` — measured on the simulator, `transform.ty` read 46pt while
        /// `center` had been pulled up 45pt to match, so the page never moved.
        /// UIKit layout never touches `sublayerTransform`, and it carries everything
        /// the page shows at once: both halves of a spread, the cover overlay, the
        /// auto-read curtain, the ribbon, and the hint riding above the page's edge.
        private func applyPullDown(translationY: CGFloat, progress: CGFloat, in view: UIView) {
            let offset = ReaderPullDownBookmarkMotion.pageOffset(forTranslationY: translationY)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            view.layer.sublayerTransform = CATransform3DMakeTranslation(0, offset, 0)
            CATransaction.commit()
            pullDownRibbonHost?.setInteractiveBookmarkRibbonReveal(
                ReaderPullDownBookmarkMotion.ribbonReveal(
                    progress: progress,
                    wasBookmarked: pullDownBookmarkWasBookmarked
                )
            )
            pullDownHintLabel.alpha = ReaderPullDownBookmarkMotion.hintAlpha(forProgress: progress)
        }

        static let pullDownSettleAnimationKey = "pullDownBookmarkSettle"

        /// The page springs back into place, carrying the hint up with its edge.
        private func settlePullDown(in view: UIView) {
            let layer = view.layer
            let from = layer.presentation()?.sublayerTransform ?? layer.sublayerTransform
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.sublayerTransform = CATransform3DIdentity
            CATransaction.commit()

            let animation: CABasicAnimation
            let duration: TimeInterval
            if UIAccessibility.isReduceMotionEnabled {
                // Reduce Motion: no spring overshoot, just a short ease home.
                animation = CABasicAnimation(keyPath: "sublayerTransform")
                animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
                duration = ReaderPullDownBookmarkMotion.reducedMotionSettleDuration
            } else {
                let spring = CASpringAnimation(
                    perceptualDuration: ReaderPullDownBookmarkMotion.settleDuration,
                    bounce: ReaderPullDownBookmarkMotion.settleBounce
                )
                animation = spring
                duration = spring.settlingDuration
            }
            animation.fromValue = NSValue(caTransform3D: from)
            animation.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            animation.duration = duration
            layer.add(animation, forKey: Self.pullDownSettleAnimationKey)

            UIView.animate(
                withDuration: min(duration, ReaderPullDownBookmarkMotion.settleDuration),
                delay: 0,
                options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]
            ) {
                self.pullDownHintLabel.alpha = 0
            }
        }

        private func preparePullDownHint(in view: UIView) {
            let label = pullDownHintLabel
            if label.superview !== view {
                label.removeFromSuperview()
                label.font = GlobalAppTypography.uiFont(
                    .footnote,
                    postScriptName: GlobalAppTypography.activePostScriptName
                )
                label.adjustsFontForContentSizeCategory = true
                label.textAlignment = .center
                label.isUserInteractionEnabled = false
                // VoiceOver hears the outcome as an announcement instead.
                label.isAccessibilityElement = false
                view.addSubview(label)
            }
            view.bringSubviewToFront(label)
            label.textColor = UIColor(currentTheme.textColor).withAlphaComponent(0.6)
            label.layer.removeAllAnimations()
            label.alpha = 0
            updatePullDownHintText()
        }

        /// Sets the wording and parks the hint just above the page's top edge, where
        /// the pull reveals it.
        private func updatePullDownHintText() {
            let label = pullDownHintLabel
            label.text = localized(ReaderPullDownBookmarkMotion.hintKey(
                isBookmarked: pullDownBookmarkWasBookmarked,
                phase: pullDownBookmarkPhase
            ))
            label.sizeToFit()
            label.center = CGPoint(
                x: label.superview?.bounds.midX ?? label.center.x,
                y: ReaderPullDownBookmarkMotion.hintCenterY(hintHeight: label.bounds.height)
            )
        }

        // MARK: - UIGestureRecognizerDelegate (swipe-up exit / pull-down bookmark)

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === curlBoundaryGatePan {
                return curlBoundaryGateStops(gestureRecognizer)
            }
            if gestureRecognizer === pullDownBookmarkPanGesture {
                guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                      let view = pan.view,
                      GlobalSettings.shared.readerPullDownToBookmark,
                      !isAnimatingTransition, !isPageTransitioning,
                      // A 載入中 page is not a page yet; there is nothing to bookmark.
                      let visible = pullDownPageViewController.flatMap(readingPage(of:)),
                      !isPlaceholderDisplay(visible) else { return false }
                return ReaderPullDownBookmarkMotion.shouldBegin(velocity: pan.velocity(in: view))
            }
            guard gestureRecognizer === swipeUpExitPanGesture else { return true }
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let view = pan.view,
                  GlobalSettings.shared.readerSwipeUpToExit,
                  !isAnimatingTransition, !isPageTransitioning else { return false }
            return ReaderSwipeUpExitMotion.shouldBegin(velocity: pan.velocity(in: view))
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // UIKit's curl pan waits for the book-edge gate, which fails in the same touch
            // event unless it stops the drag. Not the vertical pans: the gate waits for them
            // (below), and making each wait for the other is a cycle.
            if gestureRecognizer === curlBoundaryGatePan {
                return otherGestureRecognizer is UIPanGestureRecognizer
                    && otherGestureRecognizer.view === gestureRecognizer.view
                    && otherGestureRecognizer !== swipeUpExitPanGesture
                    && otherGestureRecognizer !== pullDownBookmarkPanGesture
            }
            // Horizontal page-turn pans on the same container (cover / instant /
            // curl) and the book-edge gate wait for the vertical pans, which fail
            // immediately unless the drag is clearly up or down — page turns keep
            // their responsiveness.
            guard gestureRecognizer === swipeUpExitPanGesture
                    || gestureRecognizer === pullDownBookmarkPanGesture else { return false }
            // Not each other: the two vertical pans are mutually exclusive by
            // direction already, and making each wait for the other is a cycle.
            guard otherGestureRecognizer !== swipeUpExitPanGesture,
                  otherGestureRecognizer !== pullDownBookmarkPanGesture else { return false }
            return otherGestureRecognizer is UIPanGestureRecognizer
                && otherGestureRecognizer.view === gestureRecognizer.view
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // Selection-handle drags travel vertically too; the page content's own
            // pan wins whenever a text selection can consume the touch — on either
            // engine's page.
            guard gestureRecognizer === swipeUpExitPanGesture
                    || gestureRecognizer === pullDownBookmarkPanGesture else { return false }
            return otherGestureRecognizer is UIPanGestureRecognizer
                && (otherGestureRecognizer.view is CoreTextPageView
                    || otherGestureRecognizer.view is BrowserLayoutPageView)
        }
    }
}
