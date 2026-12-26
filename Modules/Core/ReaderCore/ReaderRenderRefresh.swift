import CoreGraphics
import Foundation

enum ReaderDisplayMode: Equatable {
    case paged
    case scroll
}

enum ReaderRenderRefreshIntent: Equatable {
    case layout
    /// Global document styles changed without changing ReaderRenderSettings.
    case documentStyle
    case appearance
    case chapterContent(Int)
    case modeActivation
}

struct ReaderRenderRefreshRequest: Equatable {
    let intent: ReaderRenderRefreshIntent
    let mode: ReaderDisplayMode
    /// Not applied for `.chapterContent`: a chapter arriving changes no setting, and its request
    /// may have been built before one that did (`EPUBPageRenderer.beginRefreshTransaction`).
    let settings: ReaderRenderSettings
    let position: CoreTextReadingPosition
    let viewportSize: CGSize
}

enum ReaderRenderRefreshFailure: Error, Equatable {
    case engineUnavailable(ReaderDisplayMode)
    case layoutUnavailable(Int)
    case scrollViewportUnavailable
    case scrollLayoutUnavailable(Int)
}

enum ReaderRenderRefreshResult: Equatable {
    case completed(transactionID: UInt64)
    case superseded(transactionID: UInt64)
    case failed(transactionID: UInt64, failure: ReaderRenderRefreshFailure)

    var isCompleted: Bool {
        if case .completed = self {
            return true
        }
        return false
    }
}

struct ReaderVisibleRefreshCommit: Equatable {
    let transactionID: UInt64
    let mode: ReaderDisplayMode
    let position: CoreTextReadingPosition
}

struct ReaderScrollNavigationRequest: Equatable {
    let version: UInt64
    let position: CoreTextReadingPosition
}

/// Values read from global settings while CoreText builds chapter content.
/// They are intentionally separate from `ReaderRenderSettings`: these values
/// change the attributed chapter output, but do not describe pagination
/// geometry or the active renderer's viewport.
struct ReaderDocumentStyleFingerprint: Equatable {
    let commentBubbleFollowsSourceSVG: Bool
    let commentBubblePresetMode: ReaderCommentBubblePresetMode
    let commentBubbleCustomStyles: [ReaderCommentBubbleCustomStyle]
    let commentBubbleSelectedCustomStyleID: UUID?
    let commentBubbleScale: Double
    let commentBubbleMaxCount: Int
    let commentCardChoices: ReaderCommentCardChoices
    let commentCardCustomStyles: [ReaderCommentCardCustomStyle]
    /// The reading text colour while any card wears a template. A template card bakes it,
    /// and day or night, into its image, which a theme change's recolouring cannot reach;
    /// nil while every card is the source's own, so a theme change stays a repaint.
    let commentCardTextColorHex: UInt32?
    /// The background's card accent (`ReaderTheme.commentCardAccent`) while any card wears a
    /// template, for the same reason: a reader's own text colour can stay the same across a
    /// change of background whose accent does not.
    let commentCardAccentHex: UInt32?
    let readerTextUnderlineDecorationEnabled: Bool
    let readerTextUnderlineDecorationColorHex: UInt32
    let readerTextUnderlineStyle: ReaderTextUnderlineStyle
    let readerTextUnderlineThickness: Double
    let readerTextUnderlineOffset: Double
}

enum RegexHighlightRefreshKind: Equatable, Sendable {
    case redraw
    case relayout
}

enum RegexHighlightRefreshPolicy {
    private struct ActiveRuleSignature: Equatable {
        let id: String
        let pattern: String
        let options: RegexHighlightOptions
    }

    private struct TypographySignature: Equatable {
        let fontPostScriptName: String?
        let fontSize: Double?
        let fontWeight: Int?
        let italic: Bool?
        let letterSpacing: Double?
        let lineHeight: Double?
        /// 漸層文字 gives each character its own colour run, and CoreText does not kern
        /// or join letters across runs: turning it on or off can move Latin text, so the
        /// lines are broken again. Its colours alone are a repaint.
        let hasGradient: Bool
    }

    static func classify(
        from old: RegexHighlightConfiguration,
        to new: RegexHighlightConfiguration
    ) -> RegexHighlightRefreshKind {
        guard old.version == new.version, old.isEnabled == new.isEnabled else {
            return .relayout
        }

        let oldEnabled = old.isEnabled ? old.evaluationRules.filter(\.isEnabled) : []
        let newEnabled = new.isEnabled ? new.evaluationRules.filter(\.isEnabled) : []
        let oldRules = oldEnabled.map {
            ActiveRuleSignature(id: $0.id, pattern: $0.pattern, options: $0.options)
        }
        let newRules = newEnabled.map {
            ActiveRuleSignature(id: $0.id, pattern: $0.pattern, options: $0.options)
        }
        guard oldRules == newRules else { return .relayout }

        for (oldRule, newRule) in zip(oldEnabled, newEnabled) {
            if typography(oldRule.lightStyle.text) != typography(newRule.lightStyle.text)
                || typography(oldRule.darkStyle.text) != typography(newRule.darkStyle.text) {
                return .relayout
            }
        }
        return .redraw
    }

    private static func typography(_ style: ReaderStyleTextStyle) -> TypographySignature {
        TypographySignature(
            fontPostScriptName: style.fontPostScriptName,
            fontSize: style.fontSize,
            fontWeight: style.fontWeight,
            italic: style.italic,
            letterSpacing: style.letterSpacing,
            lineHeight: style.lineHeight,
            hasGradient: style.effectiveGradient != nil
        )
    }
}

extension ReaderRenderSettings {
    /// Classifies a settings snapshot without making the SwiftUI layer know
    /// which fields affect pagination and which only recolor an existing page.
    func refreshIntent(comparedTo old: ReaderRenderSettings) -> ReaderRenderRefreshIntent? {
        let regexRefresh = regexHighlightConfiguration == old.regexHighlightConfiguration
            ? nil
            : RegexHighlightRefreshPolicy.classify(
                from: old.regexHighlightConfiguration,
                to: regexHighlightConfiguration
            )
        let layoutChanged =
            fontSize != old.fontSize
            || lineHeightMultiple != old.lineHeightMultiple
            || lineSpacing != old.lineSpacing
            || paragraphSpacing != old.paragraphSpacing
            || letterSpacing != old.letterSpacing
            || marginH != old.marginH
            || marginV != old.marginV
            || footerHeight != old.footerHeight
            || contentInsets != old.contentInsets
            || writingMode != old.writingMode
            || fontPostScriptName != old.fontPostScriptName
            || isBold != old.isBold
            || bodyFontWeight != old.bodyFontWeight
            || chapterTitleStyle != old.chapterTitleStyle
            // 對話氣泡 rewrites paragraph alignment and indents while the string
            // is built, so it is a layout change, not a repaint.
            || dialogueBubbleStyle != old.dialogueBubbleStyle
            // 繁簡轉換 swaps characters while the string is built.
            || textConversion != old.textConversion
            // 整章翻譯 splices translations into the string.
            || translation != old.translation
            // 底部對齊 moves line origins, which pagination stores in each page.
            || bottomJustify != old.bottomJustify
            // 套用書本間距 decides each paragraph's line height and spacing while the string is built.
            || usesBookSpacing != old.usesBookSpacing
            // 段首縮排 and 對齊 are baked into each paragraph style.
            || firstLineIndentEm != old.firstLineIndentEm
            || bodyTextAlignment != old.bodyTextAlignment
            || regexRefresh == .relayout

        if layoutChanged { return .layout }

        let appearanceChanged =
            theme != old.theme
            || textColor != old.textColor
            || backgroundColor != old.backgroundColor
            || readerBackgroundImageURL != old.readerBackgroundImageURL
            || readerStyleAppearance != old.readerStyleAppearance
            || readerStyleAssetRevision != old.readerStyleAssetRevision
            || regexRefresh == .redraw

        return appearanceChanged ? .appearance : nil
    }
}

enum ReaderVisibleRefreshOutcome: Equatable {
    case applied
    case failed(ReaderRenderRefreshFailure)
}
