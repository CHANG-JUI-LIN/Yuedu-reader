import SwiftUI
import UniformTypeIdentifiers

private enum DictionaryRulePresentationRoute: Hashable {
    case add
    case importFile
    case importURL
}

/// 設定 › 閱讀 › 字典規則 (FB-307): the Legado 字典規則 the reader's 查字典 sheet shows, one tab
/// each, in this order. Pushed, never a sheet: its file importer needs a first-level presenter
/// on iOS 17 (`Technotes/iOS17MenuModalPresentation.md`).
struct DictionaryRuleListView: View {
    private var store: DictionaryRuleStore { .shared }
    @State private var editing: DictionaryRuleEditorTarget?
    @State private var showingImportFile = false
    @State private var showingImportURL = false
    @State private var importURLText = ""
    @State private var isImporting = false
    @State private var importAlert: DictionaryRuleImportAlert?
    @State private var showLegacyActionChooser = false
    @State private var legacyActionSequence = DismissalSequencedPresentation<DictionaryRulePresentationRoute>()
    @State private var pendingDeletion: DictionaryRule?

    var body: some View {
        Group {
            if !store.isLoaded {
                ProgressView()
                    .accessibilityLabel(localized("載入中…"))
            } else if store.rules.isEmpty {
                ContentUnavailableView {
                    Label(localized("沒有字典規則"), systemImage: "character.book.closed")
                } description: {
                    Text(localized("沒有規則時，查字典只有系統字典。"))
                } actions: {
                    Button(localized("新增規則")) { editing = .new }
                        .buttonStyle(.bordered)
                }
            } else {
                List {
                    Section {
                        ForEach(store.rules) { rule in
                            row(rule)
                        }
                        .onMove { store.move(fromOffsets: $0, toOffset: $1) }
                    } footer: {
                        Text(localized("查字典時每條已啟用的規則各佔一頁，依此順序排列；查詢會把選取的文字送到規則的網站。"))
                            .dsSectionFooter()
                    }
                    .interfaceSectionSurface()
                }
                .softScrollEdges()
            }
        }
        .navigationTitle(localized("字典規則"))
        .toolbarTitleDisplayMode(.inline)
        .themedAppSurface(for: .settings)
        .task { await store.loadIfNeeded() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                addOrImportControl
                    .accessibilityLabel(localized("新增或匯入"))
                    .disabled(isImporting || !store.isLoaded)
            }
            if !store.rules.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { EditButton() }
            }
        }
        .sheet(item: $editing) { target in
            DictionaryRuleEditView(rule: target.rule, existingNames: Set(store.rules.map(\.name))) { saved in
                store.save(saved, replacing: target.originalName)
            }
        }
        .sheet(isPresented: $showLegacyActionChooser, onDismiss: presentLegacyActionAfterChooserDismissal) {
            AdaptiveSheetContainer(maxWidth: DSLayout.readableCompactWidth) {
                DismissalSequencedActionChooser(
                    title: localized("新增或匯入"),
                    actions: [
                        DismissalSequencedAction(route: .add, title: localized("新增規則"), systemImage: "plus"),
                        DismissalSequencedAction(route: .importFile, title: localized("從檔案匯入"),
                                                 systemImage: "square.and.arrow.down"),
                        DismissalSequencedAction(route: .importURL, title: localized("從網址匯入"), systemImage: "link"),
                    ],
                    onSelect: { legacyActionSequence.select($0) }
                )
            }
        }
        .fileImporter(isPresented: $showingImportFile, allowedContentTypes: [.json, .plainText]) { result in
            importFile(result)
        }
        .alert(localized("從網址匯入"), isPresented: $showingImportURL) {
            TextField("https://", text: $importURLText)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(localized("匯入")) { Task { await importURL() } }
            Button(localized("取消"), role: .cancel) {}
        } message: {
            Text(localized("Legado 字典規則 JSON 網址"))
        }
        .alert(item: $importAlert) { alert in
            Alert(title: Text(alert.title), message: Text(alert.message),
                  dismissButton: .default(Text(localized("確定"))))
        }
        .confirmationDialog(
            localized("刪除這條規則？"),
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { rule in
            Button(localized("刪除"), role: .destructive) { store.delete(names: [rule.name]) }
            Button(localized("取消"), role: .cancel) {}
        } message: { rule in
            Text(rule.name)
        }
        .overlay {
            if isImporting { ProgressView(localized("匯入中，請稍候…")) }
        }
    }

    private func row(_ rule: DictionaryRule) -> some View {
        Button {
            editing = .existing(rule)
        } label: {
            LabeledContent {
                Text(localized(rule.enabled ? "已啟用" : "已停用"))
                    .foregroundStyle(DSColor.textSecondary)
            } label: {
                VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                    Text(rule.name)
                        .foregroundStyle(DSColor.textPrimary)
                    Text(rule.urlRule)
                        .font(DSFont.caption.monospaced())
                        .foregroundStyle(DSColor.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityHint(localized("編輯規則"))
        .swipeActions(edge: .leading) {
            Button(localized(rule.enabled ? "停用" : "啟用")) {
                store.setEnabled(!rule.enabled, name: rule.name)
            }
            .tint(rule.enabled ? DSColor.textSecondary : DSColor.accent)
        }
        .swipeActions(edge: .trailing) {
            Button(localized("刪除"), role: .destructive) { pendingDeletion = rule }
        }
        .contextMenu {
            Button(localized(rule.enabled ? "停用" : "啟用"),
                   systemImage: rule.enabled ? "nosign" : "checkmark.circle") {
                store.setEnabled(!rule.enabled, name: rule.name)
            }
            Button(localized("刪除"), systemImage: "trash", role: .destructive) { pendingDeletion = rule }
        }
        .accessibilityActions {
            Button(localized(rule.enabled ? "停用" : "啟用")) { store.setEnabled(!rule.enabled, name: rule.name) }
            Button(localized("刪除")) { pendingDeletion = rule }
        }
    }

    @ViewBuilder
    private var addOrImportControl: some View {
        if MenuModalPresentationPolicy.requiresDismissalSequencedChooser {
            Button {
                legacyActionSequence.cancel()
                showLegacyActionChooser = true
            } label: {
                Image(systemName: "plus")
            }
        } else {
            Menu {
                Button(localized("新增規則"), systemImage: "plus") { editing = .new }
                Button(localized("從檔案匯入"), systemImage: "square.and.arrow.down") { showingImportFile = true }
                Button(localized("從網址匯入"), systemImage: "link") { beginURLImport() }
            } label: {
                Image(systemName: "plus")
            }
        }
    }

    private func presentLegacyActionAfterChooserDismissal() {
        switch legacyActionSequence.consumeAfterDismissal() {
        case .add: editing = .new
        case .importFile: showingImportFile = true
        case .importURL: beginURLImport()
        case nil: break
        }
    }

    private func beginURLImport() {
        importURLText = ""
        showingImportURL = true
    }

    private func importFile(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            finishImport(try store.importLegadoData(Data(contentsOf: url)))
        } catch {
            failImport(error)
        }
    }

    private func importURL() async {
        let text = importURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), url.scheme == "http" || url.scheme == "https" else {
            importAlert = DictionaryRuleImportAlert(title: localized("匯入失敗"), message: localized("網址無效"))
            return
        }
        isImporting = true
        defer { isImporting = false }
        do {
            let (data, _) = try await URLSession.trusting.data(from: url)
            finishImport(try store.importLegadoData(data))
        } catch {
            failImport(error)
        }
    }

    private func finishImport(_ count: Int) {
        importAlert = DictionaryRuleImportAlert(title: localized("成功匯入"),
                                                message: String(format: localized("已匯入 %d 條字典規則"), count))
    }

    private func failImport(_ error: any Error) {
        AppLogger.error("⟐ dictionary: rule import failed", error: error)
        let detail = error as? DictionaryRuleError == .noUsableRule
            ? localized("沒有同時有名稱與網址規則的字典規則")
            : error.localizedDescription
        importAlert = DictionaryRuleImportAlert(title: localized("匯入失敗"),
                                                message: String(format: localized("字典規則匯入失敗：%@"), detail))
    }
}

private struct DictionaryRuleImportAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

enum DictionaryRuleEditorTarget: Identifiable {
    case new
    case existing(DictionaryRule)

    var id: String {
        switch self {
        case .new: "\u{0}new"
        case .existing(let rule): rule.name
        }
    }

    var rule: DictionaryRule {
        switch self {
        case .new: DictionaryRule(name: "", urlRule: "")
        case .existing(let rule): rule
        }
    }

    /// The name an edit replaces; nil for a new rule.
    var originalName: String? {
        switch self {
        case .new: nil
        case .existing(let rule): rule.name
        }
    }
}

#Preview {
    NavigationStack { DictionaryRuleListView() }
}
