//
//  ListsAndForms+Mac.swift
//  Yuedu Mac
//
//  The shared screens' `List` and `Form`. Left alone, a Mac draws every button in a row with a grey
//  bezel around the whole row, and a list's switches as checkboxes; the screens are written for rows
//  that are plain until pressed, and say themselves what is a button by its colour. A name of the
//  app's own comes before SwiftUI's, so the screens need not know.
//

import SwiftUI

/// A row's button: its label in the accent colour, or red for a deletion, unless the label says
/// otherwise, as on iOS.
struct MacRowButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.role == .destructive ? AnyShapeStyle(DSColor.destructive) : AnyShapeStyle(.tint))
            .opacity(configuration.isPressed || !isEnabled ? 0.45 : 1)
            .contentShape(Rectangle())
    }
}

/// The small switch of a grouped form, wherever a row is.
struct MacRowToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration).toggleStyle(.switch).controlSize(.mini)
    }
}

extension View {
    /// What the rows of a list, a form or a hosted list are drawn with. A menu in one is its label
    /// alone: the label has its own sign where it wants one.
    func macRows() -> some View {
        buttonStyle(MacRowButtonStyle()).toggleStyle(MacRowToggleStyle())
            .menuStyle(.button).menuIndicator(.hidden)
    }
}

@MainActor
func Form<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    SwiftUI.Form { content().macRows() }.formStyle(.grouped)
}

@MainActor
func List<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    SwiftUI.List { content().macRows() }
}

@MainActor
func List<Value: Hashable, Content: View>(selection: Binding<Value?>, @ViewBuilder content: () -> Content) -> some View {
    SwiftUI.List(selection: selection) { content().macRows() }
}

@MainActor
func List<Value: Hashable, Content: View>(selection: Binding<Set<Value>>, @ViewBuilder content: () -> Content) -> some View {
    SwiftUI.List(selection: selection) { content().macRows() }
}

// There is none for `List(data) { … }`: beside SwiftUI's it is ambiguous. Such a list is written `List { ForEach(data) { … } }`.

@MainActor
func List<Data: RandomAccessCollection, ID: Hashable, Row: View>(
    _ data: Data, id: KeyPath<Data.Element, ID>, @ViewBuilder rowContent: @escaping (Data.Element) -> Row
) -> some View {
    SwiftUI.List { ForEach(data, id: id) { rowContent($0).macRows() } }
}
