import SwiftUI

extension ReaderDocumentStyleFingerprint {
    /// The global document styles as they stand, for a reader on `theme`.
    @MainActor
    init(settings: GlobalSettings, theme: ReaderTheme) {
        let anyCommentCardTemplateWorn = ReaderCommentCardKind.allCases.contains {
            settings.wornCommentCardTemplate(for: $0) != nil
        }
        self.init(
            commentBubbleFollowsSourceSVG: settings.commentBubbleFollowsSourceSVG,
            commentBubblePresetMode: settings.commentBubblePresetMode,
            commentBubbleCustomStyles: settings.commentBubbleCustomStyles,
            commentBubbleSelectedCustomStyleID: settings.commentBubbleSelectedCustomStyleID,
            commentBubbleScale: settings.commentBubbleScale,
            commentBubbleMaxCount: settings.commentBubbleMaxCount,
            commentCardChoices: settings.commentCardChoices,
            commentCardCustomStyles: settings.commentCardCustomStyles,
            commentCardTextColorHex: anyCommentCardTemplateWorn ? theme.uiTextColor.rgbHex : nil,
            commentCardAccentHex: anyCommentCardTemplateWorn ? theme.commentCardAccent.rgbHex : nil,
            readerTextUnderlineDecorationEnabled: settings.readerTextUnderlineDecorationEnabled,
            readerTextUnderlineDecorationColorHex: settings.readerTextUnderlineDecorationColorHex,
            readerTextUnderlineStyle: settings.readerTextUnderlineStyle,
            readerTextUnderlineThickness: settings.readerTextUnderlineThickness,
            readerTextUnderlineOffset: settings.readerTextUnderlineOffset
        )
    }
}
