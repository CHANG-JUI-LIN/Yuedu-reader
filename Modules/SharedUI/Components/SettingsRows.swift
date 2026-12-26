import SwiftUI

/// The rows settings screens are built from — 設定, 閱讀設定, 外觀主題, 主題自訂 — so every
/// row of every kind wears the same symbol at the same size, in the same colour, with its
/// title on the same line. Each wraps a native control; these only fix the label.
///
/// The symbol style is `IconConsistentLabelStyle`, the one `DSSettingsRow` has always used
/// on 設定, so the pages it opens look like part of it.
struct SettingsRowLabel: View {
    enum Role {
        /// A setting, a page, a toggle: the title reads as text.
        case standard
        /// Does something when tapped — 匯出, 匯入, 重設: the title takes the tint.
        case action
        /// Removes or overwrites something the user made.
        case destructive
    }

    let title: String
    let systemImage: String
    var role: Role = .standard

    init(_ title: String, systemImage: String, role: Role = .standard) {
        self.title = title
        self.systemImage = systemImage
        self.role = role
    }

    var body: some View {
        Label(title, systemImage: systemImage)
            .labelStyle(IconConsistentLabelStyle(themesIcon: role == .standard))
            .foregroundStyle(foreground)
    }

    private var foreground: AnyShapeStyle {
        switch role {
        case .standard: return AnyShapeStyle(DSColor.textPrimary)
        case .action: return AnyShapeStyle(.tint)
        case .destructive: return AnyShapeStyle(DSColor.destructive)
        }
    }
}

/// A title with its current value on the right: the label of a row that opens a page.
struct SettingsValueLabel: View {
    let title: String
    let systemImage: String
    let value: String

    var body: some View {
        LabeledContent {
            Text(value)
                .foregroundStyle(DSColor.textSecondary)
        } label: {
            SettingsRowLabel(title, systemImage: systemImage)
        }
    }
}

/// `LabeledContent(title, value:)` in the theme's text colours: the title as 主文字, the
/// value as 次級文字. The plain initializer draws both in the system's own colours, which
/// 外觀主題 › 文字顏色 cannot reach. Layout and VoiceOver are LabeledContent's own.
struct ThemedLabeledContent: View {
    let title: String
    let value: String

    init(_ title: String, value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        LabeledContent {
            Text(value)
                .foregroundStyle(DSColor.textSecondary)
        } label: {
            Text(title)
                .foregroundStyle(DSColor.textPrimary)
        }
    }
}

/// A row whose title comes from the user's data — a group, a conversation, a rule — with a
/// value that keeps one place on every row: trailing, while a long title wraps beside it.
/// The automatic style puts the value underneath on just the rows whose title is long
/// (FB-361). At accessibility text sizes the value is underneath on every row.
struct TrailingValueLabeledContentStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        let configuration: Configuration
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize

        var body: some View {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                    configuration.label
                    value
                }
            } else {
                HStack(spacing: DSSpacing.md) {
                    configuration.label
                        .frame(maxWidth: .infinity, alignment: .leading)
                    value
                        .multilineTextAlignment(.trailing)
                }
            }
        }

        private var value: some View {
            configuration.content.foregroundStyle(DSColor.textSecondary)
        }
    }
}

extension LabeledContentStyle where Self == TrailingValueLabeledContentStyle {
    static var trailingValue: TrailingValueLabeledContentStyle { TrailingValueLabeledContentStyle() }
}

/// A rule in a settings list: its name over its pattern (a regex, a URL), which stays on one
/// line and truncates, and whether the rule is on.
struct SettingsRuleRowLabel: View {
    let name: String
    let pattern: String
    let isEnabled: Bool

    var body: some View {
        LabeledContent {
            Text(localized(isEnabled ? "已啟用" : "已停用"))
        } label: {
            VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                Text(name)
                    .foregroundStyle(DSColor.textPrimary)
                Text(pattern)
                    .font(DSFont.caption.monospaced())
                    .foregroundStyle(DSColor.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityHidden(true)
            }
        }
        .labeledContentStyle(.trailingValue)
    }
}

/// The label of a `ContentUnavailableView` in the theme's text colours: the title as 主文字,
/// the symbol as 次級文字 — what the view gives them itself, in the system's colours,
/// which 外觀主題 › 文字顏色 cannot reach. The description goes in 次級文字 at the call site.
///
/// The title also takes the global font itself: the view sets its own system font on its
/// label, over the app's (feedback #41). `DSFont.unavailableTitle` is the style it sets —
/// with no custom font the two draw identically (`GlobalAppTypographyTests`). The same goes
/// for the description, which each call site sets in `DSFont.unavailableDescription`.
///
/// A view drawn on the reading background passes the reader's own colours instead: the
/// app's would vanish on a dark reading theme in light mode.
struct UnavailableLabel: View {
    let title: String
    let systemImage: String
    let titleColor: Color?
    let symbolColor: Color?

    init(_ title: String, systemImage: String, titleColor: Color? = nil, symbolColor: Color? = nil) {
        self.title = title
        self.systemImage = systemImage
        self.titleColor = titleColor
        self.symbolColor = symbolColor
    }

    var body: some View {
        Label {
            Text(title)
                .font(DSFont.unavailableTitle)
                .foregroundStyle(titleColor ?? DSColor.textPrimary)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(symbolColor ?? DSColor.textSecondary)
        }
    }
}

/// The actions of a `ContentUnavailableView` in the global font: the view sets its own
/// system font on them as on its title (feedback #41).
struct UnavailableActions<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content.font(DSFont.unavailableAction)
    }
}

/// `ContentUnavailableView.search(text:)` in the global font and the theme's text colours:
/// the system's draws every word in its own font, which no modifier reaches.
struct UnavailableSearchView: View {
    let text: String

    var body: some View {
        ContentUnavailableView {
            UnavailableLabel(
                text.isEmpty ? localized("搜索無結果") : String(format: localized("沒有「%@」的結果"), text),
                systemImage: "magnifyingglass"
            )
        } description: {
            Text(localized("請檢查拼字或嘗試新的搜尋。"))
                .font(DSFont.unavailableDescription)
                .foregroundStyle(DSColor.textSecondary)
        }
    }
}

/// A value adjusted by dragging: title and value on one line, the slider under them.
struct SettingsSliderRow<Value: BinaryFloatingPoint>: View where Value.Stride: BinaryFloatingPoint {
    let title: String
    let systemImage: String
    /// Shown on the right and spoken as the slider's value — one string for both, so
    /// what VoiceOver says can never drift from what is on screen.
    let valueText: String
    @Binding var value: Value
    let range: ClosedRange<Value>
    let step: Value.Stride
    var isEnabled = true

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            LabeledContent {
                Text(valueText)
                    .monospacedDigit()
                    .foregroundStyle(DSColor.textSecondary)
            } label: {
                SettingsRowLabel(title, systemImage: systemImage)
            }
            // The slider below carries both; read once, not twice.
            .accessibilityHidden(true)

            Slider(value: $value, in: range, step: step)
                .disabled(!isEnabled)
                .accessibilityLabel(title)
                .accessibilityValue(valueText)
        }
        .opacity(isEnabled ? 1 : 0.45)
    }
}

/// A Pro control seen without Pro: its name, 需要 Pro and a lock, opening the paywall.
/// In view rather than hidden — a reader has to see a feature where it would be used
/// to want it (2026-09-27).
struct SettingsLockedRow: View {
    let title: String
    let systemImage: String
    let onOpenPaywall: () -> Void

    var body: some View {
        Button(action: onOpenPaywall) {
            LabeledContent {
                HStack(spacing: DSSpacing.xs) {
                    Text(localized("需要 Pro"))
                    Image(systemName: "lock.fill")
                        .font(DSFont.caption)
                }
                .foregroundStyle(DSColor.textSecondary)
                // Spoken once, as the row's value below.
                .accessibilityHidden(true)
            } label: {
                SettingsRowLabel(title, systemImage: systemImage)
            }
        }
        .accessibilityValue(localized("需要 Pro"))
    }
}

#Preview {
    Form {
        Section {
            NavigationLink {} label: {
                SettingsValueLabel(title: "排版生效範圍", systemImage: "paintpalette", value: "全部跟隨全域")
            }
            Toggle(isOn: .constant(true)) {
                SettingsRowLabel("粗體", systemImage: "bold")
            }
            SettingsSliderRow(
                title: "行距",
                systemImage: "arrow.up.and.down.text.horizontal",
                valueText: "1.65",
                value: .constant(1.65),
                range: 1.0...2.4,
                step: 0.05
            )
            Button {} label: {
                SettingsRowLabel("重設排版", systemImage: "arrow.counterclockwise", role: .action)
            }
            SettingsLockedRow(title: "正則高亮", systemImage: "text.magnifyingglass") {}
        }
    }
}

#Preview("無內容") {
    ContentUnavailableView {
        UnavailableLabel("此分組暫無意見回報", systemImage: "tray")
    } description: {
        Text("說明文字").font(DSFont.unavailableDescription).foregroundStyle(DSColor.textSecondary)
    } actions: {
        UnavailableActions {
            Button("重試") {}
        }
    }
}

#Preview("搜尋無結果") {
    UnavailableSearchView(text: "三體")
}

#Preview("規則") {
    List {
        Button {} label: {
            SettingsRuleRowLabel(name: "Part N", pattern: #"^\s*Part\s*\d+"#, isEnabled: true)
        }
        Button {} label: {
            SettingsRuleRowLabel(name: "第X章", pattern: #"^\s*第[零一二三四五六七八九十百千萬万\d]+章[^\n]*"#, isEnabled: true)
        }
        Button {} label: {
            SettingsRuleRowLabel(name: "字典", pattern: "https://example.com/dictionary/search?type=all&word={{key}}", isEnabled: false)
        }
    }
}

#Preview("規則（輔助使用字級）") {
    List {
        Button {} label: {
            SettingsRuleRowLabel(name: "Part N", pattern: #"^\s*Part\s*\d+"#, isEnabled: true)
        }
        Button {} label: {
            SettingsRuleRowLabel(name: "第X章", pattern: #"^\s*第[零一二三四五六七八九十百千萬万\d]+章[^\n]*"#, isEnabled: true)
        }
        Button {} label: {
            SettingsRuleRowLabel(name: "字典", pattern: "https://example.com/dictionary/search?type=all&word={{key}}", isEnabled: false)
        }
    }
    .environment(\.dynamicTypeSize, .accessibility3)
}

#Preview("長標題") {
    List {
        ThemedLabeledContent("短名", value: "3 本")
        ThemedLabeledContent("很長的分組名稱很長的分組名稱很長的分組名稱", value: "3 本")
    }
    .labeledContentStyle(.trailingValue)
}
