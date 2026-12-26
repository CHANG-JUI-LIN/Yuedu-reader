import YueduCoreText
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct ReaderRenderSettingsSnapshotInput: Equatable {
    let theme: String
    let textColor: PlatformColor
    let backgroundColor: PlatformColor
    let fontSize: CGFloat
    let lineHeightMultiple: CGFloat
    let lineSpacing: CGFloat
    let paragraphSpacing: CGFloat
    let letterSpacing: CGFloat
    var marginH: CGFloat
    var writingMode: ReaderWritingMode
    let fontPostScriptName: String?
    let isBold: Bool
    var bodyFontWeight: Int = ReaderBodyFontWeight.regular
    var chapterTitleStyle: ChapterTitleStyle
    let readerBackgroundImageURL: URL?
    let regexHighlightConfiguration: RegexHighlightConfiguration
    let readerStyleAppearance: ReaderStyleAppearance
    let readerStyleAssetRevision: UInt64
    let dialogueBubbleStyle: ReaderDialogueBubbleStyle
    /// The reader's window's pixel density (`@Environment(\.displayScale)`).
    var displayScale: CGFloat
    var textConversion: TextConversion = .original
    var translation: ReaderTranslationPresentation = .off
    var bookID: UUID? = nil
    var bottomJustify: Bool = false
    var usesBookSpacing: Bool = true
    var firstLineIndentEm: CGFloat = ReaderFirstLineIndent.default
    var bodyTextAlignment: ReaderBodyTextAlignment = .justified
}

enum ReaderRenderSurface {
    case paged(contentInsets: PlatformEdgeInsets, marginV: CGFloat, footerHeight: CGFloat)
    case scroll(contentInsets: PlatformEdgeInsets, marginV: CGFloat, footerHeight: CGFloat)
}

enum ReaderRenderSettingsSnapshotBuilder {
    static func make(
        input: ReaderRenderSettingsSnapshotInput,
        surface: ReaderRenderSurface
    ) -> ReaderRenderSettings {
        let contentInsets: PlatformEdgeInsets
        let marginV: CGFloat
        let footerHeight: CGFloat
        let isPaged: Bool
        switch surface {
        case let .paged(insets, verticalMargin, height):
            contentInsets = insets
            marginV = verticalMargin
            footerHeight = height
            isPaged = true
        case let .scroll(insets, verticalMargin, height):
            contentInsets = insets
            marginV = verticalMargin
            footerHeight = height
            isPaged = false
        }

        return ReaderRenderSettings(
            theme: input.theme,
            textColor: input.textColor,
            backgroundColor: input.backgroundColor,
            fontSize: input.fontSize,
            lineHeightMultiple: input.lineHeightMultiple,
            lineSpacing: input.lineSpacing,
            paragraphSpacing: input.paragraphSpacing,
            letterSpacing: input.letterSpacing,
            marginH: input.marginH,
            marginV: marginV,
            footerHeight: footerHeight,
            contentInsets: contentInsets,
            writingMode: input.writingMode,
            fontPostScriptName: input.fontPostScriptName,
            isBold: input.isBold,
            bodyFontWeight: input.bodyFontWeight,
            chapterTitleStyle: input.chapterTitleStyle,
            readerBackgroundImageURL: input.readerBackgroundImageURL,
            regexHighlightConfiguration: input.regexHighlightConfiguration,
            readerStyleAppearance: input.readerStyleAppearance,
            readerStyleAssetRevision: input.readerStyleAssetRevision,
            dialogueBubbleStyle: input.dialogueBubbleStyle,
            textConversion: input.textConversion,
            translation: input.translation,
            bookID: input.bookID,
            // A scroll column has no page bottom to reach.
            bottomJustify: isPaged && input.bottomJustify,
            usesBookSpacing: input.usesBookSpacing,
            firstLineIndentEm: input.firstLineIndentEm,
            bodyTextAlignment: input.bodyTextAlignment,
            displayScale: input.displayScale
        )
    }
}
