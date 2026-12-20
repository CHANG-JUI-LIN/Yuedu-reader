@testable import YueduCoreText
import Testing
import UIKit
import YueduCoreTextTypography
@testable import yuedu_app

/// 對話氣泡 on the EPUB engine that cascades CSS: speech is split out of its paragraph into
/// bubbles (`ReaderDialogueBubbleSegmenter`) and painted by the reader's drawer, the chapter's
/// text left as written.
@MainActor
struct ReaderDialogueBubbleEngineTests {
    private static let renderSize = CGSize(width: 300, height: 400)
    private static let insets = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
    private static let html = "<html><body><h1>「第一章」</h1>"
        + "<p>「你好。」張三道。「好久不見，最近怎麼樣？」李四道。</p><p>旁白一段。</p></body></html>"

    private func layout(_ style: ReaderDialogueBubbleStyle, html: String = Self.html) async throws
        -> BrowserChapterLayout {
        var settings = ReaderRenderSettings(
            theme: "paper", textColor: .black, backgroundColor: .white,
            fontSize: 17, lineHeightMultiple: 1.4, lineSpacing: 0, paragraphSpacing: 0,
            letterSpacing: 0, marginH: 12, marginV: 12, footerHeight: 24,
            contentInsets: Self.insets
        )
        settings.dialogueBubbleStyle = style
        let resource = MockBrowserLayoutResource(chapters: [.init(title: "c", href: "c.xhtml", html: html, css: [])])
        let store = CharOffsetStore(directoryURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("bubble-\(UUID().uuidString)"))
        let delegate = CoreTextPageEngine(
            attributedBuilder: MockAttributedStringBuilder(texts: ["c"]),
            renderSettings: settings, offsetStore: store
        )
        let engine = BrowserLayoutPageEngine(resource: resource, delegate: delegate, settings: settings, mode: .browserAuto)
        await engine.start(renderSize: Self.renderSize, bookId: "bubble")
        return try #require(engine.testLayout(for: 0))
    }

    private static func list(_ layout: BrowserChapterLayout) -> DisplayList {
        layout.displayList(forPage: 0, themeTextColor: .black, oldThemeColor: .black)
    }

    private static func bubbles(_ layout: BrowserChapterLayout) -> [(fill: DisplayFillItem, paint: ReaderDialogueBubblePaint)] {
        list(layout).items.compactMap { item in
            guard case .fill(let fill) = item,
                  let paint = fill.hostDecoration?.value as? ReaderDialogueBubblePaint else { return nil }
            return (fill, paint)
        }
    }

    @Test func speechBecomesBubblesAndTheTextStaysAsWritten() async throws {
        let off = try await layout(ReaderDialogueBubbleStyle())
        let on = try await layout(ReaderDialogueBubbleStyle(isEnabled: true))
        #expect(Self.bubbles(off).isEmpty)
        #expect(on.sourceText == off.sourceText)
        let bubbles = Self.bubbles(on)
        // The heading's quoted title is never speech.
        #expect(bubbles.map(\.paint.side) == [.right, .left],
                "\(bubbles.map { ($0.paint.side, $0.fill.rect.rawValue, $0.fill.fragmentPosition) })")
        let right = try #require(bubbles.first).fill.rect.rawValue
        let left = try #require(bubbles.last).fill.rect.rawValue
        // The paragraph's width: the page's less the body's 8px margins, as in WebKit.
        let paragraph = Self.renderSize.width - Self.insets.left - Self.insets.right - 16
        let start = Self.insets.left + 8
        let inset = paragraph * 0.03
        #expect(abs(right.maxX - (start + paragraph - inset)) < 0.5, "\(right)")
        #expect(abs(left.minX - (start + inset)) < 0.5, "\(left)")
        #expect(right.width < paragraph * 0.7)
        #expect(left.minY > right.maxY)
    }

    @Test func speechInStraightQuotesBecomesBubbles() async throws {
        let html = "<html><body><p>\"Hello.\" said Ann. \"Long time no see, how are you?\" said Bob.</p></body></html>"
        let on = try await layout(ReaderDialogueBubbleStyle(isEnabled: true), html: html)
        #expect(Self.bubbles(on).map(\.paint.side) == [.right, .left])
        // The book's own quotes stay in its text.
        #expect((on.sourceText as NSString).range(of: "\"Hello.\"").location != NSNotFound)
    }

    @Test func speechWithRubyOrAPictureBecomesBubbles() async throws {
        let html = "<html><body><p>「<ruby>漢字<rt>かんじ</rt></ruby>好。」張三道。「看<img src=\"a.png\"/>這。」李四道。</p></body></html>"
        let off = try await layout(ReaderDialogueBubbleStyle(), html: html)
        let on = try await layout(ReaderDialogueBubbleStyle(isEnabled: true), html: html)
        #expect(on.sourceText == off.sourceText)
        let bubbles = Self.bubbles(on)
        #expect(bubbles.map(\.paint.side) == [.right, .left])
        // The reading stays over its base, inside the first bubble.
        let reading = try #require(BrowserLayoutTestSupport.allTextFragments(on.pages).first {
            if case .linear = $0.sourceMapping { return false }
            return true
        })
        let right = try #require(bubbles.first).fill.rect.rawValue
        #expect(right.insetBy(dx: -0.5, dy: -0.5).contains(reading.rect.rawValue), "\(reading.rect.rawValue) \(right)")
    }

    @Test func quoteMarksAreHiddenNotRemoved() async throws {
        let layout = try await layout(ReaderDialogueBubbleStyle(isEnabled: true))
        let text = layout.sourceText as NSString
        let open = text.range(of: "「你好")
        let list = Self.list(layout)
        let quote = try #require(list.selectionRects(for: NSRange(location: open.location, length: 1)).first)
        let hello = try #require(list.selectionRects(for: NSRange(location: open.location + 1, length: 1)).first)
        #expect(quote.width <= 1)
        #expect(abs(hello.minX - quote.minX) < 1)
        var keeping = ReaderDialogueBubbleStyle(isEnabled: true)
        keeping.removesQuotes = false
        let kept = try await Self.list(self.layout(keeping))
            .selectionRects(for: NSRange(location: open.location, length: 1)).first
        #expect((kept?.width ?? 0) > 5)
    }

    @Test func theReadersDrawerPaintsTheBubble() async throws {
        let layout = try await layout(ReaderDialogueBubbleStyle(isEnabled: true))
        let (fill, paint) = try #require(Self.bubbles(layout).first)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: Self.renderSize, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: Self.renderSize))
            ReaderDisplayListDrawer.draw(Self.list(layout), in: context.cgContext)
        }
        // The bubble's far edge, inside its padding: the right bubble's left side, mid-height
        // below the name.
        let skinTop = fill.rect.rawValue.minY + paint.metrics.nameHeight
        let point = CGPoint(x: fill.rect.rawValue.minX + 3,
                            y: (skinTop + fill.rect.rawValue.maxY) / 2)
        let pixel = try #require(Self.pixel(of: image, at: point))
        #expect(pixel == 0x95EC69, "bubble pixel \(String(format: "%06X", pixel))")
        // Above the bubble, in the name's row beside the name, the page shows.
        #expect(Self.pixel(of: image, at: CGPoint(x: fill.rect.rawValue.minX + 1, y: fill.rect.rawValue.minY + 1))
            == 0xFFFFFF)
    }

    @Test func aBreakInsideAParagraphEndsItsBubble() async throws {
        let html = "<html><body><p>「第一句。」<br/>「第二句。」<br/>旁白。</p></body></html>"
        let layout = try await layout(ReaderDialogueBubbleStyle(isEnabled: true), html: html)
        let bubbles = Self.bubbles(layout)
        #expect(bubbles.count == 2)
        let text = layout.sourceText as NSString
        let narration = try #require(BrowserLayoutTestSupport.allTextFragments(layout.pages)
            .first { NSIntersectionRange($0.sourceRange, text.range(of: "旁白")).length > 0 })
        // The break that ends the second bubble starts no empty line inside it.
        let second = try #require(bubbles.last).fill.rect.rawValue
        let line = narration.documentRect.height
        #expect(second.height < line * 2 + 2 * 0.36 * 17 + 1)
        #expect(narration.documentRect.minY >= second.maxY - 0.5)
    }

    @Test func aBubblesOwnFontSizeAndColourReachItsText() async throws {
        var style = ReaderDialogueBubbleStyle(isEnabled: true)
        style.right.fontPostScriptName = "PingFangTC-Semibold"
        style.right.fontSizeMultiplier = 1.2
        style.right.textHex = 0xC00000
        let layout = try await layout(style)
        let text = layout.sourceText as NSString
        let hello = try #require(BrowserLayoutTestSupport.allTextFragments(layout.pages)
            .first { NSIntersectionRange($0.sourceRange, text.range(of: "你好")).length > 0 })
        #expect(hello.font.fontName == "PingFangTC-Semibold")
        #expect(abs(hello.font.pointSize - 17 * 1.2) < 0.01)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        hello.color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        #expect(abs(red - 0xC0 / 255.0) < 0.01 && green < 0.01 && blue < 0.01)
        // The other side keeps the body's font.
        let other = try #require(BrowserLayoutTestSupport.allTextFragments(layout.pages)
            .first { NSIntersectionRange($0.sourceRange, text.range(of: "好久")).length > 0 })
        #expect(abs(other.font.pointSize - 17) < 0.01)
    }

    @Test func scrollModeDrawsTheBubblesThroughTheFragmentHost() async throws {
        var settings = ReaderRenderSettings(
            theme: "paper", textColor: .black, backgroundColor: .white,
            fontSize: 17, lineHeightMultiple: 1.4, lineSpacing: 0, paragraphSpacing: 0,
            letterSpacing: 0, marginH: 12, marginV: 12, footerHeight: 24, contentInsets: .zero
        )
        settings.dialogueBubbleStyle = ReaderDialogueBubbleStyle(isEnabled: true)
        let width: CGFloat = 320
        let inputs = BrowserLayoutConfigInputs(
            settings: settings, writingMode: .horizontal, fontScalePolicy: .readerAdjustable,
            contentWidth: width, contentHeight: 600, textColor: .black, backgroundColor: .white,
            contentInsets: .zero, cjkTypographyStyle: .traditional, publicationFontResolver: nil)
        let document = try HTMLLayoutDocument(
            input: .currentCompatibility(html: Self.html, cssTexts: []),
            configuration: inputs.makeConfiguration(), imageLoader: { _ in nil }
        ).prepareContinuous().makeDocument()
        let fills = document.displayList.items.compactMap { item -> DisplayFillItem? in
            guard case .fill(let fill) = item, fill.hostDecoration?.value is ReaderDialogueBubblePaint else { return nil }
            return fill
        }
        #expect(fills.count == 2)
        let size = CGSize(width: width, height: 300)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let reference = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            ReaderDisplayListDrawer.draw(document.items(in: CGRect(origin: .zero, size: size)), in: context.cgContext)
        }
        let host = ReaderViewportFragmentHost(frame: CGRect(origin: .zero, size: size))
        host.update([.init(chapter: BrowserScrollChapter(spineIndex: 0, document: document, backgroundColor: .white,
                                                         usesReaderBackground: false),
                           origin: .zero, width: width)],
                    viewport: host.bounds, scale: 1)
        await host.waitForRasterIdle()
        let hosted = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            host.layer.render(in: context.cgContext)
        }
        let first = try #require(fills.first).rect.rawValue
        let paint = try #require(fills.first?.hostDecoration?.value as? ReaderDialogueBubblePaint)
        let point = CGPoint(x: first.minX + 3, y: (first.minY + paint.metrics.nameHeight + first.maxY) / 2)
        #expect(Self.pixel(of: reference, at: point) == 0x95EC69)
        #expect(Self.pixel(of: hosted, at: point) == 0x95EC69)
        // The paragraph's second bubble is a fragment of its own, not taken for the first.
        let second = try #require(fills.last).rect.rawValue
        let secondPaint = try #require(fills.last?.hostDecoration?.value as? ReaderDialogueBubblePaint)
        let secondPoint = CGPoint(x: second.maxX - 3,
                                  y: (second.minY + secondPaint.metrics.nameHeight + second.maxY) / 2)
        #expect(Self.pixel(of: hosted, at: secondPoint) == 0xF1F2F4)
        // Each bubble painted once: a second pass of the border would darken its edge.
        let edge = CGPoint(x: first.minX + 0.5, y: point.y)
        #expect(Self.pixel(of: hosted, at: edge) == Self.pixel(of: reference, at: edge))
    }

    private static func pixel(of image: UIImage, at point: CGPoint) -> UInt32? {
        guard let cgImage = image.cgImage,
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(cgImage, in: CGRect(x: -point.x.rounded(.down),
                                         y: point.y.rounded(.down) - CGFloat(cgImage.height) + 1,
                                         width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)))
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        return UInt32(data[0]) << 16 | UInt32(data[1]) << 8 | UInt32(data[2])
    }
}
