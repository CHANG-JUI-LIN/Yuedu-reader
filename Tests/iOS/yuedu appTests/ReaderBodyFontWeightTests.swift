import Testing
import UIKit
@testable import yuedu_app

@Suite("Reader body font weight (FB-71)")
struct ReaderBodyFontWeightTests {

    @Test("the 粗體 flag decides which side of bold the stored weight lands on")
    func effectiveWeightFollowsBoldFlag() {
        #expect(ReaderBodyFontWeight.effective(weight: 400, isBold: false) == 400)
        #expect(ReaderBodyFontWeight.effective(weight: 300, isBold: false) == 300)
        #expect(ReaderBodyFontWeight.effective(weight: 600, isBold: false) == 600)
        // A theme turned 粗體 off over a bold weight: regular.
        #expect(ReaderBodyFontWeight.effective(weight: 800, isBold: false) == 400)
        // A theme turned 粗體 on over a regular weight: bold.
        #expect(ReaderBodyFontWeight.effective(weight: 400, isBold: true) == 700)
        #expect(ReaderBodyFontWeight.effective(weight: 900, isBold: true) == 900)
    }

    @Test("stored weights round to a step inside 100...900")
    func clampedRoundsToSteps() {
        #expect(ReaderBodyFontWeight.clamped(0) == 100)
        #expect(ReaderBodyFontWeight.clamped(1_000) == 900)
        #expect(ReaderBodyFontWeight.clamped(451) == 500)
    }

    @Test("faces the engines ask for move by the body weight from what they assumed")
    func shiftedKeepsAuthoredDistance() {
        #expect(ReaderBodyFontWeight.shifted(400, body: 400) == 400)
        #expect(ReaderBodyFontWeight.shifted(700, body: 400) == 700)
        #expect(ReaderBodyFontWeight.shifted(400, body: 300) == 300)
        #expect(ReaderBodyFontWeight.shifted(700, body: 300) == 600)
        // A bold body: the engines already asked for 700.
        #expect(ReaderBodyFontWeight.shifted(700, body: 800) == 800)
        #expect(ReaderBodyFontWeight.shifted(700, body: 900) == 900)
        #expect(ReaderBodyFontWeight.shifted(900, body: 900) == 900)
    }

    @Test("render settings lay the body out at the effective weight")
    func renderSettingsFontWeight() {
        var settings = ReaderRenderSettings(
            theme: "light", textColor: .black, backgroundColor: .white, fontSize: 18,
            lineHeightMultiple: 1.5, lineSpacing: 0, paragraphSpacing: 0, letterSpacing: 0,
            marginH: 20, marginV: 20, footerHeight: 0, contentInsets: .zero
        )
        #expect(settings.fontWeight == 400)
        settings.bodyFontWeight = 500
        #expect(settings.fontWeight == 500)
        settings.isBold = true
        #expect(settings.fontWeight == 700)
    }
}
