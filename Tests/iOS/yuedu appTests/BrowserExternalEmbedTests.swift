import Testing
import UIKit
import YueduCoreText
@testable import yuedu_app

/// Formulas and vector pictures the reader draws for the browser engine
/// (`BrowserExternalEmbedPreparer`): MathML to LaTeX from the engine's markup, each key
/// drawn once, nothing stored once cancelled, and a formula in the theme's colour
/// redrawn when the theme changes.
@Suite(.serialized)
@MainActor
struct BrowserExternalEmbedTests {
    private let size = CGSize(width: 240, height: 500)

    private static func request(_ markup: String, kind: BrowserExternalEmbedKind = .mathML, key: String,
                                block: Bool = false, alt: String? = nil) -> BrowserExternalRenderRequest {
        BrowserExternalRenderRequest(
            sourceKey: BrowserExternalRenderRequest.sourcePrefix + key, kind: kind, markup: markup, fontSize: 17,
            textColor: .init(red: 0, green: 0, blue: 0, alpha: 1), usesThemeTextColor: true, isBlock: block,
            altText: alt, width: nil, height: nil)
    }

    @Test func mathMarkupBecomesLatex() async throws {
        let plain = try #require(await BrowserMathMarkup.latex(
            from: "<math><msup><mi>x</mi><mn>2</mn></msup><mo>+</mo><mn>1</mn></math>"))
        #expect(plain.contains("x^{2}") || plain.contains("x^2"), "\(plain)")
        // The HTML parser keeps a prefix in the name; the script is given local names.
        let prefixed = await BrowserMathMarkup.latex(from:
            "<m:math xmlns:m=\"http://www.w3.org/1998/Math/MathML\"><m:msup><m:mi>x</m:mi><m:mn>2</m:mn></m:msup>"
            + "<m:mo>+</m:mo><m:mn>1</m:mn></m:math>")
        #expect(prefixed == plain)
        // A formula that is one table of two columns is an aligned environment.
        let table = try #require(await BrowserMathMarkup.latex(from:
            "<math><mtable><mtr><mtd><mi>y</mi></mtd><mtd><mo>=</mo><mn>1</mn></mtd></mtr>"
            + "<mtr><mtd><mi>z</mi></mtd><mtd><mo>=</mo><mn>2</mn></mtd></mtr></mtable></math>"))
        #expect(table.hasPrefix("\\begin{aligned}"), "\(table)")
        #expect(await BrowserMathMarkup.latex(from: "<p>no formula</p>") == nil)
    }

    @Test func svgTakesItsTextColour() {
        let black = BrowserExternalRenderRequest.Color(red: 0.2, green: 0.4, blue: 0.6, alpha: 1)
        #expect(BrowserExternalEmbedPreparer.coloured("<svg viewbox=\"0 0 1 1\"><rect/></svg>", with: black)
            == "<svg style=\"color:rgba(51,102,153,1.0);\" viewbox=\"0 0 1 1\"><rect/></svg>")
        // An author's colour comes later in the same attribute, so it wins.
        #expect(BrowserExternalEmbedPreparer.coloured("<svg style=\"color: red\"><rect style=\"x\"/></svg>", with: black)
            == "<svg style=\"color:rgba(51,102,153,1.0);color: red\"><rect style=\"x\"/></svg>")
    }

    @Test func eachKeyIsDrawnOnceAndCarriesItsAlternative() async throws {
        let store = BrowserLayoutImageStore()
        let formula = Self.request("<math><mi>x</mi></math>", key: "a", alt: "x")
        let block = Self.request("<math><mi>y</mi></math>", key: "b", block: true)
        let drawn = await BrowserExternalEmbedPreparer.prepare([formula, block, formula], renderWidth: 200,
                                                               displayScale: 2, into: store)
        #expect(drawn == 2)
        let image = try #require(store.image(for: formula.sourceKey))
        #expect(image.accessibilityLabel == "x")
        #expect((image.baselineOffsetFromBottom ?? 0) > 0)
        #expect(store.image(for: block.sourceKey) != nil)
        // Already in the store: nothing to draw.
        #expect(await BrowserExternalEmbedPreparer.prepare([formula], renderWidth: 200, displayScale: 2,
                                                           into: store) == 0)
    }

    /// MathML the converter gets no LaTeX from is drawn as its alternative text, as the legacy
    /// engine draws it, and says why in the log.
    @Test func brokenFormulaIsDrawnAsItsTextAndLogged() async throws {
        let store = BrowserLayoutImageStore()
        let key = "broken-\(UUID().uuidString)"
        let formula = Self.request("<math></math>", key: key, alt: "x squared")
        let before = Set(DiagnosticLog.shared.snapshot().map(\.id))
        #expect(await BrowserExternalEmbedPreparer.prepare([formula], renderWidth: 200, displayScale: 2,
                                                           into: store) == 1)
        let image = try #require(store.image(for: formula.sourceKey))
        #expect(image.accessibilityLabel == "x squared")
        #expect(image.size.width > 0)
        let line = DiagnosticLog.shared.snapshot().first {
            !before.contains($0.id) && $0.message.contains("[MathEmbed]") && $0.message.contains(key)
        }
        #expect(line != nil)
    }

    @Test func nothingIsStoredOnceCancelled() async {
        let store = BrowserLayoutImageStore()
        let formula = Self.request("<math><mi>x</mi></math>", key: "cancelled")
        let task = Task { @MainActor in
            await BrowserExternalEmbedPreparer.prepare([formula], renderWidth: 200, displayScale: 2, into: store)
        }
        task.cancel()
        #expect(await task.value == 0)
        #expect(store.image(for: formula.sourceKey) == nil)
    }

    /// A paged chapter laid out with a formula in the theme's colour lays out again when the
    /// theme changes, so its picture is redrawn in the new colour, and VoiceOver reads its
    /// alternative text.
    @Test func themeChangeRedrawsAFormula() async throws {
        var settings = ReaderRenderSettings(
            theme: "paper", textColor: .black, backgroundColor: .white,
            fontSize: 40, lineHeightMultiple: 1.4, lineSpacing: 0,
            paragraphSpacing: 0, letterSpacing: 0, marginH: 0, marginV: 0,
            footerHeight: 0, contentInsets: .zero
        )
        settings.displayScale = 2
        let html = "<math display=\"block\" alttext=\"x squared\"><msup><mi>x</mi><mn>2</mn></msup></math>"
        let resource = MockBrowserLayoutResource(chapters: [.init(
            title: "Test", href: "chapter0.xhtml", html: html, css: ["body { margin: 0 }"]
        )])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let delegate = CoreTextPageEngine(
            attributedBuilder: MockAttributedStringBuilder(texts: ["x"]),
            renderSettings: settings, offsetStore: CharOffsetStore(directoryURL: folder)
        )
        let engine = BrowserLayoutPageEngine(resource: resource, delegate: delegate, settings: settings, mode: .browserAuto)
        await engine.start(renderSize: size, bookId: "browser-embed-theme")
        #expect(engine.choice(for: 0)?.isBrowser == true)
        #expect(engine.spokenText(forPage: 0).contains("x squared"))
        let light = try #require(engine.renderSnapshot(forPage: 0))
        #expect(try Self.count(light) { $0 < 80 } > 50, "a dark formula on the light page")

        settings.textColor = .white
        settings.backgroundColor = .black
        engine.updateRenderSettings(settings)
        engine.applyThemeChange(textColor: .white, backgroundColor: .black)
        await engine.refreshAppearanceRelayoutIfNeeded()
        let dark = try #require(engine.renderSnapshot(forPage: 0))
        #expect(try Self.count(dark) { $0 > 175 } > 50, "a light formula on the dark page")
        #expect(engine.choice(for: 0)?.isBrowser == true)
    }

    /// Scrolling lays the chapter out apart from its pages; it draws the same picture under
    /// the same key, reads the same alternative and keeps the same text.
    @Test func scrollDrawsTheSamePictureAsPages() async throws {
        let settings = EPUBTestFixtures.renderSettings()
        let html = "<p>Area <math alttext=\"pi r squared\"><mi>π</mi><msup><mi>r</mi><mn>2</mn></msup></math>.</p>"
        let resource = MockBrowserLayoutResource(chapters: [.init(
            title: "Test", href: "chapter0.xhtml", html: html, css: ["body { margin: 0 }"]
        )])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let delegate = CoreTextPageEngine(
            attributedBuilder: MockAttributedStringBuilder(texts: ["Area"]),
            renderSettings: settings, offsetStore: CharOffsetStore(directoryURL: folder)
        )
        let engine = BrowserLayoutPageEngine(resource: resource, delegate: delegate, settings: settings, mode: .browserAuto)
        defer { engine.cancelPendingWork() }
        await engine.start(renderSize: size, bookId: "browser-embed-scroll")
        #expect(engine.choice(for: 0)?.isBrowser == true)
        let pagedText = try #require(engine.chapterText(forSpine: 0))
        #expect(engine.spokenText(forPage: 0).contains("pi r squared"))

        let chapter = try #require(try await engine.makeScrollChapter(at: 0, settings: settings, contentSize: size))
        #expect(chapter.document.sourceText == pagedText)
        let alternatives = chapter.document.displayList.pictureAlternatives
        #expect(alternatives.count == 1)
        #expect(alternatives.values.first == "pi r squared")
    }

    /// Pixels whose grey level (the mean of red, green and blue) passes `test`.
    private static func count(_ image: UIImage, where test: (Int) -> Bool) throws -> Int {
        let cgImage = try #require(image.cgImage)
        let width = cgImage.width
        let height = cgImage.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        try bytes.withUnsafeMutableBytes { pointer in
            let context = try #require(CGContext(
                data: pointer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return stride(from: 0, to: bytes.count, by: 4).filter {
            test((Int(bytes[$0]) + Int(bytes[$0 + 1]) + Int(bytes[$0 + 2])) / 3)
        }.count
    }
}
