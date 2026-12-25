#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The fixed colours marks are washed over a reading page in, on iOS and the Mac alike.
enum ReaderMarkColor {
    /// The 全書搜尋 hit: a little stronger than the read-aloud wash, so it reads on white,
    /// sepia and black pages alike.
    static var searchHit: PlatformColor { .systemYellow.withAlphaComponent(0.4) }
}
