import Foundation
import YueduCoreText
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

extension DisplayList {
    /// What VoiceOver reads for each picture the reader drew for the engine
    /// (`BrowserExternalEmbedPreparer` puts a formula's or an svg's alternative text on its
    /// image), by source: `spokenText(…alternatives:)` reads it in place of the picture's U+FFFC.
    var pictureAlternatives: [String: String] {
        var alternatives: [String: String] = [:]
        for case .image(let item) in items where item.source.hasPrefix(BrowserExternalRenderRequest.sourcePrefix) {
            #if canImport(UIKit)
            let label = item.image?.accessibilityLabel
            #else
            let label = item.image?.accessibilityDescription
            #endif
            if let label, !label.isEmpty { alternatives[item.source] = label }
        }
        return alternatives
    }
}
