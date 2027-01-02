import CoreGraphics
import SwiftUI
import Testing
import UIKit
@testable import yuedu_app

/// 書脊, the shelf's third layout: where the spines stand, how thick they are, and how their
/// titles are set.
@Suite("Book spine shelf")
struct BookSpineShelfTests {
    private static let spacing = DSLayout.bookshelfSpineSpacing

    private static func items(_ count: Int, caseAt: Int? = nil) -> [BookSpineShelfLayout.Item] {
        (0..<count).map { index in
            BookSpineShelfLayout.Item(
                id: "\(index)",
                size: BookSpineSize.book(title: "書 \(index)", chapterCount: index * 90, scale: 1, typeScale: 1),
                isCase: index == caseAt
            )
        }
    }

    private static func extent(_ row: BookSpineShelfLayout.Row) -> CGFloat {
        row.slots.reduce(0) { $0 + $1.size.width + $1.leading } + spacing * CGFloat(row.slots.count - 1)
    }

    @Test("every book stands once, in the shelf's order, inside the margins", arguments: [320, 362, 400, 856] as [CGFloat])
    func rowsKeepEveryBook(width: CGFloat) {
        let rows = BookSpineShelfLayout.rows(Self.items(60), width: width, spacing: Self.spacing)
        #expect(rows.flatMap(\.slots).map(\.index) == Array(0..<60))
        #expect(rows.map(\.id) == Array(rows.indices))
        for row in rows.dropLast() {
            #expect(abs(Self.extent(row) - width) < 0.01, "a full row reaches both margins")
        }
        if let last = rows.last { #expect(Self.extent(last) <= width + 0.01) }
    }

    @Test("books lean only at a row's end, never in two full rows running")
    func leaning() {
        let rows = BookSpineShelfLayout.rows(Self.items(80), width: 362, spacing: Self.spacing)
        for row in rows {
            #expect(row.slots.dropLast().allSatisfy { $0.lean == 0 && $0.leading == 0 })
        }
        let leans = rows.dropLast().map { $0.slots.last?.lean != 0 }
        #expect(!zip(leans, leans.dropFirst()).contains { $0 && $1 })
    }

    @Test("a slipcase, and a book alone in its row, stand straight")
    func uprightEnds() {
        let withCase = BookSpineShelfLayout.rows(Self.items(3, caseAt: 2), width: 362, spacing: Self.spacing)
        #expect(withCase.last?.slots.last?.lean == 0)
        let alone = BookSpineShelfLayout.rows(Self.items(1), width: 362, spacing: Self.spacing)
        #expect(alone.first?.slots.first?.lean == 0)
        let pair = BookSpineShelfLayout.rows(Self.items(2), width: 362, spacing: Self.spacing)
        #expect(pair.last?.slots.last?.lean == BookSpineShelfLayout.leanDegrees)
    }

    @Test("no width yet, no rows")
    func unmeasured() {
        #expect(BookSpineShelfLayout.rows(Self.items(5), width: 0, spacing: Self.spacing).isEmpty)
        #expect(BookSpineShelfLayout.rows([], width: 362, spacing: Self.spacing).isEmpty)
    }

    @Test("a longer book is thicker, and every spine is a full touch target")
    func thickness() {
        func width(_ chapters: Int?) -> CGFloat {
            BookSpineSize.book(title: "紅樓夢", chapterCount: chapters, scale: 1, typeScale: 1).width
        }
        #expect(width(10) == DSLayout.bookshelfSpineMinWidth)
        #expect(width(300) > width(60))
        #expect(width(9_000) == DSLayout.bookshelfSpineMaxWidth)
        #expect(width(nil) >= DSLayout.bookshelfSpineMinWidth)
        #expect(BookSpineSize.typeScale(0.8) == 1)
        let larger = BookSpineSize.book(title: "紅樓夢", chapterCount: 300, scale: 1, typeScale: 1.5)
        #expect(larger.width > width(300))
    }

    @Test("a title shrinks, then takes a second column, then is cut short")
    func lettering() {
        func set(_ count: Int) -> BookSpineLettering {
            .upright(String(repeating: "書", count: count), room: 120, size: 17, minimumSize: 14)
        }
        #expect(set(4) == BookSpineLettering(columns: [Array(repeating: "書", count: 4)], fontSize: 17, advance: 18))
        #expect(set(8).columns.count == 1)
        #expect(set(8).fontSize == 14)
        #expect(set(12).columns.map(\.count) == [8, 4])
        let cut = set(40)
        #expect(cut.columns.map(\.count) == [8, 8])
        #expect(cut.columns.last?.last == "︙")
    }

    @Test("brackets take their vertical shapes; only Latin titles run down the spine")
    func verticalForms() {
        let lettering = BookSpineLettering.upright("《書》", room: 200, size: 17, minimumSize: 14)
        #expect(lettering.columns == [["︽", "書", "︾"]])
        #expect(BookSpineLettering.isUpright("銀河鉄道の夜"))
        #expect(BookSpineLettering.isUpright("운수 좋은 날"))
        #expect(!BookSpineLettering.isUpright("Pride and Prejudice"))
    }

    @Test("lettering reads at 4.5:1 on any cover colour", arguments: [0, 0.2, 0.4, 0.6, 0.7, 0.8, 1] as [Double])
    func inkContrast(level: Double) {
        let tint = CoverTint.RGB(red: level, green: level, blue: level)
        let veil = BookSpineGround.veil(for: tint)
        let isLight = BookSpineGround.cover(tint).ink(title: "", colorScheme: .light) == DSColor.spineInkLight
        let ink = isLight ? CoverTint.RGB(red: 1, green: 1, blue: 1) : CoverTint.RGB(red: 0, green: 0, blue: 0)
        // Dark ink is 86% black: what shows through it is the veil.
        let shown = isLight ? ink : veil.scaled(by: 0.14)
        #expect(CoverTint.contrast(shown, veil) >= 4.45)
    }

    @Test("a spine opened before its colour was in takes it from the cover")
    func settlesPendingGround() {
        let cover = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 30)).image { context in
            UIColor(red: 0, green: 0, blue: 1, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 30))
        }
        guard case .cover(let tint) = BookSpineGround.pending.settled(with: cover) else {
            Issue.record("still pending")
            return
        }
        #expect(tint.blue > 0.9 && tint.red < 0.1)
        #expect(BookSpineGround.pending.settled(with: nil) == .pending)
        #expect(BookSpineGround.paper.settled(with: cover) == .paper)
    }
}

/// Opening a book from its spine: the pull-out and the turn before the card transition.
@Suite("ReaderSpineLead", .serialized)
struct ReaderSpineLeadTests {
    private static let screen = CGRect(x: 0, y: 0, width: 402, height: 874)

    private static func lead(
        lean: CGFloat = 0, direction: ReaderBookOpeningDirection = .leftSpine
    ) -> ReaderSpineLead {
        ReaderSpineLead(
            spineFrame: CGRect(x: 120, y: 400, width: 50, height: 170),
            lean: lean,
            facingFrame: ReaderSpineLead.facingFrame(in: screen),
            direction: direction
        )
    }

    /// Where a point of a layer anchored on the hinge lands.
    private static func project(_ point: CGPoint, by t: CATransform3D, hinge: CGPoint) -> CGPoint {
        let w = point.x * t.m14 + point.y * t.m24 + t.m44
        return CGPoint(
            x: hinge.x + (point.x * t.m11 + point.y * t.m21 + t.m41) / w,
            y: hinge.y + (point.x * t.m12 + point.y * t.m22 + t.m42) / w
        )
    }

    @Test("the book starts exactly where its spine stands", arguments: [
        ReaderBookOpeningDirection.leftSpine, .rightSpine,
    ])
    func startsOnTheShelf(direction: ReaderBookOpeningDirection) {
        let lead = Self.lead(direction: direction)
        let pose = lead.pose(at: 0)
        let transform = lead.spineTransform(pose)
        let far: CGFloat = direction == .leftSpine ? -pose.spineSize.width : pose.spineSize.width
        let corners = [
            CGPoint(x: 0, y: -pose.spineSize.height / 2), CGPoint(x: far, y: pose.spineSize.height / 2),
        ].map { Self.project($0, by: transform, hinge: pose.hinge) }
        let frame = lead.spineFrame
        #expect(abs(min(corners[0].x, corners[1].x) - frame.minX) < 0.01)
        #expect(abs(max(corners[0].x, corners[1].x) - frame.maxX) < 0.01)
        #expect(abs(corners[0].y - frame.minY) < 0.01)
        #expect(abs(corners[1].y - frame.maxY) < 0.01)
    }

    @Test("a leaning book starts leaning on the shelf's own corner")
    func startsLeaning() {
        let lean = CGFloat(-7 * Double.pi / 180)
        let lead = Self.lead(lean: lean)
        let pose = lead.pose(at: 0)
        // The bottom-left corner is the one the shelf turns it about: it stays put.
        let corner = Self.project(
            CGPoint(x: -pose.spineSize.width, y: pose.spineSize.height / 2),
            by: lead.spineTransform(pose), hinge: pose.hinge
        )
        #expect(abs(corner.x - lead.spineFrame.minX) < 0.01)
        #expect(abs(corner.y - lead.spineFrame.maxY) < 0.01)
        #expect(lead.pose(at: 1).roll == 0)
    }

    @Test("it ends facing the reader, where the card transition starts", arguments: [
        ReaderBookOpeningDirection.leftSpine, .rightSpine,
    ])
    func endsFacing(direction: ReaderBookOpeningDirection) {
        let lead = Self.lead(direction: direction)
        let pose = lead.pose(at: 1)
        #expect(pose.turn == 0)
        #expect(pose.coverShade == 0)
        #expect(pose.spineShadow == 0)
        #expect(abs(pose.coverSize.width - lead.facingFrame.width) < 0.01)
        #expect(abs(pose.coverSize.height - lead.facingFrame.height) < 0.01)
        #expect(abs(pose.hinge.x - (direction == .leftSpine ? lead.facingFrame.minX : lead.facingFrame.maxX)) < 0.01)
        #expect(abs(pose.hinge.y - lead.facingFrame.midY) < 0.01)
        #expect(Self.screen.contains(lead.facingFrame))
        // Nothing of the card has moved at the progress it takes over.
        let card = ReaderCardVisualState.interpolate(
            progress: ReaderSpineLead.cardStart,
            source: ReaderCardGeometry(frame: lead.facingFrame, cornerRadius: 4),
            destination: ReaderCardGeometry(frame: Self.screen, cornerRadius: 0)
        )
        #expect(card.frame == lead.facingFrame)
        #expect(ReaderSpineLead.part(at: ReaderSpineLead.share) == .card(ReaderSpineLead.cardStart))
        #expect(ReaderSpineLead.part(at: 1) == .card(1))
    }

    @Test("opening and closing run the whole way without turning back or jumping")
    func timelines() {
        func check(_ progress: (CGFloat) -> CGFloat) {
            let samples = (0...200).map { progress(CGFloat($0) / 200) }
            #expect(abs(samples[0]) < 0.0001)
            #expect(abs(samples[200] - 1) < 0.0001)
            for (earlier, later) in zip(samples, samples.dropFirst()) {
                #expect(later >= earlier - 0.0001)
                #expect(later - earlier < 0.03)
            }
        }
        check(ReaderSpineLead.openingProgress(timeFraction:))
        check(ReaderSpineLead.closingProgress(timeFraction:))
        // The card part keeps its own length: the lead is what the spine adds.
        #expect(abs(ReaderSpineLead.openingDuration - 0.93) < 0.001)
        #expect(ReaderSpineLead.closingDuration < ReaderSpineLead.openingDuration)
    }

    @Test("the shelf's place stands empty only while the book is out of it")
    @MainActor
    func liftsAndReturns() async throws {
        try #require(!UIAccessibility.isReduceMotionEnabled)
        let shelf = UIViewController()
        let navigation = UINavigationController(rootViewController: shelf)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        window.layoutIfNeeded()

        var lifted: [Bool] = []
        let image = UIGraphicsImageRenderer(size: CGSize(width: 50, height: 170)).image { context in
            UIColor.brown.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 50, height: 170))
        }
        let source = ReaderTransitionSource(
            bookID: UUID(),
            frame: CGRect(x: 120, y: 400, width: 50, height: 170),
            frameProvider: { CGRect(x: 20, y: 300, width: 50, height: 170) },
            snapshot: image,
            spine: ReaderSpineSource(lean: { -0.1 }, image: { _ in image }, setLifted: { lifted.append($0) })
        )
        let driver = ReaderNavigationTransitionDriver()
        driver.sourceProvider = { source }
        var isPresented = true
        driver.readerIsPresented = { isPresented }
        driver.attach(to: navigation)
        defer { driver.detach() }
        let reader = UIViewController()

        // Polls with the main actor free, as the transition finishes on it.
        func finish(_ done: () -> Bool) async throws {
            let deadline = Date(timeIntervalSinceNow: 5)
            while !done(), Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        }
        var pushed: Bool?
        driver.onPushTransitionCompleted = { pushed = $0 }
        #expect(driver.startPush(reader))
        try await finish { lifted == [true] }
        #expect(lifted == [true])
        try await finish { pushed != nil }
        #expect(pushed == true)
        #expect(lifted == [true, false])
        #expect(reader.view.alpha == 1)
        #expect(reader.view.transform == .identity)

        try await finish { driver.canStartNavigationTransition }
        var popped: Bool?
        driver.onPopTransitionCompleted = { popped = $0 }
        #expect(driver.startProgrammaticPop())
        isPresented = false
        try await finish { popped != nil }
        #expect(popped == true)
        #expect(lifted == [true, false, true, false])
        #expect(shelf.view.alpha == 1)
        #expect(navigation.topViewController === shelf)
    }
}
