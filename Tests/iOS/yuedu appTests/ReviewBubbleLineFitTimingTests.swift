@testable import YueduCoreText
import CoreText
import Foundation
import Testing
import UIKit
@testable import yuedu_app

/// Crashlytics f67947f6 (3.0.3): `reader.reviewBubbleLineFit` held the main thread 1–3.4 s on a
/// chapter with a module's 段評, while a 來源配置's own 96 bubbles took 7 ms.
///
/// A module puts a bubble on every paragraph `ReaderTranslationText` cuts, and that cuts at a
/// line separator (U+2028, what `<br>` becomes) too. CoreText's paragraph ends only at a
/// paragraph separator, so a chapter whose lines are `<br>` apart is one paragraph holding every
/// bubble: fitting each bubble by typesetting its paragraph typeset the whole chapter two or
/// three times per bubble. Measured before the fix on the chapters below (iOS 27.2 simulator,
/// 120 bubbles, 17 840 characters): 6 183 ms on `<br>` lines against 51 ms on `<p>` paragraphs,
/// 13 921 ms against 57 ms with bubbles taller than their lines; after it, 30 ms against 23 ms.
@Suite("fitting a chapter's 段評 bubbles costs the same however its lines are separated", .serialized)
@MainActor
struct ReviewBubbleLineFitTimingTests {
    private let page = CGSize(width: 393, height: 852)
    private let insets = UIEdgeInsets(top: 70, left: 22, bottom: 50, right: 22)
    nonisolated private static let lineCount = 120

    /// Lines of different lengths, with the marks the squeeze works on.
    nonisolated private static let lines: [String] = (0..<lineCount).map { index in
        let sentence = "“你这和尚，是给你师兄送人罢。”他说着，迅速解决了眼前的麻烦，稳定住了局势；"
        return String(repeating: sentence, count: 2 + index % 4) + String(repeating: "字", count: index % 23) + "。”"
    }

    private enum Route: String, CaseIterable {
        /// A paragraph element per line: CoreText's paragraphs are the module's.
        case paragraphs
        /// One element, its lines `<br>` apart: one CoreText paragraph, a bubble on every line.
        case lineBreaks

        var body: ChapterRenderBody {
            switch self {
            case .paragraphs: return .html(ReviewBubbleLineFitTimingTests.lines.map { "<p>\($0)</p>" }.joined())
            case .lineBreaks: return .html("<div>" + ReviewBubbleLineFitTimingTests.lines.joined(separator: "<br>") + "</div>")
            }
        }
    }

    @Test("a chapter of <br> lines is fitted about as fast as one of <p> paragraphs")
    func lineBreakChapterIsNotFittedPerBubble() async throws {
        let settings = GlobalSettings.shared
        let saved = (settings.commentBubbleFollowsSourceSVG, settings.commentBubbleScale)
        defer {
            settings.commentBubbleFollowsSourceSVG = saved.0
            settings.commentBubbleScale = saved.1
        }
        settings.commentBubbleFollowsSourceSVG = false
        // ×1: the squeeze alone. ×2: taller than its line, so the line is grown too.
        for scale in [1.0, 2.0] {
            settings.commentBubbleScale = scale
            var milliseconds: [Route: Double] = [:]
            var fitted: [Route: Int] = [:]
            for route in Route.allCases {
                let display = try await unfittedModuleDisplay(body: route.body)
                let text = display.string as NSString
                let bubbles = text.components(separatedBy: NodeAttributedStringRenderer.textSizedImageGlue + "\u{FFFC}").count - 1
                #expect(bubbles == Self.lineCount, "\(route): \(bubbles) bubbles: the test no longer puts one on every line")
                var best = Double.infinity
                var changed = 0
                for _ in 0..<3 {
                    let copy = NSMutableAttributedString(attributedString: display)
                    let start = ProcessInfo.processInfo.systemUptime
                    changed = ReviewBubbleLineFit.fit(copy, lineWidth: page.width - insets.left - insets.right)
                    best = min(best, (ProcessInfo.processInfo.systemUptime - start) * 1000)
                }
                #expect(changed > 0, "\(route) ×\(scale): no bubble needed fitting: the test no longer reaches the work")
                milliseconds[route] = best
                fitted[route] = changed
                print("⏱ reviewBubbleLineFit route=\(route.rawValue) scale=\(scale) bubbles=\(bubbles) chars=\(display.length) "
                      + "changed=\(changed) ms=\(String(format: "%.1f", best))")
            }
            let paragraphs = try #require(milliseconds[.paragraphs]), lineBreaks = try #require(milliseconds[.lineBreaks])
            // The same lines, bubbles and column: the same bubbles need fitting, in about the
            // same time. Before the fix: 120× and 240× as long.
            #expect(fitted[.lineBreaks] == fitted[.paragraphs],
                    "×\(scale): \(fitted[.lineBreaks] ?? 0) bubbles fitted on <br> lines, \(fitted[.paragraphs] ?? 0) on <p> paragraphs")
            #expect(lineBreaks < max(paragraphs, 5) * 4, """
                ×\(scale): \(Self.lineCount) bubbles took \(String(format: "%.1f", lineBreaks)) ms on <br> lines, \
                \(String(format: "%.1f", paragraphs)) ms on <p> paragraphs
                """)
        }
    }

    /// The chapter with a module's bubble on every line, as `ChapterDocumentStore` makes it,
    /// before its bubbles are fitted.
    private func unfittedModuleDisplay(body: ChapterRenderBody) async throws -> NSAttributedString {
        let renderSettings = ReaderRenderSettings(
            theme: "test", textColor: .black, backgroundColor: .white,
            fontSize: 20, lineHeightMultiple: 1.2, lineSpacing: 0, paragraphSpacing: 10,
            letterSpacing: 0, marginH: insets.left, marginV: insets.bottom, footerHeight: 0,
            contentInsets: insets, writingMode: .horizontal)
        let builder = OnlineProviderAttributedStringBuilder(provider: TimingChapterProvider(body: body), renderSize: page)
        let built = try await builder.buildChapter(at: 0, settings: renderSettings, themeTextColor: .black, themeBackgroundColor: .white)
            .attributedString
        let paragraphs = ReaderTranslationText.paragraphs(in: built.string)
        var placements = ReaderCommentPlacements()
        for index in paragraphs.indices where paragraphs[index].key.contains("和尚") {
            placements.bubbles[index] = .init(count: 12 + index, href: "ydreview://module?d=\(index)", title: "段評")
        }
        let pieces = ReaderCommentPieces(settings: renderSettings, textColor: .black,
                                         columnWidth: page.width - insets.left - insets.right)
        let decorations = await pieces.decorations(placements, in: built, paragraphs: paragraphs)
        let spliced = try #require(ReaderTranslationLayout.splice(built, mode: .off, decorations: decorations) { _ in nil })
        return spliced.display
    }
}

private final class TimingChapterProvider: BookContentProvider {
    private let body: ChapterRenderBody

    init(body: ChapterRenderBody) { self.body = body }

    var totalChapters: Int { 1 }

    func chapterTitle(at index: Int) -> String { "第1章" }

    func contentForChapter(index: Int) async throws -> ChapterContentPayload {
        ChapterContentPayload(index: 0, title: "第1章", plainText: "", body: body, sourceHref: "https://example.com/1")
    }
}
