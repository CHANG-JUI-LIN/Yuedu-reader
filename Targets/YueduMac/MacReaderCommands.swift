import SwiftUI

extension FocusedValues {
    /// The book open in the window in front, for the menu bar.
    @Entry var macReader: MacReaderSession?
    /// What the menu bar offers for it. Nil too for a book that did not open.
    @Entry var macReaderMenu: MacReaderMenuState?
}

/// Which of the menu bar's reader items can be used now: a value the book's window publishes each
/// time it changes.
struct MacReaderMenuState: Equatable {
    let hasMarks: Bool
    let canBookmark: Bool
    let isBookmarked: Bool
    let canGoBack: Bool
    let hasSearchResults: Bool
    let canEnlargeText: Bool
    let canShrinkText: Bool

    @MainActor
    init(_ reader: MacReaderSession, _ appearance: MacReaderAppearance) {
        hasMarks = reader.marks != nil
        canBookmark = reader.canBookmark
        isBookmarked = reader.isBookmarked
        canGoBack = !reader.returnPlaces.isEmpty
        hasSearchResults = !reader.search.hits.isEmpty
        canEnlargeText = appearance.canEnlargeFont
        canShrinkText = appearance.canShrinkFont
    }
}

/// The menu bar's reader items, under Apple Books' menu names (Technotes/MacLayout-2026-12-16.md
/// §4.5): 編輯 searches the book; 控制項目 turns to the next and the previous page in reading order
/// (the shortcuts Preview gives them), goes back after a jump and bookmarks the page; 顯示方式 opens
/// the book's contents, bookmarks and notes and sets the text's size.
struct MacReaderCommands: Commands {
    let appearance: MacReaderAppearance
    @FocusedValue(\.macReader) private var reader
    @FocusedValue(\.macReaderMenu) private var state

    var body: some Commands {
        CommandMenu(localized("Mac.ControlsMenu")) { controlItems }
        // A book is searched, not a text field: this takes the place of the text views' own items.
        CommandGroup(replacing: .textEditing) { findItems }
        CommandGroup(before: .sidebar) { viewItems }
    }

    /// 控制項目.
    @ViewBuilder
    private var controlItems: some View {
        Button(localized("下一頁")) { reader?.turn(by: 1) }
            .keyboardShortcut(.downArrow, modifiers: [.option, .command])
            .disabled(state == nil)
        Button(localized("上一頁")) { reader?.turn(by: -1) }
            .keyboardShortcut(.upArrow, modifiers: [.option, .command])
            .disabled(state == nil)
        Divider()
        Button(localized("返回")) { reader?.goBack() }
            .keyboardShortcut("[")
            .disabled(state?.canGoBack != true)
        Divider()
        Button(localized(state?.isBookmarked == true ? "移除書籤" : "加入書籤")) { reader?.toggleBookmark() }
            .keyboardShortcut("d")
            .disabled(state?.canBookmark != true)
    }

    /// 編輯's 尋找 items.
    @ViewBuilder
    private var findItems: some View {
        Button(localized("Mac.Find")) { reader?.toggle(.search) }
            .keyboardShortcut("f")
            .disabled(state == nil)
        Button(localized("Mac.FindNext")) { reader?.stepSearch(by: 1) }
            .keyboardShortcut("g")
            .disabled(state?.hasSearchResults != true)
        Button(localized("Mac.FindPrevious")) { reader?.stepSearch(by: -1) }
            .keyboardShortcut("g", modifiers: [.command, .shift])
            .disabled(state?.hasSearchResults != true)
    }

    /// 顯示方式's reader items.
    @ViewBuilder
    private var viewItems: some View {
        Button(localized("目錄")) { reader?.toggle(.contents) }
            .keyboardShortcut("t")
            .disabled(state == nil)
        Button(localized("書籤")) { reader?.toggle(.bookmarks) }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            .disabled(state?.hasMarks != true)
        Button(localized("筆記")) { reader?.toggle(.notes) }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(state?.hasMarks != true)
        Divider()
        Button(localized("放大")) { appearance.stepFontSize(by: 1) }
            .keyboardShortcut("+")
            .disabled(state?.canEnlargeText != true)
        Button(localized("縮小")) { appearance.stepFontSize(by: -1) }
            .keyboardShortcut("-")
            .disabled(state?.canShrinkText != true)
        Button(localized("實際大小")) { appearance.resetFontSize() }
            .keyboardShortcut("0")
            .disabled(state == nil)
        Divider()
    }
}
