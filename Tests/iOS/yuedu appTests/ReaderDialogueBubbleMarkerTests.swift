import Foundation
import Testing
import UIKit
@testable import yuedu_app

/// 對話氣泡's plan (`ReaderDialogueBubblePlanner`): which speech becomes a bubble and on which
/// side. The browser engine lays bubbles out from this plan (`ReaderDialogueBubbleSegmenter`,
/// `ReaderDialogueBubbleEngineTests`); the chapter's text is never edited.
@Suite("Dialogue bubble marker")
struct ReaderDialogueBubbleMarkerTests {
    @Test("marks whole-paragraph speech and leaves narration alone")
    func marksWholeParagraphSpeech() {
        let planned = plan(style(), [
            "他推開門走了進來。",
            "「你今天怎麼這麼早？」",
            "屋裡沒有人回答。",
        ])

        #expect(planned[0] == nil)
        #expect(sides(planned[1]) == [.right])
        #expect(planned[2] == nil)
    }

    /// Speech inside narration is pulled into its own bubble, the narration
    /// around it left as narration.
    @Test("splits speech out of the narration around it")
    func splitsEmbeddedSpeech() throws {
        let planned = plan(style(), ["他說「好」，然後轉身走了。"])

        #expect(planned[0]?.map(\.text) == ["他說", "「好」", "，然後轉身走了。"])
        #expect(sides(planned[0]) == [nil, .right, nil])
    }

    /// Two speakers in one paragraph are two bubbles, alternating, with the
    /// attribution between them left as narration.
    @Test("alternates two utterances inside one paragraph")
    func alternatesWithinAParagraph() {
        let planned = plan(style(), ["「甲。」張三道。「乙。」李四道。"])

        #expect(sides(planned[0]) == [.right, nil, .left, nil])
    }

    /// Narration between two quotes does not restart the alternation:
    /// consecutive bubbles are still consecutive utterances.
    @Test("keeps alternating across narration paragraphs")
    func keepsAlternatingAcrossNarration() {
        let planned = plan(style(), ["「甲。」", "張三沉默了很久。", "「乙。」"])

        #expect(sides(planned[0]) == [.right])
        #expect(planned[1] == nil)
        #expect(sides(planned[2]) == [.left])
    }

    @Test("alternates sides from the configured starting side")
    func alternatesSides() {
        let planned = plan(style(), [
            "「第一句。」",
            "「第二句。」",
            "他沉默了一會。",
            "「第三句。」",
        ])

        #expect(sides(planned[0]) == [.right])
        #expect(sides(planned[1]) == [.left])
        #expect(planned[2] == nil)
        #expect(sides(planned[3]) == [.right])
    }

    @Test("keeps every bubble on one side when alternating is off")
    func honorsFixedSide() {
        var fixed = style()
        fixed.alternatesSides = false
        fixed.startSide = .left

        let planned = plan(fixed, ["「第一句。」", "「第二句。」"])

        #expect(sides(planned[0]) == [.left])
        #expect(sides(planned[1]) == [.left])
    }

    /// Merging decides whether `「甲。」，「乙。」` is one utterance or two: on, it
    /// stays a single bubble; off, it becomes two bubbles on opposite sides.
    @Test("merges two quotes separated by punctuation only when asked")
    func honorsMergeSetting() {
        let text = ["「甲。」，「乙。」"]

        let merging = plan(style(), text)
        #expect(merging[0]?.map(\.text) == text)
        #expect(sides(merging[0]) == [.right])

        var noMerge = style()
        noMerge.mergesAdjacent = false
        let strict = plan(noMerge, text)
        #expect(strict[0]?.map(\.text) == ["「甲。」", "，", "「乙。」"])
        #expect(sides(strict[0]) == [.right, nil, .left])
    }

    /// `「甲，」齊源老道面露無奈，「乙。」` is one person speaking twice with his own
    /// attribution in between — both halves must land on the same side, or the
    /// avatar switches character mid-sentence.
    @Test("keeps a split quotation on one side")
    func keepsSplitQuotationTogether() {
        let planned = plan(style(), [
            "「師兄好厲害！」",
            "「若說遁法，你師兄確實厲害，」齊源老道面露無奈，「若是他肯多花心思就好了。」",
        ])

        let bubbles = planned.compactMap { $0 }.flatMap { $0 }.filter { $0.side != nil }
        let sides = bubbles.compactMap(\.side)
        let names = bubbles.map(\.speaker)

        #expect(sides.count == 3)
        #expect(sides[1] == sides[2])
        #expect(sides[0] != sides[1])
        // 老道 is part of the name, not the speech verb `道`.
        #expect(names[1] == "齊源老道")
        #expect(names[2] == "齊源老道")
    }

    // MARK: - Helpers

    /// One run of a planned paragraph: narration (`side` nil) or a bubble.
    private struct Piece: Equatable {
        let text: String
        let side: ReaderDialogueBubbleSide?
        let speaker: String?
    }

    private func style() -> ReaderDialogueBubbleStyle {
        ReaderDialogueBubbleStyle(isEnabled: true)
    }

    /// Each of `paragraphs` as `ReaderDialogueBubblePlanner` plans it, in reading order, as the
    /// segmenter walks a chapter: nil for a paragraph with no speech.
    private func plan(_ style: ReaderDialogueBubbleStyle, _ paragraphs: [String]) -> [[Piece]?] {
        let ns = paragraphs.joined(separator: "\n") as NSString
        let dialogueRanges = DialogueHighlighter.dialogueRanges(in: ns)
        var lines: [NSRange] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length),
                               options: [.byParagraphs, .substringNotRequired]) { _, line, _, _ in
            lines.append(line)
        }
        var planner = ReaderDialogueBubblePlanner(style: style)
        var planned: [[Piece]?] = []
        for line in lines {
            let segments = planner.plan(paragraph: line, dialogueRanges: dialogueRanges, in: ns)
            planned.append(segments?.map {
                Piece(text: ns.substring(with: $0.range), side: $0.side, speaker: $0.speaker)
            })
        }
        return planned
    }

    /// The sides of a planned paragraph's runs, nil for narration.
    private func sides(_ pieces: [Piece]?) -> [ReaderDialogueBubbleSide?]? {
        pieces?.map(\.side)
    }
}
