import CloudKit
import Foundation
#if os(macOS)
import Security
#endif

/// The app's CloudKit container: the library's sync and the Pro mirror both live in it, and
/// every platform's build opens the same one.
enum ICloudContainer {
    static let identifier = "iCloud.com.zhangruilin.yuedureader"

    /// Whether this build is signed for CloudKit: `CKContainer` stops an app that is not. A Mac
    /// build without the iCloud entitlement (every one but the released app's) is that.
    static let isSignedFor: Bool = {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let services = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-services" as CFString, nil)
        return (services as? [String])?.contains("CloudKit") == true
        #else
        return true
        #endif
    }()
}
