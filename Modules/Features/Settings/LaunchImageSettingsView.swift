import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Pro settings page for the custom app launch splash: a master switch plus a
/// light / dark image slot. Reached from 外觀主題 (gated at that entry point), so
/// this page itself assumes access and only manages the images.
struct LaunchImageSettingsView: View {
    @Bindable private var settings = GlobalSettings.shared
    @State private var importAlert: LaunchImageImportAlert?

    private var hasAnyLaunchImage: Bool {
        settings.launchImageFileName(for: .light) != nil
            || settings.launchImageFileName(for: .dark) != nil
    }

    var body: some View {
        Form {
            Section {
                Toggle(localized("啟用啟動圖"), isOn: $settings.launchImageEnabled)
            } footer: {
                if settings.launchImageEnabled && !hasAnyLaunchImage {
                    Text(localized("尚未導入任何啟動圖，請在下方選擇圖片。"))
                        .dsSectionFooter(color: .orange)
                } else {
                    Text(localized("開啟後，每次啟動 App 會短暫顯示你設定的啟動圖。"))
                        .dsSectionFooter()
                }
            }
            .interfaceSectionSurface()

            Section {
                launchImageSlot(.light)
            } header: {
                Text(localized("淺色啟動圖"))
                    .foregroundStyle(DSColor.textSecondary)
            } footer: {
                Text(localized("淺色模式啟動時顯示。"))
                    .dsSectionFooter()
            }
            .interfaceSectionSurface()

            Section {
                launchImageSlot(.dark)
            } header: {
                Text(localized("深色啟動圖"))
                    .foregroundStyle(DSColor.textSecondary)
            } footer: {
                Text(localized("深色模式啟動時顯示。若只設定一張，另一模式會沿用。"))
                    .dsSectionFooter()
            }
            .interfaceSectionSurface()
        }
        .softScrollEdges()
        .navigationTitle(localized("啟動圖"))
        .toolbarTitleDisplayMode(.inline)
        .themedAppSurface(for: .settings)
        .alert(item: $importAlert) { alert in
            Alert(
                title: Text(localized("啟動圖匯入失敗")),
                message: Text(alert.message),
                dismissButton: .default(Text(localized("確定")))
            )
        }
    }

    @ViewBuilder
    private func launchImageSlot(_ scheme: LaunchImageScheme) -> some View {
        let image = thumbnail(for: scheme)

        if let image {
            HStack(spacing: DSSpacing.md) {
                Image(platformImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 60, height: 96)
                    .clipShape(RoundedRectangle(cornerRadius: DSRadius.lg, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: DSRadius.lg, style: .continuous)
                            .stroke(DSColor.textSecondary.opacity(0.25), lineWidth: 0.5)
                    )
                Text(localized("已設定"))
                    .font(DSFont.body)
                    .foregroundStyle(DSColor.textSecondary)
                Spacer(minLength: 0)
            }
            .padding(.vertical, DSSpacing.xs)
        }

        ImageSourcePickerButton(
            accessibilityTitle: localized(
                scheme == .dark ? "深色啟動圖" : "淺色啟動圖"
            ),
            onPick: { result in handlePick(result, for: scheme) }
        ) {
            Label(
                image == nil ? localized("選擇圖片") : localized("更換圖片"),
                systemImage: "photo"
            )
        }

        if image != nil {
            Button(role: .destructive) {
                settings.clearLaunchImage(for: scheme)
            } label: {
                Label(localized("移除"), systemImage: "trash")
            }
        }
    }

    private func thumbnail(for scheme: LaunchImageScheme) -> PlatformImage? {
        guard let name = settings.launchImageFileName(for: scheme),
              let url = try? LaunchImageStorageManager.shared.fileURL(fileName: name),
              let image = PlatformImage(contentsOfFile: url.path) else {
            return nil
        }
        return image
    }

    private func handlePick(
        _ result: Result<PickedImageSource, PickedImageError>,
        for scheme: LaunchImageScheme
    ) {
        do {
            switch result {
            case .success(.data(let data)):
                try settings.importLaunchImage(data: data, for: scheme)
            case .success(.file(let url)):
                try settings.importLaunchImage(from: url, for: scheme)
            case .failure(let error):
                importAlert = LaunchImageImportAlert(message: localized(error.messageKey))
            }
        } catch let error as LaunchImageStorageError {
            importAlert = LaunchImageImportAlert(message: localized(error.messageKey))
        } catch {
            importAlert = LaunchImageImportAlert(message: localized("無法匯入啟動圖。"))
        }
    }
}

struct LaunchImageImportAlert: Identifiable {
    let id = UUID()
    let message: String
}

#Preview {
    NavigationStack {
        LaunchImageSettingsView()
    }
}
