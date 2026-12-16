import Foundation

/// 置頂 or 取消置頂, as the book stands: the swipe, the ••• menu and VoiceOver say the
/// same, on iOS and on the Mac.
enum BookshelfPinLabel {
    static func title(isPinned: Bool) -> String {
        localized(isPinned ? "書架：取消置頂" : "書架：置頂")
    }

    static func systemImage(isPinned: Bool) -> String {
        isPinned ? "pin.slash" : "pin"
    }
}
