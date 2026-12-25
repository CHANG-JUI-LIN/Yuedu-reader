import Foundation

/// The app's CloudKit container: the library's sync and the Pro mirror both live in it, and
/// every platform's build opens the same one.
enum ICloudContainer {
    static let identifier = "iCloud.com.zhangruilin.yuedureader"
}
