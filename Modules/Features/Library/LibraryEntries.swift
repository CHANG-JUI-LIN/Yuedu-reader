#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import SwiftUI

// MARK: - 資源庫's sections and cards

/// 資源庫's sources by group (decision 31): the root never lays thousands of sources flat, so it
/// shows 所有來源配置 and one card per group, each opening its sources.
enum LibrarySourceGroups {
    struct Group: Equatable, Identifiable {
        let name: String
        let count: Int
        var id: String { name }
    }

    /// Every group the sources name, in name order, with how many sources each holds. A source
    /// in two groups counts in both, as Legado's group menu lists it under each.
    static func groups(of sources: [BookSource]) -> [Group] {
        var counts: [String: Int] = [:]
        for source in sources {
            for name in Set(DiscoverViewModel.groupNames(of: source)) {
                counts[name, default: 0] += 1
            }
        }
        return counts.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { Group(name: $0, count: counts[$0] ?? 0) }
    }
}

/// Cards laid out as 資源庫 is: so many to a row, or one under another, from the old 探索 root's
/// 格狀 and 每列欄數. At accessibility text sizes a card cannot hold its name in a column, so it
/// is the list whatever the setting.
struct LibraryEntries<Content: View>: View {
    /// False lays every card out at once, for a section that only ever holds a few
    /// (`RuleModuleSection` says why it needs that).
    var isLazy = true
    @ViewBuilder let content: (ExploreEntryLabel.Layout) -> Content

    @AppStorage(ExploreSettings.showsGridKey) private var showsGrid = true
    @AppStorage(ExploreSettings.gridColumnCountKey) private var gridColumnCount = ExploreGridDensity.default.rawValue
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var layout: ExploreEntryLabel.Layout {
        guard showsGrid, !dynamicTypeSize.isAccessibilitySize else { return .list }
        return .grid(.fitting(gridColumnCount, dynamicTypeSize: dynamicTypeSize))
    }

    var body: some View {
        switch layout {
        case .grid(let density) where isLazy:
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: DSSpacing.md), count: density.rawValue),
                spacing: DSSpacing.md
            ) {
                content(layout)
            }
        case .grid(let density):
            EqualColumns(count: density.rawValue, spacing: DSSpacing.md) {
                content(layout)
            }
        case .list where isLazy:
            LazyVStack(spacing: DSSpacing.md) {
                content(layout)
            }
        case .list:
            // One column, not a `VStack`: it keeps the place of cards still to come.
            EqualColumns(count: 1, spacing: DSSpacing.md) {
                content(layout)
            }
        }
    }
}

/// The lazy grid's columns, laid out at once: equal widths, each row as tall as its tallest
/// card, every card centred in its row as `LazyVGrid` centres them. Its first card may say how
/// many are still to come (`CardsToCome`): their rows are kept free, as tall as the tallest so
/// far, so what is under the grid stays where it is as they arrive.
struct EqualColumns: Layout {
    let count: Int
    let spacing: CGFloat
    /// Counts the cards asked for their height, for a test. Counted here because SwiftUI
    /// remembers a card's last few answers: the card itself does not see every question.
    var measures: MeasureLog?

    final class MeasureLog {
        struct Measure: Hashable { let card: Int; let column: CGFloat }
        var counts: [Measure: Int] = [:]
    }

    private func columnWidth(_ width: CGFloat) -> CGFloat {
        max(0, (width - spacing * CGFloat(count - 1)) / CGFloat(count))
    }

    /// Every card's height at each column width asked about: the page asks at three widths, a
    /// dozen times over, in its first layout. SwiftUI replaces the cache when a card or its size
    /// changes (`updateCache`, whose default makes a new one).
    struct Cache {
        var heights: [CGFloat: [CGFloat]] = [:]
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    private func rows(_ subviews: Subviews, column: CGFloat, cache: inout Cache) -> [(range: Range<Int>, height: CGFloat)] {
        let heights = cache.heights[column] ?? subviews.indices.map { index in
            measures?.counts[.init(card: index, column: column), default: 0] += 1
            return subviews[index].sizeThatFits(ProposedViewSize(width: column, height: nil)).height
        }
        cache.heights[column] = heights
        return stride(from: 0, to: subviews.count, by: count).map { start in
            let range = start..<min(start + count, subviews.count)
            return (range, heights[range].max() ?? 0)
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        var heights = rows(subviews, column: columnWidth(width), cache: &cache).map(\.height)
        let cards = subviews.count + (subviews.first?[CardsToCome.self] ?? 0)
        let rowsToCome = (cards + count - 1) / count - heights.count
        if rowsToCome > 0 { heights += Array(repeating: heights.max() ?? 0, count: rowsToCome) }
        return CGSize(width: width, height: heights.reduce(0, +) + spacing * CGFloat(max(heights.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let column = columnWidth(bounds.width)
        var y = bounds.minY
        for row in rows(subviews, column: column, cache: &cache) {
            for (offset, index) in row.range.enumerated() {
                let center = CGPoint(x: bounds.minX + CGFloat(offset) * (column + spacing) + column / 2, y: y + row.height / 2)
                subviews[index].place(at: center, anchor: .center, proposal: ProposedViewSize(width: column, height: nil))
            }
            y += row.height + spacing
        }
    }
}

/// How many cards will follow the ones a grid holds, set on its first card (`EqualColumns`).
struct CardsToCome: LayoutValueKey {
    static let defaultValue = 0
}

/// A section of 資源庫: its name, quiet, with the page that manages it beside it, then its cards.
struct LibrarySection<Accessory: View, Content: View>: View {
    let title: String
    var isLazy = true
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let content: (ExploreEntryLabel.Layout) -> Content

    init(_ title: String, isLazy: Bool = true, @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() },
         @ViewBuilder content: @escaping (ExploreEntryLabel.Layout) -> Content) {
        self.title = title
        self.isLazy = isLazy
        self.accessory = accessory
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            HStack(spacing: DSSpacing.xxs) {
                Text(title)
                    .font(DSFont.title3.weight(.semibold))
                    .foregroundStyle(DSColor.textSecondary)
                    .accessibilityAddTraits(.isHeader)
                accessory()
            }
            .padding(.leading, DSSpacing.xs)
            LibraryEntries(isLazy: isLazy, content: content)
        }
    }
}

/// 所有來源配置, then a card for each group (decision 31).
///
/// A view of its own over comparable values, below the `@AppStorage` of `LibraryEntries`: any
/// write to `UserDefaults` may run that body again, and unchanged values stop it here, before a
/// reader's hundreds of cards.
///
/// In a grid laid out at once, the cards the first screen shows are made with the page and the
/// rest a batch a frame after it: all of them together held the main thread for a second with 600
/// groups (Crashlytics f851b056).
struct LibrarySourceGroupCards: View {
    let sourceCount: Int
    let groups: [LibrarySourceGroups.Group]
    let layout: ExploreEntryLabel.Layout
    /// False in a lazy grid, which makes only the cards near the screen itself.
    let arrivesInBatches: Bool

    /// More than an iPad's screen holds in four columns.
    static let firstBatch = 60
    static let batch = 24

    /// How many groups have their card. It only grows: a page come back to, or sources published
    /// again, keep the cards already made.
    @State private var made = Self.firstBatch

    private var cards: ArraySlice<LibrarySourceGroups.Group> {
        arrivesInBatches ? groups.prefix(made) : groups[...]
    }

    var body: some View {
        NavigationLink(value: ExploreNavigationRoute.sources(group: nil)) {
            ExploreEntryLabel(title: localized("所有來源配置"), artwork: .source, layout: layout,
                              corner: .count(sourceCount))
        }
        .buttonStyle(ExploreTileButtonStyle())
        .accessibilityLabel(localized("所有來源配置"))
        .accessibilityValue(String(format: localized("%d 個來源配置"), sourceCount))
        .accessibilityIdentifier("library.sources.all")
        .task(id: groups.count) {
            while arrivesInBatches, made < groups.count {
                await DisplayFrame.next()
                if Task.isCancelled { return }
                made += Self.batch
            }
        }
        .layoutValue(key: CardsToCome.self, value: groups.count - cards.count)
        ForEach(cards) { group in
            NavigationLink(value: ExploreNavigationRoute.sources(group: group.name)) {
                ExploreEntryLabel(title: group.name, artwork: .neutral("folder.fill"), layout: layout,
                                  corner: .count(group.count))
            }
            .buttonStyle(ExploreTileButtonStyle())
            .accessibilityLabel(group.name)
            .accessibilityValue(String(format: localized("%d 個來源配置"), group.count))
            .accessibilityIdentifier("library.group.\(group.name)")
        }
    }
}

/// The display's next frame: work split over frames waits for it, so each part is drawn and the
/// main thread answers touches before the next. `Task.yield()` promises neither.
@MainActor
private final class DisplayFrame: NSObject {
    private let continuation: CheckedContinuation<Void, Never>

    private init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    static func next() async {
        await withCheckedContinuation { continuation in
            // The link holds its target until it is invalidated.
            #if os(iOS)
            CADisplayLink(target: DisplayFrame(continuation), selector: #selector(fire))
                .add(to: .main, forMode: .common)
            #else
            guard let screen = NSScreen.main else {
                // No display, so no frame to wait for.
                continuation.resume()
                return
            }
            screen.displayLink(target: DisplayFrame(continuation), selector: #selector(fire))
                .add(to: .main, forMode: .common)
            #endif
        }
    }

    @objc private func fire(_ link: CADisplayLink) {
        link.invalidate()
        continuation.resume()
    }
}

/// The small control beside a section's name: the page that manages the section.
struct LibrarySectionAccessoryLabel: View {
    var body: some View {
        Image(systemName: "slider.horizontal.3")
            .font(DSFont.subheadline.weight(.semibold))
            .foregroundStyle(DSColor.textSecondary)
            .frame(width: DSLayout.minimumTapTarget, height: DSLayout.minimumTapTarget)
            .contentShape(Rectangle())
            .accessibilityHidden(true)
    }
}

/// 資源庫's layout choices, in its •••: the old 探索 root's 格狀 and 每列欄數, same keys.
struct LibraryLayoutMenuItems: View {
    @AppStorage(ExploreSettings.showsGridKey) private var showsGrid = true
    @AppStorage(ExploreSettings.gridColumnCountKey) private var gridColumnCount = ExploreGridDensity.default.rawValue

    var body: some View {
        Toggle(isOn: $showsGrid) {
            Label(localized("格狀"), systemImage: "square.grid.2x2")
        }
        Picker(selection: $gridColumnCount) {
            ForEach(ExploreGridDensity.allCases) { density in
                Text(String(format: localized("%d 欄"), density.rawValue)).tag(density.rawValue)
            }
        } label: {
            Label(localized("每列欄數"), systemImage: "rectangle.split.3x1")
        }
        .pickerStyle(.menu)
        .disabled(!showsGrid)
    }
}

/// A source's card: opens its discover page; a long press offers Legado's actions on it.
struct LibrarySourceEntry: View {
    let source: BookSource
    let layout: ExploreEntryLabel.Layout
    @Binding var sheet: BookSourceActionSheet?
    @Binding var pendingDeletion: BookSource?
    /// The group whose page the card is on, the one 移動到分組 takes it out of.
    var listedGroup: String?
    let onSearch: () -> Void
    @State private var pinFailure: String?

    var body: some View {
        NavigationLink(value: ExploreNavigationRoute.source(sourceURL: source.bookSourceUrl)) {
            ExploreEntryLabel(source: source, layout: layout)
        }
        .buttonStyle(ExploreTileButtonStyle())
        .accessibilityLabel(source.bookSourceName)
        .accessibilityIdentifier("library.source.\(source.bookSourceName)")
        .contextMenu {
            // 刷新 lives on the source's own page, where pulling down reloads it.
            BookSourceActionMenuItems(
                source: source,
                onEdit: { sheet = .edit(source) },
                onPinToTop: {
                    do {
                        try BookSourceStore.shared.pinToTop(id: source.id)
                    } catch {
                        pinFailure = error.localizedDescription
                        return
                    }
                    PlatformAccessibility.announce(localized("已置頂"))
                },
                onLogin: { sheet = .login(source) },
                onSearch: onSearch,
                onRefresh: nil,
                onMoveToGroup: { sheet = .movingToGroup(source, listedIn: listedGroup) },
                onSetVariable: { sheet = .variable(source) },
                onDelete: { pendingDeletion = source }
            )
        }
        // On the card, not in the menu: a context menu's content is gone once it closes.
        .bookSourceDeleteConfirmation(for: source, pendingDeletion: $pendingDeletion)
        .operationFailureAlert($pinFailure)
    }
}

// MARK: - A group's sources

/// One group's sources, or all of them, as cards (decision 31): each opens its discover page.
struct LibrarySourcesView: View {
    let group: String?

    @ObservedObject private var sourceStore = BookSourceStore.shared
    @Environment(\.explorePush) private var push
    @State private var sources: [BookSource] = []
    @State private var sheet: BookSourceActionSheet?
    @State private var pendingDeletion: BookSource?

    var body: some View {
        ScrollView {
            LibraryEntries { layout in
                ForEach(sources) { source in
                    LibrarySourceEntry(source: source, layout: layout, sheet: $sheet, pendingDeletion: $pendingDeletion,
                                       listedGroup: group) {
                        push?(.explore(.searchInSource(sourceURL: source.bookSourceUrl)))
                    }
                }
            }
            .padding(.horizontal, DSSpacing.lg)
            .padding(.vertical, DSSpacing.sm)
        }
        .overlay {
            if sourceStore.isUnread {
                BookSourceLibraryUnreadView { sourceStore.whenRead { _ in } }
            } else if sources.isEmpty {
                ContentUnavailableView { UnavailableLabel(localized("沒有來源配置"), systemImage: "square.grid.2x2") }
            }
        }
        .background(PageBackgroundView(scope: .library).ignoresSafeArea())
        .pageBackgroundToolbar(for: .library)
        .navigationTitle(group ?? localized("所有來源配置"))
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    LibraryLayoutMenuItems()
                } label: {
                    Image(systemName: "ellipsis")
                        .accessibilityHidden(true)
                }
                .accessibilityLabel(localized("更多"))
            }
        }
        .bookSourceActionSheets(sheet: $sheet)
        .onReceive(sourceStore.sourcesPublisher) { library in
            // The published value: the publisher sends before the store holds it.
            sources = DiscoverViewModel.exploreSources(DiscoverViewModel.exploreSources(in: library),
                                                       inGroup: group, matching: "")
        }
    }
}

#if DEBUG
#Preview("一個分組") {
    NavigationStack {
        LibrarySourcesView(group: nil)
    }
}
#endif
