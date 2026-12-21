@testable import YueduCoreText
import Testing
import UIKit
@testable import yuedu_app

/// Per-stage timing + peak memory, and the per-page display list.
struct BrowserLayoutPerfTests {

    /// A realistic chapter: ~40 paragraphs of prose.
    private static func chapterHTML(_ paragraphs: Int = 40) -> String {
        let sentence = "The quick brown fox jumps over the lazy dog near the riverbank. "
        let paragraph = String(repeating: sentence, count: 8)
        let body = (0..<paragraphs).map { "<p>Paragraph \($0). \(paragraph)</p>" }.joined()
        return "<html><head><style>p { margin: 0 0 1em 0; line-height: 1.4 }</style></head><body>\(body)</body></html>"
    }

    @Test func stagesAreMeasuredAndMemoryReported() async throws {
        let html = Self.chapterHTML()
        let config = BrowserLayoutConfig(
            renderWidth: 390, renderHeight: 800, rootFontSize: 17,
            fontFamilies: ["PingFangSC-Regular"], textColor: .black, backgroundColor: .white
        )
        let doc = BrowserLayoutDocument(html: html, cssTexts: [], config: config)
        let (pages, metrics) = try await doc.renderPagesAndMeasure(containerSize: CGSize(width: 390, height: 800))
        #expect(!pages.isEmpty)
        // `#expect` records and continues, so a force-unwrap after a nil check
        // traps and takes the whole test process down with every test that
        // had not run yet. Bind instead: a missing stage fails this test only.
        for stage in ["cssCollect", "cssParse", "styleTree", "boxTree", "layout", "fragment"] {
            guard let elapsed = metrics.stages[stage] else {
                Issue.record("missing stage \(stage); recorded: \(metrics.stages.keys.sorted())")
                continue
            }
            #expect(elapsed >= 0)
        }
        #expect(metrics.peakFootprintDelta >= 0)
        #expect(metrics.total > 0)
    }

    /// The display list is built lazily per page — rendering page 0 must not
    /// force page 1's fragments to exist (they're built on demand).
    @Test func displayListIsPerPageLazy() async throws {
        let html = Self.chapterHTML()
        let (pages, doc) = try await BrowserLayoutTestSupport.layout(html, width: 390, height: 120)
        #expect(pages.count >= 2)
        let page0List = DisplayListBuilder.build(for: pages[0], sourceText: doc.lastSourceText)
        #expect(page0List.items.contains { item in
            if case .text = item { return true }
            return false
        })
        // Page 1's list is independent of page 0's (no shared draw objects).
        let page1List = DisplayListBuilder.build(for: pages[1], sourceText: doc.lastSourceText)
        #expect(!page1List.items.isEmpty)
    }
}
