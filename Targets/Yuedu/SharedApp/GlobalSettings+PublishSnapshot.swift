import Foundation

extension GlobalSettings {
    /// Call from the `didSet` of every property `GlobalSettingsSnapshot` mirrors, and at the
    /// end of `init` (which runs no `didSet`).
    func publishSnapshot() {
        let snapshot = GlobalSettingsSnapshot(
            commentBubbleFollowsSourceSVG: commentBubbleFollowsSourceSVG,
            commentBubblePresetMode: commentBubblePresetMode,
            commentBubbleSelectedCustomStyleID: commentBubbleSelectedCustomStyleID,
            commentBubbleSelectedCustomStyle: commentBubbleSelectedCustomStyle,
            commentBubbleScale: commentBubbleScale,
            commentBubbleMaxCount: commentBubbleMaxCount,
            commentCardChoices: commentCardChoices,
            commentCardCustomStyles: commentCardCustomStyles,
            selectedReaderFontPostScript: selectedReaderFontPostScript,
            readerTextUnderlineDecorationEnabled: readerTextUnderlineDecorationEnabled,
            readerTextUnderlineDecorationColorHex: readerTextUnderlineDecorationColorHex,
            readerTextUnderlineThickness: readerTextUnderlineThickness,
            readerTextUnderlineOffset: readerTextUnderlineOffset,
            readerTextUnderlineStyle: readerTextUnderlineStyle,
            searchCacheDays: searchCacheDays,
            httpTtsUrlTemplate: httpTtsUrlTemplate,
            httpTtsHeaders: httpTtsHeaders,
            activeTTSSource: activeTTSSource
        )
        GlobalSettingsSnapshot.publish(snapshot)
    }
}
