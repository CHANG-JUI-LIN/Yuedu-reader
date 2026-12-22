import Foundation
import Testing
import UIKit
@testable import YueduCoreText
import YueduCoreTextTypography
@testable import yuedu_app

/// 段首縮排 and 對齊 as reading settings (2026-11-21): stored with the reading setup, worn
/// through the one writer, and baked into the paragraphs the reader sets itself.
@Suite("段首縮排與對齊", .serialized)
@MainActor
struct ReaderIndentAlignmentSettingsTests {
    // MARK: - The reading setup

    @Test func eachIsItsOwnScopeRow() {
        var indent = AppearanceThemeReadingSettings()
        indent.firstLineIndent = 1
        #expect(indent.items == [.firstLineIndent])

        var alignment = AppearanceThemeReadingSettings()
        alignment.textAlignment = ReaderBodyTextAlignment.start.rawValue
        #expect(alignment.items == [.textAlignment])

        #expect(indent.overlaid(with: alignment).items == [.firstLineIndent, .textAlignment])
        #expect(indent.restricted(to: [.textAlignment]).isEmpty)
    }

    @Test func theyTravelInAStoredSetup() throws {
        var reading = AppearanceThemeReadingSettings()
        reading.firstLineIndent = 0.5
        reading.textAlignment = ReaderBodyTextAlignment.start.rawValue
        let decoded = try JSONDecoder().decode(
            AppearanceThemeReadingSettings.self, from: JSONEncoder().encode(reading))
        #expect(decoded == reading)
    }

    /// A setup written before these settings says nothing about them, so wearing it
    /// leaves the reader's own values alone.
    @Test func anOlderSetupLeavesThemAlone() throws {
        let decoded = try JSONDecoder().decode(
            AppearanceThemeReadingSettings.self, from: Data(#"{"fontSize": 20}"#.utf8))
        #expect(decoded.firstLineIndent == nil)
        #expect(decoded.textAlignment == nil)
    }

    @Test func anEditIsRecordedAndASetupIsWorn() throws {
        let settings = GlobalSettings.shared
        let stores = ReadingSettingsStoresSnapshot()
        let indent = settings.readerFirstLineIndent
        let alignment = settings.readerTextAlignment
        defer {
            settings.readerFirstLineIndent = indent
            settings.readerTextAlignment = alignment
            stores.restore()
        }

        settings.readerFirstLineIndent = 1
        settings.readerTextAlignment = .start
        let snapshot = settings.currentReadingSettingsSnapshot()
        #expect(snapshot.firstLineIndent == 1)
        #expect(snapshot.textAlignment == "start")

        var worn = AppearanceThemeReadingSettings()
        // Out of the slider's range, as a hand-edited pack could carry it.
        worn.firstLineIndent = 40
        worn.textAlignment = ReaderBodyTextAlignment.justified.rawValue
        try settings.writeReadingSettings(worn, origin: .theme)
        #expect(settings.readerFirstLineIndent == ReaderFirstLineIndent.range.upperBound)
        #expect(settings.readerTextAlignment == .justified)

        // A value this build does not know is not worn.
        var unknown = AppearanceThemeReadingSettings()
        unknown.textAlignment = "sideways"
        try settings.writeReadingSettings(unknown, origin: .theme)
        #expect(settings.readerTextAlignment == .justified)
    }

    // MARK: - Layout

    @Test func aChangeOfEitherRelaysTheChapterOut() {
        let base = EPUBTestFixtures.renderSettings()
        var indented = base
        indented.firstLineIndentEm = 0
        var ragged = base
        ragged.bodyTextAlignment = .start
        #expect(indented != base)
        #expect(ragged != base)
    }

    @Test(arguments: [0.0, 1.0, 2.0])
    func aTXTParagraphIsIndentedByTheSetting(em: Double) async throws {
        var settings = EPUBTestFixtures.renderSettings(fontSize: 20)
        settings.firstLineIndentEm = em
        let lines = try await Self.txtBodyLineStarts(settings)
        try #require(lines.count >= 2, "the paragraph wraps")
        // Spelled out: inside `#expect`, `CGFloat == 20 * em` picked an overload that
        // compared unequal for equal values.
        let indent: CGFloat = lines[0] - lines[1]
        let expected = CGFloat(20 * em)
        #expect(abs(indent - expected) < 0.5, "first line at \(lines[0]), next at \(lines[1])")
        for start in lines.dropFirst() {
            #expect(abs(start - lines[1]) < 0.5, "a later line at \(start)")
        }
    }

    /// Every character advances its size plus 字距, so an indent of two characters is
    /// 2 × (20 + 3): the first line starts where the next line's third character does (FB-354).
    @Test func aTXTParagraphIndentCountsTheLetterSpacing() async throws {
        var settings = Self.settings(fontSize: 20, letterSpacing: 3)
        settings.firstLineIndentEm = 2
        let lines = try await Self.txtBodyLineStarts(settings)
        try #require(lines.count >= 2, "the paragraph wraps")
        let indent: CGFloat = lines[0] - lines[1]
        #expect(abs(indent - 46) < 0.5, "first line at \(lines[0]), next at \(lines[1])")
    }

    /// A book's paragraphs, by its own indent and, with 套用書本間距 off, by the reader's: the
    /// em still follows each paragraph's own size, and 字距 0 leaves the book as written.
    @Test(arguments: [(true, 3.0, 66.0), (false, 3.0, 66.0), (true, 0.0, 60.0), (false, 0.0, 60.0)])
    func anEPUBIndentCountsTheLetterSpacing(usesBookSpacing: Bool, letterSpacing: Double, expected: Double) async throws {
        var settings = Self.settings(fontSize: 20, letterSpacing: letterSpacing)
        settings.firstLineIndentEm = 2
        settings.usesBookSpacing = usesBookSpacing
        let paragraph = String(repeating: "書本自己寫了縮排的段落。", count: 6)
        let html = "<html><head></head><body><p>\(paragraph)</p></body></html>"
        let resource = MockBrowserLayoutResource(chapters: [
            .init(title: "c", href: "c.xhtml", html: html, css: ["p { font-size: 1.5em; text-indent: 2em }"]),
        ])
        let engine = BrowserLayoutPageEngine(resource: resource, settings: settings, mode: .browserAuto)
        defer { engine.cancelPendingWork() }
        await engine.start(renderSize: CGSize(width: 300, height: 400), bookId: UUID().uuidString)
        let layout = try #require(engine.testLayout(for: 0))
        let lines = Self.lineStarts(of: paragraph, in: layout.sourceText, pages: layout.pages)
        try #require(lines.count >= 2, "the paragraph wraps")
        let indent = Double(lines[0] - lines[1])
        #expect(abs(indent - expected) < 0.5, "first line at \(lines[0]), next at \(lines[1])")
    }

    private static func settings(fontSize: CGFloat, letterSpacing: CGFloat) -> ReaderRenderSettings {
        ReaderRenderSettings(
            theme: "test", textColor: .black, backgroundColor: .white, fontSize: fontSize,
            lineHeightMultiple: 1.5, lineSpacing: 0, paragraphSpacing: 8, letterSpacing: letterSpacing,
            marginH: 0, marginV: 0, footerHeight: 0, contentInsets: .zero, writingMode: .horizontal)
    }

    /// 對齊 reaches the engine as the default every paragraph without a `text-align` of its
    /// own takes, TXT's included (`BrowserLayoutConfigInputs`).
    @Test func aTXTParagraphIsRaggedWhenAskedTo() {
        var settings = EPUBTestFixtures.renderSettings()
        #expect(Self.configuration(settings).defaultTextAlignment == .justified)
        settings.bodyTextAlignment = .start
        #expect(Self.configuration(settings).defaultTextAlignment == .natural)
    }

    private static func configuration(_ settings: ReaderRenderSettings) -> BrowserLayoutConfig {
        BrowserLayoutConfigInputs(
            settings: settings, writingMode: .horizontal, fontScalePolicy: .readerAdjustable,
            contentWidth: 300, contentHeight: 400, textColor: .black, backgroundColor: .white,
            contentInsets: .zero, cjkTypographyStyle: .traditional, publicationFontResolver: nil
        ).makeConfiguration()
    }

    /// Each line's left edge in the TXT chapter's second paragraph, top to bottom, as the
    /// browser engine lays the chapter out (`TXTBrowserLayoutResourceAdapter`).
    private static func txtBodyLineStarts(_ settings: ReaderRenderSettings) async throws -> [CGFloat] {
        let paragraph = String(repeating: "這是第二段的文字。", count: 4)
        let raw = "第一章\n這是第一段的文字。\n\(paragraph)\n"
        let file = TXTMappedTextFile(data: Data(raw.utf8), encoding: .utf8)
        let indexes = [TXTMappedChapterIndex(index: 0, title: "第一章", byteRange: 0..<file.byteCount)]
        let adapter = TXTBrowserLayoutResourceAdapter(
            chapters: TXTBookChapters(mappedTextFile: file, chapterIndexes: indexes), rules: { [] })
        let engine = BrowserLayoutPageEngine(resource: adapter, settings: settings, mode: .browserAuto)
        adapter.settings = { [weak engine] in engine?.renderSettings }
        defer { engine.cancelPendingWork() }
        await engine.start(renderSize: CGSize(width: 300, height: 400), bookId: UUID().uuidString)
        _ = await engine.preloadChapter(at: 0)
        let layout = try #require(engine.testLayout(for: 0))
        try #require(layout.sourceText.contains(paragraph), "the paragraph is in the laid-out text")
        return lineStarts(of: paragraph, in: layout.sourceText, pages: layout.pages)
    }

    /// Each line's left edge in `paragraph`, top to bottom.
    private static func lineStarts(of paragraph: String, in sourceText: String, pages: [PageFragments]) -> [CGFloat] {
        let range = (sourceText as NSString).range(of: paragraph)
        var lines: [CGFloat: CGFloat] = [:]
        for fragment in BrowserLayoutTestSupport.allTextFragments(pages)
        where NSIntersectionRange(fragment.sourceRange, range).length > 0 {
            let top = fragment.documentRect.minY.rounded()
            lines[top] = min(lines[top] ?? .infinity, fragment.documentRect.minX)
        }
        return lines.sorted { $0.key < $1.key }.map(\.value)
    }
}
