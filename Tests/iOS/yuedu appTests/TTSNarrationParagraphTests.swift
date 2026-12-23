import CoreGraphics
import Foundation
import Testing
import YueduCoreText
@testable import yuedu_app

/// The laid-out chapter has nothing between two paragraphs. 聽書 read it as it is, so a whole
/// chapter was one paragraph to the chunker: spoken in 2000-character runs, with the page and
/// the highlight only following from run to run.
@Suite("TTS narration paragraphs")
@MainActor
struct TTSNarrationParagraphTests {
    private func range(_ location: Int, _ length: Int) -> NSRange { NSRange(location: location, length: length) }

    private func segments(_ narration: String, hints: [TTSPronunciationHint] = []) -> [TTSSpeakableSegment] {
        TTSPronunciationProjector.segments(narration, targetLength: 2000, hints: hints)
    }

    @Test("each paragraph is a segment that maps to its own place in the chapter")
    func paragraphsMapToTheirPlaces() {
        let source = "第一章「嗯。」「嗯。」"
        let (narration, offsets) = TTSNarrationOffsetMap.breakingParagraphs(
            source, paragraphRanges: [range(0, 3), range(3, 4), range(7, 4)]
        )
        #expect(narration == "第一章\n「嗯。」\n「嗯。」")
        let spoken = segments(narration)
        #expect(spoken.map(\.text) == ["第一章", "「嗯。」", "「嗯。」"])
        #expect(spoken.map { offsets.sourceRange(forNarrationRange: $0.sourceRange) }
            == [range(0, 3), range(3, 4), range(7, 4)])
    }

    @Test("a place in the chapter converts to the narration and back")
    func placesRoundTrip() {
        let source = "甲乙丙丁戊己"
        let (narration, offsets) = TTSNarrationOffsetMap.breakingParagraphs(
            source, paragraphRanges: [range(0, 2), range(2, 2), range(4, 2)]
        )
        for offset in 0..<6 {
            let place = offsets.narrationOffset(forSourceOffset: offset)
            #expect((narration as NSString).character(at: place) == (source as NSString).character(at: offset))
            #expect(offsets.sourceOffset(forNarrationOffset: place) == offset)
        }
        // A start part-way in: the narration is cut there, and the map with it.
        let start = offsets.narrationOffset(forSourceOffset: 3)
        #expect((narration as NSString).substring(from: start) == "丁\n戊己")
        #expect(offsets.droppingNarrationPrefix(start).sourceOffset(forNarrationOffset: 2) == 4)
        #expect(offsets.narrationOffset(forSourceOffset: -1) == 0)
        #expect(offsets.narrationOffset(forSourceOffset: 99) == (narration as NSString).length)
    }

    @Test("line breaks the text already has are not doubled, and no paragraphs leave it alone")
    func keepsExistingBreaks() {
        #expect(TTSNarrationOffsetMap.breakingParagraphs(
            "甲\n乙", paragraphRanges: [range(0, 2), range(2, 1)]).narration == "甲\n乙")
        #expect(TTSNarrationOffsetMap.breakingParagraphs("甲乙", paragraphRanges: []).narration == "甲乙")
        #expect(TTSNarrationOffsetMap.breakingParagraphs(
            "甲乙", paragraphRanges: [range(0, 2), range(0, 1), range(2, 0)]).narration == "甲乙")
    }

    private func narration(html: String) async throws -> (source: String, narration: String, offsets: TTSNarrationOffsetMap, engine: BrowserLayoutPageEngine) {
        let engine = BrowserLayoutPageEngine(
            resource: MockBrowserLayoutResource(chapters: [.init(title: "T", href: "c.xhtml", html: html, css: [])]),
            settings: EPUBTestFixtures.renderSettings(), mode: .browserAuto, showDebugOverlay: false
        )
        await engine.start(renderSize: CGSize(width: 320, height: 640), bookId: UUID().uuidString)
        let provider: any PageRenderingProvider = engine
        let source = try #require(provider.chapterText(forSpine: 0))
        let (narration, offsets) = TTSNarrationOffsetMap.breakingParagraphs(
            source, paragraphRanges: provider.chapterParagraphRanges(forSpine: 0)
        )
        return (source, narration, offsets, engine)
    }

    @Test("a laid-out chapter is narrated a paragraph at a time")
    func laidOutChapter() async throws {
        let chapter = try await narration(html: """
        <body><h1>第一章</h1><p>第一段。</p><p>第二<b>段</b>。</p>
        <ul><li>項目一</li><li>項目二</li></ul><blockquote><p>引文。</p></blockquote></body>
        """)
        #expect(!chapter.source.contains("\n"))
        #expect(segments(chapter.narration).map(\.text)
            == ["第一章", "第一段。", "第二段。", "項目一", "項目二", "引文。"])
    }

    @Test("a reading moves with its characters past the breaks before it")
    func readingsKeepTheirCharacters() async throws {
        let chapter = try await narration(html: "<body><p>前文</p><p>前段</p><p><ruby>漢字<rt>かんじ</rt></ruby></p><p>後段</p></body>")
        let hint = try #require(chapter.engine.chapterPronunciationHints(forSpine: 0).first)
        let moved = hint.rebased(to: chapter.offsets.narrationRange(forSourceRange: hint.range))
        #expect((chapter.narration as NSString).substring(with: moved.range) == "漢字")
        #expect(segments(chapter.narration, hints: [moved]).map(\.text) == ["前文", "前段", "漢字", "後段"])
    }

    @Test("a floated first letter stays with its paragraph")
    func dropCap() async throws {
        let chapter = try await narration(html: """
        <body><p>前段。</p><p><span style="float:left;font-size:3em">從</span>前有一座山。</p></body>
        """)
        // YueduCoreText reports a float as a paragraph of its own (`paragraphRanges`), to
        // selection and VoiceOver as well; the ranges alone do not tell it from a short title.
        withKnownIssue {
            #expect(segments(chapter.narration).map(\.text) == ["前段。", "從前有一座山。"])
        }
    }
}
