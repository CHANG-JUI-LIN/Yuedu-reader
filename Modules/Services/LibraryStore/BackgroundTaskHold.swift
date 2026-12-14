import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Keeps the app running in the background until `release()` — for work handed to a queue
/// as the app leaves the foreground, which would otherwise be suspended half-way.
///
/// Created on the main actor (every caller is a scene-phase or main-actor store path) and
/// released from any thread — typically the write queue it waits for. `UIApplication` is
/// main-actor state, so the end itself runs on main. `release()` is idempotent, and the
/// expiration handler ends it synchronously too, so the system never has to kill the app for
/// holding on past its allowance.
///
/// macOS does not suspend an app in the background. What can still cut a queued write short
/// there is the system ending the process without asking it (sudden or automatic
/// termination), which the hold turns off until `release()`. A Quit the user chooses is not
/// held by this: the Mac app has to wait for the write queue when it is asked to terminate
/// (Technotes/MacAppPlan-2026-12-14.md).
final class BackgroundTaskHold: @unchecked Sendable {
    private let lock = NSLock()
    #if canImport(UIKit)
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    #else
    private var activity: (any NSObjectProtocol)?
    #endif
    private let name: String

    @MainActor
    init(name: String) {
        self.name = name
        #if canImport(UIKit)
        let id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            AppLogger.cache("Background task expired before its work finished", context: ["task": name])
            // On main, and before the handler returns: UIKit suspends the app right after.
            self?.end()
        }
        lock.withLock { identifier = id }
        #else
        let token = ProcessInfo.processInfo.beginActivity(
            options: [.suddenTerminationDisabled, .automaticTerminationDisabled],
            reason: name
        )
        lock.withLock { activity = token }
        #endif
    }

    /// Ends the hold from any thread; the end runs on the main actor's next turn.
    func release() {
        Task { @MainActor in self.end() }
    }

    @MainActor
    private func end() {
        #if canImport(UIKit)
        let id: UIBackgroundTaskIdentifier = lock.withLock {
            defer { identifier = .invalid }
            return identifier
        }
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        #else
        let token: (any NSObjectProtocol)? = lock.withLock {
            defer { activity = nil }
            return activity
        }
        guard let token else { return }
        ProcessInfo.processInfo.endActivity(token)
        #endif
    }
}
