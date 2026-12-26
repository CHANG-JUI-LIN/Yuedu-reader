import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreText

/// 章節標題的進階樣式 on the browser engine, for a chapter whose title the reader writes
/// (`OnlineChapterHTML`), as the legacy engine set it (`ChapterTitleAttributedBuilder`).
///
/// - A template (the built-in presets, a style switched to 進階樣式 before a design was made, an
///   imported theme's) is HTML: the text stage writes it into the chapter as the title, its 1em
///   the title's 大小 (`ReaderChapterTitleStyleSheet.templateClass`). The engine sets its text,
///   borders and lines as any of the chapter's, vertical text included.
/// - A design of layers keeps the title's text as the chapter's, taking no room and showing
///   nothing, and the reader draws the design in the picture the title starts with
///   (`BrowserAddedPicture.chapterTitle`, `ChapterTitleArtImage`): what searching, selecting and
///   reading aloud find stays the title as written.
enum ChapterTitleArt: Equatable, Sendable {
    /// The template for the page's appearance, `{number}` and `{name}` not yet filled in.
    case template(String)
    /// A design of layers.
    case design

    /// What 章節標題樣式 asks for a chapter's title; nil for the plain title. A template the
    /// title editor's codec does not read (an element or attribute it does not know, a picture
    /// from the web) is left out, logged, and the title is plain: the template's HTML goes into
    /// the chapter, where a remote picture would be fetched with the source's headers.
    static func resolve(_ settings: ReaderRenderSettings) -> ChapterTitleArt? {
        let style = settings.chapterTitleStyle
        guard style.visible, style.advancedCSSEnabled, let design = style.design else { return nil }
        guard design.layers.isEmpty, let source = design.legacySource else { return .design }
        let template = settings.backgroundColor.yd_isDark ? source.dark : source.light
        do {
            try ChapterTitleHTMLCodec.validateLegacy(template)
        } catch {
            AppLogger.render("Chapter title template the browser engine does not set; the title is plain",
                             context: ["error": String(describing: error), "length": "\(template.count)"])
            return nil
        }
        return .template(template)
    }

    /// The title's 進階樣式 for a chapter titled `title`, as its text stage writes it. A design
    /// that does not draw (an asset gone, a version this build does not read) leaves the title
    /// plain, as the legacy engine set it (`ChapterTitleAttributedBuilder.append`): the design is
    /// drawn when the chapter is laid out, and a heading that kept its text hidden would show
    /// nothing.
    @MainActor
    static func drawn(forTitle title: String, settings: ReaderRenderSettings?) async -> ChapterTitleArt? {
        guard let settings, let art = resolve(settings) else { return nil }
        guard art == .design else { return art }
        let converted = title.converted(to: settings.textConversion)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try await plan(title: converted, settings: settings, renderWidth: 1)
            return art
        } catch {
            AppLogger.render("Chapter title design does not draw; the title is plain",
                             context: ["error": String(describing: error), "title": converted])
            return nil
        }
    }

    /// `template` with the title's number and name in it, escaped, as the legacy engine filled it.
    static func filled(_ template: String, title: String) -> String {
        let (number, name) = ChapterTitleSplitter.split(title)
        return template
            .replacingOccurrences(of: "{number}", with: ReaderHTMLUtilities.escapeHTML(number ?? ""))
            .replacingOccurrences(of: "{name}", with: ReaderHTMLUtilities.escapeHTML(name))
    }

    /// The design of the reader's `settings` drawn for `title`, `renderWidth` wide, as the
    /// legacy engine compiled it (`ChapterTitleAttributedBuilder.compileDesignBlock`).
    @MainActor
    static func plan(title: String, settings: ReaderRenderSettings,
                     renderWidth: CGFloat) async throws -> ChapterTitleRenderPlan {
        guard let design = settings.chapterTitleStyle.design else {
            throw ChapterTitleDesignRendererError.invalidCanvasSize
        }
        return try await ChapterTitleDesignRenderer.compile(
            title: title, design: design,
            appearance: settings.backgroundColor.yd_isDark ? .dark : .light,
            writingMode: settings.writingMode, renderWidth: renderWidth, assetStore: .shared,
            cjkTypographyStyle: CJKTypographyStyleResolver.shared.style(
                for: title, book: settings.bookID, conversion: settings.textConversion, declaredLanguage: nil))
    }
}

/// A chapter title's design as a picture the engine lays out at the design's canvas size and
/// draws through `draw(in:)`, which paints the layers (`ChapterTitleCanvasPainter`) instead of
/// a bitmap: drawn sharp at any scale, in a page, a scroll tile or a snapshot.
final class ChapterTitleArtImage: PlatformImage, @unchecked Sendable {
    /// Set once, by the initializer.
    nonisolated(unsafe) private(set) var plan: ChapterTitleRenderPlan?
    nonisolated(unsafe) private(set) var writingMode: ReaderWritingMode = .horizontal
    nonisolated(unsafe) private var canvasSize: CGSize = .zero

    #if canImport(UIKit)
    /// The picture of `plan`; nil for a canvas with no size.
    convenience init?(plan: ChapterTitleRenderPlan, writingMode: ReaderWritingMode) {
        guard plan.canvasSize.width > 0, plan.canvasSize.height > 0,
              let pixel = PlatformImageRenderer.image(size: CGSize(width: 1, height: 1), scale: 1, draw: { _ in }).cgImage
        else { return nil }
        self.init(cgImage: pixel, scale: 1, orientation: .up)
        self.plan = plan
        self.writingMode = writingMode
        canvasSize = plan.canvasSize
    }

    /// The design's canvas, which the engine lays the picture out at: its one transparent pixel
    /// only gives `UIImage` something to hold.
    override var size: CGSize { canvasSize == .zero ? super.size : canvasSize }

    override func draw(in rect: CGRect) {
        guard let plan, let context = UIGraphicsGetCurrentContext() else { return }
        ChapterTitleCanvasPainter.draw(plan, in: rect, writingMode: writingMode, context: context)
    }

    override func draw(in rect: CGRect, blendMode: CGBlendMode, alpha: CGFloat) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.saveGState()
        context.setBlendMode(blendMode)
        context.setAlpha(alpha)
        draw(in: rect)
        context.restoreGState()
    }

    override func draw(at point: CGPoint) {
        draw(in: CGRect(origin: point, size: size))
    }
    #else
    /// The picture of `plan`; nil for a canvas with no size. `NSImage` takes the canvas as its
    /// size, without a bitmap.
    convenience init?(plan: ChapterTitleRenderPlan, writingMode: ReaderWritingMode) {
        guard plan.canvasSize.width > 0, plan.canvasSize.height > 0 else { return nil }
        self.init(size: plan.canvasSize)
        self.plan = plan
        self.writingMode = writingMode
        canvasSize = plan.canvasSize
    }

    override func draw(in rect: CGRect) {
        guard let plan, let context = NSGraphicsContext.current?.cgContext else { return }
        ChapterTitleCanvasPainter.draw(plan, in: rect, writingMode: writingMode, context: context)
    }

    /// What `draw(in:blendMode:alpha:)` calls on the Mac.
    override func draw(in rect: CGRect, from source: CGRect, operation: NSCompositingOperation, fraction: CGFloat,
                       respectFlipped: Bool, hints: [NSImageRep.HintKey: Any]?) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.setAlpha(fraction)
        draw(in: rect)
        context.restoreGState()
    }
    #endif
}
