@testable import YueduCoreText
import Testing
import UIKit
@testable import yuedu_app

/// A selection in 滾動 belongs to its chapter, not to the tile the finger started on (FB-377).
@Suite(.serialized)
@MainActor
struct ScrollTextSelectionTests {
    @Test func aHandleDragCrossesIntoTheNextTileAndBothTilesDrawTheirPart() async throws {
        let reader = try await ScrollSelectionReader()
        defer { reader.close() }
        let (upper, lower) = try reader.showSeam()
        try reader.selectParagraph(above: 160, seamOf: upper)
        try reader.dragEndHandle(of: upper, to: reader.point(below: 160, seamOf: upper))

        let selected = try #require(reader.selection(of: upper).selectedRange)
        let lowerText = lower.interactiveView.pageSourceRange
        #expect(NSMaxRange(selected) > NSMaxRange(upper.interactiveView.pageSourceRange),
                "the end handle must leave the tile it started on")
        #expect(NSLocationInRange(NSMaxRange(selected), lowerText))
        #expect(!reader.paintedRects(in: upper).isEmpty)
        #expect(!reader.paintedRects(in: lower).isEmpty)
        #expect(reader.selection(of: upper).selectedTextForCopy
                == (reader.source as NSString).substring(with: selected))
    }

    @Test func theMenuKeepsClearOfTheWholeSelectionOnScreen() async throws {
        let reader = try await ScrollSelectionReader()
        defer { reader.close() }
        let (upper, lower) = try reader.showSeam()
        try reader.selectParagraph(above: 160, seamOf: upper)
        try reader.dragEndHandle(of: upper, to: reader.point(below: 160, seamOf: upper))

        let menu = try #require(reader.collection.interactions.compactMap { $0 as? UIEditMenuInteraction }.first)
        let target = reader.controller.textSelection.editMenuInteraction(
            menu, targetRectFor: UIEditMenuConfiguration(identifier: nil, sourcePoint: .zero))
        for cell in [upper, lower] {
            for rect in reader.paintedRects(in: cell) {
                let shown = reader.collection.convert(rect, from: cell.interactiveView).intersection(reader.collection.bounds)
                #expect(shown.isNull || target.insetBy(dx: -0.01, dy: -0.01).contains(shown))
            }
        }
        #expect(reader.collection.bounds.contains(target))
    }

    @Test func aHighlightOfASelectionAcrossTilesCoversAllOfIt() async throws {
        let reader = try await ScrollSelectionReader()
        defer { reader.close() }
        let (upper, lower) = try reader.showSeam()
        try reader.selectParagraph(above: 160, seamOf: upper)
        try reader.dragEndHandle(of: upper, to: reader.point(below: 160, seamOf: upper))
        let selected = try #require(reader.controller.textSelection.selection.selectedRange)

        let capture = HighlightRequestCapture()
        let observer = NotificationCenter.default.addObserver(
            forName: .coreTextUnderlineSelectionRequested, object: nil, queue: nil
        ) { capture.request = $0.userInfo?["request"] as? CoreTextUnderlineSelectionRequest }
        defer { NotificationCenter.default.removeObserver(observer) }
        reader.controller.textSelection.requestAnnotation(style: .highlight, color: .green)
        let request = capture.request
        #expect(request?.position.charOffset == selected.location)
        #expect(request?.length == selected.length)
        #expect(request?.excerpt == (reader.source as NSString).substring(with: selected))
        #expect(reader.paintedRects(in: upper).isEmpty && reader.paintedRects(in: lower).isEmpty)
    }

    @Test func aTapOnAnyTileClearsTheSelectionOnAll() async throws {
        let reader = try await ScrollSelectionReader()
        defer { reader.close() }
        let (upper, lower) = try reader.showSeam()
        try reader.selectParagraph(above: 160, seamOf: upper)
        #expect(lower.ownsTap(at: CGPoint(x: lower.bounds.midX, y: 80)))
        lower.interactiveView.routeTap(at: CGPoint(x: 20, y: 80))
        #expect(!reader.controller.textSelection.selection.hasSelection)
        #expect(reader.paintedRects(in: upper).isEmpty)
        #expect(!upper.interactiveView.hasActiveSelection)
    }

    /// A handle held at the bottom of the page brings the text on, past the recycling of the tile
    /// the selection started in.
    @Test func aHandleHeldAtTheEdgeKeepsSelectingWhileTilesAreRecycled() async throws {
        let reader = try await ScrollSelectionReader()
        defer { reader.close() }
        let (upper, _) = try reader.showSeam()
        try reader.selectParagraph(above: 160, seamOf: upper)
        let selection = reader.controller.textSelection.selection
        let start = try #require(selection.selectedRange).location
        let pan = try reader.takeEndHandle(of: upper)
        pan.point = CGPoint(x: reader.collection.bounds.midX, y: reader.collection.bounds.maxY - 8)
        pan.send(.changed, to: reader.controller.textSelection)
        let end = NSMaxRange(try #require(selection.selectedRange))

        let origin = reader.collection.contentOffset.y
        for _ in 0..<40 where reader.collection.contentOffset.y < origin + reader.collection.bounds.height * 1.5 {
            reader.controller.scrollForSelection(seconds: 0.1)
            await reader.engine.waitForViewportIdle()
        }
        #expect(!reader.cells.contains { $0.currentTile?.documentRect.minY == 0 }, "the first tile must have left")
        // The finger stayed on screen, over text that came up from below it.
        pan.point = CGPoint(x: reader.collection.bounds.midX, y: reader.collection.bounds.maxY - 8)
        pan.send(.ended, to: reader.controller.textSelection)
        let selected = try #require(selection.selectedRange)
        #expect(selected.location == start)
        #expect(NSMaxRange(selected) > end)
        for cell in reader.cells { #expect(!reader.paintedRects(in: cell).isEmpty) }

        // Back at the start, whatever cell now shows the first tile draws it again.
        try await reader.scroll(to: origin)
        let first = try #require(reader.cells.first)
        #expect(!reader.paintedRects(in: first).isEmpty)
        #expect(reader.overlay(of: first).startHandlePoint != nil)
    }

    /// The chapter laid out again with other text takes the selection from under the finger.
    @Test func aSelectionGoneWhileItsHandleIsHeldStopsTheScrolling() async throws {
        let reader = try await ScrollSelectionReader()
        defer { reader.close() }
        let (upper, _) = try reader.showSeam()
        try reader.selectParagraph(above: 160, seamOf: upper)
        let pan = try reader.takeEndHandle(of: upper)
        pan.point = CGPoint(x: reader.collection.bounds.midX, y: reader.collection.bounds.maxY - 8)
        pan.send(.changed, to: reader.controller.textSelection)
        #expect(reader.controller.selectionScrollLink != nil)

        reader.controller.textSelection.invalidate()
        #expect(reader.controller.selectionScrollLink == nil)
        let origin = reader.collection.contentOffset.y
        reader.controller.scrollForSelection(seconds: 0.1)
        pan.send(.changed, to: reader.controller.textSelection)
        #expect(reader.controller.selectionScrollLink == nil && reader.collection.contentOffset.y == origin)

        // Lifting still ends the drag, whose place is then the reader's.
        var saved = 0
        reader.controller.onProgressCommit = { _ in saved += 1 }
        pan.send(.ended, to: reader.controller.textSelection)
        #expect(saved == 1)
        #expect(!reader.controller.textSelection.selection.hasSelection)
    }

    /// No scrolling past the chapter the selection is in.
    @Test func aHandleHeldAtTheChaptersEndDoesNotScroll() async throws {
        let reader = try await ScrollSelectionReader()
        defer { reader.close() }
        try await reader.scroll(to: reader.collection.contentSize.height - reader.collection.bounds.height)
        try await reader.scroll(to: reader.collection.contentSize.height - reader.collection.bounds.height)
        let last = try #require(reader.cells.last)
        try reader.selectParagraph(above: 200, seamOf: last)
        let pan = try reader.takeEndHandle(of: last)
        // Under the end of the last line, which is as long as the screen's width leaves it.
        let line = try #require(last.interactiveView.displayList.items.compactMap { item -> CGRect? in
            if case .text(let text) = item, text.sourceRange.length > 0 { return text.rect.rawValue }
            return nil
        }.max { $0.maxY < $1.maxY })
        pan.point = CGPoint(x: reader.collection.convert(CGPoint(x: line.maxX, y: line.maxY), from: last.interactiveView).x,
                            y: reader.collection.bounds.maxY - 8)
        pan.send(.changed, to: reader.controller.textSelection)
        let before = reader.collection.contentOffset.y
        reader.controller.scrollForSelection(seconds: 0.5)
        #expect(reader.collection.contentOffset.y == before)
        pan.send(.ended, to: reader.controller.textSelection)
        #expect(NSMaxRange(try #require(reader.controller.textSelection.selection.selectedRange)) >= reader.lastTextOffset)
    }
}

/// A chapter several screens long in the real scroll host, in a window.
@MainActor
final class ScrollSelectionReader {
    let controller: ReaderScrollViewController
    let collection: UICollectionView
    let engine: ReaderScrollEngine
    let source: String
    private let window: UIWindow

    init() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let settings = EPUBTestFixtures.renderSettings()
        let html = "<body>" + (0..<60).map {
            "<p>第\($0)段，" + String(repeating: "晚風穿過長街，燈火一盞盞亮起來。", count: 1 + $0 % 3) + "</p>"
        }.joined() + "</body>"
        let resource = MockBrowserLayoutResource(chapters: [.init(title: "選字", href: "0.xhtml", html: html, css: [])])
        let browser = BrowserLayoutPageEngine(resource: resource, settings: settings, mode: .browserAuto)
        browser.usesViewportScrolling = true
        let size = scene.coordinateSpace.bounds.size
        await browser.start(renderSize: size, bookId: "scroll-selection")
        engine = ReaderScrollEngine(pages: browser, renderSettings: settings)
        await engine.start(initialChapter: 0, contentWidth: size.width - 24,
                           viewportExtent: size.height, loadAdjacentChapters: false)
        source = try #require(engine.browserChapter(at: 0)).document.sourceText
        controller = ReaderScrollViewController(engine: engine, axis: .vertical,
            sideInsets: .init(left: 12, right: 12), verticalInset: 20, backgroundColor: .white)
        controller.setInitialPosition(chapter: 0, charOffset: 0)
        window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        collection = try #require(controller.view.subviews.compactMap { $0 as? UICollectionView }.first)
        try await scroll(to: 0)
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
    }

    func scroll(to y: CGFloat) async throws {
        collection.setContentOffset(CGPoint(x: 0, y: y), animated: false)
        controller.scrollViewDidScroll(collection)
        await engine.waitForViewportIdle()
        collection.layoutIfNeeded()
    }

    /// Where the chapter's last word ends.
    var lastTextOffset: Int {
        let text = source as NSString
        return NSMaxRange(text.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted, options: .backwards)) - 1
    }

    var cells: [BrowserScrollTileCell] {
        collection.visibleCells.compactMap { $0 as? BrowserScrollTileCell }.sorted { $0.frame.minY < $1.frame.minY }
    }

    /// Puts the seam of the first two tiles in the middle of the screen.
    func showSeam() throws -> (BrowserScrollTileCell, BrowserScrollTileCell) {
        let first = try #require(collection.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)))
        collection.setContentOffset(CGPoint(x: 0, y: first.frame.maxY - collection.bounds.height / 2), animated: false)
        collection.layoutIfNeeded()
        let shown = cells
        try #require(shown.count == 2)
        return (shown[0], shown[1])
    }

    func point(below distance: CGFloat, seamOf upper: BrowserScrollTileCell) -> CGPoint {
        CGPoint(x: collection.bounds.midX, y: upper.frame.maxY + distance)
    }

    /// Long-presses the text nearest `above` points over the seam, and lifts.
    func selectParagraph(above: CGFloat, seamOf upper: BrowserScrollTileCell) throws {
        let page = upper.interactiveView
        let target = page.bounds.maxY - above
        let line = try #require(page.displayList.items.compactMap { item -> CGRect? in
            if case .text(let text) = item, text.sourceRange.length > 0 { return text.rect.rawValue }
            return nil
        }.min { abs($0.midY - target) < abs($1.midY - target) })
        page.textInteraction?.begin(at: CGPoint(x: line.midX, y: line.midY))
        page.textInteraction?.finish()
        try #require(page.textInteraction?.selection.hasSelection == true)
    }

    func selection(of cell: BrowserScrollTileCell) -> TextSelectionInteractor {
        cell.interactiveView.textInteraction!.selection
    }

    func overlay(of cell: BrowserScrollTileCell) -> InteractionOverlayView {
        cell.interactiveView.subviews.compactMap { $0 as? InteractionOverlayView }.first { $0.showsHandles }!
    }

    func paintedRects(in cell: BrowserScrollTileCell) -> [CGRect] { overlay(of: cell).selectionRects }

    /// A finger on the end handle, moved to `points` in turn (collection coordinates) and lifted.
    func dragEndHandle(of cell: BrowserScrollTileCell, to points: CGPoint...) throws {
        let pan = try takeEndHandle(of: cell), target = controller.textSelection
        for point in points {
            pan.point = point
            pan.send(.changed, to: target)
        }
        pan.send(.ended, to: target)
    }

    func takeEndHandle(of cell: BrowserScrollTileCell) throws -> FingerPan {
        let handle = try #require(overlay(of: cell).endHandlePoint)
        let pan = FingerPan(view: collection, at: collection.convert(handle, from: cell.interactiveView))
        pan.send(.began, to: controller.textSelection)
        return pan
    }
}

private final class HighlightRequestCapture: @unchecked Sendable {
    var request: CoreTextUnderlineSelectionRequest?
}

/// The handle's pan as UIKit reports it, at a point the test gives.
@MainActor
final class FingerPan: UIPanGestureRecognizer {
    var point: CGPoint
    private let space: UIView
    private var phase: UIGestureRecognizer.State = .possible

    init(view: UIView, at point: CGPoint) {
        space = view
        self.point = point
        super.init(target: nil, action: nil)
    }

    override var state: UIGestureRecognizer.State {
        get { phase }
        set { phase = newValue }
    }
    override func location(in view: UIView?) -> CGPoint { space.convert(point, to: view) }

    func send(_ state: UIGestureRecognizer.State, to target: NSObject) {
        phase = state
        target.perform(NSSelectorFromString("dragHandle:"), with: self)
    }
}
