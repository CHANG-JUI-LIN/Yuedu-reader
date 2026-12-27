import SwiftUI

/// The toolbar's Aa popover: what a reader changes while reading, in the order of the iOS reader's
/// panel (字體大小, 字體, 閱讀背景, then 翻頁 or 捲動 and 雙頁), and 閱讀設定… for the rest.
struct MacReaderAppearancePanel: View {
    @Bindable var appearance: MacReaderAppearance
    let options: Options
    /// Opens a sheet on the book's window, which this popover gives way to.
    let onOpen: (MacReaderSheet) -> Void

    /// What the open book has room and use for.
    struct Options {
        /// The window is wide enough for two pages: without it 雙頁 is dimmed.
        var holdsTwoPages = true
        /// The book's face is the reader's to choose.
        var allowsFont = true
        /// An EPUB with no face chosen is drawn in the book's own, not the system's.
        var hasBookFont = false
    }

    @Bindable private var settings = GlobalSettings.shared

    private static let width: CGFloat = 340
    private static let tileHeight: CGFloat = 52
    /// The taller of the two glyphs: both buttons are as high.
    private static let buttonHeight: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.lg) {
            fontSizeRow
            if options.allowsFont { fontPicker }
            backgrounds
            Picker(localized("翻頁方式"), selection: $appearance.scrolls) {
                Text(localized("翻頁")).tag(false)
                Text(localized("捲動")).tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Toggle(isOn: $appearance.allowsTwoPages) {
                Text(localized("雙頁")).frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .disabled(!options.holdsTwoPages || appearance.scrolls)
            Divider()
            Button(localized("Mac.ReaderSettings")) { onOpen(.settings) }
                .buttonStyle(.link)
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

    private var fontPicker: some View {
        Picker(localized("字體"), selection: $settings.selectedReaderFontPostScript) {
            Text(localized(options.hasBookFont ? "書籍預設字體" : "系統字體")).tag(String?.none)
            if !settings.userFonts.isEmpty { Divider() }
            ForEach(settings.userFonts, id: \.id) { font in
                Text(font.displayName).tag(Optional(font.postScriptName))
            }
        }
    }

    // MARK: - 閱讀背景

    /// The built-in backgrounds, every saved one by its name, and 自定義 to make another.
    private var backgrounds: some View {
        let worn = appearance.background
        return VStack(alignment: .leading, spacing: DSSpacing.sm) {
            Text(localized("閱讀背景"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: DSSpacing.sm), count: 4), spacing: DSSpacing.sm) {
                ForEach(ReaderTheme.allCases, id: \.self) { theme in
                    // While a saved background or the appearance theme paints the page, the built-in
                    // one it sits on is not the one in effect.
                    let isWorn = !worn.paintsWithAppearanceTheme && worn.customBackground == nil && worn.theme == theme
                    tile(theme.localizedTitle, text: theme.previewTextColor, fill: theme.previewBackgroundColor, isWorn: isWorn) {
                        appearance.pick(theme)
                    }
                }
                ForEach(appearance.savedBackgrounds) { background in savedTile(background, isWorn: worn.customBackground?.id == background.id) }
                Button { onOpen(.background(.new)) } label: {
                    Label(localized("自定義"), systemImage: "plus")
                        .labelStyle(.iconOnly)
                        .frame(maxWidth: .infinity, minHeight: Self.tileHeight)
                        .background(.quaternary, in: .rect(cornerRadius: DSRadius.md))
                        .contentShape(.rect(cornerRadius: DSRadius.md))
                }
                .buttonStyle(.plain)
                .help(localized("自定義"))
            }
        }
    }

    private func savedTile(_ background: ReaderCustomBackground, isWorn: Bool) -> some View {
        tile(background.name, text: Color(platformColor: AppearanceThemePreset.hex(background.resolvedTextColorHex)),
             fill: Color(platformColor: AppearanceThemePreset.hex(background.colorHex)),
             picture: background.imageFileName.flatMap(ReaderCustomBackgroundStorageManager.shared.thumbnail(fileName:)),
             isWorn: isWorn) {
            appearance.pick(background)
        }
        .contextMenu {
            Button(localized("編輯")) { onOpen(.background(.edit(background.id))) }
            Button(String(format: localized("刪除「%@」"), background.name), role: .destructive) {
                settings.deleteReaderCustomBackground(id: background.id)
            }
        }
    }

    private func tile(_ title: String, text: Color, fill: Color, picture: NSImage? = nil, isWorn: Bool,
                      pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            Text(title)
                .font(.caption)
                .lineLimit(2)
                .foregroundStyle(text)
                .padding(.horizontal, DSSpacing.xs)
                .frame(maxWidth: .infinity, minHeight: Self.tileHeight, maxHeight: Self.tileHeight)
                .background {
                    fill
                    if let picture { Image(nsImage: picture).resizable().scaledToFill() }
                }
                .clipShape(.rect(cornerRadius: DSRadius.md))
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
    MacReaderAppearancePanel(appearance: MacReaderAppearance(), options: .init()) { _ in }
}
