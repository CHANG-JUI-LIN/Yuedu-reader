import SwiftUI

/// A request to bring one item into view. `serial` distinguishes repeated requests for the same item.
struct HostedCollectionListScrollRequest<Item: Hashable & Sendable>: Equatable {
    let item: Item
    let serial: Int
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
    @ViewBuilder let row: (Item) -> Row

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items, id: \.self) { item in
                        if drawsCellSurface(item) {
                            cell(item).interfaceCardSurface()
                        } else {
                            cell(item)
                        }
                    }
                }
                .animation(animatesItemChanges && !reduceMotion ? DSAnimation.standard : nil, value: items)
            }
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

    private func cell(_ item: Item) -> some View {
        VStack(spacing: 0) {
            row(item)
                .padding(.horizontal, usesSystemMargins(item) ? DSSpacing.lg : 0)
                .padding(.vertical, usesSystemMargins(item) ? DSSpacing.sm : 0)
                .frame(maxWidth: .infinity, alignment: .leading)
            if showsSeparator(item) { Divider().padding(.leading, DSSpacing.lg) }
        }
    }
}

#Preview {
    HostedCollectionList(items: Array(1...200), contentVersion: 0, showsSeparator: { _ in true },
                         usesSystemMargins: { _ in true }) { Text($0, format: .number) }
}
