import Testing
import UIKit
@testable import yuedu_app

/// Animates a push or pop itself, as the reader's card does (`ReaderCardTransitionAnimator`):
/// the page that shows the tab bar stays where it is under the other.
@MainActor
private final class InPlaceAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    let operation: UINavigationController.Operation

    init(operation: UINavigationController.Operation) {
        self.operation = operation
    }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval { 0.4 }

    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        guard let from = transitionContext.view(forKey: .from),
              let to = transitionContext.view(forKey: .to),
              let toController = transitionContext.viewController(forKey: .to)
        else { return transitionContext.completeTransition(false) }
        let container = transitionContext.containerView
        to.frame = transitionContext.finalFrame(for: toController)
        let moving: UIView
        if operation == .push {
            container.addSubview(to)
            to.alpha = 0
            moving = to
        } else {
            container.insertSubview(to, belowSubview: from)
            moving = from
        }
        UIView.animate(withDuration: transitionDuration(using: transitionContext)) {
            moving.alpha = self.operation == .push ? 1 : 0
        } completion: { _ in
            transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
        }
    }
}

@MainActor
private final class AnimatingDelegate: NSObject, UINavigationControllerDelegate {
    func navigationController(
        _ navigationController: UINavigationController,
        animationControllerFor operation: UINavigationController.Operation,
        from fromVC: UIViewController,
        to toVC: UIViewController
    ) -> UIViewControllerAnimatedTransitioning? {
        InPlaceAnimator(operation: operation)
    }
}

@Suite("Root tab bar transition cover", .serialized)
@MainActor
struct RootTabBarTransitionCoverTests {
    /// A page with the probe `hidesRootTabBar()` puts on it.
    private func page(hidesTabBar: Bool) -> UIViewController {
        let page = UIViewController()
        page.view.backgroundColor = .systemBackground
        guard #available(iOS 27.0, *) else { return page }
        let probe = RootTabBarTransitionProbeController()
        probe.hidesTabBar = hidesTabBar
        RootTabBarTransitionCover.shared.register(probe)
        page.addChild(probe)
        page.view.addSubview(probe.view)
        probe.view.frame = .zero
        probe.didMove(toParent: page)
        return page
    }

    /// The picture of the bar is the one view in the page that is neither the probe nor its own.
    private func pictures(in page: UIViewController) -> [UIView] {
        page.view.subviews.filter { view in
            !page.children.contains { $0.viewIfLoaded === view } && view.accessibilityElementsHidden
        }
    }

    /// How many pictures the page holds once the transition has begun: UIKit sends the pages'
    /// appearance callbacks, where the cover acts, on the next turn of the run loop.
    private func picturesDuringTransition(in page: UIViewController, of navigation: UINavigationController) async -> Int {
        let deadline = ContinuousClock.now + .seconds(1)
        while navigation.transitionCoordinator != nil, pictures(in: page).isEmpty, ContinuousClock.now < deadline {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(10))
        }
        return navigation.transitionCoordinator == nil ? -1 : pictures(in: page).count
    }

    private func waitForEnd(of navigation: UINavigationController) async {
        guard let coordinator = navigation.transitionCoordinator else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if !coordinator.animate(alongsideTransition: nil, completion: { _ in continuation.resume() }) {
                continuation.resume()
            }
        }
    }

    /// FB-355: the reader's card is a custom animator that the navigation delegate supplies. The
    /// cover used to step aside for any such delegate, so leaving the reader the bar only
    /// sprang back once the pop had settled.
    @Test("a delegate's own animator still gets the bar's picture in the page that shows it")
    func customAnimatorGetsThePicture() async throws {
        guard #available(iOS 27.0, *) else { return }
        let shelf = page(hidesTabBar: false)
        let navigation = UINavigationController(rootViewController: shelf)
        let delegate = AnimatingDelegate()
        navigation.delegate = delegate
        let tabs = UITabBarController()
        tabs.viewControllers = [navigation]
        navigation.tabBarItem = UITabBarItem(title: "書架", image: UIImage(systemName: "books.vertical"), tag: 0)

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = tabs
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        window.layoutIfNeeded()
        // The cover pictures the bar without screen updates, so the window's first frame has
        // to reach the screen first, as it has long before anyone opens a book.
        try await Task.sleep(for: .milliseconds(300))

        let reader = page(hidesTabBar: true)
        navigation.pushViewController(reader, animated: true)
        #expect(await picturesDuringTransition(in: shelf, of: navigation) == 1, "push: no picture of the bar in the shelf")
        await waitForEnd(of: navigation)
        #expect(pictures(in: shelf).isEmpty, "push: the picture outlived the transition")

        navigation.popViewController(animated: true)
        #expect(await picturesDuringTransition(in: shelf, of: navigation) == 1, "pop: no picture of the bar in the shelf")
        await waitForEnd(of: navigation)
        #expect(pictures(in: shelf).isEmpty, "pop: the picture outlived the transition")
        #expect(!tabs.tabBar.isHidden)
    }
}
