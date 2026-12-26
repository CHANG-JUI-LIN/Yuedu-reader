//
//  SwiftUI+IOSNames.swift
//  yuedu app
//
//  The SwiftUI names that exist only on iOS, given their Mac meaning, so one screen compiles
//  into both apps. Each does what a Mac does in that place (a full-screen cover is a sheet, an
//  inset grouped list is an inset one) or nothing, where a Mac has no such thing (an on-screen
//  keyboard). iOS keeps SwiftUI's own.
//

#if os(macOS)
import SwiftUI

// MARK: - Toolbars

extension ToolbarItemPlacement {
    /// 關閉 or 取消 of a sheet, nearly always: a Mac sheet shows it at its bottom, and drops an item for
    /// `.navigation`.
    static var topBarLeading: ToolbarItemPlacement { .cancellationAction }
    static var topBarTrailing: ToolbarItemPlacement { .primaryAction }
    static var navigationBarLeading: ToolbarItemPlacement { .cancellationAction }
    static var navigationBarTrailing: ToolbarItemPlacement { .primaryAction }
    /// A Mac window has no bar along its bottom: the items go with the rest of its toolbar.
    static var bottomBar: ToolbarItemPlacement { .primaryAction }
}

extension ToolbarPlacement {
    static var navigationBar: ToolbarPlacement { .windowToolbar }
}

extension SearchFieldPlacement {
    enum NavigationBarDrawerMode { case automatic, always }

    static func navigationBarDrawer(displayMode: NavigationBarDrawerMode) -> SearchFieldPlacement { .toolbar }
}

enum MacTitleDisplayMode { case automatic, inline, large }

extension View {
    /// A Mac window's title is always in its title bar.
    func navigationBarTitleDisplayMode(_ mode: MacTitleDisplayMode) -> some View { self }

    func statusBarHidden(_ hidden: Bool = true) -> some View { self }
}

// MARK: - Presentation

extension View {
    /// A Mac window is not covered whole: what covers the screen on iOS is a sheet on it.
    func fullScreenCover<Content: View>(
        isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        sheet(isPresented: isPresented, onDismiss: onDismiss, content: content)
    }

    func fullScreenCover<Item: Identifiable, Content: View>(
        item: Binding<Item?>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        sheet(item: item, onDismiss: onDismiss, content: content)
    }
}

// MARK: - Lists

extension ListStyle where Self == InsetListStyle {
    static var insetGrouped: InsetListStyle { InsetListStyle() }
}

/// Whether a list is being edited. A Mac list selects and reorders without a mode for it; the
/// mode stays for the screens that swap their buttons by it.
enum EditMode: Hashable, Sendable {
    case inactive, transient, active

    var isEditing: Bool { self != .inactive }
}

private struct EditModeKey: EnvironmentKey {
    static let defaultValue: Binding<EditMode>? = nil
}

extension EnvironmentValues {
    var editMode: Binding<EditMode>? {
        get { self[EditModeKey.self] }
        set { self[EditModeKey.self] = newValue }
    }
}

/// Turns the edit mode around it on and off.
struct EditButton: View {
    @Environment(\.editMode) private var editMode

    var body: some View {
        if let editMode {
            Button(localized(editMode.wrappedValue.isEditing ? "完成" : "編輯")) {
                withAnimation { editMode.wrappedValue = editMode.wrappedValue.isEditing ? .inactive : .active }
            }
        }
    }
}

// MARK: - Pickers

extension PickerStyle where Self == MenuPickerStyle {
    /// A Mac picks from a long list in a menu, not on a page of its own.
    static var navigationLink: MenuPickerStyle { .menu }
}

// MARK: - Text fields

/// The keyboards an iOS field asks for; a Mac has its own.
enum MacKeyboardType { case `default`, URL, webSearch, emailAddress, numberPad, decimalPad, numbersAndPunctuation, asciiCapable }

struct TextInputAutocapitalization: Sendable {
    static let never = TextInputAutocapitalization()
    static let words = TextInputAutocapitalization()
    static let sentences = TextInputAutocapitalization()
    static let characters = TextInputAutocapitalization()
}

enum MacAutocapitalizationType { case none, words, sentences, allCharacters }

extension View {
    func keyboardType(_ type: MacKeyboardType) -> some View { self }

    /// A Mac never capitalises what is typed into a field.
    func textInputAutocapitalization(_ style: TextInputAutocapitalization?) -> some View { self }
    func autocapitalization(_ style: MacAutocapitalizationType) -> some View { self }
}
#endif
