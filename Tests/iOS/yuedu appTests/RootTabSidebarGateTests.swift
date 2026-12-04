import Testing
import UIKit
@testable import yuedu_app

/// FB-279: the gate on the root tabs takes their sidebar away while a reader asks, on every
/// iOS that has one, and gives it back as it was. iOS 27 switches the tabs' mode; iOS 18 to
/// 26 close the sidebar (`RootTabSidebarGate`).
@MainActor
struct RootTabSidebarGateTests {
    @available(iOS 18.0, *)
    @MainActor
    private final class Tabs {
        let window: UIWindow
        let controller = UITabBarController()

        init(mode: UITabBarController.Mode, sidebarHidden: Bool = false) throws {
            controller.viewControllers = [UIViewController(), UIViewController()]
            controller.mode = mode
            controller.sidebar.isHidden = sidebarHidden
            // In the host's scene: UIKit animates the sidebar only for tabs on screen.
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
            window.rootViewController = controller
            window.isHidden = false
            window.layoutIfNeeded()
        }

        /// Commits what the gate started, then takes the tabs off screen. In that order:
        /// iOS 26 sets the sidebar's animation up at the commit, and throws if the tabs
        /// have left their window by then.
        func close() {
            CATransaction.flush()
            window.isHidden = true
        }

        /// Whether the tabs have a sidebar on screen, by the switch this iOS's gate uses.
        var showsSidebar: Bool {
            if #available(iOS 27.0, *) { return controller.mode == .tabSidebar }
            return !controller.sidebar.isHidden
        }
    }

    @Test func anOpenSidebarIsTakenAwayWhileAReaderAsksAndGivenBack() throws {
        guard #available(iOS 18.0, *) else { return }
        let tabs = try Tabs(mode: .tabSidebar)
        let gate = RootTabSidebarGate.GateView()
        tabs.controller.view.addSubview(gate)
        #expect(tabs.showsSidebar)

        gate.keepsSidebarAway = true
        #expect(!tabs.showsSidebar)
        gate.keepsSidebarAway = false
        #expect(tabs.showsSidebar)
        #expect(tabs.controller.mode == .tabSidebar)
        tabs.close()
    }

    /// A request made before the gate has a window is applied once it has one.
    @Test func aRequestMadeBeforeTheGateIsInAWindowIsAppliedWhenItArrives() throws {
        guard #available(iOS 18.0, *) else { return }
        let tabs = try Tabs(mode: .tabSidebar)
        let gate = RootTabSidebarGate.GateView()
        gate.keepsSidebarAway = true
        #expect(tabs.showsSidebar)
        tabs.controller.view.addSubview(gate)
        #expect(!tabs.showsSidebar)
        gate.keepsSidebarAway = false
        #expect(tabs.showsSidebar)
        tabs.close()
    }

    /// iOS 18 to 26: a sidebar the reader found closed is still closed after it, and the
    /// tabs keep their mode throughout.
    @Test func aClosedSidebarStaysClosedAndTheModeIsNotTouchedBeforeIOS27() throws {
        guard #available(iOS 18.0, *) else { return }
        if #available(iOS 27.0, *) { return }
        let tabs = try Tabs(mode: .tabSidebar, sidebarHidden: true)
        let gate = RootTabSidebarGate.GateView()
        tabs.controller.view.addSubview(gate)
        gate.keepsSidebarAway = true
        #expect(tabs.controller.sidebar.isHidden)
        #expect(tabs.controller.mode == .tabSidebar)
        gate.keepsSidebarAway = false
        #expect(tabs.controller.sidebar.isHidden)
        #expect(tabs.controller.mode == .tabSidebar)
        tabs.close()
    }

    @Test func tabsWithoutASidebarAreLeftAsTheyWere() throws {
        guard #available(iOS 18.0, *) else { return }
        let tabs = try Tabs(mode: .tabBar)
        let gate = RootTabSidebarGate.GateView()
        tabs.controller.view.addSubview(gate)
        gate.keepsSidebarAway = true
        #expect(tabs.controller.mode == .tabBar)
        gate.keepsSidebarAway = false
        #expect(tabs.controller.mode == .tabBar)
        tabs.close()
    }
}
