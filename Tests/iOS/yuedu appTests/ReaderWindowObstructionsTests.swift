import SwiftUI
import Testing
import UIKit
@testable import yuedu_app

/// What the reader's text and bars keep clear of. A folded iPhone Duo reports an 84pt safe area
/// down its whole right side for a camera housing that covers only the top 82pt of it; the text
/// below runs the full width, as a page of 微信讀書 does, and only the 頁眉 beside the camera
/// keeps clear (maintainer's choice, 2026-10-27).
@Suite("Reader window obstructions", .serialized)
struct ReaderWindowObstructionsTests {

    /// Measured on the iPhone Duo simulator, iOS 27.1, folded, status bar hidden.
    private static let foldedDuo = ReaderWindowObstructions(
        windowWidth: 466,
        windowHeight: 678,
        sideSafeArea: ReaderSideInsets(left: 0, right: 84),
        occlusions: [
            CGRect(x: 382, y: 0, width: 84, height: 82),
            CGRect(x: 399.67, y: 29.33, width: 37, height: 37),
        ]
    )

    @Test func chapterBodyStartsBelowTheCornerInsteadOfReservingItsWholeSide() {
        for (width, height, housingHeight) in [(466, 678, 82), (951, 669, 124)] {
            let window = ReaderWindowObstructions(windowWidth: CGFloat(width), windowHeight: CGFloat(height),
                sideSafeArea: .init(left: 0, right: 84),
                occlusions: [CGRect(x: width - 84, y: 0, width: 84, height: housingHeight)])
            let body = window.bodyInsets(top: 64, bottom: 20)
            #expect(body.top == CGFloat(housingHeight))
            #expect(window.sideInsets(across: body.top...(CGFloat(height) - body.bottom)) == .zero)
            #expect(window.sideInsets(across: 20...60).right == 84)
        }
    }

    @Test func foldedDuoTextRunsFullWidthBelowTheCameraHousing() {
        #expect(Self.foldedDuo.sideInsets(across: 96...640) == .zero)
    }

    @Test func foldedDuoHeaderBesideTheCameraKeepsClear() {
        #expect(Self.foldedDuo.sideInsets(across: 66...84) == ReaderSideInsets(left: 0, right: 84))
    }

    /// Text that runs up to the top of the screen — scroll mode with the 頁眉 off — passes
    /// under the housing, so it keeps the whole safe area.
    @Test func foldedDuoTextReachingTheHousingKeepsClear() {
        #expect(Self.foldedDuo.sideInsets(across: 0...640) == ReaderSideInsets(left: 0, right: 84))
    }

    @Test func foldedDuoFooterRunsFullWidth() {
        #expect(Self.foldedDuo.sideInsets(across: 630...648) == .zero)
    }

    /// The folded Duo with the reader's menu open: the status bar stands under the camera and
    /// the housing is reported twice as tall. Measured on the iPhone Duo simulator, iOS 27.2.
    private static let foldedDuoWithStatusBar: ReaderWindowObstructions = {
        var shown = foldedDuo
        shown.occlusions = [
            CGRect(x: 382, y: 0, width: 84, height: 174),
            CGRect(x: 399.67, y: 29.33, width: 37, height: 37),
        ]
        return shown
    }()

    /// As measured, the grown housing reaches the text — which is why opening the menu used to
    /// lay the chapter out again 84pt narrower.
    @Test func foldedDuoStatusBarReachesTheText() {
        #expect(Self.foldedDuoWithStatusBar.sideInsets(across: 96...640) == ReaderSideInsets(left: 0, right: 84))
    }

    /// Laid out for reading, the menu's status bar leaves the text where it was.
    @Test func foldedDuoTextKeepsItsWidthWithTheMenuOpen() {
        let laidOut = Self.foldedDuoWithStatusBar.withOcclusions(whileReading: Self.foldedDuo)
        #expect(laidOut == Self.foldedDuo)
        #expect(laidOut.sideInsets(across: 96...640) == .zero)
    }

    /// A report taken while reading in another window — before a rotation, before a resize —
    /// says nothing about this one, so the measured occlusions stand.
    @Test func readingOcclusionsOfAnotherWindowAreNotUsed() {
        var otherSize = Self.foldedDuo
        otherSize.windowHeight = 466
        #expect(Self.foldedDuoWithStatusBar.withOcclusions(whileReading: otherSize) == Self.foldedDuoWithStatusBar)

        var otherSides = Self.foldedDuo
        otherSides.sideSafeArea = ReaderSideInsets(left: 84, right: 0)
        #expect(Self.foldedDuoWithStatusBar.withOcclusions(whileReading: otherSides) == Self.foldedDuoWithStatusBar)

        #expect(Self.foldedDuoWithStatusBar.withOcclusions(whileReading: nil) == Self.foldedDuoWithStatusBar)
    }

    /// The reports of opening a book from the shelf and opening and closing the menu twice, as
    /// the reporter hands them on (iPhone Duo simulator, iOS 27.2): the page is laid out wide
    /// throughout once a report has been taken while reading.
    @Test func menuOpenedAndClosedKeepsThePageWide() {
        let reports: [(ReaderWindowObstructions, Bool?)] = [
            (Self.foldedDuoWithStatusBar, false), // the shelf's status bar, still up
            (Self.foldedDuo, true),               // reading
            (Self.foldedDuoWithStatusBar, false), // menu
            (Self.foldedDuo, true),
            (Self.foldedDuoWithStatusBar, false), // menu
            (Self.foldedDuo, true),
        ]
        var whileReading: ReaderWindowObstructions?
        var laidOut: [ReaderWindowObstructions] = []
        for (measured, statusBarHidden) in reports {
            let step = ReaderWindowObstructions.forReading(
                measured,
                statusBarHidden: statusBarHidden,
                whileReading: whileReading
            )
            whileReading = step.whileReading
            laidOut.append(step.laidOut)
        }
        // Before anything was measured while reading, the first stands as measured.
        #expect(laidOut[0] == Self.foldedDuoWithStatusBar)
        #expect(laidOut.dropFirst().allSatisfy { $0 == Self.foldedDuo })
    }

    /// Coming back to the foreground, the folded iPhone Duo reports its 84pt side with no
    /// occlusion in it, and the housing in the report after (simulator, iOS 27.2, 2026-11-22).
    /// The empty one is not laid out: it made the chapter narrow, then wide again.
    @Test func anEmptyReportBesideTheSameSidesKeepsTheReadingOcclusions() {
        var empty = Self.foldedDuo
        empty.occlusions = []
        let step = ReaderWindowObstructions.forReading(empty, statusBarHidden: true, whileReading: Self.foldedDuo)
        #expect(step.laidOut == Self.foldedDuo)
        #expect(step.whileReading == Self.foldedDuo)
        #expect(step.laidOut.sideInsets(across: 96...640) == .zero)

        // Another window, or other sides: the housing may be gone with them, so it stands.
        var otherSides = empty
        otherSides.sideSafeArea = .zero
        let moved = ReaderWindowObstructions.forReading(otherSides, statusBarHidden: true, whileReading: Self.foldedDuo)
        #expect(moved.laidOut == otherSides)
        #expect(moved.whileReading == otherSides)

        // Nothing read yet: it stands.
        let first = ReaderWindowObstructions.forReading(empty, statusBarHidden: true, whileReading: nil)
        #expect(first.laidOut == empty)
    }

    /// A report handed on later, by the reporter's deferred path, was measured before the status
    /// bar may have moved: it is laid out like a status-bar report and never kept as the reading one.
    @Test func aReportOfUnknownStatusBarIsNotKeptAsReading() {
        let step = ReaderWindowObstructions.forReading(
            Self.foldedDuoWithStatusBar,
            statusBarHidden: nil,
            whileReading: Self.foldedDuo
        )
        #expect(step.laidOut == Self.foldedDuo)
        #expect(step.whileReading == Self.foldedDuo)

        let first = ReaderWindowObstructions.forReading(
            Self.foldedDuoWithStatusBar,
            statusBarHidden: nil,
            whileReading: nil
        )
        #expect(first.laidOut == Self.foldedDuoWithStatusBar)
        #expect(first.whileReading == nil)
    }

    /// An open iPhone Duo held with its fold running down the screen: while reading it keeps
    /// nothing clear; with the menu's status bar, the window grows an 84pt right safe area and a
    /// 84×124pt housing in its top right corner (iPhone Duo simulator, iOS 27.2, 2026-12-15).
    private static let openDuoLandscape = ReaderWindowObstructions(
        windowWidth: 951,
        windowHeight: 669,
        folds: [CGRect(x: 475.5, y: 0, width: 0, height: 669)]
    )

    private static let openDuoLandscapeWithStatusBar: ReaderWindowObstructions = {
        var shown = openDuoLandscape
        shown.sideSafeArea = ReaderSideInsets(left: 0, right: 84)
        shown.occlusions = [CGRect(x: 867, y: 0, width: 84, height: 124)]
        return shown
    }()

    /// As measured, the status bar's corner pushes the chapter body down to 124pt: every menu
    /// toggle moved the page's text down and back up (FB-328).
    @Test func openDuoStatusBarPushesTheBodyDown() {
        #expect(Self.openDuoLandscapeWithStatusBar.bodyInsets(top: 64, bottom: 20).top == 124)
        #expect(Self.openDuoLandscape.bodyInsets(top: 64, bottom: 20).top == 64)
    }

    /// The status bar adds the side safe area it stands in. Laid out for reading, the page keeps
    /// the reading report's sides and occlusions, so opening and closing the menu moves nothing.
    @Test func openDuoMenuOpenedAndClosedKeepsThePageStill() {
        let reports: [(ReaderWindowObstructions, Bool?)] = [
            (Self.openDuoLandscapeWithStatusBar, false), // the shelf's status bar, still up
            (Self.openDuoLandscape, true),               // reading
            (Self.openDuoLandscapeWithStatusBar, false), // menu
            (Self.openDuoLandscape, true),
            (Self.openDuoLandscapeWithStatusBar, nil),   // menu, handed on by the deferred path
            (Self.openDuoLandscape, true),
        ]
        var whileReading: ReaderWindowObstructions?
        var laidOut: [ReaderWindowObstructions] = []
        for (measured, statusBarHidden) in reports {
            let step = ReaderWindowObstructions.forReading(
                measured,
                statusBarHidden: statusBarHidden,
                whileReading: whileReading
            )
            whileReading = step.whileReading
            laidOut.append(step.laidOut)
        }
        #expect(laidOut[0] == Self.openDuoLandscapeWithStatusBar)
        #expect(laidOut.dropFirst().allSatisfy { $0 == Self.openDuoLandscape })
        #expect(whileReading == Self.openDuoLandscape)
    }

    /// 顯示狀態列 keeps the status bar up while reading, so the page is laid out around it, and
    /// the menu moves nothing: every report after the first has the status bar shown.
    @Test func statusBarShownWhileReadingLaysThePageOutAroundIt() {
        let reports: [(ReaderWindowObstructions, Bool?)] = [
            (Self.foldedDuo, true),               // before the status bar came up
            (Self.foldedDuoWithStatusBar, false), // reading
            (Self.foldedDuoWithStatusBar, false), // menu
            (Self.foldedDuoWithStatusBar, nil),   // handed on by the deferred path
            (Self.foldedDuoWithStatusBar, false),
        ]
        var whileReading: ReaderWindowObstructions?
        var laidOut: [ReaderWindowObstructions] = []
        for (measured, statusBarHidden) in reports {
            let step = ReaderWindowObstructions.forReading(
                measured,
                statusBarHidden: statusBarHidden,
                statusBarShownWhileReading: true,
                whileReading: whileReading
            )
            whileReading = step.whileReading
            laidOut.append(step.laidOut)
        }
        #expect(laidOut[0] == Self.foldedDuo)
        #expect(laidOut.dropFirst().allSatisfy { $0 == Self.foldedDuoWithStatusBar })
        #expect(whileReading == Self.foldedDuoWithStatusBar)
    }

    /// 顯示狀態列 turned on while a reading report from before is kept: the status bar's report
    /// is now the reading one, not one to lay out as the page was without it — that put the
    /// text under the status bar.
    @Test func turningOnStatusBarWhileReadingLaysOutTheShownReport() {
        let step = ReaderWindowObstructions.forReading(
            Self.foldedDuoWithStatusBar,
            statusBarHidden: false,
            statusBarShownWhileReading: true,
            whileReading: Self.foldedDuo
        )
        #expect(step.laidOut == Self.foldedDuoWithStatusBar)
        #expect(step.whileReading == Self.foldedDuoWithStatusBar)
        #expect(step.laidOut.bodyInsets(top: 64, bottom: 20).top == 174)
    }

    /// Under 顯示狀態列, a report with the status bar hidden is laid out as the reading one, the
    /// same way a menu report is without it.
    @Test func hiddenReportUnderStatusBarShownWhileReadingKeepsTheReadingLayout() {
        let step = ReaderWindowObstructions.forReading(
            Self.foldedDuo,
            statusBarHidden: true,
            statusBarShownWhileReading: true,
            whileReading: Self.foldedDuoWithStatusBar
        )
        #expect(step.laidOut == Self.foldedDuoWithStatusBar)
        #expect(step.whileReading == Self.foldedDuoWithStatusBar)
    }

    /// An open iPhone Duo on its side under 顯示狀態列: the reading report has the status bar's
    /// 84pt side and its corner, and one taken with the status bar hidden — the full-screen
    /// picture viewer hides it — keeps less clear on that side. It is the same window, laid out
    /// as the reading one, so the page behind the viewer stays still.
    @Test func openDuoStatusBarShownWhileReadingKeepsThePageStill() {
        let reports: [(ReaderWindowObstructions, Bool?)] = [
            (Self.openDuoLandscapeWithStatusBar, false), // reading
            (Self.openDuoLandscape, true),               // status bar hidden over the page
            (Self.openDuoLandscapeWithStatusBar, false),
            (Self.openDuoLandscape, nil),                // handed on by the deferred path
        ]
        var whileReading: ReaderWindowObstructions?
        var laidOut: [ReaderWindowObstructions] = []
        for (measured, statusBarHidden) in reports {
            let step = ReaderWindowObstructions.forReading(
                measured,
                statusBarHidden: statusBarHidden,
                statusBarShownWhileReading: true,
                whileReading: whileReading
            )
            whileReading = step.whileReading
            laidOut.append(step.laidOut)
        }
        #expect(laidOut.allSatisfy { $0 == Self.openDuoLandscapeWithStatusBar })
        #expect(whileReading == Self.openDuoLandscapeWithStatusBar)
    }

    /// Under 顯示狀態列 a hidden-status-bar report that keeps more clear on a side than the
    /// reading one is another window of the same size, and stands as measured.
    @Test func hiddenReportWithMoreOnASideIsAnotherWindowUnderStatusBarShownWhileReading() {
        var turned = Self.openDuoLandscape
        turned.sideSafeArea = ReaderSideInsets(left: 84, right: 0)
        let step = ReaderWindowObstructions.forReading(
            turned,
            statusBarHidden: true,
            statusBarShownWhileReading: true,
            whileReading: Self.openDuoLandscapeWithStatusBar
        )
        #expect(step.laidOut == turned)
    }

    /// The status bar only adds to what the window keeps clear. A status-bar report that keeps
    /// less clear on a side than the reading one did is another window of the same size — the
    /// device turned half way round — and stands as measured.
    @Test func statusBarReportWithLessOnASideIsAnotherWindow() {
        var turned = Self.foldedDuoWithStatusBar
        turned.sideSafeArea = ReaderSideInsets(left: 84, right: 0)
        let step = ReaderWindowObstructions.forReading(turned, statusBarHidden: false, whileReading: Self.foldedDuo)
        #expect(step.laidOut == turned)
        #expect(step.whileReading == Self.foldedDuo)
    }

    /// The window can let go of the status bar's side before SwiftUI lets go of its housing. A
    /// report taken in between keeps the housing with no side safe area for it; the empty report
    /// after is the real one, not one the system has yet to fill in.
    @Test func housingWithoutItsSideIsNotKeptForAnEmptyReport() {
        var inBetween = Self.openDuoLandscapeWithStatusBar
        inBetween.sideSafeArea = .zero
        #expect(!inBetween.hasCornerHousing)
        #expect(Self.foldedDuo.hasCornerHousing)
        let step = ReaderWindowObstructions.forReading(
            Self.openDuoLandscape,
            statusBarHidden: true,
            whileReading: inBetween
        )
        #expect(step.laidOut == Self.openDuoLandscape)
        #expect(step.whileReading == Self.openDuoLandscape)
    }

    /// Opening a book on an open Duo: the report taken as the status bar hid still had the
    /// window's 84pt side; the window let go of it after, and the reporter reported again.
    @Test func openDuoWindowCatchingUpLaysThePageOutWide() {
        var staleSides = Self.openDuoLandscape
        staleSides.sideSafeArea = ReaderSideInsets(left: 0, right: 84)
        let reports: [(ReaderWindowObstructions, Bool?)] = [
            (Self.openDuoLandscapeWithStatusBar, nil), // deferred, the shelf's status bar
            (staleSides, true),                         // the housing gone, the side not yet
            (Self.openDuoLandscape, true),              // the window caught up
            (Self.openDuoLandscapeWithStatusBar, false), // menu
            (Self.openDuoLandscape, true),
        ]
        var whileReading: ReaderWindowObstructions?
        var laidOut: [ReaderWindowObstructions] = []
        for (measured, statusBarHidden) in reports {
            let step = ReaderWindowObstructions.forReading(
                measured,
                statusBarHidden: statusBarHidden,
                whileReading: whileReading
            )
            whileReading = step.whileReading
            laidOut.append(step.laidOut)
        }
        #expect(laidOut.dropFirst(2).allSatisfy { $0 == Self.openDuoLandscape })
    }

    /// iPhone landscape: the Dynamic Island's side reports a band down its whole length,
    /// narrower than the inset, so it is no housing and nothing changes from the safe area.
    /// Measured on the iPhone 18 Pro Max simulator, iOS 27.2, status bar hidden.
    @Test func iPhoneLandscapeKeepsItsSafeArea() {
        let landscape = ReaderWindowObstructions(
            windowWidth: 956,
            windowHeight: 440,
            sideSafeArea: ReaderSideInsets(left: 62, right: 62),
            occlusions: [CGRect(x: 0, y: 0, width: 54, height: 440)]
        )
        #expect(landscape.sideInsets(across: 300...400) == ReaderSideInsets(left: 62, right: 62))
        #expect(landscape.sideInsets(across: 20...40) == ReaderSideInsets(left: 62, right: 62))
    }

    /// The first pass of an iPhone turning to landscape: the window has its landscape size and
    /// insets but still portrait's band across the top. A band that wide is no housing, so the
    /// 頁腳 keeps the left inset. Measured as above.
    @Test func iPhoneTurningToLandscapeKeepsItsSafeArea() {
        let turning = ReaderWindowObstructions(
            windowWidth: 956,
            windowHeight: 440,
            sideSafeArea: ReaderSideInsets(left: 62, right: 62),
            occlusions: [CGRect(x: 0, y: 0, width: 440, height: 54)]
        )
        #expect(turning.sideInsets(across: 400...420) == ReaderSideInsets(left: 62, right: 62))
    }

    /// The folded Duo turned over: the housing is in the bottom-left corner, and the text above
    /// it, clear of it, runs the full width.
    @Test func foldedDuoUpsideDownClearsTheBottomCorner() {
        let turned = ReaderWindowObstructions(
            windowWidth: 466,
            windowHeight: 678,
            sideSafeArea: ReaderSideInsets(left: 84, right: 0),
            occlusions: [CGRect(x: 0, y: 596, width: 84, height: 82)]
        )
        #expect(turned.sideInsets(across: 40...580) == .zero)
        #expect(turned.sideInsets(across: 600...640) == ReaderSideInsets(left: 84, right: 0))
    }

    /// Before iOS 27.1 nothing is reported but the safe area, which is kept as it is.
    @Test func withoutReportedRegionsTheSafeAreaStands() {
        var duo = Self.foldedDuo
        duo.occlusions = []
        #expect(duo.sideInsets(across: 96...640) == ReaderSideInsets(left: 0, right: 84))
    }

    @Test func spreadPagesClearTheFold() {
        let open = ReaderWindowObstructions(
            windowWidth: 900,
            windowHeight: 678,
            folds: [CGRect(x: 444, y: 0, width: 12, height: 678)]
        )
        #expect(open.hasVerticalFold)
        // Two 450pt pages meeting at a mid spine: the left page ends at the fold's left edge,
        // the right page starts at its right edge.
        let insets = open.spreadPageInsets(across: 96...640, pageWidth: 450, gutter: 0)
        #expect(insets == ReaderSideInsets(left: 6, right: 6))
    }

    @Test func spreadPagesKeepTheWindowsSafeAreaWhereItIsWider() {
        let open = ReaderWindowObstructions(
            windowWidth: 900,
            windowHeight: 678,
            sideSafeArea: ReaderSideInsets(left: 20, right: 0),
            folds: [CGRect(x: 448, y: 0, width: 4, height: 678)]
        )
        let insets = open.spreadPageInsets(across: 96...640, pageWidth: 450, gutter: 0)
        #expect(insets == ReaderSideInsets(left: 20, right: 2))
    }

    @Test func aFoldAcrossTheScreenIsNotASpine() {
        let laptop = ReaderWindowObstructions(
            windowWidth: 900,
            windowHeight: 678,
            folds: [CGRect(x: 0, y: 330, width: 900, height: 12)]
        )
        #expect(!laptop.hasVerticalFold)
        #expect(laptop.spreadPageInsets(across: 96...640, pageWidth: 450, gutter: 0) == .zero)
    }

    // MARK: The reporter

    /// Whatever the window itself reports through UIKit, the reporter must hand on in the same
    /// place. SwiftUI hands a view only the regions that reach its frame, and the reader's root
    /// is the safe-area rectangle, which none of them reach: measured there, an iPhone's band
    /// across the top and the folded iPhone Duo's housing both came back empty (iOS 27.2).
    @Test(.timeLimit(.minutes(1))) @MainActor
    func reporterHandsOnTheWindowsOwnRegions() async throws {
        let host = try ObstructionsHost()
        defer { host.tearDown() }
        let reported = await host.firstReport()
        host.layout()
        let latest = host.latest ?? reported

        #expect(latest.windowWidth == host.window.bounds.width)
        #expect(latest.windowHeight == host.window.bounds.height)
        let safeArea = host.window.safeAreaInsets
        #expect(latest.sideSafeArea == ReaderSideInsets(left: safeArea.left, right: safeArea.right))
        guard #available(iOS 27.1, *) else { return }
        let occlusions = host.window.reservedRegions(kind: .occlusion).map(\.frame)
        let folds = host.window.reservedRegions(kind: .division, options: .includeInactive).map(\.frame)
        #expect(Self.same(latest.occlusions, occlusions), "reported \(latest.occlusions), window \(occlusions)")
        #expect(Self.same(latest.folds, folds), "reported \(latest.folds), window \(folds)")
    }

    /// A reader pushed into a tab: the tab keeps its tab bar's side after the reader hides the
    /// bar (an open iPhone Duo in landscape, 84pt on the right). The container's inset stands
    /// in for it here; the reader still keeps clear of only what the window does.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func reporterKeepsToTheWindowNotItsContainer() async throws {
        let host = try ObstructionsHost(containerRightInset: 84)
        defer { host.tearDown() }
        let reported = await host.firstReport()
        host.layout()
        let latest = host.latest ?? reported

        let safeArea = host.window.safeAreaInsets
        #expect(host.hostedSafeArea.right == safeArea.right + 84, "the container's inset reaches the reader's view")
        #expect(latest.sideSafeArea == ReaderSideInsets(left: safeArea.left, right: safeArea.right))
    }

    private static func same(_ a: [CGRect], _ b: [CGRect]) -> Bool {
        guard a.count == b.count else { return false }
        return b.allSatisfy { rect in
            a.contains {
                abs($0.minX - rect.minX) < 0.5 && abs($0.minY - rect.minY) < 0.5
                    && abs($0.width - rect.width) < 0.5 && abs($0.height - rect.height) < 0.5
            }
        }
    }
}

/// A reader-shaped root in a real window of the test host's scene, with the modifiers
/// `ReaderView` carries. `containerRightInset` is what a container adds to the reader's safe
/// area on the right, as a tab does for its hidden tab bar.
@MainActor
private final class ObstructionsHost {
    let window: UIWindow
    private let controller: UIHostingController<AnyView>
    private let readerWindow: ReaderWindowReference
    private(set) var latest: ReaderWindowObstructions?
    private var waiter: ((ReaderWindowObstructions) -> Void)?

    var hostedSafeArea: UIEdgeInsets { controller.view.safeAreaInsets }

    init(containerRightInset: CGFloat = 0) throws {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first
        else { throw HostError.noScene }
        window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        let reference = ReaderWindowReference()
        readerWindow = reference
        var sink: ((ReaderWindowObstructions) -> Void)?
        controller = UIHostingController(rootView: AnyView(
            Color.clear.reportsReaderWindowObstructions(in: reference, statusBarShownWhileReading: false) { sink?($0) }
        ))
        controller.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: containerRightInset)
        sink = { [weak self] in self?.record($0) }
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
    }

    /// Awaits the callback itself; a view that never reports leaves the test to its time limit.
    func firstReport() async -> ReaderWindowObstructions {
        if let latest { return latest }
        return await withCheckedContinuation { continuation in
            waiter = { continuation.resume(returning: $0) }
        }
    }

    func layout() {
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
    }

    func tearDown() {
        window.isHidden = true
        window.rootViewController = nil
    }

    private func record(_ obstructions: ReaderWindowObstructions) {
        latest = obstructions
        if let waiter {
            self.waiter = nil
            waiter(obstructions)
        }
    }

    enum HostError: Error { case noScene }
}
