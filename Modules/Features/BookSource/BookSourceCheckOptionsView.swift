import SwiftUI

/// Pre-run page (screenshot 1): explains the five validation stages, offers the
/// Legado check toggles and the bad/slow-source policy under "更多選項", and starts
/// the run. Presented from the source list; the run itself continues in the background
/// after dismissal.
struct BookSourceCheckOptionsView: View {
    let sourceCount: Int
    @State private var policy: BookSourceCheckPolicy
    let onStart: (BookSourceCheckPolicy) -> Void

    @Environment(\.dismiss) private var dismiss

    init(
        sourceCount: Int,
        initialPolicy: BookSourceCheckPolicy,
        onStart: @escaping (BookSourceCheckPolicy) -> Void
    ) {
        self.sourceCount = sourceCount
        self._policy = State(initialValue: initialPolicy)
        self.onStart = onStart
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DSSpacing.xl) {
                    Spacer(minLength: DSSpacing.xl)

                    Image(systemName: "waveform.and.magnifyingglass")
                        .font(DSFont.fixed(size: 48))
                        .foregroundColor(DSColor.accent)

                    VStack(spacing: DSSpacing.sm) {
                        Text(localized("準備驗證"))
                            .font(DSFont.title2.weight(.bold))
                            .foregroundStyle(DSColor.textPrimary)
                        Text(
                            String(
                                format: localized("將對 %d 個來源配置進行五階段驗證"), sourceCount)
                        )
                        .font(DSFont.subheadline)
                        .foregroundColor(DSColor.textSecondary)
                    }

                    stageCard

                    moreOptions

                    Button {
                        onStart(policy)
                        dismiss()
                    } label: {
                        HStack(spacing: DSSpacing.sm) {
                            Image(systemName: "play.fill")
                            Text(localized("開始驗證"))
                        }
                        .font(DSFont.bodyBold)
                        .foregroundStyle(DSColor.textOnAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, DSSpacing.md)
                        .background(DSColor.accent)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(sourceCount == 0)

                    Text(localized("驗證包含網絡請求，可能需要較長時間，請耐心等待"))
                        .font(DSFont.caption)
                        .foregroundColor(DSColor.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, DSSpacing.xl)
                .padding(.bottom, DSSpacing.xl)
            }
            .softScrollEdges()
            .scrollIndicators(.hidden)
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
            }
        }
    }

    private var stageCard: some View {
        VStack(alignment: .leading, spacing: DSSpacing.lg) {
            ForEach(ValidationStage.allCases) { stage in
                HStack(alignment: .top, spacing: DSSpacing.md) {
                    Image(systemName: stage.symbol)
                        .font(DSFont.body)
                        .foregroundColor(stageColor(stage))
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Stage \(stage.rawValue + 1) · \(stage.longTitle)")
                            .font(DSFont.bodyBold)
                            .foregroundStyle(DSColor.textPrimary)
                        Text(stage.explanation)
                            .font(DSFont.caption)
                            .foregroundColor(DSColor.textSecondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DSSpacing.lg)
        .interfaceCardSurface(in: RoundedRectangle(cornerRadius: DSRadius.lg, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: DSRadius.lg, style: .continuous))
    }

    private func stageColor(_ stage: ValidationStage) -> Color {
        switch stage {
        case .search:      return .blue
        case .discovery:   return .green
        case .detail:      return .orange
        case .toc:         return .teal
        case .content:     return .purple
        }
    }

    private var moreOptions: some View {
        DisclosureGroup {
            VStack(spacing: DSSpacing.md) {
                checkToggles

                Divider()

                if policy.checkSearch {
                    TextField(localized("測試關鍵字"), text: $policy.keyword)
                        .textFieldStyle(.roundedBorder)
                }

                Picker(localized("超時"), selection: $policy.timeoutSeconds) {
                    ForEach(BookSourceCheckPolicy.timeoutOptionsSeconds, id: \.self) { seconds in
                        Text(String(format: localized("%d 秒"), seconds)).tag(seconds)
                    }
                }
                .pickerStyle(.segmented)

                Divider()

                Picker(localized("失效來源配置處理"), selection: $policy.badAction) {
                    ForEach(BookSourceCheckPolicy.BadAction.allCases) { action in
                        Text(action.title).tag(action)
                    }
                }
                .pickerStyle(.segmented)

                if policy.badAction == .delete {
                    Text(localized("刪除無法復原，請謹慎選擇"))
                        .font(DSFont.caption)
                        .foregroundColor(DSColor.destructive)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Toggle(localized("停用過慢來源配置"), isOn: $policy.disableSlow)
                    .padding(.trailing, 2)

                if policy.disableSlow {
                    Picker(localized("過慢閾值"), selection: $policy.slowThresholdMs) {
                        ForEach(BookSourceCheckPolicy.slowOptionsMs, id: \.self) { ms in
                            Text(String(format: localized("%d 秒"), ms / 1000)).tag(ms)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }
            .padding(.top, DSSpacing.sm)
        } label: {
            Text(localized("更多選項"))
                .font(DSFont.subheadline.weight(.semibold))
                .foregroundColor(DSColor.textPrimary)
        }
        .padding(DSSpacing.md)
        .interfaceCardSurface(in: RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous))
    }

    /// Legado `CheckSource` toggles: 檢查搜索 / 檢查發現 / 檢查詳情 / 檢查目錄 / 檢查正文.
    /// The checkInfo/checkCategory/checkContent coupling matches Legado exactly
    /// (checkInfo=false skips the whole detail/toc/content chain).
    private var checkToggles: some View {
        VStack(spacing: DSSpacing.sm) {
            Toggle(localized("檢查搜索"), isOn: $policy.checkSearch)
            Toggle(localized("檢查發現"), isOn: $policy.checkDiscovery)
            Toggle(localized("檢查詳情"), isOn: $policy.checkInfo)
            Toggle(localized("檢查目錄"), isOn: $policy.checkCategory)
            Toggle(localized("檢查正文"), isOn: $policy.checkContent)
            // Legado-E's CheckSource.checkDomain (off) and wSourceComment (on).
            Toggle(localized("檢查域名"), isOn: $policy.checkDomain)
            Toggle(localized("失敗原因寫入源註釋"), isOn: $policy.writesErrorComment)
        }
        .padding(.trailing, 2)
    }
}

#Preview {
    BookSourceCheckOptionsView(
        sourceCount: 32,
        initialPolicy: BookSourceCheckPolicy()
    ) { _ in }
}
