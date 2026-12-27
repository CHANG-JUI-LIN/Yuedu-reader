@testable import YueduCoreText
import CoreText
import Testing
import UIKit
import YueduCoreTextTypography
@testable import yuedu_app

@Suite(.serialized)
@MainActor
struct BrowserTextInteractionTests {
    private func fixture(_ text: String = "甲乙😀丙丁") -> (BrowserLayoutPageView, CTLine) {
        let font = UIFont.systemFont(ofSize: 24)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let page = BrowserLayoutPageView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        page.pageSourceText = text
        page.pageSourceRange = NSRange(location: 0, length: (text as NSString).length)
        page.displayList = DisplayList(items: [.text(DisplayTextItem(
            sourceRange: page.pageSourceRange, nodeID: 1, linkTarget: nil, writingMode: .horizontal,
            rect: .init(rawValue: CGRect(x: 24, y: 80, width: width, height: 30)),
            baselineY: 105, font: font, color: .black, text: text, ctLine: line
        ))])
        page.configureTextInteraction(sourceText: text, spineIndex: 2, annotations: [])
        return (page, line)
    }

    @Test func precisePartialSelectionAndEmojiHitUseShapedOffsets() throws {
        let (page, line) = fixture()
        let range = NSRange(location: 2, length: 2)
        let rect = try #require(BrowserTextGeometry.rects(in: page.displayList, range: range).first)
        let start = CTLineGetOffsetForStringIndex(line, 2, nil)
        let end = CTLineGetOffsetForStringIndex(line, 4, nil)
        #expect(abs(rect.minX - (24 + start)) < 0.01)
        #expect(abs(rect.width - (end - start)) < 0.01)
        let hit = try #require(page.sourceRange(at: CGPoint(x: rect.midX, y: rect.midY)))
        #expect(hit == range)
        #expect(page.sourceRange(at: CGPoint(x: 280, y: 350)) == nil)
    }

    @Test func rtlSelectionStaysInsidePhysicalFragment() throws {
        let (page, _) = fixture("אבגד")
        let rect = try #require(BrowserTextGeometry.rects(in: page.displayList, range: page.pageSourceRange).first)
        #expect(abs(rect.minX - 24) < 0.01)
        let right = try #require(page.sourceRange(at: CGPoint(x: rect.maxX - 2, y: rect.midY)))
        let left = try #require(page.sourceRange(at: CGPoint(x: rect.minX + 2, y: rect.midY)))
        #expect(right.location == 0)
        #expect(left.location == 3)
        let start = try #require(BrowserTextGeometry.caret(at: 0, isEnd: false, in: page.displayList))
        #expect(abs(start.x - rect.maxX) < 0.01)
    }

    @Test func selectionUsesFullChapterOffsetsAndAnnotationRequest() throws {
        let (page, _) = fixture()
        let interaction = try #require(page.textInteraction)
        interaction.begin(at: CGPoint(x: 30, y: 90))
        #expect(page.hasActiveSelection)
        #expect(interaction.selection.selectedTextForCopy == "甲乙😀丙丁")
        let capture = RequestCapture()
        let observer = NotificationCenter.default.addObserver(forName: .coreTextUnderlineSelectionRequested, object: nil, queue: nil) {
            capture.request = $0.userInfo?["request"] as? CoreTextUnderlineSelectionRequest
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        interaction.selectionController.requestAnnotation(style: .highlight, color: .green)
        let request = try #require(capture.request)
        #expect(request.position.spineIndex == 2)
        #expect(request.position.charOffset == 0)
        #expect(request.length == 6)
        #expect(request.excerpt == "甲乙😀丙丁")
        #expect(request.style == .highlight)
        #expect(request.color == .green)
        #expect(!page.hasActiveSelection)
    }

    @Test func theMenuKeepsClearOfThePagesSelection() throws {
        let (page, _) = fixture()
        let interaction = try #require(page.textInteraction)
        interaction.begin(at: CGPoint(x: 30, y: 90))
        let menu = try #require(page.interactions.compactMap { $0 as? UIEditMenuInteraction }.first)
        let target = interaction.selectionController.editMenuInteraction(
            menu, targetRectFor: UIEditMenuConfiguration(identifier: nil, sourcePoint: .zero))
        let painted = try #require(BrowserTextGeometry.rects(in: page.displayList, range: page.pageSourceRange).first)
        #expect(target == painted)
    }

    @Test func annotationLayersAndNoteMarkerAppearAndClear() throws {
        let (page, _) = fixture()
        let interaction = try #require(page.textInteraction)
        interaction.annotations = [.init(spineIndex: 2, range: NSRange(location: 2, length: 2), style: .highlight, color: .pink, note: "筆記")]
        let note = try #require(page.subviews.compactMap { $0 as? NoteMarkerOverlayView }.first)
        #expect(note.markers.count == 1)
        let layers = page.subviews.compactMap { $0 as? InteractionOverlayView }.filter { !$0.showsHandles }
        #expect(layers.count == 1)
        #expect(layers[0].selectionRects.count == 1)
        let noteCenter = CGPoint(x: note.markers[0].badgeRect.midX, y: note.markers[0].badgeRect.midY)
        #expect(interaction.ownsTap(at: noteCenter))
        interaction.annotations = []
        #expect(note.markers.isEmpty)
        #expect(!page.subviews.compactMap { $0 as? InteractionOverlayView }.contains { !$0.showsHandles })
    }

    /// A vertical page underlines down the column's right and sets a note's badge beside the
    /// column, as the CoreText page does.
    @Test func verticalPageDrawsAnnotationsDownItsColumns() throws {
        let text = "甲乙丙丁"
        let font = UIFont.systemFont(ofSize: 24)
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: text, attributes: [.font: font, .verticalGlyphForm: true]))
        let length = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let page = BrowserLayoutPageView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        page.pageSourceText = text
        page.pageSourceRange = NSRange(location: 0, length: (text as NSString).length)
        page.displayList = DisplayList(items: [.text(DisplayTextItem(
            sourceRange: page.pageSourceRange, nodeID: 1, linkTarget: nil, writingMode: .verticalRTL,
            rect: .init(rawValue: CGRect(x: 240, y: 24, width: 30, height: length)),
            baselineY: 255, font: font, color: .black, text: text, ctLine: line
        ))])
        page.configureTextInteraction(sourceText: text, spineIndex: 2, annotations: [])
        let range = NSRange(location: 1, length: 2)
        page.textInteraction?.annotations = [.init(spineIndex: 2, range: range, note: "直排筆記")]

        let underline = try #require(page.subviews.compactMap { $0 as? InteractionOverlayView }
            .first { !$0.showsHandles && !$0.underlineRects.isEmpty })
        #expect(underline.drawsVerticalUnderlines)
        let anchor = try #require(BrowserTextGeometry.rects(in: page.displayList, range: range).first)
        let note = try #require(page.subviews.compactMap { $0 as? NoteMarkerOverlayView }.first)
        #expect(note.markers.map(\.badgeRect) == [NoteMarkerGeometry.badgeRect(anchoredTo: anchor, isVertical: true)])
    }

    /// A 縦中横 cell is a horizontal item inside its column; a vertical page that begins with
    /// one (a date at the top of a column) still draws its annotations down the columns.
    @Test func verticalPageBeginningWithCombinedUprightCellStaysVertical() throws {
        let text = "3甲乙丙"
        let font = UIFont.systemFont(ofSize: 24)
        let cellLine = CTLineCreateWithAttributedString(NSAttributedString(
            string: "3", attributes: [.font: font]))
        let cellWidth = CGFloat(CTLineGetTypographicBounds(cellLine, nil, nil, nil))
        let columnLine = CTLineCreateWithAttributedString(NSAttributedString(
            string: "甲乙丙", attributes: [.font: font, .verticalGlyphForm: true]))
        let length = CGFloat(CTLineGetTypographicBounds(columnLine, nil, nil, nil))
        let page = BrowserLayoutPageView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        page.pageSourceText = text
        page.pageSourceRange = NSRange(location: 0, length: (text as NSString).length)
        page.displayList = DisplayList(items: [
            .text(DisplayTextItem(
                sourceRange: NSRange(location: 0, length: 1), nodeID: 1, linkTarget: nil, writingMode: .horizontal,
                rect: .init(rawValue: CGRect(x: 255 - cellWidth / 2, y: 0, width: cellWidth, height: 24)),
                baselineY: 20, font: font, color: .black, text: "3", ctLine: cellLine
            )),
            .text(DisplayTextItem(
                sourceRange: NSRange(location: 1, length: 3), nodeID: 1, linkTarget: nil, writingMode: .verticalRTL,
                rect: .init(rawValue: CGRect(x: 240, y: 24, width: 30, height: length)),
                baselineY: 255, font: font, color: .black, text: "甲乙丙", ctLine: columnLine
            )),
        ])
        page.configureTextInteraction(sourceText: text, spineIndex: 2, annotations: [])
        let range = NSRange(location: 1, length: 2)
        page.textInteraction?.annotations = [.init(spineIndex: 2, range: range, note: "直排筆記")]

        let underline = try #require(page.subviews.compactMap { $0 as? InteractionOverlayView }
            .first { !$0.showsHandles && !$0.underlineRects.isEmpty })
        #expect(underline.drawsVerticalUnderlines)
        let anchor = try #require(BrowserTextGeometry.rects(in: page.displayList, range: range).first)
        let note = try #require(page.subviews.compactMap { $0 as? NoteMarkerOverlayView }.first)
        #expect(note.markers.map(\.badgeRect) == [NoteMarkerGeometry.badgeRect(anchoredTo: anchor, isVertical: true)])
    }

    /// A 縦中横 cell stands in its column: a note on it underlines the column and puts its
    /// badge beside the column, and a page whose only text is a cell is a vertical page.
    @Test func noteOnACombinedUprightCellMarksItsColumn() async throws {
        var config = BrowserLayoutConfig()
        config.writingMode = .verticalRTL
        config.renderWidth = 300
        config.renderHeight = 400
        config.rootFontSize = 24
        config.cjkTypographyStyle = .traditional
        let document = HTMLLayoutDocument(html: "<p>慶応<span style='text-combine-upright:all'>3</span>年</p>",
                                          css: ["p{margin:0}"], configuration: config)
        let session = try document.makePageSession()
        try await session.finish()
        let first = try #require(session.completedPages.first)
        let text = session.sourceText
        let list = DisplayListBuilder.build(for: first, sourceText: text)
        let cell = try #require(list.items.compactMap { item -> DisplayTextItem? in
            if case .text(let text) = item, text.isCombinedUpright { return text }
            return nil
        }.first)
        let column = try #require(BrowserTextGeometry.rects(in: list, range: cell.sourceRange).first)
        #expect(column.width > cell.rect.rawValue.width + 1)

        let page = BrowserLayoutPageView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        page.pageSourceText = text
        page.pageSourceRange = NSRange(location: 0, length: (text as NSString).length)
        page.displayList = list
        page.configureTextInteraction(sourceText: text, spineIndex: 2, annotations: [])
        let note = CoreTextTextAnnotation(spineIndex: 2, range: cell.sourceRange, note: "日付")
        page.textInteraction?.annotations = [note]
        func underline() throws -> InteractionOverlayView {
            try #require(page.subviews.compactMap { $0 as? InteractionOverlayView }
                .first { !$0.showsHandles && !$0.underlineRects.isEmpty })
        }
        #expect(try underline().drawsVerticalUnderlines)
        let markers = try #require(page.subviews.compactMap { $0 as? NoteMarkerOverlayView }.first).markers
        #expect(markers.map(\.badgeRect) == [NoteMarkerGeometry.badgeRect(anchoredTo: column, isVertical: true)])

        page.displayList = DisplayList(items: [.text(cell)])
        page.textInteraction?.annotations = [note]
        #expect(try underline().drawsVerticalUnderlines)
    }

    @Test func annotationContinuationDoesNotDuplicateNoteMarker() throws {
        let (page, _) = fixture()
        page.pageSourceRange = NSRange(location: 2, length: 4)
        page.textInteraction?.annotations = [.init(spineIndex: 2, range: NSRange(location: 0, length: 6), note: "跨頁筆記")]
        let note = try #require(page.subviews.compactMap { $0 as? NoteMarkerOverlayView }.first)
        #expect(note.markers.isEmpty)
        #expect(page.subviews.compactMap { $0 as? InteractionOverlayView }.contains { !$0.showsHandles && !$0.underlineRects.isEmpty })
    }
}

private final class RequestCapture: @unchecked Sendable {
    // Notification posting and observation both run synchronously on main.
    var request: CoreTextUnderlineSelectionRequest?
}
