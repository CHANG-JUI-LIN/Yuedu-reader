import SwiftUI

// MARK: - Book Source List (Legado Style)

/// Always pushed, never a sheet (CLAUDE.md): it has no navigation stack and no close button of
/// its own; the pushing stack's back button leaves it.
struct BookSourceListView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Not observed: everything the screen draws from the library comes from `model`, which
    /// rebuilds once per library change instead of once per render.
    private let store: BookSourceStore
    @StateObject private var model: BookSourceManagementModel
    @Bindable private var gs = GlobalSettings.shared
    @State private var editingSource: BookSource? = nil
    /// 新增來源配置: the 「+」, the empty state's import and 粘貼源 (`BookSourceAddFlow`).
    @StateObject private var addFlow: BookSourceAddFlow
    /// This screen's own outcomes (grouping, copying, deleting); the add flow shows its own.
    @State private var importError: String? = nil
    @State private var importSuccess: String? = nil
    @State private var loginSource: BookSource? = nil
    @State private var variableEditingSource: BookSource? = nil

    @State private var showDeleteConfirm = false
    @State private var showMoreMenu = false
    @State private var showSourceCheck = false
    /// The sources a 書源驗證 options sheet was opened for, frozen when it was opened and
    /// handed to the sheet as its item. The sheet used to read a separate `@State` array
    /// that `body` never read, so SwiftUI built the sheet from the previous render's
    /// snapshot — the first time, an empty array: 「將對 0 個書源」 and a disabled 開始驗證.
    @State private var pendingCheck: PendingSourceCheck? = nil
    /// Set by 開始驗證; the run starts once the options sheet has fully dismissed.
    @State private var confirmedCheck: ConfirmedSourceCheck? = nil
    @State private var showGroupByDomainConfirm = false
    // Shared instance so a check keeps running in the background after this screen is dismissed.
    @ObservedObject private var healthChecker: BookSourceHealthChecker
    @State private var checkToast: String? = nil
    @State private var showDisclaimer = false
    /// Pending 重命名分組 / 移動到新分組 text entry, plus its draft name.
    @State private var groupNaming: PendingGroupNaming? = nil
    @State private var groupNameText = ""
    /// Group the 刪除該分組 confirmation is about to delete.
    @State private var deletingGroup: PendingGroupAction? = nil
    /// Pending 移動到分組 / 合併到其他分組 pick, shown as a searchable group list.
    @State private var groupPicking: PendingGroupPick? = nil
    @State private var showsMenuChooser = false
    @State private var menuSequence = DismissalSequencedPresentation<MenuAction>()
    /// Source shown in the read-only 查看詳情 sheet.
    @State private var infoSource: BookSource? = nil
    /// 匯出 payload waiting for this screen's first-level share sheet. Book-source
    /// management is pushed before iOS 18, so this sheet is a first-level
    /// presentation. See `MenuShareLinkPresentationPolicy`.
    @State private var pendingExport: PendingShareExport<BookSourceExportFile>? = nil

    /// `store` and `healthChecker` are injectable so scale tests can drive a
    /// 50,000-source library without touching the user's own.
    init(
        store: BookSourceStore = .shared,
        healthChecker: BookSourceHealthChecker? = nil
    ) {
        let healthChecker = healthChecker ?? .shared
        self.store = store
        _addFlow = StateObject(wrappedValue: BookSourceAddFlow(store: store))
        _healthChecker = ObservedObject(wrappedValue: healthChecker)
        _model = StateObject(
            wrappedValue: BookSourceManagementModel(store: store, healthChecker: healthChecker))
    }

    /// What 書源驗證 runs on: the selection, or every enabled source when nothing is selected.
    private var checkSources: [BookSource] {
        model.selectedIDs.isEmpty ? store.sources.filter { $0.enabled } : selectedSources
    }

    private struct PendingSourceCheck: Identifiable {
        let id = UUID()
        let sources: [BookSource]
    }

    private struct ConfirmedSourceCheck {
        let policy: BookSourceCheckPolicy
        let sources: [BookSource]
    }

    /// A group snapshot frozen at the moment its menu item was tapped, so the delete alert
    /// acts on exactly what the user saw — the live list can be re-grouped by the very edit
    /// they are confirming.
    private struct PendingGroupAction: Identifiable {
        let id: String
        let name: String
        let sourceIds: Set<UUID>
    }

    /// A pending 移動到分組 / 合併到其他分組, frozen when its menu row was tapped so the sheet
    /// acts on exactly what the user saw — the live list can be re-grouped by the very edit
    /// being made (same contract as `PendingGroupAction`).
    private struct PendingGroupPick: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let sourceIds: Set<UUID>
        /// The group these sources leave; empty when they only join one.
        let leaving: String
        let candidates: [BookSourceGroupCandidate]
        /// The groups the sheet must not offer to re-create — see the sheet's `excluded`.
        let excluded: Set<String>
        let defaultGroupTitle: String?
        let allowsNewGroup: Bool
        /// One 移出分組「…」 row each — see `BookSourceRowGroupScope.several`.
        var leavableGroups: [String] = []
        /// The 選取 selection: each source leaves its own group (`BookSourceStore.moveToGroup`),
        /// not the one `leaving` names.
        var leavesOwnGroups = false
        /// 合併到其他分組: the whole group goes, not one source of it.
        var movesWholeGroup = false
    }

    /// A pending group-name entry — 重命名分組 for a whole group, or 移動到新分組 for one
    /// source. Both write the same field through `applyGroupName`, so they share one alert.
    private struct PendingGroupNaming: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let sourceIds: Set<UUID>
        /// The group the typed name replaces; empty when it only joins.
        let leaving: String
        /// The name the entry must differ from to be worth writing.
        let currentName: String
        /// 重命名分組: the whole group takes the name, not one source of it.
        var renamesWholeGroup = false
    }

    /// Legado keeps sources with an empty `bookSourceGroup` in a built-in default group;
    /// mirror that instead of scattering them as bare rows.
    private var defaultGroupName: String {
        model.defaultGroupName
    }

    var body: some View {
        AdaptiveSheetContainer(maxWidth: DSLayout.readableWideWidth) {
                if model.libraryIsUnread {
                    BookSourceLibraryUnreadView { store.whenRead { _ in } }
                } else if model.counts.total == 0 {
                    emptyView
                } else {
                    sourceList
                }
            }
            // While searching, 選取's toolbar stays at the bottom under the keyboard, as in 郵件
            // and 檔案 (maintainer, 2026-12-12). Carried up by SwiftUI's keyboard avoidance it
            // came down about 0.25 s after the keyboard on iOS 27.2 (FB-303 follow-up). The
            // list keeps its rows above the keyboard itself (`HostedCollectionList`).
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .background(PageBackgroundView(scope: .settings).ignoresSafeArea())
            // How many are selected, once any is: 刪除 also takes those a search has hidden.
            .navigationTitle(
                model.selectedIDs.isEmpty
                    ? localized("來源配置管理")
                    : String(format: localized("已選 %d 個"), model.selectedIDs.count))
            .toolbarTitleDisplayMode(.inline)
            .pageBackgroundToolbar(for: .settings)
            // Configuration, pushed from 設定 and 資源庫: the tab bar steps aside
            // (maintainer, 2026-10-16). Everything it opens is a sheet.
            .hidesRootTabBar(hasBottomBar: true)
            .searchable(
                text: $model.searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: localized("搜索來源配置")
            )
            // 全選 takes what the search found.
            .keepsToolbarWhileSearching(model.isSelecting)
            .toolbar { toolbar }
            .sheet(isPresented: $showsMenuChooser, onDismiss: {
                if let action = menuSequence.consumeAfterDismissal() { perform(action) }
            }) {
                AdaptiveSheetContainer(maxWidth: DSLayout.readableCompactWidth) {
                    DismissalSequencedActionChooser(
                        title: localized("更多"),
                        actions: chooserActions,
                        onSelect: { menuSequence.select($0) }
                    )
                }
            }
            .bookSourceAddFlow(addFlow)
            .sheet(item: $pendingExport) { export in
                ShareExportSheet(export: export)
            }
            .sheet(item: $infoSource) { src in
                AdaptiveSheetContainer(maxWidth: DSLayout.readablePanelWidth) {
                    BookSourceInfoSheet(
                        source: src, validation: healthChecker.healthById[src.id])
                }
            }
            .sheet(item: $editingSource) { src in
                AdaptiveSheetContainer(maxWidth: DSLayout.readableExpandedWidth) {
                    BookSourceEditView(source: src) { updated in
                        try store.update(updated)
                    }
                }
            }
            .sheet(item: $loginSource) { src in
                BookSourceLoginSheet(source: src) { loginSource = nil }
            }
            .sheet(item: $groupPicking) { pick in
                AdaptiveSheetContainer(maxWidth: DSLayout.readableCompactWidth) {
                    BookSourceGroupPickerSheet(
                        title: pick.title,
                        subtitle: pick.subtitle,
                        candidates: pick.candidates,
                        excluded: pick.excluded,
                        defaultGroupTitle: pick.defaultGroupTitle,
                        defaultGroupName: defaultGroupName,
                        allowsNewGroup: pick.allowsNewGroup,
                        leavableGroups: pick.leavableGroups,
                        onLeave: { group in
                            applyGroupName(defaultGroupName, leaving: group, to: pick.sourceIds)
                        },
                        onSelect: { name in
                            if pick.leavesOwnGroups {
                                moveSelected(pick.sourceIds, toGroup: name)
                            } else {
                                applyGroupName(name, leaving: pick.leaving, to: pick.sourceIds,
                                               wholeGroup: pick.movesWholeGroup)
                            }
                        }
                    )
                }
            }
            .sheet(item: $variableEditingSource) { src in
                AdaptiveSheetContainer(maxWidth: DSLayout.readablePanelWidth) {
                    RuntimeVariableEditorView(
                        title: localized("設置源變量"),
                        comment: SourceVariableEditing.comment(source: src),
                        initialValue: SourceVariableEditing.currentValue(for: src)
                    ) { newValue in
                        SourceVariableEditing.save(newValue, for: src)
                        return nil
                    }
                }
            }
            // Start (and open the results sheet) only AFTER the options sheet has fully
            // dismissed — presenting a second sheet on the same frame as the first dismisses
            // is unreliable in SwiftUI.
            .sheet(item: $pendingCheck, onDismiss: startConfirmedCheck) { pending in
                AdaptiveSheetContainer(maxWidth: DSLayout.readablePanelWidth) {
                    BookSourceCheckOptionsView(
                        sourceCount: pending.sources.count,
                        initialPolicy: healthChecker.policy
                    ) { policy in
                        confirmedCheck = ConfirmedSourceCheck(policy: policy, sources: pending.sources)
                    }
                }
            }
            .sheet(isPresented: $showSourceCheck) {
                BookSourceCheckView(checker: healthChecker)
            }
            .alert(
                localized("按域名分組"),
                isPresented: $showGroupByDomainConfirm
            ) {
                Button(localized("取消"), role: .cancel) {}
                Button(localized("確定")) {
                    let changed = store.groupByDomain()
                    importSuccess =
                        String(format: localized("已按域名分組 %d 個來源配置"), changed)
                }
            } message: {
                Text(localized("按域名分組將覆蓋現有分組，確定繼續？"))
            }
            .alert(localized("確認刪除"), isPresented: $showDeleteConfirm) {
                Button(localized("取消"), role: .cancel) {}
                Button(localized("刪除"), role: .destructive) {
                    deleteSelected()
                }
            } message: {
                Text(
                    String(
                        format: localized("確定要刪除選中的 %d 個來源配置嗎？"),
                        model.selectedIDs.count))
            }
            .alert(
                groupNaming?.title ?? localized("分組名稱"),
                isPresented: Binding(
                    get: { groupNaming != nil },
                    set: { if !$0 { groupNaming = nil } }
                )
            ) {
                TextField(localized("分組名稱"), text: $groupNameText)
                Button(localized("取消"), role: .cancel) { groupNaming = nil }
                Button(localized("確定")) { commitGroupNaming() }
            } message: {
                if let pending = groupNaming {
                    Text(pending.subtitle)
                }
            }
            .alert(
                localized("刪除該分組"),
                isPresented: Binding(
                    get: { deletingGroup != nil },
                    set: { if !$0 { deletingGroup = nil } }
                )
            ) {
                Button(localized("取消"), role: .cancel) { deletingGroup = nil }
                Button(localized("刪除"), role: .destructive) {
                    if let pending = deletingGroup { deleteGroup(pending) }
                    deletingGroup = nil
                }
            } message: {
                if let pending = deletingGroup {
                    Text(
                        String(
                            format: localized("確定要刪除分組「%1$@」及其中的 %2$d 個來源配置嗎？"),
                            pending.name, pending.sourceIds.count))
                }
            }
            .alert(
                messageAlertTitle,
                isPresented: Binding(
                    get: { importError != nil || importSuccess != nil || checkToast != nil },
                    set: { isPresented in
                        if !isPresented {
                            importError = nil
                            importSuccess = nil
                            checkToast = nil
                        }
                    }
                )
            ) {
                Button(localized("確定"), role: .cancel) {}
            } message: {
                Text(importError ?? importSuccess ?? checkToast ?? "")
            }
            .overlay(alignment: .top) {
                // The animation sits on a container around the `if`, scoped to the
                // capsule: declared on the list it would animate every row too, and
                // declared on the capsule it could not animate its own arrival.
                ZStack {
                    if healthChecker.isRunning {
                        // Brings back the check's sheet once it was closed: its progress and
                        // its stop button are there, and nowhere else.
                        Button {
                            showSourceCheck = true
                        } label: {
                            HStack(spacing: DSSpacing.sm) {
                                ProgressView().scaleEffect(0.8)
                                Text(localized("驗證中…"))
                                    .font(DSFont.caption)
                                    .foregroundStyle(DSColor.textOnAccent)
                            }
                            .padding(.horizontal, DSSpacing.lg)
                            .padding(.vertical, DSSpacing.sm)
                            .background(DSColor.accent.opacity(0.9))
                            .clipShape(Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(localized("驗證中…"))
                        .accessibilityHint(localized("打開來源配置驗證"))
                        .padding(.top, DSSpacing.sm)
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .move(edge: .top).combined(with: .opacity)
                        )
                    }
                }
                .animation(DSAnimation.standard, value: healthChecker.isRunning)
            }
            .fullScreenCover(isPresented: $showDisclaimer) {
                SourceDisclaimerView {
                    gs.sourceDisclaimerAccepted = true
                    showDisclaimer = false
                }
            }
            .onAppear {
                if !gs.sourceDisclaimerAccepted {
                    showDisclaimer = true
                }
            }

    }

    // MARK: - Source List

    /// Rows are built only while on screen — see `HostedCollectionList` for why this is not
    /// a SwiftUI `List` any more. The rows themselves are unchanged SwiftUI views.
    private var sourceList: some View {
        let rowActions = self.rowActions
        let groupActions = self.groupActions
        return HostedCollectionList(
            items: model.items,
            contentVersion: model.contentVersion,
            animatesItemChanges: model.animatesItemChange,
            scrollRequest: model.scrollRequest,
            showsSeparator: { item in
                if case .source = item { return true }
                return false
            },
            // Every row wears the 毛玻璃／分組卡片／透明度 surface across the whole cell, like
            // a `List` row's `interfaceSectionSurface()`. The header stays clear:
            // the page buttons paint their own.
            drawsCellSurface: { $0 != .header },
            selection: model.isSelecting ? rowSelection : nil,
            startsCard: { [model] item in
                switch item {
                case .header, .group: return true
                // The flat list and a search have no group rows: their sources are one card.
                case .source: return item == model.firstListedItem
                }
            }
        ) { item in
            switch item {
            case .header:
                SourceValidationListHeader(
                    counts: model.counts,
                    filter: $model.filter,
                    grouped: $gs.bookSourceListGrouped
                )
            case .group(let id):
                if let group = model.group(id) {
                    BookSourceGroupHeaderRow(
                        group: group,
                        expanded: model.isExpanded(id),
                        actions: groupActions
                    )
                    .padding(.leading, DSSpacing.lg)
                    .padding(.trailing, DSSpacing.xs)
                }
            case .source(let id, let groupID):
                if let source = model.source(for: id) {
                    BookSourceRow(
                        source: source,
                        isSelecting: model.isSelecting,
                        isSelected: model.isSelected(id),
                        pin: model.pin(for: id),
                        health: healthChecker.healthById[id],
                        groupScope: model.groupScope(of: id, listedUnder: groupID),
                        actions: rowActions
                    )
                }
            }
        }
        // Scroll under the navigation and search bars, and 選取's toolbar, like a `List` does;
        // the collection view insets its content by the safe area it now overlaps.
        .hostedListRunsUnderBars()
    }

    private var rowSelection: HostedCollectionListSelection<BookSourceManagementModel.Item> {
        HostedCollectionListSelection(
            canSelect: { item in
                if case .source = item { return true }
                return false
            },
            isSelected: { item in
                if case .source(let id, _) = item { return model.isSelected(id) }
                return false
            },
            setSelected: { item, selected in
                if case .source(let id, _) = item { model.setSelected(id, selected) }
            }
        )
    }

    // MARK: - Row & Group Actions

    /// Built once per body evaluation and shared by every row, so constructing a row costs
    /// a handful of closure retains instead of reaching back into this view's state.
    private var rowActions: BookSourceRowActions {
        BookSourceRowActions(
            toggleSelection: { self.model.toggleSelection($0) },
            toggleEnabled: { self.store.toggle(id: $0) },
            showInfo: { self.infoSource = $0 },
            test: { self.presentCheckOptions(for: [$0]) },
            edit: { self.editingSource = $0 },
            copyJSON: { self.copySourceJSON($0) },
            export: { self.pendingExport = $0 },
            login: { self.loginSource = $0 },
            editVariables: { self.variableEditingSource = $0 },
            leaveGroup: { group, source in
                self.applyGroupName(self.defaultGroupName, leaving: group, to: [source.id])
            },
            pickGroup: { self.beginPickingGroup(for: $0, scope: $1) },
            moveToNewGroup: { self.beginMovingToNewGroup($0, scope: $1) },
            pinToTop: { self.pinSourceToTop($0) },
            pinToBottom: { self.pinSourceToBottom($0) },
            unpin: { self.unpinSource($0, announcement: $1) },
            delete: { source in
                self.model.deselect([source.id])
                self.store.delete(id: source.id)
            }
        )
    }

    private var groupActions: BookSourceGroupActions {
        BookSourceGroupActions(
            toggleExpansion: { self.model.toggleExpansion($0) },
            rename: { self.beginRenamingGroup($0) },
            pickMergeTarget: { self.beginPickingMergeTarget(for: $0) },
            setEnabled: { self.store.setEnabledByUser(ids: $0, enabled: $1) },
            select: { self.model.select($0) },
            copyToPasteboard: { self.copyGroupToPasteboard($0) },
            export: { self.pendingExport = $0 },
            delete: { group in
                self.deletingGroup = PendingGroupAction(
                    id: group.id, name: group.name, sourceIds: group.sourceIds)
            },
            resolveSources: { self.model.sources(for: $0) }
        )
    }

    // MARK: - Group Operations

    /// The stored group a header's 重命名分組 / 合併到其他分組 act on: its name, or nothing for
    /// 默認分組, whose members have no group.
    private func storedGroup(of group: BookSourceRowGroup) -> String {
        group.id == BookSourceRowGroup.defaultGroupID ? "" : group.name
    }

    private func beginRenamingGroup(_ group: BookSourceRowGroup) {
        // 默認分組 is a display-only label for sources with no group, so the field starts
        // empty rather than pre-filled with a name that was never stored.
        groupNameText = storedGroup(of: group)
        groupNaming = PendingGroupNaming(
            id: group.id,
            title: localized("重命名分組"),
            subtitle: String(
                format: localized("%1$@ · %2$d 個來源配置"), group.name, group.sourceIDs.count),
            sourceIds: group.sourceIds,
            leaving: storedGroup(of: group),
            currentName: group.name,
            renamesWholeGroup: true
        )
    }

    /// 移動到分組 ▸ 新增分組… — typing an existing group's name merges the source into it,
    /// so this doubles as "move somewhere not in the list". A source with no one group to
    /// leave only joins the typed one (加入分組).
    private func beginMovingToNewGroup(_ source: BookSource, scope: BookSourceRowGroupScope) {
        let leaving: String
        let title: String
        switch scope {
        case .leaving(let group):
            leaving = group
            title = localized("移動到新分組")
        case .several:
            leaving = ""
            title = localized("加入分組")
        }
        groupNameText = ""
        groupNaming = PendingGroupNaming(
            id: source.id.uuidString,
            title: title,
            subtitle: source.bookSourceName.isEmpty
                ? localized("未命名來源配置") : source.bookSourceName,
            sourceIds: [source.id],
            leaving: leaving,
            currentName: leaving
        )
    }

    private func commitGroupNaming() {
        guard let pending = groupNaming else { return }
        groupNaming = nil
        let trimmed = groupNameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != pending.currentName else { return }
        applyGroupName(trimmed, leaving: pending.leaving, to: pending.sourceIds,
                       wholeGroup: pending.renamesWholeGroup)
    }

    /// 移動到分組 for one source — opens the searchable group list. It moves the source out
    /// of the group its row is listed under; a source listed under none of its several groups
    /// joins the picked one instead and picks which to leave (`BookSourceRowGroupScope`).
    private func beginPickingGroup(for source: BookSource, scope: BookSourceRowGroupScope) {
        let subtitle = source.bookSourceName.isEmpty
            ? localized("未命名來源配置") : source.bookSourceName
        switch scope {
        case .leaving(let group):
            groupPicking = PendingGroupPick(
                id: source.id.uuidString,
                title: localized("移動到分組"),
                subtitle: subtitle,
                sourceIds: [source.id],
                leaving: group,
                candidates: groupCandidates(excluding: [group]),
                excluded: [group],
                // Only a source that has a group can leave it.
                defaultGroupTitle: group.isEmpty ? nil : localized("移出分組"),
                allowsNewGroup: true
            )
        case .several(let groups):
            let held = Set(groups)
            groupPicking = PendingGroupPick(
                id: source.id.uuidString,
                title: localized("加入分組"),
                subtitle: subtitle,
                sourceIds: [source.id],
                leaving: "",
                candidates: groupCandidates(excluding: held),
                excluded: held,
                defaultGroupTitle: nil,
                allowsNewGroup: true,
                leavableGroups: groups
            )
        }
    }

    /// 移動到分組 for the 選取 selection (FB-191, FB-209).
    private func beginPickingGroupForSelection() {
        let selected = model.selectedIDs
        let ownGroups = Set(store.sources.lazy.filter { selected.contains($0.id) }.map(\.onlyGroup))
        // One group they all are in is no destination.
        let shared = ownGroups.count == 1 ? ownGroups.first.flatMap { $0 } : nil
        let excluded = Set([shared].compactMap { $0 })
        groupPicking = PendingGroupPick(
            id: "selection",
            title: localized("移動到分組"),
            subtitle: String(format: localized("%d 個來源配置"), selected.count),
            sourceIds: selected,
            leaving: "",
            candidates: groupCandidates(excluding: excluded),
            excluded: excluded,
            defaultGroupTitle: ownGroups.contains { $0 != nil } ? localized("移出分組") : nil,
            allowsNewGroup: true,
            leavesOwnGroups: true
        )
    }

    private func moveSelected(_ ids: Set<UUID>, toGroup name: String) {
        model.animateNextLibraryChange()
        store.moveToGroup(name == defaultGroupName ? "" : name, ids: ids)
    }

    /// 合併到其他分組 for a whole group — the same sheet, minus 新增分組 (重命名分組 covers
    /// moving a group to a name that doesn't exist yet).
    private func beginPickingMergeTarget(for group: BookSourceRowGroup) {
        let leaving = storedGroup(of: group)
        groupPicking = PendingGroupPick(
            id: group.id,
            title: localized("合併到其他分組"),
            subtitle: String(
                format: localized("%1$@ · %2$d 個來源配置"), group.name, group.sourceIDs.count),
            sourceIds: group.sourceIds,
            leaving: leaving,
            candidates: groupCandidates(excluding: [leaving]),
            excluded: [leaving],
            defaultGroupTitle: leaving.isEmpty ? nil : defaultGroupName,
            allowsNewGroup: false,
            movesWholeGroup: true
        )
    }

    private func groupCandidates(excluding excluded: Set<String>) -> [BookSourceGroupCandidate] {
        store.groupCounts(excluding: excluded).map {
            BookSourceGroupCandidate(name: $0.name, count: $0.count)
        }
    }

    /// Single write path for 重命名分組, 合併到其他分組, 移動到分組, 加入分組 and 移出分組: the
    /// sources leave `old` and join `name`, keeping their other groups. The built-in default
    /// group has no stored name, so landing there means leaving `old` and joining nothing.
    ///
    /// With `wholeGroup`, a search scope that holds `old` follows it to `name`.
    private func applyGroupName(_ name: String, leaving old: String, to ids: Set<UUID>,
                                wholeGroup: Bool = false) {
        let new = name == defaultGroupName ? "" : name
        model.animateNextLibraryChange()
        store.replaceGroup(old, with: new, ids: ids)
        if wholeGroup {
            SearchSourceScopeStore.shared.groupRenamed(old, to: new, in: store.sources)
        }
    }

    private func copyGroupToPasteboard(_ group: BookSourceRowGroup) {
        let json = store.exportToJSON(ids: group.sourceIDs)
        PlatformPasteboard.string = json
        importSuccess = String(
            format: localized("已複製 %d 個來源配置到剪貼簿"), group.sourceIDs.count)
    }

    private func deleteGroup(_ pending: PendingGroupAction) {
        model.deselect(pending.sourceIds)
        model.animateNextLibraryChange()
        // Discard the removed count explicitly: the result is only for callers that report it.
        _ = store.delete(ids: pending.sourceIds)
    }

    // MARK: - Toolbar

    /// 新增 and ••• ; while selecting, 全選 and done, with the selection's actions in a bottom
    /// bar — 書架's 選取 layout.
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if model.isSelecting {
            // 全選 is scoped to the current page — 全部／抓取異常／正文異常 plus the search text:
            // on 抓取異常 it used to select the whole library, one tap away from deleting it.
            // Its own pill via the prominent + clear-tint trick so it doesn't merge with done.
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    model.toggleSelectAll()
                } label: {
                    Text(localized(model.isPageFullySelected ? "全不選" : "全選"))
                        .font(DSFont.subheadline.weight(.medium))
                        .foregroundStyle(DSColor.textPrimary)
                }
                .buttonStyle(.borderedProminent)
                .tint(.clear)
                .accessibilityValue("\(model.pageSelectedCount)/\(model.pageCount)")
                .accessibilityIdentifier("sources.selectAll")
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    model.endSelecting()
                } label: {
                    BarButtonLabel(localized("完成"), systemImage: "checkmark")
                        .font(DSFont.toolbarIcon)
                }
                .accessibilityLabel(localized("完成"))
            }
            selectionToolbar
        } else {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                BookSourceAddToolbarControl(flow: addFlow)
                optionsMenu
            }
        }
    }

    @ToolbarContentBuilder
    private var selectionToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .bottomBar) {
            Button(role: .destructive) {
                showDeleteConfirm = true
            } label: {
                Image(systemName: "trash")
            }
            .tint(.red)
            .disabled(model.selectedIDs.isEmpty)
            .accessibilityLabel(localized("刪除"))
            Spacer()
            Button { beginPickingGroupForSelection() } label: {
                ToolbarTitleAndIconLabel(
                    title: localized("移動到分組"), systemImage: "folder",
                    width: DSLayout.sourceMoveToGroupLabelWidth)
            }
            .disabled(model.selectedIDs.isEmpty)
            .accessibilityLabel(localized("移動到分組"))
        }
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .bottomBar)
        }
        #endif
        ToolbarItem(placement: .bottomBar) {
            selectionMenu
                .disabled(model.selectedIDs.isEmpty)
                .accessibilityLabel(localized("更多"))
        }
    }

    /// Several of these open a sheet or an alert — see `menuOrChooser`.
    private var optionsMenu: some View {
        menuOrChooser {
            optionButton(.select)
            Divider()
            optionButton(.enableAll)
            optionButton(.disableAll)
            Divider()
            Menu {
                BookSourceExportShareLink(
                    label: OptionAction.exportAll.title,
                    filenameLabel: localized("全部來源配置"),
                    sources: { [store] in store.sources },
                    onHandoff: { pendingExport = $0 }
                )
                Divider()
                optionButton(.copyAll)
            } label: {
                Label(localized("匯出"), systemImage: "square.and.arrow.up")
            }
            .disabled(!isEnabled(.exportAll))
            Divider()
            optionButton(.check)
            Divider()
            optionButton(.groupByDomain)
            optionButton(.paste)
        }
        .accessibilityLabel(localized("更多"))
    }

    private func optionButton(_ action: OptionAction) -> some View {
        Button { perform(.option(action)) } label: {
            Label(action.title, systemImage: action.systemImage)
        }
        .disabled(!isEnabled(action))
    }

    private func isEnabled(_ action: OptionAction) -> Bool {
        switch action {
        case .select, .exportAll, .copyAll: model.counts.total > 0
        // It checks the enabled sources: with none it had nothing to open and did nothing.
        case .check: model.counts.enabled > 0
        case .enableAll, .disableAll, .groupByDomain, .paste: true
        }
    }

    /// 更多 as a menu, or a chooser before iOS 18: iOS 17 can drop a sheet or an alert asked
    /// for while a menu is still closing (`MenuModalPresentationPolicy`), so there the action
    /// runs once the chooser is gone.
    @ViewBuilder
    private func menuOrChooser(@ViewBuilder _ content: () -> some View) -> some View {
        if MenuModalPresentationPolicy.requiresDismissalSequencedChooser {
            Button {
                menuSequence.cancel()
                showsMenuChooser = true
            } label: {
                Image(systemName: "ellipsis")
            }
        } else {
            Menu(content: content) { Image(systemName: "ellipsis") }
        }
    }

    /// What the chooser lists: the menu of the mode the page is in.
    private var chooserActions: [DismissalSequencedAction<MenuAction>] {
        if model.isSelecting {
            SelectionAction.allCases.map {
                DismissalSequencedAction(route: .selection($0), title: $0.title, systemImage: $0.systemImage)
            }
        } else {
            OptionAction.allCases.map {
                DismissalSequencedAction(
                    route: .option($0), title: $0.title, systemImage: $0.systemImage, isEnabled: isEnabled($0))
            }
        }
    }

    /// The selection's other actions.
    private var selectionMenu: some View {
        menuOrChooser {
            ForEach(SelectionAction.allCases, id: \.self) { action in
                if action == .check || action == .export { Divider() }
                if action == .export {
                    BookSourceExportShareLink(
                        label: action.title,
                        filenameLabel: localized("選中來源配置"),
                        sources: { selectedSources },
                        onHandoff: { pendingExport = $0 }
                    )
                } else {
                    Button { perform(.selection(action)) } label: {
                        Label(action.title, systemImage: action.systemImage)
                    }
                }
            }
        }
    }

    private var selectedSources: [BookSource] {
        let selected = model.selectedIDs
        return store.sources.filter { selected.contains($0.id) }
    }

    private func export(_ sources: [BookSource], title: String, filenameLabel: String) {
        let file = BookSourceExportFile(
            filename: BookSourceExportFile.filename(for: filenameLabel), sources: sources)
        pendingExport = PendingShareExport(title: title, name: file.filename, item: file)
    }

    private enum MenuAction: Hashable {
        case option(OptionAction)
        case selection(SelectionAction)
    }

    private enum OptionAction: CaseIterable {
        case select, enableAll, disableAll, exportAll, copyAll, check, groupByDomain, paste

        var title: String {
            switch self {
            case .select: localized("選取")
            case .enableAll: localized("全部啟用")
            case .disableAll: localized("全部停用")
            case .exportAll: localized("匯出全部")
            case .copyAll: localized("複製全部到剪貼簿")
            case .check: localized("來源配置驗證")
            case .groupByDomain: localized("按域名分組")
            case .paste: localized("粘貼源")
            }
        }

        var systemImage: String {
            switch self {
            case .select, .enableAll: "checkmark.circle"
            case .disableAll: "xmark.circle"
            case .exportAll: "square.and.arrow.up"
            case .copyAll: "doc.on.doc.fill"
            case .check: "stethoscope"
            case .groupByDomain: "globe"
            case .paste: "doc.on.clipboard"
            }
        }
    }

    private enum SelectionAction: CaseIterable {
        case enable, disable, check, export, copy

        var title: String {
            switch self {
            case .enable: localized("啟用選中")
            case .disable: localized("停用選中")
            case .check: localized("來源配置驗證")
            case .export: localized("匯出選中")
            case .copy: localized("複製選中到剪貼簿")
            }
        }

        var systemImage: String {
            switch self {
            case .enable: "checkmark.circle"
            case .disable: "xmark.circle"
            case .check: "stethoscope"
            case .export: "square.and.arrow.up"
            case .copy: "doc.on.doc"
            }
        }
    }

    private func perform(_ action: MenuAction) {
        switch action {
        case .option(.select): model.beginSelecting()
        case .option(.enableAll): enableAll()
        case .option(.disableAll): disableAll()
        case .option(.exportAll):
            export(store.sources, title: OptionAction.exportAll.title, filenameLabel: localized("全部來源配置"))
        case .option(.copyAll): copyAllToPasteboard()
        case .option(.groupByDomain): showGroupByDomainConfirm = true
        case .option(.paste): addFlow.pasteFromClipboard()
        case .selection(.enable): enableSelected()
        case .selection(.disable): disableSelected()
        case .selection(.export):
            export(selectedSources, title: SelectionAction.export.title, filenameLabel: localized("選中來源配置"))
        case .selection(.copy): copySelectedToPasteboard()
        case .option(.check), .selection(.check): presentCheckOptions()
        }
    }

    // MARK: - Batch Operations

    private func copySourceJSON(_ source: BookSource) {
        guard let data = try? JSONEncoder().encode(source),
              let str = String(data: data, encoding: .utf8)
        else { return }
        PlatformPasteboard.string = str
        importSuccess = localized("已複製來源配置 JSON")
    }

    // MARK: - Pinning

    /// The row leaves the viewport when it jumps to the other end of a long list, which reads
    /// as "the source disappeared", so pinning and unpinning both scroll the row back into
    /// view and announce the outcome for VoiceOver (the merged row can't show its new
    /// position on its own).
    private func pinSourceToTop(_ source: BookSource) {
        changePin(of: source, announcement: localized("已置頂")) { try store.pinToTop(id: source.id) }
    }

    private func pinSourceToBottom(_ source: BookSource) {
        changePin(of: source, announcement: localized("已置底")) { try store.pinToBottom(id: source.id) }
    }

    private func unpinSource(_ source: BookSource, announcement: String) {
        changePin(of: source, announcement: announcement) { try store.unpin(id: source.id) }
    }

    /// A refused change leaves no animation or scroll waiting for the next one. The model
    /// rebuilds on a later turn, so asking for them after the change is in time for it.
    private func changePin(of source: BookSource, announcement: String, _ change: () throws -> Void) {
        do {
            try change()
        } catch {
            importError = error.localizedDescription
            return
        }
        model.animateNextLibraryChange()
        model.revealAfterNextRebuild(source.id)
        PlatformAccessibility.announce(announcement)
    }

    private func deleteSelected() {
        let idsToDelete = model.selectedIDs
        model.clearSelection()
        store.delete(ids: idsToDelete)
    }

    private func enableSelected() {
        store.setEnabledByUser(ids: model.selectedIDs, enabled: true)
    }

    private func disableSelected() {
        store.setEnabledByUser(ids: model.selectedIDs, enabled: false)
    }

    private func presentCheckOptions() {
        presentCheckOptions(for: checkSources)
    }

    /// 測試書源 for an explicit set — one row's menu, or the toolbar's selection/enabled set.
    private func presentCheckOptions(for sources: [BookSource]) {
        guard !sources.isEmpty else { return }
        confirmedCheck = nil
        pendingCheck = PendingSourceCheck(sources: sources)
    }

    private func startConfirmedCheck() {
        guard let confirmed = confirmedCheck else { return }
        confirmedCheck = nil
        startCheck(with: confirmed.policy, sources: confirmed.sources)
    }

    private func startCheck(with policy: BookSourceCheckPolicy, sources: [BookSource]) {
        guard !sources.isEmpty else { return }
        // One run at a time, as in Legado: the running one is in the sheet.
        guard !healthChecker.isRunning else {
            showSourceCheck = true
            return
        }
        healthChecker.policy = policy
        healthChecker.prepare(sources: sources)
        showSourceCheck = true
        Task {
            await healthChecker.runAll()
            if !showSourceCheck {
                let passed = healthChecker.passedCount
                var msg = String(format: localized("驗證完成：%1$d/%2$d 通過"), passed, healthChecker.items.count)
                if let summary = healthChecker.lastSummary {
                    msg += localized("，") + summary
                }
                checkToast = msg
            }
        }
    }

    private func enableAll() {
        store.setEnabledByUser(ids: Set(store.sources.map(\.id)), enabled: true)
    }

    private func disableAll() {
        store.setEnabledByUser(ids: Set(store.sources.map(\.id)), enabled: false)
    }

    private func copySelectedToPasteboard() {
        let json = store.exportToJSON(ids: Array(model.selectedIDs))
        PlatformPasteboard.string = json
        importSuccess = String(
            format: localized("已複製 %d 個來源配置到剪貼簿"), model.selectedIDs.count)
    }

    private func copyAllToPasteboard() {
        let json = store.exportToJSON()
        PlatformPasteboard.string = json
        importSuccess = String(
            format: localized("已複製全部 %d 個來源配置到剪貼簿"), store.sources.count)
    }

    // MARK: - Empty State
    private var emptyView: some View {
        ContentUnavailableView {
            UnavailableLabel(localized("尚無來源配置"), systemImage: "books.vertical")
        } actions: {
            UnavailableActions {
                Button(localized("匯入來源配置 JSON")) { addFlow.begin(.local) }
                    .buttonStyle(.bordered)
            }
        }
    }

    // MARK: - Utilities
    private var messageAlertTitle: String {
        if importError != nil { return localized("操作失敗") }
        if checkToast != nil { return localized("來源配置驗證") }
        return localized("完成")
    }
}

#Preview {
    NavigationStack {
        BookSourceListView()
    }
    .environmentObject(BookStore())
}
