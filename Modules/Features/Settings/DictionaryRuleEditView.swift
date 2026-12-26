import SwiftUI

/// Edits one 字典規則, with a test lookup that runs the draft as the 查字典 sheet would.
struct DictionaryRuleEditView: View {
    let original: DictionaryRule
    let existingNames: Set<String>
    let onSave: (DictionaryRule) -> Void

    private enum TestPhase: Equatable {
        case idle
        case running
        case finished(AttributedString)
        case failed(String)
    }

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var urlRule: String
    @State private var showRule: String
    @State private var enabled: Bool
    @State private var testWord = ""
    @State private var testPhase = TestPhase.idle
    @State private var testRun = 0

    init(rule: DictionaryRule, existingNames: Set<String>, onSave: @escaping (DictionaryRule) -> Void) {
        original = rule
        self.existingNames = existingNames
        self.onSave = onSave
        _name = State(initialValue: rule.name)
        _urlRule = State(initialValue: rule.urlRule)
        _showRule = State(initialValue: rule.showRule)
        _enabled = State(initialValue: rule.enabled)
    }

    private var draft: DictionaryRule {
        var rule = original
        rule.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        rule.urlRule = urlRule
        rule.showRule = showRule
        rule.enabled = enabled
        return rule
    }

    /// Legado keys rules by name: saving under another rule's name replaces that rule.
    private var replacesAnotherRule: Bool {
        draft.name != original.name && existingNames.contains(draft.name)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(localized("名稱"), text: $name)
                    Toggle(localized("啟用"), isOn: $enabled)
                } footer: {
                    if replacesAnotherRule {
                        Text(localized("已有同名規則，儲存後會取代它。"))
                            .dsSectionFooter()
                    }
                }
                .interfaceSectionSurface()

                Section {
                    ruleField("https://example.com/search?q={{key}}", text: $urlRule)
                } header: {
                    Text(localized("網址規則")).foregroundStyle(DSColor.textSecondary)
                } footer: {
                    Text(localized("寫法同來源配置的搜尋網址，選取的文字是 key。"))
                        .dsSectionFooter()
                }
                .interfaceSectionSurface()

                Section {
                    ruleField(localized("選填"), text: $showRule)
                } header: {
                    Text(localized("顯示規則")).foregroundStyle(DSColor.textSecondary)
                } footer: {
                    Text(localized("從取得的網頁取出要顯示的內容；空白時顯示整頁。"))
                        .dsSectionFooter()
                }
                .interfaceSectionSurface()

                testSection
            }
            .softScrollEdges()
            .navigationTitle(localized(original.name.isEmpty ? "新增字典規則" : "編輯字典規則"))
            .toolbarTitleDisplayMode(.inline)
            .themedAppSurface(for: .settings)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { BarButtonLabel(localized("取消"), systemImage: "xmark") }
                        .accessibilityLabel(localized("取消"))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        onSave(draft)
                        dismiss()
                    } label: {
                        BarButtonLabel(localized("儲存"), systemImage: "checkmark")
                    }
                    .accessibilityLabel(localized("儲存"))
                    .disabled(!draft.isUsable)
                }
            }
            .task(id: testRun) {
                guard testRun > 0 else { return }
                await runTest()
            }
        }
    }

    private func ruleField(_ prompt: String, text: Binding<String>) -> some View {
        TextField(prompt, text: text, axis: .vertical)
            .font(DSFont.callout.monospaced())
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .lineLimit(1...8)
    }

    @ViewBuilder
    private var testSection: some View {
        Section {
            TextField(localized("測試文字"), text: $testWord)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { startTest() }
            Button(localized("測試查詢")) { startTest() }
                .disabled(!canTest || testPhase == .running)
            switch testPhase {
            case .idle:
                EmptyView()
            case .running:
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(localized("查詢中…"))
            case .finished(let text):
                Text(text.characters.isEmpty ? AttributedString(localized("沒有查到結果")) : text)
                    .font(DSFont.callout)
                    .foregroundStyle(DSColor.textPrimary)
                    .textSelection(.enabled)
                    .lineLimit(30)
            case .failed(let message):
                Text(message)
                    .font(DSFont.callout)
                    .foregroundStyle(DSColor.destructive)
            }
        } header: {
            Text(localized("測試")).foregroundStyle(DSColor.textSecondary)
        }
        .interfaceSectionSurface()
    }

    private var canTest: Bool {
        draft.isUsable && !testWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func startTest() {
        guard canTest else { return }
        testRun += 1
    }

    private func runTest() async {
        let word = testWord.trimmingCharacters(in: .whitespacesAndNewlines)
        let rule = draft
        testPhase = .running
        do {
            let result = try await DictionaryLookup.lookUp(word, with: rule)
            try Task.checkCancellation()
            testPhase = .finished(DictionaryResultText.attributed(result))
        } catch where Task.isCancelled || error is CancellationError {
            testPhase = .idle
        } catch {
            AppLogger.error("⟐ dictionary: rule test failed", error: error, context: ["rule": rule.name])
            testPhase = .failed(error.localizedDescription)
        }
    }
}

#Preview {
    DictionaryRuleEditView(
        rule: DictionaryRule(name: "海词英文", urlRule: "https://apii.dict.cn/mini.php?q={{key}}",
                             showRule: "tag.body@all"),
        existingNames: [],
        onSave: { _ in }
    )
}
