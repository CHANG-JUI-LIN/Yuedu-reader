import SwiftUI

/// 關於: the version, the tour, the source code, how to reach us and the policies.
struct AboutSupportView: View {
    @EnvironmentObject private var subscriptionStore: SubscriptionStore
    @Environment(\.openURL) private var openURL
    @Environment(OnboardingState.self) private var onboarding: OnboardingState?
    @Bindable private var gs = GlobalSettings.shared
    @State private var showCopiedQQGroup = false
    private let feedbackEmail = "r3212239269@gmail.com"
    private let officialQQGroupID = "1107613783"
    private let telegramGroupURL = URL(string: "https://t.me/+ZWmmgMwwJ3JiN2Rl")
    private let privacyPolicyURL = URL(string: "https://yuedureader.com/privacy")
    private let userAgreementURL = URL(string: "https://yuedureader.com/terms")
    private let paidTermsURL = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")
    private let sourceCodeURL = URL(string: "https://github.com/CHANG-JUI-LIN/Yuedu-reader/releases")

    private var feedbackMailURL: URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = feedbackEmail
        components.queryItems = [
            URLQueryItem(name: "subject", value: localized("yuedu app 反饋"))
        ]
        return components.url
    }

    static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    var body: some View {
        GroupedList {
            Section {
                VStack(spacing: 12) {
                    Image("YueduLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 82, height: 82)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .shadow(color: Color.black.opacity(0.12), radius: 10, x: 0, y: 4)

                    Text(localized("閱讀"))
                        .font(DSFont.title3.weight(.semibold))
                        .foregroundStyle(DSColor.textPrimary)

                    Text(localized("聯絡方式、版本資訊與政策協議"))
                        .font(DSFont.footnote)
                        .foregroundColor(DSColor.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            }
            .interfaceSectionSurface()

            Section(header: Text(localized("版本資訊")).foregroundStyle(DSColor.textSecondary)) {
                HStack {
                    Label(localized("版本"), systemImage: "number")
                        .foregroundColor(DSColor.textPrimary)
                        .labelStyle(IconConsistentLabelStyle())
                    Spacer(minLength: 12)
                    Text(Self.appVersion)
                        .font(DSFont.caption)
                        .foregroundColor(DSColor.textSecondary)
                }

                if let onboarding {
                    actionRow(
                        icon: "hand.wave",
                        title: localized("新手導覽"),
                        detail: localized("再看一次 App 介紹和基本操作"),
                        trailingIcon: "chevron.right"
                    ) {
                        withAnimation(DSAnimation.standard) { onboarding.replay() }
                    }
                    .accessibilityIdentifier("about.onboarding")
                }
            }
            .interfaceSectionSurface()

            if gs.isLoggedIn && subscriptionStore.accountIsProActive {
                Section(header: Text(localized("加入測試")).foregroundStyle(DSColor.textSecondary)) {
                    NavigationLink {
                        TestFlightApplyView()
                    } label: {
                        HStack {
                            Label(localized("加入 TestFlight 測試版"), systemImage: "testtube.2")
                                .foregroundColor(DSColor.textPrimary)
                                .labelStyle(IconConsistentLabelStyle())
                            Spacer(minLength: 12)
                            Text(localized("測試版"))
                                .font(DSFont.caption)
                                .foregroundColor(DSColor.textSecondary)
                        }
                    }
                }
                .interfaceSectionSurface()
            }

            Section(header: Text(localized("開放原始碼")).foregroundStyle(DSColor.textSecondary)) {
                actionRow(
                    icon: "chevron.left.forwardslash.chevron.right",
                    title: localized("原始碼與開源授權"),
                    detail: localized("取得本版本對應原始碼與 MPL-2.0 授權"),
                    trailingIcon: "arrow.up.right"
                ) {
                    if let url = sourceCodeURL {
                        openURL(url)
                    }
                }
            }
            .interfaceSectionSurface()

            Section(header: Text(localized("聯絡方式")).foregroundStyle(DSColor.textSecondary)) {
                actionRow(
                    icon: "envelope.fill",
                    title: localized("電子郵件"),
                    detail: feedbackEmail,
                    trailingIcon: "arrow.up.right"
                ) {
                    if let url = feedbackMailURL {
                        openURL(url)
                    }
                }

                actionRow(
                    icon: "number.circle.fill",
                    title: localized("官方 QQ 群"),
                    detail: officialQQGroupID,
                    trailingIcon: "doc.on.doc"
                ) {
                    PlatformPasteboard.string = officialQQGroupID
                    showCopiedQQGroup = true
                }

                actionRow(
                    icon: "paperplane.fill",
                    title: localized("Telegram 群"),
                    detail: "t.me",
                    trailingIcon: "arrow.up.right"
                ) {
                    if let url = telegramGroupURL {
                        openURL(url)
                    }
                }
            }
            .interfaceSectionSurface()

            Section {
                actionRow(
                    icon: "hand.raised.fill",
                    title: localized("隱私權政策"),
                    detail: localized("本機資料、同步與第三方來源說明"),
                    trailingIcon: "arrow.up.right"
                ) {
                    if let url = privacyPolicyURL {
                        openURL(url)
                    }
                }

                actionRow(
                    icon: "doc.text.fill",
                    title: localized("使用者協議"),
                    detail: localized("使用規則、第三方內容與責任邊界"),
                    trailingIcon: "arrow.up.right"
                ) {
                    if let url = userAgreementURL {
                        openURL(url)
                    }
                }

                actionRow(
                    icon: "creditcard.fill",
                    title: localized("付費服務條款"),
                    detail: localized("未來付費功能、訂閱、退款與 Apple 付款規則"),
                    trailingIcon: "arrow.up.right"
                ) {
                    if let url = paidTermsURL {
                        openURL(url)
                    }
                }
            } header: {
                Text(localized("政策與協議"))
                    .foregroundStyle(DSColor.textSecondary)
            } footer: {
                Text(localized("使用來源配置、第三方服務與未來付費功能前，請先閱讀相關條款。"))
                    .dsSectionFooter()
            }
            .interfaceSectionSurface()
        }
        .softScrollEdges()
        .navigationTitle(localized("關於 Yuedu Reader"))
        .toolbarTitleDisplayMode(.inline)
        .themedAppSurface(for: .settings)
        .alert(localized("已複製"), isPresented: $showCopiedQQGroup) {
            Button(localized("好"), role: .cancel) {}
        } message: {
            Text(String(format: localized("已複製 QQ 群號：%@"), officialQQGroupID))
        }
    }

    private func actionRow(
        icon: String,
        title: String,
        detail: String,
        trailingIcon: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                // Decorative, as the trailing one: VoiceOver reads the row's title and detail,
                // not the symbols' names.
                Image(systemName: icon)
                    .font(DSFont.fixed(size: 18, weight: .medium))
                    .frame(width: 28, height: 28)
                    .foregroundColor(DSColor.textPrimary)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .foregroundColor(DSColor.textPrimary)
                    Text(detail)
                        .font(DSFont.caption)
                        .foregroundColor(DSColor.textSecondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 12)

                Image(systemName: trailingIcon)
                    .font(DSFont.caption)
                    .foregroundColor(DSColor.textSecondary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
    }
}

#Preview {
    NavigationStack { AboutSupportView() }
        .environmentObject(SubscriptionStore.shared)
}
