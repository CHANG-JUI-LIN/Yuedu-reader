import SwiftUI

/// The menu bar's items that belong to no book, for every window: 設定…, 匯入書籍…, 新增分組…, how
/// the shelf is shown and sorted, 帳號 and 回饋中心 (Technotes/MacLayout-2026-12-16.md §4.5).
struct MacMainCommands: Commands {
    let model: MacMainModel
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.macShelfOrder) private var shelfOrder
    @FocusedValue(\.macShelfLayout) private var shelfLayout
    @FocusedValue(\.macShelfNewGroup) private var newGroup
    @FocusedValue(\.macShelfRefresh) private var refreshShelf

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button(localized("Mac.Settings")) { openWindow(id: MacWindowID.settings) }
                .keyboardShortcut(",")
        }
        CommandGroup(replacing: .newItem) {
            Button(localized("Mac.ImportBooks")) {
                openWindow(id: MacWindowID.main)
                model.importer.pickBooks()
            }
            .keyboardShortcut("o")
            .disabled(model.importer.isImporting)
            Button(localized("網址匯入")) {
                openWindow(id: MacWindowID.main)
                model.importer.importsAddress = true
            }
            .disabled(model.importer.isImporting)
            Divider()
            // For the shelf's selection, as Apple Books' 新增選集 is.
            Button(localized("Mac.NewGroup")) { newGroup?() }
                .keyboardShortcut("n")
                .disabled(newGroup == nil)
        }
        // Only while the shelf is in front, as Apple Books' 顯示方式 shows what the front window has.
        CommandGroup(before: .sidebar) {
            if let shelfLayout {
                Picker(localized("書架"), selection: shelfLayout) {
                    Text(localized("格狀")).tag(true)
                    Text(localized("列表")).tag(false)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            if let shelfOrder { MacShelfSortPicker(selection: shelfOrder) }
            if refreshShelf != nil || shelfLayout != nil {
                Button(localized("重新整理")) { refreshShelf?() }
                    .keyboardShortcut("r")
                    .disabled(refreshShelf == nil)
                Divider()
            }
        }
        SidebarCommands()
        if MacFirebase.hasProject {
            CommandMenu(localized("帳號")) {
                Button(localized("Mac.Account")) {
                    openWindow(id: MacWindowID.main)
                    model.showsAccount = true
                }
            }
        }
        CommandGroup(replacing: .help) {
            if MacFirebase.hasProject {
                Button(localized("回饋中心")) { openSettings(.feedback) }
            }
            Button(localized("新手導覽")) {
                openWindow(id: MacWindowID.main)
                model.onboarding.replay()
            }
            Button(localized("關於 Yuedu Reader")) { openSettings(.about) }
        }
    }

    private func openSettings(_ page: MacSettingsPage) {
        model.settingsPage = page
        openWindow(id: MacWindowID.settings)
    }
}
