import SwiftUI

// MARK: - Per-source actions (Legado's explore long-press menu)

/// The actions Legado's explore page offers on a source — 編輯、置頂、登入、搜索、
/// 刷新、刪除, identical across the original, legado-E and MD3 — plus 設置源變量.
/// 探索 shows them on every source in its list; 刷新 only where there is a loaded
/// page to reload.
struct BookSourceActionMenuItems: View {
    let source: BookSource
    let onEdit: () -> Void
    let onPinToTop: () -> Void
    let onLogin: () -> Void
    let onSearch: () -> Void
    let onRefresh: (() -> Void)?
    let onMoveToGroup: () -> Void
    let onSetVariable: () -> Void
    let onDelete: () -> Void

    private var hasLogin: Bool {
        !source.loginUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Button(action: onEdit) {
            Label(localized("編輯"), systemImage: "square.and.pencil")
        }
        Button(action: onPinToTop) {
            Label(localized("置頂"), systemImage: "arrow.up.to.line")
        }
        if hasLogin {
            Button(action: onLogin) {
                Label(localized("登入"), systemImage: "person.crop.circle")
            }
        }
        Button(action: onSearch) {
            Label(localized("搜索"), systemImage: "magnifyingglass")
        }
        if let onRefresh {
            Button(action: onRefresh) {
                Label(localized("刷新"), systemImage: "arrow.clockwise")
            }
        }
        Button(action: onMoveToGroup) {
            Label(localized("移動到分組"), systemImage: "folder")
        }
        Button(action: onSetVariable) {
            Label(localized("設置源變量"), systemImage: "curlybraces")
        }
        Divider()
        Button(role: .destructive, action: onDelete) {
            Label(localized("刪除"), systemImage: "trash")
        }
    }
}

/// A sheet a per-source action opens.
enum BookSourceActionSheet: Identifiable {
    case edit(BookSource)
    case login(BookSource)
    case variable(BookSource)
    /// 移動到分組, out of `leaving`; `candidates` are the groups as they were at the tap.
    case group(BookSource, leaving: String?, candidates: [BookSourceGroupCandidate])

    /// 移動到分組 from a card on `listedGroup`'s page, the group it leaves; on another page the
    /// source leaves its only group.
    @MainActor
    static func movingToGroup(_ source: BookSource, listedIn listedGroup: String?) -> Self {
        let held = Set(BookSourceCheckMarks.groups(in: source.bookSourceGroup))
        return .group(source, leaving: listedGroup ?? source.onlyGroup,
                      candidates: BookSourceStore.shared.groupCounts(excluding: held).map {
                          BookSourceGroupCandidate(name: $0.name, count: $0.count)
                      })
    }

    var id: String {
        switch self {
        case .edit(let source): "edit-\(source.id)"
        case .login(let source): "login-\(source.id)"
        case .variable(let source): "variable-\(source.id)"
        case .group(let source, _, _): "group-\(source.id)"
        }
    }
}

extension View {
    /// Presents the sheets behind `BookSourceActionMenuItems`. 刪除's confirmation is not here: it
    /// hangs off the source's own card (`bookSourceDeleteConfirmation`), so on iOS 26+ its
    /// popover points at the card the long press was on, not the middle of the page.
    func bookSourceActionSheets(sheet: Binding<BookSourceActionSheet?>) -> some View {
        self
            .sheet(item: sheet) { action in
                switch action {
                case .edit(let source):
                    AdaptiveSheetContainer(maxWidth: DSLayout.readableExpandedWidth) {
                        BookSourceEditView(source: source) { updated in
                            try BookSourceStore.shared.update(updated)
                        }
                    }
                case .login(let source):
                    BookSourceLoginSheet(source: source) { sheet.wrappedValue = nil }
                case .variable(let source):
                    AdaptiveSheetContainer(maxWidth: DSLayout.readablePanelWidth) {
                        RuntimeVariableEditorView(
                            title: localized("設置源變量"),
                            comment: SourceVariableEditing.comment(source: source),
                            initialValue: SourceVariableEditing.currentValue(for: source)
                        ) { value in
                            SourceVariableEditing.save(value, for: source)
                            return nil
                        }
                    }
                case .group(let source, let leaving, let candidates):
                    AdaptiveSheetContainer(maxWidth: DSLayout.readableCompactWidth) {
                        BookSourceCardGroupPicker(source: source, leaving: leaving, candidates: candidates)
                    }
                }
            }
    }

    /// `BookSourceActionMenuItems`' 刪除 asks first, on the card of the `source` it was chosen for.
    func bookSourceDeleteConfirmation(for source: BookSource, pendingDeletion: Binding<BookSource?>) -> some View {
        confirmationDialog(
            localized("刪除來源配置"),
            isPresented: Binding(
                get: { pendingDeletion.wrappedValue?.id == source.id },
                set: { if !$0 { pendingDeletion.wrappedValue = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(localized("刪除"), role: .destructive) {
                _ = BookSourceStore.shared.delete(id: source.id)
            }
            Button(localized("取消"), role: .cancel) {}
        } message: {
            Text(source.bookSourceName)
        }
    }
}

/// 移動到分組 from a source's card: 來源配置管理's own list. A source in several groups, on a
/// page of none of them, joins the picked one and keeps the rest, as its row there does.
private struct BookSourceCardGroupPicker: View {
    let source: BookSource
    let leaving: String?
    let candidates: [BookSourceGroupCandidate]

    private var groups: [String] { BookSourceCheckMarks.groups(in: source.bookSourceGroup) }
    private var joinsOnly: Bool { leaving == nil && groups.count > 1 }

    var body: some View {
        BookSourceGroupPickerSheet(
            title: localized(joinsOnly ? "加入分組" : "移動到分組"),
            subtitle: source.bookSourceName.isEmpty ? localized("未命名來源配置") : source.bookSourceName,
            candidates: candidates,
            excluded: Set(groups),
            defaultGroupTitle: leaving == nil ? nil : localized("移出分組"),
            defaultGroupName: "",
            allowsNewGroup: true,
            leavableGroups: joinsOnly ? groups : [],
            onLeave: { BookSourceStore.shared.replaceGroup($0, with: "", ids: [source.id]) },
            onSelect: { BookSourceStore.shared.replaceGroup(leaving ?? "", with: $0, ids: [source.id]) }
        )
    }
}

/// A source's login: its own login form when it defines `loginUi`, otherwise the
/// login page in a web view.
struct BookSourceLoginSheet: View {
    let source: BookSource
    let onDone: () -> Void

    var body: some View {
        if let webLogin = SourceWebLogin(bookSource: source) {
            SourceLoginWebView(login: webLogin, onDismiss: onDone)
        } else {
            BookSourceFormLoginView(source: source, onDismiss: onDone)
        }
    }
}
