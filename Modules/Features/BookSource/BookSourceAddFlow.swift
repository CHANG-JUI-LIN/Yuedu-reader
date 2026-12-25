import Combine
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 新增來源配置

/// The three ways in: an empty source in the editor, a pasted or picked JSON, or a JSON's address.
enum BookSourceAddRoute: CaseIterable, Hashable {
    case add
    case local
    case network

    var titleKey: String {
        switch self {
        case .add: "手動新增"
        case .local: "本地導入"
        case .network: "網路導入"
        }
    }

    var systemImage: String {
        switch self {
        case .add: "square.and.pencil"
        case .local: "doc.badge.plus"
        case .network: "network"
        }
    }

    var chooserAction: DismissalSequencedAction<BookSourceAddRoute> {
        DismissalSequencedAction(route: self, title: localized(titleKey), systemImage: systemImage)
    }
}

private enum BookSourceFileImportRoute: Hashable {
    case document
}

/// 新增來源配置, 來源配置管理's 「+」 (Phase 5 plan, decision 31; 5h-4). 資源庫's ••• opened it too
/// until 設定 became the one place to add a source (maintainer, 2026-10-27).
/// Moved out of `BookSourceListView` unchanged: every route parses, then waits on the
/// confirmation list, and nothing is written until the reader confirms.
///
/// Every destination is a sheet or a document picker, so the iOS 17 sequencing in
/// `Technotes/iOS17MenuModalPresentation.md` applies wherever it is opened from: a menu's choice
/// reaches `begin(_:)` only after the menu or its chooser has dismissed.
@MainActor
final class BookSourceAddFlow: ObservableObject {
    struct Message {
        let isError: Bool
        let text: String
    }

    @Published var showsChooser = false
    @Published var showsEditor = false
    @Published var showsImport = false
    @Published var showsImportFile = false
    @Published var showsFirstLevelImportFile = false
    @Published var showsNetworkImport = false
    @Published private var disclaimer = SourceDisclaimerGate<BookSourceAddRoute>()
    @Published var importJSON = ""
    @Published var importURLString = ""
    @Published var networkImportLoading = false
    @Published var message: Message?
    /// A 語音源 pack picked or pasted here, shown in 語音源設定's confirmation list (FB-325).
    @Published var ttsSourceReview: PendingTTSSourceReview?

    let store: BookSourceStore
    /// Owns the import confirmation list for every route.
    let importCoordinator: BookSourceImportCoordinator

    private var chooserSequence = DismissalSequencedPresentation<BookSourceAddRoute>()
    private var fileImportSequence = DismissalSequencedPresentation<BookSourceFileImportRoute>()
    /// What a JSON handed to this flow parsed to.
    private enum ParsedPack {
        case bookSources([BookSource])
        case ttsSources([ImportedTTSSource])
    }

    /// A parsed pack waiting for the sheet in front of it to finish dismissing before its
    /// confirmation list can be presented.
    private var queuedImportPack: ParsedPack?

    init(store: BookSourceStore = .shared) {
        self.store = store
        importCoordinator = BookSourceImportCoordinator(store: store, route: .manage)
    }

    static let importContentTypes: [UTType] = [
        .json,
        .plainText,
        UTType(filenameExtension: "yds") ?? .data,
        UTType(filenameExtension: "mrs") ?? .data,
    ]

    // MARK: Opening

    /// Opens a route. 來源配置管理 asks for the source disclaimer as it opens, and 資源庫's •••,
    /// which also opened routes until 2026-10-27, did not: a reader who has not accepted it sees it
    /// first, and the route follows its dismissal.
    func begin(_ route: BookSourceAddRoute) {
        guard let route = disclaimer.pass(route) else { return }
        switch route {
        case .add: showsEditor = true
        case .local: showsImport = true
        case .network: showsNetworkImport = true
        }
    }

    var showsDisclaimer: Bool {
        get { disclaimer.isPresented }
        set { disclaimer.isPresented = newValue }
    }

    func acceptDisclaimer() {
        disclaimer.accept()
    }

    func afterDisclaimerDismissal() {
        disclaimer.afterDismissal().map(begin)
    }

    /// iOS 17's chooser in place of the 「+」 menu.
    func openChooser() {
        chooserSequence.cancel()
        showsChooser = true
    }

    func choose(_ route: BookSourceAddRoute) {
        chooserSequence.select(route)
    }

    func afterChooserDismissal() {
        chooserSequence.consumeAfterDismissal().map(begin)
    }

    // MARK: Local import

    func requestFileImport() {
        if BookSourceImportPresentationPolicy.requiresFirstLevelImporter {
            fileImportSequence.select(.document)
            showsImport = false
        } else {
            showsImportFile = true
        }
    }

    func cancelImport() {
        fileImportSequence.cancel()
        showsImport = false
        importJSON = ""
    }

    /// The import sheet dismisses for two different reasons — the reader picked 從文件選取, or a
    /// parsed pack is waiting for review. Only one is ever pending.
    func afterImportSheetDismissal() {
        if fileImportSequence.consumeAfterDismissal() == .document {
            showsFirstLevelImportFile = true
        }
        presentQueuedImportReview()
    }

    func handleImportFile(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            let isSecurityScoped = url.startAccessingSecurityScopedResource()
            defer {
                if isSecurityScoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            let data: Data
            do {
                data = try BookSourceStore.importData(contentsOf: url)
            } catch let error as BookSourceStore.ImportError {
                fail(error.localizedDescription)
                return
            } catch {
                AppLogger.error("Book source file could not be read", error: error,
                                context: ["extension": url.pathExtension])
                fail(localized("無法讀取文件"))
                return
            }
            do {
                queueImportReview(try parse(data, fileExtension: url.pathExtension))
            } catch {
                fail(error.localizedDescription)
            }
        case .failure(let error):
            fail(error.localizedDescription)
        }
    }

    func importText(_ json: String) {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            queueImportReview(try parse(Data(trimmed.utf8), fileExtension: "json"))
        } catch {
            fail(error.localizedDescription)
        }
    }

    // MARK: Network import

    func cancelNetworkImport() {
        showsNetworkImport = false
        importURLString = ""
    }

    func importFromNetwork() {
        let urlString = importURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: urlString) else {
            fail(localized("無效的 URL"))
            return
        }
        networkImportLoading = true
        importRequest += 1
        let asked = draft
        Task {
            defer { networkImportLoading = false }
            let data: Data
            do {
                (data, _) = try await URLSession.trusting.data(from: url)
            } catch {
                if asked.stands(in: draft) { fail(error.localizedDescription) }
                return
            }
            guard asked.stands(in: draft) else { return }
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                fail(localized("無法解析伺服器回應"))
                return
            }
            // `queueImportReview` closes this sheet and sequences the review list.
            importText(text)
        }
    }

    /// 粘貼源: imports the clipboard's book-source JSON (or fetches it when the clipboard holds
    /// a URL), through the same import path as 本地導入.
    func pasteFromClipboard() {
        guard let text = UIPasteboard.general.string,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            fail(localized("剪貼簿為空"))
            return
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            importURLString = trimmed
            importFromNetwork()
            return
        }
        importText(trimmed)
    }

    // MARK: Review

    /// The import sheet in front and what is typed in it. An import that had to wait goes on only
    /// while this is what it was asked with and no other was asked for: it would clear newer text
    /// and close the sheet, or show the pack picked before the last one.
    private struct Draft: Equatable {
        let showsImport, showsNetworkImport: Bool
        let json, urlString: String
        let request: Int

        /// Whether an import asked for with this goes on now that the flow holds `current`.
        /// 粘貼源 has no sheet of its own, so one opened since does not cancel it.
        func stands(in current: Draft) -> Bool {
            let hadNoSheet = !showsImport && !showsNetworkImport
            return self == current
                || hadNoSheet && json == current.json && urlString == current.urlString && request == current.request
        }
    }

    /// Counts the imports asked for: two files picked one after the other leave the same sheet.
    private var importRequest = 0

    private var draft: Draft {
        Draft(showsImport: showsImport, showsNetworkImport: showsNetworkImport, json: importJSON, urlString: importURLString,
              request: importRequest)
    }

    /// A 語音源 (Legado HttpTTS) pack goes to its own list, decided by the classifier that
    /// sorts shared files, so both routes agree. Without this, `parseForImport` decoded it into
    /// 來源配置 with every field empty, since each `BookSource` field decodes leniently.
    private func parse(_ data: Data, fileExtension: String) throws -> ParsedPack {
        let classification: SharedImportPayloadClassification?
        do {
            classification = try SharedImportPayloadClassifier.classify(
                data: data,
                fileExtension: fileExtension,
                suggestedFilename: nil
            )
        } catch {
            // Not text the classifier can sort; the 來源配置 parser below says why it fails.
            classification = nil
        }
        if classification == .ttsSources {
            return .ttsSources(try TTSSourceJSONParser.parse(data: data))
        }
        return .bookSources(try store.parseForImport(data: data, fileExtension: fileExtension))
    }

    /// Nothing is written until the reader confirms: every route parses, then shows the
    /// confirmation list. When a sheet is still on screen the list waits for its real
    /// `onDismiss`: presenting on the frame the previous sheet dismisses is unreliable.
    ///
    /// A 來源配置 pack is compared with the library, so it waits for the library's read; when
    /// that fails, the sheet stays as it is, with what was pasted or typed.
    private func queueImportReview(_ pack: ParsedPack) {
        guard case .bookSources = pack else { return showReview(pack) }
        importRequest += 1
        let asked = draft
        store.whenRead { [weak self] isLoaded in
            guard let self, asked.stands(in: draft) else { return }
            guard isLoaded else { return fail(BookSourceStore.ImportError.libraryUnreadable.localizedDescription) }
            showReview(pack)
        }
    }

    private func showReview(_ pack: ParsedPack) {
        importJSON = ""
        importURLString = ""
        if showsImport || showsNetworkImport {
            queuedImportPack = pack
            showsImport = false
            showsNetworkImport = false
        } else {
            present(pack)
        }
    }

    func presentQueuedImportReview() {
        guard let pack = queuedImportPack else { return }
        queuedImportPack = nil
        present(pack)
    }

    private func present(_ pack: ParsedPack) {
        switch pack {
        case .bookSources(let sources):
            do {
                try importCoordinator.present(sources: sources)
            } catch {
                fail(error.localizedDescription)
            }
        case .ttsSources(let sources):
            ttsSourceReview = PendingTTSSourceReview(sources: sources)
        }
    }

    func commitImportReview() {
        do {
            let count = try importCoordinator.confirmImport()
            message = Message(isError: false, text: String(format: localized("成功匯入 %d 個來源配置"), count))
        } catch {
            fail(error.localizedDescription)
        }
    }

    /// The screen in front, which shows `message`: an alert on a screen under a sheet does not
    /// appear until the sheet is gone, and a refusal keeps the sheet.
    enum MessageHost { case screen, importSheet, networkSheet, review }

    var messageHost: MessageHost {
        if importCoordinator.pending != nil { return .review }
        if showsImport { return .importSheet }
        return showsNetworkImport ? .networkSheet : .screen
    }

    private func fail(_ text: String) {
        message = Message(isError: true, text: text)
    }
}

// MARK: - Presentations

extension View {
    /// The flow's sheets, pickers and outcome alert, on the screen that opens it.
    func bookSourceAddFlow(_ flow: BookSourceAddFlow) -> some View {
        modifier(BookSourceAddFlowPresentations(flow: flow, coordinator: flow.importCoordinator))
    }
}

private struct BookSourceAddFlowPresentations: ViewModifier {
    @ObservedObject var flow: BookSourceAddFlow
    @ObservedObject var coordinator: BookSourceImportCoordinator

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $flow.showsChooser, onDismiss: flow.afterChooserDismissal) {
                AdaptiveSheetContainer(maxWidth: DSLayout.readableCompactWidth) {
                    DismissalSequencedActionChooser(
                        title: localized("新增來源配置"),
                        actions: BookSourceAddRoute.allCases.map(\.chooserAction),
                        onSelect: flow.choose
                    )
                }
            }
            .sheet(isPresented: $flow.showsEditor) {
                AdaptiveSheetContainer(maxWidth: DSLayout.readableExpandedWidth) {
                    BookSourceEditView(source: BookSource()) { source in
                        try flow.store.add(source)
                    }
                }
            }
            .sheet(isPresented: $flow.showsImport, onDismiss: flow.afterImportSheetDismissal) {
                AdaptiveSheetContainer(maxWidth: DSLayout.readablePanelWidth) {
                    BookSourceImportSheet(flow: flow)
                }
                .messageAlert(of: flow, on: .importSheet)
            }
            .fileImporter(
                isPresented: $flow.showsFirstLevelImportFile,
                allowedContentTypes: BookSourceAddFlow.importContentTypes,
                onCompletion: flow.handleImportFile
            )
            .sheet(isPresented: $flow.showsNetworkImport, onDismiss: flow.presentQueuedImportReview) {
                AdaptiveSheetContainer(maxWidth: DSLayout.readablePanelWidth) {
                    BookSourceNetworkImportSheet(flow: flow)
                }
                .messageAlert(of: flow, on: .networkSheet)
            }
            .sheet(item: $coordinator.pending) { _ in
                BookSourceImportReviewSheet(
                    coordinator: coordinator,
                    onConfirm: flow.commitImportReview,
                    onCancel: { coordinator.cancel() }
                )
                .messageAlert(of: flow, on: .review)
            }
            .ttsSourceImportReview($flow.ttsSourceReview) { count in
                flow.message = BookSourceAddFlow.Message(
                    isError: false,
                    text: String(format: localized("已匯入 %d 個語音源"), count)
                )
            }
            .fullScreenCover(isPresented: $flow.showsDisclaimer, onDismiss: flow.afterDisclaimerDismissal) {
                SourceDisclaimerView { flow.acceptDisclaimer() }
            }
            .messageAlert(of: flow, on: .screen)
    }
}

private struct BookSourceAddFlowMessageAlert: ViewModifier {
    @ObservedObject var flow: BookSourceAddFlow
    let host: BookSourceAddFlow.MessageHost

    func body(content: Content) -> some View {
        content.alert(
            flow.message?.isError == true ? localized("操作失敗") : localized("完成"),
            isPresented: Binding(
                get: { flow.message != nil && flow.messageHost == host },
                set: { if !$0, flow.messageHost == host { flow.message = nil } }
            )
        ) {
            Button(localized("確定"), role: .cancel) {}
        } message: {
            Text(flow.message?.text ?? "")
        }
    }
}

private extension View {
    func messageAlert(of flow: BookSourceAddFlow, on host: BookSourceAddFlow.MessageHost) -> some View {
        modifier(BookSourceAddFlowMessageAlert(flow: flow, host: host))
    }
}

// MARK: - Controls

/// The flow's three routes, as menu items.
struct BookSourceAddMenuItems: View {
    let flow: BookSourceAddFlow

    var body: some View {
        Button {
            flow.begin(.add)
        } label: {
            Label(localized(BookSourceAddRoute.add.titleKey), systemImage: BookSourceAddRoute.add.systemImage)
        }
        Divider()
        ForEach([BookSourceAddRoute.local, .network], id: \.self) { route in
            Button {
                flow.begin(route)
            } label: {
                Label(localized(route.titleKey), systemImage: route.systemImage)
            }
        }
    }
}

/// 來源配置管理's 「+」: a native menu from iOS 18; on iOS 17 a chooser, since every route is a
/// sheet or a document picker, which a still-dismissing menu can drop.
struct BookSourceAddToolbarControl: View {
    let flow: BookSourceAddFlow

    var body: some View {
        if MenuModalPresentationPolicy.requiresDismissalSequencedChooser {
            Button {
                flow.openChooser()
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel(localized("新增來源配置"))
        } else {
            Menu {
                BookSourceAddMenuItems(flow: flow)
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel(localized("新增來源配置"))
        }
    }
}

// MARK: - Sheets

private struct BookSourceImportSheet: View {
    @ObservedObject var flow: BookSourceAddFlow

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle").foregroundColor(DSColor.accent)
                    Text(localized("貼上 Legado 格式的來源配置 JSON（支援單個 {} 或陣列 []），或選取 .json 文件。"))
                        .font(DSFont.caption).foregroundColor(DSColor.textSecondary)
                }
                .padding()
                .background(DSColor.accent.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .padding()

                TextEditor(text: $flow.importJSON)
                    .font(DSFont.fixed(size: 13, design: .monospaced))
                    .padding(8)
                    .background(Color.secondary.opacity(0.15))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal)
                    .frame(maxHeight: 280)

                Button {
                    flow.requestFileImport()
                } label: {
                    Label(localized("從文件選取 .json"), systemImage: "doc.badge.plus")
                        .frame(maxWidth: .infinity).padding()
                        .background(Color.secondary.opacity(0.15))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .padding(.horizontal)
                }
                .buttonStyle(.plain)
                .padding(.top, 12)

                Spacer()
            }
            .navigationTitle(localized("匯入來源配置"))
            .toolbarTitleDisplayMode(.inline)
            .themedAppSurface(for: .settings)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        flow.cancelImport()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(localized("關閉"))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        flow.importText(flow.importJSON)
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel(localized("匯入"))
                    .disabled(flow.importJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .fileImporter(
            isPresented: $flow.showsImportFile,
            allowedContentTypes: BookSourceAddFlow.importContentTypes,
            onCompletion: flow.handleImportFile
        )
    }
}

private struct BookSourceNetworkImportSheet: View {
    @ObservedObject var flow: BookSourceAddFlow

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "network").foregroundColor(DSColor.accent)
                    Text(localized("輸入來源配置 JSON 的網路地址，支援直接返回 JSON 的 URL。"))
                        .font(DSFont.caption).foregroundColor(DSColor.textSecondary)
                }
                .padding()
                .background(DSColor.accent.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .padding()

                TextField("https://example.com/booksource.json", text: $flow.importURLString)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(.horizontal)

                if flow.networkImportLoading {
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
                        flow.cancelNetworkImport()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(localized("關閉"))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        flow.importFromNetwork()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel(localized("匯入"))
                    .disabled(
                        flow.importURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || flow.networkImportLoading)
                }
            }
        }
    }
}

#if DEBUG
#Preview("網路導入") {
    BookSourceNetworkImportSheet(flow: BookSourceAddFlow())
}

#Preview("匯入來源配置") {
    BookSourceImportSheet(flow: BookSourceAddFlow())
}
#endif
