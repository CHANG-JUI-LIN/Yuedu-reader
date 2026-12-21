import CoreText
import Foundation
import Testing
import UIKit
import YueduCoreTextTypography
@testable import yuedu_app

// MARK: - CJK 排版後處理器

@Suite("CJKTypographyProcessor", .serialized)
struct CJKTypographyProcessorTests {

    // MARK: 標點間距

    @Test("相鄰標點的間距交給 CJKTypography.applySpacing，處理器不改 kern")
    func spacingIsLeftToTheCJKPass() {
        // The legacy renderer runs `CJKTypography.apply`, which squeezes adjacent marks as
        // CLREQ and JLREQ allow, before this processor; a second squeeze here would take
        // the space twice.
        let font = UIFont.systemFont(ofSize: 20)
        for sample in ["」「", "。，", "「（", "……】", "。」"] {
            let attr = NSMutableAttributedString(string: sample, attributes: [.font: font])
            attr.addAttribute(.kern, value: CGFloat(-5), range: NSRange(location: 0, length: 1))

            let result = CJKTypographyProcessor.apply(to: attr)

            #expect(result.isEqual(to: attr), "\(sample)")
        }
    }

    @Test("一般 ASCII 文字不加 kern")
    func asciiTextUnchanged() {
        let attr = NSAttributedString(string: "Hello World")
        let result = CJKTypographyProcessor.apply(to: attr)

        let kern = result.attribute(.kern, at: 0, effectiveRange: nil) as? CGFloat ?? 0
        #expect(kern == 0.0)
    }

    @Test("開括號後接一般字不加 kern")
    func openingThenNormalNokern() {
        let font = UIFont.systemFont(ofSize: 20)
        let attr = NSAttributedString(string: "「你好", attributes: [.font: font])
        let result = CJKTypographyProcessor.apply(to: attr)

        let kern = result.attribute(.kern, at: 0, effectiveRange: nil) as? CGFloat ?? 0
        #expect(kern == 0.0)
    }

    @Test("單字元輸入直接回傳不修改")
    func singleCharacterSkipped() {
        let attr = NSAttributedString(string: "。")
        let result = CJKTypographyProcessor.apply(to: attr)
        #expect(result.length == 1)
        let kern = result.attribute(.kern, at: 0, effectiveRange: nil) as? CGFloat ?? 0
        #expect(kern == 0.0)
    }

    @Test("空字串回傳空字串")
    func emptyStringReturnedUnchanged() {
        let attr = NSAttributedString(string: "")
        let result = CJKTypographyProcessor.apply(to: attr)
        #expect(result.length == 0)
    }

    @Test("中文和半形英文數字邊界不再插入自動 kern 且不改字串長度")
    func cjkLatinBoundariesApplyPositiveKernWithoutChangingStringLength() {
        // CJK↔Latin auto-spacing ("pangu" kern) was removed deliberately (see
        // CJKTypographyProcessor: glyph-level spacing broke text selection rects);
        // the processor must leave these boundaries untouched.
        let font = UIFont.systemFont(ofSize: 16)
        let attr = NSAttributedString(string: "使用Swift 6的CoreText", attributes: [.font: font])

        let result = CJKTypographyProcessor.apply(to: attr)

        #expect(result.string == attr.string)
        #expect(result.length == attr.length)
        let cjkToLatin = result.attribute(.kern, at: 1, effectiveRange: nil) as? CGFloat ?? 0
        let latinToCJK = result.attribute(.kern, at: 8, effectiveRange: nil) as? CGFloat ?? 0
        #expect(cjkToLatin == 0)
        #expect(latinToCJK == 0)
    }

    @Test("英文雙引號轉為左右彎引號")
    func englishDoubleQuotesBecomeDirectionalCurlyQuotes() {
        let attr = NSAttributedString(string: #"He said, "Hello.""#)

        let result = CJKTypographyProcessor.apply(to: attr)

        #expect(result.string == "He said, \u{201C}Hello.\u{201D}")
        #expect(result.length == attr.length)
    }

    @Test("英文彎引號使用 Latin serif glyph 而不是 CJK 字體 glyph")
    func englishCurlyQuotesUseLatinSerifFont() throws {
        let cjkFont = try #require(UIFont(name: "PingFangSC-Regular", size: 20))
        let attr = NSAttributedString(string: "\u{201C}What\u{2019}s two plus two?\u{201D}", attributes: [.font: cjkFont])

        let result = CJKTypographyProcessor.apply(to: attr)

        #expect(result.string == "\u{201C}What\u{2019}s two plus two?\u{201D}")
        let openingQuoteFont = try #require(result.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        let apostropheFont = try #require(result.attribute(.font, at: 5, effectiveRange: nil) as? UIFont)
        let closingQuoteFont = try #require(result.attribute(.font, at: result.length - 1, effectiveRange: nil) as? UIFont)
        let bodyFont = try #require(result.attribute(.font, at: 1, effectiveRange: nil) as? UIFont)

        #expect(openingQuoteFont.fontName.contains("Georgia"))
        #expect(apostropheFont.fontName.contains("Georgia"))
        #expect(closingQuoteFont.fontName.contains("Georgia"))
        #expect(bodyFont.fontName == cjkFont.fontName)
    }

    @Test("英文縮寫與所有格單引號轉為右彎 apostrophe")
    func englishApostrophesBecomeRightCurlyApostrophes() {
        let attr = NSAttributedString(string: "I'm James' friend.")

        let result = CJKTypographyProcessor.apply(to: attr)

        #expect(result.string == "I\u{2019}m James\u{2019} friend.")
        #expect(result.length == attr.length)
    }

    @Test("半形單引號包住非英文內容時仍轉為左右引號")
    func nonEnglishSingleQuotesBecomeDirectionalCurlyQuotes() {
        let attr = NSAttributedString(string: "他說'你好'再見")

        let result = CJKTypographyProcessor.apply(to: attr)

        #expect(result.string == "他說\u{2018}你好\u{2019}再見")
        #expect(result.length == attr.length)
    }

    // MARK: 字元分類器

    @Test("閉括號分類器識別句末標點")
    func isClosingRecognizesClosingMarks() {
        #expect(CJKTypographyProcessor.isClosing("。"))
        #expect(CJKTypographyProcessor.isClosing("」"))
        #expect(CJKTypographyProcessor.isClosing("）"))
        #expect(CJKTypographyProcessor.isClosing("，"))
        #expect(CJKTypographyProcessor.isClosing("！"))
        #expect(!CJKTypographyProcessor.isClosing("「"))
        #expect(!CJKTypographyProcessor.isClosing("A"))
        #expect(!CJKTypographyProcessor.isClosing("你"))
    }

    @Test("開括號分類器識別前置標點")
    func isOpeningRecognizesOpeningMarks() {
        #expect(CJKTypographyProcessor.isOpening("「"))
        #expect(CJKTypographyProcessor.isOpening("（"))
        #expect(CJKTypographyProcessor.isOpening("【"))
        #expect(!CJKTypographyProcessor.isOpening("）"))
        #expect(!CJKTypographyProcessor.isOpening("。"))
        #expect(!CJKTypographyProcessor.isOpening("Z"))
    }

    @Test("所有閉括號標點都在 lineStartForbidden 集合中")
    func closingMarksAreLineStartForbidden() {
        let diff = CJKTypographyProcessor.closingMarks.subtracting(
            CJKTypographyProcessor.lineStartForbidden)
        #expect(diff.isEmpty)
    }
}
