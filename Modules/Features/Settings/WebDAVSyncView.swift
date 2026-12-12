import SwiftUI
import Combine

struct WebDAVSyncView: View {

    @StateObject private var manager = WebDAVManager.shared
    @Bindable private var gs = GlobalSettings.shared

    @State private var showAlert = false
    @State private var alertTitle = ""
    @State private var alertMessage = ""
    @State private var showConflictAlert = false

    // MARK: - Body

    var body: some View {
        Form {
            serverSection
            autoSyncSection
            actionsSection
            statusSection
        }
        .softScrollEdges()
        .navigationTitle(localized("WebDAV 同步"))
        .toolbarTitleDisplayMode(.inline)
        .themedAppSurface(for: .settings)
        .disabled(manager.isSyncing)
        .overlay {
            if manager.isSyncing {
                syncingOverlay
            }
        }
        .alert(alertTitle, isPresented: $showAlert) {
            Button(localized("確定"), role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
        .onChange(of: manager.pendingConflict != nil) { _, hasConflict in
            if hasConflict { showConflictAlert = true }
        }
        .onAppear {
            // Auto sync may have found the conflict while this page was closed.
            if manager.pendingConflict != nil { showConflictAlert = true }
        }
        .alert(localized("偵測到備份衝突"), isPresented: $showConflictAlert) {
            Button(localized("使用雲端備份"), role: .destructive) {
                Task { await resolveConflict(keepRemote: true) }
            }
            Button(localized("保留本地資料"), role: .cancel) {
                Task { await resolveConflict(keepRemote: false) }
            }
        } message: {
            if let c = manager.pendingConflict {
                Text(conflictMessage(c))
            }
        }
    }

    private func conflictMessage(_ c: SyncConflict) -> String {
        let fmt = DateFormatter()
        fmt.dateStyle = .short; fmt.timeStyle = .short
        let remoteDate = fmt.string(from: c.remote.backupDate)
        let localDate  = c.localLastSync.map { fmt.string(from: $0) } ?? localized("從未同步")
        return String(format: localized("雲端備份來自裝置「%1$@」（%2$@）。本裝置上次同步：%3$@。請選擇要使用哪個版本。"),
                      c.remote.deviceName, remoteDate, localDate)
    }

    // MARK: - Sections

    private var serverSection: some View {
        Section(header: Text(localized("伺服器設定")).foregroundStyle(DSColor.textSecondary)) {
            HStack {
                Text(localized("網址"))
                    .foregroundColor(DSColor.textSecondary)
                TextField("https://example.com/dav", text: $manager.serverUrl)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .keyboardType(.URL)
            }
            HStack {
                Text(localized("帳號"))
                    .foregroundColor(DSColor.textSecondary)
                TextField(localized("使用者名稱"), text: $manager.username)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
            }
            HStack {
                Text(localized("密碼"))
                    .foregroundColor(DSColor.textSecondary)
                SecureField(localized("密碼"), text: $manager.password)
            }
        }
        .interfaceSectionSurface()
    }

    private var autoSyncSection: some View {
        Section {
            Toggle(localized("自動同步"), isOn: $gs.webDAVAutoSync)
                .tint(DSColor.accent)
                .disabled(manager.serverUrl.isEmpty)
                .onChange(of: gs.webDAVAutoSync) { _, on in
                    if on { WebDAVAutoSync.shared.autoSyncTurnedOn() }
                }
            if manager.pendingConflict != nil {
                Button {
                    showConflictAlert = true
                } label: {
                    Label(localized("選擇要保留的版本"), systemImage: "exclamationmark.triangle")
                        .foregroundColor(DSColor.accent)
                }
            }
        } footer: {
            Text(localized("開啟後，App 回到前台時會還原其他裝置較新的備份，切到背景時自動備份。兩邊都有變更時會暫停，等你選擇要保留的版本。"))
                .dsSectionFooter()
        }
        .interfaceSectionSurface()
    }

    private var actionsSection: some View {
        Section(header: Text(localized("操作")).foregroundStyle(DSColor.textSecondary)) {
            Button {
                Task { await testConnection() }
            } label: {
                Label(localized("測試連線"), systemImage: "network")
                    .foregroundColor(DSColor.accent)
            }

            Button {
                Task { await runBackup() }
            } label: {
                Label(localized("備份到雲端"), systemImage: "icloud.and.arrow.up")
                    .foregroundColor(DSColor.accent)
            }

            Button {
                Task { await runRestore() }
            } label: {
                Label(localized("從雲端還原"), systemImage: "icloud.and.arrow.down")
                    .foregroundColor(DSColor.accent)
            }
        }
        .interfaceSectionSurface()
    }

    private var statusSection: some View {
        Section(header: Text(localized("狀態")).foregroundStyle(DSColor.textSecondary)) {
            if let date = manager.lastSyncDate {
                HStack {
                    Text(localized("上次同步"))
                        .foregroundColor(DSColor.textSecondary)
                    Spacer()
                    Text(date, style: .relative)
                        .foregroundColor(DSColor.textPrimary)
                }
            }
            if !manager.statusMessage.isEmpty {
                Text(manager.statusMessage)
                    .foregroundColor(DSColor.textSecondary)
                    .font(DSFont.footnote)
            }
        }
        .interfaceSectionSurface()
    }

    private var syncingOverlay: some View {
        ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .scaleEffect(1.4)
                Text(manager.statusMessage)
                    .foregroundColor(.white)
                    .font(DSFont.subheadline)
            }
            .padding(24)
            .background(.ultraThinMaterial)
            .cornerRadius(16)
        }
    }

    // MARK: - Actions

    private func testConnection() async {
        guard validateSettings() else { return }
        let ok = await manager.testConnection()
        await MainActor.run {
            alertTitle   = ok ? localized("連線成功") : localized("連線失敗")
            alertMessage = ok
                ? localized("已成功連線至 WebDAV 伺服器")
                : localized("無法連線，請確認網址、帳號及密碼")
            showAlert = true
        }
    }

    private func runBackup() async {
        guard validateSettings() else { return }
        do {
            try await manager.backup()
            WebDAVAutoSync.shared.noteManualBackup()
            await MainActor.run {
                alertTitle   = localized("備份成功")
                alertMessage = localized("資料已成功備份至雲端")
                showAlert    = true
            }
        } catch {
            presentError(error)
        }
    }

    private func runRestore() async {
        guard validateSettings() else { return }
        do {
            try await manager.restore()
            // A cross-device conflict returns without restoring; the dialog takes it from here.
            guard manager.pendingConflict == nil else { return }
            WebDAVAutoSync.shared.noteManualRestore()
            await MainActor.run {
                alertTitle   = localized("還原成功")
                alertMessage = localized("資料已還原，書庫與替換規則已即時更新")
                showAlert    = true
            }
        } catch {
            presentError(error)
        }
    }

    private func resolveConflict(keepRemote: Bool) async {
        do {
            try await WebDAVAutoSync.shared.resolveConflict(keepRemote: keepRemote)
        } catch {
            presentError(error)
        }
    }

    // MARK: - Helpers

    @discardableResult
    private func validateSettings() -> Bool {
        guard !manager.serverUrl.isEmpty else {
            alertTitle   = localized("設定不完整")
            alertMessage = localized("請填寫伺服器網址")
            showAlert    = true
            return false
        }
        return true
    }

    private func presentError(_ error: Error) {
        Task { @MainActor in
            alertTitle   = localized("操作失敗")
            alertMessage = error.localizedDescription
            showAlert    = true
        }
    }
}

#Preview {
    NavigationStack {
        WebDAVSyncView()
    }
}
