import Testing
import UIKit
@testable import yuedu_app

/// What a browser page draws for the sentence TTS is speaking and for the line a search
/// jumped to, from 朗讀高亮's settings.
struct ReaderPlaybackHighlightStyleTests {
    private static func settings(enabled: Bool = true, colorHex: UInt32 = 0xFF0000, boxEnabled: Bool = false,
                                 boxStyleRaw: Int = 0, boxColorHex: UInt32 = 0x336699) -> ReaderPlaybackHighlightStyle.Settings {
        .init(enabled: enabled, colorHex: colorHex, boxEnabled: boxEnabled, boxStyleRaw: boxStyleRaw, boxColorHex: boxColorHex)
    }

    @Test func aSearchHitShowsWhatever朗讀高亮Says() {
        for settings in [Self.settings(enabled: false), Self.settings(boxEnabled: true)] {
            let style = ReaderPlaybackHighlightStyle.resolve(isSearchHit: true, settings: settings)
            #expect(style == ReaderPlaybackHighlightStyle(fillColor: DSUIColor.readerSearchHit, box: nil))
        }
    }

    @Test func narrationWith朗讀高亮OffDrawsNothing() {
        #expect(ReaderPlaybackHighlightStyle.resolve(isSearchHit: false, settings: Self.settings(enabled: false)) == nil)
    }

    @Test func narrationTakesTheChosenColour() throws {
        let style = try #require(ReaderPlaybackHighlightStyle.resolve(isSearchHit: false, settings: Self.settings()))
        #expect(style.fillColor == UIColor(rgbHex: 0xFF0000).withAlphaComponent(0.28))
        #expect(style.box == nil)
    }

    @Test func the底色框TakesItsStyleAndColour() throws {
        let solid = try #require(ReaderPlaybackHighlightStyle.resolve(
            isSearchHit: false, settings: Self.settings(boxEnabled: true, boxStyleRaw: 0)))
        #expect(solid.box?.style == .solid)
        #expect(solid.box?.color == UIColor(rgbHex: 0x336699))
        let unknown = try #require(ReaderPlaybackHighlightStyle.resolve(
            isSearchHit: false, settings: Self.settings(boxEnabled: true, boxStyleRaw: 99)))
        #expect(unknown.box?.style == .gradientPill)
    }
}
