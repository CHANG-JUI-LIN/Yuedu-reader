#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreText
import YueduCoreTextTypography

/// A few lines laid out as the reader lays out a chapter of its own, for the settings pages that
/// preview a style on them: 章節標題樣式, 對話氣泡, 正規表示式高亮 and 閱讀設定's own. The lines are written as a
/// TXT chapter writes its HTML (`TXTChapterHTML`, the title through `OnlineChapterHTML`), styled
/// with the reader's sheet (`ReaderStyleSheet`) and laid out under the reader's configuration
/// (`BrowserLayoutConfigInputs`), so a preview is what a page shows under the same settings.
///
/// The lines are laid out in one column as tall as they are, the package's continuous layout,
/// as a scroll chapter's are: a page would put them where a page puts a short chapter. Nothing an
/// open book holds is touched: there is no engine, no footnote store (`FootnoteStore` is keyed by
/// chapter alone), and no typography decided for a book (`bookID` is nil).
struct ReaderStylePreview {
    /// What is drawn, in a space whose origin is the column's top left.
    let displayList: DisplayList
    /// How tall the lines stand: from the column's top to the bottom of the last thing laid out.
    /// The space a column keeps after its last paragraph is left out, as a page's last line
    /// leaves nothing below it to see.
    let height: CGFloat
    /// How wide the lines stand: the column's width, or in vertical writing all of its columns,
    /// the first at the right edge.
    var width: CGFloat = 0
    /// How far what is drawn reaches above the column's top and below `height`: a bubble's
    /// avatar and sticker may paint past its box (`BrowserHostDecoration.inkOutset`).
    var inkAbove: CGFloat = 0
    var inkBelow: CGFloat = 0

    /// The height a view needs to show all that is drawn.
    var drawnHeight: CGFloat { inkAbove + height + inkBelow }

    /// Nothing to draw: a hidden title with no text after it.
    var isEmpty: Bool { displayList.items.isEmpty }

    /// Lays out `title` (no heading when nil), then each line of `text` as a paragraph, in a
    /// column `width` wide under `settings`. They are written horizontally whatever the reader's
    /// writing mode, as none of the three styles is drawn in vertical writing, unless
    /// `verticalColumnHeight` is given: then in columns that tall, from right to left.
    @MainActor
    static func layout(title: String?, text: String, settings: ReaderRenderSettings,
                       width: CGFloat, verticalColumnHeight: CGFloat? = nil) async throws -> ReaderStylePreview {
        guard width.isFinite, width > 0 else {
            return ReaderStylePreview(displayList: .empty, height: 0)
        }
        let start = SourcePerfTrace.now
        var settings = settings
        let writingMode: ReaderWritingMode = verticalColumnHeight == nil ? .horizontal : .verticalRTL
        settings.writingMode = writingMode
        settings.bookID = nil
        var titleHTML = ""
        var images: [String: PlatformImage] = [:]
        if let title {
            let heading = try await TXTChapterHTML.title(title, settings: settings)
            titleHTML = heading.html
            if heading.art == .design {
                let shown = title.trimmingCharacters(in: .whitespacesAndNewlines)
                if let image = await BrowserAddedPicture.chapterTitle(shown)
                    .image(settings: settings, renderWidth: width, load: { _ in nil }) {
                    images[BrowserAddedPicture.chapterTitleName] = image
                }
            }
        }
        let html = TXTChapterHTML.html(titleHTML: titleHTML, paragraphs: TXTChapterHTML.paragraphs(of: text))
        let input = ReaderStyleSheet.applying(to: .currentCompatibility(html: html, cssTexts: [TXTChapterHTML.stylesheet]),
                                              settings: settings, readerChapters: true)
        // Drawing reads the rules' pictures and the bubbles' skins from the cache only.
        if settings.regexHighlightConfiguration.isEnabled {
            await ReaderStyleAssetStore.shared.prewarmRegexHighlightAssets(
                configuration: settings.regexHighlightConfiguration, appearance: settings.readerStyleAppearance)
        }
        if settings.dialogueBubbleStyle.isEnabled {
            await ReaderStyleAssetStore.shared.prewarmDialogueBubbleAssets(style: settings.dialogueBubbleStyle)
        }
        try Task.checkCancellation()
        let document = try await BrowserChapterDocument.parse(input: input)
        let configuration = BrowserLayoutConfigInputs(
            settings: settings,
            writingMode: writingMode,
            fontScalePolicy: PublicationFontScalePolicy.resolve(bodyInlineStyle: document.bodyInlineStyle),
            contentWidth: width,
            // A horizontal column has no height of its own; none of these lines is sized by one.
            contentHeight: verticalColumnHeight ?? width,
            textColor: settings.textColor,
            backgroundColor: settings.backgroundColor,
            contentInsets: .zero,
            cjkTypographyStyle: CJKTypographyStyleResolver.shared.style(
                for: CJKTypographyStyleResolver.textSample(fromHTML: html), book: nil,
                conversion: settings.textConversion, declaredLanguage: nil),
            publicationFontResolver: nil,
            // The lines are the reader's own, as a TXT chapter's are.
            textIsPrepared: true
        ).makeConfiguration()
        let evaluation = await BrowserChapterDocument.evaluate(document, configuration: configuration,
                                                               writingMode: writingMode)
        try Task.checkCancellation()
        let preview = try await lay(evaluation, store: BrowserLayoutImageStore(images))
        SourcePerfTrace.record("settings.stylePreview", "chars=\(text.utf16.count) width=\(Int(width))",
                               since: start, thresholdMs: 0)
        return preview
    }

    /// The layout itself, on a layout thread, as every chapter's is.
    private nonisolated static func lay(_ evaluation: sending BrowserChapterEvaluation,
                                        store: BrowserLayoutImageStore) async throws -> sending ReaderStylePreview {
        let column = try await LayoutStack.run(evaluation) { evaluation in
            try HTMLLayoutDocument(evaluation: evaluation, imageLoader: { store.image(for: $0) })
                .prepareContinuous(validateCapabilities: false).makeDocument(paintsPageBackground: false)
        }
        var bottom: CGFloat = 0
        var ink = CGRect.null
        for item in column.displayList.items {
            switch item {
            case .text(let text): bottom = max(bottom, text.rect.rawValue.maxY)
            case .image(let image): bottom = max(bottom, image.rect.rawValue.maxY)
            case .fill(let fill):
                guard !fill.isBackgroundPaint else { continue }
                bottom = max(bottom, fill.rect.rawValue.maxY)
                ink = ink.union(fill.inkRect)
            }
        }
        let height = min(bottom, column.contentSize.height)
        return ReaderStylePreview(displayList: column.displayList, height: height,
                                  width: column.contentSize.width,
                                  inkAbove: ink.isNull ? 0 : max(0, -ink.minY),
                                  inkBelow: ink.isNull ? 0 : max(0, ink.maxY - height))
    }
}
