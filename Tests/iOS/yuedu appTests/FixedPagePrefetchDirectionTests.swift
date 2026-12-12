import Foundation
import Nuke
import Testing
import UIKit
@testable import yuedu_app

/// 回饋 #313（3.0.3、iOS 27、條漫）：往上滑圖片會閃，「像是在重新加载，往下滑不會」。翻到一頁時
/// 只預抓它下面的幾頁：往下滑，到的頁早已解碼在記憶體裡、當下就畫上；往上滑，上面的頁從沒抓過——
/// 從書架接著讀、停在章節中間時就是這樣——每一頁都是到了畫面上才開始載入。
@Suite("Fixed page prefetch direction", .serialized)
@MainActor
struct FixedPagePrefetchDirectionTests {

    @Test("the pages above the one reached are decoded before the reader scrolls back to them")
    func pagesAboveAreDecodedAhead() async throws {
        let fetcher = MockChapterFetcher()
        var book = ReadingBook(title: "Manga", author: "", contentFilename: "")
        book.isOnline = true
        book.onlineChapters = [
            OnlineChapterRef(index: 0, title: "Chapter 1", url: "https://example.invalid/chapter/0")
        ]
        let imageURLs = (0..<Self.pageCount).map {
            "https://example.invalid/\(book.id.uuidString)/p\($0).jpg"
        }
        // A downloaded chapter: every page is a file on disk, so a prefetch can decode it
        // without a network.
        let directory = MangaChapterParser.chapterDirectory(bookId: book.id, chapterIndex: 0)
        try Self.writeDownloadedChapter(imageURLs: imageURLs, to: directory)
        defer {
            do { try FileManager.default.removeItem(at: directory) } catch {}
        }
        let content = imageURLs.map { #"<img src="\#($0)">"# }.joined(separator: "\n")
        for _ in 0..<6 {
            await fetcher.enqueuePackage(chapterIndex: 0, package: Self.package(of: book, content: content))
        }

        let metadata = FileManager.default.temporaryDirectory
            .appendingPathComponent("prefetch-direction-\(UUID().uuidString).json")
        defer {
            do { try FileManager.default.removeItem(at: metadata) } catch {}
        }
        let state = FixedPageReaderState()
        let reader = FixedPageReaderViewController(
            book: book, store: BookStore(metadataFileURL: metadata),
            state: state, chapterFetcher: fetcher)

        let scene = try #require(UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        window.rootViewController = reader
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        let opened = ContinuousClock.now + .seconds(5)
        while state.totalPages != Self.pageCount, ContinuousClock.now < opened {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(state.totalPages == Self.pageCount, "the chapter never opened")

        let pages = MangaChapterParser.pages(from: content, headers: [:], localDir: directory)
        try #require(pages.allSatisfy { $0.localURL != nil }, "the pages are not read from disk")
        func isDecoded(_ index: Int) -> Bool {
            let request = FixedPageImageLoader.request(
                for: pages[index],
                targetWidth: reader.targetWidth,
                cropBorders: state.fixedPageReaderConfiguration.cropBorders
            )
            return ImagePipeline.shared.cache.containsCachedImage(for: request)
        }

        // Page 10 reached, as a reader reopening the chapter there would be.
        reader.reader(didMoveToPage: 10, total: Self.pageCount)
        let below = Array(11...15)
        // Opening put page 0 on screen and prefetched 1–5; 6–9 are only reached going back.
        let above = Array(6...9)
        let prefetched = ContinuousClock.now + .seconds(5)
        while !(below + above).allSatisfy(isDecoded), ContinuousClock.now < prefetched {
            try await Task.sleep(for: .milliseconds(20))
        }

        try #require(below.allSatisfy(isDecoded), "the pages below were never prefetched")
        #expect(above.filter { !isDecoded($0) } == [])
    }

    @Test("the prefetch window reaches both ways, nearest first, and stops at the strip's ends")
    func windowStopsAtTheEnds() {
        let window = FixedPageReaderViewController.prefetchPageIndices
        #expect(window(10, 20, 5) == [11, 12, 13, 14, 15, 9, 8, 7, 6, 5])
        #expect(window(0, 20, 5) == [1, 2, 3, 4, 5])
        #expect(window(19, 20, 5) == [18, 17, 16, 15, 14])
        #expect(window(1, 3, 5) == [2, 0])
        #expect(window(0, 0, 5) == [])
    }

    private static let pageCount = 20

    private static func writeDownloadedChapter(imageURLs: [String], to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 300, height: 120)
        var pages: [MangaChapterManifest.Page] = []
        for (index, url) in imageURLs.enumerated() {
            let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor(hue: CGFloat(index) / CGFloat(imageURLs.count), saturation: 0.6, brightness: 0.8, alpha: 1)
                    .setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
            let data = try #require(image.jpegData(compressionQuality: 0.8))
            let filename = String(format: "%03d.jpg", index)
            try data.write(to: directory.appendingPathComponent(filename))
            pages.append(MangaChapterManifest.Page(sourceURL: url, filename: filename, byteCount: Int64(data.count)))
        }
        let manifest = MangaChapterManifest(
            sourceURL: "https://example.invalid/chapter/0",
            tocTitle: "Chapter 1",
            pages: pages,
            completedAt: Date()
        )
        try JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent("manifest.json"))
    }

    private static func package(of book: ReadingBook, content: String) -> ChapterPackage {
        ChapterPackage(
            bookId: book.id,
            chapterIndex: 0,
            sourceURL: nil,
            tocTitle: nil,
            canonicalTitle: nil,
            content: content,
            contentChecksum: "",
            rawHTMLFilename: nil,
            normalizedHTMLFilename: nil,
            savedAt: Date(),
            state: .cached,
            failureReason: nil
        )
    }
}
