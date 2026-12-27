#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreText

/// A tappable area inside a rasterized image attachment. Rects are normalized to the image's
/// logical bounds so hit-testing remains correct when CoreText scales the attachment.
struct ImageLinkRegion: Sendable {
    let normalizedRect: CGRect
    let href: String
}

/// A picture laid out on a page: where it is drawn, what it links to, and whether it opens
/// in the picture viewer (`ReaderImagePreviewController`).
struct RenderedAttachment {
    struct LinkTarget {
        let href: String
        let rect: CGRect
    }

    let rect: CGRect
    let image: PlatformImage
    let opacity: CGFloat
    let sourceHref: String?
    let alt: String?
    let linkHref: String?
    let mediaAttachment: EPUBMediaAttachment?
    /// An `<iframe>` page's card: tapping it loads the page in place.
    let webEmbed: ReaderWebEmbed?
    let originalSize: CGSize
    let linkRegions: [ImageLinkRegion]
    let allowsPreview: Bool

    init(
        rect: CGRect,
        image: PlatformImage,
        opacity: CGFloat,
        sourceHref: String? = nil,
        alt: String? = nil,
        linkHref: String? = nil,
        mediaAttachment: EPUBMediaAttachment? = nil,
        webEmbed: ReaderWebEmbed? = nil,
        originalSize: CGSize? = nil,
        linkRegions: [ImageLinkRegion] = [],
        allowsPreview: Bool = true
    ) {
        self.rect = rect
        self.image = image
        self.opacity = opacity
        self.sourceHref = sourceHref
        self.alt = alt
        self.linkHref = linkHref
        self.mediaAttachment = mediaAttachment
        self.webEmbed = webEmbed
        self.originalSize = originalSize ?? image.size
        self.linkRegions = linkRegions
        self.allowsPreview = allowsPreview
    }

    /// Resolves either a whole-image link or a precise embedded link region at a render-space point.
    func linkTarget(at point: CGPoint, hitSlop: CGFloat = 8) -> LinkTarget? {
        if let linkHref, !linkHref.isEmpty,
           rect.insetBy(dx: -hitSlop, dy: -hitSlop).contains(point) {
            return LinkTarget(href: linkHref, rect: rect)
        }
        guard rect.width > 0, rect.height > 0 else { return nil }
        let targets = linkRegions.map { region in
            LinkTarget(href: region.href, rect: CGRect(
                x: rect.minX + region.normalizedRect.minX * rect.width,
                y: rect.minY + region.normalizedRect.minY * rect.height,
                width: region.normalizedRect.width * rect.width,
                height: region.normalizedRect.height * rect.height
            ))
        }
        if let exact = targets.first(where: { $0.rect.contains(point) }) {
            return exact
        }
        return targets
            .filter { $0.rect.insetBy(dx: -hitSlop, dy: -hitSlop).contains(point) }
            .min { lhs, rhs in
                let lhsX = lhs.rect.midX - point.x
                let lhsY = lhs.rect.midY - point.y
                let rhsX = rhs.rect.midX - point.x
                let rhsY = rhs.rect.midY - point.y
                return lhsX * lhsX + lhsY * lhsY < rhsX * rhsX + rhsY * rhsY
            }
    }

    func replacingLinkHref(_ href: String) -> RenderedAttachment {
        RenderedAttachment(
            rect: rect,
            image: image,
            opacity: opacity,
            sourceHref: sourceHref,
            alt: alt,
            linkHref: href,
            mediaAttachment: mediaAttachment,
            webEmbed: webEmbed,
            originalSize: originalSize,
            linkRegions: linkRegions,
            allowsPreview: allowsPreview
        )
    }
}
