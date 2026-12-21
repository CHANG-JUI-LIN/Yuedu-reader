import Testing
import UIKit
@testable import yuedu_app

/// Local, opt-in corpus acceptance. The portable regressions live in
/// EPUBRenderingTests and BrowserLayoutPageEngineTests; books are not vendored.
@Suite(.serialized)
@MainActor
struct ReaderInteractionCorpusTests {
    private nonisolated static let corpus = "/Users/zhangruilin/Desktop/Test document/EPUB Format/"

    @Test(.enabled(if: FileManager.default.fileExists(atPath: corpus + "《全能游戏设计师1》作者：冷陌 & 青衫取醉.epub")))
    func gameDesignerBackgroundChaptersKeepTheirOwnPosition() async throws {
        let session = try await PublicationSession.open(sourceURL: URL(fileURLWithPath:
            Self.corpus + "《全能游戏设计师1》作者：冷陌 & 青衫取醉.epub"))
        let settings = EPUBTestFixtures.renderSettings()
        let size = CGSize(width: 440, height: 900)
        let engine = BrowserLayoutPageEngine(
            resource: EPUBBrowserLayoutResourceAdapter(session: session), settings: settings, mode: .browserAuto
        )
        await engine.start(renderSize: size, bookId: UUID().uuidString)
        for spine in [3, 4] {
            let outcome = await engine.preloadChapter(at: spine)
            #expect(outcome != .contentUnavailable)
            let page = try #require(engine.pageIndex(for: .chapterStart(spine)))
            #expect(engine.readingPosition(forPage: page)?.spineIndex == spine)
        }
    }
}
