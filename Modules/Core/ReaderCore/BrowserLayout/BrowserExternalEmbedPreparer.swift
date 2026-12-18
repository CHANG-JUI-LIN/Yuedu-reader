import UIKit
import YueduCoreText

/// Draws what a chapter's evaluation asks the reader to draw (`externalRenderRequests`) into
/// the chapter's image store, under each request's key, before layout looks them up: a
/// formula through iosMath, as the legacy engine drew it, and a vector svg through the
/// shared WebKit rasterizer.
///
/// A picture carries what VoiceOver reads for it (`accessibilityLabel`, the request's
/// alternative text: `DisplayList.pictureAlternatives`) and, for a formula, the share of
/// its height below its baseline (`withBaselineOffset(fromBottom:)`), which the engine
/// keeps below the line's baseline.
@MainActor
enum BrowserExternalEmbedPreparer {
    /// What this reader draws. The Mac app draws neither, so its chapters with them stay
    /// off the engine there.
    nonisolated static let supportedKinds: Set<BrowserExternalEmbedKind> = [.mathML, .vectorSVG]

    /// Returns how many pictures it drew: a key asked for twice, or already in `store`, is drawn once.
    @discardableResult
    static func prepare(_ requests: [BrowserExternalRenderRequest], renderWidth: CGFloat,
                        displayScale: CGFloat, into store: BrowserLayoutImageStore) async -> Int {
        guard !requests.isEmpty else { return 0 }
        let start = SourcePerfTrace.now
        var seen = Set<String>()
        var drawn = 0
        defer {
            // It awaits its drawing rather than blocking the main thread: no stall breadcrumb.
            SourcePerfTrace.record("browser.embeds", "requests=\(requests.count) drawn=\(drawn)", since: start,
                                   thresholdMs: 0, mainThreadStallBreadcrumb: false)
        }
        for request in requests where seen.insert(request.sourceKey).inserted {
            guard !Task.isCancelled else { return drawn }
            guard store.image(for: request.sourceKey) == nil else { continue }
            let image: UIImage?
            switch request.kind {
            case .mathML:
                image = await formula(request, renderWidth: renderWidth, displayScale: displayScale)
            case .vectorSVG:
                image = await vectorPicture(request, renderWidth: renderWidth)
            }
            guard let image, !Task.isCancelled else { continue }
            image.accessibilityLabel = request.altText
            store.set(image, for: request.sourceKey)
            drawn += 1
        }
        return drawn
    }

    // MARK: - Formulas

    private static func formula(_ request: BrowserExternalRenderRequest, renderWidth: CGFloat,
                                displayScale: CGFloat) async -> UIImage? {
        guard let latex = await BrowserMathMarkup.latex(from: request.markup) else {
            AppLogger.render("[MathEmbed] no LaTeX for \(request.sourceKey); drawing its text instead")
            return fallbackText(for: request, latex: "", displayScale: displayScale)
        }
        guard let rendered = MathMLImageRenderer.render(
            latex: latex, fontSize: request.fontSize, textColor: request.textColor.platformColor,
            displayMode: request.isBlock ? .block : .inline, maxWidth: renderWidth, displayScale: displayScale
        ) else {
            AppLogger.render("[MathEmbed] iosMath could not draw \(latex.prefix(120)) key=\(request.sourceKey)")
            return fallbackText(for: request, latex: latex, displayScale: displayScale)
        }
        return rendered.image.withBaselineOffset(fromBottom: rendered.descent)
    }

    /// The legacy engine's text for a formula it could not draw (`MathMLLatexConverter.fallbackText`:
    /// its alternative text in brackets, else `[math]`), as a picture on the text's baseline.
    private static func fallbackText(for request: BrowserExternalRenderRequest, latex: String,
                                     displayScale: CGFloat) -> UIImage {
        let font = UIFont.systemFont(ofSize: request.fontSize)
        let text = NSAttributedString(
            string: MathMLLatexConverter.fallbackText(alt: request.altText, latex: latex),
            attributes: [.font: font, .foregroundColor: request.textColor.platformColor.withAlphaComponent(0.6)])
        let size = CGSize(width: ceil(text.size().width), height: ceil(font.ascender - font.descender))
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = displayScale
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            text.draw(at: CGPoint(x: 0, y: (size.height - font.lineHeight) / 2))
        }
        return image.withBaselineOffset(fromBottom: -font.descender)
    }

    // MARK: - Vector pictures

    private static func vectorPicture(_ request: BrowserExternalRenderRequest, renderWidth: CGFloat) async -> UIImage? {
        let rasterizer = SVGWebViewRasterizer.shared
        let markup = coloured(request.markup, with: request.textColor)
        let size = rasterizer.resolveSVGSize(styleWidth: nil, styleHeight: nil, svgString: markup,
                                             renderWidth: renderWidth)
        guard let image = await rasterizer.render(svgString: markup, size: size) else {
            if !Task.isCancelled {
                AppLogger.render("[SVGEmbed] WebKit drew nothing for \(request.sourceKey) size=\(size)")
            }
            return nil
        }
        return image
    }

    /// The svg with the colour it inherits from its text (`currentColor`, as `fill="currentColor"`
    /// uses it): first in its own `style`, so a colour the author gave it still wins. The
    /// markup comes from the engine's serializer, which quotes every attribute with `"`.
    static func coloured(_ markup: String, with color: BrowserExternalRenderRequest.Color) -> String {
        let declaration = "color:rgba(\(Int((color.red * 255).rounded())),\(Int((color.green * 255).rounded())),"
            + "\(Int((color.blue * 255).rounded())),\(color.alpha));"
        guard let open = markup.range(of: "<svg", options: .caseInsensitive),
              let tagEnd = markup.range(of: ">", range: open.upperBound..<markup.endIndex)
        else { return markup }
        if let style = markup.range(of: " style=\"", options: .caseInsensitive, range: open.upperBound..<tagEnd.lowerBound) {
            return markup.replacingCharacters(in: style, with: " style=\"" + declaration)
        }
        return markup.replacingCharacters(in: open, with: markup[open] + " style=\"\(declaration)\"")
    }
}
