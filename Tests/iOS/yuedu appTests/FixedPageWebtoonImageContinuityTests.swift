import Foundation
import Nuke
import Testing
import UIKit
@testable import yuedu_app

/// 條漫接章時，畫面上已經載好的頁不能被清掉再重載。
///
/// 回饋 #114（iOS 27.2、線上漫畫、條漫）：下滑偶爾閃黑一下，「圖片已加載」。接下一章（或上一章）
/// 原本整個 reloadData：畫面上每一格都被回收，prepareForReuse 清掉圖，willDisplay 再向 Nuke
/// 非同步要——就算記憶體快取裡就有，Nuke 也要先跳到自己的佇列才查快取，中間至少一幀露出閱讀器的
/// 黑底。捲回看過的頁、捲到預抓好的頁，也是同一個非同步空檔。
@Suite("Fixed page webtoon image continuity", .serialized)
@MainActor
struct FixedPageWebtoonImageContinuityTests {

    private static let size = CGSize(width: 400, height: 800)
    private static let configuration = FixedPageReaderConfiguration.recommendedDefault(for: .webtoon)

    @Test("the watch sees an image view being cleared")
    func watchSeesClears() {
        // The continuity tests below pass when this watch counts nothing; make sure it counts.
        let imageView = UIImageView(image: UIImage())
        let watch = ImageClearWatch([imageView])
        imageView.image = nil
        #expect(watch.clears == 1)
    }

    @Test("a page whose image is already in memory shows it before load() returns")
    func cachedImageIsShownSynchronously() {
        let page = Self.cachedPages(count: 1, chapter: "sync", imageSize: CGSize(width: 100, height: 200))[0]
        let cell = FixedPageWebtoonCell(frame: CGRect(origin: .zero, size: Self.size))
        var reports: [(index: Int, ratio: CGFloat)] = []
        cell.configure(
            page: page,
            index: 3,
            targetWidth: Self.size.width,
            cropBorders: Self.configuration.cropBorders
        ) { index, _, ratio in
            reports.append((index, ratio))
        }

        cell.load()

        #expect(cell.imageView.image != nil)
        #expect(reports.count == 1)
        #expect(reports.first?.index == 3)
        #expect(abs((reports.first?.ratio ?? 0) - 2) < 0.01)
    }

    @Test("appending the next chapter leaves the pages on screen untouched")
    func appendKeepsPagesOnScreen() async throws {
        try await Self.withReader(Self.cachedPages(count: 4, chapter: "append")) { reader in
            let shown = try await Self.pagesOnScreen(in: reader)
            let watch = ImageClearWatch(shown.map(\.cell.imageView))

            reader.appendPages(Self.cachedPages(count: 3, chapter: "append-next"))
            reader.collectionView.layoutIfNeeded()

            #expect(reader.pages.count == 7)
            #expect(watch.clears == 0, "a page on screen lost its image while the next chapter was added")
            Self.expectStillShown(shown, movedBy: 0, in: reader)
        }
    }

    @Test("prepending the previous chapter leaves the pages on screen untouched and in place")
    func prependKeepsPagesOnScreen() async throws {
        try await Self.withReader(Self.cachedPages(count: 4, chapter: "prepend")) { reader in
            let shown = try await Self.pagesOnScreen(in: reader)
            let watch = ImageClearWatch(shown.map(\.cell.imageView))

            reader.insertPagesAbove(Self.cachedPages(count: 2, chapter: "prepend-previous"))
            reader.collectionView.layoutIfNeeded()

            #expect(reader.pages.count == 6)
            #expect(watch.clears == 0, "a page on screen lost its image while the previous chapter was added")
            Self.expectStillShown(shown, movedBy: 2, in: reader)
        }
    }

    @Test("a page's image that lands after a prepend sizes the item the page moved to")
    func reportAfterPrependSizesMovedPage() async throws {
        var strip = Self.cachedPages(count: 3, chapter: "late")
        // Its image only arrives once the previous chapter is above it.
        let late = Self.page(chapter: "late-arrival", id: 1)
        strip[1] = late
        try await Self.withReader(strip) { reader in
            let collectionView = reader.collectionView
            _ = try await Self.pagesOnScreen(in: reader, items: [0])
            let lateCell = try #require(collectionView.cellForItem(at: IndexPath(item: 1, section: 0)) as? FixedPageWebtoonCell)

            reader.insertPagesAbove(Self.cachedPages(count: 2, chapter: "late-previous"))
            collectionView.layoutIfNeeded()
            #expect(reader.pages[3] == late)

            // What a redisplay or a display-scale change does with the cell on screen.
            Self.cache(late, imageSize: CGSize(width: 100, height: 300))
            let cell = try #require(collectionView.cellForItem(at: IndexPath(item: 3, section: 0)) as? FixedPageWebtoonCell)
            #expect(cell === lateCell)
            cell.load()
            collectionView.layoutIfNeeded()

            let frame = try #require(reader.layout.layoutAttributesForItem(at: IndexPath(item: 3, section: 0))?.frame)
            #expect(abs(frame.height - Self.size.width * 3) < 0.01)
            #expect(cell.imageView.accessibilityIdentifier == "webtoon_page_3")
        }
    }

    /// 回饋 #342（3.0.4、漫畫、條漫）：上滑看已載入的頁，整個畫面黑一幀，下滑不會。上方的頁
    /// 量到真實比例、整串往下長，畫面上的頁要原地不動，也不能被結束顯示一幀（unload 清圖）。
    @Test("a page above the screen that grows taller than the screen leaves the pages on screen shown")
    func heightChangeAboveKeepsPagesOnScreen() async throws {
        let strip = Self.cachedPages(count: 10, chapter: "grow-above")
        try await Self.withReader(strip) { reader in
            reader.goToPage(5, animated: false)
            await Self.settle()
            let shown = try await Self.pagesOnScreen(in: reader)
            #expect(shown.allSatisfy { $0.item > 1 })
            let watch = ImageClearWatch(shown.map(\.cell.imageView))

            // 400 × 5 = 2000 pt, against a 574 pt placeholder: the strip below moves down by
            // more than a screen.
            reader.pageImageDidLoad(index: 1, page: strip[1], ratio: 5)
            reader.collectionView.layoutIfNeeded()

            #expect(watch.clears == 0, "a page on screen lost its image when a page above grew")
            Self.expectStillShown(shown, movedBy: 0, in: reader)
        }
    }

    /// The same, as a reader scrolling up meets it: the page coming in at the top already has
    /// its image in memory (pages above are prefetched, FB-313), so it reports its height from
    /// inside the list's own display pass.
    @Test("scrolling up onto a prefetched page taller than its placeholder leaves the pages on screen shown")
    func scrollingUpOntoTallerPrefetchedPageKeepsPagesOnScreen() async throws {
        // Item 3 is never on screen before the scroll up reaches it.
        var strip = Self.cachedPages(count: 12, chapter: "scroll-up")
        strip[3] = Self.page(chapter: "scroll-up-tall", id: 3)
        Self.cache(strip[3], imageSize: CGSize(width: 100, height: 500))
        try await Self.withReader(strip) { reader in
            let collectionView = reader.collectionView
            reader.goToPage(8, animated: false)
            await Self.settle()
            // Scroll up, a frame at a time, until item 4 is the top page on screen.
            var offset = collectionView.contentOffset.y
            let stop = Self.size.width * 1.435 * 4 + 12
            while offset > stop {
                offset = max(stop, offset - 40)
                collectionView.contentOffset.y = offset
                collectionView.layoutIfNeeded()
            }
            let shown = try await Self.pagesOnScreen(in: reader)
            #expect(shown.allSatisfy { $0.item >= 4 })
            let watch = ImageClearWatch(shown.map(\.cell.imageView))

            // Item 3's bottom edge comes on screen, and with it its 2000 pt image.
            collectionView.contentOffset.y = offset - 40
            collectionView.layoutIfNeeded()
            collectionView.layoutIfNeeded()

            let tall = try #require(reader.layout.layoutAttributesForItem(at: IndexPath(item: 3, section: 0))?.frame)
            #expect(abs(tall.height - Self.size.width * 5) < 0.01)
            #expect(watch.clears == 0, "a page on screen lost its image when the page above it came in")
            for page in shown {
                let cell = collectionView.cellForItem(at: IndexPath(item: page.item, section: 0))
                #expect(cell === page.cell, "item \(page.item) is in another cell")
                #expect(page.cell.imageView.image === page.image, "item \(page.item) shows another image")
                // Everything on screen moved down by the 40 pt scrolled, and no further.
                #expect(
                    abs(page.cell.frame.minY - collectionView.contentOffset.y - page.screenY - 40) < 0.5,
                    "item \(page.item) moved on screen"
                )
            }
        }
    }

    // MARK: - Chapter limit

    @Test("a fourth chapter below lets go of the first once it is off screen; the pages on screen stay put")
    func appendingAFourthChapterDropsTheFirst() async throws {
        let chapters = (0..<4).map { Self.cachedPages(count: 4, chapter: "limit-append-\($0)") }
        let container = HeldChaptersContainer()
        container.held.reset(to: 0, pageCount: 4)
        try await Self.withReader(chapters[0], container: container) { reader in
            for index in 1...2 {
                container.held.append(index, pageCount: 4)
                reader.appendPages(chapters[index])
            }
            #expect(reader.pages.count == 12)
            // Read on into the third chapter.
            reader.goToPage(8, animated: false)
            await Self.settle()
            let shown = try await Self.pagesOnScreen(in: reader)
            let watch = ImageClearWatch(shown.map(\.cell.imageView))
            let page = reader.currentPageIndex()

            container.held.append(3, pageCount: 4)
            reader.appendPages(chapters[3])
            reader.collectionView.layoutIfNeeded()

            #expect(container.held.chapters.map(\.index) == [1, 2, 3])
            #expect(reader.pages == Array(chapters[1...3].joined()))
            #expect(reader.currentPageIndex() == page - 4)
            #expect(watch.clears == 0)
            Self.expectStillShown(shown, movedBy: -4, in: reader)
            for shownPage in shown {
                #expect(shownPage.cell.imageView.accessibilityIdentifier == "webtoon_page_\(shownPage.item - 4)")
            }
        }
    }

    @Test("a fourth chapter above lets go of the last once it is off screen; the pages on screen stay put")
    func prependingAFourthChapterDropsTheLast() async throws {
        let chapters = (0..<4).map { Self.cachedPages(count: 4, chapter: "limit-prepend-\($0)") }
        let container = HeldChaptersContainer()
        container.held.reset(to: 1, pageCount: 4)
        try await Self.withReader(chapters[1], container: container) { reader in
            for index in 2...3 {
                container.held.append(index, pageCount: 4)
                reader.appendPages(chapters[index])
            }
            await Self.settle()
            let shown = try await Self.pagesOnScreen(in: reader)
            let watch = ImageClearWatch(shown.map(\.cell.imageView))

            container.held.prepend(0, pageCount: 4)
            reader.insertPagesAbove(chapters[0])
            reader.collectionView.layoutIfNeeded()

            #expect(container.held.chapters.map(\.index) == [0, 1, 2])
            #expect(reader.pages == Array(chapters[0...2].joined()))
            #expect(watch.clears == 0)
            Self.expectStillShown(shown, movedBy: 4, in: reader)
        }
    }

    @Test("a chapter still on screen is kept past the limit, and let go of once it scrolls away")
    func chapterOnScreenIsKept() async throws {
        // One page each: the first two chapters share the screen.
        let chapters = (0..<5).map { Self.cachedPages(count: 1, chapter: "limit-kept-\($0)") }
        let container = HeldChaptersContainer()
        container.held.reset(to: 0, pageCount: 1)
        try await Self.withReader(chapters[0], container: container) { reader in
            for index in 1...2 {
                container.held.append(index, pageCount: 1)
                reader.appendPages(chapters[index])
            }
            await Self.settle()
            container.held.append(3, pageCount: 1)
            reader.appendPages(chapters[3])
            #expect(container.held.chapters.map(\.index) == [0, 1, 2, 3])
            #expect(reader.pages.count == 4)

            // Both chapters above the screen go once the next one comes in.
            reader.goToPage(2, animated: false)
            await Self.settle()
            container.held.append(4, pageCount: 1)
            reader.appendPages(chapters[4])
            #expect(container.held.chapters.map(\.index) == [2, 3, 4])
            #expect(reader.pages == Array(chapters[2...4].joined()))
        }
    }

    // MARK: - Helpers

    /// Lets the chapter loads the list starts as it scrolls (a stand-in container answers
    /// them with nothing) run to their end, so neither end of the strip counts as loading.
    private static func settle() async {
        for _ in 0..<5 { await Task.yield() }
    }

    struct ShownPage {
        let item: Int
        let cell: FixedPageWebtoonCell
        let image: UIImage
        /// Where the page starts on screen.
        let screenY: CGFloat
    }

    /// A webtoon reader in a key window, so the list displays cells and `willDisplay` loads them.
    private static func withReader(
        _ pages: [FixedPage],
        container: FixedPageReaderContainer? = nil,
        _ body: (FixedPageWebtoonViewController) async throws -> Void
    ) async throws {
        let targetWidth = FixedPageTargetWidth()
        targetWidth.value = size.width
        let reader = FixedPageWebtoonViewController(
            fixedPageReaderConfiguration: configuration,
            targetWidth: targetWidth
        )
        reader.container = container
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = reader
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        reader.view.layoutIfNeeded()
        reader.setPages(pages, startPage: 0)
        try await body(reader)
    }

    /// The pages on screen (or just `items` of them) once each shows its image. A reader that
    /// was just given its pages may still be fetching the first ones.
    private static func pagesOnScreen(
        in reader: FixedPageWebtoonViewController,
        items: Set<Int>? = nil
    ) async throws -> [ShownPage] {
        let collectionView = reader.collectionView
        let deadline = ContinuousClock.now + .seconds(5)
        var shown: [ShownPage] = []
        var expected = 0
        repeat {
            collectionView.layoutIfNeeded()
            let visible = collectionView.indexPathsForVisibleItems
                .filter { items?.contains($0.item) ?? true }
                .sorted()
            expected = visible.count
            shown = visible.compactMap { indexPath in
                guard let cell = collectionView.cellForItem(at: indexPath) as? FixedPageWebtoonCell,
                      let image = cell.imageView.image
                else { return nil }
                return ShownPage(
                    item: indexPath.item,
                    cell: cell,
                    image: image,
                    screenY: cell.frame.minY - collectionView.contentOffset.y
                )
            }
            if expected > 0, shown.count == expected { return shown }
            try await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < deadline
        Issue.record("only \(shown.count) of \(expected) pages on screen got their images")
        return shown
    }

    /// Each page that was on screen is still there, `movedBy` items further down the strip:
    /// in the same cell, with the same image, at the same place on screen.
    private static func expectStillShown(
        _ shown: [ShownPage],
        movedBy offset: Int,
        in reader: FixedPageWebtoonViewController
    ) {
        let collectionView = reader.collectionView
        #expect(!shown.isEmpty)
        for page in shown {
            let indexPath = IndexPath(item: page.item + offset, section: 0)
            let cell = collectionView.cellForItem(at: indexPath)
            #expect(cell === page.cell, "item \(indexPath.item) is in another cell")
            #expect(page.cell.imageView.image === page.image, "item \(indexPath.item) shows another image")
            #expect(
                abs(page.cell.frame.minY - collectionView.contentOffset.y - page.screenY) < 0.5,
                "item \(indexPath.item) moved on screen"
            )
        }
    }

    /// Pages whose images are in Nuke's memory cache, under the request the reader makes.
    /// 200×287 is the layout's placeholder ratio, so their arrival changes no height.
    private static func cachedPages(
        count: Int,
        chapter: String,
        imageSize: CGSize = CGSize(width: 200, height: 287)
    ) -> [FixedPage] {
        (0..<count).map { index in
            let page = page(chapter: chapter, id: index)
            cache(page, imageSize: imageSize)
            return page
        }
    }

    /// A page with a file of its own that does not exist: nothing but the memory cache can
    /// give it an image.
    private static func page(chapter: String, id: Int) -> FixedPage {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "FixedPageWebtoonImageContinuityTests-\(chapter)-\(id)-\(UUID().uuidString).jpg"
        )
        return FixedPage(id: id, imageURL: url.absoluteString, headers: [:], localURL: url)
    }

    private static func cache(_ page: FixedPage, imageSize: CGSize) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: imageSize, format: format).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: imageSize))
        }
        let request = FixedPageImageLoader.request(
            for: page,
            targetWidth: size.width,
            cropBorders: configuration.cropBorders
        )
        ImagePipeline.shared.cache[request] = ImageContainer(image: image)
    }
}

/// Counts every time one of `imageViews` is left without an image: a frame in which the
/// reader's black background shows through that page.
@MainActor
private final class ImageClearWatch {
    private(set) var clears = 0
    private var observations: [NSKeyValueObservation] = []

    init(_ imageViews: [UIImageView]) {
        observations = imageViews.map { imageView in
            imageView.observe(\.image, options: [.new]) { [weak self] _, change in
                let cleared = change.newValue.map { $0 == nil } ?? false
                MainActor.assumeIsolated {
                    if cleared { self?.clears += 1 }
                }
            }
        }
    }
}

/// Holds the strip's chapters the way the reader's container does, and nothing else.
@MainActor
private final class HeldChaptersContainer: FixedPageReaderContainer {
    var held = FixedPageHeldChapters()

    func readerSurplusChapterPageCount(atStart: Bool) -> Int? {
        held.surplusChapter(atStart: atStart)?.pageCount
    }

    func readerDidDropChapter(atStart: Bool) {
        held.drop(atStart: atStart)
    }

    func reader(didMoveToPage page: Int, total: Int) {}
    func readerRequestsNextChapter() {}
    func readerRequestsPreviousChapter() {}
    func readerHideControlsForPageTurn() -> Bool { false }
    func readerToggleControls() {}
    func readerToggleBookmark() {}
    func readerShowTableOfContents() {}
}
