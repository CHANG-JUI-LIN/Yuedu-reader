import SwiftUI

/// What writing a note opens without 閱讀Pro: where Pro is bought, how this Mac learns of it, and
/// what the last look in iCloud found. It closes once Pro is there.
struct MacProSheet: View {
    let pro: MacProStatus

    @Environment(\.dismiss) private var dismiss

    private static let width: CGFloat = 360

    var body: some View {
        VStack(spacing: DSSpacing.lg) {
            Image(systemName: "lock.fill")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(localized("Mac.NotesNeedPro"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(localized("Mac.GetProHint"))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            finding
            HStack {
                Button(localized("關閉")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(localized("Mac.CheckProAgain")) { Task { await pro.check() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(pro.isChecking)
            }
        }
        .padding(DSSpacing.xl)
        .frame(width: Self.width)
        .onChange(of: pro.isProActive) { _, isActive in
            guard isActive else { return }
            AccessibilityNotification.Announcement(localized("已解鎖 閱讀Pro")).post()
            dismiss()
        }
    }

    @ViewBuilder
    private var finding: some View {
        if pro.isChecking {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel(localized("Mac.CheckingPro"))
        } else if let problem {
            Label(problem, systemImage: "exclamationmark.triangle")
                .font(.subheadline)
                .foregroundStyle(.secondary)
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
    MacProSheet(pro: MacProStatus())
}
