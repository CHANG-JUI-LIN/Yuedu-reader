import Foundation
import Testing
import UIKit
@testable import yuedu_app

/// 漸層文字: a rule's text gradient runs across its whole match, one colour a character,
/// written as `.foregroundColor` so both layout engines paint it themselves.
@Suite("Regex highlight text gradient")
struct RegexHighlightTextGradientTests {
    private static let rose: UInt32 = 0xFF0000
    private static let blue: UInt32 = 0x0000FF
    private static let quotes = #"“[^”\n]*”"#

    @Test("a match runs from the first stop on its first character to the last on its last")
    func gradientSpansTheMatch() throws {
        let text = "他說，“知道了，大哥！”然後走了。"
        let attributed = try apply([gradientRule(Self.quotes)], to: text)
        let match = (text as NSString).range(of: "“知道了，大哥！”")

        let colors = (0..<match.length).map { hex(attributed, at: match.location + $0) }
        #expect(colors.first == Self.rose)
        #expect(colors.last == Self.blue)
        // Red only falls and blue only rises along the match: no line or run restarts it.
        let reds = colors.map { ($0 >> 16) & 0xFF }
        let blues = colors.map { $0 & 0xFF }
        #expect(reds == reds.sorted(by: >))
        #expect(blues == blues.sorted())
        #expect(Set(colors).count == match.length)

        // Text outside the match keeps its own colour.
        #expect(hex(attributed, at: 0) == 0x111111)
        #expect(hex(attributed, at: NSMaxRange(match)) == 0x111111)
    }

    @Test("each match starts its gradient over, touching matches included")
    func eachMatchRestarts() throws {
        let text = "“甲乙丙”“丁戊己”"
        let attributed = try apply([gradientRule(Self.quotes)], to: text)

        #expect(hex(attributed, at: 0) == Self.rose)
        #expect(hex(attributed, at: 4) == Self.blue)
        #expect(hex(attributed, at: 5) == Self.rose)
        #expect(hex(attributed, at: 9) == Self.blue)
    }

    @Test("a rule overlapping the match does not restart its gradient")
    func overlapKeepsTheGradientRunning() throws {
        let text = "“一二三四五六七八”"
        var bold = RegexHighlightRule.custom(name: "bold", pattern: "四五")
        bold.lightStyle.text.fontWeight = 700
        let plain = try apply([gradientRule(Self.quotes)], to: text)
        let cut = try apply([gradientRule(Self.quotes), bold], to: text)

        for index in 0..<(text as NSString).length {
            #expect(hex(cut, at: index) == hex(plain, at: index))
        }
    }

    @Test("a later rule's plain colour replaces the gradient where it matches, and the reverse")
    func laterRuleDecidesTheColour() throws {
        let text = "“一二三四五六七八”"
        var green = RegexHighlightRule.custom(name: "green", pattern: "四五")
        green.lightStyle.text.colorHex = 0x00FF00

        let colourLast = try apply([gradientRule(Self.quotes), green], to: text)
        #expect(hex(colourLast, at: 4) == 0x00FF00)
        #expect(hex(colourLast, at: 5) == 0x00FF00)
        #expect(hex(colourLast, at: 0) == Self.rose)
        #expect(hex(colourLast, at: 9) == Self.blue)

        // The gradient is the later rule: it paints over the plain colour, start to end
        // of its own match.
        let gradientLast = try apply([green, gradientRule("四五")], to: text)
        #expect(hex(gradientLast, at: 4) == Self.rose)
        #expect(hex(gradientLast, at: 5) == Self.blue)
    }

    @Test("the gradient outranks the rule's own plain colour, which older builds still read")
    func gradientOutranksPlainColour() throws {
        var rule = gradientRule(Self.quotes)
        rule.lightStyle.text.colorHex = 0x00FF00
        let attributed = try apply([rule], to: "“甲乙丙”")

        #expect(hex(attributed, at: 0) == Self.rose)

        let json = try JSONEncoder().encode(rule.lightStyle.text)
        let fields = try #require(JSONSerialization.jsonObject(with: json) as? [String: Any])
        #expect(fields["colorHex"] as? Int == 0x00FF00)
        // A style without a gradient writes no such key: stored and synced settings from
        // before the field are byte for byte what they were.
        let plain = try JSONEncoder().encode(ReaderStyleTextStyle(colorHex: 0x00FF00))
        #expect(!String(decoding: plain, as: UTF8.self).contains("gradient"))
    }

    @Test("an angle pointing backwards starts from the far end")
    func reversedAngle() throws {
        var rule = gradientRule(Self.quotes)
        rule.lightStyle.text.gradient?.angleDegrees = 270
        let attributed = try apply([rule], to: "“甲乙丙”")

        #expect(hex(attributed, at: 0) == Self.blue)
        #expect(hex(attributed, at: 4) == Self.rose)
    }

    @Test("a long match is cut into a bounded number of colour runs")
    func longMatchIsQuantised() throws {
        let text = "“" + String(repeating: "字", count: 2_000) + "”"
        let attributed = try apply([gradientRule(Self.quotes)], to: text)

        var runs = 0
        attributed.enumerateAttribute(
            .foregroundColor, in: NSRange(location: 0, length: attributed.length)
        ) { _, _, _ in runs += 1 }
        #expect(runs == RegexHighlightEngine.gradientColorSteps)
        #expect(hex(attributed, at: 0) == Self.rose)
        #expect(hex(attributed, at: attributed.length - 1) == Self.blue)
    }

    @Test("a surrogate pair is one colour, and turning highlights off restores the text")
    func wholeCharactersAndRestore() throws {
        let text = "“𠮷野家𠮷”"
        let attributed = try apply([gradientRule(Self.quotes)], to: text)
        // 𠮷 is two UTF-16 units at 1...2.
        #expect(hex(attributed, at: 1) == hex(attributed, at: 2))

        try RegexHighlightEngine.apply(configuration: .disabled, appearance: .light, to: attributed)
        for index in 0..<attributed.length {
            #expect(hex(attributed, at: index) == 0x111111)
        }
    }

    // MARK: - Helpers

    private func gradientRule(_ pattern: String) -> RegexHighlightRule {
        var rule = RegexHighlightRule.custom(name: "gradient", pattern: pattern)
        rule.lightStyle.text.gradient = ReaderStyleGradient(
            angleDegrees: 90,
            stops: [
                ReaderStyleGradientStop(colorHex: Self.rose, location: 0),
                ReaderStyleGradientStop(colorHex: Self.blue, location: 1),
            ]
        )
        return rule
    }

    private func apply(_ rules: [RegexHighlightRule], to text: String) throws -> NSMutableAttributedString {
        let attributed = NSMutableAttributedString(
            string: text,
            attributes: [
                .font: UIFont.systemFont(ofSize: 18),
                .foregroundColor: UIColor(red: 0x11 / 255, green: 0x11 / 255, blue: 0x11 / 255, alpha: 1),
            ]
        )
        try RegexHighlightEngine.apply(
            configuration: RegexHighlightConfiguration(isEnabled: true, rules: [], customRules: rules),
            appearance: .light,
            to: attributed
        )
        return attributed
    }

    private func hex(_ attributed: NSAttributedString, at index: Int) -> UInt32 {
        guard let color = attributed.attribute(.foregroundColor, at: index, effectiveRange: nil) as? UIColor else {
            return .max
        }
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        func byte(_ value: CGFloat) -> UInt32 { UInt32((value * 255).rounded()) }
        return (byte(red) << 16) | (byte(green) << 8) | byte(blue)
    }
}
