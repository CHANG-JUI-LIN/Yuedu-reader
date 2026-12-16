//
//  MacShelfSidebar.swift
//  Yuedu Mac
//
//  The library window's sidebar: the shelf's 書籍類型 (only the kinds it holds; 全部類型 always)
//  and its 分組 (Technotes/MacLayout-2026-12-16.md §4.2). Books dragged off the shelf onto a group
//  join it; a group's right-click renames or dissolves it, as its ••• does on iOS. The sidebar's
//  other items come with their pages.
//

import SwiftUI

struct MacShelfSidebar: View {
    @EnvironmentObject private var library: BookStore
    @Binding var selection: BookshelfScope
    @State private var groupToRename: String?
    @State private var newName = ""
    @State private var groupToDissolve: String?

    var body: some View {
        let shelf = library.books
        let groups = library.allGroups
        // A click on the sidebar's empty space keeps the row it had.
        List(selection: Binding<BookshelfScope?>(get: { selection }, set: { if let scope = $0 { selection = scope } })) {
            Section(localized("書架")) {
                ForEach(BookshelfScope.categories(for: shelf)) { category in
                    Label(category.title, systemImage: category.systemImage)
                        .tag(BookshelfScope.category(category))
                }
            }
            if !groups.isEmpty {
                Section(localized("分組")) {
                    ForEach(groups, id: \.self) { group in
                        Label(group, systemImage: "folder")
                            .tag(BookshelfScope.group(group))
                            .dropDestination(for: String.self) { items, _ in
                                let books = MacShelfDrag.books(in: items)
                                guard !books.isEmpty else { return false }
                                library.setGroups(Dictionary(books.map { ($0, group) }, uniquingKeysWith: { first, _ in first }))
                                return true
                            }
                            .contextMenu {
                                Button(localized("重命名分組")) {
                                    newName = group
                                    groupToRename = group
                                }
                                Button(localized("解散分組"), role: .destructive) { groupToDissolve = group }
                            }
                    }
                }
            }
        }
        .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        .alert(
            localized("重命名分組"),
            isPresented: Binding(get: { groupToRename != nil }, set: { if !$0 { groupToRename = nil } })
        ) {
            TextField(localized("分組名稱"), text: $newName)
            Button(localized("確定")) { rename() }
                .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button(localized("取消"), role: .cancel) {}
        }
        .confirmationDialog(
            String(format: localized("解散「%@」？"), groupToDissolve ?? ""),
            isPresented: Binding(get: { groupToDissolve != nil }, set: { if !$0 { groupToDissolve = nil } }),
            titleVisibility: .visible
        ) {
            Button(localized("解散分組"), role: .destructive) {
                if let group = groupToDissolve { library.dissolveGroup(group) }
            }
            Button(localized("取消"), role: .cancel) {}
        } message: {
            Text(localized("書會留在書架上，不再屬於任何分組。"))
        }
    }

    /// The group keeps its row in the sidebar under its new name: a name another group has merges
    /// the two (`BookStore.renameGroup`).
    private func rename() {
        guard let group = groupToRename else { return }
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        library.renameGroup(group, to: name)
        if selection == .group(group) { selection = .group(name) }
    }
}

#Preview {
    MacShelfSidebar(selection: .constant(.everything))
        .environmentObject(BookStore(metadataFileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-sidebar-preview.json")))
        .frame(width: 220, height: 400)
}
