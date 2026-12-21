@testable import YueduCoreText
import CoreText
import Foundation
import Testing
import UIKit
import YueduCoreTextTypography
@testable import yuedu_app

@Suite("CoreText writing mode", .serialized)
struct CoreTextWritingModeTests {
    @Test("vertical chapter title canvas starts at the rightmost column")
    func verticalChapterTitleCanvasStartsAtBlockStart() {
        let container = CGRect(x: 24, y: 40, width: 280, height: 420)
        let rect = ChapterTitleCanvasGeometry.resolve(
            canvasSize: CGSize(width: 280, height: 112),
            container: container,
            writingMode: .verticalRTL
        )

        #expect(rect.size == CGSize(width: 112, height: 280))
        #expect(rect.maxX == container.maxX)
        #expect(rect.minY == container.minY)
    }

    @Test("vertical regex decoration keeps block and inline padding axes distinct")
    func verticalRegexDecorationPaddingAxes() {
        let glyphRect = CGRect(x: 80, y: 120, width: 16, height: 44)
        let rect = RegexHighlightDecorationGeometry.expandedRect(
            glyphRect: glyphRect,
            padding: ReaderStyleEdges(top: 2, leading: 4, bottom: 6, trailing: 8),
            writingMode: .verticalRTL
        )

        #expect(rect.minX == glyphRect.minX - 6)
        #expect(rect.minY == glyphRect.minY - 4)
        #expect(rect.width == glyphRect.width + 8)
        #expect(rect.height == glyphRect.height + 12)
    }

    /// The browser engine lays a `vertical-rl` chapter out in vertical lines: every text
    /// fragment records the mode, and its runs are shaped with vertical glyph forms.
    @Test("vertical RTL pagination stores writing mode and vertical glyph attribute")
    func verticalPaginationStoresWritingModeAndVerticalGlyphAttribute() async throws {
        let size = CGSize(width: 240, height: 320)
        var config = BrowserLayoutConfig(
            renderWidth: size.width, renderHeight: size.height, rootFontSize: 18,
            fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white
        )
        config.writingMode = .verticalRTL
        let document = BrowserLayoutDocument(
            html: "<html><body><p>第一章</p><p>這是一段直排測試文字。</p></body></html>",
            cssTexts: ["body { writing-mode: vertical-rl; margin: 16px; }"],
            config: config
        )
        let pages = try await document.renderPages(containerSize: size)
        let texts = BrowserLayoutTestSupport.allTextFragments(pages)
        #expect(!texts.isEmpty)
        #expect(texts.allSatisfy { $0.writingMode == .verticalRTL })

        let verticalForms = kCTVerticalFormsAttributeName as String
        for fragment in texts {
            let line = try #require(fragment.ctLine)
            let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
            #expect(runs.contains { ((CTRunGetAttributes($0) as NSDictionary)[verticalForms] as? Bool) == true },
                    "a line shaped horizontally: \(fragment.sourceRange)")
        }
    }

    @Test("interaction overlay draws vertical underline strokes")
    func interactionOverlayDrawsVerticalUnderlineStrokes() async throws {
        let image = await MainActor.run { () -> UIImage in
            let overlay = InteractionOverlayView(frame: CGRect(x: 0, y: 0, width: 80, height: 120))
            overlay.backgroundColor = .white
            overlay.drawsVerticalUnderlines = true
            overlay.underlineColor = .systemYellow
            overlay.underlineRects = [CGRect(x: 20, y: 20, width: 18, height: 80)]

            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            return UIGraphicsImageRenderer(size: overlay.bounds.size, format: format).image { context in
                overlay.layer.render(in: context.cgContext)
            }
        }

        #expect(containsYellowPixel(in: CGRect(x: 34, y: 24, width: 6, height: 72), image: image))
    }

    private func containsYellowPixel(in rect: CGRect, image: UIImage) -> Bool {
        guard let cgImage = image.cgImage,
              let data = cgImage.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data)
        else { return false }

        let minX = max(0, Int(floor(rect.minX)))
        let maxX = min(cgImage.width, Int(ceil(rect.maxX)))
        let minY = max(0, Int(floor(rect.minY)))
        let maxY = min(cgImage.height, Int(ceil(rect.maxY)))
        guard minX < maxX, minY < maxY else { return false }

        let bytesPerPixel = max(1, cgImage.bitsPerPixel / 8)
        let bytesPerRow = cgImage.bytesPerRow
        for y in minY..<maxY {
            for x in minX..<maxX {
                let offset = y * bytesPerRow + x * bytesPerPixel
                let r = bytes[offset]
                let g = bytes[offset + min(1, bytesPerPixel - 1)]
                let b = bytes[offset + min(2, bytesPerPixel - 1)]
                let looksYellowRGB = r > 180 && g > 160 && b < 120
                let looksYellowBGR = b > 180 && g > 160 && r < 120
                if looksYellowRGB || looksYellowBGR {
                    return true
                }
            }
        }
        return false
    }
}

@Suite("CJK line break policy", .serialized)
struct CJKLineBreakPolicyTests {

    @Test("line break backs up before line-start forbidden punctuation")
    func lineBreakBacksUpBeforeLineStartForbiddenPunctuation() {
        let text = "天地。玄黃"
        let proposed = (text as NSString).range(of: "。").location

        let adjusted = CJKTypographyProcessor.protectedLineBreakOffset(
            proposed,
            in: text,
            lowerBound: 0
        )

        #expect(adjusted == proposed - 1)
    }

    @Test("line break backs up when opening punctuation would end a line")
    func lineBreakBacksUpWhenOpeningPunctuationWouldEndLine() {
        let text = "天地「玄黃"
        let proposed = (text as NSString).range(of: "「").location + 1

        let adjusted = CJKTypographyProcessor.protectedLineBreakOffset(
            proposed,
            in: text,
            lowerBound: 0
        )

        #expect(adjusted == proposed - 1)
    }

    @Test("line break does not split surrogate pairs")
    func lineBreakDoesNotSplitSurrogatePairs() {
        let text = "天地😀玄黃"
        let emojiLocation = (text as NSString).range(of: "😀").location
        let proposedInsideEmoji = emojiLocation + 1

        let adjusted = CJKTypographyProcessor.protectedLineBreakOffset(
            proposedInsideEmoji,
            in: text,
            lowerBound: 0
        )

        #expect(adjusted == emojiLocation)
    }
}
