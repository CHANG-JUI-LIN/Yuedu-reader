#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import CoreText

/// CoreText shortens the first vertical column by firstLineHeadIndent but returns
/// its origin at the unindented top. Use the same origins for painting, annotations
/// and hit testing; the chapter string and all reading offsets stay intact.
enum CoreTextVerticalTextRenderer {
    private static let firstLineIndent = NSAttributedString.Key("YueduVerticalFirstLineIndent")

    static func markIndentedParagraphs(in text: NSMutableAttributedString) {
        let string = text.string as NSString
        var start = 0
        while start < string.length {
            if let style = text.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle {
                let indent = style.firstLineHeadIndent - style.headIndent
                if indent > 0 {
                    text.addAttribute(firstLineIndent, value: indent,
                                      range: string.rangeOfComposedCharacterSequence(at: start))
                }
            }
            start = NSMaxRange(string.paragraphRange(for: NSRange(location: start, length: 1)))
        }
    }

    static func lineOrigins(in frame: CTFrame) -> [CGPoint] {
        let lines = CTFrameGetLines(frame) as! [CTLine]
        guard !lines.isEmpty else { return [] }
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: lines.count), &origins)
        let attributes = CTFrameGetFrameAttributes(frame) as NSDictionary?
        guard (attributes?[kCTFrameProgressionAttributeName] as? NSNumber)?.uint32Value
                == CTFrameProgression.rightToLeft.rawValue else { return origins }
        for (i, line) in lines.enumerated() {
            guard let run = (CTLineGetGlyphRuns(line) as! [CTRun]).first,
                  let indent = (CTRunGetAttributes(run) as NSDictionary)[firstLineIndent] as? NSNumber
            else { continue }
            origins[i].y -= CGFloat(indent.doubleValue)
        }
        return origins
    }
}
