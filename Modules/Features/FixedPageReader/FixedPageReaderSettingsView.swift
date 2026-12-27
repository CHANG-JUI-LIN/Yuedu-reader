import SwiftUI

// MARK: - Reader settings: the reading mode and how its pages are shown

struct FixedPageReaderSettingsView: View {
    @ObservedObject var state: FixedPageReaderState
    /// Closes this sheet. Not `@Environment(\.dismiss)`: under the detail → reader push
    /// iOS 17 replaces that DismissAction on every update of the pages below — 搜索
    /// publishing its later pages re-ran this body each time, the open 閱讀模式 menu
    /// included. Feedback #132 (iOS 17.0) reported picks made then that did not take.
    /// `Technotes/iOS17ReaderNavigationWatchdog.md`.
    var onClose: () -> Void
    #if os(iOS)
    var onOpenTouchZoneEditor: () -> Void
    /// iOS 17: hands the paywall to the controls overlay, which presents it once this
    /// sheet is gone — a sheet asked for from inside this one can be dropped there
    /// (`ReaderSettingsPresentationPolicy`). Nil where this view presents it itself.
    var onOpenPaywall: ((PremiumFeature) -> Void)? = nil
    @ObservedObject private var subscriptionStore = SubscriptionStore.shared
    @State private var paywallFeature: PremiumFeature?
    #endif
    @Bindable private var globalSettings = GlobalSettings.shared

    private var configuration: FixedPageReaderConfiguration { state.fixedPageReaderConfiguration }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(localized("閱讀模式"), selection: Binding(
                        get: { configuration.mode },
                        set: { selectMode($0) }
                    )) {
                        ForEach(FixedPageReadingMode.allCases, id: \.rawValue) { mode in
                            Text(mode.localizedName).tag(mode)
                        }
                    }
                }
                if state.isManga {
                    Section {
                        Picker(localized("漫畫預設模式"), selection: Binding(
                            get: { globalSettings.fixedPageMangaDefaultMode },
                            set: { mode in
                                globalSettings.fixedPageMangaDefaultMode = mode
                                // Still in the old default: this book had no mode of its own.
                                if state.followsMangaDefault { selectMode(mode) }
                            }
                        )) {
                            ForEach(FixedPageReadingMode.allCases, id: \.rawValue) { mode in
                                Text(mode.localizedName).tag(mode)
                            }
                        }
                    } footer: {
                        Text(localized("只套用到還沒自己選過閱讀模式的漫畫。"))
                            .dsSectionFooter()
                    }
                }
                Section {
                    if configuration.layout == .paged {
                        Picker(localized("頁面顯示"), selection: binding(\.pageSpreadLayout)) {
                            ForEach(FixedPageReaderConfiguration.PageSpreadLayout.allCases, id: \.rawValue) { layout in
                                Text(spreadTitle(layout)).tag(layout)
                            }
                        }
                        Toggle(localized("封面單頁偏移"), isOn: binding(\.pageOffset))
                        Toggle(localized("自動切分雙頁大圖"), isOn: binding(\.splitWideImages))
                    } else {
                        Toggle(localized("寬屏黑邊限制"), isOn: binding(\.pillarbox))
                    }
                    Toggle(localized("自動裁切留白邊框"), isOn: binding(\.cropBorders))
                    Toggle(localized("原文字選取與識別"), isOn: binding(\.isLiveTextEnabled))
                }
                #if os(iOS)
                // A Mac zooms with a pinch, a smart-zoom tap or 顯示方式's menu, none of which a
                // click waits for.
                Section {
                    Toggle(localized("雙擊放大"), isOn: $globalSettings.fixedPageDoubleTapToZoom)
                } footer: {
                    Text(localized("關閉後，點一下會立即翻頁或呼出選單；雙指縮放照常可用。所有書共用這個設定。"))
                        .dsSectionFooter()
                }
                #endif
                if configuration.layout == .continuousVerticalScroll {
                    Section {
                        Toggle(localized("自動捲動"), isOn: $globalSettings.fixedPageAutoScrollButton)
                        if globalSettings.fixedPageAutoScrollButton {
                            Picker(localized("按鈕位置"), selection: $globalSettings.fixedPageAutoScrollButtonPosition) {
                                Text(localized("左側")).tag(FixedPageAutoScrollButtonPosition.left)
                                Text(localized("右側")).tag(FixedPageAutoScrollButtonPosition.right)
                            }
                            autoScrollSpeedRow
                        }
                    } footer: {
                        Text(localized("開啟後，畫面角落會出現播放按鈕，點一下開始或暫停自動捲動。"))
                            .dsSectionFooter()
                    }
                }
                #if os(iOS)
                Section {
                    Toggle(localized("顯示狀態列"), isOn: $globalSettings.readerShowsStatusBar)
                }
                Section {
                    Toggle(localized("自動接續閱讀"), isOn: $globalSettings.readerAutoResume)
                } footer: {
                    Text(localized("離開 App 時如果正在閱讀，下次打開會直接回到那本書。"))
                        .dsSectionFooter()
                }
                if configuration.layout == .paged {
                    Section {
                        if ReaderPremiumVisibilityPolicy(isProActive: subscriptionStore.isProActive).showsTouchZoneEditor {
                            Button(action: onOpenTouchZoneEditor) {
                                Label(localized("翻頁區塊編輯"), systemImage: "hand.tap")
                            }
                        } else {
                            // Seen without Pro too, locked (2026-09-27): the paywall, not the editor.
                            Button {
                                requestPaywall(.touchZoneEditor)
                            } label: {
                                HStack {
                                    Label(localized("翻頁區塊編輯"), systemImage: "hand.tap")
                                        .foregroundStyle(DSColor.textPrimary)
                                    Spacer(minLength: DSSpacing.md)
                                    Text(localized("需要 Pro"))
                                        .foregroundStyle(DSColor.textSecondary)
                                    Image(systemName: "lock.fill")
                                        .font(DSFont.caption)
                                        .foregroundStyle(DSColor.textSecondary)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                    }
                }
                #endif
            }
            .softScrollEdges()
            .navigationTitle(localized("閱讀設定"))
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: onClose) {
                        Label(localized("關閉"), systemImage: "xmark").labelStyle(.iconOnly)
                    }
                }
            }
            #if os(iOS)
            .sheet(item: $paywallFeature) { feature in
                PaywallView(highlightedFeature: feature)
                    .environmentObject(subscriptionStore)
            }
            #endif
        }
        // Search/detail and shelf readers have different navigation hosts. This
        // sheet owns its control tint rather than inheriting the reader bar's white.
        .tint(DSColor.accent)
    }

    #if os(iOS)
    /// A locked control's paywall: from this sheet on iOS 18, from the controls overlay on
    /// iOS 17 (`onOpenPaywall`) — the same split as the flowing reader's settings.
    private func requestPaywall(_ feature: PremiumFeature) {
        if let onOpenPaywall {
            onOpenPaywall(feature)
        } else {
            paywallFeature = feature
        }
    }
    #endif

    /// Switches this book to `mode`, keeping the toggles it has.
    private func selectMode(_ mode: FixedPageReadingMode) {
        var updated = FixedPageReaderConfiguration.recommendedDefault(for: mode)
        updated.cropBorders = configuration.cropBorders
        updated.isLiveTextEnabled = configuration.isLiveTextEnabled
        updated.pageSpreadLayout = configuration.pageSpreadLayout
        updated.pageOffset = configuration.pageOffset
        updated.splitWideImages = configuration.splitWideImages
        updated.pillarbox = configuration.pillarbox
        state.onSetConfiguration?(updated)
    }

    /// Spoken and shown alike, so VoiceOver never reads a different number.
    private var autoScrollSpeedText: String {
        configuration.autoScrollSpeed.formatted()
    }

    /// The rows around it carry no symbol, so this one doesn't either; otherwise the
    /// same shape as `SettingsSliderRow`.
    private var autoScrollSpeedRow: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            LabeledContent(localized("速度")) {
                Text(autoScrollSpeedText)
                    .monospacedDigit()
                    .foregroundStyle(DSColor.textSecondary)
            }
            // The slider below carries both; read once, not twice.
            .accessibilityHidden(true)
            Slider(
                value: Binding(
                    get: { Double(configuration.autoScrollSpeed) },
                    set: { binding(\.autoScrollSpeed).wrappedValue = Int($0.rounded()) }
                ),
                in: Double(FixedPageReaderConfiguration.autoScrollSpeedRange.lowerBound)
                    ... Double(FixedPageReaderConfiguration.autoScrollSpeedRange.upperBound),
                step: 1
            )
            .accessibilityLabel(localized("速度"))
            .accessibilityValue(autoScrollSpeedText)
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<FixedPageReaderConfiguration, Value>) -> Binding<Value> {
        Binding(get: { configuration[keyPath: keyPath] }, set: { value in
            var updated = configuration
            updated[keyPath: keyPath] = value
            state.onSetConfiguration?(updated)
        })
    }

    private func spreadTitle(_ layout: FixedPageReaderConfiguration.PageSpreadLayout) -> String {
        switch layout {
        case .single: return localized("單頁")
        case .double: return localized("雙頁")
        case .auto: return localized("自動雙頁")
        }
    }
}
