import SwiftUI

/// The Mac's one Pro page, which every locked feature opens: what Pro adds, the feature asked for
/// first; where it is bought and how this Mac learns of it; and what the last look in iCloud
/// found. It closes once Pro is there; someone who has Pro already reads that they do.
struct MacProSheet: View {
    let pro: MacProStatus
    /// What the reader tapped to come here; nil for Pro as a whole.
    var highlightedFeature: PremiumFeature?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: DSSpacing.xl) {
                    hero
                    if !pro.isProActive { howToGetPro }
                    PaywallPillarList(leading: highlightedFeature)
                }
                .padding(DSSpacing.xl)
            }
            Divider()
            HStack {
                finding
                Spacer(minLength: DSSpacing.md)
                Button(localized("關閉")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if !pro.isProActive {
                    Button(localized("Mac.CheckProAgain")) { Task { await pro.check() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(pro.isChecking)
                }
            }
            .padding(DSSpacing.lg)
        }
        .frame(width: DSLayout.macSheetSize.width, height: DSLayout.macSheetSize.height)
        .onChange(of: pro.isProActive) { _, isActive in
            guard isActive else { return }
            AccessibilityNotification.Announcement(localized("已解鎖 閱讀Pro")).post()
            dismiss()
        }
    }

    private var hero: some View {
        let pitch = PremiumPitch.pitch(for: highlightedFeature)
        return VStack(spacing: DSSpacing.lg) {
            PaywallShowcase(pillar: highlightedFeature.flatMap(PremiumPillar.pillar(for:)) ?? .understanding)
            VStack(spacing: DSSpacing.sm) {
                Text(localized(pitch.headlineKey))
                    .font(DSFont.title2.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                Text(localized(pro.isProActive ? "所有 Pro 功能都已啟用" : pitch.pitchKey))
                    .font(DSFont.subheadline)
                    .foregroundStyle(DSColor.textSecondary)
            }
            .multilineTextAlignment(.center)
        }
    }

    private var howToGetPro: some View {
        Label(localized("Mac.GetProHint"), systemImage: "iphone")
            .font(DSFont.subheadline)
            .foregroundStyle(DSColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DSSpacing.lg)
            .background(DSColor.surface, in: RoundedRectangle(cornerRadius: DSRadius.lg, style: .continuous))
    }

    @ViewBuilder
    private var finding: some View {
        if pro.isChecking {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel(localized("Mac.CheckingPro"))
        } else if !pro.isProActive, let problem {
            Label(problem, systemImage: "exclamationmark.triangle")
                .font(DSFont.subheadline)
                .foregroundStyle(DSColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var problem: String? {
        switch pro.finding {
        case nil: nil
        case .buildCannotRead: localized("Mac.ProNotInThisBuild")
        case .iCloud(.signedOut): localized("此裝置尚未登入 iCloud")
        case .iCloud(.unreadable): localized("無法確認 iCloud 狀態，請稍後再試")
        case .iCloud(.absent): localized("Mac.NoProInICloud")
        // Mirrored, and no longer active: a monthly plan past the date the iOS app last saw.
        case .iCloud(.entitlement): localized("Mac.ProExpired")
        }
    }
}

#Preview {
    MacProSheet(pro: MacProStatus(), highlightedFeature: .paragraphNote)
}
