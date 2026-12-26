import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

private enum TTSImportPresentationRoute: Hashable {
    case local
    case network
}

private enum TTSOptionRoute: Hashable {
    case select
    case clear
}

struct TTSSettingsView: View {
    /// Pushed inside 語音朗讀's own navigation rather than presented as a sheet: no stack
    /// of its own — one nested in a pushed page never appeared — and no ✕.
    var isPushed = false
    @Bindable private var gs = GlobalSettings.shared
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.presentationMode) private var presentationMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var testCoordinator = TTSCoordinator()
    @State private var sourceListURL = ""
    @State private var sourceImportMessage: String?
    @State private var isImportingSources = false
    @State private var showSourceFileImporter = false
    @State private var showNetworkImport = false
    /// Parsed voice sources awaiting the user's picks in the confirmation list.
    @State private var pendingSourceReview: PendingTTSSourceReview?
    /// Held while the network-import sheet dismisses; presenting the list on the same frame
    /// is unreliable, so it waits for that sheet's real `onDismiss`.
    @State private var queuedSourceReview: [ImportedTTSSource]?
    @State private var showLegacyImportChooser = false
    @State private var legacyImportSequence =
        DismissalSequencedPresentation<TTSImportPresentationRoute>()
    @State private var showsLegacyOptionsChooser = false
    @State private var legacyOptionsSequence = DismissalSequencedPresentation<TTSOptionRoute>()
    @State private var searchText = ""
    @State private var editMode = EditMode.inactive
    @State private var selectedSourceIds: Set<String> = []
    /// The imported sources 刪除 or 清除已匯入語音源 is asking about.
    @State private var pendingDeletion: Set<String> = []
    @State private var showsDeleteConfirm = false
    @State private var loginSource: ImportedTTSSource?
    /// Web login asked for from the login form. Retained until that form is really gone —
    /// same presentation boundary the import chooser above already respects.
    @State private var pendingWebLogin: SourceWebLogin?
    @State private var webLogin: SourceWebLogin?
    @State private var loginFieldValues: [String: String] = [:]
    @State private var showLoginSuccess: Bool = false
    /// Read from the Keychain on appear — including on returning from a service's own page,
    /// where the key may just have been saved — never from `body`.
    @State private var cloudServicesWithKeys: Set<CloudTTSService> = []

    private var filteredSources: [ImportedTTSSource] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return gs.importedTTSSources }
        return gs.importedTTSSources.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || $0.urlTemplate.localizedCaseInsensitiveContains(q)
        }
    }

    private var filteredSourceIds: Set<String> {
        Set(filteredSources.map(\.id))
    }

    private var isSelecting: Bool { editMode == .active }

    private var isAllSelected: Bool {
        !filteredSources.isEmpty && filteredSourceIds.isSubset(of: selectedSourceIds)
    }

    var body: some View {
        Group {
            if isPushed {
                settingsPage
            } else {
                NavigationStack { settingsPage }
            }
        }
        .fileImporter(
            isPresented: $showSourceFileImporter,
            allowedContentTypes: [.json, .plainText],
            allowsMultipleSelection: false
        ) { result in
            handleSourceFileImport(result)
        }
            .sheet(item: $loginSource, onDismiss: presentPendingWebLogin) { source in
                TTSSourceLoginView(source: source) {
                    loginSource = nil
                } onOpenWebLogin: {
                    pendingWebLogin = SourceWebLogin(ttsSource: source)
                    loginSource = nil
                }
            }
            .sheet(item: $webLogin) { login in
                SourceLoginWebView(login: login) {
                    webLogin = nil
                }
            }
            .onAppear {
                cloudServicesWithKeys = Set(CloudTTSService.allCases.filter(CloudTTSCredentials.hasKey))
            }
            .onDisappear {
                testCoordinator.stop()
            }
    }

    private var settingsPage: some View {
        AdaptiveSheetContainer(maxWidth: DSLayout.readableWideWidth) {
            sourceList
        }
        .background(PageBackgroundView(scope: .settings).ignoresSafeArea())
        // How many are selected, once any is: 刪除 also takes those a search has hidden.
        .navigationTitle(
            selectedSourceIds.isEmpty
                ? localized("語音朗讀設定")
                : String(format: localized("已選 %d 個"), sourceCount(of: selectedSourceIds)))
        .toolbarTitleDisplayMode(.inline)
        .pageBackgroundToolbar(for: .settings)
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: localized("搜索語音源")
        )
        // 全選 takes what the search found.
        .keepsToolbarWhileSearching(isSelecting)
        .toolbar { toolbar }
        // Deleting the last source while selecting leaves nothing to select.
        .onChange(of: gs.importedTTSSources.isEmpty) { _, isEmpty in
            if isEmpty { endSelecting() }
        }
        .alert(localized("確認刪除"), isPresented: $showsDeleteConfirm) {
            Button(localized("取消"), role: .cancel) {}
            Button(localized("刪除"), role: .destructive) { deleteSources(pendingDeletion) }
        } message: {
            Text(String(format: localized("確定要刪除 %d 個語音源嗎？"), sourceCount(of: pendingDeletion)))
        }
        // Outside `.toolbar`, so it and the List share one binding.
        .environment(\.editMode, $editMode)
        .sheet(
            isPresented: $showLegacyImportChooser,
            onDismiss: presentLegacyImportAfterChooserDismissal
        ) {
            AdaptiveSheetContainer(maxWidth: DSLayout.readableCompactWidth) {
                DismissalSequencedActionChooser(
                    title: localized("匯入"),
                    actions: [
                        DismissalSequencedAction(
                            route: .local,
                            title: localized("本地導入"),
                            systemImage: "doc.badge.plus"
                        ),
                        DismissalSequencedAction(
                            route: .network,
                            title: localized("網路導入"),
                            systemImage: "network"
                        ),
                    ],
                    onSelect: { legacyImportSequence.select($0) }
                )
            }
        }
        .sheet(isPresented: $showsLegacyOptionsChooser, onDismiss: {
            if let route = legacyOptionsSequence.consumeAfterDismissal() { perform(route) }
        }) {
            AdaptiveSheetContainer(maxWidth: DSLayout.readableCompactWidth) {
                DismissalSequencedActionChooser(
                    title: localized("更多"),
                    actions: [
                        DismissalSequencedAction(
                            route: .select, title: localized("選取"), systemImage: "checkmark.circle"),
                        DismissalSequencedAction(
                            route: .clear, title: localized("清除已匯入語音源"), systemImage: "trash"),
                    ],
                    onSelect: { legacyOptionsSequence.select($0) }
                )
            }
        }
        .sheet(
            isPresented: $showNetworkImport,
            onDismiss: presentQueuedSourceReview
        ) {
            AdaptiveSheetContainer(maxWidth: DSLayout.readablePanelWidth) {
                networkImportSheet
            }
        }
        .ttsSourceImportReview($pendingSourceReview) { count in
            sourceImportMessage = String(format: localized("已匯入 %d 個語音源"), count)
        }
        .alert(
            localized("語音源設定"),
            isPresented: Binding(
                get: { sourceImportMessage != nil },
                set: { isPresented in
                    if !isPresented { sourceImportMessage = nil }
                }
            )
        ) {
            Button(localized("確定"), role: .cancel) {}
        } message: {
            Text(sourceImportMessage ?? "")
        }
    }

    // MARK: - Toolbar

    /// 匯入 and •••; while selecting, 全選 and done, with the selection's actions in a bottom
    /// bar — 書架's and 來源配置管理's 選取 layout.
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if isSelecting {
            // Its own pill via the prominent + clear-tint trick so it doesn't merge with done.
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    toggleSelectAll()
                } label: {
                    Text(localized(isAllSelected ? "全不選" : "全選"))
                        .font(DSFont.subheadline.weight(.medium))
                        .foregroundStyle(DSColor.textPrimary)
                }
                .buttonStyle(.borderedProminent)
                .tint(.clear)
                .disabled(filteredSources.isEmpty)
                .accessibilityIdentifier("tts.selectAll")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    endSelecting()
                } label: {
                    BarButtonLabel(localized("完成"), systemImage: "checkmark")
                        .font(DSFont.toolbarIcon)
                }
                .accessibilityLabel(localized("完成"))
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button(role: .destructive) {
                    confirmDeletion(of: selectedSourceIds)
                } label: {
                    Image(systemName: "trash")
                }
                .tint(.red)
                .disabled(selectedSourceIds.isEmpty)
                .accessibilityLabel(localized("刪除"))
                Spacer()
            }
        } else {
            // Pushed, the back button takes its place.
            if !isPushed {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismissSettings() } label: {
                        BarButtonLabel(localized("關閉"), systemImage: "xmark")
                    }
                    .accessibilityLabel(localized("關閉"))
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                importToolbarControl
                    .disabled(isImportingSources)
                if !gs.importedTTSSources.isEmpty { optionsMenu }
            }
        }
    }

    /// 清除已匯入語音源 asks in an alert, which iOS 17 can drop while a `Menu` is still going
    /// away: there the actions are a sheet, and the picked one runs once it is gone.
    @ViewBuilder
    private var optionsMenu: some View {
        if MenuModalPresentationPolicy.requiresDismissalSequencedChooser {
            Button {
                legacyOptionsSequence.cancel()
                showsLegacyOptionsChooser = true
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel(localized("更多"))
        } else {
            Menu {
                Button {
                    perform(.select)
                } label: {
                    Label(localized("選取"), systemImage: "checkmark.circle")
                }
                Divider()
                Button(role: .destructive) {
                    perform(.clear)
                } label: {
                    Label(localized("清除已匯入語音源"), systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel(localized("更多"))
        }
    }

    private func perform(_ route: TTSOptionRoute) {
        switch route {
        case .select: beginSelecting()
        case .clear: confirmDeletion(of: Set(gs.importedTTSSources.map(\.id)))
        }
    }

    @ViewBuilder
    private var importToolbarControl: some View {
        if MenuModalPresentationPolicy.requiresDismissalSequencedChooser {
            Button {
                legacyImportSequence.cancel()
                showLegacyImportChooser = true
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel(localized("匯入"))
        } else {
            Menu {
                Button {
                    showSourceFileImporter = true
                } label: {
                    Label(localized("本地導入"), systemImage: "doc.badge.plus")
                }
                Button {
                    showNetworkImport = true
                } label: {
                    Label(localized("網路導入"), systemImage: "network")
                }
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel(localized("匯入"))
        }
    }

    private func presentLegacyImportAfterChooserDismissal() {
        guard let route = legacyImportSequence.consumeAfterDismissal() else {
            return
        }
        switch route {
        case .local:
            showSourceFileImporter = true
        case .network:
            showNetworkImport = true
        }
    }

    // MARK: - Source list

    /// While selecting, only what can be selected: the imported sources, which otherwise sit
    /// below the other settings, mostly off screen.
    private var sourceList: some View {
        Group {
            // A list of its own in 選取: kept, the rows that moved up to the top drew their
            // separators from the card's margin, not from the name (iOS 27.3).
            if isSelecting {
                // Native multi-select, as the bookshelf: the selection Set drives the system selection
                // circles and the two-finger drag in edit mode.
                List(selection: $selectedSourceIds) { importedSourcesSection }
            } else {
                GroupedList {
                    voiceSettingsSections
                    importedSourcesSection
                }
            }
        }
        .softScrollEdges()
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
    }

    private var importedSourcesSection: some View {
        Section {
            if filteredSources.isEmpty {
                Text(localized("尚無語音源"))
                    .foregroundStyle(DSColor.textSecondary)
                    .frame(minHeight: DSLayout.minimumTapTarget)
            } else {
                ForEach(filteredSources) { source in
                    sourceRow(source)
                        .tag(source.id)
                }
            }
        } header: {
            Text(localized("已匯入語音源"))
                .accessibilityIdentifier("tts_imported_section")
                .foregroundStyle(DSColor.textSecondary)
        }
        .interfaceSectionSurface()
    }

    @ViewBuilder
    private var voiceSettingsSections: some View {
        Section {
            Picker(localized("預合成並行數"), selection: $gs.ttsPreSynthesisConcurrency) {
                ForEach(GlobalSettings.ttsPreSynthesisConcurrencyRange, id: \.self) { count in
                    Text(count, format: .number).tag(count)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("tts_pre_synthesis_concurrency")
        } header: {
            Text(localized("語音預合成"))
                .foregroundStyle(DSColor.textSecondary)
        } footer: {
            Text(localized("同時合成語音的請求數。適用於網路語音，下次開始朗讀時生效。"))
                .dsSectionFooter()
        }
        .interfaceSectionSurface()

        Section {
            systemVoiceSourceRow
            systemVoicePickerRow
                .frame(minHeight: DSLayout.minimumTapTarget)
            edgeVoiceRows
        } header: {
            Text(localized("內建語音"))
                .accessibilityIdentifier("tts_builtin_section")
                .foregroundStyle(DSColor.textSecondary)
        } footer: {
            if let error = testCoordinator.errorMessage {
                Text(error)
                    .dsSectionFooter(color: DSColor.destructive)
                    .accessibilityIdentifier("tts_preview_error")
            }
        }
        .interfaceSectionSurface()

        Section {
            ForEach(CloudTTSService.allCases, id: \.self) { service in
                NavigationLink {
                    TTSCloudVoiceSettingsView(service: service)
                } label: {
                    LabeledContent(localized(service.displayNameKey)) {
                        Text(cloudServiceStatus(service))
                            .foregroundStyle(DSColor.textSecondary)
                    }
                }
                .accessibilityIdentifier("tts_cloud_\(service.rawValue)")
            }
        } header: {
            Text(localized("能演出語氣的語音"))
                .foregroundStyle(DSColor.textSecondary)
        } footer: {
            Text(localized("使用你自己的金鑰。多角色朗讀時能依 AI 判斷的情緒讀出生氣、悲傷、耳語等語氣。"))
                .dsSectionFooter()
        }
        .interfaceSectionSurface()
    }

    /// One VoiceOver element per voice source — same contract as 書源管理's row
    /// (`BookSourceRow`): the 名稱區 and 更多選單 collapse into a
    /// single focus, every control comes back as a rotor action, and the 網址 moves to
    /// rotor custom content so it isn't re-read on every swipe. `docs/design.md` §7.
    @ViewBuilder
    private func sourceRow(_ source: ImportedTTSSource) -> some View {
        sourceRowContent(source)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(source.name)
            .accessibilityIdentifier("tts_imported_\(source.id)")
            .accessibilityValue(sourceAccessibilityValue(source))
            .accessibilityAddTraits(sourceAccessibilityTraits(source))
            .accessibilityHint(isSelecting ? "" : localized("點兩下設為使用中"))
            .accessibilityCustomContent(Text(localized("網址")), Text(source.urlTemplate))
            .accessibilityAction {
                if isSelecting {
                    toggleSelection(source.id)
                } else {
                    selectSource(source)
                }
            }
            .accessibilityActions { sourceRotorActions(source) }
    }

    /// Announce selection and account requirements without adding visual subtitles.
    /// 選取 rides on the `.isSelected` trait instead.
    private func sourceAccessibilityValue(_ source: ImportedTTSSource) -> String {
        var parts: [String] = []
        if isSelected(source) { parts.append(localized("使用中")) }
        if source.loginUi != nil { parts.append(localized("需設定帳號")) }
        return parts.joined(separator: "，")
    }

    private func sourceAccessibilityTraits(_ source: ImportedTTSSource) -> AccessibilityTraits {
        var traits: AccessibilityTraits = .isButton
        if selectedSourceIds.contains(source.id) {
            // SwiftUI's `AccessibilityTraits.insert` is not `@discardableResult`.
            _ = traits.insert(.isSelected)
        }
        return traits
    }

    /// Everything the row's menu can do, and 選取. Must stay in sync with the visible
    /// controls in `sourceRowContent` — the merged element is VoiceOver's only route to them.
    @ViewBuilder
    private func sourceRotorActions(_ source: ImportedTTSSource) -> some View {
        Button(localized(selectedSourceIds.contains(source.id) ? "取消選取" : "選取")) {
            toggleSelection(source.id)
        }
        Button(localized("測試播放")) {
            testPlayback(source)
        }
        if source.loginUi != nil {
            Button(localized("帳號設定")) {
                openLoginForm(source)
            }
        }
        Button(localized("複製 JSON")) {
            copySourceJSON(source)
        }
        Button(localized("刪除"), role: .destructive) {
            deleteSource(source)
        }
    }

    private func sourceRowContent(_ source: ImportedTTSSource) -> some View {
        HStack(spacing: DSSpacing.sm) {
            if isSelecting {
                // The tap is the list's.
                sourceName(source)
            } else {
                Button {
                    selectSource(source)
                } label: {
                    sourceName(source)
                }
                sourceMenu(source)
            }
        }
        .frame(minHeight: DSLayout.minimumTapTarget)
    }

    private func sourceName(_ source: ImportedTTSSource) -> some View {
        Text(isSelected(source)
             ? "\(source.name) · \(localized("使用中"))"
             : source.name)
            .font(DSFont.body)
            .foregroundStyle(DSColor.textPrimary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sourceMenu(_ source: ImportedTTSSource) -> some View {
        Menu {
            Button {
                selectSource(source)
            } label: {
                Label(localized("設為使用"), systemImage: "checkmark.circle")
            }

            Button {
                testPlayback(source)
            } label: {
                Label(localized("測試播放"), systemImage: "play.circle")
            }

            if source.loginUi != nil {
                Button {
                    openLoginForm(source)
                } label: {
                    Label(localized("帳號設定"), systemImage: "person.fill")
                }
            }

            Button {
                copySourceJSON(source)
            } label: {
                Label(localized("複製 JSON"), systemImage: "doc.on.doc")
            }

            Divider()

            Button(role: .destructive) {
                deleteSource(source)
            } label: {
                Label(localized("刪除"), systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(DSFont.toolbarIcon)
                .foregroundColor(DSColor.textSecondary)
                .frame(width: DSLayout.minimumTapTarget, height: DSLayout.minimumTapTarget)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(localized("更多"))
    }

    private var networkImportSheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TextField(localized("語音源 JSON URL"), text: $sourceListURL)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding([.horizontal, .top])

                if isImportingSources {
                    ProgressView()
                        .padding(.top, 24)
                }

                Spacer()
            }
            .navigationTitle(localized("網路導入"))
            .toolbarTitleDisplayMode(.inline)
            .themedAppSurface(for: .settings)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showNetworkImport = false
                    } label: {
                        BarButtonLabel(localized("關閉"), systemImage: "xmark")
                    }
                    .accessibilityLabel(localized("關閉"))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await importTTSSources() }
                    } label: {
                        BarButtonLabel(localized("匯入"), systemImage: "checkmark")
                    }
                    .accessibilityLabel(localized("匯入"))
                    .disabled(sourceListURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isImportingSources)
                }
            }
        }
    }

    private func dismissSettings() {
        presentationMode.wrappedValue.dismiss()
    }

    /// 使用中 when it narrates; otherwise whether a key is in.
    private func cloudServiceStatus(_ service: CloudTTSService) -> String {
        if gs.activeCloudTTSService == service { return localized("使用中") }
        return localized(cloudServicesWithKeys.contains(service) ? "已設定" : "未設定")
    }

    private func isSelected(_ source: ImportedTTSSource) -> Bool {
        !gs.ttsUseSystemVoice && gs.httpTtsUrlTemplate == source.urlTemplate
    }

    private func selectSource(_ source: ImportedTTSSource) {
        gs.ttsUseSystemVoice = false
        gs.httpTtsUrlTemplate = source.urlTemplate
        gs.httpTtsHeaders = source.headers
    }

    private func selectSystemVoice() {
        gs.ttsUseSystemVoice = true
        gs.httpTtsUrlTemplate = ""
        gs.httpTtsHeaders = [:]
    }

    private var isSystemVoiceSelected: Bool {
        gs.ttsUseSystemVoice || gs.httpTtsUrlTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var edgeVoiceRows: some View {
        Group {
            builtInVoiceRow(
                title: localized("微軟線上語音"),
                isSelected: gs.usesEdgeTTS,
                identifier: "tts_edge",
                select: {
                    testCoordinator.stop(reason: "selected Edge voice")
                    gs.selectEdgeTTSVoice(gs.selectedEdgeTTSVoice)
                },
                preview: {
                    gs.selectEdgeTTSVoice(gs.selectedEdgeTTSVoice)
                    testCoordinator.speak(
                        text: localized("你好，歡迎使用微軟語音朗讀。選一本喜歡的書，開始聆聽吧。"),
                        title: localized("測試播放")
                    )
                }
            )

            Picker(localized("微軟語音音色"), selection: Binding(
                get: { gs.selectedEdgeTTSVoice.id },
                set: { id in
                    guard let voice = EdgeTTSVoice.voice(id: id) else { return }
                    testCoordinator.stop(reason: "changed Edge voice")
                    gs.selectEdgeTTSVoice(voice)
                }
            )) {
                ForEach(EdgeTTSVoice.voices) { voice in
                    Text(voice.displayName).tag(voice.id)
                }
            }
            .pickerStyle(.navigationLink)
            .accessibilityIdentifier("tts_edge_voice")
            .frame(minHeight: DSLayout.minimumTapTarget)

            if gs.usesEdgeTTS, testCoordinator.playbackState == .playing,
               !testCoordinator.hasAudiblePlaybackStarted {
                ProgressView(localized("正在連接微軟語音…"))
                    .accessibilityIdentifier("tts_edge_connecting")
            }
        }
    }

    private func builtInVoiceRow(
        title: String,
        isSelected: Bool,
        identifier: String,
        select: @escaping () -> Void,
        preview: @escaping () -> Void
    ) -> some View {
        let isPreviewing = isSelected && testCoordinator.playbackState != .stopped
        return HStack(spacing: DSSpacing.sm) {
            Button(action: select) {
                Text(isSelected ? "\(title) · \(localized("使用中"))" : title)
                    .font(DSFont.body)
                    .foregroundStyle(DSColor.textPrimary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: DSLayout.minimumTapTarget, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("\(identifier)_source")
            .accessibilityLabel(title)
            .accessibilityValue(isSelected ? localized("使用中") : localized("未選取"))
            .accessibilityHint(localized("點兩下設為使用中"))

            Button {
                testCoordinator.stop(reason: "changed voice preview")
                if !isPreviewing { preview() }
            } label: {
                Image(systemName: isPreviewing ? "stop.circle" : "play.circle")
                    .font(DSFont.title2)
                    .frame(width: DSLayout.minimumTapTarget, height: DSLayout.minimumTapTarget)
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("\(identifier)_preview")
            .accessibilityLabel(localized(isPreviewing ? "停止試聽" : "測試播放"))
        }
    }

    private var systemVoiceSourceRow: some View {
        builtInVoiceRow(
            title: localized("系統離線語音"),
            isSelected: isSystemVoiceSelected,
            identifier: "tts_system",
            select: {
                testCoordinator.stop(reason: "selected system voice")
                selectSystemVoice()
            },
            preview: { testSystemPlayback() }
        )
    }

    /// Keep voice configuration separate from source selection and preview controls.
    private var systemVoicePickerRow: some View {
        NavigationLink {
            SystemVoicePickerView()
        } label: {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: DSSpacing.xs) {
                    Text(localized("系統語音音色"))
                        .foregroundStyle(DSColor.textPrimary)
                    Text(selectedSystemVoiceSummary)
                        .font(DSFont.subheadline)
                        .foregroundStyle(DSColor.textSecondary)
                }
            } else {
                HStack {
                    Text(localized("系統語音音色"))
                        .foregroundStyle(DSColor.textPrimary)
                    Spacer()
                    Text(selectedSystemVoiceSummary)
                        .font(DSFont.subheadline)
                        .foregroundStyle(DSColor.textSecondary)
                }
            }
        }
    }

    /// The voice that would read Chinese text right now — the one the user cares
    /// about — or 跟隨系統預設 when they have not chosen any.
    private var selectedSystemVoiceSummary: String {
        let language = SystemTTSEngine.preferredLanguage(for: "中")
        guard SystemTTSVoiceCatalog.selectedIdentifier(forLanguage: language) != nil,
              let voice = SystemTTSVoiceCatalog.selectedVoice(forLanguage: language)
        else {
            return localized("跟隨系統預設")
        }
        return voice.name
    }

    private func testSystemPlayback() {
        selectSystemVoice()
        testCoordinator.stop(reason: "restart system voice test")
        testCoordinator.speak(text: "這是一段測試文字，用於確認系統離線語音是否正常。", title: "測試")
    }

    private func beginSelecting() {
        withAnimation(reduceMotion ? nil : DSAnimation.standard) { editMode = .active }
    }

    private func endSelecting() {
        withAnimation(reduceMotion ? nil : DSAnimation.standard) {
            editMode = .inactive
            selectedSourceIds = []
        }
    }

    /// VoiceOver's 選取 on a row outside 選取 mode enters it.
    private func toggleSelection(_ id: String) {
        if selectedSourceIds.contains(id) {
            selectedSourceIds.remove(id)
        } else {
            selectedSourceIds.insert(id)
            if !isSelecting { beginSelecting() }
        }
    }

    private func toggleSelectAll() {
        if isAllSelected {
            selectedSourceIds.subtract(filteredSourceIds)
        } else {
            selectedSourceIds.formUnion(filteredSourceIds)
        }
    }

    /// Counts sources, not ids: a pack can give several one `id`, and they are selected and
    /// deleted together.
    private func sourceCount(of ids: Set<String>) -> Int {
        gs.importedTTSSources.count { ids.contains($0.id) }
    }

    /// 刪除 on one row asks only when others go with it.
    private func deleteSource(_ source: ImportedTTSSource) {
        if sourceCount(of: [source.id]) > 1 {
            confirmDeletion(of: [source.id])
        } else {
            deleteSources([source.id])
        }
    }

    private func confirmDeletion(of ids: Set<String>) {
        pendingDeletion = ids
        showsDeleteConfirm = true
    }

    private func testPlayback(_ source: ImportedTTSSource) {
        selectSource(source)
        switch testCoordinator.playbackState {
        case .playing:
            testCoordinator.stop(reason: "restart source test playback")
        case .paused:
            testCoordinator.stop(reason: "restart source test playback")
        case .stopped:
            break
        }
        testCoordinator.speak(text: "這是一段測試文字，用於確認 HTTP TTS 引擎設定是否正確。", title: "測試")
    }

    private func copySourceJSON(_ source: ImportedTTSSource) {
        if let data = try? JSONEncoder().encode(source),
           let string = String(data: data, encoding: .utf8) {
            PlatformPasteboard.string = string
            sourceImportMessage = localized("已複製語音源 JSON")
        }
    }

    private func deleteSources(_ ids: Set<String>) {
        var stopsNarration = gs.importedTTSSources.contains {
            ids.contains($0.id) && isSelected($0)
        }
        for id in ids {
            LoginManager.shared.clearLogin(sourceUrl: id)
        }
        gs.importedTTSSources.removeAll { ids.contains($0.id) }
        selectedSourceIds.subtract(ids)
        // With none left, neither can one that is no longer in the list be in use.
        if gs.importedTTSSources.isEmpty, !gs.usesEdgeTTS, gs.activeCloudTTSService == nil {
            stopsNarration = true
        }
        if stopsNarration {
            gs.httpTtsUrlTemplate = ""
            gs.httpTtsHeaders = [:]
            testCoordinator.stop(reason: "deleted the source in use")
        }
    }

    /// Opens the web login once the login form's own sheet has finished dismissing.
    private func presentPendingWebLogin() {
        guard let pending = pendingWebLogin else { return }
        pendingWebLogin = nil
        webLogin = pending
    }

    @MainActor
    private func importTTSSources() async {
        let trimmed = sourceListURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else {
            sourceImportMessage = localized("語音源 JSON URL 無效")
            return
        }

        isImportingSources = true
        sourceImportMessage = nil
        defer { isImportingSources = false }

        do {
            let (data, response) = try await URLSession.trusting.data(from: url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                sourceImportMessage = String(format: localized("載入失敗：HTTP %d"), http.statusCode)
                return
            }
            let imported = try TTSSourceJSONParser.parse(data: data)
            sourceListURL = ""
            // `queueSourceReview` closes this sheet and sequences the confirmation list.
            queueSourceReview(imported)
        } catch {
            sourceImportMessage = String(format: localized("載入失敗：%@"), error.localizedDescription)
        }
    }

    private func handleSourceFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            Task { await importTTSSources(from: url) }
        case .failure(let error):
            sourceImportMessage = String(format: localized("載入失敗：%@"), error.localizedDescription)
        }
    }

    @MainActor
    private func importTTSSources(from fileURL: URL) async {
        isImportingSources = true
        sourceImportMessage = nil
        defer { isImportingSources = false }

        let hasAccess = fileURL.startAccessingSecurityScopedResource()
        defer {
            if hasAccess {
                fileURL.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let data = try Data(contentsOf: fileURL)
            queueSourceReview(try TTSSourceJSONParser.parse(data: data))
        } catch {
            sourceImportMessage = String(format: localized("無法讀取語音源檔案：%@"), error.localizedDescription)
        }
    }

    private func openLoginForm(_ source: ImportedTTSSource) {
        loginFieldValues = LoginManager.shared.getLoginInfo(sourceUrl: source.id) ?? [:]
        loginSource = source
    }

    /// Nothing is written until the user confirms. The merge itself lives in
    /// `TTSSourceImportMerge` — a source the library already holds is now replaced rather than
    /// skipped, which is what made re-importing a corrected voice source do nothing.
    private func queueSourceReview(_ sources: [ImportedTTSSource]) {
        if showNetworkImport {
            queuedSourceReview = sources
            showNetworkImport = false
        } else {
            pendingSourceReview = PendingTTSSourceReview(sources: sources)
        }
    }

    private func presentQueuedSourceReview() {
        guard let sources = queuedSourceReview else { return }
        queuedSourceReview = nil
        pendingSourceReview = PendingTTSSourceReview(sources: sources)
    }
}

// MARK: - TTS Source Login View

struct TTSSourceLoginView: View {
    let source: ImportedTTSSource
    let onDismiss: () -> Void
    /// Asks the presenting screen to open the web login. Handed upward rather than presented
    /// here: this form is itself a sheet, and a sheet presenting a sheet is the nested shape
    /// iOS 17 drops (Technotes/iOS17MenuModalPresentation.md).
    var onOpenWebLogin: (() -> Void)?

    @State private var fieldValues: [String: String] = [:]
    @State private var saved = false
    @State private var script: TTSLoginScript?
    @State private var fieldLabels: [String: String] = [:]

    private let fields: [LoginField]

    init(
        source: ImportedTTSSource,
        onDismiss: @escaping () -> Void,
        onOpenWebLogin: (() -> Void)? = nil
    ) {
        self.source = source
        self.onDismiss = onDismiss
        self.onOpenWebLogin = onOpenWebLogin
        let loginInfo = LoginManager.shared.getLoginInfo(sourceUrl: source.id) ?? [:]
        _fieldValues = State(initialValue: loginInfo)
        let parsed = source.loginUi.map { LoginManager.shared.parseLoginUi($0) } ?? []
        fields = parsed
        _fieldLabels = State(initialValue: parsed.literalViewNames)
    }

    /// The source's login scripts, built on first use. What a script stores with
    /// `source.putLoginInfo` shows in the form at once.
    private func loginScript() -> TTSLoginScript {
        if let script { return script }
        let values = $fieldValues
        let made = TTSLoginScript(source: source) { info in
            Task { @MainActor in values.wrappedValue = info }
        }
        script = made
        return made
    }

    /// Only shown when the source declares a page to sign in on. The captured cookie is stored
    /// under the source's own key, which is what every synthesis request reads its login header
    /// back from — so signing in here is enough, with no 手动填 Cookie step.
    @ViewBuilder
    private var webLoginSection: some View {
        if let webLogin = SourceWebLogin(ttsSource: source), let onOpenWebLogin {
            Section {
                Button {
                    onOpenWebLogin()
                } label: {
                    Label(localized("網頁登入"), systemImage: "globe")
                }
            } footer: {
                Text(String(format: localized("在 %@ 登入後，Cookie 會自動帶進朗讀請求。"), webLogin.url.host ?? webLogin.url.absoluteString))
                    .dsSectionFooter()
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                webLoginSection
                if fields.isEmpty, SourceWebLogin(ttsSource: source) == nil {
                    Text(localized("無可設定的欄位"))
                        .foregroundStyle(DSColor.textSecondary)
                }
                if !fields.isEmpty {
                    // The same grid the book-source login uses: rows pack by their
                    // `style` (text/password full width, buttons/selects/toggles half
                    // by default), inside a themed card so 分組卡片 / 卡片美術圖 apply.
                    Section {
                        LoginFormGrid(
                            fields: fields,
                            values: $fieldValues,
                            labels: fieldLabels,
                            onAction: handleButtonAction
                        )
                        .padding(DSSpacing.md)
                        .interfaceCardSurface(
                            in: RoundedRectangle(cornerRadius: DSRadius.xl, style: .continuous)
                        )
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    }
                }
            }
            .softScrollEdges()
            .navigationTitle(source.name)
            .toolbarTitleDisplayMode(.inline)
            .themedAppSurface(for: .settings)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(localized("取消")) { onDismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(localized("儲存")) { saveLoginInfo() }
                        .disabled(saved)
                }
            }
            .alert(localized("已儲存"), isPresented: $saved) {
                Button(localized("確定"), role: .cancel) {
                    onDismiss()
                }
            }
            .onAppear { resolveDynamicLabels() }
        }
    }

    /// Evaluate the source's dynamic `viewName` labels in the engine that already holds
    /// its loginUrl JS (the same context button actions run in). Fields show their
    /// `name` until this resolves — Legado's async `evalUiJs(viewName)` semantics.
    private func resolveDynamicLabels() {
        guard fields.hasDynamicViewNames else { return }
        let script = loginScript()
        let fields = fields
        let values = fieldValues
        Task {
            let labels = await script.labels(for: fields, values: values)
            fieldLabels.merge(labels) { _, new in new }
        }
    }

    private func saveLoginInfo() {
        TTSLoginScript.storeForm(resolvedFormValues, sourceId: source.id)
        saved = true
    }

    /// What the form effectively holds: the user's edit, else the value the grid
    /// displays (the source-declared default / first option). Toggles stay out of it —
    /// their default is display-only.
    private var resolvedFormValues: [String: String] {
        var result = fieldValues
        for field in fields {
            guard result[field.name]?.isEmpty != false else { continue }
            switch field.type {
            case .text, .password:
                if let defaultValue = field.defaultValue, !defaultValue.isEmpty {
                    result[field.name] = defaultValue
                }
            case .select:
                if let defaultValue = field.defaultValue, !defaultValue.isEmpty {
                    result[field.name] = defaultValue
                } else if let first = field.options.first, !first.isEmpty {
                    result[field.name] = first
                }
            case .toggle, .button:
                break
            }
        }
        return result
    }

    private func handleButtonAction(_ field: LoginField) {
        guard let action = field.action else { return }
        let values = resolvedFormValues
        TTSLoginScript.storeForm(values, sourceId: source.id)
        let script = loginScript()
        let sourceId = source.id
        Task {
            // Runs in the JS context that has the loginUrl functions loaded.
            await script.run(action: action, values: values)
            // Reload field values after JS may have modified them
            if let updated = LoginManager.shared.getLoginInfo(sourceUrl: sourceId) {
                fieldValues = updated
            }
            // The action may have changed what its own viewName reports (`upUiData` in
            // Legado); refresh the dynamic labels on the engine that ran it.
            resolveDynamicLabels()
        }
    }
}

#Preview {
    TTSSettingsView()
}

#Preview("TTS source login") {
    TTSSourceLoginView(
        source: ImportedTTSSource(
            name: "Sample TTS",
            urlTemplate: "https://tts.example/speak",
            loginUi: #"[{"name":"Token","type":"text"},{"name":"Verify","type":"button","action":"verify()"}]"#,
            loginUrl: "function verify() {}"
        ),
        onDismiss: {}
    )
}
