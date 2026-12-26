import SwiftUI

enum ReaderDownloadStartOption: String, CaseIterable, Identifiable {
    case currentChapter
    case firstChapter

    var id: String { rawValue }

    var title: String {
        switch self {
        case .currentChapter:
            return localized("從當前章開始")
        case .firstChapter:
            return localized("從第一章開始")
        }
    }
}

struct ReaderDownloadOptionsView: View {
    let bookId: UUID
    let bookTitle: String
    let currentChapterIndex: Int
    let totalChapters: Int
    let onStart: (Int, Int) -> Void
    let onPause: () -> Void
    let onResume: () -> Void
    let onSkipFailed: () -> Void
    let onRemove: () -> Void
    let onClose: () -> Void

    @EnvironmentObject private var store: BookStore

    @State private var startOption: ReaderDownloadStartOption = .currentChapter
    @State private var chapterCount: Double
    @State private var chapterCountText: String
    @State private var isAddingRange = false

    init(
        bookId: UUID,
        bookTitle: String,
        currentChapterIndex: Int,
        totalChapters: Int,
        onStart: @escaping (Int, Int) -> Void,
        onPause: @escaping () -> Void,
        onResume: @escaping () -> Void,
        onSkipFailed: @escaping () -> Void,
        onRemove: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.bookId = bookId
        self.bookTitle = bookTitle
        self.currentChapterIndex = max(0, currentChapterIndex)
        self.totalChapters = max(0, totalChapters)
        self.onStart = onStart
        self.onPause = onPause
        self.onResume = onResume
        self.onSkipFailed = onSkipFailed
        self.onRemove = onRemove
        self.onClose = onClose

        let safeTotal = max(1, totalChapters)
        let safeCurrent = min(max(0, currentChapterIndex), safeTotal - 1)
        let defaultCount = min(50, max(1, safeTotal - safeCurrent))
        _chapterCount = State(initialValue: Double(defaultCount))
        _chapterCountText = State(initialValue: "\(defaultCount)")
    }

    private var book: ReadingBook? { store.readingBook(id: bookId) }
    private var downloadState: BookOfflineDownloadState { book?.offlineDownloadState ?? .none }

    private enum Mode { case range, progress, completed }
    private var mode: Mode {
        switch downloadState {
        case .downloading, .paused:
            return .progress
        case .failed, .partial:
            return book?.offlineDownloadTask != nil ? .progress : .range
        case .available:
            return isAddingRange ? .range : .completed
        case .none:
            return .range
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                switch mode {
                case .range:
                    rangeSections
                case .progress:
                    progressSections
                case .completed:
                    completedSections
                }
            }
            .softScrollEdges()
            .navigationTitle(localized("下載章節"))
            .toolbarTitleDisplayMode(.inline)
            .themedAppSurface(for: .settings)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        onClose()
                    } label: {
                        BarButtonLabel(localized("關閉"), systemImage: "xmark")
                    }
                }
                if mode == .range {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            onStart(selectedStartIndex, Int(chapterCount.rounded()))
                        } label: {
                            BarButtonLabel(localized("完成"), systemImage: "checkmark")
                        }
                        .disabled(totalChapters <= 0)
                    }
                }
            }
        }
    }

    @ViewBuilder private var rangeSections: some View {
        Section {
            VStack(alignment: .leading, spacing: DSSpacing.xs) {
                Text(bookTitle)
                    .font(DSFont.headline)
                    .lineLimit(2)
                    .foregroundStyle(DSColor.textPrimary)
                Text(summaryText)
                    .font(DSFont.caption)
                    .foregroundColor(DSColor.textSecondary)
            }
            .padding(.vertical, DSSpacing.xs)
        }
        .interfaceSectionSurface()

        Section(header: Text(localized("下載範圍")).foregroundStyle(DSColor.textSecondary)) {
            Picker(localized("開始位置"), selection: $startOption) {
                ForEach(ReaderDownloadStartOption.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: startOption) { _, _ in
                clampChapterCountToCurrentMaximum()
            }

            HStack {
                Text(localized("開始章節"))
                    .foregroundStyle(DSColor.textPrimary)
                Spacer()
                Text(String(format: localized("第 %d 章"), selectedStartIndex + 1))
                    .foregroundColor(DSColor.textSecondary)
            }
        }
        .interfaceSectionSurface()

        Section(header: Text(localized("章數")).foregroundStyle(DSColor.textSecondary)) {
            if maxSelectableCount > 1 {
                Slider(
                    value: Binding(
                        get: { chapterCount },
                        set: { updateChapterCount(Int($0.rounded())) }
                    ),
                    in: 1...Double(maxSelectableCount),
                    step: 1
                )
                .labelsHidden()
                .accessibilityLabel(localized("章數"))
                .accessibilityValue(chapterCountText)
            }

            HStack {
                Text(localized("手動輸入"))
                    .foregroundStyle(DSColor.textPrimary)
                Spacer()
                TextField(localized("章數"), text: $chapterCountText)
                    .labelsHidden()
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 96)
                    .onChange(of: chapterCountText) { _, newValue in
                        updateChapterCountText(newValue)
                    }
            }

            Text(String(format: localized("最多可下載 %d 章"), maxSelectableCount))
                .font(DSFont.caption)
                .foregroundColor(DSColor.textSecondary)
        }
        .interfaceSectionSurface()

        if totalChapters <= 0 {
            Section {
                Label(localized("沒有可下載章節"), systemImage: "exclamationmark.triangle")
                    .foregroundColor(DSColor.textSecondary)
            }
            .interfaceSectionSurface()
        }
    }

    @ViewBuilder private var progressSections: some View {
        Section {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                Text(bookTitle)
                    .font(DSFont.headline)
                    .lineLimit(2)
                    .foregroundStyle(DSColor.textPrimary)
                HStack {
                    Text(statusTitle)
                        .font(DSFont.subheadline)
                        .foregroundColor(DSColor.textSecondary)
                    Spacer()
                    Text("\(completedCount)/\(totalCount)")
                        .font(DSFont.caption.monospacedDigit())
                        .foregroundColor(DSColor.textSecondary)
                }
                ProgressView(value: progressValue)
                    .tint(downloadState == .downloading ? DSColor.accent : DSColor.textSecondary)
            }
            .padding(.vertical, DSSpacing.xs)
        }
        .interfaceSectionSurface()

        if let task = clampedTask, !task.failedChapters.isEmpty {
            Section(header: Text(localized("失敗章節")).foregroundStyle(DSColor.textSecondary)) {
                Text(String(format: localized("%d 章失敗"), task.failedChapters.count))
                    .foregroundColor(DSColor.textSecondary)
                ForEach(task.failedChapters.values.sorted { $0.chapterIndex < $1.chapterIndex }.prefix(3), id: \.chapterIndex) { failure in
                    Text(failure.title)
                        .font(DSFont.caption)
                        .foregroundStyle(DSColor.textPrimary)
                }
            }
            .interfaceSectionSurface()
        }

        Section {
            Button {
                if downloadState == .downloading {
                    onPause()
                } else {
                    onResume()
                }
            } label: {
                Label(
                    downloadState == .downloading
                        ? localized("暫停下載")
                        : (downloadState == .partial || downloadState == .failed
                            ? localized("重試失敗章節")
                            : localized("繼續下載")),
                    systemImage: downloadState == .downloading ? "pause.fill" : "arrow.clockwise"
                )
            }
            if hasFailedChapters && downloadState != .downloading {
                Button {
                    onSkipFailed()
                } label: {
                    Label(localized("略過失敗章節"), systemImage: "forward.end")
                }
            }
            if downloadState != .downloading {
                Button(role: .destructive) {
                    onRemove()
                } label: {
                    Label(localized("移除"), systemImage: "trash")
                }
            }
        }
        .interfaceSectionSurface()
    }

    @ViewBuilder private var completedSections: some View {
        Section {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                Text(bookTitle)
                    .font(DSFont.headline)
                    .lineLimit(2)
                    .foregroundStyle(DSColor.textPrimary)
                HStack {
                    Label(localized("下載完成"), systemImage: "checkmark.circle.fill")
                        .font(DSFont.subheadline)
                        .foregroundColor(.green)
                    Spacer()
                    Text("\(completedCount)/\(totalCount)")
                        .font(DSFont.caption.monospacedDigit())
                        .foregroundColor(DSColor.textSecondary)
                }
            }
            .padding(.vertical, DSSpacing.xs)
        }
        .interfaceSectionSurface()

        Section {
            Button {
                isAddingRange = true
            } label: {
                Label(localized("新增下載範圍"), systemImage: "plus.circle")
            }
            Button(role: .destructive) {
                onRemove()
            } label: {
                Label(localized("移除"), systemImage: "trash")
            }
        }
        .interfaceSectionSurface()
    }

    private var clampedTask: BookOfflineDownloadTask? {
        book?.offlineDownloadTask?.clamped(to: max(totalChapters, 0))
    }

    private var completedCount: Int {
        clampedTask?.clampedCompletedChapterCount ?? book?.downloadedChapterCount ?? 0
    }

    private var totalCount: Int {
        clampedTask?.totalChapterCount ?? max(totalChapters, 1)
    }

    private var progressValue: Double {
        let total = max(totalCount, 1)
        return min(max(Double(completedCount) / Double(total), 0), 1)
    }

    private var hasFailedChapters: Bool {
        clampedTask?.failedChapters.isEmpty == false
    }

    private var statusTitle: String {
        switch downloadState {
        case .downloading:
            return localized("下載中")
        case .paused:
            return localized("已暫停")
        case .failed:
            return localized("下載失敗")
        case .available:
            return localized("下載完成")
        case .partial:
            return localized("部分完成")
        case .none:
            return localized("未下載")
        }
    }

    private var selectedStartIndex: Int {
        guard totalChapters > 0 else { return 0 }
        switch startOption {
        case .currentChapter:
            return min(max(currentChapterIndex, 0), totalChapters - 1)
        case .firstChapter:
            return 0
        }
    }

    private var maxSelectableCount: Int {
        max(1, totalChapters - selectedStartIndex)
    }

    private var selectedEndIndex: Int {
        min(totalChapters - 1, selectedStartIndex + Int(chapterCount.rounded()) - 1)
    }

    private var summaryText: String {
        guard totalChapters > 0 else { return localized("沒有可下載章節") }
        return String(
            format: localized("第 %d 到 %d 章，共 %d 章"),
            selectedStartIndex + 1,
            selectedEndIndex + 1,
            Int(chapterCount.rounded())
        )
    }

    private func updateChapterCount(_ value: Int) {
        let clamped = min(max(value, 1), maxSelectableCount)
        chapterCount = Double(clamped)
        chapterCountText = "\(clamped)"
    }

    private func updateChapterCountText(_ text: String) {
        let filtered = text.filter(\.isNumber)
        if filtered != text {
            chapterCountText = filtered
            return
        }
        guard let value = Int(filtered) else { return }
        let clamped = min(max(value, 1), maxSelectableCount)
        chapterCount = Double(clamped)
        if value != clamped {
            chapterCountText = "\(clamped)"
        }
    }

    private func clampChapterCountToCurrentMaximum() {
        updateChapterCount(Int(chapterCount.rounded()))
    }
}

// MARK: - Preview

#if DEBUG
#Preview {
    ReaderDownloadPreview.canvas(for: .partial)
}

/// Fake shelf so every download mode can be inspected in the canvas without a
/// real source or network.
private enum ReaderDownloadPreview {

    enum State {
        case range
        case downloading
        case partial
        case completed
    }

    private static let chapterCount = 120

    private static let books: [State: ReadingBook] = [
        .range: makeBook(title: "巫師：從合成寶石開始", state: .none, completed: 0),
        .downloading: makeBook(title: "劍來", state: .downloading, completed: 37),
        .partial: makeBook(title: "詭祕之主", state: .partial, completed: 80, failed: 3),
        .completed: makeBook(title: "全職高手", state: .available, completed: chapterCount),
    ]

    @MainActor static let store: BookStore = {
        let store = BookStore(
            metadataFileURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("reader_download_preview_meta.json")
        )
        store.books = Array(books.values)
        return store
    }()

    @MainActor
    static func canvas(for state: State) -> some View {
        let book = books[state] ?? makeBook(title: "預覽", state: .none, completed: 0)
        return ReaderDownloadOptionsView(
            bookId: book.id,
            bookTitle: book.title,
            currentChapterIndex: 12,
            totalChapters: chapterCount,
            onStart: { _, _ in },
            onPause: {},
            onResume: {},
            onSkipFailed: {},
            onRemove: {},
            onClose: {}
        )
        .environmentObject(store)
    }

    private static func makeBook(
        title: String,
        state: BookOfflineDownloadState,
        completed: Int,
        failed: Int = 0
    ) -> ReadingBook {
        var book = ReadingBook(title: title, source: "https://example.com", contentFilename: "")
        book.isOnline = true
        book.bookSourceId = UUID()
        book.contentPipelineKind = .html
        book.onlineChapters = (0..<chapterCount).map { index in
            OnlineChapterRef(
                index: index,
                title: "第 \(index + 1) 章",
                url: "https://example.com/\(index + 1)"
            )
        }
        if state != .none {
            var task = BookOfflineDownloadTask(requestedIndices: Set(0..<chapterCount))
            for index in 0..<completed {
                task.markCompleted(index)
            }
            for index in completed..<(completed + failed) {
                task.markFailed(
                    OfflineChapterFailure(
                        chapterIndex: index,
                        title: "第 \(index + 1) 章",
                        category: .network,
                        message: "preview",
                        occurredAt: Date()
                    )
                )
            }
            book.offlineDownloadTask = task
        }
        book.offlineDownloadState = state
        book.downloadedChapterCount = completed
        return book
    }
}
#endif
