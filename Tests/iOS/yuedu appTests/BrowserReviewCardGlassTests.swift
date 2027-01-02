import Testing
import UIKit
import YueduCoreText
@testable import yuedu_app

/// A comment card with glass panels on a page the package lays out: the page on screen puts
/// the system's glass behind it, a picture of the page a still stand-in — what the CoreText
/// page does (`ReviewCardGlassDrawing`).
@MainActor
@Suite struct BrowserReviewCardGlassTests {
    private static let cardRect = CGRect(x: 10, y: 20, width: 80, height: 40)

    /// A card of clear pixels, so whatever a bitmap shows where it is came from the glass.
    private static func list(glass: Bool) -> DisplayList {
        let clear = UIGraphicsImageRenderer(size: cardRect.size).image { _ in }
        let panels = glass ? [ReviewCardGlassPanel(rect: CGRect(origin: .zero, size: cardRect.size), cornerRadius: 0)] : []
        let card = ReviewCardImage(image: clear, glassPanels: panels, isNight: false)!
        return DisplayList(items: [
            .image(DisplayImageItem(source: "yd-added:card/0/0", image: card, sourceRange: NSRange(location: 4, length: 0),
                                    nodeID: 1, linkTarget: nil, writingMode: .horizontal,
                                    rect: PageLocalRect(rawValue: cardRect), alt: nil)),
        ])
    }

    /// The red of the pixel in the middle of the card on a black page.
    private static func middleRed(_ list: DisplayList, glassCards: ReviewCardGlassDrawing) -> UInt8 {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        // Eight bits a channel: the default on a wide-colour device is sixteen-bit floats.
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100), format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
            ReaderDisplayListDrawer.draw(list, in: context.cgContext, glassCards: glassCards)
        }
        let bitmap = image.cgImage!
        precondition(bitmap.bitsPerPixel == 32)
        let data = bitmap.dataProvider!.data! as Data
        let offset = Int(cardRect.midY) * bitmap.bytesPerRow + Int(cardRect.midX) * 4
        // BGRA or RGBA: the stand-in is white, so the middle channels read the same.
        return data[offset + 1]
    }

    @Test func aPictureOfThePageDrawsTheStandInUnderTheCard() {
        #expect(Self.middleRed(Self.list(glass: true), glassCards: .baked) > 0)
    }

    @Test func thePageOnScreenLeavesTheCardToItsGlassView() {
        #expect(Self.middleRed(Self.list(glass: true), glassCards: .liveViews) == 0)
    }

    @Test func aCardWithoutGlassIsAnOrdinaryPicture() {
        #expect(Self.list(glass: false).items[0].reviewCardGlass == nil)
        #expect(Self.middleRed(Self.list(glass: false), glassCards: .liveViews) == 0)
    }

    @Test func aPageShownWholeHostsOneGlassViewPerCard() {
        let page = BrowserLayoutPageView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        page.displayList = Self.list(glass: true)
        let views = page.subviews.compactMap { $0 as? ReviewCardGlassView }
        #expect(views.map(\.frame) == [Self.cardRect])

        page.displayList = .empty
        #expect(page.subviews.contains { $0 is ReviewCardGlassView } == false)
    }

    /// A scroll tile is a window on its chapter: it holds the glass of the cards in it too.
    @Test func aScrollTileHostsItsCardsGlass() {
        let page = BrowserLayoutPageView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        page.usesContinuousScrolling = true
        page.usesExternalContentSurface = true
        page.displayList = Self.list(glass: true)
        #expect(page.subviews.compactMap { $0 as? ReviewCardGlassView }.map(\.frame) == [Self.cardRect])
    }

    // MARK: - Pressing a card (FB-371)

    /// The pixels of a white page that pressing the link `card` makes change, at 1x.
    private static func pixelsWashed(pressing card: UIImage) throws -> Set<[Int]> {
        let list = DisplayList(items: [
            .image(DisplayImageItem(source: "yd-added:card/0/0", image: card, sourceRange: NSRange(location: 4, length: 0),
                                    nodeID: 1, linkTarget: "#comments", writingMode: .horizontal,
                                    rect: PageLocalRect(rawValue: cardRect), alt: nil)),
        ])
        let page = BrowserLayoutPageView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        page.displayList = list
        page.interactionRegions = LinkInteractionRegionSet.build(from: list, spineIndex: 0, anchors: [:])
        page.linkPressedColor = .black
        page.layoutIfNeeded()

        let before = try pixels(of: page)
        try #require(page.beginLinkPress(at: CGPoint(x: cardRect.midX, y: cardRect.midY)) != nil)
        let pressed = try pixels(of: page)
        page.cancelLinkPress()
        #expect(try pixels(of: page) == before, "the wash outlived the press")

        return Set((0..<100 * 100).filter { before[$0] != pressed[$0] }.map { [$0 % 100, $0 / 100] })
    }

    private static func pixels(of page: UIView) throws -> [UInt32] {
        var pixels = [UInt32](repeating: 0, count: 100 * 100)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: 100, height: 100, bitsPerComponent: 8,
                                          bytesPerRow: 400, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            // UIKit's space: y runs down, and so do the rows of the buffer.
            context.translateBy(x: 0, y: 100)
            context.scaleBy(x: 1, y: -1)
            page.layer.render(in: context)
            return true
        }
        try #require(isDrawn)
        return pixels
    }

    /// Nothing past the card's edge or outside its rounded corners, and the card itself washed.
    private static func expectWashKeepsToTheCard(_ washed: Set<[Int]>) {
        #expect(washed.contains([Int(cardRect.midX), Int(cardRect.midY)]))
        #expect(washed.contains([Int(cardRect.minX), Int(cardRect.midY)]))
        #expect(washed.allSatisfy { cardRect.contains(CGPoint(x: $0[0], y: $0[1])) })
        for x in [Int(cardRect.minX), Int(cardRect.maxX) - 1] {
            for y in [Int(cardRect.minY), Int(cardRect.maxY) - 1] {
                #expect(!washed.contains([x, y]), "the wash squares off the corner at \(x), \(y)")
            }
        }
    }

    @Test func pressingAGlassCardWashesItsPanel() throws {
        let clear = UIGraphicsImageRenderer(size: Self.cardRect.size).image { _ in }
        let panel = ReviewCardGlassPanel(rect: CGRect(origin: .zero, size: Self.cardRect.size), cornerRadius: 12)
        let card = try #require(ReviewCardImage(image: clear, glassPanels: [panel], isNight: true))
        Self.expectWashKeepsToTheCard(try Self.pixelsWashed(pressing: card))
    }

    /// A card as its source draws it: a see-through plate with round corners.
    @Test func pressingASourceCardWashesTheShapeItPaints() throws {
        let box = CGRect(origin: .zero, size: Self.cardRect.size)
        let card = UIGraphicsImageRenderer(size: box.size).image { _ in
            UIColor.gray.withAlphaComponent(0.25).setFill()
            UIBezierPath(roundedRect: box, cornerRadius: 12).fill()
        }
        Self.expectWashKeepsToTheCard(try Self.pixelsWashed(pressing: card))

        // The see-through plate takes the whole wash, not a quarter of it.
        let wash = try #require(PressedPictureWash.image(over: card, pixelSize: box.size, color: UIColor.black.cgColor))
        var middle: [UInt8] = [0, 0, 0, 0]
        let isDrawn = middle.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                          bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(wash, in: CGRect(x: -box.midX, y: -box.midY, width: box.width, height: box.height))
            return true
        }
        #expect(isDrawn && middle[3] == 255)
    }

    /// A drawing on a clear ground has no plate to wash; it keeps the box a text link gets.
    @Test func aDrawingOnAClearGroundHasNoShapeToWash() {
        let box = CGRect(x: 0, y: 0, width: 40, height: 40)
        let outline = UIGraphicsImageRenderer(size: box.size).image { _ in
            UIColor.black.setStroke()
            UIBezierPath(roundedRect: box.insetBy(dx: 2, dy: 2), cornerRadius: 8).stroke()
        }
        #expect(PressedPictureWash.image(over: outline, pixelSize: box.size, color: UIColor.black.cgColor) == nil)
    }
}
