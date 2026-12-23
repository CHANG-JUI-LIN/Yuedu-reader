import Testing
import UIKit
@testable import yuedu_app

/// 顯示狀態列 in the comic and PDF reader: what the pages leave to the status bar, from the
/// window's safe areas.
@Suite("Fixed page status bar insets")
@MainActor
struct FixedPageStatusBarInsetsTests {
    @Test("the status bar's own side, and nothing for corners or the home indicator", arguments: [
        // Upright, with a Dynamic Island.
        (UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0), UIEdgeInsets(top: 62, left: 0, bottom: 0, right: 0)),
        // On its side: no status bar.
        (UIEdgeInsets(top: 0, left: 62, bottom: 20, right: 62), .zero),
        // An open iPhone Duo: down the right side.
        (UIEdgeInsets(top: 0, left: 0, bottom: 20, right: 84), UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 84)),
        // A home button.
        (UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0), UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0)),
    ])
    func insets(window: UIEdgeInsets, expected: UIEdgeInsets) {
        #expect(FixedPageReaderViewController.statusBarInsets(windowSafeArea: window) == expected)
    }
}
