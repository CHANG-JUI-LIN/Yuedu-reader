import CoreText
import Testing
import UIKit
import YueduCoreText
@testable import yuedu_app

@Suite(.serialized)
@MainActor
struct CoreTextViewportPaintTests {
    @Test func measurePaintBoundsOnIdenticalShapedLines() {
        // Alternate order over the SAME CTLines; neither path measures layout.
        // Distinct CJK glyphs exercise outline work hidden by repeated fixtures.
        let font = UIFont.systemFont(ofSize: 27)
        let lines = (0..<60).map { row in
            let text = String(String.UnicodeScalarView((0..<30).compactMap {
                UnicodeScalar(0x4E00 + row * 30 + $0)
            }))
            return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        }
        var totals: [String: [Double]] = [:]
        var area: CGFloat = 0
        for order in [[true, false], [false, true], [true, false], [false, true]] {
            for exact in order {
                let start = SourcePerfTrace.now
                for line in lines {
                    let bounds = exact ? CTLineGetImageBounds(line, nil) : TextLinePaintBounds.conservativeBounds(for: line)
                    area += bounds.width * bounds.height
                }
                let name = exact ? "outline" : "envelope"
                totals[name, default: []].append((SourcePerfTrace.now - start) * 1000)
                SourcePerfTrace.record("test.scroll.paintBounds", "mode=\(name) lines=\(lines.count)",
                                       since: start, thresholdMs: 0)
            }
        }
        #expect(area > 0)
        print("[PaintBoundsABBA] \(totals)")
    }

    @Test func paintEnvelopeContainsShapedInkWithoutGlyphOutlineQueries() {
        var transform = CGAffineTransform(a: 1.1, b: 0.12, c: 0.25, d: 0.9, tx: 0, ty: 0)
        let transformed = CTFontCreateWithName("TimesNewRomanPS-ItalicMT" as CFString, 31, &transform)
        let fonts: [CTFont] = [UIFont.systemFont(ofSize: 23), UIFont.italicSystemFont(ofSize: 29),
            CTFontCreateWithName("PingFangTC-Regular" as CFString, 27, nil), transformed]
        for font in fonts {
            for text in ["繁體中文一二三高低上下，閱讀文字。", "office ffi Ágj é Ấj", "العَرَبِيَّة עברית", "👩🏽‍💻 🏳️‍🌈 🧑‍🧑‍🧒‍🧒 👨‍🚀"] {
                let attributed = NSMutableAttributedString(string: text, attributes: [.font: font])
                attributed.addAttributes([.baselineOffset: 17, .kern: 3],
                    range: NSRange(location: 0, length: min(4, attributed.length)))
                let line = CTLineCreateWithAttributedString(attributed)
                let exact = CTLineGetImageBounds(line, nil)
                let envelope = TextLinePaintBounds.conservativeBounds(for: line)
                #expect(exact.isNull || envelope.insetBy(dx: -0.000001, dy: -0.000001).contains(exact),
                    "\(CTFontCopyPostScriptName(font)) \(text) ink=\(exact) envelope=\(envelope)")
            }
        }
    }

}
