import SwiftUI
import UIKit

/// What "the reader's viewport" means: the whole window the reader is shown in, safe areas
/// included. That is the quantity `UIScreen.main.bounds` used to stand in for, the page and
/// scroll surfaces draw under the system bars, and the engines subtract the bars' insets
/// themselves — so it is the window, not the safe-area rectangle SwiftUI proposes to content.
enum ReaderViewportMetrics {
    /// `proxy.size` is the safe-area rectangle; adding the insets back gives the window, and the
    /// sum stays put when an inset comes and goes (the status bar hiding, the window-control
    /// pill of a windowed iPad).
    static func windowSize(containerSize: CGSize, safeAreaInsets: EdgeInsets) -> CGSize {
        CGSize(
            width: containerSize.width + safeAreaInsets.leading + safeAreaInsets.trailing,
            height: containerSize.height + safeAreaInsets.top + safeAreaInsets.bottom
        )
    }
}

extension View {
    /// Reports the reader's own window size every time it changes: opening in a window that is
    /// not the screen, a Split View or Stage Manager resize, a fold, a rotation.
    ///
    /// Attach it at the root of the reader, outside its `NavigationStack`: from inside, the
    /// first passes report the content area under the navigation bar (`{20, 63}`, then
    /// `{375, 689}` for a 375×815 window), never the window.
    ///
    /// This replaces a `GeometryReader` + `PreferenceKey` + `onPreferenceChange` chain, which was
    /// measured on an iPad window to deliver the first value (`{0, 0}`) and then nothing —
    /// neither the real size at open nor any later resize — which is why the reader kept laying
    /// out for the screen. The callback runs in the layout update, so it must stay an event
    /// handler: read no UIKit window geometry in it (see `ReaderView+Footer`).
    func reportsReaderViewport(_ action: @escaping (CGSize) -> Void) -> some View {
        onGeometryChange(for: CGSize.self) { proxy in
            ReaderViewportMetrics.windowSize(
                containerSize: proxy.size,
                safeAreaInsets: proxy.safeAreaInsets
            )
        } action: { size in
            action(size)
        }
    }

    /// Reports what the window keeps the reader clear of — its side safe areas, and on iOS 27.1
    /// what covers or folds the screen — every time it changes. Attached beside
    /// `reportsReaderViewport`, for the same reason: only there does the reader's frame,
    /// stretched over its safe area, cover the window.
    /// The side safe areas are the reader's window's own; the reporter keeps `window` pointed at
    /// that window (`readerWindowProbe`), for the reader's other uses of it too.
    /// `statusBarShownWhileReading` is 顯示狀態列: whether the page is read with the status bar
    /// up (`ReaderWindowObstructions.forReading`).
    func reportsReaderWindowObstructions(
        in window: ReaderWindowReference,
        statusBarShownWhileReading: Bool,
        _ action: @escaping (ReaderWindowObstructions) -> Void
    ) -> some View {
        modifier(ReaderWindowObstructionsReporter(
            window: window,
            statusBarShownWhileReading: statusBarShownWhileReading,
            action: action
        ))
    }
}

/// What the reader's text and bars stay clear of, in window coordinates.
///
/// The side safe area is drawn conservatively: a folded iPhone Duo reports 84pt down its whole
/// right side, though the camera housing it is for covers only the top 82pt of it (measured on
/// iOS 27.1, 2026-10-27). Where the system also reports that housing (iOS 27.1), anything
/// running past it — the text, the 頁腳 — has the full width, as a page of 微信讀書 does; only
/// what sits beside it, the 頁眉, keeps clear.
struct ReaderWindowObstructions: Equatable {
    var windowWidth: CGFloat = 0
    var windowHeight: CGFloat = 0
    var sideSafeArea: ReaderSideInsets = .zero
    /// What covers the screen: a camera housing. Empty before iOS 27.1.
    var occlusions: [CGRect] = []
    /// Where the screen folds: an open iPhone Duo. Empty before iOS 27.1.
    var folds: [CGRect] = []

    static let none = ReaderWindowObstructions()

    /// A fold running down the screen: an iPhone Duo open in landscape, or stood up like a book.
    var hasVerticalFold: Bool {
        folds.contains { $0.height > $0.width }
    }

    /// One report on its way to the page: `measured` as the page is laid out, and the report to
    /// keep as the one taken while reading. A report taken with the status bar as it stands
    /// while reading — hidden, or shown under 顯示狀態列 (`statusBarShownWhileReading`) — is the
    /// reading one; any other — the status bar the other way, or not known for that measurement
    /// (`nil`) — is laid out as the last reading one
    /// (`laidOutForReading(whileReading:statusBarShownWhileReading:)`).
    ///
    /// Under 顯示狀態列 the status bar stays up with the menu closed, so the page is laid out
    /// around it: the folded Duo's 84×174pt housing, the open Duo's 84pt side. The menu then
    /// moves nothing, and a report with the status bar hidden is one taken before it came up.
    ///
    /// The reader hides the status bar while reading and shows it with its menu. A folded
    /// iPhone Duo stands its status bar down the right side, under the camera, and reports the
    /// housing grown to take it in: 84×82pt hidden, 84×174pt shown (iOS 27.2 simulator,
    /// 2026-11-15). 174pt reaches the first lines of text, so every tap that opened or closed the
    /// menu took the text's 84pt right inset away or gave it back, and the whole chapter was laid
    /// out again behind a loading screen (221 pages read, 257 with the menu open). An open Duo
    /// with its fold running down the screen keeps nothing clear while reading and, with the
    /// status bar, an 84pt right side with an 84×124pt housing at its top (951×669pt, iOS 27.2
    /// simulator, 2026-12-15): the housing pushed the chapter body down to 124pt, and the text
    /// moved down and back up with every menu toggle (FB-328). The page is laid out for
    /// reading; the status bar shown over it with the menu is part of the menu.
    ///
    /// Fallback, disclosed: with no report taken while reading for this window — a book opened
    /// from the shelf, whose first report still has the shelf's status bar, or a window resized
    /// with the menu open — these stand as measured, and the page is laid out once more when the
    /// status bar hides. Delete this once the system reports the status bar apart from the
    /// housing it stands beside.
    static func forReading(
        _ measured: ReaderWindowObstructions,
        statusBarHidden: Bool?,
        statusBarShownWhileReading: Bool = false,
        whileReading: ReaderWindowObstructions?
    ) -> (laidOut: ReaderWindowObstructions, whileReading: ReaderWindowObstructions?) {
        if let statusBarHidden, statusBarHidden != statusBarShownWhileReading {
            if measured.occlusions.isEmpty, let whileReading, whileReading.hasCornerHousing,
               measured.withOcclusions(whileReading: whileReading).occlusions == whileReading.occlusions {
                // Fallback, disclosed: a report with no occlusions at all, for the window and
                // the side safe areas a housing was just read beside, is one the system has not
                // filled in yet. A folded iPhone Duo coming back to the foreground reported its
                // 84pt side with nothing in it, and the housing in the next report (iOS 27.2
                // simulator, 2026-11-22). Standing as measured, it has no housing to free the
                // text from that side, and the text keeps 84pt clear on its right for as long as
                // no later report arrives. The side safe area is there for the housing, so one
                // cannot go without the other. Delete this once the system hands over a
                // window's occlusions together with its safe areas. Only a housing a side safe
                // area is there for: an open Duo's status bar housing, kept in a report whose
                // window had already let go of the side it stands down, is no reason to keep it.
                return (measured.withOcclusions(whileReading: whileReading), whileReading)
            }
            return (measured, measured)
        }
        return (
            measured.laidOutForReading(
                whileReading: whileReading,
                statusBarShownWhileReading: statusBarShownWhileReading
            ),
            whileReading
        )
    }

    /// A report taken with the status bar the other way than while reading — up with the menu,
    /// or, under 顯示狀態列 (`statusBarShownWhileReading`), hidden — laid out as `whileReading`
    /// was: its side safe areas and occlusions in place of these, when both were measured for
    /// the same window.
    ///
    /// The status bar only adds to what the window keeps clear: the side it stands down, the
    /// housing it stands under. So the same window is the same size and, with the status bar
    /// up, keeps at least as much clear on each side as with it hidden. A side that breaks this
    /// is another window of that size — the device turned half way round, its housing on the
    /// other side — and these stand as measured.
    func laidOutForReading(
        whileReading: ReaderWindowObstructions?,
        statusBarShownWhileReading: Bool = false
    ) -> ReaderWindowObstructions {
        guard let whileReading,
              whileReading.windowWidth == windowWidth,
              whileReading.windowHeight == windowHeight
        else { return self }
        let (shown, hidden) = statusBarShownWhileReading
            ? (whileReading, self)
            : (self, whileReading)
        guard shown.sideSafeArea.left >= hidden.sideSafeArea.left,
              shown.sideSafeArea.right >= hidden.sideSafeArea.right
        else { return self }
        var laidOut = self
        laidOut.sideSafeArea = whileReading.sideSafeArea
        laidOut.occlusions = whileReading.occlusions
        return laidOut
    }

    /// These, with the occlusions of `whileReading` in place of their own, when both were
    /// measured for the same window with the status bar hidden: the same size and the same side
    /// safe areas.
    func withOcclusions(whileReading: ReaderWindowObstructions?) -> ReaderWindowObstructions {
        guard let whileReading,
              whileReading.windowWidth == windowWidth,
              whileReading.windowHeight == windowHeight,
              whileReading.sideSafeArea == sideSafeArea
        else { return self }
        var laidOut = self
        laidOut.occlusions = whileReading.occlusions
        return laidOut
    }

    /// The side insets for something spanning `band` (window y) across the window.
    func sideInsets(across band: ClosedRange<CGFloat>) -> ReaderSideInsets {
        ReaderSideInsets(
            left: inset(sideSafeArea.left, onLeft: true, across: band),
            right: inset(sideSafeArea.right, onLeft: false, across: band)
        )
    }

    /// The side insets for every page of a two-page spread, pages `pageWidth` wide with `gutter`
    /// between them. Every page is laid out alike, so each side clears both what the window
    /// keeps clear there and the fold: the left page ends short of it, the right page starts
    /// past it.
    func spreadPageInsets(
        across band: ClosedRange<CGFloat>,
        pageWidth: CGFloat,
        gutter: CGFloat
    ) -> ReaderSideInsets {
        var insets = sideInsets(across: band)
        for fold in folds where fold.height > fold.width {
            insets.right = max(insets.right, pageWidth - fold.minX)
            insets.left = max(insets.left, fold.maxX - (pageWidth + gutter))
        }
        return insets
    }

    /// A corner housing can be cleared above or below the body. Reserving its side
    /// across every line otherwise narrows the entire chapter (FB-271, FB-275).
    func bodyInsets(top: CGFloat, bottom: CGFloat) -> (top: CGFloat, bottom: CGFloat) {
        var result = (top: top, bottom: bottom)
        for rect in occlusions {
            let onLeft = rect.midX < windowWidth / 2
            let side = onLeft ? sideSafeArea.left : sideSafeArea.right
            guard isCornerHousing(rect, side: side, onLeft: onLeft),
                  rect.height < windowHeight / 2 else { continue }
            if rect.minY <= 0.5 {
                result.top = max(result.top, rect.maxY)
            } else {
                result.bottom = max(result.bottom, windowHeight - rect.minY)
            }
        }
        return result
    }

    /// A housing in a corner that a side safe area is there for.
    var hasCornerHousing: Bool {
        occlusions.contains { rect in
            let onLeft = rect.midX < windowWidth / 2
            return isCornerHousing(rect, side: onLeft ? sideSafeArea.left : sideSafeArea.right, onLeft: onLeft)
        }
    }

    private func isCornerHousing(_ rect: CGRect, side: CGFloat, onLeft: Bool) -> Bool {
        guard side > 0 else { return false }
        let tolerance: CGFloat = 0.5
        let fillsInset = onLeft
            ? rect.minX <= tolerance && abs(rect.maxX - side) <= tolerance
            : rect.maxX >= windowWidth - tolerance && abs(rect.minX - (windowWidth - side)) <= tolerance
        return fillsInset && (rect.minY <= tolerance || rect.maxY >= windowHeight - tolerance)
    }

    /// One side's safe area, or none where it is only there for a housing that ends short of
    /// `band`. A side with no housing reported keeps its inset as it is.
    ///
    /// A housing sits in a corner: flush with this side, flush with the top or the bottom, and
    /// exactly as wide as the inset, which is there for it — the folded iPhone Duo's is 84pt
    /// beside an 84pt inset, held upright or on its side, status bar shown or hidden (shown, it
    /// also runs twice as far down: `laidOutForReading`).
    ///
    /// An iPhone reports a 54pt band along the Dynamic Island's whole edge: across the top in
    /// portrait, where the sides have no inset, and down one side in landscape, narrower than
    /// its 62pt inset (iPhone 18 Pro Max, iOS 27.2). Neither is a housing, and a band down a
    /// whole side would keep its inset regardless, since every band meets it. Wider than the
    /// inset is no housing either: for one pass of a turn to landscape the window already has
    /// its landscape size and insets but still carries portrait's band, 440pt across the top
    /// left, which must not free the 頁腳 from the left inset.
    private func inset(_ safeArea: CGFloat, onLeft: Bool, across band: ClosedRange<CGFloat>) -> CGFloat {
        guard safeArea > 0 else { return 0 }
        let onThisSide = occlusions.filter { onLeft == ($0.midX < windowWidth / 2) }
        guard onThisSide.contains(where: { isCornerHousing($0, side: safeArea, onLeft: onLeft) }),
              !onThisSide.contains(where: { $0.minY < band.upperBound && $0.maxY > band.lowerBound })
        else { return safeArea }
        return 0
    }
}

private struct ReaderWindowObstructionsReporter: ViewModifier {
    let window: ReaderWindowReference
    let statusBarShownWhileReading: Bool
    let action: (ReaderWindowObstructions) -> Void
    @State private var held: HeldObstructions

    init(
        window: ReaderWindowReference,
        statusBarShownWhileReading: Bool,
        action: @escaping (ReaderWindowObstructions) -> Void
    ) {
        self.window = window
        self.statusBarShownWhileReading = statusBarShownWhileReading
        self.action = action
        // The first value only: SwiftUI keeps the first `held`, and later values reach it
        // through `onChange` in `body`.
        _held = State(initialValue: HeldObstructions(
            statusBarShownWhileReading: statusBarShownWhileReading
        ))
    }

    /// What SwiftUI last reported, kept while the reader's window is not known yet.
    @MainActor
    private final class HeldObstructions {
        /// 顯示狀態列 as the reports go out: read by the deferred reports too, which run
        /// after the update that captured the modifier.
        var statusBarShownWhileReading: Bool
        var latest: ReaderWindowObstructions?
        var awaitsWindow = false
        /// The window's side safe areas as the last report went out with them.
        var lastReportedSides: ReaderSideInsets?
        /// Whether the status bar was hidden as `latest` was measured, where that is known.
        var latestStatusBarHidden: Bool?
        /// The last report taken while reading (`ReaderWindowObstructions.forReading`) — what the
        /// page is laid out around — for each window size it was taken at. The size alone: the
        /// status bar adds to the side safe area it stands down (an open iPhone Duo's right side,
        /// 0pt reading, 84pt with the status bar), so a report taken with it up would never find
        /// the reading one under its own sides. Whether the two are the same window is
        /// `laidOutForReading`'s to decide.
        ///
        /// One for each, not the last one alone. Going to the background, the system lays the
        /// scene out at other sizes for its snapshots: a folded iPhone Duo's 466×678pt reader was
        /// reported at 951×669pt and back, and the report that came back first had no occlusions
        /// (iOS 27.2 simulator, 2026-11-22). With the 951pt report kept in place of the 466pt one,
        /// that empty report had nothing to be read against and stood as measured: the text's
        /// 84pt right inset, until the housing was reported again. A device has a handful of
        /// such windows.
        var whileReading: [WindowKey: ReaderWindowObstructions] = [:]

        init(statusBarShownWhileReading: Bool) {
            self.statusBarShownWhileReading = statusBarShownWhileReading
        }
    }

    /// The window size a reading report was taken at.
    private struct WindowKey: Hashable {
        let width: CGFloat
        let height: CGFloat

        init(_ obstructions: ReaderWindowObstructions) {
            width = obstructions.windowWidth
            height = obstructions.windowHeight
        }
    }

    func body(content: Content) -> some View {
        content
            .readerWindowProbe(window)
            // 顯示狀態列 switched with the menu open changes no measurement — the status bar
            // is up before and after — so the last report goes out again under the new rule.
            // The reports kept as reading ones were taken the other way, and are let go.
            .onChange(of: statusBarShownWhileReading) { _, shows in
                held.statusBarShownWhileReading = shows
                held.whileReading.removeAll()
                if let latest = held.latest { report(latest) }
            }
            // An overlay, not a background: a platform view in `.background` reorders
            // VoiceOver (`readerWindowProbe`).
            .overlay {
                ReaderWindowSafeAreaWatcher { reportAgainWithWindowSides() }
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .background {
                // Measured over the whole window, not over the reader, which is the safe-area
                // rectangle: SwiftUI hands a view only the reserved regions that reach its own
                // frame, and those are exactly what the safe area keeps the reader clear of. The
                // reader got none on iOS 27.2 — neither an iPhone's 54pt band across the top
                // nor the folded iPhone Duo's housing beside its 84pt inset — while this
                // rectangle gets the window's own (both simulators, 2026-11-07). It is the
                // window's, so its space is the window's too.
                Color.clear
                    .onGeometryChange(for: ReaderWindowObstructions.self) { proxy in
                        var obstructions = ReaderWindowObstructions(
                            windowWidth: proxy.size.width,
                            windowHeight: proxy.size.height
                        )
                        if #available(iOS 27.1, *) {
                            obstructions.occlusions = proxy
                                .reservedRegions(kind: .occlusion, layoutDirectionBehavior: .fixed)
                                .map(\.frame)
                            // Inactive too: the fold is there whether or not the device is bent at it.
                            obstructions.folds = proxy
                                .reservedRegions(kind: .division, options: .includeInactive, layoutDirectionBehavior: .fixed)
                                .map(\.frame)
                        }
                        return obstructions
                    } action: { obstructions in
                        report(obstructions)
                    }
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }

    /// Reports `obstructions` with the window's own side safe areas. A reader laid out in its
    /// window before the probe beside it has joined it — the first layout of one pushed inside a
    /// tab — waits for the probe: the side safe areas come from the window alone, never from
    /// SwiftUI, whose include the container's (the test host had 168pt on the right, its
    /// window's 84pt and its container's 84pt). The probe joins from inside a
    /// SwiftUI update, where the reader's state must not change, so the report goes out on the
    /// main actor once that update is over, with whatever SwiftUI reported last.
    private func report(_ obstructions: ReaderWindowObstructions) {
        held.latest = obstructions
        if let readerWindow = window.window {
            let statusBarHidden = readerWindow.windowScene?.statusBarManager?.isStatusBarHidden ?? true
            held.latestStatusBarHidden = statusBarHidden
            action(Self.forReading(
                Self.withSides(of: readerWindow, obstructions),
                statusBarHidden: statusBarHidden,
                held: held
            ))
            return
        }
        held.latestStatusBarHidden = nil
        guard !held.awaitsWindow else { return }
        held.awaitsWindow = true
        let held = held
        let action = action
        window.withWindow { readerWindow in
            Task { @MainActor in
                held.awaitsWindow = false
                guard let latest = held.latest else { return }
                action(Self.forReading(
                    Self.withSides(of: readerWindow, latest),
                    statusBarHidden: nil,
                    held: held
                ))
            }
        }
    }

    /// The last report again, now that the window's safe area has moved. The safe area and
    /// SwiftUI's reserved regions are not updated together: opening a book on an open iPhone Duo
    /// in landscape, the report taken as the status bar hid had the status bar's housing gone but
    /// 84pt still kept clear on the right, and nothing SwiftUI measures moved when that went, so
    /// the text stayed 84pt narrower until the menu was opened (iOS 27.2 simulator, 2026-12-15).
    /// Called from UIKit's layout, so the report goes out on the main actor once it is over.
    ///
    /// Only while SwiftUI's last report still stands for the status bar as it is. The other way
    /// round — the safe area moving first, the menu opening or closing — SwiftUI's report of the
    /// housing follows, and the last one still has the housing as it was: closing the menu, it
    /// paired the status bar's housing with a right side that no longer kept clear for it, and
    /// laid the body out 124pt down for one report (iOS 27.2 simulator, 2026-12-15).
    private func reportAgainWithWindowSides() {
        let held = held
        let window = window
        let action = action
        Task { @MainActor in
            guard let latest = held.latest, let readerWindow = window.window else { return }
            let statusBarHidden = readerWindow.windowScene?.statusBarManager?.isStatusBarHidden ?? true
            guard held.latestStatusBarHidden == statusBarHidden else { return }
            let measured = Self.withSides(of: readerWindow, latest)
            guard measured.sideSafeArea != held.lastReportedSides else { return }
            action(Self.forReading(measured, statusBarHidden: statusBarHidden, held: held))
        }
    }

    /// The window's own side safe areas, in place of the ones SwiftUI hands the reader, which
    /// include whatever the reader's container reserves. A tab keeps reserving its tab bar's side
    /// after the reader has hidden it: on an open iPhone Duo held in landscape the root tab bar
    /// stands down the right side, and with it hidden the tab still reported 84pt there where
    /// the window reported none, so both pages of a spread kept 84pt clear on their right — the
    /// page by the fold as much as the page by the edge (iOS 27.1 simulator, 2026-10-27;
    /// `isTabBarHidden` was true, and a forced layout kept the 84pt). The reader covers its
    /// window, so the window's are the safe areas there are.
    ///
    /// Asked in the handler, never in the measuring closure: a SwiftUI update must not consult
    /// UIKit's window geometry (`ReaderView.effectiveReaderSafeTop`). Through a rotation, every
    /// report found the window's insets already matching its new size (iOS 27.2, iPhone 18 Pro
    /// Max and iPhone Duo, 2026-11-07); the status bar hiding can move them after the report
    /// (`reportAgainWithWindowSides`).
    private static func withSides(
        of readerWindow: UIWindow,
        _ obstructions: ReaderWindowObstructions
    ) -> ReaderWindowObstructions {
        let insets = readerWindow.safeAreaInsets
        var obstructions = obstructions
        obstructions.sideSafeArea = ReaderSideInsets(left: insets.left, right: insets.right)
        return obstructions
    }

    /// `measured` as the page is laid out, through `ReaderWindowObstructions.forReading`, with
    /// the report kept for the next one.
    ///
    /// `statusBarHidden` is the window scene's, asked in the handler for the reason `withSides`
    /// gives, and only for a report just measured: one the deferred path hands on later was
    /// measured before the flag may have moved, so it passes `nil`. A scene without a status
    /// bar manager has no status bar to show.
    private static func forReading(
        _ measured: ReaderWindowObstructions,
        statusBarHidden: Bool?,
        held: HeldObstructions
    ) -> ReaderWindowObstructions {
        let step = ReaderWindowObstructions.forReading(
            measured,
            statusBarHidden: statusBarHidden,
            statusBarShownWhileReading: held.statusBarShownWhileReading,
            whileReading: held.whileReading[WindowKey(measured)]
        )
        if let reading = step.whileReading {
            held.whileReading[WindowKey(reading)] = reading
        }
        held.lastReportedSides = measured.sideSafeArea
        // What the text's side margins are decided from. A folded iPhone Duo's right margin
        // moves by 84pt with these, and only this line says which report moved it.
        AppLogger.render(
            "⟐ readerObstructions window=\(Int(measured.windowWidth))x\(Int(measured.windowHeight)) "
                + "sides=\(measured.sideSafeArea.left)/\(measured.sideSafeArea.right) "
                + "laidOutSides=\(step.laidOut.sideSafeArea.left)/\(step.laidOut.sideSafeArea.right) "
                + "statusBarHidden=\(statusBarHidden.map(String.init) ?? "unknown") "
                + "shownWhileReading=\(held.statusBarShownWhileReading) "
                + "measured=\(measured.occlusions) laidOut=\(step.laidOut.occlusions) "
                + "reading=\(step.whileReading.map { "\($0.occlusions)" } ?? "none")"
        )
        return step.laidOut
    }
}

/// Calls `onChange` whenever the safe area of the window it is in moves.
///
/// A view inside the reader is told only of the safe area SwiftUI hands it, which is not the
/// window's: on a folded iPhone Duo on its side, one laid over the whole window had 0pt on the
/// left where the window kept 84pt clear for its camera (iOS 27.2 simulator, 2026-12-15). So
/// the view watched is one of the window's own, behind everything, covering it: its safe area
/// is the window's, and UIKit tells it when that moves.
private struct ReaderWindowSafeAreaWatcher: UIViewRepresentable {
    let onChange: () -> Void

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.sentinel.onChange = onChange
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        uiView.sentinel.onChange = onChange
    }

    static func dismantleUIView(_ uiView: AnchorView, coordinator: ()) {
        uiView.sentinel.removeFromSuperview()
    }

    /// Lives in the reader and puts the sentinel in whichever window the reader is in.
    final class AnchorView: UIView {
        let sentinel = SentinelView()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window else {
                sentinel.removeFromSuperview()
                return
            }
            guard sentinel.superview !== window else { return }
            sentinel.frame = window.bounds
            sentinel.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            window.insertSubview(sentinel, at: 0)
        }
    }

    final class SentinelView: UIView {
        var onChange: (() -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            accessibilityElementsHidden = true
            backgroundColor = .clear
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            onChange?()
        }
    }
}
