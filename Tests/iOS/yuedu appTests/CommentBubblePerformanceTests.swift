@testable import YueduCoreText
import CoreText
import Testing
import UIKit
@testable import yuedu_app

/// The 段評 bubble pictures the reader draws: one per count, in a custom style's palettes.
/// No network.
@Suite("Comment bubble performance", .serialized)
@MainActor
struct CommentBubblePerformanceTests {
    @Test("native count markers retain distinct counts")
    func commentMarkerCountsRemainDistinct() throws {
        let global = GlobalSettings.shared
        let savedMode = global.commentBubblePresetMode
        let savedFollow = global.commentBubbleFollowsSourceSVG
        defer {
            global.commentBubblePresetMode = savedMode
            global.commentBubbleFollowsSourceSVG = savedFollow
        }
        global.commentBubblePresetMode = .builtin
        global.commentBubbleFollowsSourceSVG = false
        let first = try #require(CommentBubbleSVGRecognizer.commentBadgeImage(
            count: "12", pointSize: 22, themeTextColor: .black, pageBackground: .white
        ))
        let second = try #require(CommentBubbleSVGRecognizer.commentBadgeImage(
            count: "99", pointSize: 22, themeTextColor: .black, pageBackground: .white
        ))
        #expect(first.pngData() != second.pngData())
    }

    @Test("custom color tokens preserve day, night, and emphasis palettes")
    func customColorTokensPreservePalettes() throws {
        let global = GlobalSettings.shared
        let saved = (global.commentBubbleFollowsSourceSVG, global.commentBubblePresetMode,
                     global.commentBubbleCustomStyles, global.commentBubbleSelectedCustomStyleID)
        defer {
            global.applyCommentBubbleSync(styles: saved.2)
            global.applyCommentBubbleSync(selection: saved.3)
            global.commentBubblePresetMode = saved.1
            global.commentBubbleFollowsSourceSVG = saved.0
        }
        global.commentBubbleFollowsSourceSVG = false
        for token in ["${color}", "${Color}"] {
            let style = ReaderCommentBubbleCustomStyle(
                name: "Color fixture",
                svg: "<svg width='96' height='72' viewBox='0 0 96 72'><rect x='0' y='0' width='96' height='72' fill='\(token)'/></svg>",
                dayEmphasisColor: "#0000FF", dayNormalColor: "#FF0000",
                nightEmphasisColor: "#FFFF00", nightNormalColor: "#00FF00"
            )
            global.applyCommentBubbleSync(styles: saved.2 + [style])
            global.applyCommentBubbleSync(selection: style.id)
            // The emphasis slot is a hot paragraph's, not a large count's. Day or night is the
            // page's: #777 text is dimmed text on 黑色 and night (FB-230), and the same text on
            // a light page is day, so the cached bubble cannot be the other page's.
            let dimmed = UIColor(red: 0x77 / 255, green: 0x77 / 255, blue: 0x77 / 255, alpha: 1)
            let cases: [(Bool, UIColor, UIColor, [UInt8])] = [
                (false, .black, .white, [255, 0, 0, 255]),
                (true, .black, .white, [0, 0, 255, 255]),
                (false, .white, .black, [0, 255, 0, 255]),
                (true, .white, .black, [255, 255, 0, 255]),
                (false, dimmed, .black, [0, 255, 0, 255]),
                (false, dimmed, .white, [255, 0, 0, 255]),
            ]
            for (isHot, textColor, page, expected) in cases {
                let image = try #require(CommentBubbleSVGRecognizer.commentBadgeImage(
                    count: "120", traits: .init(isHot: isHot), pointSize: 22, themeTextColor: textColor,
                    pageBackground: page
                ))
                let cgImage = try #require(image.cgImage)
                var pixel = [UInt8](repeating: 0, count: 4)
                try pixel.withUnsafeMutableBytes { bytes in
                    let context = try #require(CGContext(
                        data: bytes.baseAddress, width: 1, height: 1,
                        bitsPerComponent: 8, bytesPerRow: 4,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                    ))
                    context.interpolationQuality = .none
                    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                }
                #expect(pixel == expected, "text \(textColor) on \(page)")
            }
        }
    }
}
