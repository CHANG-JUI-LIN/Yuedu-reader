import Foundation

/// The container the iOS app shares with its Share Extension and widget. The Mac app has neither,
/// and is not signed for the group: asking for it anyway makes macOS 15 and later show the reader a
/// prompt about other apps' data, so there it is simply absent.
enum PlatformAppGroup {
    static func defaults(_ group: String) -> UserDefaults? {
        #if os(macOS)
        nil
        #else
        UserDefaults(suiteName: group)
        #endif
    }

    static func container(_ group: String) -> URL? {
        #if os(macOS)
        nil
        #else
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        #endif
    }
}
