@testable import YueduCoreText
import Testing
import UIKit
@testable import yuedu_app

/// 章節標題樣式 on the EPUB engine that cascades CSS: 顯示標題 always; size, spacing and a
/// title font the user picked only while 套用書本間距 is off (decided 2026-12-19).
@MainActor
struct ReaderChapterTitleEngineTests {
    private static let renderSize = CGSize(width: 300, height: 400)
    private static let insets = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
    /// A book that designs its own title.
    private static let html = "<html><head><style>h1 { font-size: 40px; margin: 0; }</style></head><body>"
        + "<h1>第一章　開端</h1><p>正文第一段。</p></body></html>"

    private func layout(_ configure: (inout ReaderRenderSettings) -> Void) async throws -> BrowserChapterLayout {
        var settings = ReaderRenderSettings(
            theme: "paper", textColor: .black, backgroundColor: .white,
            fontSize: 17, lineHeightMultiple: 1.4, lineSpacing: 0, paragraphSpacing: 0,
            letterSpacing: 0, marginH: 12, marginV: 12, footerHeight: 24,
            contentInsets: Self.insets
        )
        configure(&settings)
        let resource = MockBrowserLayoutResource(chapters: [
            .init(title: "c", href: "c.xhtml", html: Self.html, css: [])
        ])
        let store = CharOffsetStore(directoryURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("title-\(UUID().uuidString)"))
        let delegate = CoreTextPageEngine(
            attributedBuilder: MockAttributedStringBuilder(texts: ["c"]),
            renderSettings: settings, offsetStore: store
        )
        let engine = BrowserLayoutPageEngine(resource: resource, delegate: delegate, settings: settings, mode: .browserAuto)
        await engine.start(renderSize: Self.renderSize, bookId: "title")
        return try #require(engine.testLayout(for: 0))
    }

    private static func fragment(_ text: String, in layout: BrowserChapterLayout) throws -> TextFragment {
        let range = (layout.sourceText as NSString).range(of: text)
        return try #require(BrowserLayoutTestSupport.allTextFragments(layout.pages)
            .first { NSIntersectionRange($0.sourceRange, range).length > 0 })
    }

    @Test func theBooksTitleStandsWhileBookSpacingIsOn() async throws {
        let layout = try await layout { $0.chapterTitleStyle.size = 22 }
        #expect(abs(try Self.fragment("開端", in: layout).font.pointSize - 40) < 0.5)
    }

    @Test func offPutsTheReadersSizeAndSpacingOverTheBooks() async throws {
        func reader(top: CGFloat, bottom: CGFloat) async throws -> BrowserChapterLayout {
            try await layout {
                $0.usesBookSpacing = false
                $0.chapterTitleStyle.size = 22
                $0.chapterTitleStyle.topSpacing = top
                $0.chapterTitleStyle.bottomSpacing = bottom
            }
        }
        // 上距 is the title's margin, which collapses with the body's 8px UA margin as in
        // WebKit; both settings here are past it.
        let tight = try await reader(top: 30, bottom: 0)
        let spaced = try await reader(top: 60, bottom: 50)
        #expect(abs(try Self.fragment("開端", in: tight).documentRect.minY - 30) < 0.5)
        let title = try Self.fragment("開端", in: spaced)
        #expect(abs(title.font.pointSize - 22) < 0.5)
        let titleShift = title.baselineY - (try Self.fragment("開端", in: tight).baselineY)
        let bodyShift = try Self.fragment("正文", in: spaced).baselineY - (try Self.fragment("正文", in: tight).baselineY)
        #expect(abs(titleShift - 30) < 0.5, "上距 moved the title \(titleShift)")
        #expect(abs(bodyShift - titleShift - 50) < 0.5, "下距 moved the body \(bodyShift - titleShift) more")
    }

    @Test func hidingTheTitleTakesItOutWhateverBookSpacingSays() async throws {
        for usesBookSpacing in [true, false] {
            let layout = try await layout {
                $0.usesBookSpacing = usesBookSpacing
                $0.chapterTitleStyle.visible = false
            }
            #expect(!layout.sourceText.contains("開端"))
            #expect(layout.sourceText.contains("正文第一段"))
        }
    }

    @Test func aPickedTitleFontSetsTheTitleAndNothingElse() async throws {
        let picked = "HiraMinProN-W3"
        try #require(UIFont(name: picked, size: 12) != nil)
        func titled(usesBookSpacing: Bool) async throws -> BrowserChapterLayout {
            try await layout {
                $0.usesBookSpacing = usesBookSpacing
                $0.chapterTitleStyle.followsBodyFont = false
                $0.chapterTitleStyle.nameFontPostScript = picked
                $0.chapterTitleStyle.weight = .regular
            }
        }
        let family = "Hiragino Mincho ProN"
        let off = try await titled(usesBookSpacing: false)
        #expect(try Self.fragment("開端", in: off).font.familyName == family)
        #expect(try Self.fragment("正文", in: off).font.familyName != family)
        let on = try await titled(usesBookSpacing: true)
        #expect(try Self.fragment("開端", in: on).font.familyName != family)
    }

    @Test func theSheetSaysOnlyWhatTheSettingsAsk() {
        var settings = EPUBTestFixtures.renderSettings()
        #expect(ReaderChapterTitleStyleSheet.css(for: settings) == nil)
        settings.chapterTitleStyle.visible = false
        #expect(ReaderChapterTitleStyleSheet.css(for: settings) == "h1 { display: none !important; }")
        settings.chapterTitleStyle.visible = true
        settings.usesBookSpacing = false
        let css = try! #require(ReaderChapterTitleStyleSheet.css(for: settings))
        #expect(css.contains("font-size: 28.000px !important"))
        #expect(!css.contains("font-family"))
        // One sheet after the book's carries both of the reader's rules.
        let input = CSSFrontendInput.currentCompatibility(html: "<h1>x</h1>", cssTexts: ["h1 { font-size: 2em }"])
        let styled = ReaderStyleSheet.applying(to: input, settings: settings)
        #expect(styled.stylesheets.count == input.stylesheets.count + 1)
        #expect(styled.productionStylesheetTexts.last?.contains("line-height") == true)
        #expect(styled.productionStylesheetTexts.last?.contains(css) == true)
    }
}
