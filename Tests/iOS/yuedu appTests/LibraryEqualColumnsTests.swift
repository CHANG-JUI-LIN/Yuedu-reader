import SwiftUI
import UIKit
import XCTest
@testable import yuedu_app

/// 資源庫's grid laid out at once (`EqualColumns`): a page asks it for its size at several widths,
/// a dozen times over in one layout, and asked every card for its height each time (seen in
/// Crashlytics f851b056).
@MainActor
final class LibraryEqualColumnsTests: XCTestCase {
    /// Each card is measured once for each column width, however often the page asks.
    func testEachCardIsMeasuredOncePerColumnWidth() {
        let log = EqualColumns.MeasureLog()
        let model = CardsModel(count: 40)
        let window = mount(Page(model: model, columns: 2, log: log))
        defer { unmount(window) }

        XCTAssertFalse(log.counts.isEmpty)
        let repeated = log.counts.filter { $0.value > 1 }
        XCTAssertTrue(repeated.isEmpty, "\(repeated.count) of \(log.counts.count) card and width pairs were measured again; "
            + "worst \(repeated.values.max() ?? 0) times")
    }

    /// A card that grows in place moves the rows under it: the heights kept are not the old ones.
    func testACardThatGrowsMovesTheRowsBelow() throws {
        let model = CardsModel(count: 6)
        let frames = FrameLog()
        let window = mount(Page(model: model, columns: 2, frames: frames))
        defer { unmount(window) }
        let before = try XCTUnwrap(frames.values[2])
        XCTAssertEqual(before.minY, 40 + DSSpacing.md, accuracy: 0.5)

        model.heights[0] = 90
        layOut(window)
        XCTAssertEqual(try XCTUnwrap(frames.values[0]).height, 90, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(frames.values[2]).minY, 90 + DSSpacing.md, accuracy: 0.5)

        model.heights.append(40)
        layOut(window)
        XCTAssertEqual(try XCTUnwrap(frames.values[6]).minY, 90 + 40 * 2 + DSSpacing.md * 3, accuracy: 0.5)
    }

    /// A card that grows by its own state alone, the page's body not run, moves the rows too.
    func testACardThatGrowsByItselfMovesTheRowsBelow() throws {
        let card = CardsModel(count: 1)
        let frames = FrameLog()
        let window = mount(SelfGrowingPage(card: card, frames: frames))
        defer { unmount(window) }
        XCTAssertEqual(try XCTUnwrap(frames.values[1]).minY, 40 + DSSpacing.md, accuracy: 0.5)
        let bodies = frames.bodies

        card.heights[0] = 90
        layOut(window)
        XCTAssertEqual(frames.bodies, bodies, "the page's body ran: this no longer tests the card alone")
        XCTAssertEqual(try XCTUnwrap(frames.values[1]).minY, 90 + DSSpacing.md, accuracy: 0.5)
    }

    /// Hundreds of groups: the first layout makes one batch of cards and keeps the others' place,
    /// so what is under the grid does not move as they come, in columns and in the list.
    func testGroupCardsComeInBatchesAndKeepTheirPlace() async throws {
        let groups = (0..<300).map { LibrarySourceGroups.Group(name: "分組\($0)", count: $0) }
        for layout in [ExploreEntryLabel.Layout.grid(.two), .grid(.three), .list] {
            let log = EqualColumns.MeasureLog()
            let batched = GroupsPage(groups: groups, layout: layout, arrivesInBatches: true, log: log)
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
            defer { unmount(window) }
            window.rootViewController = UIHostingController(rootView: batched)
            window.isHidden = false
            window.layoutIfNeeded()
            let made = Set(log.counts.keys.map(\.card)).count
            XCTAssertEqual(made, LibrarySourceGroupCards.firstBatch + 1, "\(layout)")
            let height = try contentHeight(window)

            let deadline = Date().addingTimeInterval(20)
            while Set(log.counts.keys.map(\.card)).count < groups.count + 1, Date() < deadline {
                await Task.yield()
                window.layoutIfNeeded()
            }
            XCTAssertEqual(Set(log.counts.keys.map(\.card)).count, groups.count + 1, "\(layout)")
            XCTAssertEqual(try contentHeight(window), height, accuracy: 0.5, "\(layout)")

            let whole = mount(GroupsPage(groups: groups, layout: layout, arrivesInBatches: false, log: nil))
            defer { unmount(whole) }
            XCTAssertEqual(try contentHeight(whole), height, accuracy: 0.5, "\(layout)")
        }
    }

    private func contentHeight(_ window: UIWindow) throws -> CGFloat {
        func scrollView(in view: UIView) -> UIScrollView? {
            (view as? UIScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
        }
        return try XCTUnwrap(scrollView(in: XCTUnwrap(window.rootViewController?.view))).contentSize.height
    }

    /// The real cards, in every density: the rows follow the text size and the width, and
    /// stand where the lazy grid stands them.
    func testRowsFollowTextSizeAndWidth() throws {
        for density in ExploreGridDensity.allCases {
            let settings = PageSettings()
            let eager = FrameLog(), lazy = FrameLog()
            let window = mount(CardsPage(density: density, settings: settings, eager: eager, lazy: lazy), height: 3000)
            defer { unmount(window) }
            var seen: Set<CGFloat> = []
            for (size, width) in [(DynamicTypeSize.large, 402.0), (.xxxLarge, 402), (.large, 402), (.large, 333.3)] {
                settings.size = size
                settings.width = width
                layOut(window)
                XCTAssertEqual(eager.values.count, CardsPage.cards.count)
                for (index, frame) in lazy.values {
                    let own = try XCTUnwrap(eager.values[index])
                    XCTAssertEqual(own.minX, frame.minX, accuracy: 0.5, "card \(index), \(density), \(size), \(width)")
                    XCTAssertEqual(own.minY, frame.minY, accuracy: 0.5, "card \(index), \(density), \(size), \(width)")
                    XCTAssertEqual(own.width, frame.width, accuracy: 0.5, "card \(index), \(density), \(size), \(width)")
                    XCTAssertEqual(own.height, frame.height, accuracy: 0.5, "card \(index), \(density), \(size), \(width)")
                }
                seen.insert(try XCTUnwrap(eager.values[0]).height.rounded())
            }
            XCTAssertGreaterThan(seen.count, 1, "the text size changes a card's height")
        }
    }

    // MARK: Hosting

    private func mount(_ view: some View, height: CGFloat = 874) -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: height))
        window.rootViewController = UIHostingController(rootView: view)
        window.isHidden = false
        layOut(window)
        return window
    }

    private func layOut(_ window: UIWindow) {
        window.rootViewController?.view.setNeedsLayout()
        window.layoutIfNeeded()
        // The changes a model publishes reach the hosting view on the next turn.
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        window.layoutIfNeeded()
    }

    private func unmount(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }
}

// MARK: - Fixtures

@MainActor
private final class FrameLog {
    var values: [Int: CGRect] = [:]
    var bodies = 0
}

@MainActor @Observable
private final class CardsModel {
    var heights: [CGFloat]
    init(count: Int) { heights = Array(repeating: 40, count: count) }
}

/// The grid where 資源庫 has it: a section's stack, in the page's stack, in a scroll view.
private struct Page: View {
    let model: CardsModel
    let columns: Int
    var log: EqualColumns.MeasureLog?
    var frames: FrameLog?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DSSpacing.xl) {
                Text(verbatim: "Section")
                VStack(alignment: .leading, spacing: DSSpacing.sm) {
                    Text(verbatim: "Title")
                    EqualColumns(count: columns, spacing: DSSpacing.md, measures: log) {
                        ForEach(Array(model.heights.enumerated()), id: \.offset) { index, height in
                            Color.clear.frame(height: height)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("grid")) } action: {
                                    frames?.values[index] = $0
                                }
                        }
                    }
                    .coordinateSpace(.named("grid"))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, DSSpacing.lg)
        }
    }
}

/// The groups' cards, as 資源庫's section lays them out at once.
private struct GroupsPage: View {
    let groups: [LibrarySourceGroups.Group]
    let layout: ExploreEntryLabel.Layout
    let arrivesInBatches: Bool
    let log: EqualColumns.MeasureLog?

    private var columns: Int {
        if case .grid(let density) = layout { density.rawValue } else { 1 }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                EqualColumns(count: columns, spacing: DSSpacing.md, measures: log) {
                    LibrarySourceGroupCards(sourceCount: 300, groups: groups, layout: layout,
                                            arrivesInBatches: arrivesInBatches)
                }
            }
        }
    }
}

/// One column: a card that reads its own height, then a fixed one.
private struct SelfGrowingPage: View {
    let card: CardsModel
    let frames: FrameLog

    private struct Card: View {
        let card: CardsModel
        var body: some View { Color.clear.frame(height: card.heights[0]) }
    }

    var body: some View {
        let _ = (frames.bodies += 1)
        ScrollView {
            EqualColumns(count: 1, spacing: DSSpacing.md) {
                Card(card: card)
                Color.clear.frame(height: 40)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("grid")) } action: { frames.values[1] = $0 }
            }
            .coordinateSpace(.named("grid"))
        }
    }
}

@MainActor @Observable
private final class PageSettings {
    var size = DynamicTypeSize.large
    var width: CGFloat = 402
}

private struct CardsPage: View {
    struct Card { let title: String; var subtitle: String?; var count: Int? }
    static let cards = [Card(title: "所有來源配置", count: 5324), Card(title: "男频", count: 42), Card(title: "A", subtitle: "B"),
                        Card(title: "很長很長很長很長很長很長的分組名稱", subtitle: "gutenberg.org", count: 1), Card(title: "女频")]

    let density: ExploreGridDensity
    let settings: PageSettings
    let eager: FrameLog
    let lazy: FrameLog

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                EqualColumns(count: density.rawValue, spacing: DSSpacing.md) { cards(eager, in: "eager") }
                    .coordinateSpace(.named("eager"))
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: DSSpacing.md), count: density.rawValue),
                          spacing: DSSpacing.md) { cards(lazy, in: "lazy") }
                    .coordinateSpace(.named("lazy"))
            }
            .frame(width: settings.width)
        }
        .dynamicTypeSize(settings.size)
    }

    private func cards(_ log: FrameLog, in space: String) -> some View {
        ForEach(Array(Self.cards.enumerated()), id: \.offset) { index, card in
            ExploreEntryLabel(title: card.title, artwork: .neutral("folder.fill"), layout: .grid(density),
                              subtitle: card.subtitle, corner: card.count.map { .count($0) })
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { log.values[index] = $0 }
        }
    }
}
