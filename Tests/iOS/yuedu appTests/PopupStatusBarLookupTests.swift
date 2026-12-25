import ObjectiveC
import Testing
import UIKit
@testable import yuedu_app

/// UIKit asks a popup's container which child decides the status bar, the home indicator, the
/// deferred screen edges and the pointer lock. Newer 27.x releases (27.4's UIKitCore does, 27.2's
/// does not) carry out a pending status bar update inside `UIStatusBarManager.isStatusBarHidden`,
/// and that update asks the container again: Crashlytics 62ebd1d8 and cad4d74b are an iPad mini
/// killed in there. LNPopupController answers from the window's safe area (VENDOR-MANIFEST.json).
@Suite("Now-playing bar: status bar lookup")
@MainActor
struct PopupStatusBarLookupTests {

    /// A window with nothing at its top, as an iPad mini's is while the reader hides the status bar.
    private final class WindowWithoutTopInset: UIWindow {
        override var safeAreaInsets: UIEdgeInsets { .zero }
    }

    private nonisolated static let barPresented = 1
    private nonisolated static let transitioning = 2
    private nonisolated static let open = 3

    @Test("which child decides is answered without asking the status bar manager", arguments: [
        barPresented, transitioning, open,
    ])
    func lookupLeavesTheStatusBarManagerAlone(targetState: Int) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = WindowWithoutTopInset(windowScene: scene)
        let container = UIViewController()
        window.rootViewController = container
        window.isHidden = false
        defer { window.isHidden = true }
        let player = UIViewController()
        try presentBar(with: player, in: container)
        let popup = try #require(container.value(forKey: "_ln_popupController_nocreate") as? NSObject)
        popup.setValue(targetState, forKey: "popupControllerTargetState")
        defer { popup.setValue(Self.barPresented, forKey: "popupControllerTargetState") }

        let manager = try #require(scene.statusBarManager)
        var lookedUp: [UIViewController?] = []
        let reads = try countingStatusBarReads {
            _ = manager.isStatusBarHidden
            lookedUp = [
                container.childForStatusBarHidden,
                container.childForStatusBarStyle,
                container.childForHomeIndicatorAutoHidden,
                container.childForScreenEdgesDeferringSystemGestures,
                container.childViewControllerForPointerLock,
            ]
        }

        #expect(reads == 1, "only the test's own read: the lookups made \(reads - 1)")
        if targetState == Self.open {
            #expect(lookedUp.allSatisfy { $0 === player })
        } else if targetState == Self.barPresented {
            #expect(lookedUp.allSatisfy { $0 == nil })
        }
    }

    /// What lets the safe area stand in for the manager: a status bar on screen always has one.
    @Test("a status bar on screen is in its window's safe area")
    func visibleStatusBarHasATopInset() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.isHidden = false
        defer { window.isHidden = true }
        let manager = try #require(scene.statusBarManager)
        try #require(!manager.isStatusBarHidden, "the test host shows its status bar")
        #expect(window.safeAreaInsets.top >= manager.statusBarFrame.height)
        #expect(window.safeAreaInsets.top > 0)
    }

    /// `presentPopupBarWithContentViewController:animated:completion:`, by selector: the package is
    /// linked into the app, not into the tests.
    private func presentBar(with content: UIViewController, in container: UIViewController) throws {
        let selector = NSSelectorFromString("presentPopupBarWithContentViewController:animated:completion:")
        try #require(container.responds(to: selector))
        typealias Present = @convention(c) (AnyObject, Selector, AnyObject, Bool, AnyObject?) -> Void
        unsafeBitCast(container.method(for: selector), to: Present.self)(container, selector, content, false, nil)
    }

    private func countingStatusBarReads(_ body: () -> Void) throws -> Int {
        let method = try #require(class_getInstanceMethod(
            UIStatusBarManager.self, #selector(getter: UIStatusBarManager.isStatusBarHidden)))
        let original = method_getImplementation(method)
        typealias Read = @convention(c) (AnyObject, Selector) -> Bool
        var reads = 0
        let counting: @convention(block) (AnyObject) -> Bool = { manager in
            reads += 1
            return unsafeBitCast(original, to: Read.self)(
                manager, #selector(getter: UIStatusBarManager.isStatusBarHidden))
        }
        let replacement = imp_implementationWithBlock(counting)
        method_setImplementation(method, replacement)
        defer {
            method_setImplementation(method, original)
            imp_removeBlock(replacement)
        }
        body()
        return reads
    }
}
