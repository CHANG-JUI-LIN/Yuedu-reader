import CoreGraphics
import Foundation
import Testing
import UIKit
import YueduCoreText
@testable import yuedu_app

/// End-to-end coverage for 章節標題樣式 → 字體. Every one of these paths silently
/// ignored the picked title font before: the online HTML branch only typeset the
/// title when 高級 CSS was on, the EPUB `<h1>` branch never read the font at all
/// (on the browser engine: `ReaderChapterTitleEngineTests`), and `titleFont` handed a
/// Regular-only imported font to descriptor matching, which returned a *system* face
/// for the title's default bold weight.
@Suite("Chapter title font", .serialized)
@MainActor
struct ChapterTitleFontTests {

    // MARK: - Fixtures

    private static var ahemURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Ahem.ttf")
    }

    /// Manual mode (高級 CSS off) — the only mode whose UI exposes the font
    /// pickers — with an explicit title font and no number/name split, so the
    /// title is a single locatable run.
    private static func titleStyle(postScriptName: String) -> ChapterTitleStyle {
        var style = ChapterTitleStyle.default
        style.advancedCSSEnabled = false
        style.followsBodyFont = false
        style.splitEnabled = false
        style.nameFontPostScript = postScriptName
        style.numberFontPostScript = postScriptName
        // The picked face itself, as `ReaderChapterTitleEngineTests` sets it.
        style.weight = .regular
        return style
    }

    private static func renderSettings(style: ChapterTitleStyle) -> ReaderRenderSettings {
        ReaderRenderSettings(
            theme: "sepia",
            textColor: .black,
            backgroundColor: .white,
            fontSize: 18,
            lineHeightMultiple: 1.6,
            lineSpacing: 10,
            paragraphSpacing: 8,
            letterSpacing: 0,
            marginH: 24,
            marginV: 16,
            footerHeight: 24,
            contentInsets: .zero,
            chapterTitleStyle: style
        )
    }

    /// A system face with Han glyphs, so the title's own characters are set in it, not in a
    /// stand-in (as `ReaderChapterTitleEngineTests` picks).
    private static let pickedFont = "HiraMinProN-W3"
    private static let pickedFamily = "Hiragino Mincho ProN"

    /// `html` laid out by the browser engine as the reader lays out a chapter whose title it
    /// writes itself (an online or TXT chapter: `preparesChapterText`), under `settings`.
    private static func readerChapterLayout(
        html: String, css: [String] = [], settings: ReaderRenderSettings
    ) async throws -> BrowserChapterLayout {
        let resource = MockBrowserLayoutResource(chapters: [.init(title: "c", href: "c.xhtml", html: html, css: css)])
        resource.preparesChapterText = true
        let engine = BrowserLayoutPageEngine(resource: resource, settings: settings, mode: .browserAuto)
        await engine.start(renderSize: CGSize(width: 320, height: 640), bookId: "title-font")
        return try #require(engine.testLayout(for: 0))
    }

    /// The font of the first text fragment laid out from `text`.
    private static func font(of text: String, in layout: BrowserChapterLayout) throws -> UIFont {
        let range = (layout.sourceText as NSString).range(of: text)
        return try #require(BrowserLayoutTestSupport.allTextFragments(layout.pages)
            .first { NSIntersectionRange($0.sourceRange, range).length > 0 }, "\(text) in \(layout.sourceText)").font
    }

    // MARK: - Resolver

    @Test("bold title keeps a regular-only custom font instead of falling back to system")
    func boldTitleKeepsRegularOnlyCustomFont() throws {
        let imported = try UserFontStorageManager.shared.importFont(fileURL: Self.ahemURL)
        defer { UserFontStorageManager.shared.delete(imported) }

        // .bold is ChapterTitleStyle.default.weight, i.e. the case every user hits.
        let resolved = UserReaderFontResolver.titleFont(
            size: 28,
            weight: .bold,
            postScriptName: imported.postScriptName
        )

        #expect(resolved.familyName == imported.familyName)
        // Regular-only faces cannot supply the weight, so it must be synthesised
        // rather than swapped for another family.
        let synthetic = UserReaderFontResolver.syntheticBoldAttributes(
            for: resolved,
            isBoldRequested: true
        )
        // YueduCoreText fakes bold with a horizontal double draw (WebKit's), not a stroke.
        let offset = try #require(synthetic[BrowserTextAttributes.syntheticBoldOffset] as? NSNumber)
        #expect(offset.doubleValue > 0)
        #expect(synthetic[.strokeWidth] == nil)
    }

    @Test("a lighter title weight does not drag in the system face either")
    func lightTitleKeepsRegularOnlyCustomFont() throws {
        let imported = try UserFontStorageManager.shared.importFont(fileURL: Self.ahemURL)
        defer { UserFontStorageManager.shared.delete(imported) }

        let resolved = UserReaderFontResolver.titleFont(
            size: 28,
            weight: .light,
            postScriptName: imported.postScriptName
        )

        #expect(resolved.familyName == imported.familyName)
    }

    // MARK: - TXT

    @Test("TXT chapter title uses the picked title font")
    func txtChapterTitleUsesPickedFont() async throws {
        try #require(UIFont(name: Self.pickedFont, size: 12) != nil)
        let settings = Self.renderSettings(style: Self.titleStyle(postScriptName: Self.pickedFont))
        let title = try await TXTChapterHTML.title("第一章 初見", settings: settings)
        let html = TXTChapterHTML.html(titleHTML: title.html, paragraphs: TXTChapterHTML.paragraphs(of: "第一段。\n第二段。"))
        let layout = try await Self.readerChapterLayout(html: html, css: [TXTChapterHTML.stylesheet], settings: settings)

        #expect(try Self.font(of: "初見", in: layout).familyName == Self.pickedFamily)
        // The body must keep the reader font, not inherit the title override.
        #expect(try Self.font(of: "第一段", in: layout).familyName != Self.pickedFamily)
    }

    // MARK: - Online

    @Test("online HTML chapter title uses the picked title font without duplicating the source heading")
    func onlineHTMLChapterTitleUsesPickedFont() async throws {
        try #require(UIFont(name: Self.pickedFont, size: 12) != nil)
        let title = "第一章 初見"
        let settings = Self.renderSettings(style: Self.titleStyle(postScriptName: Self.pickedFont))
        let html = try OnlineChapterHTML.prepared(
            .html("<h1>\(title)</h1><p>正文段落。</p>"), title: title, conversion: settings.textConversion,
            rules: [], titleArt: ChapterTitleArt.resolve(settings)).html
        let layout = try await Self.readerChapterLayout(html: html, settings: settings)

        #expect(try Self.font(of: "初見", in: layout).familyName == Self.pickedFamily)
        // The source's own <h1> must have given way — otherwise the reader shows the
        // chapter title twice.
        #expect(layout.sourceText.components(separatedBy: title).count - 1 == 1, "\(layout.sourceText)")
    }

    @Test("online plain-text chapter title uses the picked title font")
    func onlinePlainTextChapterTitleUsesPickedFont() async throws {
        try #require(UIFont(name: Self.pickedFont, size: 12) != nil)
        let title = "第一章 初見"
        let settings = Self.renderSettings(style: Self.titleStyle(postScriptName: Self.pickedFont))
        let html = try OnlineChapterHTML.prepared(
            .plainText("正文段落。"), title: title, conversion: settings.textConversion,
            rules: [], titleArt: ChapterTitleArt.resolve(settings)).html
        let layout = try await Self.readerChapterLayout(html: html, settings: settings)

        #expect(try Self.font(of: "初見", in: layout).familyName == Self.pickedFamily)
    }
}
