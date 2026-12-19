import CoreText
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - Model

/// One bar's content, fully resolved: every value already formatted, every image
/// already rasterized.
///
/// Deliberately holds no SwiftUI, no reader state and no asset store, because the
/// same value has to be drawable from two very different places — the live page on
/// the main thread, and `CoreTextPageEngine.renderImage` on a detached snapshot
/// thread. Resolving (which needs the presentation resolver and the battery
/// rasterizer) happens once, up front, in `ReaderBarRenderModelBuilder`.
struct ReaderBarRenderModel: Equatable {
    /// Leading / centre / trailing. Always three, even when empty — the renderer
    /// indexes them positionally.
    static let slotCount = 3

    enum Field: Equatable {
        case text(String, color: PlatformColor? = nil)
        case progress(Double, color: PlatformColor? = nil)
        /// The system battery, drawn by `ReaderBatteryGlyph` at the real level.
        /// `level` is nil when the device reports no reading.
        case battery(level: Double?, isCharging: Bool, percentage: String?, color: PlatformColor? = nil)
        /// An imported battery template, already rendered to an image and tinted.
        case image(PlatformImage, percentage: String?, color: PlatformColor? = nil)
    }

    var bar: ReaderBar
    var slots: [[Field]]
    var font: PlatformFont
    var color: PlatformColor
    var opacity: Double
    var horizontalPadding: CGFloat
    var showsDivider: Bool
    /// "章節名 第一回、總進度 42%" — label/value pairs in slot order, so the spoken
    /// form matches the visual one. Carried on the model because a bar drawn into
    /// a CoreText page has no view hierarchy for VoiceOver to walk.
    var accessibilityValue: String

    var leftPadding: CGFloat? = nil
    var rightPadding: CGFloat? = nil
    /// What the window keeps this bar clear of on each side, cleared before its padding.
    var sideInsets: ReaderSideInsets = .zero
    var showsComponentSeparators = true
    /// Synthetic bold for a reading font with no bold face (FB-126): the text is drawn
    /// again this far to the right. 0 draws it once.
    var syntheticBoldOffset: CGFloat = 0

    var isEmpty: Bool { slots.allSatisfy(\.isEmpty) }
}

// MARK: - Renderer

/// Draws a bar into a `CGContext`.
///
/// This is the only place a bar is turned into pixels. Paged mode draws it inside
/// `CoreTextPageView.renderPage`, so the bar automatically appears on the live
/// page, on curl back-pages, on cover-transition snapshots and on the auto-read
/// reveal image — all four of those are `PlatformImage`s produced by that one function,
/// which is why a UIKit subview on the page controller would have been invisible
/// on three of them.
enum ReaderBarRenderer {

    /// 0.5pt, matching the SwiftUI bar and legado's `view_book_page.xml`.
    static let dividerHeight: CGFloat = 0.5

    /// legado's floor for a tip row. See `rowHeight`.
    private static let minimumLineHeightMultiple: CGFloat = 1.6

    private static let separator = "·"

    // MARK: Metrics

    /// The height of the bar's text row, dividers excluded.
    ///
    /// Computed rather than the flat 16pt the bars used to assume. The bar's font
    /// is user-adjustable from 8 to 16pt, and a 16pt face does not fit inside a
    /// 16pt row — the descenders were being clipped.
    ///
    /// The floor stays in place even when every slot is empty. A bar that
    /// collapsed to nothing would hand its height to the text area, which
    /// repaginates, which changes what the bar says, which can change its height
    /// again; legado's own Compose port carries the same guard for the same
    /// reason (`legado-upstream/.../PageViewComposable.kt:419`).
    nonisolated static func rowHeight(fontSize: CGFloat) -> CGFloat {
        let size = max(1, fontSize)
        let line = PlatformFont.systemFont(ofSize: size).lineHeight
        return ceil(max(size * minimumLineHeightMultiple, line))
    }

    /// The whole band: text row plus the divider, when one is shown.
    nonisolated static func extent(fontSize: CGFloat, showsDivider: Bool) -> CGFloat {
        rowHeight(fontSize: fontSize) + (showsDivider ? dividerHeight : 0)
    }

    // MARK: Drawing

    /// - Parameters:
    ///   - rect: the whole band, in UIKit coordinates (origin top-left).
    ///   - canvasHeight: height of the surface `ctx` is drawing into, used to flip
    ///     into CoreText's y-up space for text. Same contract as
    ///     `CoreTextPageView.drawBlockRenderableText`.
    nonisolated static func draw(
        _ model: ReaderBarRenderModel,
        in rect: CGRect,
        canvasHeight: CGFloat,
        context ctx: CGContext
    ) {
        guard rect.width > 0, rect.height > 0, !model.isEmpty || model.showsDivider else { return }

        let color = model.color.withAlphaComponent(
            model.color.cgColor.alpha * CGFloat(max(0, min(1, model.opacity)))
        )

        let left = model.sideInsets.left + (model.leftPadding ?? model.horizontalPadding)
        let right = model.sideInsets.right + (model.rightPadding ?? model.horizontalPadding)
        let insetRect = CGRect(x: rect.minX + left, y: rect.minY,
                               width: max(0, rect.width - left - right), height: rect.height)
        var rowRect = insetRect
        if model.showsDivider {
            let dividerRect: CGRect
            switch model.bar {
            case .header:
                dividerRect = CGRect(x: rect.minX, y: rect.maxY - dividerHeight,
                                     width: rect.width, height: dividerHeight)
                rowRect.size.height -= dividerHeight
            case .footer:
                dividerRect = CGRect(x: rect.minX, y: rect.minY,
                                     width: rect.width, height: dividerHeight)
                rowRect.origin.y += dividerHeight
                rowRect.size.height -= dividerHeight
            }
            ctx.setFillColor(color.withAlphaComponent(color.cgColor.alpha * 0.25).cgColor)
            ctx.fill(CGRect(x: insetRect.minX, y: dividerRect.minY, width: insetRect.width, height: dividerHeight))
        }

        let contentRect = rowRect
        guard contentRect.width > 0 else { return }

        let groups = model.slots.map { measure($0, model: model) }
        let origins = slotOrigins(groups.map(\.width), in: contentRect)

        for (index, group) in groups.enumerated() where !group.elements.isEmpty {
            drawGroup(
                group,
                at: origins[index],
                midY: contentRect.midY,
                color: color,
                imageAlpha: CGFloat(max(0, min(1, model.opacity))),
                font: model.font,
                syntheticBoldOffset: model.syntheticBoldOffset,
                canvasHeight: canvasHeight,
                context: ctx
            )
        }
    }

    // MARK: Measurement

    private struct Element {
        enum Content {
            case line(CTLine)
            case progress(Double)
            case image(PlatformImage)
            case battery(level: Double?, isCharging: Bool)
        }
        var content: Content
        var width: CGFloat
        var color: PlatformColor? = nil
    }

    private struct Group {
        var elements: [Element]
        var width: CGFloat
    }

    private nonisolated static func measure(
        _ fields: [ReaderBarRenderModel.Field],
        model: ReaderBarRenderModel
    ) -> Group {
        var elements: [Element] = []
        let bold = model.syntheticBoldOffset
        for (index, field) in fields.enumerated() {
            if index > 0, model.showsComponentSeparators,
               let dot = makeLine(separator, font: model.font, syntheticBoldOffset: bold) {
                elements.append(dot)
            }
            switch field {
            case .text(let value, let color):
                guard !value.isEmpty,
                      let line = makeLine(value, font: model.font, color: color, syntheticBoldOffset: bold)
                else { continue }
                elements.append(line)
            case .progress(let value, let color):
                elements.append(Element(content: .progress(value), width: progressWidth(font: model.font), color: color))
            case .battery(let level, let isCharging, let percentage, let color):
                elements.append(Element(content: .battery(level: level, isCharging: isCharging),
                                        width: batteryWidth(font: model.font), color: color))
                if let percentage, !percentage.isEmpty,
                   let line = makeLine(percentage, font: model.font, color: color, syntheticBoldOffset: bold) {
                    elements.append(line)
                }
            case .image(let image, let percentage, let color):
                let size = imageSize(font: model.font)
                elements.append(Element(content: .image(image), width: size.width))
                if let percentage, !percentage.isEmpty,
                   let line = makeLine(percentage, font: model.font, color: color, syntheticBoldOffset: bold) {
                    elements.append(line)
                }
            }
        }
        guard !elements.isEmpty else { return Group(elements: [], width: 0) }
        let spacing = DSSpacing.readerBarComponentGap * CGFloat(elements.count - 1)
        return Group(elements: elements, width: elements.reduce(0) { $0 + $1.width } + spacing)
    }

    private nonisolated static func makeLine(
        _ text: String,
        font: PlatformFont,
        color: PlatformColor? = nil,
        syntheticBoldOffset: CGFloat
    ) -> Element? {
        guard !text.isEmpty else { return nil }
        let attributed = NSAttributedString(
            string: text,
            // drawLine supplies the resolved reader color and opacity. A fixed
            // foreground attribute overrides that context color in CTLineDraw.
            attributes: [
                .font: font,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
            ]
        )
        let line = CTLineCreateWithAttributedString(attributed)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) + syntheticBoldOffset
        return Element(content: .line(line), width: ceil(width), color: color)
    }

    /// Leading pinned left, trailing pinned right, centre centred — and when they
    /// would collide, laid out left to right so nothing overlaps. The SwiftUI bar
    /// got this from `maxWidth: .infinity` plus a layout priority; here it is
    /// arithmetic.
    private nonisolated static func slotOrigins(
        _ widths: [CGFloat],
        in rect: CGRect
    ) -> [CGFloat] {
        let leading = rect.minX
        let trailing = rect.maxX - widths[2]
        var centre = rect.midX - widths[1] / 2

        let leadingEnd = leading + widths[0] + (widths[0] > 0 ? DSSpacing.sm : 0)
        centre = max(centre, leadingEnd)
        if widths[1] > 0 {
            let centreEnd = centre + widths[1] + DSSpacing.sm
            if centreEnd > trailing, widths[2] > 0 {
                centre = max(leadingEnd, trailing - DSSpacing.sm - widths[1])
            }
        }
        return [leading, centre, trailing]
    }

    private nonisolated static func drawGroup(
        _ group: Group,
        at originX: CGFloat,
        midY: CGFloat,
        color: PlatformColor,
        imageAlpha: CGFloat,
        font: PlatformFont,
        syntheticBoldOffset: CGFloat,
        canvasHeight: CGFloat,
        context ctx: CGContext
    ) {
        var x = originX
        for element in group.elements {
            let elementColor = element.color.map {
                $0.withAlphaComponent($0.cgColor.alpha * imageAlpha)
            } ?? color
            switch element.content {
            case .line(let line):
                drawLine(line, x: x, midY: midY, color: elementColor, font: font,
                         syntheticBoldOffset: syntheticBoldOffset,
                         canvasHeight: canvasHeight, context: ctx)
            case .progress(let value):
                drawProgress(value, x: x, midY: midY, width: element.width,
                             color: elementColor, font: font, context: ctx)
            case .image(let image):
                // Aspect-fit inside the slot the way `.resizable().scaledToFit()`
                // did in the SwiftUI bar: an imported template has its own aspect
                // ratio, and stretching it to the box distorts it.
                let box = CGRect(x: x, y: midY - imageSize(font: font).height / 2,
                                 width: element.width, height: imageSize(font: font).height)
                image.draw(in: aspectFit(image.size, in: box), blendMode: .normal, alpha: imageAlpha)
            case .battery(let level, let isCharging):
                let box = CGRect(x: x, y: midY - imageSize(font: font).height / 2,
                                 width: element.width, height: imageSize(font: font).height)
                ReaderBatteryGlyph.draw(level: level, isCharging: isCharging, in: box,
                                        color: elementColor, context: ctx)
            }
            x += element.width + DSSpacing.readerBarComponentGap
        }
    }

    private nonisolated static func drawLine(
        _ line: CTLine,
        x: CGFloat,
        midY: CGFloat,
        color: PlatformColor,
        font: PlatformFont,
        syntheticBoldOffset: CGFloat,
        canvasHeight: CGFloat,
        context ctx: CGContext
    ) {
        // Centre the cap-to-descender box on the row, not the full line box: a
        // font's leading is asymmetric and centring on it makes the text sit low.
        let baselineY = midY + (font.capHeight / 2)
        ctx.saveGState()
        ctx.setFillColor(color.cgColor)
        ctx.textMatrix = .identity
        ctx.translateBy(x: 0, y: canvasHeight)
        ctx.scaleBy(x: 1, y: -1)
        if syntheticBoldOffset > 0 {
            // The same horizontal double draw `DisplayListDrawer` gives body text. Bar
            // text is translucent (0.45 by default), so the two passes are drawn opaque
            // into one transparency layer and composited at the colour's alpha once —
            // drawn directly, their overlap would come out darker than their edges.
            ctx.setAlpha(color.cgColor.alpha)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.setFillColor(color.withAlphaComponent(1).cgColor)
            for offset in [0, syntheticBoldOffset] {
                ctx.textPosition = CGPoint(x: x + offset, y: canvasHeight - baselineY)
                CTLineDraw(line, ctx)
            }
            ctx.endTransparencyLayer()
        } else {
            ctx.textPosition = CGPoint(x: x, y: canvasHeight - baselineY)
            CTLineDraw(line, ctx)
        }
        ctx.restoreGState()
    }

    private nonisolated static func drawProgress(
        _ value: Double,
        x: CGFloat,
        midY: CGFloat,
        width: CGFloat,
        color: PlatformColor,
        font: PlatformFont,
        context ctx: CGContext
    ) {
        let height = max(2, (font.pointSize / 4).rounded())
        let track = CGRect(x: x, y: midY - height / 2, width: width, height: height)
        let radius = height / 2
        ctx.saveGState()
        ctx.setFillColor(color.withAlphaComponent(color.cgColor.alpha * 0.25).cgColor)
        ctx.addPath(CGPath(roundedRect: track, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.fillPath()
        let filledWidth = width * CGFloat(max(0, min(1, value)))
        if filledWidth > 0 {
            let filled = CGRect(x: track.minX, y: track.minY, width: max(height, filledWidth), height: height)
            ctx.setFillColor(color.cgColor)
            ctx.addPath(CGPath(roundedRect: filled, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.fillPath()
        }
        ctx.restoreGState()
    }

    // MARK: Shared sizing (kept identical to the SwiftUI field view it replaces)

    /// The system battery's slot: as wide as the glyph drawn in it, so it keeps the
    /// same gap to its neighbours as text does. An imported template keeps `imageSize`.
    nonisolated static func batteryWidth(font: PlatformFont) -> CGFloat {
        let box = CGRect(origin: .zero, size: imageSize(font: font))
        return ceil(ReaderBatteryGlyph.geometry(in: box, level: nil, isCharging: false).glyph.width)
    }

    nonisolated static func imageSize(font: PlatformFont) -> CGSize {
        let height = metricLineHeight(font)
        return CGSize(width: height * DSLayout.readerOverlayBatteryAspectRatio, height: height)
    }

    /// The battery and the progress track are sized from the system font at the bar's
    /// point size — the metric `rowHeight` already uses — not from the face the text is
    /// in. A reading font's line box is often far taller than its digits (a CJK face's
    /// commonly is), and sizing from it would grow the battery past the percentage
    /// beside it and the row it sits in. The system font's line height does not vary
    /// with weight, so the default 系統字體 bar measures what it always did.
    private nonisolated static func metricLineHeight(_ font: PlatformFont) -> CGFloat {
        PlatformFont.systemFont(ofSize: font.pointSize).lineHeight
    }

    private nonisolated static func aspectFit(_ size: CGSize, in box: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return box }
        let scale = min(box.width / size.width, box.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(
            x: box.midX - fitted.width / 2,
            y: box.midY - fitted.height / 2,
            width: fitted.width,
            height: fitted.height
        )
    }

    nonisolated static func progressWidth(font: PlatformFont) -> CGFloat {
        min(
            max(
                DSLayout.readerOverlayProgressMinimumWidth,
                metricLineHeight(font) * DSLayout.readerOverlayProgressWidthScale
            ),
            DSLayout.readerOverlayProgressMaximumWidth
        )
    }
}

// MARK: - System battery

/// The system battery as the iOS status bar draws it: a translucent outline and cap,
/// a fill whose width follows the real level, and a bolt inside the body while
/// charging.
///
/// Drawn rather than taken from SF Symbols. The symbols come in quarter steps only
/// (`battery.100` covered every level from 76% to 99%, FB-344), and `battery.100.bolt`
/// puts the bolt outside the body with a different aspect ratio, so the same box
/// fitted a charging battery to a different size from an idle one (FB-340, FB-341).
/// Here the outline depends on the box alone, at the size SF Symbols gives the battery
/// at the bar's point size rather than stretched to the full row height (FB-341).
enum ReaderBatteryGlyph {

    struct Geometry: Equatable {
        /// The whole battery, cap included, centred in the box.
        var glyph: CGRect
        var body: CGRect
        var cap: CGRect
        /// The space the fill can occupy, inside the outline.
        var interior: CGRect
        /// The filled part of `interior`; zero width when the level is unknown or 0.
        var fill: CGRect
        /// Present while charging.
        var bolt: CGRect?
        var outlineWidth: CGFloat
        var cornerRadius: CGFloat
    }

    nonisolated static func geometry(in box: CGRect, level: Double?, isCharging: Bool) -> Geometry {
        let height = min(box.height * DSLayout.readerBatteryGlyphHeightRatio,
                         box.width / DSLayout.readerBatteryGlyphAspectRatio)
        let width = height * DSLayout.readerBatteryGlyphAspectRatio
        let glyph = CGRect(x: box.midX - width / 2, y: box.midY - height / 2, width: width, height: height)

        let capWidth = height * DSLayout.readerBatteryCapWidthRatio
        let capGap = height * DSLayout.readerBatteryCapGapRatio
        let capHeight = height * DSLayout.readerBatteryCapHeightRatio
        let body = CGRect(x: glyph.minX, y: glyph.minY,
                          width: max(0, width - capWidth - capGap), height: height)
        let cap = CGRect(x: body.maxX + capGap, y: glyph.midY - capHeight / 2,
                         width: capWidth, height: capHeight)

        let outline = max(1, height * DSLayout.readerBatteryOutlineWidthRatio)
        let inset = outline + height * DSLayout.readerBatteryFillInsetRatio
        let interior = body.insetBy(dx: min(inset, body.width / 2), dy: min(inset, body.height / 2))
        let fraction = CGFloat(min(max(level ?? 0, 0), 1))
        let fill = CGRect(x: interior.minX, y: interior.minY,
                          width: interior.width * fraction, height: interior.height)

        var bolt: CGRect?
        if isCharging {
            let boltHeight = interior.height * DSLayout.readerBatteryBoltHeightRatio
            let boltWidth = boltHeight * DSLayout.readerBatteryBoltAspectRatio
            bolt = CGRect(x: interior.midX - boltWidth / 2, y: interior.midY - boltHeight / 2,
                          width: boltWidth, height: boltHeight)
        }

        return Geometry(
            glyph: glyph, body: body, cap: cap, interior: interior, fill: fill, bolt: bolt,
            outlineWidth: outline,
            cornerRadius: height * DSLayout.readerBatteryCornerRadiusRatio
        )
    }

    /// Draws into `ctx` in UIKit orientation (y down). `color` already carries the
    /// bar's opacity, as it does for the progress track.
    nonisolated static func draw(
        level: Double?,
        isCharging: Bool,
        in box: CGRect,
        color: PlatformColor,
        context ctx: CGContext
    ) {
        let g = geometry(in: box, level: level, isCharging: isCharging)
        guard g.body.width > 0, g.body.height > 0 else { return }
        let alpha = color.cgColor.alpha
        let opaque = color.withAlphaComponent(1).cgColor

        // One transparency layer at the colour's alpha, so the bolt's knockout clears
        // only the battery's own pixels — never the page drawn underneath it.
        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)

        let outlineColor = color.withAlphaComponent(DSLayout.readerBatteryOutlineOpacity).cgColor
        let half = g.outlineWidth / 2
        let outlineRect = g.body.insetBy(dx: half, dy: half)
        let outlineRadius = max(0, min(g.cornerRadius - half, outlineRect.height / 2, outlineRect.width / 2))
        ctx.setStrokeColor(outlineColor)
        ctx.setLineWidth(g.outlineWidth)
        ctx.addPath(CGPath(roundedRect: outlineRect, cornerWidth: outlineRadius,
                           cornerHeight: outlineRadius, transform: nil))
        ctx.strokePath()

        ctx.setFillColor(outlineColor)
        ctx.addPath(capPath(g.cap))
        ctx.fillPath()

        if g.fill.width > 0 {
            let inset = g.interior.minX - g.body.minX
            let radius = max(0, min(g.cornerRadius - inset, g.fill.height / 2, g.fill.width / 2))
            ctx.setFillColor(opaque)
            ctx.addPath(CGPath(roundedRect: g.fill, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.fillPath()
        }

        if let boltRect = g.bolt {
            let bolt = boltPath(in: boltRect)
            ctx.setBlendMode(.clear)
            ctx.setLineWidth(g.outlineWidth * 1.5)
            ctx.setLineJoin(.round)
            ctx.addPath(bolt)
            ctx.strokePath()
            ctx.setBlendMode(.normal)
            ctx.setFillColor(opaque)
            ctx.addPath(bolt)
            ctx.fillPath()
        }

        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    private nonisolated static func capPath(_ cap: CGRect) -> CGPath {
        // Rounded on the far side only, the way the status bar's terminal is.
        let radius = min(cap.width, cap.height / 2)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: cap.minX, y: cap.minY))
        path.addLine(to: CGPoint(x: cap.maxX - radius, y: cap.minY))
        path.addArc(tangent1End: CGPoint(x: cap.maxX, y: cap.minY),
                    tangent2End: CGPoint(x: cap.maxX, y: cap.midY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: cap.maxX, y: cap.maxY),
                    tangent2End: CGPoint(x: cap.maxX - radius, y: cap.maxY), radius: radius)
        path.addLine(to: CGPoint(x: cap.minX, y: cap.maxY))
        path.closeSubpath()
        return path
    }

    private nonisolated static func boltPath(in rect: CGRect) -> CGPath {
        let points: [(CGFloat, CGFloat)] = [
            (0.62, 0), (0.04, 0.58), (0.46, 0.58), (0.38, 1), (0.96, 0.42), (0.54, 0.42)
        ]
        let path = CGMutablePath()
        path.addLines(between: points.map {
            CGPoint(x: rect.minX + rect.width * $0.0, y: rect.minY + rect.height * $0.1)
        })
        path.closeSubpath()
        return path
    }
}

// MARK: - One page's bars

/// The two bars as they belong to a single page, positioned in that page's own
/// coordinate space.
///
/// Paged mode hands this to `CoreTextPageView.renderPage`, which is what makes the
/// bars part of the page: they turn, curl and slide with it, and the incoming page
/// brings its own — the same thing legado gets for free by putting `ll_header` /
/// `ll_footer` inside `PageView` and snapshotting the whole view.
struct ReaderPageBars: Equatable {
    var header: ReaderBarRenderModel?
    var footer: ReaderBarRenderModel?
    /// Page top edge → header band top edge.
    var headerTopOffset: CGFloat
    /// Page bottom edge → footer band bottom edge.
    var footerBottomOffset: CGFloat
    /// The page carries a bookmark: hang `ReaderBookmarkRibbon` at its top-right.
    ///
    /// Rides with the bars because it needs exactly what they get — drawn into the
    /// page so every turn animation carries it, refreshed on the pages already on
    /// screen without touching the pagination, dropped from baked snapshots when it
    /// changes. A second per-page channel would have duplicated all three.
    var isBookmarked = false

    var isEmpty: Bool { header == nil && footer == nil && !isBookmarked }

    /// The bars a *live* page draws itself: the ribbon there is
    /// `ReaderBookmarkRibbonView`, which animates, so drawing it here as well would
    /// show it twice — and leave a still copy behind while the live one retracts.
    func removingBookmarkRibbon() -> ReaderPageBars {
        var bars = self
        bars.isBookmarked = false
        return bars
    }

    static func extent(of model: ReaderBarRenderModel?) -> CGFloat {
        guard let model else { return 0 }
        return ReaderBarRenderer.extent(
            fontSize: model.font.pointSize,
            showsDivider: model.showsDivider
        )
    }

    /// - Parameter bounds: the page, in UIKit coordinates (origin top-left).
    func draw(in bounds: CGRect, context ctx: CGContext) {
        if isBookmarked {
            ReaderBookmarkRibbon.draw(in: bounds, context: ctx)
        }
        if let header {
            let extent = Self.extent(of: header)
            ReaderBarRenderer.draw(
                header,
                in: CGRect(
                    x: bounds.minX,
                    y: bounds.minY + headerTopOffset,
                    width: bounds.width,
                    height: extent
                ),
                canvasHeight: bounds.height,
                context: ctx
            )
        }
        if let footer {
            let extent = Self.extent(of: footer)
            ReaderBarRenderer.draw(
                footer,
                in: CGRect(
                    x: bounds.minX,
                    y: bounds.maxY - footerBottomOffset - extent,
                    width: bounds.width,
                    height: extent
                ),
                canvasHeight: bounds.height,
                context: ctx
            )
        }
    }
}

// MARK: - Scroll mode geometry

/// How the scrolling text area is cut to make room for the two fixed bars.
///
/// Scroll mode is the one place the bars are *not* part of the page: there is no
/// page, the text runs continuously, and the bars stay put while it moves. legado
/// does this by making its `ContentTextView` a layout sibling constrained between
/// the two dividers, so Android's own child clipping keeps the text out of the tip
/// rows; md3 states it as a policy (`ReaderViewportLayerPolicy`: in scroll mode the
/// background and the chrome belong to the viewport, not the page).
///
/// The band is taken out of the scroll view's *frame*, which is what produces the
/// hard cut — text that scrolls up disappears at the header's lower edge instead of
/// sliding through it. `contentInset` alone only pads the ends of the content; it
/// does not clip, which is why the text used to run straight over the bars.
struct ReaderScrollBarInsets: Equatable {
    /// Screen top edge → header band's lower edge. Clipped away.
    var topBand: CGFloat = 0
    /// Screen bottom edge → footer band's upper edge. Clipped away.
    var bottomBand: CGFloat = 0
    /// 上下邊距, inside what is left.
    var topMargin: CGFloat = 0
    var bottomMargin: CGFloat = 0

    static let zero = ReaderScrollBarInsets()
}
