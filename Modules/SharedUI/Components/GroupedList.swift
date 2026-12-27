import SwiftUI

/// A page of settings-like rows in titled groups: a list on iOS, which draws them inset and grouped, a grouped form on the
/// Mac, whose lists have no groups. For rows that are neither reordered nor picked from.
struct GroupedList<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(macOS)
        Form(content: content)
        #else
        List(content: content)
        #endif
    }
}

extension View {
    /// A row's swipe actions. A mouse cannot swipe, so on the Mac the row's right-click menu has them
    /// too. For a row without a menu of its own.
    @ViewBuilder
    func rowActions<Actions: View>(
        edge: HorizontalEdge = .trailing, allowsFullSwipe: Bool = true, @ViewBuilder _ actions: @escaping () -> Actions
    ) -> some View {
        #if os(macOS)
        swipeActions(edge: edge, allowsFullSwipe: allowsFullSwipe, content: actions).contextMenu(menuItems: actions)
        #else
        swipeActions(edge: edge, allowsFullSwipe: allowsFullSwipe, content: actions)
        #endif
    }

    /// `rowActions` for a row that is swiped from both sides.
    @ViewBuilder
    func rowActions<Leading: View, Trailing: View>(
        @ViewBuilder leading: @escaping () -> Leading, @ViewBuilder trailing: @escaping () -> Trailing
    ) -> some View {
        let swiped = swipeActions(edge: .leading, content: leading).swipeActions(edge: .trailing, content: trailing)
        #if os(macOS)
        swiped.contextMenu {
            leading()
            trailing()
        }
        #else
        swiped
        #endif
    }

    /// 刪除 in the right-click menu of a row whose list deletes it with `onDelete`, which on a Mac takes
    /// a trackpad.
    @ViewBuilder
    func rowDeletion(_ delete: @escaping () -> Void) -> some View {
        #if os(macOS)
        contextMenu { Button(localized("刪除"), systemImage: "trash", role: .destructive, action: delete) }
        #else
        self
        #endif
    }
}

#Preview {
    GroupedList {
        Section("Group") {
            Text("Row").rowActions { Button("Delete", role: .destructive) {} }
            Button("Action") {}
            Toggle("Switch", isOn: .constant(true))
        }
    }
}
