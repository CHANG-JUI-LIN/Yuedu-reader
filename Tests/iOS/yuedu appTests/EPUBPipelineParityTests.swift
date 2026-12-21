import CoreText
import Foundation
import Testing
import UIKit
@testable import yuedu_app

struct EPUBPipelineParityTests {
    @Test @MainActor func unifiedIRPipelineRendersOfficialSampleFixtures() async throws {
        let cases: [(name: String, sample: EPUBTestFixtures.Sample, probes: [String])] = [
            ("linear-algebra", EPUBTestFixtures.linearAlgebra(), ["Let", "be a vector"]),
            ("israelsailing", EPUBTestFixtures.israelSailing(), ["אבישי", "וירוס"]),
            ("georgia", EPUBTestFixtures.georgia(), ["Georgia starts here", "30°", "north latitude"]),
            ("quiz-bindings", EPUBTestFixtures.quizBindings(), ["Gas Giants"]),
            ("prose-smoke", EPUBTestFixtures.proseSmoke(), ["Start", "Simple prose paragraph"]),
        ]

        for testCase in cases {
            let epubURL = try await EPUBTestFixtures.makeArchive(entries: testCase.sample.entries)
            let session = try await PublicationSession.open(sourceURL: epubURL)
            let engine = BrowserLayoutPageEngine(
                resource: EPUBBrowserLayoutResourceAdapter(session: session),
                settings: EPUBTestFixtures.renderSettings(), mode: .browserAuto
            )
            await engine.start(renderSize: CGSize(width: 360, height: 640), bookId: testCase.name)
            let chapterIndex = primaryRenderableChapterIndex(in: session)
            _ = await engine.preloadChapter(at: chapterIndex)
            let text = engine.chapterText(forSpine: chapterIndex) ?? ""

            #expect(!text.isEmpty, "\(testCase.name) rendered empty")
            for probe in testCase.probes {
                #expect(
                    text.contains(probe),
                    "\(testCase.name) missing probe \(probe)"
                )
            }
        }
    }

    private func primaryRenderableChapterIndex(in session: PublicationSession) -> Int {
        session.chapters.firstIndex { chapter in
            chapter.href.hasSuffix("chapter1.xhtml") || chapter.href.hasSuffix("georgia.xhtml")
        } ?? 0
    }
}
