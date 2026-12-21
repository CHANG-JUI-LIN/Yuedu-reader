import Combine
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import yuedu_app

/// Feedback #112 (網路書源 html, 無動畫翻頁): back to 書架, tap the cover, turn the page — the
/// next page shows for a frame and the reader snaps back to the page the book opened on; now
/// and then it jumps back several pages instead. The opening position reaches the paged host
/// as its external target, and the target parks a pending navigation for the case it lands on
/// a 載入中 page. When it landed on a real page, nothing took that back, so the next chapter
/// to lay out — a neighbour preloading after the opening transition — replayed the opening
/// position over every turn made since.
@Suite("The opening position is placed once", .serialized)
@MainActor
struct ReaderOpeningTargetReplayTests {

    @Test("a chapter laid out after the reader turned leaves them on the page they turned to",
          arguments: [PageTurnStyle.none, .slide, .ripple])
    func chapterLandingAfterTurnKeepsTurnedPage(style: PageTurnStyle) async throws {
        let engine = BrowserLayoutPageEngine(
            resource: Self.openingTargetResource(chapterCount: 4),
            settings: EPUBTestFixtures.renderSettings(), mode: .browserAuto
        )
        await engine.start(renderSize: CGSize(width: 320, height: 480), bookId: UUID().uuidString)
        // Reopening: the saved chapter's text is cached, so it is laid out before the reader
        // shows and the opening position lands on a real page, not a 載入中 one.
        _ = await engine.preloadChapter(at: 2)
        let chapterStart = try #require(engine.pageIndex(for: .chapterStart(2)))
        let chapterEnd = try #require(engine.lastPageIndex(ofChapter: 2))
        try #require(chapterEnd - chapterStart >= 3)
        let opening = try #require(engine.readingPosition(forPage: chapterStart + 1))
        let turnedTo = try #require(engine.readingPosition(forPage: chapterStart + 2))
        engine.updateReadingPosition(opening)
        let openingPage = try #require(engine.pageIndex(for: opening))

        let state = OpeningHostState(target: opening, page: openingPage)
        let host = UIHostingController(rootView: OpeningPagedHost(state: state, engine: engine, style: style))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 480)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        func shownPosition() -> CoreTextReadingPosition? {
            (host.firstDescendant(UIPageViewController.self)?.viewControllers?.first
                as? CoreTextReadingPositionProviding)?.coreTextReadingPosition
        }
        // 滑動 swaps the page at once and pushes it in over 0.25 s; a chapter landing inside
        // that window waits for the stack, so the turn has to be over for the landing to be
        // the one this test means.
        // 水波紋 swaps the page at once too and draws the turn in a view of its own, above
        // the pages, until the ring has crossed them.
        func rippleView() -> ReaderRippleTurnView? {
            host.firstDescendant(UIPageViewController.self)?.view.subviews
                .compactMap { $0 as? ReaderRippleTurnView }.first
        }
        func turnIsOver() -> Bool {
            (host.firstDescendant(UIPageViewController.self)?.view.layer.animationKeys()?.isEmpty ?? true)
                && rippleView()?.isTurning != true
        }
        if style == .ripple {
            // Its shader compiles when the style is first used; a turn asked for before
            // that lands without the animation this case is here for.
            try await waitUntil { ReaderRippleTurnPipelineCache.pipeline != nil }
        }
        // The opening position is on screen and the navigator has its one-shot back.
        try await waitUntil { state.externalTarget == nil && shownPosition() == opening }

        // A tap on the next-page zone, issued the way `ReaderView.issuePageTurn` does.
        state.turn(.forward, showing: openingPage + 1, animated: style != .none)
        if style == .ripple {
            try await waitUntil { rippleView()?.isTurning == true }
        }
        try await waitUntil { shownPosition() == turnedTo && turnIsOver() }

        // The neighbour that preloads once the opening transition is over lands now.
        _ = await engine.preloadChapter(at: 3)
        await drainMainQueue()

        #expect(shownPosition() == turnedTo,
                "the reader was taken back to \(String(describing: shownPosition())) after turning to \(turnedTo)")
    }

    /// Online chapters: several pages each, laid out one at a time as they arrive.
    private static func openingTargetResource(chapterCount: Int) -> MockBrowserLayoutResource {
        MockBrowserLayoutResource(chapters: (0..<chapterCount).map { index in
            let paragraph = "<p>第\(index + 1)章的正文，風穿過山林，江水映著月光。</p>"
            return MockBrowserLayoutResource.Chapter(
                title: "第\(index + 1)章", href: "chapter\(index).xhtml",
                html: "<html><body>" + String(repeating: paragraph, count: 120) + "</body></html>",
                css: []
            )
        })
    }

    private func drainMainQueue() async {
        for _ in 0..<5 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                Issue.record("Timed out waiting for the paged host")
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}

/// What `ReaderView` hands the paged host: the navigator's external target, cleared through
/// the host's callback, and the page-turn command a tap zone issues.
@MainActor
private final class OpeningHostState: ObservableObject {
    @Published var externalTarget: CoreTextReadingPosition?
    @Published var page: Int
    @Published private(set) var command: ReaderPageTurnCommand?
    private var version: UInt = 0

    init(target: CoreTextReadingPosition, page: Int) {
        externalTarget = target
        self.page = page
    }

    func turn(_ step: ReaderPageTurnCommand.Step, showing page: Int, animated: Bool) {
        self.page = page
        version &+= 1
        command = ReaderPageTurnCommand(step: step, animated: animated, version: version)
    }
}

private struct OpeningPagedHost: View {
    @ObservedObject var state: OpeningHostState
    let engine: any PageRenderingProvider
    let style: PageTurnStyle

    var body: some View {
        CoreTextPageEngineView(
            engine: engine, pageTurnStyle: style, theme: .white, playbackHighlight: nil,
            isRTL: false, isDoublePageSpread: false, spreadGutter: 0,
            sessionCoordinator: nil, externalTargetVersion: 0, externalTargetPosition: state.externalTarget,
            pageTurnCommand: state.command, clearExternalTargetPosition: { state.externalTarget = nil },
            currentPage: $state.page,
            onPageChanged: { _, _ in }, onTapZone: { _ in }
        )
    }
}

private extension UIViewController {
    func firstDescendant<T: UIViewController>(_ type: T.Type) -> T? {
        for child in children {
            if let match = (child as? T) ?? child.firstDescendant(type) { return match }
        }
        return nil
    }
}
