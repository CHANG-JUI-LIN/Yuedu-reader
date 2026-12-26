import SwiftUI

/// Which failure bucket the results list is filtered to (Legado failure categories).
private enum ResultFilter: Hashable { case all, ruleMissing, parseFailed, environment }

/// Rows of the result sheet, in order.
private enum CheckListItem: Hashable {
    case progress
    case failureFilter
    /// Index into `BookSourceHealthChecker.items`.
    case result(Int)
    case summary
}

struct BookSourceCheckView: View {
    @ObservedObject var checker: BookSourceHealthChecker
    @Environment(\.dismiss) private var dismiss
    @State private var filter: ResultFilter = .all

    private var failedCount: Int { checker.failedIndices.count }

    private func count(_ bucket: FailureCategory.Bucket) -> Int {
        checker.failedIndicesByBucket[bucket]?.count ?? 0
    }

    /// Rows for the current filter. The checker tallies failures as sources finish; this
    /// used to filter the whole run five times per render — per publication, over every
    /// item of a 50,000-source run.
    private var listItems: [CheckListItem] {
        var items: [CheckListItem] = [.progress]
        if failedCount > 0 {
            items.append(.failureFilter)
        }
        switch filter {
        case .all:
            items.append(contentsOf: checker.items.indices.lazy.map(CheckListItem.result))
        case .ruleMissing:
            items.append(contentsOf: rows(for: .ruleMissing))
        case .parseFailed:
            items.append(contentsOf: rows(for: .parseFailed))
        case .environment:
            items.append(contentsOf: rows(for: .environment))
        }
        if !checker.isRunning, !checker.items.isEmpty {
            items.append(.summary)
        }
        return items
    }

    /// Failed rows in run order (the checker records them in completion order).
    private func rows(for bucket: FailureCategory.Bucket) -> [CheckListItem] {
        (checker.failedIndicesByBucket[bucket] ?? []).sorted().map(CheckListItem.result)
    }

    var body: some View {
        NavigationStack {
            AdaptiveSheetContainer(maxWidth: DSLayout.readableWideWidth) {
                Group {
                    if checker.items.isEmpty {
                        emptyView
                    } else {
                        resultList
                    }
                }
            }
            .navigationTitle(localized("來源配置驗證"))
            .toolbarTitleDisplayMode(.inline)
            .themedAppSurface(for: .settings)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        BarButtonLabel(localized("關閉"), systemImage: "xmark")
                    }
                    .accessibilityLabel(localized("關閉"))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if checker.isRunning {
                        Button {
                            checker.cancel()
                        } label: {
                            Image(systemName: "stop.fill")
                        }
                        .accessibilityLabel(localized("停止"))
                    } else if !checker.items.isEmpty {
                        Button {
                            checker.prepare(sources: checker.items.map(\.source))
                            Task { await checker.runAll() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .accessibilityLabel(localized("重新驗證"))
                    }
                }
            }
        }
    }

    // MARK: - Empty State

    private var emptyView: some View {
        ContentUnavailableView {
            UnavailableLabel(localized("沒有選取的來源配置"), systemImage: "waveform.and.magnifyingglass")
        }
    }

    // MARK: - Result List

    /// Only the rows on screen are built — see `HostedCollectionList`. Each publication
    /// refreshes the visible rows; the row order changes only with the filter.
    private var resultList: some View {
        let items = listItems
        let firstResult = items.first {
            if case .result = $0 { return true }
            return false
        }
        return HostedCollectionList(
            items: items,
            // `cancel()` flips `isRunning` without a publication; the progress card and the
            // stage dots still have to repaint.
            contentVersion: checker.publicationVersion &* 2 + (checker.isRunning ? 1 : 0),
            showsSeparator: { item in
                if case .result = item { return true }
                return false
            },
            usesSystemMargins: { $0 != .failureFilter },
            drawsCellSurface: { $0 != .summary && $0 != .failureFilter },
            startsCard: { item in
                if case .result = item { return item == firstResult }
                return true
            }
        ) { item in
            switch item {
            case .progress:
                progressCard
            case .failureFilter:
                failureFilterBar
            case .result(let index):
                if checker.items.indices.contains(index) {
                    BookSourceCheckResultRow(item: checker.items[index])
                }
            case .summary:
                summaryFooter
            }
        }
        // Under the bars and down to the sheet's edge, like a `List`: placed above the home
        // indicator, the cards were cut off square there.
        .hostedListRunsUnderBars()
    }

    private var progressCard: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            HStack(spacing: DSSpacing.sm) {
                if checker.isRunning {
                    ProgressView().scaleEffect(0.9)
                    Text(localized("驗證中…"))
                        .font(DSFont.bodyBold)
                        .foregroundStyle(DSColor.textPrimary)
                } else {
                    Image(systemName: endedSymbol)
                        .foregroundColor(endedColor)
                        .accessibilityHidden(true)
                    Text(endedTitle)
                        .font(DSFont.bodyBold)
                        .foregroundStyle(DSColor.textPrimary)
                }
                Spacer()
                Text("\(checker.finishedCount)/\(checker.items.count)")
                    .font(DSFont.subheadline)
                    .foregroundColor(DSColor.textSecondary)
                    .monospacedDigit()
            }
            if !checker.isRunning, checker.stopReason == .backgroundTimeExpired {
                // Otherwise the stopped run reads as one that hung, or lost its results.
                Text(localized("背景執行時間用完，系統停止了驗證；已驗完的結果已儲存。"))
                    .font(DSFont.footnote)
                    .foregroundStyle(DSColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, DSSpacing.xs)
    }

    private var endedTitle: String {
        switch checker.stopReason {
        case nil: return localized("驗證完成")
        case .user?: return localized("已停止")
        case .backgroundTimeExpired?: return localized("已在背景停止")
        }
    }

    private var endedSymbol: String {
        switch checker.stopReason {
        case nil: return "checkmark.circle.fill"
        case .user?: return "stop.circle.fill"
        case .backgroundTimeExpired?: return "pause.circle.fill"
        }
    }

    private var endedColor: Color {
        switch checker.stopReason {
        case nil: return DSColor.success
        case .user?: return DSColor.textSecondary
        case .backgroundTimeExpired?: return DSColor.warning
        }
    }

    private var failureFilterBar: some View {
        SourceFilterBar {
            filterButton(.all, label: localized("全部"), count: checker.items.count)
            filterButton(.ruleMissing, label: localized("規則缺失"), count: count(.ruleMissing))
            filterButton(.parseFailed, label: localized("解析失效"), count: count(.parseFailed))
            filterButton(.environment, label: localized("環境問題"), count: count(.environment))
        }
        // The four just overrun the cards' width: they run on to the sheet's edge, not cut off
        // at the cards'.
        .scrollClipDisabled()
    }

    private func filterButton(_ value: ResultFilter, label: String, count: Int) -> some View {
        SourceFilterButton(label: label, count: count, selected: filter == value) { filter = value }
    }

    // MARK: - Footer

    private var summaryFooter: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            Text(
                String(
                    format: localized("共 %1$d 個來源配置，通過 %2$d 個"),
                    checker.items.count, checker.passedCount)
            )
            if let summary = checker.lastSummary {
                Text(summary)
            }
        }
        .dsSectionFooter()
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, DSSpacing.sm)
    }
}

// MARK: - Result Row

/// One source's five-stage result. Its own `View` struct, built only while on screen.
private struct BookSourceCheckResultRow: View {
    let item: BookSourceCheckItem

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            HStack(spacing: DSSpacing.sm) {
                healthIcon
                Text(
                    item.source.bookSourceName.isEmpty
                        ? localized("未命名來源配置") : item.source.bookSourceName
                )
                .font(DSFont.bodyBold)
                .foregroundColor(DSColor.textPrimary)
                .lineLimit(1)
                Spacer(minLength: DSSpacing.sm)
                if item.responseTime > 0 {
                    Text("\(item.responseTime)ms")
                        .font(DSFont.caption)
                        .foregroundColor(DSColor.textSecondary)
                        .monospacedDigit()
                }
            }

            if item.isFinished, !item.overallPass {
                HStack(spacing: DSSpacing.xs) {
                    Text(localized("失敗類型："))
                    Text(item.failureCategory?.title ?? localized("網站失效"))
                }
                .font(DSFont.caption)
                .foregroundColor(DSColor.textSecondary)
            }

            stageProgressRow
        }
        .padding(.vertical, DSSpacing.sm)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }

    @ViewBuilder
    private var healthIcon: some View {
        if !item.isFinished {
            if item.status == .testing {
                ProgressView().scaleEffect(0.7)
            } else {
                Circle()
                    .fill(DSColor.textDisabled.opacity(0.5))
                    .frame(width: 10, height: 10)
            }
        } else if item.overallPass {
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(DSColor.success)
                .font(DSFont.subheadline)
        } else if item.health == .contentError {
            Image(systemName: "doc.text.fill")
                .foregroundColor(DSColor.warning)
                .font(DSFont.subheadline)
        } else {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .foregroundColor(DSColor.warning)
                .font(DSFont.subheadline)
        }
    }

    private var stageProgressRow: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(ValidationStage.allCases) { stage in
                if stage.rawValue > 0 {
                    Rectangle()
                        .fill(connectorColor(before: stage))
                        .frame(height: 1)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 5)
                        .padding(.horizontal, 2)
                }
                stageColumn(stage)
            }
        }
    }

    private func stageColumn(_ stage: ValidationStage) -> some View {
        let outcome = item.outcome(stage)
        return VStack(spacing: 3) {
            stageDot(outcome.status)
            Text(stage.title)
                .font(DSFont.caption.weight(.semibold))
                .foregroundColor(DSColor.textPrimary)
            Text(outcome.summary.isEmpty ? "—" : outcome.summary)
                .font(DSFont.caption2)
                .foregroundColor(DSColor.textSecondary)
                .lineLimit(1)
        }
        .frame(minWidth: 52)
    }

    @ViewBuilder
    private func stageDot(_ status: StageStatus) -> some View {
        switch status {
        case .pending:
            Circle().fill(DSColor.textDisabled.opacity(0.4)).frame(width: 10, height: 10)
        case .running:
            ProgressView().scaleEffect(0.55).frame(width: 10, height: 10)
        case .pass:
            Circle().fill(DSColor.success).frame(width: 10, height: 10)
        case .fail:
            Circle().fill(DSColor.destructive).frame(width: 10, height: 10)
        case .skipped:
            Circle().fill(DSColor.textDisabled.opacity(0.4)).frame(width: 10, height: 10)
        }
    }

    private func connectorColor(before stage: ValidationStage) -> Color {
        guard let previous = ValidationStage(rawValue: stage.rawValue - 1) else {
            return DSColor.textDisabled.opacity(0.3)
        }
        return item.outcome(previous).status == .pass
            ? DSColor.success.opacity(0.5)
            : DSColor.textDisabled.opacity(0.3)
    }
}

#Preview("驗證結果列") {
    var failed = BookSourceCheckItem(
        source: BookSource(bookSourceUrl: "https://example.com", bookSourceName: "示例來源配置"))
    failed.stages = [
        StageOutcome(status: .pass, summary: "「我的」12 本"),
        StageOutcome(status: .skipped, summary: "—"),
        StageOutcome(status: .pass, summary: "搜索《示例》"),
        StageOutcome(status: .fail, summary: "目錄失效"),
        StageOutcome(status: .skipped, summary: "—"),
    ]
    failed.responseTime = 1_234
    failed.failureCategory = .tocEmpty
    let passed = BookSourceCheckItem(
        source: BookSource(bookSourceUrl: "https://example.org", bookSourceName: "通過的來源配置"))
    return VStack(alignment: .leading, spacing: DSSpacing.lg) {
        BookSourceCheckResultRow(item: failed)
        BookSourceCheckResultRow(item: passed)
    }
    .padding()
}
