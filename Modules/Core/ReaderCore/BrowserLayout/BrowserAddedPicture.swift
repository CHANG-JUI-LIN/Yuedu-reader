import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreText

/// A picture the reader adds to a chapter the browser engine lays out: a 段評 bubble or a
/// comment card, from a module (`BrowserChapterAdditions`) or the chapter's source
/// (`OnlineChapterHTML`). Written into the chapter as an `<img>` the package gives no character
/// of the source text (`BrowserAddedContent`), named by a source of `scheme`, and drawn here,
/// one way for both.
enum BrowserAddedPicture: Equatable {
    /// The reader's own bubble with `count` in it, as a module's or a source's `<comment>` count
    /// marker gives it.
    case bubble(count: String, traits: CommentBubbleTraits)
    /// A module's comment card.
    case card(ReviewCardContent)
    /// A source's picture drawn at the text's size (Legado `style:"text"`), `widthEm` wide: a
    /// bubble the reader recognises is drawn by its 段評氣泡 settings, any other picture as it is.
    case sourceBubble(source: String, widthEm: CGFloat)
    /// The chapter's title, as the reader's 進階樣式 design draws it (`ChapterTitleArt.design`).
    case chapterTitle(String)

    /// Sources of added pictures: no publication resource has this scheme.
    nonisolated static let scheme = "yd-added"

    /// The name a chapter's title design is drawn under: one to a chapter.
    nonisolated static let chapterTitleName = "\(scheme):chapter-title"

    /// The name a bubble is drawn under: two paragraphs share one only when they would draw the same.
    nonisolated static func bubbleName(count: String, traits: CommentBubbleTraits) -> String {
        "\(scheme):bubble/\(count.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? count)/\(traits.signature)"
    }

    /// The name a source's `style:"text"` picture is drawn under: its source and width, digested,
    /// so the same picture at the same size is drawn once, in any chapter.
    nonisolated static func sourceBubbleName(source: String, widthEm: CGFloat) -> String {
        // FNV-1a, 64 bits: stable across launches, unlike `Hasher`.
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in (em(widthEm) + "|" + source).utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        return "\(scheme):text-picture/\(String(hash, radix: 16))"
    }

    // MARK: - Markup

    /// `value` in CSS, locale-independent.
    nonisolated static func em(_ value: CGFloat) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), Double(value))
    }

    /// A bubble at the end of its paragraph's text, opening `href`: `widthEm` wide, a full-width
    /// character by 氣泡大小 (`bubbleWidthEm`) unless said otherwise.
    nonisolated static func bubbleMarkup(name: String, href: String?, widthEm: CGFloat = bubbleWidthEm) -> String {
        let image = "<img src=\"\(escaped(name))\" \(BrowserAddedContent.attributeName)"
            + " style=\"width:\(em(widthEm))em;margin-left:0.15em\">"
        guard let href else { return image }
        return "<a href=\"\(escaped(href))\">\(image)</a>"
    }

    /// A card on a block of its own, as wide as the column, its height following the picture's
    /// shape. `attached`: it comments on the paragraph just above it, and hangs from it
    /// (`ReaderStyleSheet.attachedCardClass`).
    nonisolated static func cardMarkup(name: String, href: String?, attached: Bool = false) -> String {
        let image = "<img src=\"\(escaped(name))\" \(BrowserAddedContent.attributeName) style=\"display:block;width:100%\">"
        let cardClass = ReaderStyleSheet.cardClass + (attached ? " " + ReaderStyleSheet.attachedCardClass : "")
        guard let href else { return "<div class=\"\(cardClass)\">\(image)</div>" }
        return "<a href=\"\(escaped(href))\" class=\"\(cardClass)\" style=\"display:block\">\(image)</a>"
    }

    nonisolated static func escaped(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
    }

    // MARK: - Drawing

    /// The picture at the reader's `settings`. `load` reads a source's own picture. On the main
    /// actor, as both resources that draw added pictures are.
    @MainActor
    func image(settings: ReaderRenderSettings, renderWidth: CGFloat,
               load: (String) async -> PlatformImage?) async -> PlatformImage? {
        switch self {
        case .bubble(let count, let traits):
            // As the legacy engine drew a count marker: the text colour, faded.
            return Self.bubbleImage(count: count, traits: traits, pointSize: settings.fontSize,
                                    textColor: settings.textColor.withAlphaComponent(0.55),
                                    pageBackground: settings.backgroundColor)
        case .card(let content):
            let font = PlatformFont(name: UserReaderFontResolver.selectedPostScriptName ?? "", size: settings.fontSize)
                ?? .systemFont(ofSize: settings.fontSize)
            return await ReviewCardRaster.image(card: content, columnWidth: max(1, renderWidth),
                                                reader: .init(font: font, textColor: settings.textColor,
                                                              pageBackground: settings.backgroundColor))
        case .sourceBubble(let source, let widthEm):
            let drawn: PlatformImage?
            if let recognized = CommentBubbleSVGRecognizer.recognize(src: source, svgContent: nil) {
                drawn = CommentBubbleSVGRecognizer.resolvedBubbleImage(
                    src: source, svgContent: nil, pointSize: settings.fontSize, themeTextColor: settings.textColor,
                    pageBackground: settings.backgroundColor, recognizedBubble: recognized)
                    ?? CommentBubbleSVGRecognizer.draw(svg: recognized, pointSize: settings.fontSize,
                                                       themeTextColor: settings.textColor)
            } else {
                drawn = await load(source)
            }
            return drawn.flatMap { Self.centredOnText($0, widthEm: widthEm) }
        case .chapterTitle(let title):
            let converted = title.converted(to: settings.textConversion)
            do {
                let plan = try await ChapterTitleArt.plan(title: converted, settings: settings,
                                                          renderWidth: max(1, renderWidth))
                return ChapterTitleArtImage(plan: plan, writingMode: settings.writingMode)
            } catch {
                AppLogger.render("Chapter title design not drawn",
                                 context: ["error": String(describing: error), "title": converted])
                return nil
            }
        }
    }

    /// How far above the baseline the middle of a line's text is, in ems: where a 段評 bubble is
    /// centred in a chapter document, as the legacy engine centred it.
    nonisolated static let textMiddle: CGFloat = 0.38

    /// A wide `style:"TEXT"` bubble against a narrow one (`ChapterProvider.reviewCharWidth`).
    nonisolated static let wideFactor: CGFloat = 1.5556

    /// The app's own bubble with `count` in it, on a canvas that sets it on the line as a
    /// chapter document does.
    static func bubbleImage(count: String, traits: CommentBubbleTraits = .plain, pointSize: CGFloat,
                            textColor: PlatformColor, pageBackground: PlatformColor) -> PlatformImage? {
        guard let bubble = CommentBubbleSVGRecognizer.commentBadgeImage(
            count: count, traits: traits, pointSize: pointSize, themeTextColor: textColor,
            pageBackground: pageBackground) else { return nil }
        return centredOnText(bubble, widthEm: bubbleWidthEm)
    }

    /// `bubble` without the blank rows over and under its drawing, set so that, drawn `widthEm`
    /// wide, its middle is at the text's. The package puts an inline picture's bottom on the
    /// baseline unless the image says how much of it is below (`withBaselineOffset(fromBottom:)`):
    /// a bubble that reaches under the baseline says so, and one that stands clear of it has the
    /// room under it in the picture.
    static func centredOnText(_ bubble: PlatformImage, widthEm: CGFloat) -> PlatformImage? {
        guard bubble.size.width > 0, bubble.size.height > 0, widthEm > 0 else { return nil }
        let bubble = withoutBlankRows(bubble)
        // The picture is drawn `widthEm` wide, so one em is this many of its points.
        let em = bubble.size.width / widthEm
        let below = bubble.size.height / 2 - textMiddle * em
        if below >= 0 { return bubble.withBaselineOffset(fromBottom: below) }
        let canvas = CGSize(width: bubble.size.width, height: bubble.size.height - below)
        return PlatformImageRenderer.image(size: canvas, scale: bubble.scale) { _ in bubble.draw(at: .zero) }
    }

    /// `image` cut to the rows something is drawn in, at its full width: a source's bubble may
    /// leave a blank band on one side, which would move it off the text's middle and make its
    /// line taller. As it is when nothing is drawn or it has no bitmap.
    /// `keeping`: where something is drawn over the image later (a card's glass), in its points.
    static func withoutBlankRows(_ image: PlatformImage, keeping: [CGRect] = []) -> PlatformImage {
        guard let bitmap = image.platformCGImage, let rows = shownRows(of: image, keeping: keeping), rows.count < bitmap.height,
              let cut = bitmap.cropping(to: CGRect(x: 0, y: rows.lowerBound, width: bitmap.width, height: rows.count))
        else { return image }
        return PlatformImage(cgImage: cut, scale: image.scale, orientation: .up)
    }

    /// The pixel rows from the first to the last that show anything of `image`, or that `keeping`
    /// covers. Nil when there are none, or `image` has no upright bitmap.
    static func shownRows(of image: PlatformImage, keeping: [CGRect] = []) -> Range<Int>? {
        guard let bitmap = image.platformCGImage, image.imageOrientation == .up else { return nil }
        let width = bitmap.width, height = bitmap.height
        var alpha = [UInt8](repeating: 0, count: width * height)
        let drawn = alpha.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
            context.draw(bitmap, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        let kept = keeping.map { Int(($0.minY * image.scale).rounded(.down))..<Int(($0.maxY * image.scale).rounded(.up)) }
        func shows(_ row: Int) -> Bool {
            kept.contains { $0.contains(row) } || alpha[(row * width)..<((row + 1) * width)].contains { $0 > 0 }
        }
        guard drawn, let top = (0..<height).first(where: shows), let bottom = (0..<height).last(where: shows) else { return nil }
        return top..<(bottom + 1)
    }

    /// A bubble's width in ems: a full-width character's, by the reader's 氣泡大小, as in a
    /// chapter document, as the legacy engine sized it.
    nonisolated static var bubbleWidthEm: CGFloat {
        let settings = GlobalSettingsSnapshot.current
        return settings.commentBubbleFollowsSourceSVG ? 1 : min(max(CGFloat(settings.commentBubbleScale), 0.5), 2)
    }
}
