import SwiftUI
import Combine

struct LanServerView: View {
    @StateObject private var server = LanWebServer.shared
    @Bindable private var gs = GlobalSettings.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.showsPageCloseButton) private var showsPageCloseButton
    @EnvironmentObject private var store: BookStore

    var body: some View {
        NavigationStack {
            GroupedList {
                // MARK: Status section
                Section {
                    HStack(spacing: 12) {
                        Circle()
                            .fill(server.isRunning ? Color.green : Color.gray)
                            .frame(width: 10, height: 10)
                        Text(server.isRunning ? localized("運行中") : localized("已停止"))
                            .foregroundColor(server.isRunning ? .green : DSColor.textSecondary)
                        Spacer()
                    }
                    .padding(.vertical, 2)

                    if server.isRunning && !server.localIPAddress.isEmpty {
                        HStack {
                            Text(localized("地址"))
                                .foregroundColor(DSColor.textSecondary)
                            Spacer()
                            Text("http://" + server.localIPAddress + ":" + String(server.port))
                                .font(DSFont.monospaced())
                                .foregroundColor(DSColor.accent)
                                .textSelection(.enabled)
                        }
                        if !server.accessPIN.isEmpty {
                            HStack {
                                Text(localized("PIN 碼"))
                                    .foregroundColor(DSColor.textSecondary)
                                Spacer()
                                Text(server.accessPIN)
                                    .font(DSFont.monospaced())
                                    .foregroundColor(DSColor.accent)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                } header: {
                    Text(localized("服務狀態"))
                        .foregroundStyle(DSColor.textSecondary)
                }
                .interfaceSectionSurface()

                // MARK: Toggle button
                Section {
                    Button {
                        if server.isRunning {
                            server.stop()
                        } else {
                            server.bookProvider = store
                            server.start()
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Text(server.isRunning ? localized("停止服務") : localized("啟動服務"))
                                .fontWeight(.semibold)
                                .foregroundColor(server.isRunning ? .red : DSColor.accent)
                            Spacer()
                        }
                    }
                }
                .interfaceSectionSurface()

                // MARK: API endpoints
                Section {
                    endpointRow(method: "GET", path: "/", description: localized("書架列表"))
                    endpointRow(method: "GET", path: "/book/:id", description: localized("書籍詳情"))
                    endpointRow(method: "GET", path: "/api/sources", description: localized("來源配置列表"))
                    endpointRow(method: "GET", path: "/health", description: localized("健康檢查"))
                } header: {
                    Text(localized("可用接口"))
                        .foregroundStyle(DSColor.textSecondary)
                }
                .interfaceSectionSurface()
            }
            .softScrollEdges()
            .navigationTitle(localized("局域網服務"))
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
                    }
                }
            }
            .onAppear {
                server.bookProvider = store
            }
        }
    }

    // MARK: - Helpers

    private func endpointRow(method: String, path: String, description: String) -> some View {
        HStack(spacing: 10) {
            Text(method)
                .font(.system(.caption, design: .monospaced))
                .fontWeight(.semibold)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(DSColor.accent.opacity(0.15))
                .foregroundColor(DSColor.accent)
                .cornerRadius(4)
            Text(path)
                .font(DSFont.monospaced())
                .foregroundColor(DSColor.textPrimary)
            Spacer()
            Text(description)
                .font(DSFont.caption)
                .foregroundColor(DSColor.textSecondary)
        }
        .padding(.vertical, 2)
    }
}
