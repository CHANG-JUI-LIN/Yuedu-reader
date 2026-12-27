@testable import YueduCoreText
import CoreText
import Testing
import UIKit
@testable import yuedu_app

@Suite(.serialized)
@MainActor
struct BrowserScrollTileCellTests {
    @Test func externalContentSurfaceRetainsSelectionLinksVoiceOverAndPlayback() throws {
        let cell = BrowserScrollTileCell(frame: CGRect(x: 0, y: 0, width: 200, height: 90))
        cell.configure(tile: secondTile(chapter()), horizontalInset: 0, leadingSpacing: 0,
                       rendersContentExternally: true)
        let view = cell.interactiveView
        #expect(view.usesExternalContentSurface)
        #expect(cell.paintUpdateCount == 0)
        #expect(!view.layer.drawsAsynchronously)
        #expect(view.accessibilityLabel == "丙丁")
        var link: String?
        cell.onLinkActivate = { link = $0.href }
        view.beginLinkPress(at: CGPoint(x: 30, y: 20))
        view.endLinkPress(at: CGPoint(x: 30, y: 20))
        #expect(link == "#target")
        view.textInteraction?.begin(at: CGPoint(x: 30, y: 20))
        let selected = try #require(view.textInteraction?.selection.selectedTextForCopy)
        #expect(selected.contains("丙"))
        cell.applyPlaybackHighlight(ReaderPlaybackHighlight(text: "甲乙丙丁"))
        #expect(cell.playbackHighlightBounds(in: cell) != nil)
        cell.configure(tile: secondTile(chapter()), horizontalInset: 0, leadingSpacing: 0)
        #expect(!view.usesExternalContentSurface)
        #expect(cell.paintUpdateCount > 0)
    }

    @Test func oldMenuDismissalCannotChangeReboundMenuState() throws {
        let cell = BrowserScrollTileCell(frame: CGRect(x: 0, y: 0, width: 200, height: 90))
        cell.configure(tile: secondTile(chapter()), horizontalInset: 0, leadingSpacing: 0)
        let page = try #require(cell.interactiveView.textInteraction)
        let controller = try #require(page.selectionController)
        let menu = try #require(cell.interactiveView.interactions.compactMap { $0 as? UIEditMenuInteraction }.first)
        let old = UIEditMenuConfiguration(identifier: NSNumber(value: controller.bindingGeneration), sourcePoint: .zero)
        let animator = DeferredMenuAnimator()
        controller.editMenuInteraction(menu, willPresentMenuFor: old, animator: animator)
        cell.prepareForReuse()
        cell.configure(tile: secondTile(chapter(spineIndex: 9)), horizontalInset: 0, leadingSpacing: 0)
        page.begin(at: CGPoint(x: 30, y: 20))
        #expect(controller.selection.hasSelection)
        #expect(controller.editMenuInteraction(menu, menuFor: old, suggestedActions: []) == nil)
        // UIKit can deliver willDismiss after the source has already rebound.
        controller.editMenuInteraction(menu, willDismissMenuFor: old, animator: animator)
        let current = UIEditMenuConfiguration(identifier: NSNumber(value: controller.bindingGeneration), sourcePoint: .zero)
        controller.editMenuInteraction(menu, willPresentMenuFor: current, animator: animator)
        animator.complete()
        #expect(controller.menuVisible)
        controller.editMenuInteraction(menu, willDismissMenuFor: current, animator: animator)
        animator.complete()
        #expect(!controller.menuVisible)
    }

    @Test func recyclingUnderReaderGesturesHasBoundedInteractionWork() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        host.view.addGestureRecognizer(UITapGestureRecognizer())
        let cell = BrowserScrollTileCell(frame: CGRect(x: 0, y: 0, width: 240, height: 100))
        host.view.addSubview(cell)
        let chapters = [chapter(), chapter(spineIndex: 8, source: "戊己庚辛")]
        cell.configure(tile: secondTile(chapters[0]), horizontalInset: 20, leadingSpacing: 10)
        let gestureCount = cell.interactiveView.gestureRecognizers?.count
        let interactionCount = cell.interactiveView.interactions.count
        let start = SourcePerfTrace.now
        for index in 0..<200 {
            cell.prepareForReuse()
            cell.configure(tile: secondTile(chapters[index % 2]), horizontalInset: 20, leadingSpacing: 10)
            #expect(cell.interactiveView.gestureRecognizers?.count == gestureCount)
            #expect(cell.interactiveView.interactions.count == interactionCount)
            #expect(cell.interactiveView.textInteraction?.spineIndex == chapters[index % 2].spineIndex)
        }
        SourcePerfTrace.record("test.viewport.cellReuse", "cycles=200", since: start, thresholdMs: 0)
        print("[ViewportCellReuse] cycles=200 ms=\((SourcePerfTrace.now - start) * 1000)")
    }

    @Test func configuringAReusedTileKeepsSurfaceAndRefreshesSourceOwner() {
        let cell = BrowserScrollTileCell(frame: CGRect(x: 0, y: 0, width: 240, height: 100))
        let initial = cell.interactiveView
        cell.configure(tile: secondTile(chapter()), horizontalInset: 20, leadingSpacing: 10)
        #expect(cell.interactiveView === initial)
        cell.prepareForReuse()
        let fresh = cell.interactiveView
        #expect(fresh === initial)
        #expect(fresh.textInteraction?.isBound == false)
        cell.configure(tile: secondTile(chapter(spineIndex: 8, source: "戊己庚辛")), horizontalInset: 20, leadingSpacing: 10)
        #expect(cell.interactiveView === fresh)
        #expect(fresh.pageSourceText == "庚辛")
        #expect(fresh.interactionRegions.regions.allSatisfy { $0.spineIndex == 8 })
    }

    @Test func movingTheWindowWithinAChapterReusesOwnerAndUpdatesVoiceOverText() {
        let chapter = chapter()
        let cell = BrowserScrollTileCell(frame: CGRect(x: 0, y: 0, width: 200, height: 110))
        cell.configure(tile: BrowserScrollTile(chapter: chapter,
            documentRect: CGRect(x: 0, y: 0, width: 200, height: 110), charRange: CFRange(location: 0, length: 2)),
            horizontalInset: 0, leadingSpacing: 0)
        let view = cell.interactiveView
        #expect(view.accessibilityLabel == "甲乙")
        cell.configure(tile: secondTile(chapter), horizontalInset: 0, leadingSpacing: 0)
        #expect(cell.interactiveView === view)
        #expect(view.accessibilityLabel == "丙丁")
    }

    private func chapter(spineIndex: Int = 4, usesReaderBackground: Bool = false, source: String = "甲乙丙丁") -> BrowserScrollChapter {
        let font = UIFont.systemFont(ofSize: 24)
        let items: [DisplayItem] = [(String(source.prefix(2)), 0, CGFloat(80)), (String(source.suffix(2)), 2, CGFloat(120))].map { text, start, y in
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
            return .text(DisplayTextItem(
                sourceRange: NSRange(location: start, length: 2), nodeID: start + 1, linkTarget: "#target",
                writingMode: .horizontal,
                rect: .init(rawValue: CGRect(x: 24, y: y, width: 60, height: 30)),
                baselineY: y + 25, font: font, color: .black, text: text, ctLine: line,
                sourceMapping: .linear(shapedRange: NSRange(location: 0, length: 2))
            ))
        }
        let document = BrowserScrollDocument(displayList: .init(items: items), contentHeight: 200,
            sourceText: source, anchorOffsets: ["target": 2], linkAnchors: [:])
        return BrowserScrollChapter(spineIndex: spineIndex, document: document,
            backgroundColor: .white, usesReaderBackground: usesReaderBackground)
    }

    private func secondTile(_ chapter: BrowserScrollChapter) -> BrowserScrollTile {
        BrowserScrollTile(chapter: chapter, documentRect: CGRect(x: 0, y: 110, width: 200, height: 90),
            charRange: CFRange(location: 2, length: 2))
    }

    @Test func boundedTileSharesTranslatedLinkAndSelectionGeometry() throws {
        let cell = BrowserScrollTileCell(frame: CGRect(x: 0, y: 0, width: 240, height: 100))
        let tile = secondTile(chapter())
        cell.configure(tile: tile, horizontalInset: 20, leadingSpacing: 10)
        let view = cell.interactiveView
        #expect(view.frame == CGRect(x: 20, y: 10, width: 200, height: 90))
        #expect(view.clipsToBounds)
        #expect(view.displayList.items.count == 1)
        #expect(view.pageSourceText == "丙丁")
        let hit = try #require(view.sourceRange(at: CGPoint(x: 30, y: 20)))
        #expect(hit.location >= 2)
        let region = try #require(view.interactionRegions.regions.first)
        #expect(region.pageLocalRect.minY == 10)
        #expect(region.spineIndex == 4)
        #expect(cell.ownsTap(at: CGPoint(x: 50, y: 30)))
        #expect(!cell.ownsTap(at: CGPoint(x: 10, y: 30)))
        var activated: LinkInteractionRegion?
        cell.onLinkActivate = { activated = $0 }
        view.beginLinkPress(at: CGPoint(x: 30, y: 20))
        view.endLinkPress(at: CGPoint(x: 30, y: 20))
        #expect(activated?.href == "#target")
    }

    @Test func rebindRefreshesSourceAndNeverStacksInteractions() throws {
        let cell = BrowserScrollTileCell(frame: CGRect(x: 0, y: 0, width: 200, height: 90))
        let first = secondTile(chapter())
        cell.configure(tile: first, horizontalInset: 0, leadingSpacing: 0)
        let oldView = cell.interactiveView
        let oldInteraction = try #require(oldView.textInteraction)
        oldInteraction.begin(at: CGPoint(x: 30, y: 20))
        #expect(oldView.hasActiveSelection)
        let oldSelection = try #require(oldInteraction.selectionController)
        let oldGeneration = oldSelection.bindingGeneration
        let gestureCount = oldView.gestureRecognizers?.count
        let interactionCount = oldView.interactions.count
        cell.configure(tile: first, horizontalInset: 10, leadingSpacing: 0)
        #expect(cell.interactiveView === oldView)
        #expect(cell.interactiveView.hasActiveSelection)
        cell.configure(tile: secondTile(chapter(spineIndex: 9, source: "戊己庚辛")), horizontalInset: 0, leadingSpacing: 0)
        #expect(cell.interactiveView === oldView)
        #expect(cell.interactiveView.textInteraction === oldInteraction)
        #expect(!oldSelection.acceptsMenuAction(generation: oldGeneration), "old menu actions cannot affect a new chapter")
        #expect(oldSelection.acceptsMenuAction(generation: oldSelection.bindingGeneration))
        #expect(!oldView.hasActiveSelection)
        #expect(cell.interactiveView.textInteraction?.spineIndex == 9)
        #expect(cell.interactiveView.pageSourceText == "庚辛")
        cell.interactiveView.textInteraction?.begin(at: CGPoint(x: 30, y: 20))
        let copiedText = try #require(cell.interactiveView.textInteraction?.selection.selectedTextForCopy)
        #expect(copiedText.contains("庚"))
        #expect(!copiedText.contains("丙"))
        #expect(cell.interactiveView.gestureRecognizers?.count == gestureCount)
        #expect(cell.interactiveView.interactions.count == interactionCount)
        cell.prepareForReuse()
        #expect(cell.currentTile == nil)
        #expect(cell.interactiveView.textInteraction?.isBound == false)
        #expect(cell.interactiveView.displayList.items.isEmpty)
        #expect(cell.interactiveView.interactionRegions.regions.isEmpty)
        #expect(cell.interactiveView.accessibilityLabel == nil)
        oldInteraction.begin(at: CGPoint(x: 30, y: 20))
        #expect(!oldInteraction.selection.hasSelection)
        #expect(cell.interactiveView.interactions.count == interactionCount)
    }

    @Test func annotationsAndCrossTilePlaybackUseChapterOffsets() throws {
        let cell = BrowserScrollTileCell(frame: CGRect(x: 0, y: 0, width: 240, height: 100))
        cell.configure(tile: secondTile(chapter()), horizontalInset: 20, leadingSpacing: 10)
        cell.applyAnnotations([.init(spineIndex: 4, range: NSRange(location: 2, length: 2), style: .highlight, color: .pink)])
        let overlays = cell.interactiveView.subviews.compactMap { $0 as? InteractionOverlayView }
            .filter { !$0.showsHandles }
        #expect(overlays.count == 1)
        #expect(overlays.first?.selectionRects.first?.minY == 10)
        // The spoken sentence begins in the previous tile. Its visible suffix
        // still has to be highlighted here using the chapter's range.
        cell.applyPlaybackHighlight(ReaderPlaybackHighlight(text: "甲乙丙丁"))
        let bounds = try #require(cell.playbackHighlightBounds(in: cell))
        #expect(bounds.minY >= 10)
        #expect(bounds.maxY <= 100)
        #expect(bounds.minX >= 20)
        cell.applyPlaybackHighlight(nil)
        #expect(cell.playbackHighlightBounds(in: cell) == nil)
        cell.applyAnnotations([])
        #expect(!cell.interactiveView.subviews.compactMap { $0 as? InteractionOverlayView }.contains { !$0.showsHandles })
    }

    /// The sentence TTS is speaking is drawn as 朗讀高亮 sets it: its colour, its 底色框, or
    /// nothing when it is off; a search hit shows whatever it says.
    @Test func playbackFollowsTheTTSHighlightSetting() throws {
        let settings = GlobalSettings.shared
        let saved = (settings.ttsHighlightEnabled, settings.ttsHighlightColorHex, settings.ttsHighlightBoxEnabled,
                     settings.ttsHighlightBoxStyleRaw, settings.ttsHighlightBoxColorHex)
        defer {
            (settings.ttsHighlightEnabled, settings.ttsHighlightColorHex, settings.ttsHighlightBoxEnabled,
             settings.ttsHighlightBoxStyleRaw, settings.ttsHighlightBoxColorHex) = saved
        }
        let cell = BrowserScrollTileCell(frame: CGRect(x: 0, y: 0, width: 240, height: 100))
        cell.configure(tile: secondTile(chapter()), horizontalInset: 20, leadingSpacing: 10)
        let wash = try #require(cell.interactiveView.subviews.compactMap { $0 as? ReaderPlaybackWashView }.first)

        settings.ttsHighlightEnabled = false
        cell.applyPlaybackHighlight(ReaderPlaybackHighlight(text: "甲乙丙丁"))
        #expect(cell.playbackHighlightBounds(in: cell) == nil)
        cell.applyPlaybackHighlight(ReaderPlaybackHighlight(text: "甲乙丙丁", isSearchHit: true))
        #expect(cell.interactiveView.playbackWash?.style.fillColor == DSUIColor.readerSearchHit)

        settings.ttsHighlightEnabled = true
        settings.ttsHighlightColorHex = 0xFF0000
        settings.ttsHighlightBoxEnabled = false
        cell.applyPlaybackHighlight(ReaderPlaybackHighlight(text: "甲乙丙丁"))
        #expect(cell.interactiveView.playbackWash?.style.fillColor == UIColor(rgbHex: 0xFF0000).withAlphaComponent(0.28))
        #expect(abs(Int(Self.centrePixel(of: wash).alpha) - 71) <= 1, "0.28 of the chosen red")

        settings.ttsHighlightBoxEnabled = true
        settings.ttsHighlightBoxStyleRaw = ReaderHighlightBox.Style.solid.rawValue
        settings.ttsHighlightBoxColorHex = 0x336699
        cell.applyPlaybackHighlight(ReaderPlaybackHighlight(text: "甲乙丙丁"))
        #expect(cell.interactiveView.playbackWash?.style.box?.style == .solid)
        let box = Self.centrePixel(of: wash)
        #expect([Int(box.red) - 0x33, Int(box.green) - 0x66, Int(box.blue) - 0x99, Int(box.alpha) - 255].allSatisfy { abs($0) <= 1 },
                "the 底色框 in its own colour, opaque: \(box)")
    }

    /// The wash view's middle pixel as drawn, premultiplied RGBA at scale 1.
    private static func centrePixel(of view: UIView) -> (red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8) {
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                          bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            context.translateBy(x: -view.bounds.midX.rounded(.down), y: -view.bounds.midY.rounded(.down))
            UIGraphicsPushContext(context)
            view.draw(view.bounds)
            UIGraphicsPopContext()
        }
        return (pixel[0], pixel[1], pixel[2], pixel[3])
    }

    @Test func readerArtworkAndVoiceOverBelongToContinuousHost() {
        let cell = BrowserScrollTileCell(frame: CGRect(x: 0, y: 0, width: 200, height: 90))
        cell.configure(tile: secondTile(chapter(usesReaderBackground: true)), horizontalInset: 0, leadingSpacing: 0)
        let view = cell.interactiveView
        #expect(view.skipAuthoredBackgroundPaint)
        #expect(view.backgroundColorFill == .clear)
        #expect(!view.isOpaque)
        #expect(view.readerBackgroundImage == nil)
        #expect(view.pageBars == nil)
        #expect(view.accessibilityLabel == "丙丁")
        #expect(view.accessibilityHint == localized("點兩下展開閱讀工具"))
        #expect(!view.accessibilityScroll(.down))
        #expect(view.accessibilityCustomActions?.contains { $0.name == localized("選取文字") } == true)
        #expect(view.accessibilityCustomActions?.contains { $0.name == localized("下一頁") } == false)
        var menuCount = 0
        cell.onAccessibilityMenu = { menuCount += 1 }
        #expect(view.accessibilityActivate())
        #expect(menuCount == 1)
    }
    @Test func paragraphSelectionUsesDOMRangesAndImageOnlyPositionIsChapterStart() throws {
        let pipeline = try BrowserLayoutDocument(html: "<body><p>First paragraph.</p><p>Second paragraph.</p></body>",
            cssTexts: [], config: BrowserLayoutConfig()).makeLayout(containerSize: CGSize(width: 320, height: 480))
        let document = BrowserScrollDocument.make(pipeline: pipeline, contentWidth: 320, contentInsets: .zero)
        let chapter = BrowserScrollChapter(spineIndex: 3, document: document, backgroundColor: .white,
            usesReaderBackground: false, paragraphRanges: BrowserLayoutSemanticContent.paragraphRanges(in: pipeline.rootBox))
        guard case .browser(let tile) = try #require(chapter.tiles(width: 320).first) else { return }
        let cell = BrowserScrollTileCell(frame: tile.documentRect)
        cell.configure(tile: tile, horizontalInset: 0, leadingSpacing: 0)
        let target = try #require(cell.interactiveView.displayList.items.compactMap { item -> DisplayTextItem? in
            if case .text(let text) = item, text.text.contains("Second") { return text }; return nil
        }.first)
        cell.interactiveView.textInteraction?.begin(at: CGPoint(x: target.rect.minX + 4, y: target.rect.midY))
        let copy = try #require(cell.interactiveView.textInteraction?.selection.selectedTextForCopy)
        #expect(copy.contains("Second"))
        #expect(!copy.contains("First"))

        let image = DisplayImageItem(source: "cover.png", image: nil, sourceRange: NSRange(location: 0, length: 0),
            nodeID: 1, linkTarget: nil, writingMode: .horizontal,
            rect: .init(rawValue: CGRect(x: 0, y: 50, width: 320, height: 2600)), alt: "Cover")
        let mediaDocument = BrowserScrollDocument(displayList: .init(items: [.image(image)]), contentHeight: 2650,
            sourceText: "", anchorOffsets: [:], linkAnchors: [:])
        let mediaChapter = BrowserScrollChapter(spineIndex: 7, document: mediaDocument,
            backgroundColor: .white, usesReaderBackground: false)
        let tiles = mediaChapter.tiles(width: 320)
        #expect(tiles.count == 2)
        #expect(tiles[1].stringIndex(atLocalPoint: CGPoint(x: 100, y: 100)) == 0)
        #expect(mediaDocument.documentY(forCharOffset: 0) == 50)
    }

}

@MainActor
private final class DeferredMenuAnimator: NSObject, UIEditMenuInteractionAnimating {
    private var completions: [() -> Void] = []
    func addAnimations(_ animations: @escaping () -> Void) { animations() }
    func addCompletion(_ completion: @escaping () -> Void) { completions.append(completion) }
    func complete() {
        let pending = completions
        completions.removeAll()
        pending.forEach { $0() }
    }
}
