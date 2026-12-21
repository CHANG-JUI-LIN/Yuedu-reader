@testable import YueduCoreText
import Testing
import UIKit
@testable import yuedu_app

/// 套用書本間距 (feedback #97): an EPUB whose stylesheet sets `line-height` and paragraph
/// margins kept the reader's 行距／段距 sliders out of reach, so EPUB had no spacing row at
/// all. With the switch on, the book's CSS still wins (today's look); off, the reader's own
/// spacing replaces it everywhere in the chapter.
@Suite("EPUB book spacing override", .serialized)
struct EPUBBookSpacingOverrideTests {

    private static let fontSize: CGFloat = 20
    private static let lineHeightMultiple: CGFloat = 1.3
    private static let paragraphSpacing: CGFloat = 7

    private static func settings() -> ReaderRenderSettings {
        ReaderRenderSettings(
            theme: "test",
            textColor: .black,
            backgroundColor: .white,
            fontSize: fontSize,
            lineHeightMultiple: lineHeightMultiple,
            lineSpacing: 0,
            paragraphSpacing: paragraphSpacing,
            letterSpacing: 0,
            marginH: 0,
            marginV: 0,
            footerHeight: 0,
            contentInsets: .zero
        )
    }

    @Test
    func togglingBookSpacingRelaysOut() {
        let on = Self.settings()
        var off = on
        off.usesBookSpacing = false
        #expect(off.refreshIntent(comparedTo: on) == .layout)
    }

    @Test
    func epubOffersTheSpacingSliders() {
        #expect(EPUBBookDocument.supportedCapabilities.contains(.spacing))
    }
}
