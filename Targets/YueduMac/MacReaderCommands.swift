import SwiftUI

/// The menu bar's reader items, under Apple Books' menu names (Technotes/MacLayout-2026-12-16.md
/// §4.5): 編輯 searches the book, or with the main window in front the library and the sources; 控制項目 turns to the next and the previous page in reading order
/// (the shortcuts Preview gives them), opens the next and the previous chapter, goes back after a
/// jump and bookmarks the page; 顯示方式 opens the book's contents, bookmarks and notes and sets the
/// text's or the pages' size.
struct MacReaderCommands: Commands {
    @FocusedValue(\.macReader) private var book
    @FocusedValue(\.macReaderMenu) private var state
    @FocusedValue(\.macLibrarySearch) private var searchLibrary

    var body: some Commands {
        CommandMenu(localized("Mac.ControlsMenu")) { controlItems }
        CommandMenu(localized("書籍")) { bookItems }
        // A book is searched, not a text field: this takes the place of the text views' own items.
        CommandGroup(replacing: .textEditing) { findItems }
        CommandGroup(before: .sidebar) { viewItems }
    }

    /// 控制項目.
    @ViewBuilder
    private var controlItems: some View {
        Button(localized("下一頁")) { book?.turn(by: 1) }
            .keyboardShortcut(.downArrow, modifiers: [.option, .command])
            .disabled(state == nil)
        Button(localized("上一頁")) { book?.turn(by: -1) }
            .keyboardShortcut(.upArrow, modifiers: [.option, .command])
            .disabled(state == nil)
        Divider()
        Button(localized("下一章")) { book?.openChapter(by: 1) }
            .keyboardShortcut(.rightArrow, modifiers: [.option, .command])
            .disabled(state?.hasNextChapter != true)
        Button(localized("上一章")) { book?.openChapter(by: -1) }
            .keyboardShortcut(.leftArrow, modifiers: [.option, .command])
            .disabled(state?.hasPreviousChapter != true)
        Button(localized("返回")) { book?.goBack() }
            .keyboardShortcut("[")
            .disabled(state?.canGoBack != true)
        if let isAutoScrolling = state?.isAutoScrolling {
            Divider()
            Button(localized(isAutoScrolling ? "暫停自動捲動" : "開始自動捲動")) { book?.toggleAutoScroll() }
        }
        Divider()
        Button(localized(narrationTitle)) { book?.readAloud() }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .disabled(state?.narration == nil)
        Button(localized("停止")) { book?.stopReadingAloud() }
            .keyboardShortcut(".")
            .disabled(state?.narration == nil || state?.narration == .stopped)
        Button(localized("Mac.NarrationControls")) { book?.toggle(.narration) }
            .disabled(state?.narration == nil)
        Divider()
        Button(localized(state?.isBookmarked == true ? "移除書籤" : "加入書籤")) { book?.toggleBookmark() }
            .keyboardShortcut("d")
            .disabled(state?.canBookmark != true)
    }

    /// 書籍: the book in front, and its source.
    @ViewBuilder
    private var bookItems: some View {
        Button(localized("Mac.WorkDetail")) { book?.openWorkDetail() }
            .keyboardShortcut("i")
            .disabled(state?.hasWorkDetail != true)
        Divider()
        Button(localized("Mac.TranslateChapters")) { book?.openTranslation() }
            .disabled(state?.hasAI != true)
        Button(localized("Mac.Assistant")) { book?.openAssistant() }
            .disabled(state?.hasAI != true)
        if let actions = state?.bookActions, !actions.isEmpty {
            Divider()
            ForEach(actions, id: \.id) { action in
                Button(action.title) { book?.perform(action.id) }
                    .keyboardShortcut(action.id == .refresh ? KeyboardShortcut("r") : nil)
            }
        }
    }

    private var narrationTitle: String {
        switch state?.narration {
        case .playing: "Mac.PauseReading"
        case .paused: "Mac.ResumeReading"
        default: "Mac.ReadAloud"
        }
    }

    /// 編輯's 尋找 items.
    @ViewBuilder
    private var findItems: some View {
        Button(localized("Mac.Find")) {
            if let searchLibrary { searchLibrary() } else { book?.toggle(.search) }
        }
        .keyboardShortcut("f")
        .disabled(searchLibrary == nil && state?.canSearch != true)
        Button(localized("Mac.FindNext")) { book?.stepSearch(by: 1) }
            .keyboardShortcut("g")
            .disabled(state?.hasSearchResults != true)
        Button(localized("Mac.FindPrevious")) { book?.stepSearch(by: -1) }
            .keyboardShortcut("g", modifiers: [.command, .shift])
            .disabled(state?.hasSearchResults != true)
    }

    /// 顯示方式's reader items.
    @ViewBuilder
    private var viewItems: some View {
        Button(localized("目錄")) { book?.toggle(.contents) }
            .keyboardShortcut("t")
            .disabled(state?.hasContents != true)
        Button(localized("書籤")) { book?.toggle(.bookmarks) }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            .disabled(state?.hasMarks != true)
        Button(localized("筆記")) { book?.toggle(.notes) }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(state?.hasNotes != true)
        Divider()
        Button(localized("放大")) { book?.enlarge(by: 1) }
            .keyboardShortcut("+")
            .disabled(state?.canEnlarge != true)
        Button(localized("縮小")) { book?.enlarge(by: -1) }
            .keyboardShortcut("-")
            .disabled(state?.canShrink != true)
        Button(localized("實際大小")) { book?.resetSize() }
            .keyboardShortcut("0")
            .disabled(state == nil)
        Divider()
    }
}
