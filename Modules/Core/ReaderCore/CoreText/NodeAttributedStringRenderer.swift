import YueduCoreText
import CoreText
import Foundation
import UIKit
import YueduCoreTextTypography

// MARK: - NodeAttributedStringRenderer
//
// Consumes [RenderableNode] → NSAttributedString.
//
// Design principles:
//   - Pure conversion function, no side effects, no stored state (struct)
//   - Passes "inherited attributes" (font family, size, color) down the tree via RenderContext
//   - Each block node determines its own NSParagraphStyle; inline nodes only modify font/color
//   - `.rawHTML` fallback: displays placeholder in Debug, silently ignored in Release
//   - `.image` enters existing paginator / page view pipeline via RunDelegate placeholder

struct NodeAttributedStringRenderer: Sendable {

    // MARK: - Rendering Config

    struct Config: Sendable {
        let baseFontSize: CGFloat
        let lineHeightMultiple: CGFloat
        let paragraphSpacing: CGFloat
        let letterSpacing: CGFloat
        let textColor: UIColor
        let backgroundColor: UIColor
        let regexHighlightConfiguration: RegexHighlightConfiguration
        let readerStyleAppearance: ReaderStyleAppearance
        let readerStyleAssetRevision: UInt64
        // Chapter title (prepended <h1> by normalizedChapterHTML) — driven by the
        // reader's "顯示標題 / 標題大小 / 上距 / 下距" settings, not the generic
        // heading scale, so those settings actually control the in-content title.
        let chapterTitleVisible: Bool
        let chapterTitleSize: CGFloat
        let chapterTitleTopSpacing: CGFloat
        let chapterTitleBottomSpacing: CGFloat
        /// PostScript name the user explicitly picked for the chapter *name* in
        /// 章節標題樣式. Non-nil only when 跟隨閱讀字體 is off and a font was chosen —
        /// that explicit choice is what licenses overriding the book's own heading
        /// face below. Left nil (the default), EPUB headings keep the publisher's
        /// typography untouched.
        let chapterTitleFontPostScript: String?
        let chapterTitleWeight: ChapterTitleWeight
        let fontFamily: String?
        /// The column the chapter lays out in, from the builder's render size: images, tables and
        /// bubbles size to it. Required — the window the reader is in is the only width there is;
        /// the screen's width is another window's on an iPad, a resized iPhone Duo, or landscape.
        let renderWidth: CGFloat
        /// Available reader content height. EPUB tables use this real page budget when they must
        /// be split into raster attachments; deriving it from width arbitrarily broke medium
        /// tables into adjacent image fragments on the same page.
        let renderHeight: CGFloat?
        /// Called off the main thread, from inside `render`: it must resolve from a value the
        /// chapter owns (`EPUBStyleResolver.RegisteredFonts`), never main-actor state.
        let resolvedFont: (@Sendable ([String], Int, Bool, CGFloat) -> UIFont?)?
        /// Both run on the main actor: the builders that supply them answer from their own
        /// main-actor state (resource provider, image cache, source headers).
        let imageLoader: (@MainActor @Sendable (String) async -> UIImage?)?
        let mediaURLResolver: (@MainActor @Sendable (String) -> String?)?
        /// The chapter's own URL, sent as the `Referer` of an `<iframe>` page the reader loads
        /// (embed players check it, as they do in a browser). nil for EPUB.
        let webEmbedReferer: String?
        let writingMode: ReaderWritingMode
        let baseWritingDirection: NSWritingDirection
        let isBold: Bool
        /// 字重 of the body (`ReaderRenderSettings.fontWeight`); `isBold` is whether it is 600 or more.
        let bodyFontWeight: Int
        /// Center standalone block images that carry no explicit horizontal alignment. Online
        /// web-novel sources (起点/Legado) emit chapter illustrations & 版权页 author photos as bare
        /// `<img>` with no centering CSS but expect them centered, matching the source apps. Left
        /// off for EPUB, whose stylesheets position images themselves.
        let centerStandaloneImages: Bool
        /// 對話氣泡. Applied after every typography pass, so the bubble's own
        /// paragraph indents are the last word on where its text sits.
        let dialogueBubbleStyle: ReaderDialogueBubbleStyle
        /// 繁簡轉換, applied to the rendered text before any pass that reads characters.
        let textConversion: TextConversion
        /// The book, so `CJKTypographyStyleResolver` sets all of it one way.
        let bookID: UUID?
        /// The language the publication declares; it decides CJK typography only when
        /// the text itself shows no script.
        let declaredLanguage: String?
        /// Pixel density the tables, formulas and media placeholders are drawn at: the reader's
        /// window's (`ReaderRenderSettings.displayScale`).
        let displayScale: CGFloat
        /// 套用書本間距. Off, the stylesheet's `line-height` and vertical margins on text blocks
        /// are dropped before rendering, so the reader's 行距／段距 apply everywhere in the
        /// chapter. Only the EPUB builder passes the setting; every other format keeps true.
        let honorsBookSpacing: Bool
        /// 對齊: what a paragraph whose CSS says nothing about `text-align` is set with.
        let bodyAlignment: NSTextAlignment
        /// 段首縮排 in points, for the paragraphs 套用書本間距 off takes from the book.
        let bookSpacingParagraphIndent: CGFloat

        init(
            from settings: ReaderRenderSettings,
            textColor: UIColor? = nil,
            baseFontSize: CGFloat? = nil,
            paragraphSpacing: CGFloat? = nil,
            fontFamily: String? = nil,
            renderWidth: CGFloat,
            renderHeight: CGFloat? = nil,
            resolvedFont: (@Sendable ([String], Int, Bool, CGFloat) -> UIFont?)? = nil,
            imageLoader: (@MainActor @Sendable (String) async -> UIImage?)? = nil,
            mediaURLResolver: (@MainActor @Sendable (String) -> String?)? = nil,
            webEmbedReferer: String? = nil,
            baseWritingDirection: NSWritingDirection = .natural,
            centerStandaloneImages: Bool = false,
            textConversion: TextConversion? = nil,
            declaredLanguage: String? = nil,
            honorsBookSpacing: Bool = true
        ) {
            self.baseFontSize = baseFontSize ?? settings.fontSize
            self.lineHeightMultiple = settings.lineHeightMultiple
            self.paragraphSpacing = paragraphSpacing ?? settings.paragraphSpacing
            self.letterSpacing = settings.letterSpacing
            self.textColor = textColor ?? settings.textColor
            self.backgroundColor = settings.backgroundColor
            self.regexHighlightConfiguration = settings.regexHighlightConfiguration
            self.readerStyleAppearance = settings.readerStyleAppearance
            self.readerStyleAssetRevision = settings.readerStyleAssetRevision
            self.dialogueBubbleStyle = settings.dialogueBubbleStyle
            self.textConversion = textConversion ?? settings.textConversion
            self.bookID = settings.bookID
            self.declaredLanguage = declaredLanguage
            self.displayScale = settings.displayScale
            self.honorsBookSpacing = honorsBookSpacing
            self.bodyAlignment = settings.bodyTextAlignment.nsTextAlignment
            self.bookSpacingParagraphIndent = (baseFontSize ?? settings.fontSize) * settings.firstLineIndentEm
            // EPUB <h1> path: size/spacing/visibility always apply. Font and
            // weight apply only when the user explicitly picked a title font
            // (跟隨閱讀字體 off) — otherwise the publisher's own heading CSS wins,
            // so CSS-heavy EPUBs keep their designed titles. Alignment and the
            // number/name split stay out: an EPUB heading's alignment belongs to
            // the book's stylesheet, and its text is authored, not composed from
            // a TOC entry.
            self.chapterTitleVisible = settings.chapterTitleStyle.visible
            self.chapterTitleSize = settings.chapterTitleStyle.size
            self.chapterTitleTopSpacing = settings.chapterTitleStyle.topSpacing
            self.chapterTitleBottomSpacing = settings.chapterTitleStyle.bottomSpacing
            self.chapterTitleFontPostScript = settings.chapterTitleStyle.nameFontName()
            self.chapterTitleWeight = settings.chapterTitleStyle.weight
            self.fontFamily = fontFamily
            self.renderWidth = renderWidth
            self.renderHeight = renderHeight
            self.resolvedFont = resolvedFont
            self.imageLoader = imageLoader
            self.mediaURLResolver = mediaURLResolver
            self.webEmbedReferer = webEmbedReferer
            self.writingMode = settings.writingMode
            self.baseWritingDirection = baseWritingDirection
            self.isBold = settings.fontWeight >= 600
            self.bodyFontWeight = settings.fontWeight
            self.centerStandaloneImages = centerStandaloneImages
        }
    }

    let config: Config

    // MARK: - Book Spacing

    /// 套用書本間距 off: strips the stylesheet's line height and vertical margins from every
    /// text block, so each falls back to the reader's own 行距／段距 exactly as an unstyled
    /// paragraph does. Done once on the tree, ahead of the walk, so every later pass —
    /// margin collapse, container insets — sees the reader's spacing. Padding and borders
    /// stay: they draw the book's boxes, not the space between paragraphs. Media keep
    /// their margins, which place the picture rather than space the text.
    static func withoutBookSpacing(_ node: RenderableNode, paragraphIndent: CGFloat) -> RenderableNode {
        func withoutBookSpacing(_ node: RenderableNode) -> RenderableNode {
            Self.withoutBookSpacing(node, paragraphIndent: paragraphIndent)
        }
        func strip(_ style: RenderStyle) -> RenderStyle {
            var style = style
            style.lineHeightMultiplier = 1.0
            style.paragraphSpacingBefore = 0
            style.paragraphSpacingAfter = 0
            style.hasExplicitVerticalMargins = false
            return style
        }
        func children(_ nodes: [RenderableNode]) -> [RenderableNode] {
            nodes.map(withoutBookSpacing)
        }
        switch node {
        case let .paragraph(nodes, style):
            // The reader's 段首縮排 too, as `ReaderBookSpacingStyleSheet` sets it on `<p>`.
            var style = strip(style)
            style.textIndent = paragraphIndent
            return .paragraph(children(nodes), style: style)
        case let .heading(nodes, level, style):
            return .heading(children(nodes), level: level, style: strip(style))
        case let .blockquote(nodes):
            return .blockquote(children(nodes))
        case let .listItem(nodes, bullet):
            return .listItem(children(nodes), bullet: bullet)
        case let .block(tag, nodes, style):
            return .block(tag: tag, children: children(nodes), style: strip(style))
        case let .inline(tag, nodes, style):
            return .inline(tag: tag, children: children(nodes), style: strip(style))
        case let .anchor(href, nodes):
            return .anchor(href: href, children: children(nodes))
        case let .ruby(base, text, style):
            return .ruby(base: children(base), text: text, style: strip(style))
        case let .anchorTarget(id, child):
            return .anchorTarget(id: id, child: withoutBookSpacing(child))
        case let .unsupportedInteractive(type, title, nodes, style):
            return .unsupportedInteractive(type: type, title: title, children: children(nodes), style: style)
        case .horizontalRule, .text, .lineBreak, .image, .mathML, .table, .media, .webEmbed,
             .commentBadge, .pageBreak, .rawHTML:
            return node
        }
    }

    // MARK: - Entry Point

    /// Converts a set of top-level nodes into a pageable NSAttributedString.
    ///
    /// Wrapper only: binds the leaf-cost collector for the duration of the render and emits one
    /// `⏱ coreText.document.renderLeaves` line. Stage 0.5 found this call is 85–91% of a heavy
    /// chapter's build time, and its cost is in awaited services rather than the tree walk.
    func render(_ nodes: [RenderableNode]) async -> NSAttributedString {
        let renderStart = SourcePerfTrace.now
        let nodes = config.honorsBookSpacing
            ? nodes
            : nodes.map { Self.withoutBookSpacing($0, paragraphIndent: config.bookSpacingParagraphIndent) }
        // Reuse an already-bound collector rather than shadowing it, so an outer scope (a test,
        // or a nested render) still sees the leaves this call performed.
        let leaves = ReaderDocumentTrace.renderLeaves ?? RenderLeafMetrics()
        let style = cjkTypographyStyle(for: nodes)
        let result = await ReaderDocumentTrace.$renderLeaves.withValue(leaves) {
            await renderTopLevel(nodes, cjkTypographyStyle: style)
        }
        // `walk` is the header total minus the awaited leaves: the tree recursion, attribute
        // construction, CJK typography and margin-collapse passes.
        let walkSeconds = max(0, (SourcePerfTrace.now - renderStart) - leaves.totalSeconds)
        SourcePerfTrace.record(
            "coreText.document.renderLeaves",
            "\(ReaderDocumentTrace.spineTag)nodes=\(nodes.count) chars=\(result.length) "
                + "\(leaves.logDetail) walk=\(String(format: "%.1f", walkSeconds * 1000))ms",
            since: renderStart,
            thresholdMs: 0
        )
        return result
    }

    /// A 段評 bubble for the end of a paragraph that is already set — a module's, added to a
    /// chapter its builder made (`ReaderCommentPieces`) — sized, raised and judged by that
    /// paragraph's text: `font` and `baselineOffset` are its text's, `lineHeight` its fixed line
    /// height. A 來源配置's own bubble, rendered inside the paragraph, has these from the
    /// paragraph's context; this one is given them, so it claims the line its text is centred in
    /// whichever builder set the paragraph (online HTML or plain text, TXT, EPUB with its own
    /// fonts and sizes). Rendered as a top-level node it had the body context's system font and
    /// that font's raise: in any other reader font its claim reached above the text and moved
    /// its line 1–2pt (feedback #249).
    func paragraphCommentBadge(
        count: String,
        reviewURL: String,
        title: String,
        traits: CommentBubbleTraits,
        font: UIFont,
        baselineOffset: CGFloat,
        lineHeight: CGFloat?
    ) async -> NSAttributedString {
        var ctx = RenderContext.makeBody(config: config, cjkTypographyStyle: cjkTypographyStyle(for: []))
        ctx.font = font
        ctx.baselineOffset = baselineOffset
        if let lineHeight, lineHeight > 0 {
            let style = ctx.paragraphStyle.mutableCopy() as! NSMutableParagraphStyle
            style.minimumLineHeight = lineHeight
            style.maximumLineHeight = lineHeight
            ctx.paragraphStyle = style
        }
        return await renderCommentBadge(count: count, reviewURL: reviewURL, title: title, traits: traits, ctx: ctx)
    }

    /// TXT owns paragraph typography; inline nodes reuse the EPUB ruby renderer.
    /// This entry preserves TXT's literal characters and paragraph attributes.
    func renderInlineContent(
        _ nodes: [RenderableNode],
        paragraphAttributes: (String) -> [NSAttributedString.Key: Any]
    ) async -> NSAttributedString {
        let style = cjkTypographyStyle(for: nodes)
        let rendered = NSMutableAttributedString(attributedString:
            await renderInlineChildren(nodes, ctx: RenderContext.makeBody(config: config, cjkTypographyStyle: style)))
        guard rendered.length > 0 else { return rendered }
        var ruby: [(NSRange, Any)] = []
        rendered.enumerateAttribute(HTMLAttributedStringBuilder.rubyAnnotationAttribute,
                                    in: NSRange(location: 0, length: rendered.length)) { value, range, _ in
            if let value { ruby.append((range, value)) }
        }
        let text = rendered.string as NSString
        var cursor = 0
        while cursor < text.length {
            let range = text.paragraphRange(for: NSRange(location: cursor, length: 0))
            rendered.setAttributes(paragraphAttributes(text.substring(with: range)), range: range)
            cursor = NSMaxRange(range)
        }
        for (range, annotation) in ruby {
            rendered.addAttribute(HTMLAttributedStringBuilder.rubyAnnotationAttribute, value: annotation, range: range)
        }
        // After the paragraph attributes, which replace every font.
        SourcePerfTrace.span("cjk.typography.prepare", "txt chars=\(rendered.length)") {
            CJKTypography.apply(to: rendered, style: style, vertical: config.writingMode.isVertical)
        }
        relaxParagraphsContainingRubyAnnotations(rendered)
        return rendered
    }

    /// The book's CJK typography, decided by the text these nodes will show.
    private func cjkTypographyStyle(for nodes: [RenderableNode]) -> CJKTypographyStyle {
        CJKTypographyStyleResolver.shared.style(
            for: CJKTypographyStyleResolver.textSample(from: nodes).converted(to: config.textConversion),
            book: config.bookID,
            conversion: config.textConversion,
            declaredLanguage: config.declaredLanguage
        )
    }

    /// The language `text-emphasis-position: auto` reads: marks go over Japanese and Korean.
    private static func emphasisLanguage(_ style: CJKTypographyStyle) -> String? {
        switch style {
        case .japanese: return "ja"
        case .korean: return "ko"
        default: return nil
        }
    }

    private func renderTopLevel(_ nodes: [RenderableNode], cjkTypographyStyle: CJKTypographyStyle) async -> NSAttributedString {
        let result = NSMutableAttributedString()
        let ctx = RenderContext.makeBody(config: config, cjkTypographyStyle: cjkTypographyStyle)
        let nodesStart = SourcePerfTrace.now
        for node in nodes {
            // A bare `<img>` becomes a TOP-LEVEL `.image` node (the converter never wraps it in a
            // block), so it would otherwise render as an inline attachment, left-aligned. Online
            // sources expect standalone illustrations / 版权页 author photos centered — route them
            // through the block-image path so the centering applies. Inline-sized bubbles
            // (isTextSizedImage) and EPUB (flag off) are untouched.
            if config.centerStandaloneImages,
               let payload = unwrapSingleImage(from: node),
               !payload.style.isTextSizedImage {
                result.append(await renderImageOnlyBlock(
                    payload: payload,
                    blockStyle: payload.style,
                    ctx: ctx,
                    isHeading: false,
                    headingLevel: 0
                ))
                continue
            }
            result.append(await render(node: node, ctx: ctx))
        }
        SourcePerfTrace.record("coreText.document.renderNodes", "nodes=\(nodes.count) chars=\(result.length)", since: nodesStart)
        // Before every pass that reads characters (CJK typography, regex highlight, dialogue
        // bubbles), so they all see the text the reader will.
        config.textConversion.apply(to: result)
        // Curly quotes, set in Georgia, before the CJK pass: a quote next to CJK text then
        // goes with that text's font, as in BrowserAuto, and the spacing between adjacent
        // marks measures the fonts the reader will see.
        let processed = NSMutableAttributedString(attributedString: CJKTypographyProcessor.apply(to: result))
        SourcePerfTrace.span("cjk.typography.prepare", "chars=\(processed.length)") {
            CJKTypography.apply(to: processed, style: cjkTypographyStyle, vertical: config.writingMode.isVertical)
        }
        SourcePerfTrace.span("coreText.document.relaxRuby", "chars=\(processed.length)") {
            relaxParagraphsContainingRubyAnnotations(processed)
        }
        SourcePerfTrace.span("coreText.document.emphasisMarks", "chars=\(processed.length)") {
            ReaderTextEmphasis.applyMarks(to: processed, vertical: config.writingMode.isVertical,
                                          language: Self.emphasisLanguage(cjkTypographyStyle))
        }
        SourcePerfTrace.span("coreText.document.relaxTallRuns", "chars=\(processed.length)") {
            relaxParagraphsContainingTallRuns(processed)
        }
        // The converter flattens body children into top-level nodes, so each block's
        // `renderBlock` collapse only sees its own children. Adjacent TOP-LEVEL blocks
        // (e.g. a narration `<p>` beside a decorated thread `<div>`) never got a collapse
        // pass: the container's collapsible margin stayed folded in its first child's
        // `paragraphSpacingBefore` instead of collapsing with the preceding paragraph.
        // Run one final collapse over the whole chapter (CSS margin-collapse semantics).
        SourcePerfTrace.span("coreText.document.blockSpacing", "chars=\(processed.length)") {
            if !config.writingMode.isVertical {
                collapseAdjacentParagraphSpacing(processed, honorStructuralInsets: true)
            }
            normalizeCompactBlockSpacing(processed)
        }
        if config.regexHighlightConfiguration.isEnabled {
            await ReaderDocumentTrace.measuring("regexPrewarm") {
                await prewarmRegexHighlightAssets()
            }
            do {
                let result = try RegexHighlightEngine.apply(
                    configuration: config.regexHighlightConfiguration,
                    appearance: config.readerStyleAppearance,
                    assetRevision: config.readerStyleAssetRevision,
                    to: processed
                )
                logRegexDiagnostics(result.diagnostics)
            } catch {
                AppLogger.render(
                    "regex highlight apply failed in node renderer",
                    context: ["error": String(describing: error)]
                )
            }
        }
        await applyDialogueBubblesIfNeeded(to: processed)
        return processed
    }

    /// Runs last, after the inline 對話 decoration: a bubble owns its
    /// paragraph's alignment and indents, and re-running any typography pass
    /// afterwards would overwrite them.
    private func applyDialogueBubblesIfNeeded(to processed: NSMutableAttributedString) async {
        let width = config.renderWidth
        guard config.dialogueBubbleStyle.isEnabled, width > 0 else {
            return
        }
        await ReaderStyleAssetStore.shared.prewarmDialogueBubbleAssets(
            style: config.dialogueBubbleStyle
        )
        ReaderDialogueBubbleMarker.apply(
            style: config.dialogueBubbleStyle,
            columnWidth: width,
            bodyFontSize: config.baseFontSize,
            writingMode: config.writingMode,
            to: processed
        )
    }

    private func prewarmRegexHighlightAssets() async {
        await ReaderStyleAssetStore.shared.prewarmRegexHighlightAssets(
            configuration: config.regexHighlightConfiguration,
            appearance: config.readerStyleAppearance
        )
    }

    private func logRegexDiagnostics(_ diagnostics: [RegexHighlightDiagnostic]) {
        for diagnostic in diagnostics {
            AppLogger.render(
                "regex highlight diagnostic in node renderer",
                context: ["diagnostic": String(describing: diagnostic)]
            )
        }
    }

    /// A blank line whose height equals the chapter title's 上距. Prepended
    /// before the title because CoreText ignores `paragraphSpacingBefore` on the
    /// first paragraph of a frame.
    private func titleTopSpacerLine() -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.minimumLineHeight = config.chapterTitleTopSpacing
        para.maximumLineHeight = config.chapterTitleTopSpacing
        return NSAttributedString(
            string: "\n",
            attributes: [
                .font: UIFont.systemFont(ofSize: 1),
                .paragraphStyle: para,
                .foregroundColor: config.textColor,
            ]
        )
    }

    // MARK: - Node Rendering (Recursive)

    private func render(node: RenderableNode, ctx: RenderContext) async -> NSAttributedString {
        switch node {

        // ──────────────── Leaf nodes ────────────────

        case .text(let str):
            // Tag Latin-script runs with their language so CoreText can hyphenate them when the
            // line is justified. CJK runs get their language from CJKTypography.applyFonts.
            var attributes = ReaderHyphenation.tagging(ctx.baseAttributes, forText: str)
            // 縦中横 keeps its characters; the vertical paginator turns the marked runs into
            // cells. One mark per text node, as BrowserAuto combines per node.
            if ctx.textCombineUpright != .none {
                attributes[HTMLAttributedStringBuilder.textCombineUprightAttribute] =
                    TextCombineUprightMark(mode: ctx.textCombineUpright)
            }
            if let emphasis = ctx.textEmphasis {
                attributes[HTMLAttributedStringBuilder.textEmphasisAttribute] = ReaderTextEmphasisMark(emphasis)
            }
            return NSAttributedString(string: str, attributes: attributes)

        case .lineBreak:
            // \u{2028} = Unicode Line Separator (matching HTMLAttributedStringBuilder convention)
            return NSAttributedString(string: "\u{2028}", attributes: ctx.baseAttributes)

        case .horizontalRule(let style):
            var attrs = ctx.baseAttributes
            let resolvedLineWidth = style.borderTopWidth > 0 ? style.borderTopWidth
                : style.borderBottomWidth > 0 ? style.borderBottomWidth
                : style.height.flatMap { $0 > 0 ? $0 : nil }
            if style.borderExplicitlyNone, resolvedLineWidth == nil {
                return horizontalRuleSpacer(attributes: attrs, style: style, ctx: ctx)
            }
            let lineStyle = style.borderTopWidth > 0 ? style.borderTopStyle
                : style.borderBottomWidth > 0 ? style.borderBottomStyle
                : style.borderTopStyle ?? style.borderBottomStyle
            let hrStyle = HTMLAttributedStringBuilder.HRDividerStyle(
                color: style.borderTopColor?.uiColor
                    ?? style.borderBottomColor?.uiColor
                    ?? style.color?.uiColor
                    ?? style.backgroundColor?.uiColor,
                lineWidth: resolvedLineWidth,
                ruleWidth: style.width,
                ruleWidthPercent: style.rawWidthPercent,
                marginLeft: style.marginLeft,
                marginRight: style.marginRight,
                inheritedBlockMarginLeft: ctx.inheritedBlockMarginLeft,
                inheritedBlockMarginRight: ctx.inheritedBlockMarginRight,
                alignment: {
                    switch style.textAlign {
                    case .left: return .left
                    case .center: return .center
                    case .right: return .right
                    case .justify: return .justified
                    case .natural: return .natural
                    }
                }(),
                isHorizontallyCentered: style.isHorizontallyCentered,
                lineDash: Self.hrLineDash(for: lineStyle, lineWidth: resolvedLineWidth ?? 0.5)
            )
            attrs[HTMLAttributedStringBuilder.hrDividerAttribute] = hrStyle
            return horizontalRuleSpacer(attributes: attrs, style: style, ctx: ctx)

        case .pageBreak:
            return HTMLAttributedStringBuilder.makePageBreakMarker(attributes: ctx.baseAttributes)

        case .rawHTML(let html):
            #if DEBUG
            let placeholder = "[rawHTML: \(html.prefix(40))]\n"
            return NSAttributedString(string: placeholder, attributes: ctx.baseAttributes)
            #else
            return NSAttributedString()
            #endif

        // ──────────────── Image (fallback: show alt-text) ────────────────

        case .image(let src, let alt, let style, let svgContent):
            return await renderInlineImage(src: src, alt: alt, style: style, svgContent: svgContent, ctx: ctx)

        case .mathML(let latex, let alt, let style, let displayMode):
            return await ReaderDocumentTrace.measuring("mathml") {
                await renderMathML(latex: latex, alt: alt, style: style, displayMode: displayMode, ctx: ctx)
            }

        case .table(let table, let style):
            return await ReaderDocumentTrace.measuring("table") {
                await renderTable(table, style: style, ctx: ctx)
            }

        case .media(let media, let style):
            return await renderMedia(media, style: style, ctx: ctx)

        case .webEmbed(let embed, let style):
            return await renderWebEmbed(embed, style: style, ctx: ctx)

        case .unsupportedInteractive(let type, let title, let children, let style):
            return await renderUnsupportedInteractive(
                type: type,
                title: title,
                children: children,
                style: style,
                ctx: ctx
            )

        // ──────────────── Paragraph ────────────────

        case .paragraph(let children, let style):
            return await renderBlock(children: children, style: style, ctx: ctx, isHeading: false)

        case .blockquote(let children):
            var style = RenderStyle.none
            style.marginLeft = 20
            style.italic = true
            return await renderBlock(children: children, style: style, ctx: ctx, isHeading: false)

        case .listItem(let children, let bullet):
            let hasBlockChildren = children.contains { child in
                // `.anchorTarget` is an id wrapper, not a node type — unwrap before classifying
                // (see `isBlockLevelChild`).
                var child = child
                if case .anchorTarget(_, let inner) = child { child = inner }
                if case .paragraph = child { return true }
                if case .block = child { return true }
                if case .heading = child { return true }
                if case .blockquote = child { return true }
                return false
            }
            if hasBlockChildren {
                // A structural item (`<li><p>…</p></li>`, e.g. duokan footnotes) renders its
                // children as blocks so the paragraph keeps its own font/line-height/indent.
                // The marker is spliced into the first paragraph: a marker run carrying the
                // outer list context's attributes would force the list's (larger) line box
                // onto the item's first line, and a separate trailing "\n" would add a full
                // blank paragraph after every item.
                let result = NSMutableAttributedString()
                for child in children {
                    result.append(await render(node: child, ctx: ctx))
                }
                guard result.length > 0 else { return result }
                let first = result.attributes(at: 0, effectiveRange: nil)
                var bulletAttrs: [NSAttributedString.Key: Any] = [:]
                bulletAttrs[.font] = first[.font] ?? ctx.font
                bulletAttrs[.foregroundColor] = first[.foregroundColor] ?? ctx.textColor
                if let para = first[.paragraphStyle] {
                    bulletAttrs[.paragraphStyle] = para
                }
                result.insert(NSAttributedString(string: bullet + "\u{2009}", attributes: bulletAttrs), at: 0)
                return result
            }
            let bulletStr = NSAttributedString(string: bullet + "\u{2009}", attributes: ctx.baseAttributes)
            let body = await renderInlineChildren(children, ctx: ctx)
            let result = NSMutableAttributedString()
            result.append(bulletStr)
            result.append(body)
            result.append(NSAttributedString(string: "\n", attributes: ctx.baseAttributes))
            return result

        // ──────────────── Heading ────────────────

        case .heading(let children, let level, let style):
            // "顯示標題" off hides the prepended chapter-title <h1>.
            if level == 1, !config.chapterTitleVisible {
                return NSAttributedString()
            }
            let headingStr = await renderBlock(children: children, style: style, ctx: ctx, isHeading: true, headingLevel: level)
            // 上距: the title is the first paragraph, where CoreText ignores
            // paragraphSpacingBefore — so prepend a fixed-height spacer line.
            if level == 1, config.chapterTitleTopSpacing > 0 {
                let result = NSMutableAttributedString(attributedString: titleTopSpacerLine())
                result.append(headingStr)
                return result
            }
            return headingStr

        // ──────────────── Container ────────────────

        case .block(let tag, let children, let style):
            let rendered = NSMutableAttributedString(
                attributedString: await renderBlock(children: children, style: style, ctx: ctx, isHeading: false)
            )
            addSemanticTagIfNeeded(tag, to: rendered)
            return rendered

        case .inline(let tag, let children, let style):
            let childCtx = applyInlineStyle(style, to: ctx)
            let rendered = await renderInlineChildren(children, ctx: childCtx)
            if isVertical(style), style.isInlineAnnotation {
                CoreTextPaginator.debugVerticalLog("EPUBFLOW render.inlineAnnotation.node renderedLen=\(rendered.length) placeholderFont=\(ctx.font.pointSize) annotationFont=\(childCtx.font.pointSize) preview=\"\(debugTextPreview(rendered.string))\"")
                return makeInlineAnnotationPlaceholder(
                    rendered,
                    placeholderCtx: ctx,
                    annotationCtx: childCtx
                )
            }
            let tagged = NSMutableAttributedString(attributedString: rendered)
            addSemanticTagIfNeeded(tag, to: tagged)
            // Inline element with a border → draw a bordered "chip" around its glyphs (e.g. an
            // `epub:type="pagebreak"` page-number badge). Mirrors the legacy renderNode path.
            if tagged.length > 0, let chip = Self.inlineBorderBoxStyle(for: style) {
                tagged.addAttribute(
                    HTMLAttributedStringBuilder.inlineBorderBoxAttribute,
                    value: chip,
                    range: NSRange(location: 0, length: tagged.length)
                )
            }
            return tagged

        case .anchor(let href, let children):
            var childCtx = ctx
            childCtx.linkHref = href
            let rendered = NSMutableAttributedString(attributedString: await renderInlineChildren(children, ctx: childCtx))
            // Default tap-affordance color only for links the author left untouched (no bold/italic/
            // sized/colored content). `ctx.font` is the inherited base the link's text builds on.
            if !href.isEmpty,
               HTMLAttributedStringBuilder.linkContentIsUnstyled(rendered, baseFont: ctx.font) {
                HTMLAttributedStringBuilder.applyDefaultLinkColor(to: rendered)
            }
            return rendered

        case .commentBadge(let count, let reviewURL, let title, let traits):
            return await renderCommentBadge(count: count, reviewURL: reviewURL, title: title, traits: traits, ctx: ctx)

        case .ruby(let base, let text, let style):
            let childCtx = applyInlineStyle(style, to: ctx)
            // A ruby whose base is one ruby: Aozora's readings on both sides of a word.
            if base.count == 1, case .ruby(let innerBase, let innerText, let innerStyle) = base[0] {
                let rendered = NSMutableAttributedString(attributedString: await renderInlineChildren(
                    innerBase, ctx: applyInlineStyle(innerStyle, to: childCtx)))
                addRubyAnnotation(inner: (innerText, innerStyle.rubyUnder), outer: (text, style.rubyUnder), to: rendered)
                return rendered
            }
            let rendered = NSMutableAttributedString(attributedString: await renderInlineChildren(base, ctx: childCtx))
            addRubyAnnotation(text, under: style.rubyUnder, to: rendered)
            return rendered

        case .anchorTarget(let id, let child):
            let rendered = NSMutableAttributedString(attributedString: await render(node: child, ctx: ctx))
            guard rendered.length > 0 else { return rendered }
            rendered.addAttribute(
                HTMLAttributedStringBuilder.anchorIDAttribute,
                value: id,
                range: NSRange(location: 0, length: min(1, rendered.length))
            )
            return rendered
        }
    }

    private func horizontalRuleSpacer(
        attributes: [NSAttributedString.Key: Any],
        style: RenderStyle,
        ctx: RenderContext
    ) -> NSAttributedString {
        var attrs = attributes
        let fontSize = ctx.font.pointSize
        let hrPara = NSMutableParagraphStyle()
        hrPara.minimumLineHeight = fontSize
        hrPara.maximumLineHeight = fontSize
        hrPara.paragraphSpacingBefore = fontSize * 0.5
        hrPara.paragraphSpacing = fontSize * 0.5
        hrPara.baseWritingDirection = style.baseWritingDirection
        let leftInset = max(0, ctx.inheritedBlockMarginLeft + style.marginLeft)
        let rightInset = max(0, ctx.inheritedBlockMarginRight + style.marginRight)
        hrPara.headIndent = leftInset
        hrPara.firstLineHeadIndent = leftInset
        hrPara.tailIndent = rightInset > 0 ? -rightInset : 0
        attrs[.paragraphStyle] = hrPara
        return NSAttributedString(string: "\n", attributes: attrs)
    }

    private static func hrLineDash(for lineStyle: String?, lineWidth: CGFloat) -> [CGFloat] {
        let width = max(0.5, lineWidth)
        switch lineStyle?.lowercased() {
        case "dashed":
            return [max(3, width * 4), max(2, width * 3)]
        case "dotted":
            return [width, max(width, width * 2)]
        default:
            return []
        }
    }

    // MARK: - Block Rendering

    /// Block-level renderable-node kinds: they terminate the current visual paragraph and
    /// start their own line (drives both container detection and anonymous-block breaks).
    private static func isBlockLevelChild(_ child: RenderableNode) -> Bool {
        switch child {
        case .paragraph, .block, .heading, .blockquote, .listItem, .horizontalRule:
            return true
        case .anchorTarget(_, let inner):
            // An `id` on the element only adds a jump target — it must not change whether the
            // parent sees a block child. Missing this made `<div id="content">` (the container
            // nearly every web-novel source's `#content@html` rule selects) look like an inline-only
            // block, so `applyBlockBreakContinuationIndent` stripped the first-line indent from
            // every paragraph after the first: the chapter rendered flush-left from paragraph two on.
            return isBlockLevelChild(inner)
        default:
            return false
        }
    }

    private func renderBlock(
        children: [RenderableNode],
        style: RenderStyle,
        ctx: RenderContext,
        isHeading: Bool,
        headingLevel: Int = 0
    ) async -> NSAttributedString {
        if let imagePayload = singleImagePayload(from: children) {
            return await renderImageOnlyBlock(
                payload: imagePayload,
                blockStyle: style,
                ctx: ctx,
                isHeading: isHeading,
                headingLevel: headingLevel
            )
        }

        // A CSS-floated *text* block (chat-bubble idiom: `div.se { float:right; ... }` /
        // `div.ot { float:left }`) is not a magazine-style float-around-image (those carry a
        // `FloatPlaceholder`); it is an instant-message bubble. Render it as a width-constrained,
        // side-aligned, colored, rounded box instead of a full-width block. Horizontal only.
        if let side = style.floatSide,
           !isHeading,
           !isVertical(style),
           config.renderWidth > 0 {
            return await renderFloatBubble(children: children, style: style, side: side, ctx: ctx)
        }

        let hasBlockChildren = children.contains(where: Self.isBlockLevelChild)

        // A chat thread wrapper (`div.tk`) holds a stack of floated message bubbles. Its authored
        // 1em margins compound with each bubble's spacing and the surrounding narration — and,
        // unlike a browser, this renderer does not collapse adjacent margins — so threads render far
        // looser than Apple Books / Readest. Detect the wrapper and tighten its own vertical margin.
        let wrapsFloatBubble = style.compactChildBlockSpacing || children.contains { child in
            switch child {
            case .paragraph(_, let s), .block(_, _, let s): return s.floatSide != nil
            default: return false
            }
        }

        var childCtx = applyBlockStyle(style, to: ctx, isHeading: isHeading, headingLevel: headingLevel)
        if wrapsFloatBubble { childCtx.compactBlockSpacing = true }
        if style.backgroundColor != nil
            || style.backgroundImageSource != nil
            || style.borderTopWidth > 0 || style.borderBottomWidth > 0
            || style.borderLeftWidth > 0 || style.borderRightWidth > 0 {
            childCtx.insideDecoratedContainer = true
        }
        let result = NSMutableAttributedString()
        if isVertical(style),
           !hasBlockChildren,
           style.visualOffsetBefore > 0 {
            result.append(verticalInlineSpacer(advance: style.visualOffsetBefore, ctx: childCtx))
        }
        for child in children {
            // A block child after unterminated inline content (a loose `<img>` before a `<p>`,
            // duokan phone-frame idiom) must start its own CoreText paragraph — CoreText applies
            // the paragraph style of the FIRST character to the whole paragraph, so without this
            // break the `<p>` inherits the container's style and loses its own margins/indent.
            // The break is the CSS anonymous-block boundary that would exist in a browser.
            if Self.isBlockLevelChild(child),
               result.length > 0,
               !Self.endsWithLineFeed(result) {
                result.append(NSAttributedString(string: "\n", attributes: childCtx.baseAttributes))
            }
            result.append(await render(node: child, ctx: childCtx))
        }
        // A display:block inline element with a ~1-character width (`span.num { display:block;
        // width:1em; border-radius:3em }` — the chapter-seal idiom) wraps once per character in
        // a browser, forming a vertical capsule. CoreText wraps at the column width, so bake the
        // per-character breaks in; the decoration box then unions the one-char lines.
        var style = style
        if !hasBlockChildren,
           !isVertical(style),
           !isVertical(style),
           applyVerticalSealBreaks(to: result, style: style, font: childCtx.font) {
            // CSS block boxes sit at the left content edge; they do not follow inherited
            // text-align the way this renderer's decoration positioning otherwise does.
            // The decoration box is content-box sized, so fold the horizontal padding in.
            style.textAlign = .left
            style.isHorizontallyCentered = false
            style.width = (style.width ?? 0) + style.paddingLeft + style.paddingRight
        }
        collapseAdjacentParagraphSpacing(
            result,
            honorStructuralInsets: !isVertical(style)
        )
        let contentLength = result.length
        // An empty block (`<div style="clear:both"></div>`, layout-only wrappers) is zero-height
        // in CSS; emitting its trailing newline anyway would fabricate a visible blank paragraph.
        // Keep the anchor line only when the block draws something by itself (a spacer with an
        // explicit height, background, or border).
        if contentLength == 0 {
            let drawsSomething = style.height != nil
                || style.backgroundColor != nil
                || style.backgroundImageSource != nil
                || style.borderTopWidth > 0 || style.borderBottomWidth > 0
                || style.borderLeftWidth > 0 || style.borderRightWidth > 0
            guard drawsSomething else { return result }
        }
        if contentLength > 0 {
            if wrapsFloatBubble {
                markCompactBlockSpacing(
                    result,
                    range: NSRange(location: 0, length: contentLength),
                    reason: "floatThread"
                )
            }
            let backgroundImage = await loadBlockBackgroundImage(for: style)
            if hasBlockChildren {
                applyContainerDecorationAttributes(
                    style: style,
                    to: result,
                    range: NSRange(location: 0, length: contentLength),
                    backgroundImage: backgroundImage
                )
                // The thread wrapper keeps its authored outer margins (`div.tk { margin: 1em }`):
                // the old spacing bloat came from fabricated blank paragraphs (see above), not from
                // the margins themselves. Compact normalization preserves a compact range's first
                // `paragraphSpacingBefore` / last `paragraphSpacing` so this reserve survives.
                reserveContainerInsets(result, style: style)
            } else {
                applyBlockDecorationAttributes(
                    style: style,
                    to: result,
                    range: NSRange(location: 0, length: contentLength),
                    backgroundImage: backgroundImage
                )
            }
        }
        // Apply :first-letter styles to the first typographic letter unit
        if let flSizeMul = style.firstLetterFontSizeMultiplier, result.length > 0 {
            if let flRange = HTMLAttributedStringBuilder.firstLetterRange(in: result.string) {
                let baseFont = result.attribute(.font, at: flRange.location, effectiveRange: nil) as? UIFont ?? childCtx.font
                let flSize = baseFont.pointSize * flSizeMul
                let flWeight = style.firstLetterFontWeight ?? childCtx.fontWeight
                let system = UIFont.systemFont(ofSize: flSize, weight: {
                    switch flWeight {
                    case ..<350: return .regular
                    case 350..<450: return .regular
                    case 450..<550: return .medium
                    case 550..<650: return .semibold
                    case 650..<750: return .bold
                    case 750..<850: return .heavy
                    default: return .black
                    }
                }())
                let flItalic = baseFont.fontDescriptor.symbolicTraits.contains(.traitItalic)
                if flItalic, let desc = system.fontDescriptor.withSymbolicTraits(.traitItalic) {
                    result.addAttribute(.font, value: UIFont(descriptor: desc, size: flSize), range: flRange)
                } else {
                    result.addAttribute(.font, value: system, range: flRange)
                }
                if let flColor = style.firstLetterColor {
                    result.addAttribute(.foregroundColor, value: flColor.uiColor, range: flRange)
                }

                // Relax maximumLineHeight so the first line can grow to fit the large first letter.
                if let para = result.attribute(.paragraphStyle, at: flRange.location, effectiveRange: nil) as? NSParagraphStyle,
                   let mutablePara = para.mutableCopy() as? NSMutableParagraphStyle {
                    let flRequiredHeight = flSize * 0.7
                    if mutablePara.maximumLineHeight > 0 && mutablePara.maximumLineHeight < flRequiredHeight {
                        mutablePara.maximumLineHeight = 0
                        result.addAttribute(.paragraphStyle, value: mutablePara, range: NSRange(location: 0, length: result.length))
                    }
                }
            }
        }

        if !hasBlockChildren {
            applyBlockBreakContinuationIndent(result)
        }
        // Terminate the block's last paragraph — but only when the content doesn't already end
        // with one. Block children each close their own paragraph, so unconditionally appending
        // here gave every closed container an extra empty full-height paragraph, compounding
        // per nesting level (the mysterious gaps after chat threads / callout boxes).
        if !Self.endsWithLineFeed(result) {
            result.append(NSAttributedString(string: "\n", attributes: childCtx.baseAttributes))
        }
        return result
    }

    /// Whether the text already ends a paragraph, read from the last UTF-16 unit.
    ///
    /// Never ask `result.string.hasSuffix("\n")` here: `.string` bridges the whole accumulated
    /// text into a new Swift String (CJK transcodes through `_fromLargeUTF8Repairing`), and
    /// `renderBlock` asks before every block child — O(children × length). An online chapter
    /// whose body is one `<div>` of thousands of `<p>` spent 90 s of main-thread CPU there
    /// (Crashlytics 7fa0d0f7). Unlike the grapheme-based `hasSuffix`, this also counts a
    /// trailing `\r\n` as terminated, which is what CoreText does too.
    private static func endsWithLineFeed(_ text: NSMutableAttributedString) -> Bool {
        text.length > 0 && text.mutableString.character(at: text.length - 1) == 0x0A
    }

    /// Splits a short single-line text run into one-character paragraphs — the vertical
    /// chapter-seal idiom (`span.num { display:block; width:1em; border:…; border-radius:3em }`).
    /// A browser wraps the 1em box once per character; CoreText wraps at the column width, so
    /// the breaks are baked in here and the block decoration box unions the one-char lines.
    /// Returns true when the transform applied.
    private func applyVerticalSealBreaks(
        to result: NSMutableAttributedString,
        style: RenderStyle,
        font: UIFont
    ) -> Bool {
        guard let width = style.width, width > 0, width <= font.pointSize * 1.8,
              style.borderRadius > 0,
              result.length > 0,
              !result.string.contains("\u{FFFC}")
        else {
            return false
        }
        let trimmed = result.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 1, trimmed.count <= 8, !trimmed.contains(where: \.isNewline) else {
            return false
        }

        let ns = result.string as NSString
        var pieces: [NSAttributedString] = []
        var idx = 0
        while idx < ns.length {
            let charRange = ns.rangeOfComposedCharacterSequence(at: idx)
            idx = charRange.location + charRange.length
            let piece = result.attributedSubstring(from: charRange)
            guard !piece.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            pieces.append(piece)
        }
        guard pieces.count > 1 else { return false }

        let rebuilt = NSMutableAttributedString()
        for (index, piece) in pieces.enumerated() {
            if index > 0 {
                rebuilt.append(NSAttributedString(
                    string: "\n",
                    attributes: piece.attributes(at: 0, effectiveRange: nil)
                ))
            }
            rebuilt.append(piece)
        }

        // Seal lines are flush-left (inset by the seal's own padding), unindented, and
        // internally unspaced; only the seal's outer margins on the first/last line survive.
        let nsRebuilt = rebuilt.string as NSString
        var location = 0
        while location < nsRebuilt.length {
            let paraRange = nsRebuilt.paragraphRange(for: NSRange(location: location, length: 0))
            location = max(NSMaxRange(paraRange), location + 1)
            guard paraRange.length > 0,
                  let para = (rebuilt.attribute(.paragraphStyle, at: paraRange.location, effectiveRange: nil)
                    as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
            else { continue }
            para.alignment = .left
            para.firstLineHeadIndent = style.paddingLeft
            para.headIndent = style.paddingLeft
            para.tailIndent = 0
            if paraRange.location > 0 { para.paragraphSpacingBefore = 0 }
            if NSMaxRange(paraRange) < nsRebuilt.length { para.paragraphSpacing = 0 }
            rebuilt.addAttribute(.paragraphStyle, value: para, range: paraRange)
        }
        result.setAttributedString(rebuilt)
        return true
    }

    /// A block-level `<br>` injects a hard "\n" inside the paragraph's content. CoreText treats
    /// the following text as a new paragraph, which would re-apply the first-line indent; the
    /// legacy pipeline rendered such continuations flush with the body, so drop the indent here.
    private func applyBlockBreakContinuationIndent(_ output: NSMutableAttributedString) {
        guard output.length > 0, output.string.contains("\n") else { return }
        let ns = output.string as NSString
        var location = 0
        var isFirstParagraph = true
        while location < ns.length {
            let paragraphRange = ns.paragraphRange(for: NSRange(location: location, length: 0))
            defer {
                location = paragraphRange.location + max(paragraphRange.length, 1)
                isFirstParagraph = false
            }
            guard !isFirstParagraph, paragraphRange.length > 0 else { continue }
            guard let style = output.attribute(
                .paragraphStyle,
                at: paragraphRange.location,
                effectiveRange: nil
            ) as? NSParagraphStyle,
                style.firstLineHeadIndent != style.headIndent
            else { continue }
            let continuation = style.mutableCopy() as! NSMutableParagraphStyle
            continuation.firstLineHeadIndent = style.headIndent
            output.addAttribute(.paragraphStyle, value: continuation, range: paragraphRange)
        }
    }

    // MARK: - Inline Children

    private func renderInlineChildren(_ children: [RenderableNode], ctx: RenderContext) async -> NSAttributedString {
        let result = NSMutableAttributedString()
        for child in children {
            result.append(await render(node: child, ctx: ctx))
        }
        return result
    }

    /// Builds an inline-chip style from an inline element's border, or nil when it has none.
    /// Sides are tracked individually: a bottom-only border (`.underline { border-bottom: 1px
    /// dashed }`) must render as an underline, not as a closed box around every line fragment.
    private static func inlineBorderBoxStyle(for style: RenderStyle) -> HTMLAttributedStringBuilder.InlineBorderBoxStyle? {
        func hasEdge(_ width: CGFloat, _ lineStyle: String?) -> Bool {
            width > 0 && lineStyle != "none" && lineStyle != "hidden"
        }
        typealias Edges = HTMLAttributedStringBuilder.InlineBorderBoxStyle.Edges
        var edges: Edges = []
        if hasEdge(style.borderTopWidth, style.borderTopStyle) { edges.insert(.top) }
        if hasEdge(style.borderBottomWidth, style.borderBottomStyle) { edges.insert(.bottom) }
        if hasEdge(style.borderLeftWidth, style.borderLeftStyle) { edges.insert(.left) }
        if hasEdge(style.borderRightWidth, style.borderRightStyle) { edges.insert(.right) }
        if edges.isEmpty, style.backgroundColor == nil { return nil }

        // Color / width / line-style come from the first side that actually has a border,
        // so a bottom-only rule isn't misread through absent sides.
        let sides: [(Edges, CGFloat, RenderColor?, String?)] = [
            (.top, style.borderTopWidth, style.borderTopColor, style.borderTopStyle),
            (.bottom, style.borderBottomWidth, style.borderBottomColor, style.borderBottomStyle),
            (.left, style.borderLeftWidth, style.borderLeftColor, style.borderLeftStyle),
            (.right, style.borderRightWidth, style.borderRightColor, style.borderRightStyle)
        ]
        let present = sides.first { edges.contains($0.0) }
        let borderWidth = present?.1 ?? 0
        let borderColor = (present?.2 ?? style.color)?.uiColor ?? .label
        let dash = borderDashPattern(lineStyle: present?.3, borderWidth: borderWidth)
        return HTMLAttributedStringBuilder.InlineBorderBoxStyle(
            borderColor: borderColor,
            borderWidth: borderWidth,
            cornerRadius: style.borderRadius,
            fillColor: style.backgroundColor?.uiColor,
            paddingHorizontal: max(style.paddingLeft, style.paddingRight),
            paddingVertical: max(style.paddingTop, style.paddingBottom),
            edges: edges,
            dash: dash
        )
    }

    /// CGContext dash lengths for a CSS `border-style` keyword; empty = solid.
    private static func borderDashPattern(lineStyle: String?, borderWidth: CGFloat) -> [CGFloat] {
        switch lineStyle?.lowercased() {
        case "dashed":
            return [max(3, borderWidth * 4), max(2, borderWidth * 3)]
        case "dotted":
            return [max(1, borderWidth), max(1, borderWidth * 2)]
        default:
            return []
        }
    }

    // MARK: - Apply Block Style to Context

    private func applyBlockStyle(
        _ style: RenderStyle,
        to ctx: RenderContext,
        isHeading: Bool,
        headingLevel: Int = 0
    ) -> RenderContext {
        var newCtx = ctx
        newCtx.textCombineUpright = style.textCombineUpright

        // ── Font size ──
        // The heading scale is the app's own for unstyled headings; a size the book's CSS
        // sets wins, as in the browser engine (青空文庫's 中見出し is 1.125rem on an h4).
        let sizeMultiplier: CGFloat
        if isHeading, headingLevel > 1, style.hasAuthoredFontSize {
            sizeMultiplier = style.fontSizeMultiplier
        } else if isHeading {
            switch headingLevel {
            case 1:  sizeMultiplier = 2.0
            case 2:  sizeMultiplier = 1.5
            case 3:  sizeMultiplier = 1.25
            case 4:  sizeMultiplier = 1.1
            case 5:  sizeMultiplier = 1.0
            default: sizeMultiplier = 0.9
            }
        } else {
            sizeMultiplier = style.fontSizeMultiplier
        }
        // The chapter title is the prepended <h1>; honor the reader's explicit
        // absolute title size instead of the generic heading scale.
        let newSize = (isHeading && headingLevel == 1)
            ? config.chapterTitleSize
            : ctx.baseSize * sizeMultiplier

        // ── Weight and italic ──
        let families = style.fontFamilies.isEmpty ? ctx.fontFamilies : style.fontFamilies
        let bold = isHeading || style.bold
        let weight = bold ? max(style.fontWeight, 700) : max(style.fontWeight, ctx.fontWeight)
        let italic = style.italic
        var resolvedWeight = weight
        if isHeading, headingLevel == 1, let titleFontPostScript = config.chapterTitleFontPostScript {
            // The user picked an explicit chapter-title font in 章節標題樣式; honour
            // it here so EPUB titles match the TXT / online ones instead of
            // silently keeping the book's (or reader's) body face. Fallbacks are
            // re-attached so a title with rare CJK glyphs still composes.
            newCtx.font = addFontFallbacks(
                to: UserReaderFontResolver.titleFont(
                    size: newSize,
                    weight: config.chapterTitleWeight,
                    postScriptName: titleFontPostScript
                ),
                size: newSize
            )
            // Headings otherwise force weight >= 700, which would synthesise bold
            // over a title the user set to 細體/常規.
            resolvedWeight = config.chapterTitleWeight.cssWeight
        } else {
            newCtx.font = makeFont(families: families, size: newSize, weight: weight, italic: italic)
        }
        newCtx.fontFamilies = families
        newCtx.fontWeight = resolvedWeight
        if style.lineHeightMultiplier > 1.0 {
            newCtx.lineHeightMultiple = style.lineHeightMultiplier
        }

        // ── Color ──
        if let c = style.color { newCtx.textColor = c.uiColor; newCtx.hasCSSColor = true }
        if let c = style.darkColor { newCtx.darkCSSColor = c.uiColor }

        // ── Paragraph Style ──
        let para = NSMutableParagraphStyle()
        let lineBoxHeight = targetLineHeight(ctx: newCtx)
        para.minimumLineHeight = lineBoxHeight
        para.maximumLineHeight = lineBoxHeight
        let defaultParagraphSpacing = isHeading ? config.paragraphSpacing * 0.6 : config.paragraphSpacing
        let resolvedParagraphSpacing: CGFloat
        if ctx.compactBlockSpacing {
            resolvedParagraphSpacing = 0
        } else if style.paragraphSpacingAfter != 0 {
            resolvedParagraphSpacing = style.paragraphSpacingAfter
        } else if ctx.insideDecoratedContainer && style.hasExplicitVerticalMargins {
            // Inside a decorated box the author's explicit `margin: 0` wins over the reader's
            // default paragraph spacing (`.sys p { margin: 0 }` — the pill's lines sit snug).
            resolvedParagraphSpacing = 0
        } else {
            resolvedParagraphSpacing = defaultParagraphSpacing
        }
        para.paragraphSpacing = isVertical(style)
            ? min(resolvedParagraphSpacing, newCtx.font.pointSize)
            : resolvedParagraphSpacing + style.paddingBottom
        // In vertical mode, CSS margin-top (→ paragraphSpacingBefore) adds space
        // in the block-progression direction (right-to-left for vertical-rl).
        // Large values (e.g. 10em on .normalp1) were authored for horizontal layout
        // and would push content off-screen; cap at 1em to prevent this.
        if isVertical(style) {
            para.paragraphSpacingBefore = 0
        } else {
            let resolvedParagraphSpacingBefore = ctx.compactBlockSpacing
                ? min(max(0, style.paragraphSpacingBefore), ctx.baseSize * 0.15)
                : style.paragraphSpacingBefore
            para.paragraphSpacingBefore = resolvedParagraphSpacingBefore + style.paddingTop
        }
        // Chapter-title <h1> uses the reader's explicit 下距 setting. 上距 can't
        // use paragraphSpacingBefore (CoreText ignores it on the first paragraph),
        // so it is added as a spacer line in the `.heading` case instead.
        if isHeading, headingLevel == 1 {
            para.paragraphSpacingBefore = 0
            para.paragraphSpacing = config.chapterTitleBottomSpacing
        }
        let cumulativeMarginLeft = ctx.inheritedBlockMarginLeft + style.marginLeft
        let cumulativeMarginRight = ctx.inheritedBlockMarginRight + style.marginRight
        let structuralLeft = cumulativeMarginLeft + style.borderLeftWidth + style.paddingLeft
        let structuralRight = cumulativeMarginRight + style.borderRightWidth + style.paddingRight
        // A fixed-width block with `margin: auto` centers within the containing block's CONTENT
        // box (after inherited padding/margins), not the full render width — centering against
        // renderWidth and then ALSO adding the inherited insets would double-count them.
        let widthInset: CGFloat
        if style.isHorizontallyCentered, let blockWidth = style.width, blockWidth > 0 {
            let renderWidth = config.renderWidth
            let contentBoxWidth = max(blockWidth, renderWidth - structuralLeft - structuralRight)
            widthInset = max(0, (contentBoxWidth - blockWidth) / 2)
        } else {
            widthInset = 0
        }
        let leftInset = structuralLeft + widthInset
        let rightInset = structuralRight + widthInset
        let rtlRightAligned = style.baseWritingDirection == .rightToLeft
            && (style.textAlign == .right || style.textAlign == .natural)
            && !isVertical(style)
        if rtlRightAligned {
            // CoreText double-counts a negative tailIndent on the leading (right) edge of
            // RTL right-aligned text, over-insetting it. Carry the right margin in headIndent
            // (the leading inset) and leave tailIndent at 0. See HTMLAttributedStringBuilder.
            // Only for right/natural alignment — centered/justified need symmetric indents.
            para.headIndent = rightInset
            para.firstLineHeadIndent = rightInset + style.textIndent
            para.tailIndent = 0
        } else {
            para.firstLineHeadIndent = leftInset + style.textIndent
            para.headIndent = leftInset
            // `max-inline-size` ends the line that far from the head indent. It is carried as
            // a wider right inset rather than a positive tail indent, because the line drawer
            // and the decoration boxes read the paragraph's end from a negative one. The inline
            // extent is the page's height in vertical writing, where lines run top to bottom.
            var tailInset = rightInset
            if let maxInlineSize = style.maxInlineSize,
               let inlineExtent = isVertical(style) ? config.renderHeight : Optional(config.renderWidth) {
                tailInset = max(tailInset, inlineExtent - leftInset - maxInlineSize)
            }
            para.tailIndent = tailInset > 0 ? -tailInset : 0
        }

        // Unspecified CSS text-align (.natural) takes the reader's 對齊 — full justification unless
        // the reader chose otherwise, the same thing Readest / Apple Books do by force-injecting
        // `text-align: justify`. Explicit CSS left/center/right/justify still win. RTL "natural"
        // keeps the right-alignment resolved just above (other scripts come later). Single-line and
        // paragraph-last lines are never stretched — that's enforced in the horizontal line drawer —
        // so headings, captions and hard-wrapped code stay ragged automatically.
        para.alignment = (style.textAlign == .natural && !rtlRightAligned)
            ? config.bodyAlignment
            : nsTextAlignment(from: style.textAlign)
        para.hyphenationFactor = ReaderHyphenation.factor
        para.baseWritingDirection = style.baseWritingDirection
        newCtx.paragraphStyle = para
        newCtx.baselineOffset = ReaderTypographyCorrection.baselineOffset(
            font: newCtx.font,
            targetLineHeight: para.minimumLineHeight
        )

        if !style.textDecorations.isEmpty { newCtx.textDecorations = style.textDecorations }
        if let emphasis = style.textEmphasis { newCtx.textEmphasis = emphasis }
        // Accumulate the parent content box for nested child blocks. CoreText has one frame, so
        // child paragraph indents must inherit not only authored margins, but also the centering
        // inset created by width:auto margins plus border/padding. Otherwise a `width:80%`
        // decorated container can draw correctly while its nested `<p>` still lays out against the
        // full page column and spills through the border.
        newCtx.inheritedBlockMarginLeft = leftInset
        newCtx.inheritedBlockMarginRight = rightInset

        return newCtx
    }

    // MARK: - Apply Inline Style to Context

    private func applyInlineStyle(_ style: RenderStyle, to ctx: RenderContext) -> RenderContext {
        var ctx = ctx
        ctx.textCombineUpright = style.textCombineUpright
        guard style.bold || style.italic || style.color != nil || !style.fontFamilies.isEmpty
                || !style.textDecorations.isEmpty || style.textEmphasis != nil || style.fontSizeMultiplier != 1.0
                || style.ssmlIPA != nil || style.verticalAlign != .baseline else { return ctx }
        var newCtx = ctx
        let families = style.fontFamilies.isEmpty ? ctx.fontFamilies : style.fontFamilies
        let bold = style.bold || ctx.font.isBold
        let weight = bold ? max(style.fontWeight, max(ctx.fontWeight, 700)) : max(style.fontWeight, ctx.fontWeight)
        let fontSize = style.fontSizeMultiplier != 1.0
            ? ctx.font.pointSize * style.fontSizeMultiplier
            : ctx.font.pointSize
        newCtx.font = makeFont(families: families, size: fontSize, weight: weight, italic: style.italic || ctx.font.isItalic)
        newCtx.fontFamilies = families
        newCtx.fontWeight = weight
        if let c = style.color { newCtx.textColor = c.uiColor; newCtx.hasCSSColor = true }
        if let c = style.darkColor { newCtx.darkCSSColor = c.uiColor }
        if !style.textDecorations.isEmpty { newCtx.textDecorations = style.textDecorations }
        if let emphasis = style.textEmphasis { newCtx.textEmphasis = emphasis }
        if let ipa = style.ssmlIPA { newCtx.ipaPronunciation = ipa }
        // `super` and `sub` move the baseline by the parent's size, as WebKit does. Up is right of
        // a vertical line, where Core Text turns the offset with the glyphs.
        switch style.verticalAlign {
        case .superscript: newCtx.baselineOffset += VerticalAlignShift.superscript(parentFontSize: ctx.font.pointSize)
        case .subscript: newCtx.baselineOffset -= VerticalAlignShift.subscript(parentFontSize: ctx.font.pointSize)
        case .baseline: break
        }
        return newCtx
    }

    // MARK: - Line Height Calculation

    private func targetLineHeight(ctx: RenderContext) -> CGFloat {
        ReaderTypographyCorrection.targetLineHeight(
            font: ctx.font,
            fontSize: ctx.font.pointSize,
            lineHeightMultiple: ctx.lineHeightMultiple
        )
    }

    // MARK: - Font

    private func makeFont(families: [String], size: CGFloat, weight: Int, italic: Bool) -> UIFont {
        var font = makeFontResolved(families: families, size: size, weight: weight, italic: italic)
        // Synthetic italic: like the legacy builder, when CSS asks for italic but the resolved face
        // has no italic variant (embedded EPUB fonts often ship only an upright file), bake the slant
        // into the font matrix. CoreText's CTFrameDraw ignores the `.obliqueness` attribute, so the
        // shear has to live in the font itself — otherwise the italic silently renders flat here.
        if italic && !font.fontDescriptor.symbolicTraits.contains(.traitItalic) {
            font = HTMLAttributedStringBuilder.synthesizedObliqueFont(from: font)
        }
        return font
    }

    private func makeFontResolved(families: [String], size: CGFloat, weight: Int, italic: Bool) -> UIFont {
        let requested = weight >= 600 || config.isBold ? max(weight, 700) : weight
        // 字重 moves every face the chapter asks for, authored weights keeping their distance.
        let shifted = ReaderBodyFontWeight.shifted(requested, body: config.bodyFontWeight)
        let bold = shifted >= 600
        let candidateFamilies = families + (config.fontFamily.map { [$0] } ?? [])
        if let resolved = config.resolvedFont?(candidateFamilies, shifted, italic, size) {
            return addFontFallbacks(to: resolved, size: size)
        }

        for family in candidateFamilies {
            let trimmed = family.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "'\"")))
            guard !trimmed.isEmpty else { continue }
            if let font = UIFont(name: trimmed, size: size) {
                let withTraits = applyTraits(to: font, bold: bold, italic: italic, size: size)
                let descriptor = withTraits.fontDescriptor.addingAttributes(NodeAttributedStringRenderer.cascadeAttributes(size: size))
                return addFontFallbacks(to: UIFont(descriptor: descriptor, size: size), size: size)
            }
        }

        let systemWeight = ReaderBodyFontWeight.uiFontWeight(shifted)
        if bold && italic {
            let system = UIFont.systemFont(ofSize: size, weight: systemWeight)
            var traits = system.fontDescriptor.symbolicTraits
            traits.insert(.traitItalic)
            if let descriptor = system.fontDescriptor.withSymbolicTraits(traits) {
                return UIFont(descriptor: descriptor.addingAttributes(NodeAttributedStringRenderer.cascadeAttributes(size: size)), size: size)
            }
            return UIFont(descriptor: system.fontDescriptor.addingAttributes(NodeAttributedStringRenderer.cascadeAttributes(size: size)), size: size)
        } else if bold {
            return UIFont(descriptor: UIFont.systemFont(ofSize: size, weight: systemWeight).fontDescriptor.addingAttributes(NodeAttributedStringRenderer.cascadeAttributes(size: size)), size: size)
        } else if italic {
            return UIFont(descriptor: UIFont.italicSystemFont(ofSize: size).fontDescriptor.addingAttributes(NodeAttributedStringRenderer.cascadeAttributes(size: size)), size: size)
        } else {
            return UIFont(descriptor: UIFont.systemFont(ofSize: size, weight: systemWeight).fontDescriptor.addingAttributes(NodeAttributedStringRenderer.cascadeAttributes(size: size)), size: size)
        }
    }

    private func applyTraits(to font: UIFont, bold: Bool, italic: Bool, size: CGFloat) -> UIFont {
        var traits = font.fontDescriptor.symbolicTraits
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        if let descriptor = font.fontDescriptor.withSymbolicTraits(traits) {
            return UIFont(descriptor: descriptor, size: size)
        }
        // Font doesn't support requested traits natively — use synthetic bold/italic
        var desc = font.fontDescriptor
        if bold {
            let attrs: [UIFontDescriptor.AttributeName: Any] = [
                .traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.bold]
            ]
            desc = desc.addingAttributes(attrs)
        }
        if italic {
            let obliqued = HTMLAttributedStringBuilder.synthesizedObliqueFont(from: UIFont(descriptor: desc, size: size))
            desc = obliqued.fontDescriptor
        }
        return UIFont(descriptor: desc.addingAttributes(NodeAttributedStringRenderer.cascadeAttributes(size: size)), size: size)
    }

    private static func cascadeAttributes(size: CGFloat) -> [UIFontDescriptor.AttributeName: Any] {
        ReaderFontCascade.attributes(size: size)
    }

    private func addFontFallbacks(to font: UIFont, size: CGFloat) -> UIFont {
        ReaderFontCascade.preservingPrimary(font, size: size)
    }

    // MARK: - Images / Block Decoration

    private struct SingleImagePayload {
        let src: String
        let alt: String
        let style: RenderStyle
        let anchorID: String?
        let href: String?
        let svgContent: String?
    }

    private struct ImageMetrics {
        let drawWidth: CGFloat
        let drawHeight: CGFloat
        let totalWidth: CGFloat
        let ascent: CGFloat
        let descent: CGFloat
    }

    /// Renders a paragraph-review (段評) count bubble as an inline image attachment.
    /// The placeholder carries `internalLinkAttribute = reviewURL` so both the paged
    /// (attachment hit-test) and scroll (link hit-test) tap paths can recognize it.
    private func renderCommentBadge(
        count: String,
        reviewURL: String,
        title: String,
        traits: CommentBubbleTraits,
        ctx: RenderContext
    ) async -> NSAttributedString {
        let badgeColor = ctx.textColor.withAlphaComponent(0.55)
        // `<comment>` carries no source SVG, but it is still a paragraph-review bubble. Route it
        // through the reader's SVG pipeline so built-in/custom bubble styles apply consistently
        // to sources such as 起點 that emit count markers instead of SVG images. Do not hide a
        // broken SVG template by silently switching to a second rendering implementation.
        guard let image = CommentBubbleSVGRecognizer.commentBadgeImage(
            count: count,
            traits: traits,
            pointSize: ctx.font.pointSize,
            themeTextColor: badgeColor,
            pageBackground: config.backgroundColor
        ) else {
            AppLogger.render("comment badge SVG template failed", context: [
                "count": count,
                "pointSize": ctx.font.pointSize
            ])
            return NSAttributedString()
        }
        var style = RenderStyle.none
        style.isTextSizedImage = true
        let settings = GlobalSettingsSnapshot.current
        style.width = textSizedImageWidth(
            style: style,
            font: ctx.font,
            scale: settings.commentBubbleFollowsSourceSVG ? 1 : CGFloat(settings.commentBubbleScale)
        )
        let placeholder = NSMutableAttributedString(
            attributedString: await makeImagePlaceholder(
                image: image,
                style: style,
                ctx: ctx,
                imageSource: "",
                imageAlt: title,
                displayMode: .inline
            )
        )
        guard placeholder.length > 0 else { return placeholder }
        let glueLength = placeholder.string.hasPrefix(Self.textSizedImageGlue)
            ? (Self.textSizedImageGlue as NSString).length
            : 0
        placeholder.addAttribute(
            HTMLAttributedStringBuilder.internalLinkAttribute,
            value: reviewURL,
            range: NSRange(location: glueLength, length: placeholder.length - glueLength)
        )
        return placeholder
    }

    private func renderInlineImage(
        src: String,
        alt: String,
        style: RenderStyle,
        svgContent: String?,
        ctx: RenderContext
    ) async -> NSAttributedString {
        // ⟐ bubble diagnostics: confirm on device whether 段評 SVGs (光遇/企点) even reach this
        // renderer, and whether they're flagged text-sized. Fingerprint keeps DISTINCT bubble
        // types from deduping into one line (so we see isTextSized per template, not just the first).
        let bubbleFP = src.range(of: ";base64,").map { String(src[$0.upperBound...].prefix(10)) } ?? String(src.prefix(10))
        CommentBubbleSVGRecognizer.diag("render:enter fp=\(bubbleFP) isTextSized=\(style.isTextSizedImage) svg=\(svgContent != nil || src.lowercased().contains("svg"))",
            context: ["srcPrefix": String(src.prefix(56)), "hasSvgContent": svgContent != nil])

        if style.isTextSizedImage {
            let recognized = CommentBubbleSVGRecognizer.recognize(src: src, svgContent: svgContent)
            CommentBubbleSVGRecognizer.diag("textSized:enter recognized=\(recognized != nil)",
                context: ["srcPrefix": String(src.prefix(48)), "svgContentLen": svgContent?.count ?? -1])
            if let recognized {
                let settings = GlobalSettingsSnapshot.current
                let image = CommentBubbleSVGRecognizer.resolvedBubbleImage(
                    src: src,
                    svgContent: svgContent,
                    pointSize: ctx.font.pointSize,
                    themeTextColor: ctx.textColor,
                    pageBackground: config.backgroundColor,
                    recognizedBubble: recognized
                ) ?? CommentBubbleSVGRecognizer.draw(svg: recognized, pointSize: ctx.font.pointSize, themeTextColor: ctx.textColor)
                var bubbleStyle = style
                bubbleStyle.rawWidthPercent = nil
                bubbleStyle.height = nil
                bubbleStyle.width = textSizedImageWidth(
                    style: style,
                    font: ctx.font,
                    scale: settings.commentBubbleFollowsSourceSVG ? 1 : CGFloat(settings.commentBubbleScale)
                )
                let metrics = await resolvedImageMetrics(
                    image: image,
                    style: bubbleStyle,
                    font: ctx.font,
                    displayMode: .inline,
                    availableWidthOverride: availableImageWidth(in: ctx)
                )
                return await makeImagePlaceholder(
                    image: image,
                    style: bubbleStyle,
                    ctx: ctx,
                    imageSource: "",
                    imageAlt: alt,
                    displayMode: .inline,
                    precomputedMetrics: metrics
                )
            }
        }

        if let svgContent, !svgContent.isEmpty {
            let resolvedWidth = config.renderWidth
            let image = await ReaderDocumentTrace.measuring("svgRaster") {
                await ReviewCardRaster.image(
                    svg: svgContent,
                    columnWidth: resolvedWidth,
                    reader: ReviewCardRaster.Reader(
                        font: ctx.font, textColor: ctx.textColor, pageBackground: config.backgroundColor),
                    styleWidth: style.width,
                    styleHeight: style.height,
                    isAuthorSized: isAuthorSizedSVG(style),
                    path: "inline-svg"
                )
            }
            if image == nil {
                guard !alt.isEmpty else { return NSAttributedString() }
                var attrs = ctx.baseAttributes
                attrs[.foregroundColor] = UIColor.secondaryLabel
                return NSAttributedString(string: "[\(alt)]", attributes: attrs)
            }
            if let side = style.floatSide {
                return makeFloatPlaceholder(
                    side: side,
                    image: image,
                    style: style,
                    imageSource: "",
                    imageAlt: alt,
                    ctx: ctx
                )
            }
            let metrics = await resolvedImageMetrics(
                image: image,
                style: style,
                font: ctx.font,
                displayMode: .inline,
                availableWidthOverride: availableImageWidth(in: ctx)
            )
            return await makeImagePlaceholder(
                image: image,
                style: style,
                ctx: ctx,
                imageSource: "",
                imageAlt: alt,
                displayMode: .inline,
                precomputedMetrics: metrics
            )
        }

        if config.imageLoader == nil {
            if let side = style.floatSide {
                return makeFloatPlaceholder(
                    side: side,
                    image: nil,
                    style: style,
                    imageSource: src,
                    imageAlt: alt,
                    ctx: ctx
                )
            }
            guard !alt.isEmpty else { return NSAttributedString() }
            var attrs = ctx.baseAttributes
            let altFont = UIFont(name: ctx.font.fontName, size: ctx.font.pointSize - 1)
                ?? UIFont.italicSystemFont(ofSize: ctx.font.pointSize - 1)
            attrs[.font] = altFont
            return NSAttributedString(string: "[\(alt)]\n", attributes: attrs)
        }

        let image = src.isEmpty ? nil : await ReaderDocumentTrace.measuring("imageLoad") {
            await config.imageLoader?(src)
        }
        CoreTextPaginator.debugVerticalLog("EPUBFLOW render.inlineImage.node src=\(src) alt=\(alt) imageLoaded=\(image != nil) writingMode=\(config.writingMode) fontSize=\(ctx.font.pointSize) styleWidth=\(style.width.map { "\($0)" } ?? "nil") styleHeight=\(style.height.map { "\($0)" } ?? "nil")")
        if let side = style.floatSide {
            return makeFloatPlaceholder(
                side: side,
                image: image,
                style: style,
                imageSource: src,
                imageAlt: alt,
                ctx: ctx
            )
        }
        return await makeImagePlaceholder(
            image: image,
            style: style,
            ctx: ctx,
            imageSource: src,
            imageAlt: alt,
            displayMode: .inline
        )
    }

    private func renderMathML(
        latex: String,
        alt: String,
        style: RenderStyle,
        displayMode: MathDisplayMode,
        ctx: RenderContext
    ) async -> NSAttributedString {
        let mathCtx = applyInlineStyle(style, to: ctx)
        let runMode: ImageRunInfo.DisplayMode = displayMode == .block ? .block : .inline
        let maxWidth = max(1, config.renderWidth)
        let rendered = await MathMLImageRenderer.render(
            latex: latex,
            fontSize: mathCtx.font.pointSize,
            textColor: mathCtx.textColor,
            displayMode: runMode,
            maxWidth: maxWidth,
            displayScale: config.displayScale
        )
        guard let rendered else {
            var attrs = mathCtx.baseAttributes
            attrs[.foregroundColor] = UIColor.secondaryLabel
            return NSAttributedString(
                string: MathMLLatexConverter.fallbackText(alt: alt, latex: latex),
                attributes: attrs
            )
        }
        let image = rendered.image

        let metrics = await resolvedMathImageMetrics(
            image: image,
            style: style,
            font: mathCtx.font,
            displayMode: runMode,
            mathDescent: rendered.descent
        )
        let placeholder = NSMutableAttributedString(
            attributedString: await makeImagePlaceholder(
                image: image,
                style: style,
                ctx: mathCtx,
                imageSource: "mathml:",
                imageAlt: alt,
                displayMode: runMode,
                precomputedMetrics: metrics
            )
        )
        if placeholder.length > 0 {
            placeholder.addAttribute(
                HTMLAttributedStringBuilder.semanticTagAttribute,
                value: "math",
                range: NSRange(location: 0, length: placeholder.length)
            )
        }
        return placeholder
    }

    /// Whether the markup sized an inline `<svg>` itself, which `ReviewCardRaster` then draws
    /// as authored.
    ///
    /// 起点-family 神评论 / 本章说 / 作者说 cards reach the reader two ways: as
    /// `<img src="data:…svg">`, handled in `OnlineImageLoader`, and as an inline
    /// `<svg>` element, handled here. Both go through `ReviewCardRaster`, or a card's
    /// size — and whether it wears the reader's template — would depend on which markup
    /// the source happened to emit.
    ///
    /// Left alone: anything the author sized explicitly, and Legado `style:"text"`
    /// icons, which are re-scaled to the line height afterwards anyway.
    private func isAuthorSizedSVG(_ style: RenderStyle) -> Bool {
        style.isTextSizedImage
            || style.width != nil
            || style.height != nil
            || style.rawWidthPercent != nil
    }

    private func renderImageOnlyBlock(
        payload: SingleImagePayload,
        blockStyle: RenderStyle,
        ctx: RenderContext,
        isHeading: Bool,
        headingLevel: Int
    ) async -> NSAttributedString {
        let blockCtx = applyBlockStyle(blockStyle, to: ctx, isHeading: isHeading, headingLevel: headingLevel)
        let image: UIImage?
        if let svgContent = payload.svgContent, !svgContent.isEmpty {
            let resolvedWidth = config.renderWidth
            image = await ReviewCardRaster.image(
                svg: svgContent,
                columnWidth: resolvedWidth,
                reader: ReviewCardRaster.Reader(
                    font: blockCtx.font, textColor: blockCtx.textColor, pageBackground: config.backgroundColor),
                styleWidth: payload.style.width,
                styleHeight: payload.style.height,
                isAuthorSized: isAuthorSizedSVG(payload.style),
                path: "inline-svg"
            )
        } else {
            image = payload.src.isEmpty ? nil : await ReaderDocumentTrace.measuring("imageLoad") {
                await config.imageLoader?(payload.src)
            }
        }

        var attachmentStyle = blockStyle
        if let width = payload.style.width {
            attachmentStyle.width = width
        }
        if let height = payload.style.height {
            attachmentStyle.height = height
        }
        attachmentStyle.paddingTop += payload.style.paddingTop
        attachmentStyle.paddingLeft += payload.style.paddingLeft
        attachmentStyle.paddingBottom += payload.style.paddingBottom
        attachmentStyle.paddingRight += payload.style.paddingRight
        attachmentStyle.opacity = payload.style.opacity

        // Online sources (起点/Legado) emit bare `<img>` illustrations & author photos that the
        // source apps center; honor that when the block carries no explicit alignment of its own.
        let shouldCenter = blockStyle.isHorizontallyCentered
            || (config.centerStandaloneImages && attachmentStyle.textAlign == .natural)
        let imageAlignment: NSTextAlignment = shouldCenter ? .center : nsTextAlignment(from: attachmentStyle.textAlign)

        // Fitted to the page before anything is made of them: the block's drawn size and its
        // line's height both come from these.
        let imageMetrics = await pageFittedImageMetrics(
            await resolvedImageMetrics(
                image: image,
                style: attachmentStyle,
                font: blockCtx.font,
                displayMode: .block,
                availableWidthOverride: availableImageWidth(in: blockCtx)
            ),
            image: image,
            style: attachmentStyle,
            ctx: blockCtx,
            displayMode: .block
        )
        let placeholder = NSMutableAttributedString(
            attributedString: await makeImagePlaceholder(
                image: image,
                style: attachmentStyle,
                ctx: blockCtx,
                imageSource: payload.src,
                imageAlt: payload.alt,
                displayMode: .block,
                precomputedMetrics: imageMetrics
            )
        )
        placeholder.addAttribute(
            .paragraphStyle,
            value: imageBlockParagraphStyle(
                base: blockCtx.paragraphStyle,
                metrics: imageMetrics,
                isHorizontallyCentered: shouldCenter
            ),
            range: NSRange(location: 0, length: placeholder.length)
        )
        let blockImage = HTMLAttributedStringBuilder.BlockRenderStyle.BlockImage(
            image: image,
            source: payload.src,
            drawSize: CGSize(width: imageMetrics.drawWidth, height: imageMetrics.drawHeight),
            opacity: attachmentStyle.opacity,
            alignment: imageAlignment,
            paddingTop: attachmentStyle.paddingTop,
            paddingLeft: attachmentStyle.paddingLeft,
            paddingBottom: attachmentStyle.paddingBottom,
            paddingRight: attachmentStyle.paddingRight
        )
        let range = NSRange(location: 0, length: placeholder.length)
        if let href = payload.href {
            placeholder.addAttribute(HTMLAttributedStringBuilder.internalLinkAttribute, value: href, range: range)
        }
        if let anchorID = payload.anchorID {
            placeholder.addAttribute(
                HTMLAttributedStringBuilder.anchorIDAttribute,
                value: anchorID,
                range: NSRange(location: 0, length: min(1, placeholder.length))
            )
        }
        applyBlockDecorationAttributes(style: attachmentStyle, to: placeholder, range: range, blockImage: blockImage)

        let output = NSMutableAttributedString(attributedString: placeholder)
        output.append(NSAttributedString(string: "\n", attributes: blockCtx.baseAttributes))
        return output
    }

    private func renderTable(
        _ table: HTMLTableModel,
        style: RenderStyle,
        ctx: RenderContext
    ) async -> NSAttributedString {
        let blockCtx = applyBlockStyle(style, to: ctx, isHeading: false)
        // Rasterize at exactly the width the table's paragraph gives it (column width minus the
        // `width: 90%` + `margin: auto` centering insets). Generating at the full page width and
        // letting the image metrics squeeze it into the paragraph scaled the whole bitmap down
        // (~0.9x here) — smaller, blurry cell text versus the tap-to-open original ("被压缩").
        let maxWidth = availableImageWidth(in: blockCtx)

        let tableImages = await loadTableImages(table)
        let rasterPages = await MainActor.run { [
            font = blockCtx.font, textColor = blockCtx.textColor, cjkStyle = blockCtx.cjkTypographyStyle,
            renderHeight = config.renderHeight, backgroundColor = config.backgroundColor,
            resolvedFont = config.resolvedFont, displayScale = config.displayScale
        ] in
            HTMLTableRasterizer.renderPages(
                table: table,
                maxWidth: maxWidth,
                maxPageHeight: renderHeight,
                baseFont: font,
                textColor: textColor,
                backgroundColor: backgroundColor,
                resolvedFont: resolvedFont,
                imagesBySource: tableImages,
                cjkTypographyStyle: cjkStyle,
                displayScale: displayScale
            )
        }
        guard !rasterPages.isEmpty else {
            return NSAttributedString(string: table.accessibilityText + "\n", attributes: blockCtx.baseAttributes)
        }

        let output = NSMutableAttributedString()
        for (pageIndex, rasterPage) in rasterPages.enumerated() {
            let image = rasterPage.image
            var tableStyle = style
            tableStyle.width = image.size.width
            tableStyle.height = image.size.height
            // The paragraph's centering insets already applied `table { width: 90% }` when the
            // bitmap width was chosen above; leaving the percent on the style would make the image
            // metrics multiply it in AGAIN (0.9 × 0.9 ≈ 0.8 of the column — the residual "压缩").
            tableStyle.rawWidthPercent = nil
            let metrics = await resolvedImageMetrics(
                image: image,
                style: tableStyle,
                font: blockCtx.font,
                displayMode: .block,
                availableWidthOverride: availableImageWidth(in: blockCtx)
            )
            let placeholder = NSMutableAttributedString(
                attributedString: await makeImagePlaceholder(
                    image: image,
                    style: tableStyle,
                    ctx: blockCtx,
                    imageSource: "table",
                    imageAlt: table.accessibilityText,
                    displayMode: .block,
                    precomputedMetrics: metrics,
                    linkRegions: normalizedLinkRegions(
                        rasterPage.linkRegions,
                        imageSize: image.size
                    ),
                    allowsPreview: false
                )
            )
            let range = NSRange(location: 0, length: placeholder.length)
            let baseParagraph = blockCtx.paragraphStyle.mutableCopy() as? NSMutableParagraphStyle
                ?? NSMutableParagraphStyle()
            if pageIndex > 0 { baseParagraph.paragraphSpacingBefore = 0 }
            if pageIndex < rasterPages.count - 1 { baseParagraph.paragraphSpacing = 0 }
            placeholder.addAttribute(
                .paragraphStyle,
                value: imageBlockParagraphStyle(
                    base: baseParagraph,
                    metrics: metrics,
                    // `table { margin: 1em auto }` — without this the placeholder line stays
                    // left-pinned and the table hugs the left edge with all the slack on the right.
                    isHorizontallyCentered: style.isHorizontallyCentered
                ),
                range: range
            )
            placeholder.addAttribute(
                HTMLAttributedStringBuilder.semanticTagAttribute,
                value: "table",
                range: range
            )
            output.append(placeholder)
            output.append(NSAttributedString(string: "\n", attributes: blockCtx.baseAttributes))
        }
        return output
    }

    private func loadTableImages(_ table: HTMLTableModel) async -> [String: UIImage] {
        guard let imageLoader = config.imageLoader else { return [:] }
        let sources = Set(table.rows.flatMap { row in
            row.cells.flatMap { cell in
                cell.textRuns.compactMap(\.imageSource)
            }
        })
        var images: [String: UIImage] = [:]
        for source in sources {
            if let image = await imageLoader(source) {
                images[source] = image
            }
        }
        return images
    }

    private func renderMedia(
        _ media: EPUBMediaAttachment,
        style: RenderStyle,
        ctx: RenderContext
    ) async -> NSAttributedString {
        let blockCtx = applyBlockStyle(style, to: ctx, isHeading: false)
        let maxWidth = config.renderWidth
        var resolvedSourceHref = media.sourceHref
        var resolvedPosterHref = media.posterHref
        if let mediaURLResolver = config.mediaURLResolver {
            resolvedSourceHref = await mediaURLResolver(media.sourceHref) ?? media.sourceHref
            if let posterHref = media.posterHref {
                resolvedPosterHref = await mediaURLResolver(posterHref) ?? posterHref
            }
        }
        let resolvedMedia = EPUBMediaAttachment(
            kind: media.kind,
            sourceHref: resolvedSourceHref,
            mediaType: media.mediaType,
            title: media.title,
            posterHref: resolvedPosterHref
        )
        let intrinsicSize: CGSize? = {
            guard let w = style.width, w > 0 else { return nil }
            if let h = style.height, h > 0 { return CGSize(width: w, height: h) }
            return CGSize(width: w, height: w * 9.0 / 16.0)
        }()
        // The poster loads through the same image path as an <img> in this chapter, from the
        // href as authored: relative to the chapter for EPUB, carrying the source's request
        // headers for online chapters.
        var poster: UIImage?
        if media.kind == .video, let posterHref = media.posterHref, !posterHref.isEmpty,
           let imageLoader = config.imageLoader {
            poster = await imageLoader(posterHref)
            if poster == nil {
                AppLogger.render("video poster did not load; drawing the plain placeholder", context: [
                    "poster": String(posterHref.prefix(160)),
                ])
            }
        }
        let image = await MainActor.run { [
            poster, font = blockCtx.font, textColor = blockCtx.textColor,
            backgroundColor = config.backgroundColor, displayScale = config.displayScale
        ] in
            EPUBMediaPlaceholderRenderer.image(
                for: resolvedMedia,
                maxWidth: maxWidth,
                intrinsicSize: intrinsicSize,
                poster: poster,
                font: font,
                textColor: textColor,
                backgroundColor: backgroundColor,
                displayScale: displayScale
            )
        }

        var mediaStyle = style
        mediaStyle.width = image.size.width
        mediaStyle.height = image.size.height
        let metrics = await resolvedImageMetrics(
            image: image,
            style: mediaStyle,
            font: blockCtx.font,
            displayMode: .block,
            availableWidthOverride: availableImageWidth(in: blockCtx)
        )
        // Center/lay out using the clamped draw size the placeholder actually reserves.
        mediaStyle.width = metrics.drawWidth
        mediaStyle.height = metrics.drawHeight
        let placeholder = NSMutableAttributedString(
            attributedString: await makeImagePlaceholder(
                image: image,
                style: mediaStyle,
                ctx: blockCtx,
                imageSource: resolvedMedia.sourceHref,
                imageAlt: resolvedMedia.title,
                displayMode: .block,
                precomputedMetrics: metrics
            )
        )
        let range = NSRange(location: 0, length: placeholder.length)
        placeholder.addAttribute(HTMLAttributedStringBuilder.mediaAttachmentAttribute, value: resolvedMedia, range: range)
        placeholder.addAttribute(HTMLAttributedStringBuilder.semanticTagAttribute, value: media.kind.rawValue, range: range)
        placeholder.addAttribute(
            .paragraphStyle,
            value: imageBlockParagraphStyle(base: blockCtx.paragraphStyle, metrics: metrics),
            range: range
        )
        let output = NSMutableAttributedString(attributedString: placeholder)
        output.append(NSAttributedString(string: "\n", attributes: blockCtx.baseAttributes))
        return output
    }

    /// An `<iframe>` page as a card the size the iframe asked for. Nothing loads until the
    /// reader taps it — iframes in web chapters are as often adverts and trackers as players.
    private func renderWebEmbed(
        _ embed: ReaderWebEmbed,
        style: RenderStyle,
        ctx: RenderContext
    ) async -> NSAttributedString {
        let embed = ReaderWebEmbed(
            src: embed.src, title: embed.title,
            referer: embed.referer ?? config.webEmbedReferer, aspectRatio: embed.aspectRatio
        )
        let blockCtx = applyBlockStyle(style, to: ctx, isHeading: false)
        let maxWidth = config.renderWidth
        let image = await MainActor.run { [font = blockCtx.font] in
            EPUBMediaPlaceholderRenderer.webEmbedImage(
                for: embed,
                maxWidth: maxWidth,
                font: font
            )
        }
        var cardStyle = style
        cardStyle.width = image.size.width
        cardStyle.height = image.size.height
        let metrics = await resolvedImageMetrics(
            image: image,
            style: cardStyle,
            font: blockCtx.font,
            displayMode: .block,
            availableWidthOverride: availableImageWidth(in: blockCtx)
        )
        cardStyle.width = metrics.drawWidth
        cardStyle.height = metrics.drawHeight
        let placeholder = NSMutableAttributedString(
            attributedString: await makeImagePlaceholder(
                image: image,
                style: cardStyle,
                ctx: blockCtx,
                imageSource: "",
                imageAlt: embed.title ?? localized("內嵌網頁"),
                displayMode: .block,
                precomputedMetrics: metrics
            )
        )
        let range = NSRange(location: 0, length: placeholder.length)
        placeholder.addAttribute(HTMLAttributedStringBuilder.webEmbedAttribute, value: embed, range: range)
        placeholder.addAttribute(HTMLAttributedStringBuilder.semanticTagAttribute, value: "iframe", range: range)
        placeholder.addAttribute(
            .paragraphStyle,
            value: imageBlockParagraphStyle(base: blockCtx.paragraphStyle, metrics: metrics),
            range: range
        )
        let output = NSMutableAttributedString(attributedString: placeholder)
        output.append(NSAttributedString(string: "\n", attributes: blockCtx.baseAttributes))
        return output
    }

    private func renderUnsupportedInteractive(
        type: String,
        title: String,
        children: [RenderableNode],
        style: RenderStyle,
        ctx: RenderContext
    ) async -> NSAttributedString {
        let blockCtx = applyBlockStyle(style, to: ctx, isHeading: false)
        let maxWidth = config.renderWidth
        let image = await MainActor.run { [
            font = blockCtx.font, textColor = blockCtx.textColor, displayScale = config.displayScale
        ] in
            EPUBMediaPlaceholderRenderer.interactiveImage(
                title: localized("Interactive content isn't supported"),
                detail: title,
                maxWidth: maxWidth,
                font: font,
                textColor: textColor,
                displayScale: displayScale
            )
        }

        var placeholderStyle = style
        placeholderStyle.width = image.size.width
        placeholderStyle.height = image.size.height
        let metrics = await resolvedImageMetrics(
            image: image,
            style: placeholderStyle,
            font: blockCtx.font,
            displayMode: .block
        )
        placeholderStyle.width = metrics.drawWidth
        placeholderStyle.height = metrics.drawHeight

        let placeholder = NSMutableAttributedString(
            attributedString: await makeImagePlaceholder(
                image: image,
                style: placeholderStyle,
                ctx: blockCtx,
                imageSource: "",
                imageAlt: localized("Interactive content isn't supported"),
                displayMode: .block,
                precomputedMetrics: metrics
            )
        )
        let range = NSRange(location: 0, length: placeholder.length)
        placeholder.addAttribute(
            HTMLAttributedStringBuilder.unsupportedInteractiveAttribute,
            value: type,
            range: range
        )
        placeholder.addAttribute(
            HTMLAttributedStringBuilder.semanticTagAttribute,
            value: "unsupported-interactive",
            range: range
        )
        placeholder.addAttribute(
            .paragraphStyle,
            value: imageBlockParagraphStyle(base: blockCtx.paragraphStyle, metrics: metrics),
            range: range
        )

        let output = NSMutableAttributedString(attributedString: placeholder)
        output.append(NSAttributedString(string: "\n", attributes: blockCtx.baseAttributes))
        if !children.isEmpty {
            output.append(await renderBlock(children: children, style: style, ctx: ctx, isHeading: false))
        }
        return output
    }

    /// The width legado gives a Legado `style:"text"` image — a 段評 bubble: the advance of
    /// its placeholder character `袮` in the paragraph's font, and 1.5556 times that for the
    /// uppercase `"TEXT"` (`ChapterProvider.reviewCharWidth`). The bitmap keeps its own
    /// aspect inside that width, transparent margins included, and the paginator centres it
    /// on the line. `scale` is 整體大小 for the reader's own templates, as Sigma scales a
    /// bubble package by its `sizeScale`.
    private func textSizedImageWidth(style: RenderStyle, font: UIFont, scale: CGFloat) -> CGFloat {
        let placeholder = ("袮" as NSString).size(withAttributes: [.font: font]).width
        return placeholder * (style.isWideTextImage ? 1.5556 : 1) * min(max(scale, 0.5), 2.0)
    }

    /// What a horizontal text-sized image — the 段評 bubble, a `style:"text"` image — claims of
    /// its line. The paginator draws it centred on the face of the text it follows, whatever it
    /// claims (`CoreTextPaginator.textSizedImageBottom`); the claim only decides where the line's
    /// baseline goes and how tall the line is.
    ///
    /// A body line has a fixed height (`minimumLineHeight` = `maximumLineHeight`) that its text
    /// is centred in by `.baselineOffset`, and CoreText moves the line down its page's baseline
    /// grid whenever a run reaches above the text's raised top or below its raised bottom: it
    /// raises a run delegate's ascent by the offset but does not take the offset off its
    /// descent. Measured on the iOS 27 simulator at 20pt × 1.65 (2026-10-25): 2pt of descent
    /// left the line where it was and the font's descender moved it 1pt up, as on iOS 26.5;
    /// 3pt of ascent over the ascender moved it 1pt down, and a 整體大小 ×2 bubble claiming its
    /// own 29pt moved it 4pt down. So a bubble that fits its line claims no more than its text:
    /// the font's ascender and no descent. A text lowered in its line (a font whose own leading
    /// is more than the line gives it: Hiragino Mincho at 18pt × 1.8 sits 1.8pt down) has its
    /// top that much under its ascender, and CoreText does not take a negative offset off a run
    /// delegate's ascent: claiming the ascender, the bubble moved its line 1pt down whenever
    /// nothing else on the line stood higher (feedback #249). It claims the ascender less that.
    /// The share of the font's line height other inline images claim rose above that
    /// ascender — PingFang on iOS 17: 5.7pt more space above every line with a bubble
    /// (feedback #63).
    ///
    /// A bubble taller than its line claims the box it is drawn in — centred on the font's face,
    /// raised as its text is — and `ReviewBubbleLineFit` lets that one line grow to its height,
    /// so the line grows evenly above and below rather than the bubble spilling onto the lines
    /// around it. Both decide "taller" against the paragraph's `maximumLineHeight`.
    private func textSizedClaim(_ metrics: ImageMetrics, ctx: RenderContext) -> ImageMetrics {
        let font = ctx.font
        let lineHeight = ctx.paragraphStyle.maximumLineHeight > 0
            ? ctx.paragraphStyle.maximumLineHeight
            : font.ascender - font.descender
        let fits = metrics.drawHeight <= lineHeight
        let face = (font.ascender + font.descender) / 2
        return ImageMetrics(
            drawWidth: metrics.drawWidth,
            drawHeight: metrics.drawHeight,
            totalWidth: metrics.totalWidth,
            ascent: fits ? font.ascender + min(0, ctx.baselineOffset) : face + metrics.drawHeight / 2,
            descent: fits ? 0 : max(0, metrics.drawHeight / 2 - face - ctx.baselineOffset)
        )
    }

    private func makeImagePlaceholder(
        image: UIImage?,
        style: RenderStyle,
        ctx: RenderContext,
        imageSource: String,
        imageAlt: String? = nil,
        displayMode: ImageRunInfo.DisplayMode,
        precomputedMetrics: ImageMetrics? = nil,
        linkRegions: [ImageLinkRegion] = [],
        allowsPreview: Bool = true,
        fitsPage: Bool = true
    ) async -> NSAttributedString {
        var metrics: ImageMetrics
        if let precomputedMetrics {
            metrics = precomputedMetrics
        } else {
            metrics = await resolvedImageMetrics(
                image: image,
                style: style,
                font: ctx.font,
                displayMode: displayMode,
                availableWidthOverride: availableImageWidth(in: ctx)
            )
        }
        if fitsPage {
            metrics = await pageFittedImageMetrics(metrics, image: image, style: style, ctx: ctx, displayMode: displayMode)
        }
        if style.isTextSizedImage, displayMode == .inline, !isVertical(style) {
            metrics = textSizedClaim(metrics, ctx: ctx)
        }
        let placeholder = NSMutableAttributedString(
            attributedString: RunDelegateProvider.makeImagePlaceholder(
                image: image,
                font: ctx.font,
                textColor: ctx.textColor,
                totalWidth: metrics.totalWidth,
                drawWidth: metrics.drawWidth,
                drawHeight: metrics.drawHeight,
                ascent: metrics.ascent,
                descent: metrics.descent,
                paddingLeft: style.paddingLeft,
                paddingRight: style.paddingRight,
                imageSource: imageSource,
                imageAlt: imageAlt,
                displayMode: displayMode,
                opacity: style.opacity,
                isTextSized: style.isTextSizedImage,
                linkRegions: linkRegions,
                allowsPreview: allowsPreview
            )
        )
        let range = NSRange(location: 0, length: placeholder.length)
        placeholder.addAttributes(ctx.baseAttributes, range: range)
        if style.isTextSizedImage, displayMode == .inline {
            var glueAttributes = ctx.baseAttributes
            glueAttributes[HTMLAttributedStringBuilder.internalLinkAttribute] = nil
            placeholder.insert(
                NSAttributedString(string: Self.textSizedImageGlue, attributes: glueAttributes),
                at: 0
            )
        }
        return placeholder
    }

    /// Put before every text-sized inline image — the 段評 bubble, which `<comment>` markers
    /// and `style:"text"` images are the only sources of. CoreText may break a line right
    /// before an attachment, so a paragraph whose last line was full left its bubble alone at
    /// the start of the next line (起点 qimo 第2章, paragraph 68). The word joiner forbids that
    /// break: the last character comes down with the bubble, as legado's own engine
    /// (huajideshutiao, `LineBreaker.fixOrphanLastLine`) does. It carries no review link, so
    /// a bubble's link range still starts at its attachment.
    static let textSizedImageGlue = "\u{2060}"

    private func normalizedLinkRegions(
        _ regions: [HTMLTableRasterLinkRegion],
        imageSize: CGSize
    ) -> [ImageLinkRegion] {
        guard imageSize.width > 0, imageSize.height > 0 else { return [] }
        return regions.compactMap { region in
            guard !region.href.isEmpty, !region.rect.isEmpty else { return nil }
            return ImageLinkRegion(
                normalizedRect: CGRect(
                    x: region.rect.minX / imageSize.width,
                    y: region.rect.minY / imageSize.height,
                    width: region.rect.width / imageSize.width,
                    height: region.rect.height / imageSize.height
                ),
                href: region.href
            )
        }
    }

    private func relaxParagraphsContainingTallRuns(_ attributedString: NSMutableAttributedString) {
        guard attributedString.length > 0 else { return }
        let delegateKey = NSAttributedString.Key(kCTRunDelegateAttributeName as String)
        let fullRange = NSRange(location: 0, length: attributedString.length)
        let nsString = attributedString.string as NSString
        var paragraphs: [(range: NSRange, requiredHeight: CGFloat)] = []

        attributedString.enumerateAttributes(in: fullRange) { attributes, range, _ in
            guard attributes[HTMLAttributedStringBuilder.spacerRunAttribute] == nil,
                  attributes[HTMLAttributedStringBuilder.inlineAnnotationRunAttribute] == nil,
                  let delegateValue = attributes[delegateKey]
            else { return }
            let delegate = delegateValue as! CTRunDelegate
            let info = Unmanaged<ImageRunInfo>
                .fromOpaque(CTRunDelegateGetRefCon(delegate))
                .takeUnretainedValue()
            guard info.image != nil else { return }
            // A horizontal text-sized image — the 段評 bubble — grows its own line only
            // (`ReviewBubbleLineFit`). Relaxed here, every line of its paragraph took the
            // height of the font it fell back to: PingFang's own 28pt in the 25pt lines of a
            // 20pt × 1.2 body (2026-10-25).
            if info.isTextSized, !config.writingMode.isVertical { return }

            let requiredHeight = ceil(info.ascent + info.descent)
            guard requiredHeight > 0 else { return }
            let paragraphRange = nsString.paragraphRange(for: range)
            if let index = paragraphs.firstIndex(where: { NSEqualRanges($0.range, paragraphRange) }) {
                paragraphs[index].requiredHeight = max(paragraphs[index].requiredHeight, requiredHeight)
            } else {
                paragraphs.append((paragraphRange, requiredHeight))
            }
        }

        for paragraph in paragraphs {
            var updates: [(range: NSRange, style: NSParagraphStyle)] = []
            attributedString.enumerateAttribute(.paragraphStyle, in: paragraph.range) { value, range, _ in
                guard let style = value as? NSParagraphStyle,
                      style.maximumLineHeight > 0,
                      style.maximumLineHeight < paragraph.requiredHeight
                else { return }
                let relaxed = style.mutableCopy() as! NSMutableParagraphStyle
                relaxed.maximumLineHeight = paragraph.requiredHeight
                updates.append((range, relaxed))
            }
            for update in updates {
                attributedString.addAttribute(.paragraphStyle, value: update.style, range: update.range)
            }
        }
    }

    private func relaxParagraphsContainingRubyAnnotations(_ attributedString: NSMutableAttributedString) {
        guard attributedString.length > 0 else { return }
        let fullRange = NSRange(location: 0, length: attributedString.length)
        let nsString = attributedString.string as NSString
        var paragraphRanges: [NSRange] = []

        attributedString.enumerateAttribute(
            HTMLAttributedStringBuilder.rubyAnnotationAttribute,
            in: fullRange,
            options: []
        ) { value, range, _ in
            guard value != nil else { return }
            let paragraphRange = nsString.paragraphRange(for: range)
            if !paragraphRanges.contains(where: { NSEqualRanges($0, paragraphRange) }) {
                paragraphRanges.append(paragraphRange)
            }
        }
        guard !paragraphRanges.isEmpty else { return }

        for paragraphRange in paragraphRanges {
            var updates: [(range: NSRange, style: NSParagraphStyle)] = []
            attributedString.enumerateAttribute(.paragraphStyle, in: paragraphRange, options: []) { value, range, _ in
                guard let style = value as? NSParagraphStyle else { return }
                let sampleIndex = max(0, min(range.location, attributedString.length - 1))
                let font = attributedString.attribute(.font, at: sampleIndex, effectiveRange: nil) as? UIFont
                let pointSize = font?.pointSize ?? config.baseFontSize
                let baseLineHeight = max(
                    style.minimumLineHeight,
                    font?.lineHeight ?? pointSize * config.lineHeightMultiple
                )
                let requiredLineHeight = ceil(baseLineHeight + pointSize * 0.75)
                guard style.minimumLineHeight < requiredLineHeight || style.maximumLineHeight > 0 else { return }

                let relaxed = style.mutableCopy() as! NSMutableParagraphStyle
                relaxed.minimumLineHeight = max(relaxed.minimumLineHeight, requiredLineHeight)
                relaxed.maximumLineHeight = 0
                updates.append((range, relaxed))
            }
            for update in updates {
                attributedString.addAttribute(.paragraphStyle, value: update.style, range: update.range)
            }
        }
    }

    private func markCompactBlockSpacing(
        _ attributedString: NSMutableAttributedString,
        range: NSRange,
        reason: String
    ) {
        guard attributedString.length > 0, range.length > 0 else { return }
        let boundedRange = NSIntersectionRange(
            range,
            NSRange(location: 0, length: attributedString.length)
        )
        guard boundedRange.length > 0 else { return }
        attributedString.addAttribute(
            HTMLAttributedStringBuilder.compactBlockSpacingAttribute,
            value: reason,
            range: boundedRange
        )
    }

    private func normalizeCompactBlockSpacing(_ attributedString: NSMutableAttributedString) {
        guard attributedString.length > 0 else { return }
        let fullRange = NSRange(location: 0, length: attributedString.length)
        let nsString = attributedString.string as NSString
        let compactAfterMinimum: CGFloat = 0.01
        let compactSpacingMaximum = max(compactAfterMinimum, config.baseFontSize * 0.15)
        var processedParagraphs = Set<String>()

        attributedString.enumerateAttribute(
            HTMLAttributedStringBuilder.compactBlockSpacingAttribute,
            in: fullRange,
            options: []
        ) { value, effectiveRange, _ in
            guard value != nil else { return }
            var location = effectiveRange.location
            let effectiveEnd = min(attributedString.length, NSMaxRange(effectiveRange))
            while location < effectiveEnd {
                let rawParagraphRange = nsString.paragraphRange(
                    for: NSRange(location: location, length: 0)
                )
                let paragraphRange = NSIntersectionRange(rawParagraphRange, fullRange)
                guard paragraphRange.length > 0 else {
                    location += 1
                    continue
                }
                let key = "\(paragraphRange.location):\(paragraphRange.length)"
                if processedParagraphs.insert(key).inserted {
                    // The compact range's first `paragraphSpacingBefore` and last
                    // `paragraphSpacing` are the thread's spacing against the *outside*
                    // (its authored container margin + padding reserve) — only spacing
                    // between paragraphs inside the thread is compacted.
                    normalizeCompactParagraphSpacing(
                        attributedString,
                        paragraphRange: paragraphRange,
                        maxSpacing: compactSpacingMaximum,
                        afterMinimum: compactAfterMinimum,
                        preserveBefore: rawParagraphRange.location <= effectiveRange.location,
                        preserveAfter: NSMaxRange(rawParagraphRange) >= effectiveEnd,
                        reason: String(describing: value!)
                    )
                }
                let next = max(location + 1, NSMaxRange(rawParagraphRange))
                location = next
            }
        }
    }

    private func normalizeCompactParagraphSpacing(
        _ attributedString: NSMutableAttributedString,
        paragraphRange: NSRange,
        maxSpacing: CGFloat,
        afterMinimum: CGFloat,
        preserveBefore: Bool = false,
        preserveAfter: Bool = false,
        reason: String
    ) {
        // A paragraph that begins/ends a decorated container run carries that container's
        // padding+border in its reserved spacing; the drawn box extends outward by exactly
        // that amount, so the cap must leave it intact or the border overlaps neighbours.
        let structural = Self.containerNonCollapsibleInsets(in: attributedString, paragraphRange: paragraphRange)
        let beforeCap = maxSpacing + structural.top
        let afterCap = maxSpacing + structural.bottom
        var updates: [(range: NSRange, style: NSMutableParagraphStyle, oldBefore: CGFloat, oldAfter: CGFloat)] = []
        attributedString.enumerateAttribute(.paragraphStyle, in: paragraphRange, options: []) { value, range, _ in
            guard let style = value as? NSParagraphStyle else { return }
            let mutable = style.mutableCopy() as! NSMutableParagraphStyle
            let oldBefore = mutable.paragraphSpacingBefore
            let oldAfter = mutable.paragraphSpacing
            let newBefore = preserveBefore ? oldBefore : min(max(0, oldBefore), beforeCap)
            let newAfter = preserveAfter
                ? max(afterMinimum, oldAfter)
                : max(afterMinimum, min(max(oldAfter, 0), afterCap))
            guard abs(newBefore - oldBefore) > 0.001 || abs(newAfter - oldAfter) > 0.001 else {
                return
            }
            mutable.paragraphSpacingBefore = newBefore
            mutable.paragraphSpacing = newAfter
            updates.append((range, mutable, oldBefore, oldAfter))
        }

        for update in updates {
            attributedString.addAttribute(.paragraphStyle, value: update.style, range: update.range)
        }
    }

    private func makeFloatPlaceholder(
        side: RenderFloatSide,
        image: UIImage?,
        style: RenderStyle,
        imageSource: String,
        imageAlt: String?,
        ctx: RenderContext
    ) -> NSAttributedString {
        let renderWidth = max(1, config.renderWidth)
        var drawWidth: CGFloat
        if let pct = style.rawWidthPercent {
            drawWidth = renderWidth * pct / 100.0
        } else if let width = style.width {
            drawWidth = width
        } else {
            drawWidth = renderWidth * 0.5
        }
        drawWidth = max(1, min(drawWidth, renderWidth * 0.6))

        var drawHeight: CGFloat
        if let height = style.height {
            drawHeight = height
        } else if let image, image.size.width > 0 {
            drawHeight = drawWidth * image.size.height / image.size.width
        } else {
            drawHeight = drawWidth
        }
        drawHeight = max(1, min(drawHeight, renderWidth * 1.5))

        let placeholder = HTMLAttributedStringBuilder.FloatPlaceholder(
            side: {
                switch side {
                case .left: return .left
                case .right: return .right
                }
            }(),
            image: image,
            drawWidth: ceil(drawWidth),
            drawHeight: ceil(drawHeight),
            marginLeft: max(0, style.marginLeft),
            marginRight: max(0, style.marginRight),
            marginTop: 0,
            marginBottom: max(0, style.paragraphSpacingAfter),
            source: imageSource,
            alt: imageAlt
        )
        let marker = NSMutableAttributedString(string: "\u{200B}", attributes: ctx.baseAttributes)
        marker.addAttribute(
            HTMLAttributedStringBuilder.floatAttribute,
            value: placeholder,
            range: NSRange(location: 0, length: marker.length)
        )
        return marker
    }

    /// `metrics`, brought down until a page with nothing else on it takes the picture's line.
    ///
    /// A picture the page cannot take is never drawn, and leaves blank pages where it stood: a
    /// folded iPhone Duo's page (466×678pt) lost every 2:3 illustration of an online chapter
    /// (2026-11-22). The picture's own height is not what the page has to take: its line also
    /// carries the body text's baseline offset, so a 503pt page took a 502pt picture at 20pt ×
    /// 1.6, a 501pt one at 18pt × 1.8 and a 498pt one at 24pt × 2.0 (measured, iOS 26.5). So the
    /// page is asked, and the picture comes down a point at a time until its line fits — as a
    /// line of its own, which is what a paragraph holding a tall picture is given
    /// (`relaxParagraphsContainingTallRuns`).
    ///
    /// Only a picture near the page's height is asked about: the 段評 bubbles of a chapter are
    /// pictures too, hundreds of them. Vertical writing is left as it was sized.
    private func pageFittedImageMetrics(
        _ initial: ImageMetrics,
        image: UIImage?,
        style: RenderStyle,
        ctx: RenderContext,
        displayMode: ImageRunInfo.DisplayMode
    ) async -> ImageMetrics {
        guard let pageHeight = config.renderHeight, !isVertical(style),
              initial.drawHeight > pageHeight * 0.75 else { return initial }
        var metrics = initial
        for _ in 0..<64 {
            let line = NSMutableAttributedString(
                attributedString: await makeImagePlaceholder(
                    image: image,
                    style: style,
                    ctx: ctx,
                    imageSource: "",
                    displayMode: displayMode,
                    precomputedMetrics: metrics,
                    fitsPage: false
                )
            )
            line.addAttribute(
                .paragraphStyle,
                value: imageBlockParagraphStyle(base: ctx.paragraphStyle, metrics: metrics),
                range: NSRange(location: 0, length: line.length)
            )
            if Self.fitsEmptyPage(line, width: config.renderWidth, height: pageHeight) { return metrics }
            guard metrics.drawHeight > 1 else { break }
            metrics = await resolvedImageMetrics(
                image: image,
                style: style,
                font: ctx.font,
                displayMode: displayMode,
                availableWidthOverride: availableImageWidth(in: ctx),
                maxHeight: floor(metrics.drawHeight) - 1
            )
        }
        AppLogger.render(
            "⟐ picture does not fit its page page=\(config.renderWidth)x\(pageHeight) "
                + "drawn=\(metrics.drawWidth)x\(metrics.drawHeight)"
        )
        return metrics
    }

    /// Whether a page with nothing else on it sets `line`: the question `CoreTextPaginator` asks
    /// of every page, in a frame made the way it makes one.
    private static func fitsEmptyPage(_ line: NSAttributedString, width: CGFloat, height: CGFloat) -> Bool {
        guard line.length > 0, width > 0, height > 0 else { return true }
        let framesetter = CTFramesetterCreateWithAttributedString(line)
        let frame = CoreTextPaginator.makeFrame(
            framesetter: framesetter,
            range: CFRangeMake(0, line.length),
            path: CGPath(rect: CGRect(x: 0, y: 0, width: width, height: height), transform: nil),
            writingMode: .horizontal
        )
        return CTFrameGetVisibleStringRange(frame).length > 0
    }

    private func imageBlockParagraphStyle(base: NSParagraphStyle, metrics: ImageMetrics, isHorizontallyCentered: Bool = false) -> NSParagraphStyle {
        let paragraph = base.mutableCopy() as! NSMutableParagraphStyle
        let reservedLineHeight = ceil(max(paragraph.minimumLineHeight, metrics.ascent + metrics.descent))
        paragraph.minimumLineHeight = reservedLineHeight
        paragraph.maximumLineHeight = reservedLineHeight
        if isHorizontallyCentered {
            paragraph.alignment = .center
        }
        return paragraph
    }

    private func makeInlineAnnotationPlaceholder(
        _ content: NSAttributedString,
        placeholderCtx: RenderContext,
        annotationCtx: RenderContext
    ) -> NSAttributedString {
        guard content.length > 0 else { return NSAttributedString() }
        let annotation = NSMutableAttributedString(attributedString: content)
        annotation.normalizeForVerticalLayoutInPlace()
        CJKTypography.applyFonts(to: annotation, style: annotationCtx.cjkTypographyStyle)
        annotation.addAttribute(
            NSAttributedString.Key(kCTVerticalFormsAttributeName as String),
            value: true,
            range: NSRange(location: 0, length: annotation.length)
        )
        CoreTextPaginator.debugVerticalLog("EPUBFLOW annotation.placeholder.node len=\(annotation.length) placeholderFont=\(placeholderCtx.font.pointSize) annotationFont=\(annotationCtx.font.pointSize) preview=\"\(debugTextPreview(annotation.string))\"")
        let placeholder = NSMutableAttributedString(attributedString: RunDelegateProvider.makeInlineAnnotationPlaceholder(
            attributedString: annotation,
            placeholderFont: placeholderCtx.font,
            textColor: annotationCtx.textColor
        ))
        let range = NSRange(location: 0, length: placeholder.length)
        placeholder.addAttributes(placeholderCtx.baseAttributes, range: range)
        placeholder.addAttribute(HTMLAttributedStringBuilder.inlineAnnotationRunAttribute, value: true, range: range)
        placeholder.addAttribute(HTMLAttributedStringBuilder.spacerRunAttribute, value: true, range: range)
        return placeholder
    }

    private func addRubyAnnotation(_ text: String, under: Bool, to attributedString: NSMutableAttributedString) {
        let rubyText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rubyText.isEmpty, attributedString.length > 0 else { return }
        attributedString.addAttribute(
            HTMLAttributedStringBuilder.rubyAnnotationAttribute,
            value: HTMLAttributedStringBuilder.makeRubyAnnotation(text: rubyText, under: under),
            range: NSRange(location: 0, length: attributedString.length)
        )
    }

    /// A nested ruby's two readings as one annotation, one on each side. Core Text has one text
    /// per side, so two readings on the same side keep the inner one, the base's own reading:
    /// a note over a word with ruby (「ママ」) is not drawn.
    private func addRubyAnnotation(inner: (text: String, under: Bool), outer: (text: String, under: Bool),
                                   to attributedString: NSMutableAttributedString) {
        let innerText = inner.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let outerText = outer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard attributedString.length > 0 else { return }
        guard !innerText.isEmpty, !outerText.isEmpty, inner.under != outer.under else {
            let (text, under) = innerText.isEmpty ? (outerText, outer.under) : (innerText, inner.under)
            addRubyAnnotation(text, under: under, to: attributedString)
            return
        }
        attributedString.addAttribute(
            HTMLAttributedStringBuilder.rubyAnnotationAttribute,
            value: HTMLAttributedStringBuilder.makeRubyAnnotation(
                over: inner.under ? outerText : innerText, under: inner.under ? innerText : outerText),
            range: NSRange(location: 0, length: attributedString.length)
        )
    }

    private func debugTextPreview(_ text: String, limit: Int = 60) -> String {
        let normalized = text
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{FFFC}", with: "OBJ")
            .replacingOccurrences(of: "\u{3000}", with: "IDEOSPACE")
        return String(normalized.prefix(limit))
    }

    private func availableImageWidth(in ctx: RenderContext) -> CGFloat {
        let renderWidth = config.renderWidth
        let paragraph = ctx.paragraphStyle
        let leftInset = max(0, min(paragraph.headIndent, paragraph.firstLineHeadIndent))
        let rightInset = paragraph.tailIndent < 0 ? -paragraph.tailIndent : 0
        return max(1, renderWidth - leftInset - rightInset)
    }

    private func resolvedImageMetrics(
        image: UIImage?,
        style: RenderStyle,
        font: UIFont,
        displayMode: ImageRunInfo.DisplayMode = .inline,
        availableWidthOverride: CGFloat? = nil,
        maxHeight: CGFloat? = nil
    ) async -> ImageMetrics {
        let baseWidth = availableWidthOverride ?? config.renderWidth
        let availableWidth = max(1, baseWidth - style.paddingLeft - style.paddingRight)
        // No picture is taller than the page: CoreText sets no line taller than its frame, so one
        // that is would never be drawn. One and a half times the column's width is taller than the
        // page wherever the page is wider than two thirds of its height (a folded iPhone Duo's
        // 426×516pt column). In vertical writing the picture's height runs down the column, which
        // is the page's height as well. `maxHeight` is what the page was measured to take
        // (`pageFittedImageMetrics`).
        let pageLimit = config.renderHeight ?? .greatestFiniteMagnitude
        let maxDrawHeight = max(1, min(baseWidth * 1.5, pageLimit, maxHeight ?? .greatestFiniteMagnitude))
        let isVertical = self.isVertical(style)
        let explicitWidth = style.rawWidthPercent.map { max(0, baseWidth * $0 / 100.0) } ?? style.width

        var drawWidth: CGFloat
        var drawHeight: CGFloat

        if let image {
            // In vertical mode, CSS width/height were authored for horizontal layout.
            // For block images: ignore explicit width so the image fills the column.
            // For inline images (font_patch etc.): keep the 1em constraint so they stay character-sized.
            if isVertical, displayMode == .block, style.width != nil {
                drawWidth = min(image.size.width, availableWidth)
                drawHeight = image.size.height * (drawWidth / max(image.size.width, 1))
            } else if let explicitWidth, let explicitHeight = style.height {
                drawWidth = explicitWidth
                drawHeight = explicitHeight
            } else if let explicitWidth {
                let ratio = explicitWidth / max(image.size.width, 1)
                drawWidth = explicitWidth
                drawHeight = image.size.height * ratio
            } else if let explicitHeight = style.height {
                let ratio = explicitHeight / max(image.size.height, 1)
                drawWidth = image.size.width * ratio
                drawHeight = explicitHeight
            } else if style.isTextSizedImage {
                drawWidth = textSizedImageWidth(style: style, font: font, scale: 1)
                drawHeight = image.size.height * drawWidth / max(image.size.width, 1)
            } else {
                drawWidth = image.size.width
                drawHeight = image.size.height
            }
        } else {
            // No image yet (async remote load in flight / failed). Reserve a modest SQUARE
            // placeholder rather than a full-width 0.6-ratio box, so a thumbnail-sized image
            // doesn't flash stretched-wide before it finishes loading.
            let placeholderSide = min(availableWidth, 180)
            drawWidth = explicitWidth ?? placeholderSide
            drawHeight = style.height ?? placeholderSide
        }

        if drawWidth > availableWidth {
            let scale = availableWidth / max(drawWidth, 1)
            drawWidth = availableWidth
            drawHeight *= scale
        }
        if drawHeight > maxDrawHeight {
            let scale = maxDrawHeight / max(drawHeight, 1)
            drawHeight = maxDrawHeight
            drawWidth *= scale
        }

        let totalWidth = isVertical ? drawHeight : drawWidth + style.paddingLeft + style.paddingRight
        let lineHeight = max(font.lineHeight, font.pointSize)
        let ascent: CGFloat
        let descent: CGFloat
        if isVertical {
            ascent = drawWidth / 2
            descent = drawWidth / 2
        } else if drawHeight > lineHeight {
            ascent = drawHeight
            descent = 0
        } else {
            let verticalSlack = lineHeight - drawHeight
            ascent = drawHeight + verticalSlack * 0.7
            descent = verticalSlack * 0.3
        }

        return ImageMetrics(
            drawWidth: drawWidth,
            drawHeight: drawHeight,
            totalWidth: totalWidth,
            ascent: ascent,
            descent: descent
        )
    }

    private func resolvedMathImageMetrics(
        image: UIImage,
        style: RenderStyle,
        font: UIFont,
        displayMode: ImageRunInfo.DisplayMode,
        mathDescent: CGFloat
    ) async -> ImageMetrics {
        let metrics = await resolvedImageMetrics(
            image: image,
            style: style,
            font: font,
            displayMode: displayMode
        )
        guard displayMode == .inline, !isVertical(style) else {
            return metrics
        }
        // Place the math baseline on the surrounding text baseline, instead of guessing a descent
        // from the font metrics. The renderer reports absolute baseline metrics for the bitmap; if
        // resolvedImageMetrics rescaled the bitmap (width clamp), rescale the descent with it.
        let rescale = image.size.height > 0 ? metrics.drawHeight / image.size.height : 1
        let descent = max(0, min(metrics.drawHeight, mathDescent * rescale))
        return ImageMetrics(
            drawWidth: metrics.drawWidth,
            drawHeight: metrics.drawHeight,
            totalWidth: metrics.totalWidth,
            ascent: max(1, metrics.drawHeight - descent),
            descent: descent
        )
    }

    private func isVertical(_ style: RenderStyle) -> Bool {
        config.writingMode.isVertical || style.isVerticalWritingMode
    }

    private func singleImagePayload(from children: [RenderableNode]) -> SingleImagePayload? {
        let renderableChildren = children.filter { child in
            switch child {
            case .text(let text):
                return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .lineBreak, .pageBreak:
                return false
            default:
                return true
            }
        }
        guard renderableChildren.count == 1 else { return nil }
        return unwrapSingleImage(from: renderableChildren[0])
    }

    private func unwrapSingleImage(
        from node: RenderableNode,
        anchorID: String? = nil,
        href: String? = nil
    ) -> SingleImagePayload? {
        switch node {
        case .anchorTarget(let id, let child):
            return unwrapSingleImage(from: child, anchorID: anchorID ?? id, href: href)
        case .anchor(let target, let children):
            guard children.count == 1 else { return nil }
            return unwrapSingleImage(from: children[0], anchorID: anchorID, href: href ?? target)
        case .inline(_, let children, _):
            // An anchor that styles its own text wraps its children in an inline node (see the
            // converter); unwrap it so a linked single image is still detected. The text styling
            // is irrelevant for an image-only anchor.
            guard children.count == 1 else { return nil }
            return unwrapSingleImage(from: children[0], anchorID: anchorID, href: href)
        case .image(let src, let alt, let style, let svgContent):
            return SingleImagePayload(src: src, alt: alt, style: style, anchorID: anchorID, href: href, svgContent: svgContent)
        default:
            return nil
        }
    }

    /// True if any position in `range` already carries a container render-style attribute.
    /// Plain child block decorations (hr/images) must not suppress a parent frame.
    /// Second decoration layer for a decorated container that wraps an already-decorated
    /// container (duokan double-frame: `div.aaa` beige mat around `div.bbb` bordered box).
    /// The inner box's padding+border chrome is baked into the outer style's padding so the
    /// outer frame draws OUTSIDE the inner border instead of on top of it — the paginator
    /// expands each decoration rect by its own chrome only.
    private func applyOuterContainerDecorationAttributes(
        style: RenderStyle,
        to attributedString: NSMutableAttributedString,
        range: NSRange,
        backgroundImage: HTMLAttributedStringBuilder.BlockRenderStyle.BackgroundImage? = nil
    ) {
        var hasOuter = false
        attributedString.enumerateAttribute(
            HTMLAttributedStringBuilder.outerContainerBlockRenderStyleAttribute,
            in: range
        ) { value, _, stop in
            if value != nil { hasOuter = true; stop.pointee = true }
        }
        // Three or more decorated levels: keep the innermost two, drop the rest.
        guard !hasOuter else { return }

        var chromeTop: CGFloat = 0
        var chromeLeft: CGFloat = 0
        var chromeBottom: CGFloat = 0
        var chromeRight: CGFloat = 0
        for key in [
            HTMLAttributedStringBuilder.containerBlockRenderStyleAttribute,
            HTMLAttributedStringBuilder.blockRenderStyleAttribute,
        ] {
            attributedString.enumerateAttribute(key, in: range) { value, _, _ in
                guard let inner = value as? HTMLAttributedStringBuilder.BlockRenderStyle else { return }
                chromeTop = max(chromeTop, inner.paddingTop + inner.borderTopWidth)
                chromeLeft = max(chromeLeft, inner.paddingLeft + inner.borderLeftWidth)
                chromeBottom = max(chromeBottom, inner.paddingBottom + inner.borderBottomWidth)
                chromeRight = max(chromeRight, inner.paddingRight + inner.borderRightWidth)
            }
        }
        var outerStyle = style
        outerStyle.paddingTop += chromeTop
        outerStyle.paddingLeft += chromeLeft
        outerStyle.paddingBottom += chromeBottom
        outerStyle.paddingRight += chromeRight
        guard let blockRenderStyle = makeBlockRenderStyle(
            from: outerStyle,
            backgroundImage: backgroundImage
        ) else { return }
        let blockID = "outer-container-" + UUID().uuidString
        attributedString.addAttribute(
            HTMLAttributedStringBuilder.outerContainerBlockRenderStyleAttribute,
            value: blockRenderStyle,
            range: range
        )
        attributedString.addAttribute(
            HTMLAttributedStringBuilder.outerContainerBlockRenderIDAttribute,
            value: blockID,
            range: range
        )
    }

    private func hasExistingBlockDecoration(in attributedString: NSAttributedString, range: NSRange) -> Bool {
        guard range.length > 0 else { return false }
        var found = false
        attributedString.enumerateAttribute(
            HTMLAttributedStringBuilder.containerBlockRenderStyleAttribute,
            in: range
        ) { value, _, stop in
            guard value != nil else { return }
            found = true
            stop.pointee = true
        }
        return found
    }

    private func applyBlockDecorationAttributes(
        style: RenderStyle,
        to attributedString: NSMutableAttributedString,
        range: NSRange,
        blockImage: HTMLAttributedStringBuilder.BlockRenderStyle.BlockImage? = nil,
        backgroundImage: HTMLAttributedStringBuilder.BlockRenderStyle.BackgroundImage? = nil
    ) {
        guard range.length > 0 else { return }
        if let backgroundColor = style.backgroundColor?.uiColor {
            attributedString.addAttribute(
                HTMLAttributedStringBuilder.blockBackgroundColorAttribute,
                value: backgroundColor,
                range: range
            )
        }
        if let darkBackgroundColor = style.darkBackgroundColor?.uiColor {
            attributedString.addAttribute(
                HTMLAttributedStringBuilder.blockDarkBackgroundColorAttribute,
                value: darkBackgroundColor,
                range: range
            )
        }
        guard let blockRenderStyle = makeBlockRenderStyle(
            from: style,
            blockImage: blockImage,
            backgroundImage: backgroundImage
        ) else { return }
        let blockID = UUID().uuidString
        attributedString.addAttribute(
            HTMLAttributedStringBuilder.blockRenderStyleAttribute,
            value: blockRenderStyle,
            range: range
        )
        attributedString.addAttribute(
            HTMLAttributedStringBuilder.blockRenderIDAttribute,
            value: blockID,
            range: range
        )
    }

    private func applyContainerDecorationAttributes(
        style: RenderStyle,
        to attributedString: NSMutableAttributedString,
        range: NSRange,
        hugsContent: Bool = false,
        backgroundImage: HTMLAttributedStringBuilder.BlockRenderStyle.BackgroundImage? = nil
    ) {
        guard range.length > 0 else { return }
        // A descendant (e.g. a chat-bubble `<div>` floated inside a plain wrapper `<div>`) may
        // already carry its own container decoration attribute over part of this range.
        // `addAttribute` is "last write wins" per character for a given key, so blindly applying
        // the OUTER block's decoration here would silently overwrite — not layer with — the
        // descendant's, erasing its background/border/radius. Route the outer decoration to the
        // dedicated second layer instead (duokan double-frame: `div.aaa` mat around `div.bbb`).
        if hasExistingBlockDecoration(in: attributedString, range: range) {
            applyOuterContainerDecorationAttributes(
                style: style,
                to: attributedString,
                range: range,
                backgroundImage: backgroundImage
            )
            return
        }
        if let backgroundColor = style.backgroundColor?.uiColor {
            attributedString.addAttribute(
                HTMLAttributedStringBuilder.blockBackgroundColorAttribute,
                value: backgroundColor,
                range: range
            )
        }
        if let darkBackgroundColor = style.darkBackgroundColor?.uiColor {
            attributedString.addAttribute(
                HTMLAttributedStringBuilder.blockDarkBackgroundColorAttribute,
                value: darkBackgroundColor,
                range: range
            )
        }
        guard let blockRenderStyle = makeBlockRenderStyle(
            from: style,
            hugsContent: hugsContent,
            backgroundImage: backgroundImage
        ) else { return }
        let blockID = "container-" + UUID().uuidString
        attributedString.addAttribute(
            HTMLAttributedStringBuilder.containerBlockRenderStyleAttribute,
            value: blockRenderStyle,
            range: range
        )
        attributedString.addAttribute(
            HTMLAttributedStringBuilder.containerBlockRenderIDAttribute,
            value: blockID,
            range: range
        )
    }

    /// A decorated container (border/background/padding wrapping block children, e.g. an
    /// `aside.note` callout) draws its box by insetting the content rect outward by its
    /// border + padding (`drawBlockRenderables`). But each child block overwrites the
    /// paragraph style, so the container's own top/bottom margin + padding + border was
    /// never reserved as vertical space — the drawn box then overlapped the neighbouring
    /// block above and below (and adjacent callouts collided). Fold that inset back into
    /// the first child's `paragraphSpacingBefore` and the last child's `paragraphSpacing`.
    /// CSS margin collapse: CoreText adds `paragraphSpacing + nextParagraphSpacingBefore`
    /// between adjacent paragraphs, but the CSS box model collapses these into
    /// `max(margin-bottom, margin-top)`. Collapse every adjacent pair in the result
    /// so rendered spacing matches the authored CSS.
    private func collapseAdjacentParagraphSpacing(
        _ result: NSMutableAttributedString,
        honorStructuralInsets: Bool = true
    ) {
        guard result.length > 0 else { return }
        let ns = result.string as NSString
        let firstParaRange = ns.paragraphRange(for: NSRange(location: 0, length: 0))
        let firstEnd = firstParaRange.location + firstParaRange.length
        guard firstEnd < ns.length else { return }

        var prevRange = firstParaRange
        var currLoc = firstEnd
        while currLoc < ns.length {
            let currRange = ns.paragraphRange(for: NSRange(location: currLoc, length: 0))
            guard currRange.location > prevRange.location else { break }

            let prevAttrRange = NSRange(location: prevRange.location, length: prevRange.length)
            let currAttrRange = NSRange(location: currRange.location, length: currRange.length)

            if let prevPara = result.attribute(.paragraphStyle, at: prevRange.location, effectiveRange: nil) as? NSParagraphStyle,
               let currPara = result.attribute(.paragraphStyle, at: currRange.location, effectiveRange: nil) as? NSParagraphStyle {
                let spacing = prevPara.paragraphSpacing
                let spacingBefore = currPara.paragraphSpacingBefore
                if spacing != 0 || spacingBefore != 0 {
                    // CSS collapses *margins* only. A decorated container's padding+border share
                    // of the reserved spacing (folded in by `reserveContainerBlockInsets`) is
                    // structural: the drawn box extends outward by exactly that amount, so moving
                    // it to the neighbour would make the border overlap the neighbour's line
                    // (chat-bubble borders slicing through the sender name above them).
                    let prevStructural = honorStructuralInsets && spacing > 0
                        ? min(spacing, Self.containerNonCollapsibleInsets(in: result, paragraphRange: prevRange).bottom)
                        : 0
                    let currStructural = honorStructuralInsets && spacingBefore > 0
                        ? min(spacingBefore, Self.containerNonCollapsibleInsets(in: result, paragraphRange: currRange).top)
                        : 0
                    let previousMargin = spacing - prevStructural
                    let currentMargin = spacingBefore - currStructural
                    let collapsed: CGFloat
                    if previousMargin >= 0, currentMargin >= 0 {
                        collapsed = max(previousMargin, currentMargin)
                    } else if previousMargin <= 0, currentMargin <= 0 {
                        collapsed = min(previousMargin, currentMargin)
                    } else {
                        collapsed = previousMargin + currentMargin
                    }
                    if prevStructural > 0 || currStructural > 0 {
                        AppLogger.render("⟐ boxGap", context: [
                            "prevSpacing": Int(spacing),
                            "currBefore": Int(spacingBefore),
                            "prevStruct": Int(prevStructural),
                            "currStruct": Int(currStructural),
                            "collapsed": Int(collapsed),
                            "prevTail": String((result.string as NSString).substring(with: prevRange).suffix(6)),
                        ])
                    }
                    if let prevMutable = prevPara.mutableCopy() as? NSMutableParagraphStyle,
                       let currMutable = currPara.mutableCopy() as? NSMutableParagraphStyle {
                        prevMutable.paragraphSpacing = prevStructural + collapsed
                        currMutable.paragraphSpacingBefore = currStructural
                        result.addAttribute(.paragraphStyle, value: prevMutable, range: prevAttrRange)
                        result.addAttribute(.paragraphStyle, value: currMutable, range: currAttrRange)
                    }
                }
            }
            prevRange = currRange
            currLoc = currRange.location + currRange.length
        }
    }

    private func reserveContainerInsets(_ result: NSMutableAttributedString, style: RenderStyle) {
        guard !isVertical(style),
              style.borderTopWidth > 0 || style.borderBottomWidth > 0
                || style.paddingTop > 0 || style.paddingBottom > 0
        else { return }
        HTMLAttributedStringBuilder.reserveContainerBlockInsets(
            in: result,
            collapsibleTop: style.paragraphSpacingBefore,
            collapsibleBottom: style.paragraphSpacingAfter,
            paddingTop: style.paddingTop,
            paddingBottom: style.paddingBottom,
            borderTopWidth: style.borderTopWidth,
            borderBottomWidth: style.borderBottomWidth
        )
    }

    /// The padding+border share of a paragraph's reserved vertical spacing, present when the
    /// paragraph begins (`top`) or ends (`bottom`) a decorated container's attribute run.
    /// `reserveContainerBlockInsets` folds these into `paragraphSpacingBefore`/`paragraphSpacing`,
    /// and `drawBlockRenderables` extends the drawn box outward by exactly this amount — so
    /// margin-collapse and compact-spacing normalization must treat the share as structural.
    private static func containerNonCollapsibleInsets(
        in attributedString: NSAttributedString,
        paragraphRange: NSRange
    ) -> (top: CGFloat, bottom: CGFloat) {
        guard paragraphRange.length > 0,
              NSMaxRange(paragraphRange) <= attributedString.length
        else { return (0, 0) }
        // Only "does the container run start/end exactly at this paragraph edge" matters, which
        // the one character on either side of the edge decides. Searching the whole string made
        // `longestEffectiveRange` walk every attribute run the container value spans — all of
        // them when there is no container — so the per-paragraph collapse/normalize passes went
        // O(paragraphs × runs): 9–12 s of main-thread CPU for a 10 000-paragraph chapter
        // (Crashlytics 7fa0d0f7). The run's own values are compared exactly as before.
        let length = attributedString.length
        let start = paragraphRange.location
        let end = NSMaxRange(paragraphRange)
        var top: CGFloat = 0
        var bottom: CGFloat = 0
        var startRun = NSRange()
        if let style = attributedString.attribute(
            HTMLAttributedStringBuilder.containerBlockRenderStyleAttribute,
            at: start,
            longestEffectiveRange: &startRun,
            in: NSRange(location: max(0, start - 1), length: start > 0 ? 2 : 1)
        ) as? HTMLAttributedStringBuilder.BlockRenderStyle,
           startRun.location == start {
            top = style.paddingTop + style.borderTopWidth
        }
        var endRun = NSRange()
        if let style = attributedString.attribute(
            HTMLAttributedStringBuilder.containerBlockRenderStyleAttribute,
            at: end - 1,
            longestEffectiveRange: &endRun,
            in: NSRange(location: end - 1, length: end < length ? 2 : 1)
        ) as? HTMLAttributedStringBuilder.BlockRenderStyle,
           NSMaxRange(endRun) == NSMaxRange(paragraphRange) {
            bottom = style.paddingBottom + style.borderBottomWidth
        }
        return (top, bottom)
    }

    /// Renders a CSS-floated text block (`div.ot` / `div.se` instant-message bubble) as a
    /// shrink-to-fit, side-hugging, colored, rounded box — the way 多看-style EPUBs draw chat
    /// dialogue. The authored `float` + `display:inline-block` geometry has no CoreText analogue,
    /// so we synthesize it: measure the text's natural width, cap it at a fraction of the column,
    /// push the child text onto the float side via inherited block margins, and decorate the
    /// resulting narrow column with the bubble's background / border / corner radius.
    private func renderFloatBubble(
        children: [RenderableNode],
        style: RenderStyle,
        side: RenderFloatSide,
        ctx: RenderContext
    ) async -> NSAttributedString {
        let renderWidth = max(1, config.renderWidth)
        let availableWidth = max(1, renderWidth - ctx.inheritedBlockMarginLeft - ctx.inheritedBlockMarginRight)
        let padLeft = style.paddingLeft
        let padRight = style.paddingRight
        let borderLeft = style.borderLeftWidth
        let borderRight = style.borderRightWidth
        let horizontalChrome = padLeft + padRight + borderLeft + borderRight

        // Bubbles never exceed ~74% of the column; leave room for the opposite-side gutter so the
        // left/right distinction (sender vs. receiver) reads clearly.
        let maxTextWidth = max(1, availableWidth * 0.74 - horizontalChrome)
        let minTextWidth = min(maxTextWidth, ctx.baseSize * 2)

        // Pass 1 — render at full width purely to measure the text's natural (unwrapped) extent.
        let measureCtx = applyBlockStyle(style, to: ctx, isHeading: false)
        var compactMeasureCtx = measureCtx
        compactMeasureCtx.compactBlockSpacing = true
        let measured = await renderFloatBubbleChildren(children, ctx: compactMeasureCtx)
        let naturalWidth = naturalParagraphWidth(of: measured)
        let textWidth = max(minTextWidth, min(maxTextWidth, naturalWidth))

        // Pass 2 — re-render with the text pinned to the float side at the measured width. The
        // child paragraphs inherit these block margins, which become their head/tail indents.
        var bubbleCtx = applyBlockStyle(style, to: ctx, isHeading: false)
        bubbleCtx.compactBlockSpacing = true
        let addedLeft: CGFloat
        let addedRight: CGFloat
        switch side {
        case .right:
            addedLeft = max(0, availableWidth - textWidth - padRight - borderRight)
            addedRight = padRight + borderRight
        case .left:
            addedLeft = padLeft + borderLeft
            addedRight = max(0, availableWidth - textWidth - padLeft - borderLeft)
        }
        bubbleCtx.inheritedBlockMarginLeft = ctx.inheritedBlockMarginLeft + addedLeft
        bubbleCtx.inheritedBlockMarginRight = ctx.inheritedBlockMarginRight + addedRight

        let result = NSMutableAttributedString(
            attributedString: await renderFloatBubbleChildren(children, ctx: bubbleCtx)
        )
        guard result.length > 0 else { return result }
        markCompactBlockSpacing(
            result,
            range: NSRange(location: 0, length: result.length),
            reason: "floatBubble"
        )

        // Chat bubbles read left-aligned, never justified. The book's `p { text-align: justify }`
        // cascades into `.tk p`, and a justified line is stretched to the column width — which would
        // defeat the `hugsContent` box (it measures the un-justified glyph run). Force natural
        // alignment while preserving the side-pinning indents set above.
        let fullRange = NSRange(location: 0, length: result.length)
        var alignmentFixups: [(NSRange, NSMutableParagraphStyle)] = []
        result.enumerateAttribute(.paragraphStyle, in: fullRange, options: []) { value, range, _ in
            guard let para = value as? NSParagraphStyle, para.alignment == .justified else { return }
            let mutable = para.mutableCopy() as! NSMutableParagraphStyle
            mutable.alignment = .natural
            alignmentFixups.append((range, mutable))
        }
        for (range, para) in alignmentFixups {
            result.addAttribute(.paragraphStyle, value: para, range: range)
        }

        // Decorate the column with `hugsContent`, so the paginator sizes the box to the actual
        // laid-out glyphs (immune to column-width rounding) rather than `width`/`textAlign`. The
        // child text indents (above) still place the text on the float side; the box then hugs it.
        var boxStyle = style
        boxStyle.floatSide = nil
        boxStyle.width = textWidth
        boxStyle.marginLeft = 0
        boxStyle.marginRight = 0
        boxStyle.isHorizontallyCentered = false
        boxStyle.textAlign = (side == .right) ? .right : .left
        boxStyle.paragraphSpacingBefore = max(0, style.paragraphSpacingBefore)
        boxStyle.paragraphSpacingAfter = max(0, style.paragraphSpacingAfter)

        applyContainerDecorationAttributes(
            style: boxStyle,
            to: result,
            range: NSRange(location: 0, length: result.length),
            hugsContent: true
        )
        reserveContainerInsets(result, style: boxStyle)
        return result
    }

    /// Renders the children of a float bubble with an already-resolved block context (mirrors the
    /// child loop in `renderBlock` minus the decoration pass, which the caller applies itself).
    private func renderFloatBubbleChildren(
        _ children: [RenderableNode],
        ctx: RenderContext
    ) async -> NSAttributedString {
        let result = NSMutableAttributedString()
        for child in children {
            result.append(await render(node: child, ctx: ctx))
        }
        return result
    }

    /// Natural (single-line, unwrapped) width of the widest paragraph in an attributed string.
    /// Used to shrink-to-fit a chat bubble before the column width is constrained.
    private func naturalParagraphWidth(of attributed: NSAttributedString) -> CGFloat {
        guard attributed.length > 0 else { return 0 }
        let nsString = attributed.string as NSString
        var maxWidth: CGFloat = 0
        nsString.enumerateSubstrings(
            in: NSRange(location: 0, length: nsString.length),
            options: .byParagraphs
        ) { _, range, _, _ in
            guard range.length > 0 else { return }
            let paragraph = attributed.attributedSubstring(from: range)
            let line = CTLineCreateWithAttributedString(paragraph as CFAttributedString)
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            maxWidth = max(maxWidth, CGFloat(width))
        }
        return maxWidth
    }

    /// Loads the block's CSS background-image (decorative frame / texture) for the decoration box.
    private func loadBlockBackgroundImage(
        for style: RenderStyle
    ) async -> HTMLAttributedStringBuilder.BlockRenderStyle.BackgroundImage? {
        guard let src = style.backgroundImageSource, !src.isEmpty,
              let image = await ReaderDocumentTrace.measuring("blockBgImage", {
                  await config.imageLoader?(src)
              })
        else { return nil }
        return HTMLAttributedStringBuilder.BlockRenderStyle.BackgroundImage(
            image: image,
            size: style.backgroundImageSize,
            stretches: style.backgroundImageStretches,
            repeats: style.backgroundImageRepeats
        )
    }

    private func makeBlockRenderStyle(
        from style: RenderStyle,
        blockImage: HTMLAttributedStringBuilder.BlockRenderStyle.BlockImage? = nil,
        hugsContent: Bool = false,
        backgroundImage: HTMLAttributedStringBuilder.BlockRenderStyle.BackgroundImage? = nil
    ) -> HTMLAttributedStringBuilder.BlockRenderStyle? {
        // Dash pattern from the first side that actually has a border (matches the
        // inline-chip extraction; per-side mixed styles are not modeled).
        let borderSides: [(CGFloat, String?)] = [
            (style.borderTopWidth, style.borderTopStyle),
            (style.borderBottomWidth, style.borderBottomStyle),
            (style.borderLeftWidth, style.borderLeftStyle),
            (style.borderRightWidth, style.borderRightStyle)
        ]
        let presentSide = borderSides.first { $0.0 > 0 && $0.1 != "none" && $0.1 != "hidden" }
        let borderDash = Self.borderDashPattern(
            lineStyle: presentSide?.1,
            borderWidth: presentSide?.0 ?? 0
        )
        let renderStyle = HTMLAttributedStringBuilder.BlockRenderStyle(
            backgroundFillColor: style.backgroundColor?.uiColor,
            borderTopWidth: style.borderTopWidth,
            borderBottomWidth: style.borderBottomWidth,
            borderLeftWidth: style.borderLeftWidth,
            borderRightWidth: style.borderRightWidth,
            borderTopColor: style.borderTopColor?.uiColor,
            borderBottomColor: style.borderBottomColor?.uiColor,
            borderLeftColor: style.borderLeftColor?.uiColor,
            borderRightColor: style.borderRightColor?.uiColor,
            darkBackgroundFillColor: style.darkBackgroundColor?.uiColor,
            darkBorderTopColor: style.darkBorderTopColor?.uiColor,
            darkBorderBottomColor: style.darkBorderBottomColor?.uiColor,
            darkBorderLeftColor: style.darkBorderLeftColor?.uiColor,
            darkBorderRightColor: style.darkBorderRightColor?.uiColor,
            width: style.width,
            height: style.height,
            textAlign: nsTextAlignment(from: style.textAlign),
            isHorizontallyCentered: style.isHorizontallyCentered,
            paragraphSpacingBefore: style.paragraphSpacingBefore,
            visualOffsetBefore: style.visualOffsetBefore,
            paddingTop: style.paddingTop,
            paddingLeft: style.paddingLeft,
            paddingBottom: style.paddingBottom,
            paddingRight: style.paddingRight,
            blockImage: blockImage,
            borderRadius: style.borderRadius,
            avoidsPageBreakInside: style.avoidsPageBreakInside,
            hugsContent: hugsContent,
            backgroundImage: backgroundImage,
            borderDash: borderDash
        )
        return renderStyle.hasVisualDecoration ? renderStyle : nil
    }

    private func verticalInlineSpacer(advance: CGFloat, ctx: RenderContext) -> NSAttributedString {
        let spacer = NSMutableAttributedString(attributedString: RunDelegateProvider.makeVerticalSpacerPlaceholder(
            advance: advance,
            font: ctx.font,
            textColor: ctx.textColor
        ))
        let range = NSRange(location: 0, length: spacer.length)
        spacer.addAttributes(ctx.baseAttributes, range: range)
        spacer.addAttribute(HTMLAttributedStringBuilder.spacerRunAttribute, value: true, range: range)
        return spacer
    }

    private func nsTextAlignment(from align: RenderTextAlignment) -> NSTextAlignment {
        switch align {
        case .natural:  return .natural
        case .left:     return .left
        case .center:   return .center
        case .right:    return .right
        case .justify:  return .justified
        }
    }

    private func addSemanticTagIfNeeded(_ tag: String, to attributedString: NSMutableAttributedString) {
        guard attributedString.length > 0,
              HTMLAttributedStringBuilder.isSemanticHTML5Tag(tag)
        else { return }
        var rangesToTag: [NSRange] = []
        attributedString.enumerateAttribute(
            HTMLAttributedStringBuilder.semanticTagAttribute,
            in: NSRange(location: 0, length: attributedString.length),
            options: []
        ) { value, range, _ in
            if value == nil {
                rangesToTag.append(range)
            }
        }
        for range in rangesToTag {
            attributedString.addAttribute(
                HTMLAttributedStringBuilder.semanticTagAttribute,
                value: tag,
                range: range
            )
        }
    }

    // MARK: - RenderContext

    private struct RenderContext {
        var font: UIFont
        var fontFamilies: [String]
        var fontWeight: Int
        var forceBold: Bool
        var textColor: UIColor
        var hasCSSColor: Bool
        /// Dark `@media (prefers-color-scheme: dark)` variant of `textColor`, stored on the run via
        /// `cssSpecifiedDarkForegroundColorAttribute` so appearance changes can swap it in.
        var darkCSSColor: UIColor? = nil
        var kern: CGFloat
        var paragraphStyle: NSParagraphStyle
        var baselineOffset: CGFloat
        var lineHeightMultiple: CGFloat
        var linkHref: String?
        var ipaPronunciation: String?
        /// The `text-decoration` lines in effect, drawn by `ReaderTextDecorationRenderer`.
        var textDecorations: [RenderTextDecoration]
        /// `text-emphasis`, which `ReaderTextEmphasis.applyMarks` draws as ruby marks.
        var textEmphasis: RenderTextEmphasis? = nil
        var inheritedBlockMarginLeft: CGFloat
        var inheritedBlockMarginRight: CGFloat
        /// Inside a chat thread (`div.tk` of message bubbles): suppress the reader's body
        /// paragraph-spacing between the tightly-packed name labels and bubbles, so a large
        /// paragraph-gap setting doesn't blow the thread apart (Apple Books / Readest stay tight).
        var compactBlockSpacing: Bool = false
        /// True inside a decorated container (fill/border/background-image box, e.g. `.sys`):
        /// there the author's explicit `margin: 0` beats the reader's default paragraph spacing.
        var insideDecoratedContainer: Bool = false

        /// Records the body's base font size for heading proportional scaling.
        var baseSize: CGFloat

        /// The book's CJK typography, for text rendered apart from the chapter (notes).
        var cjkTypographyStyle: CJKTypographyStyle

        /// Authored 縦中横 of the element being rendered (inherited, as CSS has it).
        var textCombineUpright: TextCombineUpright = .none

        var baseAttributes: [NSAttributedString.Key: Any] {
            var attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: textColor,
                .kern: kern as NSNumber,
                .baselineOffset: baselineOffset as NSNumber,
                .paragraphStyle: paragraphStyle
            ]
            attrs.merge(
                UserReaderFontResolver.syntheticBoldAttributes(
                    for: font,
                    isBoldRequested: forceBold || fontWeight >= 600
                )
            ) { _, new in new }
            if hasCSSColor {
                attrs[HTMLAttributedStringBuilder.cssSpecifiedForegroundColorAttribute] = textColor
            }
            if let darkCSSColor {
                attrs[HTMLAttributedStringBuilder.cssSpecifiedDarkForegroundColorAttribute] = darkCSSColor
            }
            if let href = linkHref {
                // Tappable. Default link tint is applied in the `.anchor` case (only for links the
                // author left untouched), not here — keep the run's authored/inherited color.
                attrs[HTMLAttributedStringBuilder.internalLinkAttribute] = href
            }
            if let ipaPronunciation {
                attrs[HTMLAttributedStringBuilder.ipaPronunciationAttribute] = ipaPronunciation
            }
            if !textDecorations.isEmpty {
                attrs[HTMLAttributedStringBuilder.textDecorationAttribute] = ReaderTextDecorationMark(textDecorations)
            }
            return attrs
        }

        static func makeBody(config: Config, cjkTypographyStyle: CJKTypographyStyle) -> RenderContext {
            let font = UIFont.systemFont(ofSize: config.baseFontSize)
            let targetLineHeight = ReaderTypographyCorrection.targetLineHeight(
                font: font,
                fontSize: config.baseFontSize,
                lineHeightMultiple: config.lineHeightMultiple
            )
            let para = NSMutableParagraphStyle()
            para.minimumLineHeight = targetLineHeight
            para.maximumLineHeight = targetLineHeight
            para.paragraphSpacing = config.paragraphSpacing
            para.alignment = .natural
            para.hyphenationFactor = ReaderHyphenation.factor
            para.baseWritingDirection = config.baseWritingDirection
            return RenderContext(
                font: font,
                fontFamilies: config.fontFamily.map { [$0] } ?? [],
                fontWeight: 400,
                forceBold: config.isBold,
                textColor: config.textColor,
                hasCSSColor: false,
                kern: config.letterSpacing,
                paragraphStyle: para,
                baselineOffset: ReaderTypographyCorrection.baselineOffset(
                    font: font,
                    targetLineHeight: targetLineHeight
                ),
                lineHeightMultiple: config.lineHeightMultiple,
                textDecorations: [],
                inheritedBlockMarginLeft: 0,
                inheritedBlockMarginRight: 0,
                baseSize: config.baseFontSize,
                cjkTypographyStyle: cjkTypographyStyle
            )
        }
    }
}

// MARK: - UIFont Helpers (check weight / italic)

private extension UIFont {
    var isBold: Bool {
        fontDescriptor.symbolicTraits.contains(.traitBold)
    }
    var isItalic: Bool {
        fontDescriptor.symbolicTraits.contains(.traitItalic)
    }
}

/// Authored 縦中横 on one rendered text node. A class, so that two neighbouring nodes
/// never merge into one attribute run and stay separate cells.
final class TextCombineUprightMark: NSObject {
    let mode: TextCombineUpright

    init(mode: TextCombineUpright) {
        self.mode = mode
    }
}
