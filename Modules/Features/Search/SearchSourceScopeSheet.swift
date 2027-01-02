import SwiftUI

struct SearchSourceScopeCapsule: View {
    let title: String
    let isCustom: Bool
    let action: () -> Void

    var body: some View {
        // A filter chip beside 類型 (search 9c), tinted while it narrows the search.
        Button(action: action) {
            SearchFilterChipLabel(title: title)
        }
        .searchFilterChip(isActive: isCustom)
        .accessibilityLabel(localized("搜索範圍"))
        .accessibilityValue(title)
        .searchFilterChipRowHeight()
    }
}

struct SearchSourceScopeSheet: View {
    let enabledSources: [BookSource]
    let onSave: (SearchSourceScope) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var scope: SearchSourceScope
    /// The enabled sources' groups, worked out once as the sheet opens.
    @State private var groups: [SearchSourceScope.Group] = []
    @State private var sourceQuery = ""

    init(
        enabledSources: [BookSource],
        initialScope: SearchSourceScope,
        onSave: @escaping (SearchSourceScope) -> Void
    ) {
        self.enabledSources = enabledSources
        self.onSave = onSave
        _scope = State(initialValue: initialScope)
    }

    var body: some View {
        NavigationStack {
            GroupedList {
                Section(localized("搜索範圍")) {
                    Picker(localized("搜索範圍"), selection: $scope.mode) {
                        Text(localized("全部來源配置")).tag(SearchSourceScope.Mode.all)
                        Text(localized("自選來源配置")).tag(SearchSourceScope.Mode.custom)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(DSColor.surface)
                }

                if scope.mode == .custom {
                    quickSelectionSection
                    groupSection
                    sourceSection
                }
            }
            .softScrollEdges()
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(PageBackgroundView(scope: .search).ignoresSafeArea())
            .pageBackgroundToolbar(for: .search)
            .navigationTitle(localized("搜索範圍"))
            .toolbarTitleDisplayMode(.inline)
            .searchable(text: $sourceQuery, prompt: localized("搜索來源配置"))
            // The picks are confirmed with ✓, often right after searching for a source.
            .keepsToolbarWhileSearching()
            .onAppear {
                groups = SearchSourceScope.groups(of: enabledSources, keeping: scope.selectedGroups)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        BarButtonLabel(localized("取消"), systemImage: "xmark")
                            .accessibilityHidden(true)
                    }
                    .accessibilityLabel(localized("取消"))
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        saveAndDismiss()
                    } label: {
                        BarButtonLabel(localized("完成"), systemImage: "checkmark")
                            .accessibilityHidden(true)
                    }
                    .disabled(!canSave)
                    .accessibilityLabel(localized("完成"))
                }
            }
        }
    }

    private var quickSelectionSection: some View {
        Section(localized("快速選擇")) {
            Button(localized("全選")) {
                scope.selectedSourceURLs = Set(enabledSources.compactMap { source in
                    let key = SearchSourceScope.sourceKey(for: source)
                    return key.isEmpty ? nil : key
                })
            }
            .listRowBackground(DSColor.surface)

            Button(localized("清除")) {
                scope.selectedSourceURLs.removeAll()
                scope.selectedGroups.removeAll()
            }
            .listRowBackground(DSColor.surface)
        }
    }

    @ViewBuilder
    private var groupSection: some View {
        let groups = filteredGroups
        if !groups.isEmpty {
            Section {
                ForEach(groups) { group in
                    groupRow(group)
                }
            } header: {
                Text(localized("分組"))
            } footer: {
                Text(localized("之後加入所選分組的來源配置也會一起搜索。"))
                    .dsSectionFooter()
            }
        }
    }

    private func groupRow(_ group: SearchSourceScope.Group) -> some View {
        let count = String(format: localized("%d 個來源配置"), group.count)
        let isSelected = scope.selectedGroups.contains(group.name)

        return Button {
            if isSelected {
                scope.selectedGroups.remove(group.name)
            } else {
                scope.selectedGroups.insert(group.name)
            }
        } label: {
            SearchScopeRowLabel(title: group.name, subtitle: count, isSelected: isSelected)
        }
        .listRowBackground(DSColor.surface)
        .accessibilityLabel(group.name)
        .accessibilityValue([count, localized(isSelected ? "已選取" : "未選取")].joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var sourceSection: some View {
        Section {
            if enabledSources.isEmpty {
                ContentUnavailableView {
                    UnavailableLabel(localized("尚未設置來源配置"), systemImage: "exclamationmark.triangle")
                }
                .listRowBackground(Color.clear)
            } else if filteredSources.isEmpty {
                UnavailableSearchView(text: sourceQuery)
                    .listRowBackground(Color.clear)
            } else {
                ForEach(filteredSources) { source in
                    sourceRow(source)
                }
            }
        } header: {
            Text(localized("來源配置"))
        } footer: {
            if !canSave {
                Text(localized("請至少選擇一個可用來源配置"))
                    .dsSectionFooter(color: DSColor.destructive)
            }
        }
    }

    private func sourceRow(_ source: BookSource) -> some View {
        let isSelected = scope.selects(source)

        return Button {
            scope.toggle(source, among: enabledSources)
        } label: {
            SearchScopeRowLabel(
                title: source.bookSourceName, subtitle: source.bookSourceUrl, isSelected: isSelected)
        }
        .listRowBackground(DSColor.surface)
        .accessibilityLabel(source.bookSourceName)
        .accessibilityValue(localized(isSelected ? "已選取" : "未選取"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var trimmedSourceQuery: String {
        sourceQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredGroups: [SearchSourceScope.Group] {
        let query = trimmedSourceQuery
        guard !query.isEmpty else { return groups }
        return groups.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    /// A group's name finds its sources too, so what it holds shows under it.
    private var filteredSources: [BookSource] {
        let query = trimmedSourceQuery
        guard !query.isEmpty else { return enabledSources }
        return enabledSources.filter {
            $0.bookSourceName.localizedCaseInsensitiveContains(query)
                || $0.bookSourceUrl.localizedCaseInsensitiveContains(query)
                || $0.bookSourceGroup.localizedCaseInsensitiveContains(query)
        }
    }

    private var canSave: Bool {
        scope.mode == .all || enabledSources.contains(where: scope.selects)
    }

    private func saveAndDismiss() {
        var saved = SearchSourceScope.all
        if scope.mode == .custom {
            saved = scope
            // Sources that are gone or disabled are dropped; a group is kept, since it is live.
            saved.selectedSourceURLs.formIntersection(enabledSources.map(SearchSourceScope.sourceKey))
        }
        onSave(saved)
        dismiss()
    }
}

/// A group or a source in the sheet, with its tick.
private struct SearchScopeRowLabel: View {
    let title: String
    let subtitle: String
    let isSelected: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DSSpacing.md) {
            VStack(alignment: .leading, spacing: DSSpacing.xs) {
                Text(title)
                    .font(DSFont.body)
                    .foregroundStyle(DSColor.textPrimary)
                Text(subtitle)
                    .font(DSFont.caption)
                    .foregroundStyle(DSColor.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: DSSpacing.sm)
            if isSelected {
                Label(localized("已選取"), systemImage: "checkmark")
                    .font(DSFont.caption)
                    .foregroundStyle(DSColor.accent)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
    }
}

private let searchSourceScopePreviewSources: [BookSource] = {
    var first = BookSource()
    first.bookSourceName = "示例來源配置 A"
    first.bookSourceUrl = "https://source-a.example"
    first.bookSourceGroup = "小說"
    var second = BookSource()
    second.bookSourceName = "示例來源配置 B"
    second.bookSourceUrl = "https://source-b.example"
    return [first, second]
}()

#Preview("搜索範圍") {
    SearchSourceScopeSheet(
        enabledSources: searchSourceScopePreviewSources,
        initialScope: SearchSourceScope(
            mode: .custom,
            selectedSourceURLs: ["https://source-b.example"],
            selectedGroups: ["小說"]
        ),
        onSave: { _ in }
    )
}
