import SwiftUI
import Testing
import UIKit
@testable import yuedu_app

/// 刷新's spinner moved down the screen as the reading menu came up: it was centred inside the
/// safe area, which the menu's navigation bar shrinks.
@Suite("Reader loading indicator", .serialized)
@MainActor
struct ReaderLoadingIndicatorTests {
    /// The spinner's middle in the window with the safe area as it is, and with a bar's height
    /// taken off its top.
    private func middles(_ spinner: some View) throws -> (without: CGFloat, with: CGFloat, screen: CGFloat) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        // Over the reader's background, as `ReaderView.readerChapterStatusOverlays` puts it.
        let host = UIHostingController(rootView: ZStack(alignment: .top) {
            ReaderSurfaceBackground(theme: .night, imageURL: nil).overlay { spinner }
        })
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        // The drawn spinner: a SwiftUI frame read around `ignoresSafeArea` is the one before it.
        func find(in view: UIView) -> UIActivityIndicatorView? {
            (view as? UIActivityIndicatorView) ?? view.subviews.lazy.compactMap(find).first
        }
        func measured() throws -> CGFloat {
            host.view.setNeedsLayout()
            window.layoutIfNeeded()
            let drawn = try #require(find(in: host.view))
            return drawn.convert(drawn.bounds, to: window).midY
        }
        let without = try measured()
        host.additionalSafeAreaInsets.top = 54
        return (without, try measured(), window.bounds.height)
    }

    @Test("a bar taking from the safe area leaves the spinner in the middle of the screen")
    func staysPut() throws {
        let fixed = try middles(ReaderLoadingIndicator())
        // The spinner stands over its label, so a little above the middle.
        #expect(abs(fixed.without - fixed.with) < 0.5 && abs(fixed.with - fixed.screen / 2) < 30, "\(fixed)")
        // What it replaced does move by half the bar.
        let bare = try middles(ProgressView("載入中"))
        #expect(abs(bare.with - bare.without - 27) < 1, "\(bare)")
    }
}
