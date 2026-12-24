import UIKit

/// 螢幕方向 (feedback #130, #260, #305): the way the person holds the app, over the device's own
/// rotation. An iPhone's only: an iPad's window is the size the person made it, and iPadOS does
/// not hold a resizable window to an app's orientations.
enum ScreenOrientationLock: String, CaseIterable {
    case system
    case portrait
    case landscape

    /// Kept on this device: a synced value would lock another one.
    static let storageKey = "yd_screen_orientation_lock"

    var title: String {
        switch self {
        case .system: localized("跟隨系統")
        case .portrait: localized("直向")
        case .landscape: localized("橫向")
        }
    }

    static func saved(in defaults: UserDefaults = .standard) -> ScreenOrientationLock {
        defaults.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? .system
    }
}

@MainActor
final class ReaderOrientationController {
    static let shared = ReaderOrientationController()

    private var overrideMask: UIInterfaceOrientationMask?

    private init() {}

    func supportedMask(for idiom: UIUserInterfaceIdiom) -> UIInterfaceOrientationMask {
        overrideMask ?? Self.defaultMask(for: idiom, lock: .saved())
    }

    /// Turns the app's windows to 螢幕方向 as it was just set.
    func applyLock() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            apply(mask: overrideMask, in: scene)
        }
    }

    func request(_ orientation: FixedLayoutOrientation, in scene: UIWindowScene?) {
        let mask = Self.mask(for: orientation)
        overrideMask = mask
        apply(mask: mask, in: scene)
    }

    func restoreDefault(in scene: UIWindowScene?) {
        overrideMask = nil
        apply(mask: nil, in: scene)
    }

    /// Every orientation the device turns to, except upside down on iPhone (no iPhone with a
    /// Dynamic Island supports it, and the app has never declared it for iPhone); on iPhone, only
    /// those `lock` leaves.
    static func defaultMask(
        for idiom: UIUserInterfaceIdiom, lock: ScreenOrientationLock = .system
    ) -> UIInterfaceOrientationMask {
        guard idiom != .pad else { return .all }
        switch lock {
        case .system: return .allButUpsideDown
        case .portrait: return .portrait
        case .landscape: return .landscape
        }
    }

    static func mask(for orientation: FixedLayoutOrientation) -> UIInterfaceOrientationMask? {
        switch orientation {
        case .auto:
            return nil
        case .portrait:
            return .portrait
        case .landscape:
            return .landscape
        }
    }

    // TODO: Modernization - A fixed-layout book's 方向 is forced here through the app-wide mask
    // and `requestGeometryUpdate`. On iOS 26+, `prefersInterfaceOrientationLocked` on the reader's
    // view controller (with `setNeedsUpdateOfPrefersInterfaceOrientationLocked()`) is the modern
    // lock, but it keeps the current orientation rather than turning to the book's, so moving to it
    // needs a decision on whether 方向 still rotates the device first.
    private func apply(mask: UIInterfaceOrientationMask?, in scene: UIWindowScene?) {
        guard let scene else { return }
        // A full-screen player can be presented above the root. UIKit asks that
        // controller for its supported mask when deciding a geometry request.
        var controller = scene.keyWindow?.rootViewController
        while let current = controller {
            current.setNeedsUpdateOfSupportedInterfaceOrientations()
            controller = current.presentedViewController
        }
        let targetMask = mask ?? Self.defaultMask(for: scene.traitCollection.userInterfaceIdiom, lock: .saved())
        scene.requestGeometryUpdate(
            .iOS(interfaceOrientations: targetMask),
            errorHandler: Self.geometryRequestErrorHandler
        )
    }

    /// The exact handler `apply` gives UIKit, which calls it on a BoardServices (BSAction) response
    /// queue, not the main thread. It must stay `nonisolated` and `@Sendable`: written as a
    /// closure inline in this `@MainActor` type, Swift 6 makes it main-actor isolated and its
    /// runtime isolation check traps when UIKit invokes it off main (Crashlytics 74fef9ec,
    /// backgrounded app, iOS 26.3).
    nonisolated static let geometryRequestErrorHandler: @Sendable (any Error) -> Void = { error in
        AppLogger.render("Reader orientation geometry request failed", error: error)
    }
}
