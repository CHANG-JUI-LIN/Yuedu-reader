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

private extension View {
    func macRows() -> some View { buttonStyle(MacRowButtonStyle()).toggleStyle(.switch) }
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

@MainActor
func List<Data: RandomAccessCollection, Row: View>(
    _ data: Data, @ViewBuilder rowContent: @escaping (Data.Element) -> Row
) -> some View where Data.Element: Identifiable {
    SwiftUI.List { ForEach(data) { rowContent($0).macRows() } }
}

@MainActor
func List<Data: RandomAccessCollection, ID: Hashable, Row: View>(
    _ data: Data, id: KeyPath<Data.Element, ID>, @ViewBuilder rowContent: @escaping (Data.Element) -> Row
) -> some View {
    SwiftUI.List { ForEach(data, id: id) { rowContent($0).macRows() } }
}
