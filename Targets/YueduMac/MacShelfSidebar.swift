//
//  MacShelfSidebar.swift
//  Yuedu Mac
//
//  The library window's sidebar: the shelf's 書籍類型 (only the kinds it holds; 全部類型 always)
//  and its 分組 (Technotes/MacLayout-2026-12-16.md §4.2). The sidebar's other items come with
//  their pages.
//

import SwiftUI

struct MacShelfSidebar: View {
    @EnvironmentObject private var library: BookStore
    @Binding var selection: BookshelfScope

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
                    }
                }
            }
        }
        .navigationSplitViewColumnWidth(min: 180, ideal: 200)
    }
}

#Preview {
    MacShelfSidebar(selection: .constant(.everything))
        .environmentObject(BookStore(metadataFileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-sidebar-preview.json")))
        .frame(width: 220, height: 400)
}
