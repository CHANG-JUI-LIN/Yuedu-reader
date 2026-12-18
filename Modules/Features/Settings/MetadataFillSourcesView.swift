import SwiftUI

/// 設定 → 網路設定 → 資料來源 (Phase 6h): the places 自動補齊書籍資料 asks, as Emby's
/// 中繼資料下載器 (maintainer, 2026-10-15) — each checked or not, dragged into priority order.
/// Every change is saved at once, and the filler starts again with it (`MetadataFillCoordinator`).
/// The list reads and writes the store itself, never a copy: a copy taken when the parent
/// built its link went stale once saved, and the next push showed it (FB-336).
struct MetadataFillSourcesView: View {
    @ObservedObject private var orderStore: MetadataFillOrderStore
    @ObservedObject private var modules: RuleModuleLibrary

    init(orderStore: MetadataFillOrderStore? = nil, modules: RuleModuleLibrary? = nil) {
        self.orderStore = orderStore ?? .shared
        self.modules = modules ?? .shared
    }

    private var moduleIDs: [String] { modules.fillingModules.map(\.id) }

    private var order: MetadataFillOrder { orderStore.order(modules: moduleIDs) }

    private var orderBinding: Binding<MetadataFillOrder> {
        Binding(get: { order }, set: { save($0) })
    }

    var body: some View {
        List {
            Section {
                ForEach(orderBinding.entries) { $entry in
                    Toggle(name(of: entry.place), isOn: $entry.isEnabled)
                        .accessibilityIdentifier("metadataFill.place.\(entry.place.storageKey)")
                        // Reordering without dragging (VoiceOver, Switch Control).
                        .accessibilityAction(named: localized("上移")) { move(entry.place, by: -1) }
                        .accessibilityAction(named: localized("下移")) { move(entry.place, by: 1) }
                }
                .onMove { from, to in
                    var order = order
                    order.entries.move(fromOffsets: from, toOffset: to)
                    save(order)
                }
            } footer: {
                Text(localized("排在前面的先補，只補還空著的欄位；取消勾選不會刪掉已經補上的資料。"))
                    .dsSectionFooter()
            }
            .interfaceSectionSurface()
        }
        // Always arranging, as Emby's list is: the handles are the list's only control.
        .environment(\.editMode, .constant(.active))
        .softScrollEdges()
        .themedAppSurface(for: .settings)
        .navigationTitle(localized("資料來源"))
        .toolbarTitleDisplayMode(.inline)
        .task { await modules.loadIfNeeded() }
    }

    private func save(_ order: MetadataFillOrder) {
        guard order != self.order else { return }
        orderStore.save(order)
    }

    private func name(of place: MetadataFillPlace) -> String {
        switch place {
        case .bookSources: localized("來源配置")
        case .module(let id): modules.installed(id: id)?.module.title ?? id
        }
    }

    private func move(_ place: MetadataFillPlace, by offset: Int) {
        guard let index = order.entries.firstIndex(where: { $0.place == place }) else { return }
        let target = index + offset
        guard order.entries.indices.contains(target) else { return }
        var order = order
        order.entries.swapAt(index, target)
        save(order)
    }
}

#Preview("資料來源") {
    NavigationStack {
        MetadataFillSourcesView(orderStore: MetadataFillOrderStore(defaults: UserDefaults(suiteName: "preview.metadataFill")!),
                                modules: RuleModulePreviewData.library(["每週新書", "書評精選"]))
    }
}
