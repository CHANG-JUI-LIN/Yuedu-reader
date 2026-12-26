import SwiftUI
import UIKit

extension View {
    /// Lets a `HostedCollectionList` run under the bars, as a `List` does: its collection view insets
    /// its rows by the safe area it then overlaps.
    func hostedListRunsUnderBars() -> some View { ignoresSafeArea(.container, edges: .vertical) }
}

// MARK: - Why this is UIKit
//
// SwiftUI `List` calls its `ForEach` closure for every element on every update — measured
// twice per element with 3,000 book sources (see the note in `BookSourceRowViews.swift`).
// That is fine for a few hundred rows and fatal for tens of thousands: opening 書源管理 with
// 50,000 sources built 100,000 row values up front and grew the process by 5.3 GB in a
// Debug simulator run (10,000 sources: +745 MB), and every checkbox tap, keystroke or
// validation publication repeated the whole pass.
//
// This is a `UICollectionView` list whose cells host the *same SwiftUI rows* through
// `UIHostingConfiguration`, so SwiftUI only ever builds the rows that are on screen. It is
// the one path for these screens on every iOS version — not a large-list fallback.

/// A request to bring one item into view. `serial` distinguishes repeated requests for the
/// same item (pin a source, move it, pin it again).
struct HostedCollectionListScrollRequest<Item: Hashable & Sendable>: Equatable {
    let item: Item
    let serial: Int
}

/// 選取 mode of a hosted list: a tap on a row, or a two-finger drag over several, selects.
/// The owner's state is the selection and its rows draw it; the collection view's own is only
/// what its gestures work from, and follows the owner's.
struct HostedCollectionListSelection<Item: Hashable & Sendable> {
    let canSelect: (Item) -> Bool
    let isSelected: (Item) -> Bool
    let setSelected: (Item, Bool) -> Void
}

/// A plain list that builds only the visible rows.
///
/// - `items` is the row order. When it changes, the list reloads (or animates the
///   difference when `animatesItemChanges` is set and Reduce Motion is off).
/// - `contentVersion` is bumped by the owner when something a row *shows* changed without
///   the row order changing — a selection, a toggle, a validation badge. Only the rows
///   on screen are rebuilt.
struct HostedCollectionList<Item: Hashable & Sendable, Row: View>: UIViewControllerRepresentable {
    let items: [Item]
    let contentVersion: Int
    var animatesItemChanges = false
    var scrollRequest: HostedCollectionListScrollRequest<Item>? = nil
    /// Whether a separator is drawn under the item.
    let showsSeparator: (Item) -> Bool
    /// Items that keep the cell's system layout margins (a `List` row's default insets);
    /// every other row spans the full width and pads itself.
    var usesSystemMargins: (Item) -> Bool = { _ in false }
    /// Items drawn on the 毛玻璃／分組卡片 surface across the full cell — what a `List`
    /// section's `interfaceSectionSurface()` painted behind its rows.
    var drawsCellSurface: (Item) -> Bool = { _ in false }
    /// Set while the page is in 選取 mode. Rows leave the tap to the list then.
    var selection: HostedCollectionListSelection<Item>? = nil
    /// Set for rounded cards on the page's background, as a settings `List` draws its
    /// sections: whether the item starts a new card. Nil is one full-width run of rows.
    /// Whether it is set is fixed for a list's lifetime.
    var startsCard: ((Item) -> Bool)? = nil
    @ViewBuilder let row: (Item) -> Row

    func makeUIViewController(context: Context) -> HostedCollectionListController<Item, Row> {
        HostedCollectionListController(
            row: row, showsSeparator: showsSeparator, usesSystemMargins: usesSystemMargins,
            drawsCellSurface: drawsCellSurface, startsCard: startsCard)
    }

    func updateUIViewController(
        _ controller: HostedCollectionListController<Item, Row>,
        context: Context
    ) {
        // Before `update`, whose rebuilt rows take their selection from it.
        controller.setSelection(selection)
        controller.startsCard = startsCard
        controller.update(
            items: items,
            contentVersion: contentVersion,
            animated: animatesItemChanges && !context.environment.accessibilityReduceMotion,
            row: row,
            showsSeparator: showsSeparator,
            usesSystemMargins: usesSystemMargins,
            drawsCellSurface: drawsCellSurface
        )
        if let scrollRequest {
            controller.scroll(
                to: scrollRequest,
                animated: !context.environment.accessibilityReduceMotion
            )
        }
    }
}

@MainActor
final class HostedCollectionListController<Item: Hashable & Sendable, Row: View>: UIViewController,
    UICollectionViewDelegate {
    /// A data item can appear more than once; diffable identity belongs to its
    /// occurrence in the list, not to the shared underlying value.
    private struct RowID: Hashable, Sendable {
        let item: Item
        let occurrence: Int
    }
    private(set) var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<RowID?, RowID>!
    private var items: [Item] = []
    private var contentVersion: Int?
    private var lastScrollSerial: Int?
    private var row: (Item) -> Row
    private var showsSeparator: (Item) -> Bool
    private var usesSystemMargins: (Item) -> Bool
    private var drawsCellSurface: (Item) -> Bool
    private var selection: HostedCollectionListSelection<Item>?
    fileprivate(set) var startsCard: ((Item) -> Bool)?
    /// How many times a row view was built — the evidence that only visible rows are.
    private(set) var rowBuildCount = 0

    init(
        row: @escaping (Item) -> Row,
        showsSeparator: @escaping (Item) -> Bool,
        usesSystemMargins: @escaping (Item) -> Bool = { _ in false },
        drawsCellSurface: @escaping (Item) -> Bool = { _ in false },
        startsCard: ((Item) -> Bool)? = nil
    ) {
        self.startsCard = startsCard
        self.row = row
        self.showsSeparator = showsSeparator
        self.usesSystemMargins = usesSystemMargins
        self.drawsCellSurface = drawsCellSurface
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        var configuration = UICollectionLayoutListConfiguration(
            appearance: startsCard == nil ? .plain : .insetGrouped)
        configuration.backgroundColor = .clear
        configuration.itemSeparatorHandler = { [weak self] indexPath, separator in
            var separator = separator
            separator.topSeparatorVisibility = .hidden
            guard let self, let item = self.dataSource.itemIdentifier(for: indexPath)?.item else {
                separator.bottomSeparatorVisibility = .hidden
                return separator
            }
            // A card's last row ends at the card's edge.
            let endsCard = self.startsCard != nil
                && indexPath.item == self.collectionView.numberOfItems(inSection: indexPath.section) - 1
            separator.bottomSeparatorVisibility = self.showsSeparator(item) && !endsCard ? .visible : .hidden
            return separator
        }
        let layout = UICollectionViewCompositionalLayout { [weak self] index, environment in
            let section = NSCollectionLayoutSection.list(using: configuration, layoutEnvironment: environment)
            if let self, self.startsCard != nil {
                // A list that opens with a card keeps it off the bars; a clear first row
                // (來源配置管理's page buttons) brings its own space.
                let opensWithCard = index == 0 && self.items.first.map(self.drawsCellSurface) == true
                section.contentInsets.top = opensWithCard ? DSSpacing.lg : 0
                section.contentInsets.bottom = DSSpacing.lg
            }
            return section
        }

        let collectionView = HostedListCollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        // Rows own their controls (switch, menus); a cell-level selection highlight would
        // fire on every tap between them. Only 選取 mode selects (`setSelection`).
        collectionView.allowsSelection = false
        collectionView.allowsSelectionDuringEditing = true
        collectionView.allowsMultipleSelectionDuringEditing = true
        collectionView.delegate = self
        collectionView.keyboardDismissMode = .onDrag
        collectionView.onSafeAreaInsetsChange = { [weak self] in self?.insetBottomToVisibleHeight() }
        // The guide's top is this view's bottom while no keyboard is docked, not the safe
        // area's, so it only ever means the keyboard.
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        // A guide nothing is constrained to never lays this view out again when the keyboard
        // moves; this one does, inside the keyboard's own animation.
        let keyboardEdge = UIView()
        keyboardEdge.isHidden = true
        keyboardEdge.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(keyboardEdge)
        NSLayoutConstraint.activate([
            keyboardEdge.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            keyboardEdge.widthAnchor.constraint(equalToConstant: 0),
            keyboardEdge.heightAnchor.constraint(equalToConstant: 0),
            keyboardEdge.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])
        // The collection view keeps one height (`viewDidLayoutSubviews`); this view shows
        // the part of it the page gives the list.
        view.clipsToBounds = true
        view.addSubview(collectionView)
        self.collectionView = collectionView
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            // As `softScrollEdges()` gives a `List`.
            collectionView.topEdgeEffect.style = .soft
            collectionView.bottomEdgeEffect.style = .soft
            collectionView.bottomEdgeEffect.isHidden = true
        }
        #endif

        let registration = UICollectionView.CellRegistration<HostedListCell, Item> {
            [weak self] cell, _, item in
            self?.configure(cell, with: item)
        }
        dataSource = UICollectionViewDiffableDataSource<RowID?, RowID>(
            collectionView: collectionView
        ) { collectionView, indexPath, item in
            collectionView.dequeueConfiguredReusableCell(
                using: registration, for: indexPath, item: item.item)
        }
    }

    /// SwiftUI resizes this view on every frame while the keyboard moves, and the keyboard
    /// moves while the search bar comes and goes. For that bar transition the navigation bar
    /// holds the presented bounds of the scroll view it tracks, so a collection view resized
    /// with this view kept drawing at its old height — cut short over a blank band, then
    /// snapping when the bar settled (FB-303). The collection view therefore keeps one height,
    /// at least the window's, and the part of it below this view is a bottom inset.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        let height = max(bounds.height, view.window?.bounds.height ?? 0)
        let frame = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: height)
        if collectionView.frame != frame {
            collectionView.frame = frame
        }
        insetBottomToVisibleHeight()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        insetBottomToVisibleHeight()
    }

    /// Ends the scrollable area where this view ends, above this view's own bottom safe
    /// area (what the collection view got when it was this view's size), or above a docked
    /// keyboard where it covers that edge: a page may let the keyboard cover the list
    /// (來源配置管理, 探索's source picker), and every row still scrolls into view.
    private func insetBottomToVisibleHeight() {
        guard let collectionView else { return }
        var visibleBottom = view.bounds.maxY - view.safeAreaInsets.bottom
        let keyboard = view.keyboardLayoutGuide.layoutFrame
        // Empty until the guide is first laid out (measured on iOS 17.5).
        if !keyboard.isEmpty {
            visibleBottom = min(visibleBottom, keyboard.minY)
        }
        let bottom = collectionView.frame.maxY - visibleBottom - collectionView.safeAreaInsets.bottom
        guard collectionView.contentInset.bottom != bottom else { return }
        collectionView.contentInset.bottom = bottom
        collectionView.verticalScrollIndicatorInsets.bottom = bottom
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        nameContentScrollView()
    }

    private func nameContentScrollView() {
        // The navigation bar tracks one scroll view for its scroll-edge appearance. With
        // the list in UIKit, SwiftUI has none to hand it, so name this one on the
        // navigation stack's page.
        var page: UIViewController? = self
        while let candidate = page, let parent = candidate.parent, !(parent is UINavigationController) {
            page = parent
        }
        // The bottom one is for a page with a bottom toolbar (來源配置管理's 選取 mode).
        page?.setContentScrollView(collectionView, for: [.top, .bottom])
    }

    // MARK: Selection

    func setSelection(_ newSelection: HostedCollectionListSelection<Item>?) {
        loadViewIfNeeded()
        selection = newSelection
        let selects = newSelection != nil
        // Leaving editing also drops the collection view's own selection.
        guard collectionView.isEditing != selects else { return }
        collectionView.isEditing = selects
        #if compiler(>=6.2)
        // The bottom fade is 選取's toolbar's. Without one it would be the root tab bar's, which
        // still counts while hidden (`HiddenBottomScrollEdge`).
        if #available(iOS 26.0, *) { collectionView.bottomEdgeEffect.isHidden = !selects }
        #endif
        if viewIfLoaded?.window != nil { nameContentScrollView() }
    }

    /// Brings the collection view's selection of one row in line with the owner's. Rows off
    /// screen are brought in line as they come on (`willDisplay`), so 全選 over 50,000 rows
    /// selects a screenful.
    private func syncSelection(at indexPath: IndexPath) {
        guard let selection, let item = dataSource.itemIdentifier(for: indexPath)?.item else { return }
        let selected = selection.canSelect(item) && selection.isSelected(item)
        let isSelected = collectionView.indexPathsForSelectedItems?.contains(indexPath) ?? false
        guard selected != isSelected else { return }
        if selected {
            collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
        } else {
            collectionView.deselectItem(at: indexPath, animated: false)
        }
    }

    private func report(_ indexPath: IndexPath, selected: Bool) {
        guard let selection, let item = dataSource.itemIdentifier(for: indexPath)?.item else { return }
        selection.setSelected(item, selected)
    }

    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        guard let selection, let item = dataSource.itemIdentifier(for: indexPath)?.item else { return false }
        return selection.canSelect(item)
    }

    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        self.collectionView(collectionView, shouldSelectItemAt: indexPath)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        report(indexPath, selected: true)
    }

    func collectionView(_ collectionView: UICollectionView, didDeselectItemAt indexPath: IndexPath) {
        report(indexPath, selected: false)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        shouldBeginMultipleSelectionInteractionAt indexPath: IndexPath
    ) -> Bool {
        selection != nil
    }

    func collectionView(
        _ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath
    ) {
        // A row built ahead of the scroll misses the refreshes of the rows on screen.
        if let cell = cell as? HostedListCell, cell.contentVersion != contentVersion,
           let item = dataSource.itemIdentifier(for: indexPath)?.item {
            configure(cell, with: item)
        }
        syncSelection(at: indexPath)
    }

    func update(
        items newItems: [Item],
        contentVersion newVersion: Int,
        animated: Bool,
        row: @escaping (Item) -> Row,
        showsSeparator: @escaping (Item) -> Bool,
        usesSystemMargins: @escaping (Item) -> Bool,
        drawsCellSurface: @escaping (Item) -> Bool
    ) {
        loadViewIfNeeded()
        self.row = row
        self.showsSeparator = showsSeparator
        self.usesSystemMargins = usesSystemMargins
        self.drawsCellSurface = drawsCellSurface

        if newItems != items || contentVersion == nil {
            let startedAt = SourcePerfTrace.now
            items = newItems
            contentVersion = newVersion
            var occurrences: [Item: Int] = [:]
            let rowIDs = newItems.map { item in
                let occurrence = occurrences[item, default: 0]
                occurrences[item] = occurrence + 1
                return RowID(item: item, occurrence: occurrence)
            }
            // A card is named by the row that starts it; one full-width run has no name.
            var snapshot = NSDiffableDataSourceSnapshot<RowID?, RowID>()
            var cards: [(id: RowID?, rows: ArraySlice<RowID>)] = []
            if let startsCard {
                for (index, id) in rowIDs.enumerated() {
                    if cards.isEmpty || startsCard(id.item) {
                        cards.append((id, rowIDs[index...index]))
                    } else {
                        cards[cards.count - 1].rows = rowIDs[cards[cards.count - 1].rows.startIndex...index]
                    }
                }
            } else {
                cards = [(nil, rowIDs[...])]
            }
            snapshot.appendSections(cards.map(\.id))
            for card in cards { snapshot.appendItems(Array(card.rows), toSection: card.id) }
            if animated {
                dataSource.apply(snapshot, animatingDifferences: true)
                // An animated apply only inserts, deletes and moves; a row that moved *and*
                // changed (置頂 moves the row and adds its pin icon) keeps its old content.
                reconfigureVisibleRows()
            } else {
                dataSource.applySnapshotUsingReloadData(snapshot)
            }
            SourcePerfTrace.record(
                "hostedList.apply", "\(newItems.count) rows animated=\(animated)",
                since: startedAt, thresholdMs: 4)
            return
        }
        guard newVersion != contentVersion else { return }
        contentVersion = newVersion
        reconfigureVisibleRows()
    }

    func scroll(to request: HostedCollectionListScrollRequest<Item>, animated: Bool) {
        guard request.serial != lastScrollSerial else { return }
        lastScrollSerial = request.serial
        guard let indexPath = dataSource.indexPath(for: RowID(item: request.item, occurrence: 0)) else { return }
        collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: animated)
    }

    /// Rebuilds only the cells on screen. Cells resize themselves when their content
    /// changes (`selfSizingInvalidation` is on by default since iOS 16).
    private func reconfigureVisibleRows() {
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard let item = dataSource.itemIdentifier(for: indexPath)?.item,
                  let cell = collectionView.cellForItem(at: indexPath) as? HostedListCell
            else { continue }
            configure(cell, with: item)
            syncSelection(at: indexPath)
        }
    }

    private func configure(_ cell: HostedListCell, with item: Item) {
        rowBuildCount += 1
        cell.contentVersion = contentVersion
        let surface = drawsCellSurface(item)
        // The cell's background belongs to the hosting configuration: its `.background` is
        // installed as the cell's background configuration. Never assign one here — `.clear()`
        // after the content hid every row's surface, and swapping it on a recycled cell
        // tore the hosted background view out from under UIKit, which throws from
        // `_UISystemBackgroundView` (it crashed fast scrolling through 50,000 sources).
        // Rows without a surface get a clear background instead, and every cell keeps one
        // background type, so a recycled cell updates its hosted views in place.
        let configuration = UIHostingConfiguration { row(item) }
            .background {
                if surface {
                    HostedListCellSurface()
                } else {
                    Color.clear
                }
            }
        cell.contentConfiguration = usesSystemMargins(item)
            ? configuration
            : configuration.margins(.all, 0)
    }
}

private final class HostedListCell: UICollectionViewListCell {
    /// The list's `contentVersion` its row was built from.
    var contentVersion: Int?
}

/// Reports its safe-area changes, which move the bottom inset its controller keeps.
private final class HostedListCollectionView: UICollectionView {
    var onSafeAreaInsetsChange: (() -> Void)?

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        onSafeAreaInsetsChange?()
    }
}

/// The surface a `List` section card sat on (`interfaceSectionSurface()`), drawn across a
/// whole hosted cell.
private struct HostedListCellSurface: View {
    var body: some View {
        Color.clear.interfaceCardSurface()
    }
}

#Preview("大量列") {
    HostedCollectionList(
        items: Array(0..<50_000),
        contentVersion: 0,
        showsSeparator: { _ in true },
        drawsCellSurface: { $0 % 10 != 0 }
    ) { index in
        Text(index % 10 == 0 ? "分組 \(index / 10)" : "來源配置 \(index)")
            .font(index % 10 == 0 ? DSFont.headline : DSFont.body)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DSSpacing.md)
    }
    .background(DSColor.groupedBackground)
}
