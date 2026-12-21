import Accessibility
import Combine
import Testing
import UIKit
@testable import yuedu_app

@Suite("Page bars survive engine lifecycle", .serialized)
struct EPUBPageBarsLifecycleTests {
    /// 整章翻譯 lays the chapter out on the browser engine too.
    @Test @MainActor func firstTranslatedChapterSnapshotKeepsPreboundBars() async throws {
        var entries = EPUBTestFixtures.proseSmoke().entries
        entries["OPS/chapter1.xhtml"] = Data(EPUBTestFixtures.xhtml(title: "Translated",
            body: "<p>Fallback chapter</p>").utf8)
        let url = try await EPUBTestFixtures.makeArchive(entries: entries)
        let session = try await PublicationSession.open(sourceURL: url)
        let renderer = EPUBPageRenderer()
        let expected = bars(title: "Fallback header")
        renderer.pageBarsProvider = { _ in expected }
        var settings = EPUBTestFixtures.renderSettings()
        settings.translation = ReaderTranslationPresentation(mode: .bilingual)
        renderer.load(publicationSession: session, bookIdentifier: UUID().uuidString,
            renderSize: CGSize(width: 360, height: 800), settings: settings)
        for await ready in renderer.$isCoreTextReady.values where ready { break }
        let engine = try #require(renderer.engine as? BrowserLayoutPageEngine)
        await engine.preloadChapter(at: 0)
        #expect(engine.choice(for: 0)?.isBrowser == true)
        let firstSnapshot = try #require(engine.renderSnapshot(forPage: 0)?.pngData())
        renderer.pageBarsProvider = nil
        #expect(engine.renderSnapshot(forPage: 0)?.pngData() != firstSnapshot)
        renderer.pageBarsProvider = { _ in expected }
        #expect(engine.renderSnapshot(forPage: 0)?.pngData() == firstSnapshot)
    }

    @Test @MainActor func bindingBeforeAsyncEPUBOpenReachesCreatedEngine() async throws {
        let renderer = EPUBPageRenderer()
        let expected = bars(title: "Custom EPUB header")
        renderer.pageBarsProvider = { _ in expected }
        #expect(renderer.engine == nil)

        let url = try await EPUBTestFixtures.makeArchive(entries: EPUBTestFixtures.proseSmoke().entries)
        let session = try await PublicationSession.open(sourceURL: url)
        renderer.load(publicationSession: session, bookIdentifier: UUID().uuidString,
                      renderSize: CGSize(width: 360, height: 800),
                      settings: EPUBTestFixtures.renderSettings())
        let engine = try #require(renderer.engine as? BrowserLayoutPageEngine)
        #expect(engine.pageBarsProvider?(0) == expected)
        for await ready in renderer.$isCoreTextReady.values where ready { break }
        await engine.preloadChapter(at: 0)
        #expect(engine.choice(for: 0)?.isBrowser == true)
        let controller = try #require(engine.pageViewController(at: 0) as? BrowserLayoutPageViewController)
        #expect(controller.pageView.pageBars == expected)
        #expect(controller.pageView.accessibilityCustomContent?.map(\.value) == ["Custom EPUB header", "Custom footer"])
        let withBars = try #require(engine.renderSnapshot(forPage: 0)?.pngData())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: 360, height: 800)
        controller.pageView.frame = CGRect(origin: .zero, size: size)
        let visiblePage = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            controller.pageView.draw(controller.pageView.bounds)
        }
        #expect(visiblePage.pngData() == withBars, "Visible Browser page and flip snapshot must carry identical bars")
        renderer.pageBarsProvider = nil
        #expect(controller.pageView.pageBars == nil)
        #expect(controller.pageView.accessibilityCustomContent?.isEmpty == true)
        let withoutBars = try #require(engine.renderSnapshot(forPage: 0)?.pngData())
        #expect(withBars != withoutBars, "Browser snapshots must paint the configured bars")
        renderer.pageBarsProvider = { _ in expected }
        #expect(controller.pageView.pageBars == expected)
        #expect(engine.renderSnapshot(forPage: 0)?.pngData() == withBars)

    }

    @Test @MainActor func replacementAndPreferenceChangesKeepOneProvider() throws {
        let renderer = EPUBPageRenderer()
        let first = bars(title: "First style")
        renderer.pageBarsProvider = { _ in first }
        loadText(into: renderer, title: "First source")
        let original = try #require(renderer.engine as? BrowserLayoutPageEngine)
        #expect(original.pageBarsProvider?(0) == first)

        loadText(into: renderer, title: "Replacement source")
        let replacement = try #require(renderer.engine as? BrowserLayoutPageEngine)
        #expect(replacement !== original)
        #expect(replacement.pageBarsProvider?(0) == first)

        let updated = bars(title: "Changed style")
        renderer.pageBarsProvider = { _ in updated }
        #expect(replacement.pageBarsProvider?(0) == updated)
        renderer.pageBarsProvider = nil
        #expect(replacement.pageBarsProvider?(0) == nil)
    }

    @Test @MainActor func imageOnlyEPUBPagesPaintBothConfiguredBars() async throws {
        let size = CGSize(width: 320, height: 480)
        var entries = EPUBTestFixtures.proseSmoke().entries
        let package = String(decoding: entries["OPS/package.opf"]!, as: UTF8.self)
        entries["OPS/package.opf"] = Data(package.replacingOccurrences(of: "</manifest>", with:
            "<item id='cover' href='cover.jpg' media-type='image/jpeg'/></manifest>").utf8)
        entries["OPS/cover.jpg"] = EPUBTestFixtures.makeJPEG(width: size.width, height: size.height)
        entries["OPS/chapter1.xhtml"] = Data(EPUBTestFixtures.xhtml(title: "Cover",
            body: "<div><img src=\"cover.jpg\" alt=\"\" style=\"width:100%\"/></div>").utf8)
        let session = try await PublicationSession.open(sourceURL: try await EPUBTestFixtures.makeArchive(entries: entries))
        let renderer = EPUBPageRenderer()
        let expected = bars(title: "Custom image header")
        renderer.pageBarsProvider = { _ in expected }
        renderer.load(publicationSession: session, bookIdentifier: UUID().uuidString,
                      renderSize: size, settings: EPUBTestFixtures.renderSettings())
        for await ready in renderer.$isCoreTextReady.values where ready { break }
        let engine = try #require(renderer.engine as? BrowserLayoutPageEngine)
        await engine.preloadChapter(at: 0)
        #expect(engine.choice(for: 0)?.isBrowser == true)
        let withBars = try #require(engine.renderSnapshot(forPage: 0)?.cgImage)
        renderer.pageBarsProvider = nil
        let withoutBars = try #require(engine.renderSnapshot(forPage: 0)?.cgImage)

        let actual = try #require(withBars.dataProvider?.data) as Data
        let reference = try #require(withoutBars.dataProvider?.data) as Data
        #expect(actual.count == reference.count)
        // The header sits 40pt from the top and the footer 30pt from the bottom (`bars(title:)`).
        let stride = withBars.bytesPerRow
        let rows = withBars.height
        let scale = CGFloat(rows) / size.height
        let top = Int(20 * scale)..<Int(70 * scale)
        let bottom = Int((size.height - 60) * scale)..<Int((size.height - 10) * scale)
        #expect(actual[(top.lowerBound * stride)..<(top.upperBound * stride)]
                != reference[(top.lowerBound * stride)..<(top.upperBound * stride)], "header not painted")
        #expect(actual[(bottom.lowerBound * stride)..<(bottom.upperBound * stride)]
                != reference[(bottom.lowerBound * stride)..<(bottom.upperBound * stride)], "footer not painted")
    }

    @MainActor private func loadText(into renderer: EPUBPageRenderer, title: String) {
        renderer.loadTXTBook(text: "A short chapter.", title: title,
                             renderSize: CGSize(width: 360, height: 800),
                             settings: EPUBTestFixtures.renderSettings())
    }

    private func bars(title: String) -> ReaderPageBars {
        let header = ReaderBarRenderModel(
            bar: .header, slots: [[.text(title)], [], []],
            font: .systemFont(ofSize: 13), color: .black, opacity: 1,
            horizontalPadding: 20, showsDivider: true, accessibilityValue: title
        )
        let footer = ReaderBarRenderModel(
            bar: .footer, slots: [[], [], [.text("Custom footer")]],
            font: .systemFont(ofSize: 12), color: .darkGray, opacity: 0.8,
            horizontalPadding: 24, showsDivider: false, accessibilityValue: "Custom footer"
        )
        return ReaderPageBars(header: header, footer: footer,
                              headerTopOffset: 40, footerBottomOffset: 30)
    }
}
