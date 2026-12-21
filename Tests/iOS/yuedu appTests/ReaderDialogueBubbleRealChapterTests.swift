import Foundation
import Testing
@testable import yuedu_app

/// Runs the bubble plan over a real chapter of a real book. Synthetic
/// paragraphs never carry the shapes that actually break it — unbalanced
/// quotes, nested quotes inside speech, ideographic indents, blank lines.
@Suite("Dialogue bubbles over a real chapter", .serialized)
struct ReaderDialogueBubbleRealChapterTests {
    private static var chapter: String {
        (try? String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .appendingPathComponent("Fixtures/txt-chapter-sample.txt"),
            encoding: .utf8
        )) ?? ""
    }

    @Test("plans a whole chapter without going out of bounds")
    func survivesRealChapter() throws {
        #expect(!Self.chapter.isEmpty)
        let ns = Self.chapter as NSString

        var style = ReaderDialogueBubbleStyle(isEnabled: true)
        style.showsSpeakerName = true
        style.sidesFollowSpeaker = true
        let dialogueRanges = DialogueHighlighter.dialogueRanges(in: ns)
        var paragraphs: [NSRange] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length),
                               options: [.byParagraphs, .substringNotRequired]) { _, paragraph, _, _ in
            paragraphs.append(paragraph)
        }

        // Paragraphs in reading order, as the segmenter walks a chapter.
        var planner = ReaderDialogueBubblePlanner(style: style)
        var bubbles = 0
        for paragraph in paragraphs {
            guard let segments = planner.plan(paragraph: paragraph, dialogueRanges: dialogueRanges, in: ns) else {
                continue
            }
            // The runs stay inside their paragraph, in order, and only blank text falls
            // between them: no character is lost.
            var cursor = paragraph.location
            for segment in segments {
                #expect(segment.range.location >= cursor, "\(segment.range) overlaps the run before it in \(paragraph)")
                #expect(NSMaxRange(segment.range) <= NSMaxRange(paragraph), "\(segment.range) leaves \(paragraph)")
                let gap = NSRange(location: cursor, length: max(0, segment.range.location - cursor))
                #expect(ns.substring(with: gap).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                cursor = max(cursor, NSMaxRange(segment.range))
            }
            let tail = NSRange(location: cursor, length: max(0, NSMaxRange(paragraph) - cursor))
            #expect(ns.substring(with: tail).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            bubbles += segments.filter { $0.side != nil }.count
        }
        #expect(bubbles > 0)
    }
}
