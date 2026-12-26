import SwiftUI

/// Which validation outcome the book-source list is filtered to.
enum ValidationListFilter: Hashable { case all, fetchError, contentError }

/// Row badge: last validation verdict + total time, shown under the source URL.
struct SourceValidationBadge: View {
    let summary: SourceValidationSummary?

    var body: some View {
        if let summary {
            HStack(spacing: DSSpacing.xs) {
                HStack(spacing: 3) {
                    Image(systemName: icon(summary.health))
                        .font(DSFont.fixed(size: 10))
                    Text(label(summary.health))
                        .font(DSFont.caption2.weight(.semibold))
                }
                .foregroundColor(color(summary.health))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(color(summary.health).opacity(0.14))
                .clipShape(Capsule())

                Text("\(summary.responseMs)ms")
                    .font(DSFont.caption2)
                    .foregroundColor(DSColor.textSecondary.opacity(0.8))
                    .monospacedDigit()
            }
            .padding(.top, 2)
        }
    }

    private func label(_ health: SourceHealth) -> String {
        switch health {
        case .passed:       return localized("驗證通過")
        case .fetchError:   return localized("抓取異常")
        case .contentError: return localized("正文異常")
        }
    }

    private func icon(_ health: SourceHealth) -> String {
        switch health {
        case .passed:       return "checkmark.circle.fill"
        case .fetchError:   return "exclamationmark.triangle.fill"
        case .contentError: return "doc.text.fill"
        }
    }

    private func color(_ health: SourceHealth) -> Color {
        switch health {
        case .passed:       return DSColor.success
        case .fetchError:   return DSColor.warning
        case .contentError: return DSColor.warning
        }
    }
}

/// Page buttons and one line of counts shown at the top of the book-source list.
/// Counts are computed by `BookSourceManagementModel` once per library or validation
/// change — this used to scan every source four times per render, trimming each
/// `exploreUrl` on the way. Before any run the failure pages read 0.
struct SourceValidationListHeader: View {
    let counts: BookSourceManagementModel.Counts
    @Binding var filter: ValidationListFilter
    /// Grouped ⇄ flat layout switch, parked at the trailing end of the page buttons.
    @Binding var grouped: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            pageButtons
            Text(String(
                format: localized("已啟用 %1$d / %2$d · 支援發現 %3$d"),
                counts.enabled, counts.total, counts.discover))
                .font(DSFont.footnote)
                .foregroundStyle(DSColor.textSecondary)
                .monospacedDigit()
        }
        .padding(.vertical, DSSpacing.sm)
    }

    /// 全部／抓取異常／正文異常. Each one is a page: switching clears the selection, and 全選
    /// takes only the page on screen.
    private var pageButtons: some View {
        HStack(spacing: DSSpacing.sm) {
            SourceFilterBar {
                pageButton(.all, label: localized("全部"), count: counts.total)
                pageButton(.fetchError, label: localized("抓取異常"), count: counts.fetchError)
                pageButton(.contentError, label: localized("正文異常"), count: counts.contentError)
            }
            groupingToggle
        }
    }

    /// Grouped ⇄ flat toggle. Icon-only, so the symbol is hidden from VoiceOver and the
    /// button carries the name itself — an `accessibilityLabel` alone would be shadowed by
    /// the SF Symbol's own element (docs/design.md §7.1).
    private var groupingToggle: some View {
        Button {
            grouped.toggle()
        } label: {
            Image(systemName: grouped ? "list.bullet.indent" : "list.bullet")
                .font(DSFont.subheadline)
                .foregroundColor(grouped ? DSColor.accent : DSColor.textSecondary)
                .frame(width: DSLayout.minimumTapTarget, height: DSLayout.minimumTapTarget)
                .contentShape(Rectangle())
                .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(localized("來源配置排列方式"))
        .accessibilityValue(localized(grouped ? "分組顯示" : "不分組"))
        .accessibilityHint(localized("點兩下切換分組與不分組"))
    }

    private func pageButton(_ value: ValidationListFilter, label: String, count: Int) -> some View {
        SourceFilterButton(label: label, count: count, selected: filter == value) { filter = value }
    }
}

// MARK: - Filter buttons
//
// One look for the book-source filter choices: 來源配置管理's 全部／抓取異常／正文異常 pages
// and 來源配置驗證's failure types.

/// A row of `SourceFilterButton`s. They keep their natural width and scroll sideways once a
/// large count (「全部 50,000」), a longer language or an accessibility text size makes them
/// wider than the row — instead of wrapping into circles or truncating their counts.
struct SourceFilterBar<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.horizontal) {
            glassGroup
                // Room for the glass edge inside the scroll view's clip.
                .padding(.vertical, DSSpacing.xs)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    /// iOS 26 blends neighbouring glass shapes only inside one container; earlier systems
    /// just lay the buttons out.
    @ViewBuilder
    private var glassGroup: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            GlassEffectContainer(spacing: DSSpacing.sm) { row }
        } else {
            row
        }
        #else
        row
        #endif
    }

    private var row: some View {
        HStack(spacing: DSSpacing.sm) { content }
    }
}

/// A system button with a text label. The label keeps one weight in both states, so choosing
/// it never changes the buttons' widths.
struct SourceFilterButton: View {
    let label: String
    let count: Int
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("\(label) \(count)")
                .font(DSFont.subheadline)
                .monospacedDigit()
                .lineLimit(1)
        }
        .sourceFilterButtonStyle(selected: selected)
        // The selected state is color only otherwise.
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private extension View {
    /// The selected choice: prominent (tinted) glass; the others: plain glass. Before
    /// iOS 26 the system bordered styles are the same pair of controls without the
    /// material.
    @ViewBuilder
    func sourceFilterButtonStyle(selected: Bool) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, *) {
            if selected {
                buttonStyle(.onAccentGlassProminent).buttonBorderShape(.capsule).tint(DSColor.accent)
            } else {
                buttonStyle(.glass).buttonBorderShape(.capsule)
            }
        } else {
            legacySourceFilterButtonStyle(selected: selected)
        }
        #else
        legacySourceFilterButtonStyle(selected: selected)
        #endif
    }

    @ViewBuilder
    func legacySourceFilterButtonStyle(selected: Bool) -> some View {
        if selected {
            buttonStyle(.onAccentProminent).buttonBorderShape(.capsule).tint(DSColor.accent)
        } else {
            buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
    }
}

#Preview {
    @Previewable @State var filter: ValidationListFilter = .all
    @Previewable @State var grouped = true
    SourceValidationListHeader(
        counts: BookSourceManagementModel.Counts(
            total: 29, enabled: 29, discover: 27, fetchError: 3, contentError: 1),
        filter: $filter,
        grouped: $grouped
    )
    .padding()
}
