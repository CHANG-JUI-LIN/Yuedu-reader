import os
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The device identifier source scripts see (`java.deviceID()`, and `java.androidId()` derived
/// from it), read once on the main actor at launch.
///
/// `UIDevice` is main-actor-only, while source JS calls `deviceID()` on its engine's queue. The
/// value can't change while the app runs, so `yuedu_appApp.init` captures it before any source
/// script can run, and the bridge reads the captured string from any thread.
enum DeviceIdentity {
    private static let captured = OSAllocatedUnfairLock<String?>(initialState: nil)

    /// Called once from app launch, before any source script runs.
    @MainActor
    static func captureAtLaunch() {
        // "ios-device" when the vendor id is unavailable (before first unlock), as before.
        #if canImport(UIKit)
        let id = UIDevice.current.identifierForVendor?.uuidString ?? "ios-device"
        #else
        let id = installationID()
        #endif
        captured.withLock { $0 = id }
    }

    #if !canImport(UIKit)
    /// The Mac has no vendor id: one is made on the first launch and kept with the app's settings,
    /// so that a source which signs in a device sees the same one from then on.
    private static func installationID() -> String {
        let key = "deviceIdentityInstallationID"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }
    #endif

    static var vendorID: String {
        guard let id = captured.withLock({ $0 }) else {
            // Launch order guarantees the capture; reaching here means a script ran before
            // `yuedu_appApp.init`, which is a bug to fix at the call site.
            AppLogger.error("DeviceIdentity read before captureAtLaunch()")
            assertionFailure("DeviceIdentity read before captureAtLaunch()")
            return "ios-device"
        }
        return id
    }
}
