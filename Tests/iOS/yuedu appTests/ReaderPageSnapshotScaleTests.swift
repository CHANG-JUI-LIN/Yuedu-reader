import Testing
import UIKit
@testable import yuedu_app

/// 回饋中心 #368: the picture a 覆蓋 or 水波紋 turn moves was one pixel per point, so its
/// text was soft and grey until the turn landed on the live page.
@Suite("Page snapshots at the screen's resolution", .serialized)
@MainActor
struct ReaderPageSnapshotScaleTests {
    private static let size = CGSize(width: 300, height: 400)

    @Test("a snapshot has the display's pixels and is the page drawn live", arguments: [1, 2, 3] as [CGFloat])
    func snapshotMatchesTheLivePage(scale: CGFloat) async throws {
        let engine = await Self.engine(displayScale: scale)
        let snapshot = try #require(engine.renderSnapshot(forPage: 0))
        #expect(snapshot.size == Self.size)
        let pixels = try #require(snapshot.cgImage)
        #expect(pixels.width == Int(Self.size.width * scale))
        #expect(pixels.height == Int(Self.size.height * scale))

        let controller = try #require(engine.pageViewController(at: 0) as? BrowserLayoutPageViewController)
        controller.pageView.frame = CGRect(origin: .zero, size: Self.size)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let live = UIGraphicsImageRenderer(size: Self.size, format: format).image { _ in
            controller.pageView.draw(controller.pageView.bounds)
        }
        #expect(snapshot.pngData() == live.pngData())
    }

    @Test("a photo behind the text is scaled to the page's pixels once, and drawn as it was")
    func photoBackgroundIsFittedToThePage() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        func photo(_ size: CGSize) -> UIImage {
            UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor.orange.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                UIColor.blue.setFill()
                context.fill(CGRect(x: 0, y: 0, width: size.width / 2, height: size.height / 2))
            }
        }
        let large = photo(CGSize(width: 2400, height: 1800))
        let fitted = ReaderPageBackground.fitted(large, toPage: Self.size, scale: 3)
        #expect(fitted.size == Self.size)
        #expect(fitted.cgImage?.width == 900)
        #expect(fitted.cgImage?.height == 1200)

        format.scale = 3
        func page(_ picture: UIImage) -> Data? {
            UIGraphicsImageRenderer(size: Self.size, format: format).image { _ in
                ReaderPageBackground.draw(picture, in: CGRect(origin: .zero, size: Self.size))
            }.pngData()
        }
        #expect(page(fitted) == page(large))

        format.scale = 1
        let small = photo(CGSize(width: 300, height: 400))
        #expect(ReaderPageBackground.fitted(small, toPage: Self.size, scale: 3) === small)
    }

    @Test("a spread's picture keeps its pages' pixels")
    func spreadKeepsThePagesDensity() async throws {
        let engine = await Self.engine(displayScale: 3)
        let page = try #require(engine.renderSnapshot(forPage: 0))
        let spread = try #require(ReaderSpreadSnapshot.compose(
            left: nil, right: page, gutter: 20, backgroundColor: .white
        ))
        #expect(spread.size == CGSize(width: Self.size.width * 2 + 20, height: Self.size.height))
        #expect(spread.scale == 3)
        let pixels = try #require(spread.cgImage)
        let right = try #require(pixels.cropping(to: CGRect(
            x: (Self.size.width + 20) * 3, y: 0, width: Self.size.width * 3, height: Self.size.height * 3
        )))
        #expect(UIImage(cgImage: right).pngData() == page.cgImage.flatMap { UIImage(cgImage: $0).pngData() })
        #expect(ReaderSpreadSnapshot.compose(left: nil, right: nil, gutter: 20, backgroundColor: .white) == nil)
    }

    private static func engine(displayScale: CGFloat) async -> BrowserLayoutPageEngine {
        var settings = ReaderRenderSettings(
            theme: "paper", textColor: .black, backgroundColor: .white,
            fontSize: 20, lineHeightMultiple: 1.4, lineSpacing: 0,
            paragraphSpacing: 0, letterSpacing: 0, marginH: 0, marginV: 0,
            footerHeight: 0, contentInsets: .zero
        )
        settings.displayScale = displayScale
        let resource = MockBrowserLayoutResource(chapters: [.init(
            title: "Test", href: "chapter0.xhtml",
            html: "<p>\(String(repeating: "翻頁時文字變黑一下。", count: 12))</p>", css: []
        )])
        let engine = BrowserLayoutPageEngine(resource: resource, settings: settings, mode: .browserAuto)
        await engine.start(renderSize: size, bookId: "page-snapshot-scale")
        return engine
    }
}
