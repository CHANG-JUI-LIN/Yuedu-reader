import SwiftUI

/// The toolbar's Aa popover: 字體大小, 閱讀背景 and 雙頁, in the order of the iOS reader's panel.
struct MacReaderAppearancePanel: View {
    @Bindable var appearance: MacReaderAppearance
    /// Whether the window has room for two pages; without it 雙頁 is dimmed.
    let holdsTwoPages: Bool

    private static let width: CGFloat = 320
    private static let tileHeight: CGFloat = 56
    /// The taller of the two glyphs: both buttons are as high.
    private static let buttonHeight: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.lg) {
            fontSizeRow
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                Text(localized("閱讀背景"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: DSSpacing.sm) {
                    ForEach(ReaderTheme.allCases, id: \.self, content: backgroundButton)
                }
            }
            Toggle(isOn: $appearance.allowsTwoPages) {
                Text(localized("雙頁")).frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .disabled(!holdsTwoPages)
        }
        .padding(DSSpacing.lg)
        .frame(width: Self.width)
    }

    /// The size between the two buttons that change it. VoiceOver finds one adjustable 字體大小.
    private var fontSizeRow: some View {
        HStack(spacing: DSSpacing.sm) {
            Button { appearance.stepFontSize(by: -1) } label: {
                Image(systemName: "textformat.size.smaller").frame(maxWidth: .infinity, minHeight: Self.buttonHeight)
            }
            .disabled(!appearance.canShrinkFont)
            Text(appearance.fontSize, format: .number.precision(.fractionLength(0)))
                .monospacedDigit()
                .frame(minWidth: DSSpacing.xxl)
            Button { appearance.stepFontSize(by: 1) } label: {
                Image(systemName: "textformat.size.larger").frame(maxWidth: .infinity, minHeight: Self.buttonHeight)
            }
            .disabled(!appearance.canEnlargeFont)
        }
        .controlSize(.large)
        .buttonRepeatBehavior(.enabled)
        .accessibilityStepper(
            localized("字體大小"),
            valueText: String(format: localized("ReaderOverlay.Format.Points"), Int(appearance.fontSize)),
            onIncrement: { appearance.stepFontSize(by: 1) },
            onDecrement: { appearance.stepFontSize(by: -1) }
        )
    }

    private func backgroundButton(_ theme: ReaderTheme) -> some View {
        let isWorn = appearance.style.theme == theme
        return Button { appearance.pick(theme) } label: {
            Text(theme.localizedTitle)
                .font(.caption)
                .lineLimit(2)
                .foregroundStyle(Color(nsColor: theme.builtInTextColor))
                .frame(maxWidth: .infinity, minHeight: Self.tileHeight)
                .background(Color(nsColor: theme.builtInBackgroundColor), in: .rect(cornerRadius: DSRadius.md))
                .overlay {
                    RoundedRectangle(cornerRadius: DSRadius.md)
                        .strokeBorder(isWorn ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator), lineWidth: isWorn ? 2 : 1)
                }
                .contentShape(.rect(cornerRadius: DSRadius.md))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isWorn ? .isSelected : [])
    }
}

#Preview {
    MacReaderAppearancePanel(appearance: MacReaderAppearance(), holdsTwoPages: true)
}
