import Foundation
import os

/// The settings that code off the main thread reads: chapter building (comment bubbles, the
/// reader font), page prerendering (the text underline), search, and network TTS.
/// `GlobalSettings` is main-actor state the UI mutates; these readers get a copy instead,
/// replaced whenever one of its fields changes.
///
/// Read it once per operation (`let settings = GlobalSettingsSnapshot.current`) so one bubble's cache
/// key and image, or one TTS request's template and headers, come from the same settings.
///
/// A SwiftUI view that draws through these readers does not observe the snapshot; it must read
/// the `GlobalSettings` properties it depends on itself.
struct GlobalSettingsSnapshot: Sendable, Equatable {
    var commentBubbleFollowsSourceSVG: Bool
    var commentBubblePresetMode: ReaderCommentBubblePresetMode
    var commentBubbleSelectedCustomStyleID: UUID?
    /// The selected style itself, not only its ID: editing a style in place keeps the ID and
    /// changes the SVG, and the bubble image cache keys on that.
    var commentBubbleSelectedCustomStyle: ReaderCommentBubbleCustomStyle?
    var commentBubbleScale: Double
    var commentBubbleMaxCount: Int
    /// The card templates and which one each kind wears; the templates themselves, not
    /// only IDs, for the same reason as `commentBubbleSelectedCustomStyle`.
    var commentCardChoices: ReaderCommentCardChoices
    var commentCardCustomStyles: [ReaderCommentCardCustomStyle]
    var selectedReaderFontPostScript: String?

    var readerTextUnderlineDecorationEnabled: Bool
    var readerTextUnderlineDecorationColorHex: UInt32
    var readerTextUnderlineThickness: Double
    var readerTextUnderlineOffset: Double
    var readerTextUnderlineStyle: ReaderTextUnderlineStyle

    var searchCacheDays: Int

    var httpTtsUrlTemplate: String
    var httpTtsHeaders: [String: String]
    var activeTTSSource: ImportedTTSSource?
}

extension GlobalSettingsSnapshot {
    /// Published by the app's settings store when it is created and on every change to a field
    /// this mirrors (`GlobalSettings.publishSnapshot()`).
    private nonisolated static let published = OSAllocatedUnfairLock<GlobalSettingsSnapshot?>(initialState: nil)

    /// The settings as last published, for readers off the main thread.
    nonisolated static var current: GlobalSettingsSnapshot {
        guard let snapshot = published.withLock({ $0 }) else {
            // `GlobalSettings.shared` is created on main in `yuedu_appApp.init`, which also runs
            // before hosted unit tests; every reader comes after it.
            preconditionFailure("GlobalSettingsSnapshot.current read before GlobalSettings.shared was created")
        }
        return snapshot
    }

    nonisolated static func publish(_ snapshot: GlobalSettingsSnapshot) {
        published.withLock { $0 = snapshot }
    }
}

extension GlobalSettingsSnapshot {
    /// The template `kind` wears, or nil when the source's own card is drawn.
    func wornCommentCardTemplate(for kind: ReaderCommentCardKind) -> ReaderCommentCardStyleLibrary.WornTemplate? {
        ReaderCommentCardStyleLibrary.wornTemplate(
            for: kind,
            choice: commentCardChoices[kind],
            styles: commentCardCustomStyles
        )
    }
}
