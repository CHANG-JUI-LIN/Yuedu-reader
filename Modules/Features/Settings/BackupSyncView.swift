import SwiftUI
import UniformTypeIdentifiers

struct BackupSyncView: View {
    @StateObject private var iCloudManager = ICloudSyncManager.shared
    @StateObject private var webDAVManager = WebDAVManager.shared
    @StateObject private var localBackup = LocalBackupManager.shared
    @State private var showingRestorePicker = false
    @State private var pendingRestoreURL: URL?
    @State private var resultAlert: LocalBackupAlert?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.showsPageCloseButton) private var showsPageCloseButton

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        ICloudSyncView()
                    } label: {
                        syncRow(
                            icon: "icloud.fill",
                            title: localized("iCloud 同步"),
                            detail: iCloudManager.statusTitle(isAppSignedIn: true)
                        )
                    }

                    NavigationLink {
                        WebDAVSyncView()
                    } label: {
                        syncRow(
                            icon: "icloud.and.arrow.up.fill",
                            title: localized("WebDAV 同步"),
                            detail: webDAVDetail
                        )
                    }
                } header: {
                    Text(localized("備份與同步方式"))
                        .foregroundStyle(DSColor.textSecondary)
                } 
                .interfaceSectionSurface()

                localBackupSection
            }
            .softScrollEdges()
            .navigationTitle(localized("備份與同步"))
            .toolbarTitleDisplayMode(.inline)
            .themedAppSurface(for: .settings)
            .toolbar {
                if showsPageCloseButton {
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
            .task {
                _ = await iCloudManager.refreshAccountStatus()
            }
            .fileImporter(isPresented: $showingRestorePicker, allowedContentTypes: [.zip]) { result in
                switch result {
                case .success(let url):
                    pendingRestoreURL = url
                case .failure(let error):
                    AppLogger.error("⟐ local backup: picker failed", error: error)
                    resultAlert = LocalBackupAlert(titleKey: "還原失敗", message: error.localizedDescription)
                }
            }
            .alert(
                localized("要還原這份備份嗎？"),
                isPresented: Binding(
                    get: { pendingRestoreURL != nil },
                    set: { if !$0 { pendingRestoreURL = nil } }
                ),
                presenting: pendingRestoreURL
            ) { url in
                Button(localized("還原"), role: .destructive) {
                    restore(from: url)
                }
                Button(localized("取消"), role: .cancel) {}
            } message: { _ in
                Text(localized("LocalBackup.Restore.Message"))
            }
            .alert(
                resultAlert.map { localized($0.titleKey) } ?? "",
                isPresented: Binding(
                    get: { resultAlert != nil },
                    set: { if !$0 { resultAlert = nil } }
                ),
                presenting: resultAlert
            ) { _ in
                Button(localized("好"), role: .cancel) {}
            } message: { alert in
                Text(alert.message)
            }
        }
    }

    // MARK: - 本地備份

    private var localBackupSection: some View {
        Section {
            Button {
                backUp()
            } label: {
                SettingsRowLabel(localized("備份到檔案"), systemImage: "archivebox", role: .action)
            }

            Button {
                showingRestorePicker = true
            } label: {
                SettingsRowLabel(localized("從備份檔還原"), systemImage: "arrow.counterclockwise", role: .action)
            }

            if localBackup.isWorking {
                HStack(spacing: DSSpacing.md) {
                    ProgressView()
                    Text(localized("處理中…"))
                        .foregroundStyle(DSColor.textSecondary)
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text(localized("本地備份"))
                .foregroundStyle(DSColor.textSecondary)
        } footer: {
            Text(localized("LocalBackup.Footer"))
                .dsSectionFooter()
        }
        .disabled(localBackup.isWorking)
        .interfaceSectionSurface()
    }

    private func backUp() {
        Task { @MainActor in
            do {
                let url = try await localBackup.makeBackupFile()
                SystemShareSheet.present(fileURL: url)
            } catch {
                AppLogger.error("⟐ local backup failed", error: error)
                resultAlert = LocalBackupAlert(titleKey: "備份失敗", message: error.localizedDescription)
            }
        }
    }

    private func restore(from url: URL) {
        Task { @MainActor in
            do {
                try await localBackup.restore(from: url)
                resultAlert = LocalBackupAlert(titleKey: "還原完成", message: localized("LocalBackup.Restore.Done"))
            } catch {
                AppLogger.error("⟐ local backup restore failed", error: error)
                resultAlert = LocalBackupAlert(titleKey: "還原失敗", message: error.localizedDescription)
            }
        }
    }

    private var webDAVDetail: String {
        if webDAVManager.serverUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return localized("尚未設定伺服器")
        }
        return webDAVManager.lastSyncDate == nil
            ? localized("已設定，尚未同步")
            : localized("已設定")
    }

    private func syncRow(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: DSSpacing.md) {
            Image(systemName: icon)
                .foregroundColor(DSColor.accent)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: DSSpacing.xs) {
                Text(title)
                    .foregroundColor(DSColor.textPrimary)
                Text(detail)
                    .font(DSFont.caption)
                    .foregroundColor(DSColor.textSecondary)
                    .lineLimit(2)
            }
        }
    }
}

/// The outcome of a local backup or restore, shown once it ends.
private struct LocalBackupAlert {
    /// A localization key.
    var titleKey: String
    var message: String
}

#Preview {
    BackupSyncView()
}

