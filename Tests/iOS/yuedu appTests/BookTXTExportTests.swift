import Foundation
import Testing
@testable import yuedu_app

/// 匯出 TXT (feedback #351).
@Suite("Book TXT export", .serialized)
struct BookTXTExportTests {
    private func makeBook() -> ReadingBook {
        var book = ReadingBook(title: "長/篇: 小說", author: "作者甲", source: "https://export.example/book", contentFilename: "")
        book.isOnline = true
        book.contentPipelineKind = .html
        book.bookSourceId = UUID()
        book.downloadedChapterCount = 2
        book.onlineChapters = [
            OnlineChapterRef(index: 0, title: "第一卷", url: "", isVolume: true),
            OnlineChapterRef(index: 1, title: "第一章 開始", url: "https://export.example/1"),
            OnlineChapterRef(index: 2, title: "第二章 沒下載", url: "https://export.example/2"),
            OnlineChapterRef(index: 3, title: "第三章 結束", url: "https://export.example/3"),
        ]
        return book
    }

    private func download(_ index: Int, _ text: String, of book: ReadingBook) throws {
        let ref = try #require(book.onlineChapters?[index])
        _ = try BookSourceFetcher.shared.saveToCache(
            content: text, bookId: book.id, chapterIndex: index, sourceURL: ref.url, tocTitle: ref.title)
    }

    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("txt-export-\(UUID().uuidString)")
    }

    @Test("downloaded chapters are written in order, each title once; the rest are counted")
    func writesDownloadedChapters() async throws {
        let book = makeBook()
        let folder = folder()
        defer {
            BookSourceFetcher.shared.clearAllChapterCache(bookId: book.id)
            try? FileManager.default.removeItem(at: folder)
        }
        try download(1, "清晨的霧還沒散。\n他推開了門。", of: book)
        try download(3, "故事到這裡結束。", of: book)

        let result = try await BookTXTExport.write(book, to: folder)

        #expect(result.chapterCount == 2)
        #expect(result.missingCount == 1)
        #expect(result.fileURL.pathExtension == "txt")
        let text = try String(contentsOf: result.fileURL, encoding: .utf8)
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        #expect(lines == [
            "長/篇: 小說", "\(localized("作者"))：作者甲", "第一卷",
            "第一章 開始", "清晨的霧還沒散。", "他推開了門。",
            "第三章 結束", "故事到這裡結束。",
        ])
    }

    @Test("a chapter the reader would fetch again is exported, and stays on the device")
    func exportDeletesNothing() async throws {
        let book = makeBook()
        let folder = folder()
        let fetcher = BookSourceFetcher.shared
        defer {
            fetcher.clearAllChapterCache(bookId: book.id)
            try? FileManager.default.removeItem(at: folder)
        }
        let ref = try #require(book.onlineChapters?[1])
        _ = try fetcher.saveToCache(content: "舊版下載的正文。", bookId: book.id, chapterIndex: 1,
                                    sourceURL: ref.url, tocTitle: ref.title, rawHTML: "<p>舊版下載的正文。</p>",
                                    storeNormalizedHTML: true)
        // As an older build left it: its markup from before the current render version.
        let artifact = StorageLocations.onlineCache.appendingPathComponent(book.id.uuidString)
            .appendingPathComponent("1.package.json")
        var fields = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: artifact)) as? [String: Any])
        fields["renderArtifactVersion"] = 0
        try JSONSerialization.data(withJSONObject: fields).write(to: artifact)
        // And that markup lost the text, which the body beside it still has.
        try Data("<html><body><h1>第一章 開始</h1></body></html>".utf8).write(
            to: artifact.deletingLastPathComponent().appendingPathComponent("1.normalized.xhtml"))
        func saved() -> ChapterPackage? {
            fetcher.loadChapterPackageSync(bookId: book.id, chapterIndex: 1, expectedSourceURL: ref.url, expectedTOCTitle: ref.title)
        }
        #expect(OnlineChapterCacheWritePolicy.shouldRefetchStrippedRenderArtifacts(
            package: try #require(saved()), hasBookSource: true), "the fixture is one the reader refetches")

        let result = try await BookTXTExport.write(book, to: folder)

        #expect(try String(contentsOf: result.fileURL, encoding: .utf8).contains("舊版下載的正文。"))
        #expect(saved()?.content == "舊版下載的正文。")
        // Nor does any other read without the network delete it.
        await #expect(throws: BookContentProviderError.self) {
            _ = try await OnlineChapterContentService(book: book, store: nil).payload(at: 1, policy: .cacheOnly)
        }
        #expect(saved() != nil)
    }

    @Test func nothingDownloadedIsAnError() async {
        await #expect(throws: BookTXTExport.NothingDownloaded.self) {
            _ = try await BookTXTExport.write(makeBook(), to: folder())
        }
    }

    @Test func offeredForDownloadedTextOnly() {
        var book = makeBook()
        #expect(BookTXTExport.isOffered(for: book))
        book.contentPipelineKind = .manga
        #expect(!BookTXTExport.isOffered(for: book))
        book.contentPipelineKind = .html
        book.downloadedChapterCount = 0
        #expect(!BookTXTExport.isOffered(for: book))
        #expect(!BookTXTExport.isOffered(for: ReadingBook(title: "本地", contentFilename: "a.txt")))
    }

    @Test func fileNamesAreSafe() {
        #expect(!BookTXTExport.filename(for: makeBook()).contains("/"))
        #expect(BookTXTExport.filename(for: ReadingBook(title: "..", contentFilename: "")) == "book.txt")
    }
}
