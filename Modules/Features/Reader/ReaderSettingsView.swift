import YueduCoreText
import Combine
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct ReaderSettingsView: View {
    @Binding var fontSize: CGFloat
    @Binding var theme: ReaderTheme
    var readerSafeTop: CGFloat = 0
    var readerSafeBottom: CGFloat = 0
    /// 左右邊距's maximum for the page the reader is showing — wider on iPad, where it
    /// reaches the narrow column iPad used to force (`ReaderReadableWidthPolicy`).
    var pageMarginHUpperBound: CGFloat = ReaderReadableWidthPolicy.compactUpperBound
    /// The reader's window, not this sheet's, can show a spread when turned on its side
    /// (`ReaderSpreadPolicy.windowCanHoldSpread`): 頁面顯示 is offered only then.
    var readerWindowCanHoldSpread = false
    var capabilities: ReaderCapabilities = .reflowableText
    var allowsUserSelectedReaderFont = false
    var usesPublicationFontDefault = false
    var isVerticalWritingMode = false
    /// TXT and online books, which carry no writing mode of their own: 排版方向 shows.
    var allowsVerticalWritingMode = false
    var hasParagraphReviews = false
    var onOpenTouchZoneEditor: (() -> Void)?
    /// Hands an import — a font, a style, a layout — to the reader's first-level presenter.
    /// Nil in contexts that already are one; see `ReaderSettingsPresentationPolicy`.
    var onOpenStyleImporter: ((ReaderStyleImportRoute) -> Void)?
    /// iOS 17: hands the paywall to the reader's first-level presenter, as the importers
    /// above do — a sheet asked for from inside this sheet can be dropped there. Nil where
    /// this view presents it itself.
    var onOpenPaywall: ((PremiumFeature) -> Void)?

    @StateObject private var readerConfig = ReaderConfig.shared
    @Bindable private var settings = GlobalSettings.shared
    @ObservedObject private var subscriptionStore = SubscriptionStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var paywallFeature: PremiumFeature?
    @State private var layoutImportAlert: LayoutImportAlert?
    @State private var showingOverlayResetConfirmation = false
    @State private var showingLayoutResetConfirmation = false
    /// Set only on iOS 18+, where this sheet can own the picker itself.
    @State private var styleImportRoute: ReaderStyleImportRoute?
    /// 匯出閱讀設定's name prompt, and the name typed into it.
    @State private var showingReaderSettingsExport = false
    @State private var readerSettingsExportName = ""

    private var supportsFontSize: Bool { capabilities.contains(.fontSize) }
    private var supportsUserFont: Bool { supportsFontSize && allowsUserSelectedReaderFont }
    private var supportsLineHeight: Bool { capabilities.contains(.lineHeight) }
    private var supportsSpacing: Bool { capabilities.contains(.spacing) }
    /// 套用書本間距 is for EPUB, the one format whose stylesheet sets its own spacing —
    /// the same books that default to the publication's font.
    private var showsBookSpacingToggle: Bool { supportsSpacing && usesPublicationFontDefault }
    private var supportsPageDisplay: Bool {
        readerWindowCanHoldSpread && supportsLineHeight && !settings.scrollMode
    }

    private var readerTint: Color {
        theme.accentColor
    }

    private let previewTextHeight: CGFloat = 220
    private let defaultLineHeightMultiple: CGFloat = 1.65
    private let defaultLetterSpacing: CGFloat = 0
    private let defaultParagraphSpacingMultiplier: CGFloat = 0.8
    static let defaultPageMarginH: CGFloat = 24
    private var defaultPageMarginH: CGFloat { Self.defaultPageMarginH }
    private let defaultPageMarginV: CGFloat = 16

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                previewPanel
                Divider()

                // What the text looks like, how it sits on the page, what surrounds it,
                // what decorates it, then how the reader behaves — the order a reader
                // reaches for them. 排版生效範圍 comes first because it decides where every
                // change below is kept.
                Form {
                    readingStyleSection
                    scopeSection

                    if supportsUserFont || supportsFontSize {
                        textSection
                    }

                    if supportsSpacing || supportsLineHeight {
                        layoutSection
                    }

                    headerFooterSection

                    // Pro sections stay in view without Pro, locked: a reader has to see a
                    // feature where it would be used to want it (2026-09-27).
                    readerDecorationSection

                    if showsPagingSection {
                        pagingSection
                    }

                    // A Mac's brightness is the system's, and its windows come back by themselves.
                    #if os(iOS)
                    brightnessSection
                    autoResumeSection
                    #endif

                    readerSettingsBackupSection
                }
                #if os(macOS)
                .formStyle(.grouped)
                #endif
                .softScrollEdges()
            }
            .themedAppSurface(for: .settings)
            .navigationTitle(localized("閱讀設定"))
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss() // 點擊叉叉直接離開
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(localized("關閉"))
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel(localized("完成"))
                }
            }
        }
        .tint(readerTint)
        .sheet(item: $paywallFeature) { feature in
            PaywallView(highlightedFeature: feature)
                .environmentObject(subscriptionStore)
                // The app's accent, not the reader's ink these settings are opened over.
                .tint(DSColor.accent)
        }
        .readerStyleImportPresentation(route: $styleImportRoute) { _ in }
        .alert(item: $layoutImportAlert) { alert in
            Alert(
                title: Text(localized(alert.titleKey)),
                message: Text(alert.message),
                dismissButton: .default(Text(localized("確定")))
            )
        }
        .alert(
            localized("重設頁首頁尾？"),
            isPresented: $showingOverlayResetConfirmation
        ) {
            Button(localized("重設"), role: .destructive) {
                resetReaderOverlayLayout()
            }
            Button(localized("取消"), role: .cancel) {}
        } message: {
            Text(localized("這會恢復預設的欄位配置與樣式。"))
        }
        .alert(
            localized("重設排版？"),
            isPresented: $showingLayoutResetConfirmation
        ) {
            Button(localized("重設"), role: .destructive) {
                resetLayout()
            }
            Button(localized("取消"), role: .cancel) {}
        } message: {
            Text(localized("行距、字距、段距與頁面邊距會回到預設值。"))
        }
    }

    private var premiumVisibility: ReaderPremiumVisibilityPolicy {
        ReaderPremiumVisibilityPolicy(isProActive: subscriptionStore.isProActive)
    }

    private var showsCommentBubbleSettings: Bool {
        premiumVisibility.showsCommentBubbleSettings(hasParagraphReviews: hasParagraphReviews)
    }

    /// Paged-only gestures: scroll mode has no page turns and no tap zones.
    /// A Mac turns pages by its keys, menus and trackpad: none of these is offered there.
    private var showsPagingSection: Bool {
        #if os(iOS)
        !settings.scrollMode
        #else
        false
        #endif
    }

    // MARK: - 排版生效範圍

    /// Where every change below is kept. Named here rather than only on its own page,
    /// because it is what makes a change made under one theme vanish under another.
    private var scopeSection: some View {
        let themeItems = settings.readingSettingsScope.themeItems
        return Section {
            NavigationLink {
                ReadingSettingsScopeView()
            } label: {
                SettingsValueLabel(
                    title: localized("排版生效範圍"),
                    systemImage: "paintpalette",
                    value: scopeSummary(themeItems)
                )
            }
        } footer: {
            if !themeItems.isEmpty {
                Text(String(
                    format: localized("跟隨主題的設定，改動會存進目前的主題「%@」。"),
                    settings.readingSettingsThemeName
                ))
                .dsSectionFooter()
            }
        }
        .interfaceSectionSurface()
    }

    /// 閱讀樣式 leads: it sets most of what the sections below adjust one by one.
    private var readingStyleSection: some View {
        Section {
            NavigationLink {
                ReadingStylesView(
                    isProActive: subscriptionStore.hasAccess(.readingStyles),
                    onOpenPaywall: { requestPaywall($0) }
                )
            } label: {
                SettingsValueLabel(
                    title: localized("閱讀樣式"),
                    systemImage: "rectangle.stack",
                    value: readingStyleSummary
                )
            }
        }
        .interfaceSectionSurface()
    }

    private var readingStyleSummary: String {
        guard let name = settings.appliedReadingStyleName else { return localized("ReadingStyle.None") }
        return settings.isReadingStyleModified
            ? String(format: localized("ReadingStyle.ModifiedFormat"), name)
            : name
    }

    private func scopeSummary(_ allThemeItems: Set<ReadingSettingsScopeItem>) -> String {
        // The rows 排版生效範圍 lists; which style was applied is not one of them.
        let themeItems = allThemeItems.subtracting([.readingStyle])
        if themeItems.isEmpty { return localized("全部跟隨全域") }
        if themeItems.count == ReadingSettingsScopeItem.allCases.count - 1 { return localized("全部跟隨主題") }
        return String(format: localized("%d 項跟隨主題"), themeItems.count)
    }

    // MARK: - 文字

    private var textSection: some View {
        Section {
            if supportsUserFont {
                fontSelector
            }

            if supportsFontSize {
                Stepper(value: fontSizeBinding, in: ReaderFontSizeSetting.range, step: 1) {
                    LabeledContent {
                        Text(String(format: localized("ReaderOverlay.Format.Points"), Int(fontSize)))
                            .monospacedDigit()
                            .foregroundStyle(DSColor.textSecondary)
                    } label: {
                        SettingsRowLabel(
                            localized(ReadingSettingsScopeItem.fontSize.titleKey),
                            systemImage: ReadingSettingsScopeItem.fontSize.systemImage
                        )
                    }
                }
            }

            Stepper(
                value: bodyFontWeightBinding,
                in: ReaderBodyFontWeight.range,
                step: ReaderBodyFontWeight.step
            ) {
                LabeledContent {
                    Text(bodyFontWeightText)
                        .monospacedDigit()
                        .foregroundStyle(DSColor.textSecondary)
                } label: {
                    SettingsRowLabel(
                        localized("字重"),
                        systemImage: ReadingSettingsScopeItem.bold.systemImage
                    )
                }
            }
            .accessibilityStepper(
                localized("字重"),
                value: bodyFontWeightBinding,
                in: ReaderBodyFontWeight.range,
                step: ReaderBodyFontWeight.step,
                valueText: bodyFontWeightText
            )

            ColorPicker(selection: readerTextColorBinding, supportsOpacity: false) {
                SettingsRowLabel(
                    localized(ReadingSettingsScopeItem.textColor.titleKey),
                    systemImage: ReadingSettingsScopeItem.textColor.systemImage
                )
            }

            if hasReaderTextColorOverride {
                Button {
                    setReaderTextColor(nil)
                } label: {
                    SettingsRowLabel(localized("跟隨主題文字顏色"), systemImage: "arrow.counterclockwise", role: .action)
                }
            }

            if supportsFontSize {
                Picker(selection: $settings.textConversion) {
                    ForEach(TextConversion.allCases, id: \.self) { mode in
                        Text(mode.localizedTitle).tag(mode)
                    }
                } label: {
                    SettingsRowLabel(localized("繁簡轉換"), systemImage: "character.book.closed")
                }
            }
        } header: {
            Text(localized("文字"))
                .foregroundStyle(DSColor.textSecondary)
        } footer: {
            Text(String(
                format: localized("文字顏色只套用到目前的閱讀背景（%@）。"),
                wornSavedBackground?.name ?? theme.localizedTitle
            ))
            .dsSectionFooter()
        }
        .interfaceSectionSurface()
    }

    /// The saved background on the page, if one is: its text colour is its own, not the
    /// one set for the built-in background under it.
    private var wornSavedBackground: ReaderCustomBackground? {
        theme.activeReaderBackgroundID.flatMap(settings.readerCustomBackground(id:))
    }

    private var hasReaderTextColorOverride: Bool {
        if let background = wornSavedBackground { return background.textColorHex != nil }
        return settings.readerTextColorOverride(for: theme) != nil
    }

    /// Nil goes back to the colour the background picks for itself.
    private func setReaderTextColor(_ rgbHex: UInt32?) {
        if let background = wornSavedBackground {
            settings.setReaderCustomBackgroundTextColor(rgbHex, id: background.id)
        } else {
            settings.setReaderTextColorOverride(rgbHex, for: theme)
        }
    }

    /// Reads the color the reader is actually painting with, so opening the picker
    /// starts from what is on screen rather than from a blank swatch. Writing one
    /// stores it for the *current* reading background only.
    private var readerTextColorBinding: Binding<Color> {
        Binding(
            get: { Color(platformColor: theme.uiTextColor) },
            set: { newColor in
                guard let rgbHex = PlatformColor(newColor).rgbHex else { return }
                setReaderTextColor(rgbHex)
            }
        )
    }

    private var fontSelector: some View {
        HStack(spacing: DSSpacing.sm) {
            Menu {
                Button {
                    settings.selectedReaderFontPostScript = nil
                } label: {
                    Label(defaultFontName, systemImage: settings.selectedReaderFontPostScript == nil ? "checkmark" : "f.cursive")
                }

                if !settings.userFonts.isEmpty {
                    Divider()
                    Section {
                        ForEach(settings.userFonts, id: \.id) { font in
                            Button {
                                settings.selectedReaderFontPostScript = font.postScriptName
                            } label: {
                                Label(
                                    font.displayName,
                                    systemImage: settings.selectedReaderFontPostScript == font.postScriptName ? "checkmark" : "f.cursive"
                                )
                            }
                        }
                    } header: {
                        Text(localized("已匯入字體"))
                            .foregroundStyle(DSColor.textSecondary)
                    }

                    Menu(localized("刪除字體")) {
                        ForEach(settings.userFonts, id: \.id) { font in
                            Button(role: .destructive) {
                                settings.deleteUserFont(font)
                            } label: {
                                Label(font.displayName, systemImage: "trash")
                            }
                        }
                    }
                }

                if !ReaderSettingsPresentationPolicy.requiresFirstLevelImporter {
                    Divider()
                    if premiumVisibility.allowsFontImport {
                        Button {
                            requestStyleImporter(.readerFont)
                        } label: {
                            Label(localized("匯入字體..."), systemImage: "plus")
                        }
                    } else {
                        // Locked: the second `Text` is the menu row's subtitle.
                        Button {
                            requestPaywall(.customFonts)
                        } label: {
                            Text(localized("匯入字體..."))
                            Text(localized("需要 Pro"))
                            Image(systemName: "lock.fill")
                        }
                    }
                }
            } label: {
                LabeledContent {
                    HStack(spacing: DSSpacing.xs) {
                        Text(currentFontName)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(DSFont.footnote)
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(DSColor.textSecondary)
                } label: {
                    SettingsRowLabel(
                        localized(ReadingSettingsScopeItem.font.titleKey),
                        systemImage: ReadingSettingsScopeItem.font.systemImage
                    )
                }
            }
            .buttonStyle(.plain)

            if ReaderSettingsPresentationPolicy.requiresFirstLevelImporter {
                let locked = !premiumVisibility.allowsFontImport
                Button {
                    if locked {
                        requestPaywall(.customFonts)
                    } else {
                        requestStyleImporter(.readerFont)
                    }
                } label: {
                    Image(systemName: locked ? "lock.fill" : "plus")
                }
                .accessibilityLabel(localized("匯入字體..."))
                .accessibilityValue(locked ? localized("需要 Pro") : "")
            }
        }
    }

    // MARK: - 排版

    /// Spacing and the three body margins, together: they are all "how the text sits on
    /// the page", and they used to be two sections with two different ways to reset.
    ///
    /// 上下邊距 means the same thing in both modes. It used to not: paged mode took its
    /// vertical margin from the header/footer layout's hand-tuned "content reservation"
    /// while scroll mode used `pageMarginV`. The bars' heights are known now, so the
    /// margin no longer has to absorb them.
    private var layoutSection: some View {
        Section {
            if allowsVerticalWritingMode {
                Picker(selection: $settings.readerWritingMode) {
                    Text(localized("橫排")).tag(ReaderWritingMode.horizontal)
                    Text(localized("直排")).tag(ReaderWritingMode.verticalRTL)
                } label: {
                    SettingsRowLabel(localized(ReadingSettingsScopeItem.writingMode.titleKey),
                                     systemImage: ReadingSettingsScopeItem.writingMode.systemImage)
                }
            }

            if showsBookSpacingToggle {
                Toggle(isOn: $settings.readerUsesBookSpacing) {
                    SettingsRowLabel(localized("套用書本間距"), systemImage: "text.book.closed")
                }
            }

            if supportsSpacing {
                SettingsSliderRow(
                    title: localized(ReadingSettingsScopeItem.lineSpacing.titleKey),
                    systemImage: ReadingSettingsScopeItem.lineSpacing.systemImage,
                    valueText: String(format: "%.2f", readerConfig.lineHeightMultiple),
                    value: $readerConfig.lineHeightMultiple,
                    range: 1.0...2.4,
                    step: 0.05
                )
                SettingsSliderRow(
                    title: localized(ReadingSettingsScopeItem.letterSpacing.titleKey),
                    systemImage: ReadingSettingsScopeItem.letterSpacing.systemImage,
                    valueText: "\(String(format: "%.1f", readerConfig.letterSpacing)) pt",
                    value: $readerConfig.letterSpacing,
                    range: GlobalSettings.readerLetterSpacingRange,
                    step: 0.5
                )
                SettingsSliderRow(
                    title: localized(ReadingSettingsScopeItem.paragraphSpacing.titleKey),
                    systemImage: ReadingSettingsScopeItem.paragraphSpacing.systemImage,
                    valueText: String(format: "%.2f", readerConfig.paragraphSpacingMultiplier),
                    value: $readerConfig.paragraphSpacingMultiplier,
                    range: 0.3...1.2,
                    step: 0.05
                )
                if showsFirstLineIndent {
                    SettingsSliderRow(
                        title: localized(ReadingSettingsScopeItem.firstLineIndent.titleKey),
                        systemImage: ReadingSettingsScopeItem.firstLineIndent.systemImage,
                        valueText: firstLineIndentText,
                        value: $settings.readerFirstLineIndent,
                        range: ReaderFirstLineIndent.range,
                        step: ReaderFirstLineIndent.step
                    )
                }
                Picker(selection: $settings.readerTextAlignment) {
                    ForEach(ReaderBodyTextAlignment.allCases, id: \.self) { alignment in
                        Text(localized(alignment.titleKey)).tag(alignment)
                    }
                } label: {
                    SettingsRowLabel(localized(ReadingSettingsScopeItem.textAlignment.titleKey),
                                     systemImage: ReadingSettingsScopeItem.textAlignment.systemImage)
                }
            }

            if supportsLineHeight {
                SettingsSliderRow(
                    title: localized("左右邊距"),
                    systemImage: ReadingSettingsScopeItem.pageMargins.systemImage,
                    valueText: String(format: localized("ReaderOverlay.Format.Points"), Int(readerConfig.pageMarginH)),
                    value: $readerConfig.pageMarginH,
                    range: 0...pageMarginHUpperBound,
                    step: 1
                )
                SettingsSliderRow(
                    title: localized("上邊距"),
                    systemImage: "arrow.up.to.line",
                    valueText: String(format: localized("ReaderOverlay.Format.Points"), Int(readerConfig.pageMarginTop)),
                    value: $readerConfig.pageMarginTop,
                    range: ReaderVerticalMargin.range,
                    step: 1
                )
                SettingsSliderRow(
                    title: localized("下邊距"),
                    systemImage: "arrow.down.to.line",
                    valueText: String(format: localized("ReaderOverlay.Format.Points"), Int(readerConfig.pageMarginBottom)),
                    value: $readerConfig.pageMarginBottom,
                    range: ReaderVerticalMargin.range,
                    step: 1
                )
            }

            if showsBottomJustify {
                Toggle(isOn: $settings.readerBottomJustify) {
                    SettingsRowLabel(localized(ReadingSettingsScopeItem.bottomJustify.titleKey),
                                     systemImage: ReadingSettingsScopeItem.bottomJustify.systemImage)
                }
            }

            Button(role: .destructive) {
                showingLayoutResetConfirmation = true
            } label: {
                SettingsRowLabel(localized("重設排版"), systemImage: "arrow.counterclockwise", role: .destructive)
            }
            .disabled(!hasCustomLayout)
        } header: {
            Text(localized("排版"))
                .foregroundStyle(DSColor.textSecondary)
        } footer: {
            if showsBookSpacingToggle || (supportsLineHeight && !settings.scrollMode) {
                VStack(alignment: .leading, spacing: DSSpacing.xs) {
                    if showsBookSpacingToggle {
                        Text(localized("ReaderSettings.BookSpacing.Footer"))
                    }
                    if supportsLineHeight, !settings.scrollMode {
                        Text(localized("上下邊距同時是頁首頁尾的容身空間，改動不會移動頁首頁尾本身。"))
                    }
                    if showsBottomJustify {
                        Text(localized("底部對齊：開啟後每頁文字會自動調整行間距以填滿頁面，使底部對齊整齊。"))
                    }
                }
                .dsSectionFooter()
            }
        }
        .interfaceSectionSurface()
    }

    /// 底部對齊 spreads a page's leftover space over its lines; a scroll column has no
    /// page bottom, and vertical columns are not justified, so the switch only shows
    /// for horizontal pages.
    private var showsBottomJustify: Bool {
        supportsLineHeight && !settings.scrollMode && !isVerticalWritingMode
    }

    /// 段首縮排 is for the formats whose paragraphs the reader sets itself. An EPUB's
    /// indent is its stylesheet's, so the row would move nothing there — until 套用書本間距
    /// is switched off, which puts the reader's on its paragraphs.
    private var showsFirstLineIndent: Bool {
        supportsSpacing && (!usesPublicationFontDefault || !settings.readerUsesBookSpacing)
    }

    /// One string for the row's value and what VoiceOver speaks.
    private var firstLineIndentText: String {
        let value = settings.readerFirstLineIndent
        let number = value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
        return String(format: localized("ReaderSettings.FirstLineIndent.Value"), number)
    }

    /// The rows 重設排版 puts back, of the ones that can be left on 自動.
    private var layoutRows: Set<ReadingSettingsScopeItem> {
        var rows: Set<ReadingSettingsScopeItem> = []
        if supportsSpacing {
            rows.formUnion([.lineSpacing, .letterSpacing, .paragraphSpacing, .textAlignment])
            if showsFirstLineIndent { rows.insert(.firstLineIndent) }
        }
        if supportsLineHeight { rows.insert(.pageMargins) }
        return rows
    }

    private var hasCustomLayout: Bool {
        let bottomJustify = showsBottomJustify && !settings.readerBottomJustify
        let bookSpacing = showsBookSpacingToggle && !settings.readerUsesBookSpacing
        if GlobalSettings.readingStartsAutomatic {
            // This install's rows started on 自動: one taken off it is what was customized.
            return !layoutRows.isSubset(of: settings.readerAutomaticItems) || bottomJustify || bookSpacing
        }
        let spacing = supportsSpacing && (
            abs(readerConfig.lineHeightMultiple - defaultLineHeightMultiple) > 0.001
                || abs(readerConfig.letterSpacing - defaultLetterSpacing) > 0.001
                || abs(readerConfig.paragraphSpacingMultiplier - defaultParagraphSpacingMultiplier) > 0.001
                || (showsFirstLineIndent
                    && abs(settings.readerFirstLineIndent - ReaderFirstLineIndent.default) > 0.001)
                || settings.readerTextAlignment != .justified
        )
        let margins = supportsLineHeight && (
            abs(readerConfig.pageMarginH - defaultPageMarginH) > 0.001
                || abs(readerConfig.pageMarginTop - defaultPageMarginV) > 0.001
                || abs(readerConfig.pageMarginBottom - defaultPageMarginV) > 0.001
        )
        return spacing || margins || bottomJustify || bookSpacing
    }

    /// The bars' own space is computed from their height, so there is no separate
    /// reservation left to reset here — only what this section shows.
    private func resetLayout() {
        if showsBottomJustify {
            settings.readerBottomJustify = true
        }
        if showsBookSpacingToggle {
            settings.readerUsesBookSpacing = true
        }
        if GlobalSettings.readingStartsAutomatic {
            // Back to where this install's rows started: on 自動, set for the book.
            for row in layoutRows { settings.setReadingRowAutomatic(row, true) }
            return
        }
        if supportsSpacing {
            readerConfig.lineHeightMultiple = defaultLineHeightMultiple
            readerConfig.letterSpacing = defaultLetterSpacing
            readerConfig.paragraphSpacingMultiplier = defaultParagraphSpacingMultiplier
            if showsFirstLineIndent {
                settings.readerFirstLineIndent = ReaderFirstLineIndent.default
            }
            settings.readerTextAlignment = .justified
        }
        if supportsLineHeight {
            readerConfig.pageMarginH = defaultPageMarginH
            readerConfig.pageMarginV = defaultPageMarginV
            readerConfig.pageMarginTop = defaultPageMarginV
            readerConfig.pageMarginBottom = defaultPageMarginV
        }
    }

    // MARK: - 頁首頁尾與標題

    /// Pushed pages, not sheets handed back to the reader to present. This sheet is
    /// already inside a `NavigationStack`, so pushing keeps the whole flow at one
    /// presentation level — the iOS 17 sheet-from-sheet trap never arises.
    private var headerFooterSection: some View {
        Section {
            NavigationLink {
                ReaderBarLayoutEditorView(
                    theme: theme,
                    readerSafeTop: readerSafeTop,
                    readerSafeBottom: readerSafeBottom
                )
            } label: {
                SettingsRowLabel(
                    localized("頁首頁尾編輯"),
                    systemImage: ReadingSettingsScopeItem.headerFooter.systemImage
                )
            }

            if supportsLineHeight {
                NavigationLink {
                    ChapterTitleStyleSettingsView(
                        onOpenImporter: { requestStyleImporter(.chapterTitleStyle) }
                    )
                } label: {
                    SettingsRowLabel(
                        localized(ReadingSettingsScopeItem.chapterTitle.titleKey),
                        systemImage: ReadingSettingsScopeItem.chapterTitle.systemImage
                    )
                }
            }

            Toggle(isOn: $settings.readerShowsStatusBar) {
                SettingsRowLabel(localized("顯示狀態列"), systemImage: "menubar.rectangle")
            }

            Button(role: .destructive) {
                showingOverlayResetConfirmation = true
            } label: {
                SettingsRowLabel(localized("重設頁首頁尾"), systemImage: "arrow.counterclockwise", role: .destructive)
            }
        } header: {
            Text(localized("頁首頁尾與標題"))
                .foregroundStyle(DSColor.textSecondary)
        } footer: {
            Text(localized("正文與頁首頁尾的距離在「排版」的上下邊距調整。"))
                .dsSectionFooter()
        }
        .interfaceSectionSurface()
    }

    /// Writes the archive under `name` — 閱讀設定 when left blank — and hands it to the
    /// share sheet. The values are read now, on the main actor; the zip is made off it.
    private func exportReaderSettings(named name: String) {
        let inputs = ReaderSettingsExportSnapshot.make()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
            do {
                let url = try await ReaderSettingsExportFile.write(
                    inputs,
                    named: trimmed.isEmpty ? localized("閱讀設定") : trimmed
                )
                SystemShareSheet.present(fileURL: url)
            } catch {
                AppLogger.error("⟐ reading settings export failed", error: error)
                layoutImportAlert = LayoutImportAlert(
                    titleKey: "匯出失敗",
                    message: error.localizedDescription
                )
            }
        }
    }

    private func resetReaderOverlayLayout() {
        guard settings.saveReaderBarLayout(.default) else {
            layoutImportAlert = LayoutImportAlert(
                titleKey: "無法儲存頁首頁尾設定",
                message: localized("請稍後再試。")
            )
            return
        }
    }

    // MARK: - 閱讀裝飾

    private var readerDecorationSection: some View {
        Section {
            if premiumVisibility.showsReaderDecoration {
                if showsCommentBubbleSettings {
                    NavigationLink {
                        ReaderCommentBubbleSettingsView(onOpenImporter: requestStyleImporter)
                    } label: {
                        SettingsRowLabel(
                            localized("氣泡設定"),
                            systemImage: ReadingSettingsScopeItem.commentBubble.systemImage
                        )
                    }
                }

                NavigationLink {
                    ReaderDialogueBubbleSettingsView(
                        style: settings.dialogueBubbleStyle,
                        onOpenImporter: { requestStyleImporter(.dialogueBubble) },
                        onChange: { settings.dialogueBubbleStyle = $0 }
                    )
                } label: {
                    SettingsValueLabel(
                        title: localized(ReadingSettingsScopeItem.dialogueBubble.titleKey),
                        systemImage: ReadingSettingsScopeItem.dialogueBubble.systemImage,
                        value: onOffText(settings.dialogueBubbleStyle.isEnabled)
                    )
                }

                NavigationLink {
                    RegexHighlightSettingsView(
                        configuration: settings.regexHighlightConfiguration,
                        onOpenImporter: { requestStyleImporter(.regexHighlights) },
                        onChange: { settings.regexHighlightConfiguration = $0 }
                    )
                } label: {
                    SettingsValueLabel(
                        title: localized(ReadingSettingsScopeItem.regexHighlight.titleKey),
                        systemImage: ReadingSettingsScopeItem.regexHighlight.systemImage,
                        value: onOffText(settings.regexHighlightConfiguration.isEnabled)
                    )
                }

                NavigationLink {
                    ReaderTextUnderlineSettingsView()
                } label: {
                    SettingsValueLabel(
                        title: localized(ReadingSettingsScopeItem.textUnderline.titleKey),
                        systemImage: ReadingSettingsScopeItem.textUnderline.systemImage,
                        value: onOffText(settings.readerTextUnderlineDecorationEnabled)
                    )
                }
            } else {
                ForEach(lockedDecorationItems) { item in
                    SettingsLockedRow(
                        title: localized(item == .commentBubble ? "氣泡設定" : item.titleKey),
                        systemImage: item.systemImage
                    ) {
                        requestPaywall(item == .commentBubble ? .commentStyles : .dialogueHighlight)
                    }
                }
            }
        } header: {
            Text(localized("閱讀裝飾"))
                .foregroundStyle(DSColor.textSecondary)
        }
        .interfaceSectionSurface()
    }

    /// The same rows, in the same order, as with Pro.
    private var lockedDecorationItems: [ReadingSettingsScopeItem] {
        (hasParagraphReviews ? [.commentBubble] : []) + [.dialogueBubble, .regexHighlight, .textUnderline]
    }

    private func onOffText(_ isOn: Bool) -> String {
        localized(isOn ? "已開啟" : "已關閉")
    }

    // MARK: - 翻頁與手勢

    private var pagingSection: some View {
        Section {
            if supportsPageDisplay {
                Picker(selection: $settings.readerSpreadMode) {
                    ForEach(ReaderSpreadMode.settingsCases, id: \.self) { mode in
                        Text(localized(spreadTitleKey(for: mode))).tag(mode)
                    }
                } label: {
                    SettingsRowLabel(localized("頁面顯示"), systemImage: "rectangle.portrait.on.rectangle.portrait")
                }
            }

            Toggle(isOn: $settings.readerTapBothSidesNextPage) {
                SettingsRowLabel(localized("全局翻頁"), systemImage: "hand.tap")
            }

            Toggle(isOn: $settings.readerSwipeUpToExit) {
                SettingsRowLabel(localized("上滑退出閱讀"), systemImage: "rectangle.portrait.and.arrow.right")
            }

            Toggle(isOn: $settings.readerPullDownToBookmark) {
                SettingsRowLabel(localized("下拉加入書籤"), systemImage: "bookmark")
            }

            if let onOpenTouchZoneEditor {
                if premiumVisibility.showsTouchZoneEditor {
                    Button {
                        dismiss()
                        DispatchQueue.main.async { onOpenTouchZoneEditor() }
                    } label: {
                        SettingsRowLabel(localized("翻頁區塊編輯"), systemImage: "square.grid.3x3", role: .action)
                    }
                } else {
                    SettingsLockedRow(title: localized("翻頁區塊編輯"), systemImage: "square.grid.3x3") {
                        requestPaywall(.touchZoneEditor)
                    }
                }
            }
        } header: {
            Text(localized("翻頁與手勢"))
                .foregroundStyle(DSColor.textSecondary)
        } footer: {
            Text(localized("全局翻頁：點畫面左右兩側都翻到下一頁，中間仍呼出選單。上滑退出與下拉書籤都要滑過一半再鬆手。"))
                .dsSectionFooter()
        }
        .interfaceSectionSurface()
    }

    private func spreadTitleKey(for mode: ReaderSpreadMode) -> String {
        switch mode {
        case .singlePage: return "單頁"
        case .doublePage: return "雙頁"
        case .auto: return "單頁"
        }
    }

    // MARK: - 亮度

    private var brightnessSection: some View {
        Section {
            Toggle(isOn: followSystemBrightnessBinding) {
                SettingsRowLabel(localized("跟隨系統亮度"), systemImage: "sun.max")
            }

            SettingsSliderRow(
                title: localized("閱讀亮度"),
                systemImage: "sun.min",
                valueText: "\(Int(settings.readerBrightness * 100))%",
                value: readerBrightnessBinding,
                range: 0.05...1.0,
                step: 0.05,
                isEnabled: !settings.followSystemBrightness
            )

            // Outside 排版生效範圍: iCloud syncs it on its own. 匯出閱讀設定 carries it
            // with the other behaviour rows (user's call, 2026-11-14).
            Toggle(isOn: $settings.readerKeepsScreenAwake) {
                SettingsRowLabel(localized("閱讀時螢幕常亮"), systemImage: "lock.open.display")
            }
        } header: {
            Text(localized("亮度"))
                .foregroundStyle(DSColor.textSecondary)
        } footer: {
            Text(localized("只防止自動鎖定，會比較耗電；按下電源鍵仍可鎖定螢幕。"))
                .dsSectionFooter()
        }
        .interfaceSectionSurface()
    }

    // MARK: - 自動接續閱讀

    private var autoResumeSection: some View {
        Section {
            Toggle(isOn: $settings.readerAutoResume) {
                SettingsRowLabel(localized("自動接續閱讀"), systemImage: "book")
            }
        } footer: {
            Text(localized("離開 App 時如果正在閱讀，下次打開會直接回到那本書。"))
                .dsSectionFooter()
        }
        .interfaceSectionSurface()
    }

    // The reader that presents this panel owns the screen: it puts these two settings on the
    // screen it is on, and keeps the slider following the system while that is on
    // (`ReaderView`'s `followSystemBrightness` and `readerBrightness` handlers).
    private var followSystemBrightnessBinding: Binding<Bool> {
        $settings.followSystemBrightness
    }

    private var readerBrightnessBinding: Binding<Double> {
        $settings.readerBrightness
    }

    // MARK: - 閱讀設定備份

    /// 匯出/匯入 the whole of 閱讀設定 in one file — every row of this page except
    /// 排版生效範圍, plus the fonts, saved backgrounds and custom bubble the setup wears
    /// (`ReaderSettingsBundle`). 章節標題樣式 and 正則高亮 keep their own single-purpose
    /// exports on their pages; this is the "share my whole reading setup" file.
    private var readerSettingsBackupSection: some View {
        Section {
            if premiumVisibility.showsLayoutPresetImport {
                Button {
                    readerSettingsExportName = localized("閱讀設定")
                    showingReaderSettingsExport = true
                } label: {
                    SettingsRowLabel(localized("匯出閱讀設定"), systemImage: "square.and.arrow.up", role: .action)
                }
                // The file is named first, then shared: the file name is all that
                // tells one exported setup from another.
                .alert(localized("匯出閱讀設定"), isPresented: $showingReaderSettingsExport) {
                    TextField(localized("名稱"), text: $readerSettingsExportName)
                    Button(localized("匯出")) {
                        exportReaderSettings(named: readerSettingsExportName)
                    }
                    Button(localized("取消"), role: .cancel) {}
                }

                Button {
                    requestStyleImporter(.readerSettings)
                } label: {
                    SettingsRowLabel(localized("匯入閱讀設定"), systemImage: "square.and.arrow.down", role: .action)
                }
            } else {
                SettingsLockedRow(title: localized("匯出閱讀設定"), systemImage: "square.and.arrow.up") {
                    requestPaywall(.layoutPresetImport)
                }
                SettingsLockedRow(title: localized("匯入閱讀設定"), systemImage: "square.and.arrow.down") {
                    requestPaywall(.layoutPresetImport)
                }
            }
        } header: {
            Text(localized("閱讀設定備份"))
                .foregroundStyle(DSColor.textSecondary)
        } footer: {
            Text(localized("ReaderSettings.Backup.Footer"))
                .dsSectionFooter()
        }
        .interfaceSectionSurface()
    }

    // MARK: - Presenting

    /// A locked control's paywall: from this sheet on iOS 18, from the reader on iOS 17
    /// (`onOpenPaywall`), where a sheet asked for from inside this one can be dropped.
    private func requestPaywall(_ feature: PremiumFeature) {
        if let onOpenPaywall {
            onOpenPaywall(feature)
        } else {
            paywallFeature = feature
        }
    }

    /// iOS 17 cannot present a document picker from this sheet — hand it to the
    /// reader's first-level presenter instead. See
    /// `Technotes/iOS17MenuModalPresentation.md`.
    private func requestStyleImporter(_ route: ReaderStyleImportRoute) {
        guard ReaderSettingsPresentationPolicy.requiresFirstLevelImporter,
              let onOpenStyleImporter else {
            styleImportRoute = route
            return
        }
        // The caller dismisses this sheet and presents from its real `onDismiss`
        // — an event boundary, never a timed delay.
        onOpenStyleImporter(route)
    }

    // MARK: - Preview

    /// Preview font that reflects the user-selected reader font in real time;
    /// falls back to the system font when none is selected (or it can't be loaded).
    private func previewFont(size: CGFloat) -> Font {
        let weight = bodyFontWeight
        if let postScript = settings.selectedReaderFontPostScript,
           !postScript.isEmpty,
           let uiFont = PlatformFont(name: postScript, size: size) {
            guard weight != ReaderBodyFontWeight.regular else { return Font(uiFont as CTFont) }
            return Font(UserReaderFontResolver.weightedBodyFont(uiFont, size: size, weight: weight) as CTFont)
        }
        return Font(PlatformFont.systemFont(ofSize: size, weight: ReaderBodyFontWeight.uiFontWeight(weight)) as CTFont)
    }

    private var previewPanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(localized("大"))
                    .font(previewFont(size: 34))

                Text(localized("小"))
                    .font(previewFont(size: 18))
                    .baselineOffset(-6)
            }
            Text(localized("  這是一段測試文字，用來測試字體大小和行距、字距、段落間距，以及不同主題下的閱讀舒適度。調整設定時，可以觀察文字密度、換行節奏與背景對比是否符合你的閱讀習慣。"))
                .font(previewFont(size: min(max(fontSize, 17), 24)))
                .lineSpacing(readerConfig.lineSpacing)
                .tracking(readerConfig.letterSpacing)
                .foregroundStyle(theme.textColor)
        }
        .padding(.horizontal, readerConfig.pageMarginH)
        .padding(.top, 26)
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity, minHeight: previewTextHeight, maxHeight: previewTextHeight, alignment: .topLeading)
        .clipped()
        .foregroundStyle(theme.textColor)
        .background(theme.backgroundColor)
    }

    // MARK: - Fonts

    private var fontSizeBinding: Binding<CGFloat> {
        Binding(
            get: { fontSize },
            set: { fontSize = ReaderFontSizeSetting.clamped($0) }
        )
    }

    /// 字重 as laid out. Picking one also sets 粗體, which themes and 排版生效範圍 carry.
    private var bodyFontWeightBinding: Binding<Int> {
        Binding(
            get: { bodyFontWeight },
            set: { newValue in
                let weight = ReaderBodyFontWeight.clamped(newValue)
                readerConfig.readerFontWeight = weight
                readerConfig.readerFontBold = ReaderBodyFontWeight.isBold(weight)
            }
        )
    }

    private var bodyFontWeight: Int {
        ReaderBodyFontWeight.effective(weight: readerConfig.readerFontWeight, isBold: readerConfig.readerFontBold)
    }

    private var bodyFontWeightText: String {
        String(format: localized("BodyFontWeight.Format"), localized(ReaderBodyFontWeight.nameKey(bodyFontWeight)), bodyFontWeight)
    }

    private var defaultFontName: String {
        localized(usesPublicationFontDefault ? "書籍預設字體" : "系統字體")
    }

    private var currentFontName: String {
        ReaderFontDisplayName.name(for: settings.selectedReaderFontPostScript, defaultName: defaultFontName)
    }

}

private struct LayoutImportAlert: Identifiable {
    let id = UUID()
    let titleKey: String
    let message: String
}

#Preview {
    ReaderSettingsView(
        fontSize: .constant(18),
        theme: .constant(.sepia),
        capabilities: .reflowableText,
        allowsUserSelectedReaderFont: true,
        allowsVerticalWritingMode: true
    )
}

#Preview("EPUB・套用書本間距") {
    ReaderSettingsView(
        fontSize: .constant(18),
        theme: .constant(.sepia),
        capabilities: EPUBBookDocument.supportedCapabilities,
        usesPublicationFontDefault: true
    )
}

#Preview("iPad 橫向・左右邊距上限") {
    ReaderSettingsView(
        fontSize: .constant(18),
        theme: .constant(.night),
        pageMarginHUpperBound: ReaderReadableWidthPolicy.sliderUpperBound(
            pageWidth: 1133,
            usesReadableWidth: true,
            defaultMargin: ReaderSettingsView.defaultPageMarginH
        ),
        readerWindowCanHoldSpread: true,
        capabilities: .reflowableText
    )
}
