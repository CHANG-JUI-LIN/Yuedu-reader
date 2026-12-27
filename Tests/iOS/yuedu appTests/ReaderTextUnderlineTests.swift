import Testing
import UIKit
@testable import YueduCoreText
@testable import yuedu_app

/// 閱讀設定 › 文字底線 on the browser engine (回饋中心 #382): drawn on a page, in scroll mode's
/// fragment bitmaps, and nowhere when it is off.
@Suite("Reader text underline", .serialized)
@MainActor
struct ReaderTextUnderlineTests {
    private static let size = CGSize(width: 320, height: 300)
    private static let css = "body { margin: 0; font-size: 20px; line-height: 2; } p { margin: 0 20px; }"

    /// Runs `body` with a red 文字底線 of `style`, and puts the reader's own settings back.
    private func withUnderline(
        _ enabled: Bool = true, style: ReaderTextUnderlineStyle = .solid, offset: Double = 4,
        _ body: () async throws -> Void
    ) async rethrows {
        let settings = GlobalSettings.shared
        let old = (settings.readerTextUnderlineDecorationEnabled, settings.readerTextUnderlineDecorationColorHex,
                   settings.readerTextUnderlineStyle, settings.readerTextUnderlineThickness,
                   settings.readerTextUnderlineOffset)
        defer {
            settings.readerTextUnderlineDecorationEnabled = old.0
            settings.readerTextUnderlineDecorationColorHex = old.1
            settings.readerTextUnderlineStyle = old.2
            settings.readerTextUnderlineThickness = old.3
            settings.readerTextUnderlineOffset = old.4
        }
        settings.readerTextUnderlineDecorationEnabled = enabled
        settings.readerTextUnderlineDecorationColorHex = 0xFF0000
        settings.readerTextUnderlineStyle = style
        settings.readerTextUnderlineThickness = 1
        settings.readerTextUnderlineOffset = offset
        try await body()
    }

    /// Pictures named in `html` are loaded as a grey square, as a 段評 bubble is an inline picture.
    private func scrollDocument(_ html: String, writingMode: ReaderWritingMode = .horizontal) throws -> BrowserScrollDocument {
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 16)).image {
            UIColor.gray.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 40, height: 16))
        }
        let pipeline = try BrowserLayoutDocument(
            html: html, cssTexts: [Self.css], config: BrowserLayoutConfig(writingMode: writingMode),
            imageLoader: { _ in picture }
        ).makeLayout(containerSize: Self.size)
        return BrowserScrollDocument.make(pipeline: pipeline, contentWidth: Self.size.width,
                                          contentInsets: .zero, writingMode: writingMode)
    }

    private var format: UIGraphicsImageRendererFormat {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.preferredRange = .standard
        return format
    }

    /// The document drawn whole, as a page is.
    private func page(_ document: BrowserScrollDocument) -> UIImage {
        UIGraphicsImageRenderer(size: Self.size, format: format).image { r in
            UIColor.white.setFill()
            r.fill(CGRect(origin: .zero, size: Self.size))
            ReaderDisplayListDrawer.draw(document.displayList, in: r.cgContext)
        }
    }

    private func composed(_ host: ReaderViewportFragmentHost) -> UIImage {
        UIGraphicsImageRenderer(size: Self.size, format: format).image { r in
            UIColor.white.setFill()
            r.fill(CGRect(origin: .zero, size: Self.size))
            host.layer.render(in: r.cgContext)
        }
    }

    private func show(_ chapter: BrowserScrollChapter, in host: ReaderViewportFragmentHost) async {
        host.update([.init(chapter: chapter, origin: .zero, width: Self.size.width)],
                    viewport: CGRect(origin: .zero, size: Self.size), scale: 2)
        await host.waitForRasterIdle()
    }

    private func chapter(_ document: BrowserScrollDocument) -> BrowserScrollChapter {
        BrowserScrollChapter(spineIndex: 0, document: document, backgroundColor: .white, usesReaderBackground: false)
    }

    /// One underline: the pixel rows it covers, and its runs of red along its reddest row.
    private struct Line: Equatable {
        var rows: ClosedRange<Int>
        var runs: [ClosedRange<Int>]
    }

    private func isRed(_ data: UnsafePointer<UInt8>) -> Bool {
        Int(data[0]) > Int(data[1]) + 60 && Int(data[0]) > Int(data[2]) + 60
    }

    private func underlines(_ image: UIImage) throws -> [Line] {
        let image = try #require(image.cgImage)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var lines: [Line] = []
        for y in 0..<image.height {
            var runs: [ClosedRange<Int>] = []
            for x in 0..<image.width where isRed(data + (y * image.width + x) * 4) {
                if let last = runs.last, last.upperBound == x - 1 {
                    runs[runs.count - 1] = last.lowerBound...x
                } else {
                    runs.append(x...x)
                }
            }
            guard !runs.isEmpty else { continue }
            if let last = lines.last, last.rows.upperBound == y - 1 {
                let covered = { (runs: [ClosedRange<Int>]) in runs.reduce(0) { $0 + $1.count } }
                lines[lines.count - 1] = Line(rows: last.rows.lowerBound...y,
                                              runs: covered(runs) > covered(last.runs) ? runs : last.runs)
            } else {
                lines.append(Line(rows: y...y, runs: runs))
            }
        }
        return lines
    }

    // MARK: - A page

    @Test func onDrawsALineBelowEachLineOfTextAndOffDrawsNone() async throws {
        let document = try scrollDocument("<body><p>第一行文字</p><p>　　</p><p>第二行文字　</p></body>")
        let texts = document.displayList.items.compactMap { item -> DisplayTextItem? in
            guard case .text(let text) = item, !text.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return text
        }
        #expect(texts.count == 2)
        try await withUnderline {
            let lines = try underlines(page(document))
            // The blank paragraph gets none.
            #expect(lines.count == 2)
            for (line, text) in zip(lines, texts) {
                #expect(abs(CGFloat(line.rows.lowerBound) / 2 - (text.baselineY + 4)) <= 1, "4 pt under the baseline")
                #expect(line.runs.count == 1)
                // Both lines are five characters wide; the space ending the second has no line.
                #expect(abs(CGFloat(line.runs.first?.count ?? 0) / 2 - texts[0].rect.width) <= 1.5)
            }
        }
        try await withUnderline(false) {
            let lines = try underlines(page(document))
            #expect(lines.isEmpty)
        }
    }

    /// A line of several boxes has one line under it, a picture in it and at its end included,
    /// whether it is painted whole or in the separate bitmaps scroll mode paints it in.
    @Test(arguments: [
        "<p>前文<a href='#a'>連結</a>後文</p>",
        "<p>前文<ruby>志<rt>こころざし</rt></ruby>後文</p>",
        "<p>前文<img src='bubble'>後文</p>",
        "<p>前文後文<img src='bubble'></p>",
        "<p>前<em>文</em><ruby>志<rt>こころざし</rt></ruby><a href='#a'>連結</a><img src='bubble'></p>",
    ])
    func aLineOfSeveralBoxesGetsOneContinuousLine(html: String) async throws {
        let document = try scrollDocument("<body>\(html)<p>次</p></body>")
        let first = document.displayList.items.reduce(CGRect.null) { rect, item in
            switch item {
            case .text(let text) where text.baselineY < 45: rect.union(text.rect.rawValue)
            case .image(let image): rect.union(image.rect.rawValue)
            default: rect
            }
        }
        try await withUnderline {
            let host = ReaderViewportFragmentHost()
            await show(chapter(document), in: host)
            let whole = try underlines(page(document)), pieces = try underlines(composed(host))
            #expect(pieces == whole, "scroll mode paints the line a page paints")
            #expect(whole.count == 2)
            let line = try #require(whole.first)
            #expect(line.runs.count == 1, "one unbroken line: \(line.runs)")
            let run = try #require(line.runs.first)
            #expect(abs(CGFloat(run.lowerBound) / 2 - 20) <= 1.5)
            #expect(CGFloat(run.upperBound) / 2 <= first.maxX + 1.5)
            #expect(CGFloat(run.upperBound) / 2 >= first.maxX - 12, "a reading may reach past its base")
        }
    }

    /// The dashes are those of one line: they do not start over at each box, or at each bitmap.
    @Test(arguments: [ReaderTextUnderlineStyle.dashed, .dotted])
    func patternRunsThroughTheLine(style: ReaderTextUnderlineStyle) async throws {
        let plain = try scrollDocument("<body><p>前文連結後文</p><p>次</p></body>")
        let mixed = try scrollDocument("<body><p>前文<a href='#a'>連結</a>後文</p><p>次</p></body>")
        try await withUnderline(style: style) {
            let expected = try underlines(page(plain))
            let first = try #require(expected.first)
            #expect(first.runs.count > 10)
            let drawn = try underlines(page(mixed))
            #expect(drawn == expected)
            let host = ReaderViewportFragmentHost()
            await show(chapter(mixed), in: host)
            let pieces = try underlines(composed(host))
            #expect(pieces == expected)
        }
    }

    /// Vertical writing has none, as before the browser engine.
    @Test func verticalWritingHasNone() async throws {
        let document = try scrollDocument("<body><p>直排的文字12</p></body>", writingMode: .verticalRTL)
        try await withUnderline {
            let lines = try underlines(page(document))
            #expect(lines.isEmpty)
        }
    }

    // MARK: - Scroll mode's bitmaps

    @Test func changingTheSettingRepaintsAScrollFragment() async throws {
        let document = try scrollDocument("<body><p>第一行文字</p><p>第二行文字</p></body>")
        let chapter = chapter(document)
        let host = ReaderViewportFragmentHost()
        try await withUnderline(false) {
            await show(chapter, in: host)
            let lines = try underlines(composed(host))
            #expect(lines.isEmpty)
        }
        var painted = host.redrawCount
        for (style, offset) in [(ReaderTextUnderlineStyle.solid, 4.0), (.dashed, 4), (.dashed, 9)] {
            try await withUnderline(style: style, offset: offset) {
                await show(chapter, in: host)
                #expect(host.redrawCount > painted, "a bitmap of the old line must be replaced")
                painted = host.redrawCount
                let lines = try underlines(composed(host)), whole = try underlines(page(document))
                #expect(lines.count == 2)
                #expect(lines == whole)
                await show(chapter, in: host)
                #expect(host.redrawCount == painted, "an unchanged setting keeps every bitmap")
            }
        }
        try await withUnderline(false) {
            await show(chapter, in: host)
            let lines = try underlines(composed(host))
            #expect(lines.isEmpty)
        }
    }
}
