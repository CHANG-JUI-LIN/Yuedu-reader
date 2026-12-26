import SwiftUI

/// 加入分組: 新建分組 first, which names a group in an alert and puts the books straight in,
/// then each of the shelf's groups with how many books it holds, and 取消 on its own below.
/// The bookshelf's selection, a shelf book's ••• and the audiobook player's ••• move books with it.
struct BookshelfAddToGroupSheet: View {
    /// A sheet; or pushed, from a shelf book's ••• on iOS 17, where a sheet asked for from a
    /// menu can be dropped (`MenuModalPresentationPolicy`). Pushed, the navigation bar names
    /// it and its back button is the way out, so the list has no header and no 取消; and the
    /// presenter closes it in `onChoose` by clearing its destination's item. On iOS 17.5
    /// `dismiss()` from the page did nothing when a group's page had pushed it, and popped
    /// the group's page too when the shelf had.
    enum Presentation {
        case sheet
        case push
    }

    let groups: [(name: String, count: Int)]
    var presentation: Presentation = .sheet
    let onChoose: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showsNewGroupAlert = false
    @State private var newGroupName = ""
    /// The list's full height, which the sheet takes: as tall as its buttons, however many
    /// groups there are and however large the text. Nil until the list is laid out.
    @State private var listHeight: CGFloat?

    var body: some View {
        switch presentation {
        case .sheet:
            list.presentationDetents(detents)
        case .push:
            list
                .navigationTitle(localized("加入分組"))
                .toolbarTitleDisplayMode(.inline)
        }
    }

    private var list: some View {
        GroupedList {
            Section {
                Button {
                    newGroupName = ""
                    showsNewGroupAlert = true
                } label: {
                    Label {
                        Text(localized("新建分組"))
                            .foregroundStyle(DSColor.textPrimary)
                    } icon: {
                        Image(systemName: "plus")
                            .foregroundStyle(DSColor.textSecondary)
                    }
                }
                .background {
                    Color.clear.reportsScrollContentHeight { listHeight = $0 }
                }
                ForEach(groups, id: \.name) { group in
                    Button {
                        choose(group.name)
                    } label: {
                        LabeledContent {
                            Text(BookshelfFolderLabel.count(group.count))
                        } label: {
                            Label {
                                Text(group.name)
                                    .foregroundStyle(DSColor.textPrimary)
                            } icon: {
                                Image(systemName: "folder")
                                    .foregroundStyle(DSColor.textSecondary)
                            }
                        }
                        .labeledContentStyle(.trailingValue)
                    }
                }
            } header: {
                if presentation == .sheet {
                    Text(localized("加入分組"))
                        .font(DSFont.subheadline)
                        .foregroundStyle(DSColor.textSecondary)
                        .textCase(nil)
                        .frame(maxWidth: .infinity)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            .interfaceSectionSurface()

            if presentation == .sheet {
                Section {
                    Button {
                        dismiss()
                    } label: {
                        Text(localized("取消"))
                            .font(DSFont.body.weight(.semibold))
                            .foregroundStyle(DSColor.textSecondary)
                            .frame(maxWidth: .infinity)
                    }
                }
                .interfaceSectionSurface()
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("home_add_to_group_list")
        .softScrollEdges()
        .themedAppSurface(for: .bookshelf)
        .alert(localized("新建分組"), isPresented: $showsNewGroupAlert) {
            TextField(localized("分組名稱"), text: $newGroupName)
            Button(localized("新建")) {
                choose(newGroupName.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            Button(localized("取消"), role: .cancel) {}
        }
    }

    /// The list's height once it is known; the medium height for the moment before.
    private var detents: Set<PresentationDetent> {
        if let listHeight { [.height(listHeight)] } else { [.medium] }
    }

    /// Puts the books in `group` and closes the sheet; pushed, `onChoose` closes the page. A
    /// new group left unnamed keeps it open, its books where they were.
    private func choose(_ group: String) {
        guard !group.isEmpty else { return }
        onChoose(group)
        if presentation == .sheet { dismiss() }
    }
}

/// How many books a group holds, said the same on its folder and in 加入分組.
enum BookshelfFolderLabel {
    static func count(_ bookCount: Int) -> String {
        String(format: localized("%d 本"), bookCount)
    }

    static func accessibilityLabel(name: String, books: [ReadingBook]) -> String {
        name + "，" + count(books.count)
    }
}

#Preview("加入分組") {
    Color.clear
        .sheet(isPresented: .constant(true)) {
            BookshelfAddToGroupSheet(groups: [("未看", 18), ("在追", 18), ("同人", 3)]) { _ in }
        }
}

#Preview("加入分組 – 推入（iOS 17）") {
    NavigationStack {
        BookshelfAddToGroupSheet(groups: [("未看", 18), ("在追", 18), ("同人", 3)], presentation: .push) { _ in }
    }
}
