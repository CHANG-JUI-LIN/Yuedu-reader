import SwiftUI
import Testing
import UIKit
@testable import YueduCoreText
@testable import yuedu_app

/// 閱讀設定's preview against a page of a TXT book under the same settings (FB-369): the panel is
/// put on screen and its lines measured where they are painted, the page's where the reader's page
/// engine laid them out.
@Suite("Reading settings preview panel", .serialized)
@MainActor
struct ReaderSettingsPreviewPanelTests {
    struct Spacing: CustomTestStringConvertible, Sendable {
        var fontSize: CGFloat
        var lineHeight: CGFloat
        var paragraph: CGFloat
        var writingMode: ReaderWritingMode = .horizontal
        var testDescription: String { "\(fontSize)pt ×\(lineHeight) 段距\(paragraph) \(writingMode)" }
    }

    private static let panelWidth: CGFloat = 390
    private static let margin: CGFloat = 24
    private static let scale: CGFloat = 2
    /// One glyph over and over, so that every line's ink stands at the same place in the line.
    private static let text = String(repeating: "國", count: 3) + "\n" + String(repeating: "國", count: 60)

    @Test("lines and paragraphs stand as far apart as on the page", arguments: [
        Spacing(fontSize: 18, lineHeight: 1.65, paragraph: 0.8),
        Spacing(fontSize: 18, lineHeight: 1.2, paragraph: 0.3),
        Spacing(fontSize: 12, lineHeight: 2.2, paragraph: 0.6),
        Spacing(fontSize: 32, lineHeight: 1.4, paragraph: 1.0),
        Spacing(fontSize: 18, lineHeight: 1.65, paragraph: 0.8, writingMode: .verticalRTL),
    ])
    func matchesThePage(_ spacing: Spacing) async throws {
        let settings = Self.settings(spacing)
        let page = try await Self.pageSteps(settings)
        let panel = try await Self.panelSteps(settings)
        // The first step crosses the paragraph gap, the second is the line pitch.
        #expect(abs(panel[0] - page[0]) <= 0.75, "paragraph step: preview \(panel[0]), page \(page[0])")
        #expect(abs(panel[1] - page[1]) <= 0.75, "line pitch: preview \(panel[1]), page \(page[1])")
        #expect(abs(page[0] - page[1]) > 1, "the two steps differ, so neither can stand in for the other")
    }

    @Test("the reader's font, 字重 and text colour are the preview's")
    func wearsTheReadersFont() async throws {
        var settings = Self.settings(Spacing(fontSize: 40, lineHeight: 1.4, paragraph: 0.8))
        settings.fontPostScriptName = "Georgia"
        settings.textColor = .red
        func item(_ settings: ReaderRenderSettings) async throws -> DisplayTextItem {
            let preview = try await ReaderStylePreview.layout(title: nil, text: "Sample", settings: settings, width: 342)
            return try #require(preview.displayList.items.compactMap { item -> DisplayTextItem? in
                guard case .text(let text) = item else { return nil }
                return text
            }.first)
        }
        let regular = try await item(settings)
        #expect(regular.font.familyName == "Georgia")
        #expect(regular.font.pointSize == 40)
        #expect(regular.color == .red)
        settings.bodyFontWeight = 700
        settings.isBold = true
        #expect(try await item(settings).font.fontDescriptor.symbolicTraits.contains(.traitBold))
    }

    /// 左右邊距 goes past 200 on a landscape iPad, whose settings panel is no wider than this one.
    @Test("a margin wider than the panel still leaves the preview its text")
    func keepsAColumnUnderAWideMargin() async throws {
        let steps = try await Self.panelSteps(
            Self.settings(Spacing(fontSize: 18, lineHeight: 1.65, paragraph: 0.8)), marginH: 260)
        #expect(steps.count >= 2)
    }

    /// More text than the panel holds: what is cut off must not reach over the rows below it, or
    /// past the screen's edge in vertical writing.
    @Test("VoiceOver finds the page's text where the panel is", arguments: [
        ReaderWritingMode.horizontal, .verticalRTL,
    ])
    func voiceOverReadsTheParagraphs(_ writingMode: ReaderWritingMode) async throws {
        let settings = Self.settings(Spacing(fontSize: 18, lineHeight: 1.65, paragraph: 0.8, writingMode: writingMode))
        let passage = "第一段。\n" + String(repeating: "國", count: 380)
        let panel = ReaderSettingsPreviewPanel(settings: settings, marginH: Self.margin, passage: [passage])
        try await withAccessibilityHost(in: panel.ignoresSafeArea(), height: ReaderSettingsPreviewPanel.height) { view in
            let deadline = Date().addingTimeInterval(5)
            while try Self.inkLines(of: view, vertical: writingMode.isVertical).count < 3, Date() < deadline {
                view.layoutIfNeeded()
                await Task.yield()
            }
            let read = accessibilityElements(in: view)
            #expect(read.map(\.accessibilityLabel) == [passage])
            let element = try #require(read.first)
            #expect(element.accessibilityTraits.contains(.staticText))
            #expect(element.accessibilityFrame.size == view.bounds.size)
            #expect(element.accessibilityFrame.minX == 0)
        }
    }

    /// The end of a chapter: the panel begins as far back as it takes to be full, and no further.
    @Test("words that do not fill the panel begin further back")
    func fillsThePanel() async throws {
        let settings = Self.settings(Spacing(fontSize: 18, lineHeight: 1.65, paragraph: 0.8))
        let line = String(repeating: "國", count: 60)
        let passage = (0..<6).map { ["末段。"] + Array(repeating: line, count: $0) }.map { $0.reversed().joined(separator: "\n") }
        let panel = ReaderSettingsPreviewPanel(settings: settings, marginH: Self.margin, passage: passage)
        try await withAccessibilityHost(in: panel.ignoresSafeArea(), height: ReaderSettingsPreviewPanel.height) { view in
            let deadline = Date().addingTimeInterval(5)
            while try Self.inkLines(of: view, vertical: false).count < 3, Date() < deadline {
                view.layoutIfNeeded()
                await Task.yield()
            }
            // Four lines to a paragraph of 60: one is short of the panel's 172pt, two are past it.
            #expect(accessibilityElements(in: view).map(\.accessibilityLabel) == [passage[2]])
        }
    }

    /// A slider sends a change per step; a layout has to land before the next step for the
    /// preview to follow it. The numbers are printed; the bound only catches a runaway.
    @Test("a slider's steps are laid out as they come")
    func followsASlider() async throws {
        // As much text as a book ever gives the panel.
        let text = String(repeating: "清晨的霧還沒散。", count: ReaderSettingsPassage.maximumLength / 8)
        var wall: [Double] = [], main: [Double] = []
        for step in 0..<29 {
            let settings = Self.settings(Spacing(fontSize: 18, lineHeight: 1 + CGFloat(step) * 0.05, paragraph: 0.8))
            let start = CACurrentMediaTime(), cpu = Self.threadCPU()
            _ = try await ReaderStylePreview.layout(title: nil, text: text, settings: settings, width: 342)
            wall.append((CACurrentMediaTime() - start) * 1000)
            main.append((Self.threadCPU() - cpu) * 1000)
        }
        let median = { (values: [Double]) in values.sorted()[values.count / 2] }
        print(String(format: "PREVIEW MS wall median %.2f max %.2f | main thread median %.2f max %.2f",
                     median(wall), wall.max() ?? 0, median(main), main.max() ?? 0))
        #expect(median(wall) < 100)
    }

    /// CPU time of the main thread, which this suite's code between awaits runs on.
    private static func threadCPU() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000_000
    }

    private static func settings(_ spacing: Spacing) -> ReaderRenderSettings {
        ReaderRenderSettings(
            theme: "preview-panel", textColor: .black, backgroundColor: .white, fontSize: spacing.fontSize,
            lineHeightMultiple: spacing.lineHeight, lineSpacing: (spacing.lineHeight - 1) * spacing.fontSize,
            paragraphSpacing: spacing.fontSize * spacing.paragraph, letterSpacing: 0,
            marginH: margin, marginV: 16, footerHeight: 0,
            contentInsets: UIEdgeInsets(top: 16, left: margin, bottom: 16, right: margin),
            writingMode: spacing.writingMode, displayScale: scale)
    }

    // MARK: - The page

    /// The distances between the first three body lines of a TXT page.
    private static func pageSteps(_ settings: ReaderRenderSettings) async throws -> [CGFloat] {
        let file = TXTMappedTextFile(data: Data(("第一章\n" + text + "\n").utf8), encoding: .utf8)
        let adapter = TXTBrowserLayoutResourceAdapter(
            chapters: TXTBookChapters(mappedTextFile: file, chapterIndexes: [
                TXTMappedChapterIndex(index: 0, title: "第一章", byteRange: 0..<file.byteCount),
            ]), rules: { [] })
        let engine = BrowserLayoutPageEngine(resource: adapter, settings: settings, mode: .browserAuto)
        adapter.settings = { [weak engine] in engine?.renderSettings }
        defer { engine.cancelPendingWork() }
        await engine.start(renderSize: CGSize(width: panelWidth, height: 800), bookId: UUID().uuidString)
        _ = await engine.preloadChapter(at: 0)
        let layout = try #require(engine.testLayout(for: 0))
        let body = (layout.sourceText as NSString).range(of: "國國國").location
        try #require(body != NSNotFound)
        let lines = Set(BrowserLayoutTestSupport.allTextFragments(Array(layout.pages.prefix(1)))
            .filter { $0.sourceRange.location >= body }
            .map { ($0.baselineY * 100).rounded() / 100 })
        return try steps(settings.writingMode.isVertical ? lines.sorted(by: >) : lines.sorted())
    }

    // MARK: - The panel

    /// The distances between the first three lines the panel paints.
    private static func panelSteps(_ settings: ReaderRenderSettings, marginH: CGFloat = margin) async throws -> [CGFloat] {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: panelWidth, height: ReaderSettingsPreviewPanel.height)
        let host = UIHostingController(rootView: ReaderSettingsPreviewPanel(settings: settings, marginH: marginH, passage: [text])
            .ignoresSafeArea())
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        let deadline = Date().addingTimeInterval(5)
        var lines: [CGFloat] = []
        repeat {
            host.view.layoutIfNeeded()
            lines = try inkLines(of: host.view, vertical: settings.writingMode.isVertical)
            if lines.count >= 3 { break }
            await Task.yield()
        } while Date() < deadline
        return try steps(lines)
    }

    /// Where each line's ink starts, from the first line on: rows from the top, or columns from
    /// the right in vertical writing.
    private static func inkLines(of view: UIView, vertical: Bool) throws -> [CGFloat] {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        let image = try #require(UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }.cgImage)
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 255, count: width * height)
        let context = try #require(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                             bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let isInked: (Int) -> Bool = { line in
            vertical ? (0..<height).contains { pixels[$0 * width + (width - 1 - line)] < 128 }
                : (0..<width).contains { pixels[line * width + $0] < 128 }
        }
        var starts: [CGFloat] = []
        var inside = false
        for line in 0..<(vertical ? width : height) {
            let inked = isInked(line)
            if inked, !inside { starts.append(CGFloat(line) / scale) }
            inside = inked
        }
        return starts
    }

    private static func steps(_ lines: [CGFloat]) throws -> [CGFloat] {
        try #require(lines.count >= 3, "three lines to measure, got \(lines)")
        return [abs(lines[1] - lines[0]), abs(lines[2] - lines[1])]
    }
}
