import Foundation
import Testing
@testable import yuedu_app

/// 網址匯入 read a fetched page on the main actor: a 920 KB page held the main thread for
/// 3.7 s (回饋中心 #322, Crashlytics 0d8ff3e0). `WebPageImporter` reads it off the main actor,
/// from one parse of the page.
@Suite("Web page importer")
@MainActor
struct WebPageImporterTests {
    private struct FixedPageFetcher: WebContentFetching {
        let html: String
        func fetchHTML(
            url: URL, method: String, body: String?, headers: [String: String],
            baseURL: String, charset: String?
        ) async throws -> String { html }
    }

    private final class ThreadRecord: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Bool] = []
        private var ms: Double = 0
        func record(onMain: Bool, ms: Double) {
            lock.lock(); values.append(onMain); self.ms += ms; lock.unlock()
        }
        var onMain: [Bool] { lock.lock(); defer { lock.unlock() }; return values }
        var parseMs: Double { lock.lock(); defer { lock.unlock() }; return ms }
    }

    private static let paragraph = "這是一段夠長的正文，有逗號，也有句號。"
    private static let pageURL = URL(string: "https://example.com/blog/entry-1.html")!

    private static func chapterPage(paragraphs: Int, chapters: Int, filler: Int = 0) -> String {
        let links = (1...chapters).map { "<dd><a href=\"/blog/entry-\($0).html\">第\($0)章 標題</a></dd>" }
        let text = (0..<paragraphs).map { "<p>段落\($0)：\(paragraph)</p>" }
        let side = (0..<filler).map { "<div class=\"side\"><span>側欄\($0)</span><a href=\"/tag/\($0)\">標籤</a></div>" }
        return """
        <html><head><title> 網頁小說 </title><script>var x = 1;</script></head><body>
        <nav><dl>\(links.joined())</dl></nav>
        <div id="content">\(text.joined())</div>
        \(side.joined())
        </body></html>
        """
    }

    /// `OnlineChapterRef.id` is a fresh UUID per ref, so refs compare by what they say.
    private static func rows(_ refs: [OnlineChapterRef]) -> [String] {
        refs.map { "\($0.index)|\($0.title)|\($0.url)" }
    }

    private func importer(html: String, record: ThreadRecord) -> WebPageImporter {
        var importer = WebPageImporter(fetcher: FixedPageFetcher(html: html))
        importer.parsePage = { html, pageURL in
            let t0 = ProcessInfo.processInfo.systemUptime
            let result = WebNovelParser.parsePage(html: html, pageURL: pageURL)
            record.record(onMain: Thread.isMainThread, ms: (ProcessInfo.processInfo.systemUptime - t0) * 1000)
            return result
        }
        return importer
    }

    @Test func readsThePageOffTheMainThreadAndReturnsItsTextLinksAndTitle() async throws {
        let html = Self.chapterPage(paragraphs: 8, chapters: 5)
        let record = ThreadRecord()

        let page = try await importer(html: html, record: record).fetchPage(url: Self.pageURL)

        #expect(record.onMain == [false])
        #expect(page.html == html)
        #expect(page.title == "網頁小說")
        #expect(page.tocRefs.map(\.title) == (1...5).map { "第\($0)章 標題" })
        #expect(page.tocRefs.first?.url == "https://example.com/blog/entry-1.html")
        #expect(page.previewCharacterCount == page.previewText.count)
        #expect(page.previewText.hasPrefix("段落0：\(Self.paragraph)"))
        #expect(!page.previewText.contains("第1章"))
    }

    /// One parse gives what the two separate reads gave: links first, then text, because
    /// reading the text removes the `<nav>` that holds the links here.
    @Test func oneParseMatchesTheTwoSeparateReads() {
        let html = Self.chapterPage(paragraphs: 8, chapters: 5)
        let url = Self.pageURL.absoluteString
        let once = WebNovelParser.parsePage(html: html, pageURL: url)
        #expect(once.content == WebNovelParser.extractContent(html: html, pageURL: url))
        #expect(Self.rows(once.tocRefs) == Self.rows(WebNovelParser.parseTOCRefs(html: html, pageURL: url)))
    }

    @Test func aPageWithLittleTextAndNoChaptersIsRefused() async {
        let html = "<html><body><p>太短。</p></body></html>"
        await #expect(throws: WebPageImportError.tooLittleText) {
            try await importer(html: html, record: ThreadRecord()).fetchPage(url: Self.pageURL)
        }
    }

    /// Before: both reads on the main thread, as the sheet did. After: the importer, with the
    /// main thread free. Prints both for the commit message.
    @Test func largePageMainThreadTimeBeforeAndAfter() async throws {
        let html = Self.chapterPage(paragraphs: 6_000, chapters: 2_000, filler: 5_000)
        #expect(html.utf8.count >= 900_000)
        let url = Self.pageURL.absoluteString

        let t0 = ProcessInfo.processInfo.systemUptime
        let text = WebNovelParser.extractContent(html: html, pageURL: url)
        let refs = WebNovelParser.parseTOCRefs(html: html, pageURL: url)
        let beforeMainMs = (ProcessInfo.processInfo.systemUptime - t0) * 1000

        let record = ThreadRecord()
        let page = try await importer(html: html, record: record).fetchPage(url: Self.pageURL)

        #expect(record.onMain == [false])
        #expect(page.previewText == text)
        #expect(Self.rows(page.tocRefs) == Self.rows(refs))

        // The same page read once, on this thread, against the two reads above.
        let t1 = ProcessInfo.processInfo.systemUptime
        _ = WebNovelParser.parsePage(html: html, pageURL: url)
        let onceMs = (ProcessInfo.processInfo.systemUptime - t1) * 1000
        print(String(
            format: "WebPageImporter perf bytes=%d before main=%.0fms after main=0ms background=%.0fms; two parses %.0fms vs one %.0fms",
            html.utf8.count, beforeMainMs, record.parseMs, beforeMainMs, onceMs))
    }
}
