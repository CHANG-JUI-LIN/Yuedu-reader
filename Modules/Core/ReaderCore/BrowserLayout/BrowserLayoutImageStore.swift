import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Mutable image map shared between the chapter's prefetch and its layout
/// session. The session's `imageLoader` is synchronous, but the root
/// background-image can only be identified AFTER the style tree exists — the
/// store lets that late arrival reach the same loader instead of forcing a
/// second image path.
/// Deliberately NOT actor-isolated: the session's `imageLoader` is a plain
/// synchronous closure called from the (non-isolated) box tree and page walker,
/// exactly like the `[String: PlatformImage]` dictionary it replaces. Continuous
/// layout reads it on its own thread while the main actor may still add an
/// image that finished loading (a chapter background), so access is locked.
final class BrowserLayoutImageStore: @unchecked Sendable {
    private let lock = NSLock()
    private var images: [String: PlatformImage]

    init(_ images: [String: PlatformImage] = [:]) {
        self.images = images
    }

    func image(for source: String) -> PlatformImage? { lock.withLock { images[source] } }

    func set(_ image: PlatformImage?, for source: String) {
        guard let image else { return }
        lock.withLock { images[source] = image }
    }
}
