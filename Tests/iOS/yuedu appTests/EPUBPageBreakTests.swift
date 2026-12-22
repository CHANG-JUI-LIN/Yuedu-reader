import Combine
import Foundation
import Testing
import UIKit
import YueduCoreText
@testable import yuedu_app

/// A book's own page breaks (`page-break-before`, `break-after`, …) end the page in the paged
/// reader (`EPUBBrowserLayoutResourceAdapter.honorsPageBreaks`). How the engine places what
/// follows one is the package's `BrowserForcedPageBreakTests`.
@Suite("EPUB page breaks", .serialized)
@MainActor
struct EPUBPageBreakTests {
    /// The text of each page of a chapter whose body is `body`, as the reader pages it.
    private static func pages(_ body: String, css: String) async throws -> [String] {
        let url = try await BookWritingModesTests.epub(language: "zh", progression: "ltr", css: css, chapters: [body])
        let session = try await PublicationSession.open(sourceURL: url)
        let renderer = EPUBPageRenderer()
        renderer.load(publicationSession: session, bookIdentifier: UUID().uuidString,
                      renderSize: AozoraPageCentringTests.pageSize,
                      settings: AozoraPageCentringTests.settings(.horizontal))
        for await ready in renderer.$isCoreTextReady.values where ready { break }
        let engine = try #require(renderer.engine as? BrowserLayoutPageEngine)
        _ = await engine.preloadChapter(at: 0)
        let layout = try #require(engine.testLayout(for: 0))
        let source = layout.sourceText as NSString
        func ranges(_ fragments: [Fragment]) -> [NSRange] {
            fragments.flatMap { fragment -> [NSRange] in
                switch fragment {
                case .text(let text): return [text.sourceRange]
                case .group(let children): return ranges(children)
                case .fill, .image: return []
                }
            }
        }
        return layout.pages.map { page in ranges(page.fragments).map { source.substring(with: $0) }.joined() }
    }

    @Test func theBooksBreaksEndThePage() async throws {
        let css = ".before { page-break-before: always; } .after { break-after: page; }"
        #expect(try await Self.pages("<p>甲</p><p class=\"before\">乙</p><p>丙</p>", css: css) == ["甲", "乙丙"])
        #expect(try await Self.pages("<p class=\"after\">甲</p><p>乙</p>", css: css) == ["甲", "乙"])
        #expect(try await Self.pages("<p>甲</p><div style=\"page-break-after:always\"></div><p>乙</p>", css: "") == ["甲", "乙"])
        // The chapter already starts a page, and nothing follows its end.
        #expect(try await Self.pages("<p class=\"before\">甲</p><p class=\"after\">乙</p>", css: css) == ["甲乙"])
    }

    @Test func aBreakForPrintedPagesIsNotTheReaders() async throws {
        let css = "@media print { p { page-break-before: always; } } p { page-break-inside: avoid; }"
        #expect(try await Self.pages("<p>甲</p><p>乙</p>", css: css) == ["甲乙"])
    }
}
