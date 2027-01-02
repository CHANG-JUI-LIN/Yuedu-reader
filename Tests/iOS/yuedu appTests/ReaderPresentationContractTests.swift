@testable import YueduCoreText
import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import yuedu_app

@MainActor
struct ReaderPresentationContractTests {
    @Test("maps app page turn styles to paging adapter descriptors")
    func mapsPageTurnStyleToAdapterDescriptor() {
        let slide = PageViewControllerPagingAdapterDescriptor(pageTurnStyle: .slide)
        #expect(slide.style == .slide)
        #expect(slide.transitionStyle == .scroll)
        #expect(!slide.disablesBuiltInSwipe)
        #expect(!slide.usesCoverOverlay)
        #expect(!slide.usesInstantPan)
        #expect(slide.spineLocation(isRTL: true) == .min)

        let curl = PageViewControllerPagingAdapterDescriptor(pageTurnStyle: .curl)
        #expect(curl.style == .curl)
        #expect(curl.transitionStyle == .pageCurl)
        #expect(!curl.disablesBuiltInSwipe)
        #expect(!curl.usesInstantPan)
        #expect(curl.isDoubleSided)
        #expect(curl.spineLocation(isRTL: true) == .max)

        let cover = PageViewControllerPagingAdapterDescriptor(pageTurnStyle: .cover)
        #expect(cover.style == .cover)
        #expect(cover.transitionStyle == .scroll)
        #expect(cover.disablesBuiltInSwipe)
        #expect(cover.usesCoverOverlay)
        #expect(!cover.usesInstantPan)
        #expect(cover.spineLocation(isRTL: true) == .max)

        // 水波紋 turns pages with its own pan and draws them itself: the page view
        // controller neither swipes nor animates.
        let ripple = PageViewControllerPagingAdapterDescriptor(pageTurnStyle: .ripple)
        #expect(ripple.style == .ripple)
        #expect(ripple.transitionStyle == .scroll)
        #expect(ripple.disablesBuiltInSwipe)
        #expect(ripple.usesRippleOverlay)
        #expect(!ripple.usesCoverOverlay)
        #expect(!ripple.usesInstantPan)
        #expect(!ripple.isDoubleSided)
        #expect(!cover.usesRippleOverlay)

        let none = PageViewControllerPagingAdapterDescriptor(pageTurnStyle: .none)
        #expect(none.style == .none)
        #expect(none.transitionStyle == .scroll)
        #expect(none.disablesBuiltInSwipe)
        #expect(!none.usesCoverOverlay)
        #expect(none.usesInstantPan)

        // An engine with no page pictures (a fixed-layout book): 覆蓋 and 水波紋 have
        // nothing to drag, so a swipe turns the page as 無 does.
        for style in [PageTurnStyle.cover, .ripple] {
            let pictureless = PageViewControllerPagingAdapterDescriptor(pageTurnStyle: style, rendersSnapshots: false)
            #expect(pictureless.disablesBuiltInSwipe)
            #expect(!pictureless.usesCoverOverlay)
            #expect(!pictureless.usesRippleOverlay)
            #expect(pictureless.usesInstantPan)
        }
    }

    @Test("a 仿真 spread turns around the centre spine; a fixed-layout one keeps the outer spine")
    func curlSpreadUsesMidSpine() {
        for isRTL in [false, true] {
            let spread = PageViewControllerPagingAdapterDescriptor(pageTurnStyle: .curl, isDoublePageSpread: true)
            #expect(spread.usesMidSpine)
            #expect(spread.isDoubleSided)
            #expect(spread.spineLocation(isRTL: isRTL) == .mid)
            #expect(spread.spreadGutter == 0)

            let fixedLayout = PageViewControllerPagingAdapterDescriptor(
                pageTurnStyle: .curl, isDoublePageSpread: true, pairsOwnSpreads: true
            )
            #expect(!fixedLayout.usesMidSpine)
            #expect(!fixedLayout.isDoubleSided)
            #expect(fixedLayout.spineLocation(isRTL: isRTL) == (isRTL ? .max : .min))
            #expect(fixedLayout.spreadGutter == DSLayout.readerSpreadGutter)
        }

        // The page width does not depend on whether a spread is showing yet, so turning a
        // window into a spread does not lay the book out twice.
        let single = PageViewControllerPagingAdapterDescriptor(pageTurnStyle: .curl)
        #expect(!single.usesMidSpine)
        #expect(single.spreadGutter == 0)

        for style in [PageTurnStyle.slide, .cover, .ripple, .none] {
            let spread = PageViewControllerPagingAdapterDescriptor(pageTurnStyle: style, isDoublePageSpread: true)
            #expect(!spread.usesMidSpine)
            #expect(spread.spreadGutter == DSLayout.readerSpreadGutter)
        }
    }

    @Test("cover motion mirrors gesture and offscreen edge for RTL")
    func coverMotionMirrorsGestureAndOffscreenEdgeForRTL() {
        let width: CGFloat = 320

        #expect(ReaderCoverPageMotion.direction(for: -24, threshold: 18, isRTL: false) == .forward)
        #expect(ReaderCoverPageMotion.direction(for: 24, threshold: 18, isRTL: false) == .backward)
        #expect(ReaderCoverPageMotion.direction(for: 24, threshold: 18, isRTL: true) == .forward)
        #expect(ReaderCoverPageMotion.direction(for: -24, threshold: 18, isRTL: true) == .backward)

        let ltrForward = ReaderCoverPageMotion(direction: .forward, isRTL: false)
        #expect(ltrForward.initialX(width: width) == 0)
        #expect(ltrForward.interactiveX(progress: 0.5, width: width) == -160)
        #expect(ltrForward.settledX(width: width, shouldCommit: true) == -width - ltrForward.shadowReach)

        let rtlForward = ReaderCoverPageMotion(direction: .forward, isRTL: true)
        #expect(rtlForward.initialX(width: width) == 0)
        #expect(rtlForward.interactiveX(progress: 0.5, width: width) == 160)
        #expect(rtlForward.settledX(width: width, shouldCommit: true) == width + rtlForward.shadowReach)

        let rtlBackward = ReaderCoverPageMotion(direction: .backward, isRTL: true)
        #expect(rtlBackward.initialX(width: width) == width + rtlBackward.shadowReach)
        #expect(rtlBackward.interactiveX(progress: 0.5, width: width) == 160)
        #expect(rtlBackward.settledX(width: width, shouldCommit: true) == 0)
    }

    @Test("a cover page at rest off the screen takes its shadow with it")
    func coverPageAtRestOffscreenLeavesNoShadow() {
        let width: CGFloat = 320
        for isRTL in [false, true] {
            for direction in [ReaderCoverTurnDirection.forward, .backward] {
                let motion = ReaderCoverPageMotion(direction: direction, isRTL: isRTL)
                // Turned away, or a page coming in let go of too early.
                let restX = motion.settledX(width: width, shouldCommit: direction == .forward)
                let shadow = CGRect(x: restX, y: 0, width: width, height: 1)
                    .offsetBy(dx: motion.shadowOffset.width, dy: 0)
                    .insetBy(dx: -3 * ReaderCoverPageMotion.shadowRadius, dy: 0)
                #expect(isRTL ? shadow.minX >= width : shadow.maxX <= 0,
                        "\(direction) RTL \(isRTL): the shadow still covers \(shadow)")
            }
        }
    }

    @Test("a cover page flicked back the way it came does not turn")
    func coverReleaseFollowsTheDirectionOfTheFlick() {
        let width: CGFloat = 400
        let fast = ReaderCoverPageMotion.commitVelocityThreshold + 100
        // LTR forward travels leftwards (negative x); RTL forward rightwards.
        let cases: [(ReaderCoverPageMotion, CGFloat)] = [
            (ReaderCoverPageMotion(direction: .forward, isRTL: false), -1),
            (ReaderCoverPageMotion(direction: .backward, isRTL: false), 1),
            (ReaderCoverPageMotion(direction: .forward, isRTL: true), 1),
            (ReaderCoverPageMotion(direction: .backward, isRTL: true), -1)
        ]
        for (motion, way) in cases {
            // Dragged well past the distance threshold, then flicked back: cancel.
            #expect(!motion.shouldCommit(translationX: way * 240, velocityX: -way * fast, width: width))
            // A short drag flicked onwards: turn.
            #expect(motion.shouldCommit(translationX: way * 30, velocityX: way * fast, width: width))
            // Let go slowly: distance decides.
            #expect(motion.shouldCommit(translationX: way * 240, velocityX: 0, width: width))
            #expect(!motion.shouldCommit(translationX: way * 60, velocityX: 0, width: width))
            // Dragged back through the starting point and out the other side: no
            // progress, however far.
            #expect(motion.dragProgress(translationX: -way * 300, width: width) == 0)
            #expect(!motion.shouldCommit(translationX: -way * 300, velocityX: 0, width: width))
            #expect(motion.dragProgress(translationX: way * 100, width: width) == 0.25)
        }
    }

    @Test("fixed layout spread pairing honors page-spread sides and center pages")
    func fixedLayoutSpreadPairingHonorsPageSpreadSidesAndCenterPages() {
        let chapters = [
            fixedLayoutChapter(index: 0, spreadSide: .right),
            fixedLayoutChapter(index: 1, spreadSide: .left),
            fixedLayoutChapter(index: 2, spreadSide: .right),
            fixedLayoutChapter(index: 3, spreadSide: .center),
            fixedLayoutChapter(index: 4, spreadSide: .left)
        ]

        let ltrPairs = FixedLayoutSpreadPairingBuilder.build(chapters: chapters, isRTL: false)

        #expect(ltrPairs == [
            FixedLayoutSpreadPair(leftPage: nil, rightPage: 0, isSinglePage: false),
            FixedLayoutSpreadPair(leftPage: 1, rightPage: 2, isSinglePage: false),
            FixedLayoutSpreadPair(leftPage: 3, rightPage: nil, isSinglePage: true),
            FixedLayoutSpreadPair(leftPage: 4, rightPage: nil, isSinglePage: false)
        ])

        let rtlAutoPairs = FixedLayoutSpreadPairingBuilder.build(
            chapters: [
                fixedLayoutChapter(index: 0, spreadSide: .auto),
                fixedLayoutChapter(index: 1, spreadSide: .auto),
                fixedLayoutChapter(index: 2, spreadSide: .auto)
            ],
            isRTL: true
        )

        #expect(rtlAutoPairs == [
            FixedLayoutSpreadPair(leftPage: 1, rightPage: 0, isSinglePage: false),
            FixedLayoutSpreadPair(leftPage: nil, rightPage: 2, isSinglePage: false)
        ])
    }

    @Test("fixed layout zoom metrics fit and center page content")
    func fixedLayoutZoomMetricsFitAndCenterPageContent() {
        let pageSize = CGSize(width: 800, height: 600)
        let availableSize = CGSize(width: 400, height: 600)
        let fitScale = FixedLayoutZoomMetrics.fitScale(pageSize: pageSize, availableSize: availableSize)

        #expect(fitScale == 0.5)

        let insets = FixedLayoutZoomMetrics.centeredInsets(
            pageSize: pageSize,
            boundsSize: availableSize,
            zoomScale: 0.5
        )

        #expect(insets.left == 0)
        #expect(insets.right == 0)
        #expect(insets.top == 150)
        #expect(insets.bottom == 150)
    }

    @Test("reader orientation controller keeps app default narrow and maps FXL orientation")
    func readerOrientationControllerMapsFixedLayoutOrientation() {
        #expect(ReaderOrientationController.defaultMask(for: .phone) == .allButUpsideDown)
        #expect(ReaderOrientationController.defaultMask(for: .pad) == .all)
        // 螢幕方向 (feedback #130) holds an iPhone only.
        #expect(ReaderOrientationController.defaultMask(for: .phone, lock: .portrait) == .portrait)
        #expect(ReaderOrientationController.defaultMask(for: .phone, lock: .landscape) == .landscape)
        #expect(ReaderOrientationController.defaultMask(for: .pad, lock: .portrait) == .all)
        #expect(ReaderOrientationController.mask(for: .auto) == nil)
        #expect(ReaderOrientationController.mask(for: .portrait) == .portrait)
        #expect(ReaderOrientationController.mask(for: .landscape) == .landscape)
    }

    @Test("geometry request error handler runs off the main thread without an isolation trap")
    func geometryRequestErrorHandlerRunsOffMain() async {
        // UIKit calls this handler on a BoardServices (BSAction) response queue. When it was a closure
        // inheriting the controller's @MainActor isolation, Swift 6's runtime check trapped there
        // (Crashlytics 74fef9ec). Invoke the exact value `apply` passes, from a background queue.
        let handler = ReaderOrientationController.geometryRequestErrorHandler
        let ranOffMain = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                handler(NSError(domain: "UISceneErrorDomain", code: 101))
                continuation.resume(returning: !Thread.isMainThread)
            }
        }
        #expect(ranOffMain)
    }

    @Test("spread policy asks the window, not the device: iPad landscape and an unfolded iPhone Duo")
    func spreadPolicyAsksTheWindow() {
        func mode(
            _ size: CGSize,
            regular: Bool = true,
            preferred: ReaderSpreadMode = .doublePage
        ) -> ReaderSpreadMode {
            ReaderSpreadPolicy.effectiveMode(
                preferredMode: preferred,
                viewportSize: size,
                horizontalSizeClassIsRegular: regular,
                isScrollMode: false
            )
        }
        let iPadLandscape = CGSize(width: 1024, height: 768)
        let iPadPortrait = CGSize(width: 768, height: 1024)
        let duoUnfolded = CGSize(width: 951, height: 669)
        let duoFolded = CGSize(width: 466, height: 678)
        let largeIPhoneOnItsSide = CGSize(width: 956, height: 440)
        let smallLandscapeWindow = CGSize(width: 860, height: 640)

        #expect(mode(iPadLandscape) == .doublePage)
        #expect(mode(duoUnfolded) == .doublePage)
        #expect(mode(iPadLandscape, preferred: .singlePage) == .singlePage)
        #expect(mode(iPadLandscape, preferred: .auto) == .singlePage)
        #expect(mode(iPadPortrait) == .singlePage)
        #expect(mode(duoFolded, regular: false) == .singlePage)
        #expect(mode(largeIPhoneOnItsSide) == .singlePage)
        #expect(mode(smallLandscapeWindow) == .singlePage)
        #expect(mode(iPadLandscape, regular: false) == .singlePage)

        // 頁面顯示 is offered wherever turning the window on its side gives a spread.
        #expect(ReaderSpreadPolicy.windowCanHoldSpread(viewportSize: iPadPortrait))
        #expect(ReaderSpreadPolicy.windowCanHoldSpread(viewportSize: duoUnfolded))
        #expect(ReaderSpreadPolicy.windowCanHoldSpread(viewportSize: CGSize(width: 669, height: 951)))
        #expect(!ReaderSpreadPolicy.windowCanHoldSpread(viewportSize: duoFolded))
        #expect(!ReaderSpreadPolicy.windowCanHoldSpread(viewportSize: largeIPhoneOnItsSide))
        #expect(!ReaderSpreadPolicy.windowCanHoldSpread(viewportSize: CGSize(width: 440, height: 956)))
    }

    @Test("curl virtual indices mirror when RTL uses a right-hand spine")
    func curlVirtualIndicesMirrorForRTLSpine() {
        #expect(ReaderCurlVirtualIndex.frontIndex(forGlobalPage: 3, isRTL: false) == 6)
        #expect(ReaderCurlVirtualIndex.backIndex(forLogicalPage: 3, isRTL: false) == 7)

        #expect(ReaderCurlVirtualIndex.frontIndex(forGlobalPage: 3, isRTL: true) == 7)
        #expect(ReaderCurlVirtualIndex.backIndex(forLogicalPage: 3, isRTL: true) == 6)
    }

    @Test("curl back mirrors the complete rendered page material")
    func curlBackMirrorsRenderedPageMaterial() throws {
        let renderedPageImage = splitColorImage(left: .black, right: .systemTeal)
        let position = CoreTextReadingPosition(spineIndex: 2, charOffset: 64)
        let backPage = PageBackViewController(
            virtualIndex: 7,
            logicalPageIndex: 3,
            globalPageIndex: 3,
            backgroundColor: .black,
            renderedPageImage: renderedPageImage,
            readingPosition: position
        )

        backPage.loadViewIfNeeded()

        let imageView = try #require(backPage.view.subviews.compactMap { $0 as? UIImageView }.first)
        #expect(imageView.image === renderedPageImage)
        #expect(imageView.transform == CGAffineTransform(scaleX: -1, y: 1))
        #expect(backPage.view.backgroundColor == .black)
        #expect(backPage.logicalPageIndex == 3)
        #expect(backPage.globalPageIndex == 3)
        #expect(backPage.coreTextReadingPosition == position)
    }

    private func splitColorImage(left: UIColor, right: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            context.cgContext.setFillColor(left.cgColor)
            context.cgContext.fill(CGRect(x: 0, y: 0, width: 4, height: 8))
            context.cgContext.setFillColor(right.cgColor)
            context.cgContext.fill(CGRect(x: 4, y: 0, width: 4, height: 8))
        }
    }

    @Test("session store keeps reader presentation state as a single update surface")
    func sessionStoreUpdatesPresentationState() {
        let appearance = ReaderAppearance(
            theme: .sepia,
            fontSize: 18,
            lineHeightMultiple: 1.4,
            lineSpacing: 2,
            paragraphSpacing: 6,
            letterSpacing: 0,
            marginH: 24,
            marginV: 28,
            footerHeight: 20,
            writingMode: .horizontal
        )
        let store = ReaderSessionStore(
            initialState: ReaderPresentationState(
                location: .chapterStart(0),
                direction: .ltr,
                spreadMode: .singlePage,
                viewportSize: CGSize(width: 320, height: 480),
                appearance: appearance,
                pagingStyle: .slide
            )
        )

        store.move(to: ReaderLocation(spineIndex: 3, charOffset: 42))
        store.switchPagingStyle(.curl)
        store.updateDirection(.rtl)
        store.updateSpreadMode(.doublePage)
        store.updateViewport(CGSize(width: 390, height: 844))

        #expect(store.state.location == ReaderLocation(spineIndex: 3, charOffset: 42))
        #expect(store.state.pagingStyle == .curl)
        #expect(store.state.direction == .rtl)
        #expect(store.state.spreadMode == .doublePage)
        #expect(store.state.viewportSize == CGSize(width: 390, height: 844))
    }

    @Test("reader location decodes v1 persisted payloads without metadata")
    func readerLocationDecodesLegacyPayload() throws {
        let data = try #require(#"{"spineIndex":2,"charOffset":128}"#.data(using: .utf8))
        let location = try JSONDecoder().decode(ReaderLocation.self, from: data)

        #expect(location.spineIndex == 2)
        #expect(location.charOffset == 128)
        #expect(location.source == nil)
        #expect(location.isEstimated == false)
        #expect(location.progression == nil)
    }

    @Test("EPUB TOC selection uses spine index instead of TOC array position")
    func epubTOCSelectionUsesSpineIndexInsteadOfArrayPosition() {
        let chapters = [
            BookChapter(index: 0, title: "Cover", content: ""),
            BookChapter(index: 4, title: "第一回", content: ""),
            BookChapter(index: 8, title: "第二回", content: "")
        ]

        let selected = ReaderTOCSelection.currentChapter(
            in: chapters,
            currentSpineIndex: 8,
            currentCharOffset: 0,
            anchorOffset: { _ in nil }
        )

        #expect(selected?.title == "第二回")
    }

    @Test("EPUB TOC selection advances by in-spine anchors")
    func epubTOCSelectionAdvancesByInSpineAnchors() {
        let chapters = [
            BookChapter(index: 2, title: "第二回", content: "", href: "text/ch2.xhtml"),
            BookChapter(index: 2, title: "第二回 下", content: "", href: "text/ch2.xhtml", fragment: "part-b"),
            BookChapter(index: 2, title: "第二回 末", content: "", href: "text/ch2.xhtml", fragment: "part-c")
        ]

        let selected = ReaderTOCSelection.currentChapter(
            in: chapters,
            currentSpineIndex: 2,
            currentCharOffset: 80,
            anchorOffset: { chapter in
                switch chapter.fragment {
                case "part-b": return 50
                case "part-c": return 120
                default: return nil
                }
            }
        )

        #expect(selected?.title == "第二回 下")
    }

    @Test("EPUB TOC href normalization preserves fragments")
    func epubTOCHREFNormalizationPreservesFragments() {
        #expect(PublicationSession.normalizedTOCHREF("text/ch01.xhtml#sec-2") == "text/ch01.xhtml#sec-2")
        #expect(PublicationSession.normalizedTOCHREF("/OPS/text/ch01.xhtml#sec-2") == "OPS/text/ch01.xhtml#sec-2")
        #expect(PublicationSession.normalizedTOCHREF("https://example.com/OPS/text/ch01.xhtml#sec-2") == "OPS/text/ch01.xhtml#sec-2")
    }

    @Test("navigator owns live location and persists only through its store")
    func navigatorOwnsLiveLocation() async {
        let positionStore = InMemoryReadingPositionStore()
        let navigator = ReaderNavigator(
            initialState: ReaderPresentationState(
                location: .chapterStart(0),
                direction: .ltr,
                spreadMode: .singlePage,
                viewportSize: CGSize(width: 320, height: 480),
                appearance: ReaderAppearance(
                    theme: .sepia,
                    fontSize: 18,
                    lineHeightMultiple: 1.4,
                    lineSpacing: 2,
                    paragraphSpacing: 6,
                    letterSpacing: 0,
                    marginH: 24,
                    marginV: 28,
                    footerHeight: 20,
                    writingMode: .horizontal
                ),
                pagingStyle: .slide
            ),
            positionStore: positionStore,
            bookId: "navigator-test"
        )

        navigator.jump(
            to: CoreTextReadingPosition(spineIndex: 4, charOffset: 96),
            pageIndex: 12,
            totalPages: 120
        )
        await navigator.flush()

        #expect(navigator.state.location == ReaderLocation(
            CoreTextReadingPosition(spineIndex: 4, charOffset: 96),
            source: .jump,
            progression: ReaderLocation.Progression(pageIndex: 12, totalPages: 120, fraction: 12.0 / 119.0)
        ))
        #expect(await positionStore.load(for: "navigator-test") == CoreTextReadingPosition(spineIndex: 4, charOffset: 96))
    }

    @Test("session coordinator owns transition queue and page-turn effects")
    func sessionCoordinatorOwnsTransitionQueue() {
        let coordinator = makeSessionCoordinator(bookId: "coordinator-transition")

        let first = coordinator.send(.pageTurnRequested(target: .page(11), visible: .page(10)))
        #expect(first == [.requestPageTransition(.page(11))])
        #expect(coordinator.isPageTransitioning)

        let second = coordinator.send(.pageTurnRequested(target: .page(12), visible: .page(10)))
        #expect(second.isEmpty)

        let settled = coordinator.send(.pageTransitionSettled(visible: .page(11)))
        #expect(settled == [
            .warmUpNext(currentGlobalPage: 11),
            .requestPageTransition(.page(12))
        ])
        #expect(coordinator.isPageTransitioning)

        let finalSettle = coordinator.send(.pageTransitionSettled(visible: .page(12)))
        #expect(finalSettle == [.warmUpNext(currentGlobalPage: 12)])
        #expect(!coordinator.isPageTransitioning)

        #expect(coordinator.send(.warmUpNext(currentGlobalPage: 12)) == [
            .warmUpNext(currentGlobalPage: 12)
        ])
    }

    @Test("session coordinator routes location actions through navigator")
    func sessionCoordinatorRoutesLocationActions() async {
        let store = InMemoryReadingPositionStore()
        let coordinator = makeSessionCoordinator(bookId: "coordinator-location", positionStore: store)
        let position = CoreTextReadingPosition(spineIndex: 2, charOffset: 64)

        #expect(coordinator.send(.updateSpreadMode(.doublePage)).isEmpty)
        #expect(coordinator.state.spreadMode == .doublePage)

        let effects = coordinator.send(.jumpToPosition(
            position: position,
            pageIndex: 5,
            totalPages: 40,
            isEstimated: false
        ))
        #expect(effects == [.persistPosition(position)])

        await coordinator.navigator.flush()

        #expect(coordinator.state.location == ReaderLocation(
            position,
            source: .jump,
            progression: ReaderLocation.Progression(pageIndex: 5, totalPages: 40, fraction: 5.0 / 39.0)
        ))
        #expect(await store.load(for: "coordinator-location") == position)
    }

    private func makeSessionCoordinator(
        bookId: String,
        positionStore: InMemoryReadingPositionStore = InMemoryReadingPositionStore()
    ) -> ReaderSessionCoordinator {
        ReaderSessionCoordinator(navigator: ReaderNavigator(
            initialState: ReaderPresentationState(
                location: .chapterStart(0),
                direction: .ltr,
                spreadMode: .singlePage,
                viewportSize: CGSize(width: 320, height: 480),
                appearance: ReaderAppearance(
                    theme: .sepia,
                    fontSize: 18,
                    lineHeightMultiple: 1.4,
                    lineSpacing: 2,
                    paragraphSpacing: 6,
                    letterSpacing: 0,
                    marginH: 24,
                    marginV: 28,
                    footerHeight: 20,
                    writingMode: .horizontal
                ),
                pagingStyle: .slide
            ),
            positionStore: positionStore,
            bookId: bookId
        ))
    }

    private func fixedLayoutChapter(
        index: Int,
        spreadSide: FixedLayoutSpreadSide
    ) -> PublicationChapterDescriptor {
        PublicationChapterDescriptor(
            index: index,
            href: "page\(index).xhtml",
            title: "Page \(index)",
            mediaType: "application/xhtml+xml",
            spreadSide: spreadSide
        )
    }
}

private final class InMemoryReadingPositionStore: ReadingPositionStore, @unchecked Sendable {
    private var storage: [String: CoreTextReadingPosition] = [:]

    func save(_ position: CoreTextReadingPosition, for bookId: String) async {
        storage[bookId] = position
    }

    func load(for bookId: String) async -> CoreTextReadingPosition? {
        storage[bookId]
    }

    func loadSync(for bookId: String) -> CoreTextReadingPosition? {
        storage[bookId]
    }

    func flush(for bookId: String) async {
    }
}
