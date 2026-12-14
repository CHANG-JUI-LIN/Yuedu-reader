import CoreGraphics

/// A left and a right inset, in screen terms. The reader's surfaces are UIKit views laid out
/// left to right, so their margins are screen sides, where SwiftUI reports leading and trailing.
struct ReaderSideInsets: Equatable {
    var left: CGFloat
    var right: CGFloat

    static let zero = ReaderSideInsets(left: 0, right: 0)
}
