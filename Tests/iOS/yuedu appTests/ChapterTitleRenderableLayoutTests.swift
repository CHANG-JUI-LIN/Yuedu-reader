@testable import YueduCoreText
import CoreText
import Testing
import UIKit
@testable import yuedu_app

@Suite("Chapter title block renderables", .serialized)
struct ChapterTitleRenderableLayoutTests {
    @Test("vertical rect maps the canvas into right to left column space")
    func verticalRect() {
        let rect = ChapterTitleCanvasGeometry.resolve(
            canvasSize: CGSize(width: 300, height: 100),
            container: CGRect(x: 20, y: 30, width: 300, height: 500),
            writingMode: .verticalRTL
        )

        #expect(rect.width == 100)
        #expect(rect.height == 300)
        #expect(rect.maxX == 320)
        #expect(rect.minY == 30)
    }
}
