import Foundation
import Testing
import UIKit
import YueduCoreText
@testable import yuedu_app

/// A book's reading progress as the engine counts it (`BookReadingProgress`). The figures are
/// the legacy engine's for the same books and places: before it went (retirement plan 5-2), the
/// two were compared over 2,734 places in eight books of every kind and matched exactly, so a
/// place synced from an older version reads as the same percentage.
@MainActor
@Suite("Book reading progress", .serialized)
struct BookReadingProgressTests {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/MOBI")

    /// Counts `resource` once every chapter's size is read.
    static func counted(_ resource: any BrowserLayoutResourceProviding) async -> BookReadingProgress {
        let progress = BookReadingProgress(resource: resource)
        await withCheckedContinuation { (read: CheckedContinuation<Void, Never>) in
            progress.onSizesRead = { read.resume() }
            progress.start(bookID: UUID().uuidString)
        }
        return progress
    }

    static func expect(_ progress: BookReadingProgress, _ figures: [(spine: Int, offset: Int, count: Int?, fraction: Double)],
                       sourceLocation: SourceLocation = #_sourceLocation) {
        for figure in figures {
            let fraction = progress.fraction(forSpine: figure.spine, charOffset: figure.offset, characterCount: figure.count)
            #expect(abs(fraction - figure.fraction) < 0.000_001, "\(figure): \(fraction)", sourceLocation: sourceLocation)
        }
    }

    @Test("an EPUB counts by each chapter's size in the archive")
    func epubBySize() async throws {
        for (file, figures) in [
            ("gutenberg-11.epub", [(0, 0, nil as Int?, 0.0), (1, 100, 2000, 0.004144), (14, 5, nil, 0.895509)]),
            ("vertical-zh.epub", [(0, 0, nil, 0.0), (1, 100, 2000, 0.524980), (1, 5, nil, 0.500393)]),
            ("features.epub", [(0, 0, nil, 0.0), (1, 100, 2000, 0.379113), (2, 5, nil, 0.729237)]),
        ] {
            let session = try await PublicationSession.open(sourceURL: Self.fixtures.appendingPathComponent(file))
            let progress = await Self.counted(EPUBBrowserLayoutResourceAdapter(session: session))
            Self.expect(progress, figures.map { ($0.0, $0.1, $0.2, $0.3) })
            #expect(progress.metrics(forSpine: 0, charOffset: 0, characterCount: nil) != nil, "\(file)")
        }
    }

    @Test("a TXT book counts by each chapter's bytes in the file")
    func txtBySize() async throws {
        let basic = await Self.counted(TXTBrowserLayoutResourceAdapter(chapters: try LegacyTXTTextTests.chapters("basic")))
        Self.expect(basic, [(0, 0, nil, 0.0), (1, 100, 2000, 0.924242), (1, 5, nil, 0.939394)])
        let aozora = await Self.counted(TXTBrowserLayoutResourceAdapter(chapters: try LegacyTXTTextTests.chapters("aozora")))
        Self.expect(aozora, [(0, 0, nil, 0.0), (1, 100, 2000, 0.951807), (1, 5, nil, 0.971888)])
    }

    @Test("a Markdown book counts by each section's bytes")
    func markdownBySize() async throws {
        let sections = try LegacyMarkdownTextTests.sections("basic")
        let progress = await Self.counted(MarkdownBrowserLayoutResourceAdapter(sections: sections))
        // One section: chapter 1 is read as the last one, without its count.
        Self.expect(progress, [(0, 0, nil, 0.0), (1, 100, 2000, 0.207039), (0, 5, nil, 0.010352)])
    }

    @Test("an online book counts by chapter, and reads no size")
    func onlineByChapter() {
        let progress = BookReadingProgress(resource: OnlineBrowserLayoutResourceAdapter(provider: SevenChapters(), rules: { _ in [] }))
        progress.start(bookID: UUID().uuidString)
        Self.expect(progress, [(0, 0, nil, 0.0), (1, 100, 2000, 0.15), (6, 5, nil, 0.857143)])
        #expect(progress.metrics(forSpine: 1, charOffset: 0, characterCount: 100) == nil)
        let place = progress.place(forProgress: 0.5, characterCount: { _ in 1000 })
        #expect(place.spineIndex == 3 && place.charOffset == 500, "\(place)")
    }

    @Test("before the sizes are read a book counts by chapter")
    func byChapterUntilTheSizesAreRead() throws {
        let progress = BookReadingProgress(resource: TXTBrowserLayoutResourceAdapter(chapters: try LegacyTXTTextTests.chapters("basic")))
        progress.start(bookID: UUID().uuidString)
        #expect(progress.fraction(forSpine: 1, charOffset: 100, characterCount: 2000) == 0.5)
        #expect(progress.metrics(forSpine: 1, charOffset: 100, characterCount: 2000) == nil)
    }
}

private final class SevenChapters: BookContentProvider, @unchecked Sendable {
    var totalChapters: Int { 7 }
    func chapterTitle(at index: Int) -> String { "第\(index + 1)章" }
    func contentForChapter(index: Int) async throws -> ChapterContentPayload {
        ChapterContentPayload(index: index, title: chapterTitle(at: index), plainText: "", body: .html("<p>字</p>"), sourceHref: nil)
    }
}
