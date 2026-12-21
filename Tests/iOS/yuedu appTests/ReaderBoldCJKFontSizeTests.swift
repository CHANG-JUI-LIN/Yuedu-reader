@testable import YueduCoreText
import Testing
import CoreText
import Foundation
import UIKit
@testable import yuedu_app

/// 粗體 must not change how big the text is drawn.
///
/// The reader's font cascade used to hand CoreText fallback descriptors built with
/// `size: 0` ("inherit the primary's size"). That inherits only while CoreText can
/// use the descriptor as written; with a bold primary it re-matches each fallback
/// against the bold trait, and the re-matched descriptor keeps the literal `0`,
/// which resolves to CoreText's 12pt default. Latin glyphs came from the primary
/// font and stayed at the reader size, so switching 粗體 on shrank only the CJK
/// text — from 20pt to 12pt.
struct ReaderBoldCJKFontSizeTests {

    /// The cascade itself, without the renderer around it: a bold primary must still
    /// draw its CJK fallback at the requested size.
    @Test(arguments: [false, true])
    func cascadeFallbackKeepsRequestedSize(isBold: Bool) throws {
        let size: CGFloat = 20
        let primary = UIFont.systemFont(ofSize: size, weight: isBold ? .bold : .regular)
        let cascaded = ReaderFontCascade.preservingPrimary(primary, size: size)
        let attributed = NSAttributedString(string: "測", attributes: [.font: cascaded])
        let line = CTLineCreateWithAttributedString(attributed)
        let run = try #require((CTLineGetGlyphRuns(line) as! [CTRun]).first)
        let attributes = CTRunGetAttributes(run) as NSDictionary
        let font = try #require(attributes[kCTFontAttributeName]) as! CTFont
        #expect(CTFontGetSize(font) == size)
    }
}
