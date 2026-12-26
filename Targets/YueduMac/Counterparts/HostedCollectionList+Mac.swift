import SwiftUI

/// A request to bring one item into view. `serial` distinguishes repeated requests for the same item.
struct HostedCollectionListScrollRequest<Item: Hashable & Sendable>: Equatable {
    let item: Item
    let serial: Int
}

extension View {
    /// Nothing to do: SwiftUI's scroll view runs under the bars by itself.
    func hostedListRunsUnderBars() -> some View { self }
}

/// 選取 mode of a hosted list: a click on a row selects it. The owner's state is the selection, and its rows draw it.
struct HostedCollectionListSelection<Item: Hashable & Sendable> {
    let canSelect: (Item) -> Bool
    let isSelected: (Item) -> Bool
    let setSelected: (Item, Bool) -> Void
}

/// The list iOS builds on `UICollectionView`, on the Mac a lazy stack, which builds only the rows
/// on screen too: a `List` calls its `ForEach` for every row on every update, and there can be
/// tens of thousands of sources. Same rows, same parameters.
struct HostedCollectionList<Item: Hashable & Sendable, Row: View>: View {
    let items: [Item]
    /// Changes when what a row shows did, without the order changing: the rows are built again.
    let contentVersion: Int
    var animatesItemChanges = false
    var scrollRequest: HostedCollectionListScrollRequest<Item>? = nil
    let showsSeparator: (Item) -> Bool
    var usesSystemMargins: (Item) -> Bool = { _ in false }
    var drawsCellSurface: (Item) -> Bool = { _ in false }
    var selection: HostedCollectionListSelection<Item>? = nil
    /// Set for rounded cards on the page's background: whether the item starts a new card.
    var startsCard: ((Item) -> Bool)? = nil
    @ViewBuilder let row: (Item) -> Row

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let endsOfCards = endsOfCards
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items, id: \.self) { item in
                        if let startsCard {
                            let ends = endsOfCards.contains(item)
                            surfaced(item, separated: !ends)
                                .clipShape(cardShape(starts: startsCard(item), ends: ends))
                                .padding(.top, startsCard(item) ? DSSpacing.lg : 0)
                                .padding(.horizontal, DSSpacing.lg)
                        } else {
                            surfaced(item, separated: true)
                        }
                    }
                }
                .padding(.bottom, startsCard == nil ? 0 : DSSpacing.lg)
                .animation(animatesItemChanges && !reduceMotion ? DSAnimation.standard : nil, value: items)
            }
            .macRows()
            .onChange(of: scrollRequest) { _, request in
                guard let request else { return }
                if reduceMotion {
                    proxy.scrollTo(request.item, anchor: .center)
                } else {
                    withAnimation(DSAnimation.standard) { proxy.scrollTo(request.item, anchor: .center) }
                }
            }
        }
    }

    /// The last item of every card.
    private var endsOfCards: Set<Item> {
        guard let startsCard else { return [] }
        var ends = Set(zip(items, items.dropFirst()).lazy.filter { startsCard($1) }.map(\.0))
        if let last = items.last { ends.insert(last) }
        return ends
    }

    private func cardShape(starts: Bool, ends: Bool) -> UnevenRoundedRectangle {
        let top = starts ? DSRadius.lg : 0, bottom = ends ? DSRadius.lg : 0
        return UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom,
                                      bottomTrailingRadius: bottom, topTrailingRadius: top, style: .continuous)
    }

    @ViewBuilder
    private func surfaced(_ item: Item, separated: Bool) -> some View {
        if drawsCellSurface(item) {
            selectable(item, separated: separated).interfaceCardSurface()
        } else {
            selectable(item, separated: separated)
        }
    }

    @ViewBuilder
    private func selectable(_ item: Item, separated: Bool) -> some View {
        if let selection, selection.canSelect(item) {
            cell(item, separated: separated)
                .contentShape(Rectangle())
                .onTapGesture { selection.setSelected(item, !selection.isSelected(item)) }
        } else {
            cell(item, separated: separated)
        }
    }

    private func cell(_ item: Item, separated: Bool) -> some View {
        VStack(spacing: 0) {
            row(item)
                .padding(.horizontal, usesSystemMargins(item) ? DSSpacing.lg : 0)
                .padding(.vertical, usesSystemMargins(item) ? DSSpacing.sm : 0)
                .frame(maxWidth: .infinity, alignment: .leading)
            if separated, showsSeparator(item) { Divider().padding(.leading, DSSpacing.lg) }
        }
    }
}

#Preview {
    HostedCollectionList(items: Array(1...200), contentVersion: 0, showsSeparator: { _ in true },
                         usesSystemMargins: { _ in true }, drawsCellSurface: { _ in true }, startsCard: { $0 % 10 == 1 }) { Text($0, format: .number) }
}
