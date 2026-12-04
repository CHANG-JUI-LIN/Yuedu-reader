import Foundation
import Testing
@testable import yuedu_app

/// FB-280 / FB-288: which ends of a segment's clip meet another paragraph, and so are
/// brought up to the paragraph pause (`TTSChunkDecoder`). A segment cut inside a paragraph —
/// by the length cap or by a change of voice — is not a paragraph boundary.
@Suite("TTS paragraph edges")
struct TTSParagraphEdgesTests {
    private static func edges(
        _ text: String,
        targetLength: Int = 300,
        multiRole: Bool = false
    ) -> (texts: [String], edges: [TTSParagraphEdges]) {
        let segments = TTSPronunciationProjector.segments(text, targetLength: targetLength, hints: [], multiRole: multiRole)
        return (segments.map(\.text), TTSParagraphEdges.edges(of: segments, in: text))
    }

    @Test("paragraphs meet at paragraph edges; the unit's own ends are not boundaries")
    func paragraphs() {
        let result = Self.edges("第一段。\n第二段。\n\n　　第三段。")
        #expect(result.texts == ["第一段。", "第二段。", "第三段。"])
        #expect(result.edges == [.end, [.start, .end], .start])
    }

    @Test("a paragraph cut by the length cap is not a boundary")
    func lengthCap() {
        let result = Self.edges("一二三四五六七八九十\n下一段", targetLength: 5)
        #expect(result.texts == ["一二三四五", "六七八九十", "下一段"])
        #expect(result.edges == [[], .end, .start])
    }

    @Test("a paragraph cut at a change of voice is not a boundary")
    func voiceChange() {
        let result = Self.edges("他說：「你好。」然後走了。\n下一段。", multiRole: true)
        #expect(result.texts.count > 2)
        #expect(result.texts.last == "下一段。")
        var expected = [TTSParagraphEdges](repeating: [], count: result.texts.count)
        expected[expected.count - 2] = .end
        expected[expected.count - 1] = .start
        #expect(result.edges == expected)
    }

    @Test("a dropped separator paragraph still leaves a boundary")
    func separatorParagraph() {
        let result = Self.edges("第一段。\n＊＊＊\n第二段。")
        #expect(result.texts == ["第一段。", "第二段。"])
        #expect(result.edges == [.end, .start])
    }

    @Test("ranges that touch, overlap or fall outside the text are not boundaries")
    func malformedRanges() {
        let text = "甲乙丙\n丁"
        let segments = [
            TTSSpeakableSegment(text: "甲乙", sourceRange: NSRange(location: 0, length: 2)),
            TTSSpeakableSegment(text: "乙丙", sourceRange: NSRange(location: 1, length: 2)),
            TTSSpeakableSegment(text: "丁", sourceRange: NSRange(location: 40, length: 1)),
        ]
        #expect(TTSParagraphEdges.edges(of: segments, in: text) == [[], [], []])
    }
}
