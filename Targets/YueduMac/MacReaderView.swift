import SwiftUI

/// A book open in its window (`MacBookWindow`): one page, or two side by side when 雙頁 is on and the
/// window is wide enough, turned with the arrow keys, Page Up and Down, the space bar or a click on
/// either half of the window (`MacReaderSurfaceView`), and with the menu bar's 控制項目 and 顯示方式
/// menus (`MacReaderCommands`).
///
/// The pages fill the window to its top edge, and the toolbar lies over their top margin in the
/// page's own colour: 目錄, 書籤 and 筆記, the book's title, then 外觀, 書內搜尋 and the page's own
/// bookmark. It hides while the reader reads (`MacReaderToolbar`; Technotes/MacLayout-2026-12-16.md
/// §4.4).
struct MacReaderView: View {
    let reader: MacReaderSession
    @Environment(MacReaderAppearance.self) private var appearance

    var body: some View {
        Group {
            if let failure = reader.failure {
                ContentUnavailableView(localized("無法開啟書籍"), systemImage: "book.closed",
                                       description: Text(failure))
            } else {
                MacReaderPages(reader: reader)
                    .overlay(alignment: .bottomLeading) { returnButton }
                    .overlay(alignment: .bottomTrailing) {
                        if reader.search.isNavigating { MacReaderSearchStepper(reader: reader) }
                    }
                    .ignoresSafeArea()
            }
        }
        .onChange(of: appearance.style, initial: true) { _, style in
            Task { await reader.wear(style) }
        }
        #if DEBUG
        .onAppear { MacReaderChecks.run(reader, appearance) }
        #endif
        .navigationTitle(reader.title)
        .focusedSceneValue(\.macReader, reader)
        .focusedSceneValue(\.macReaderMenu, reader.failure == nil ? MacReaderMenuState(reader, appearance) : nil)
        .toolbar { toolbarItems }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .readingToolbar()
        .alert(localized("刪除筆記"),
               isPresented: Binding(get: { reader.annotationToDelete != nil }, set: { if !$0 { reader.annotationToDelete = nil } }),
               presenting: reader.annotationToDelete) { mark in
            Button(localized("刪除筆記和標註"), role: .destructive) { reader.marks?.remove(mark) }
            Button(localized("只刪除筆記"), role: .destructive) { reader.marks?.setNote("", on: mark) }
            Button(localized("取消"), role: .cancel) {}
        } message: { _ in
            Text(localized("標註可以保留下來，或是連同筆記一起刪除。"))
        }
        // The toolbar and its popovers are drawn for the page under them, not for the Mac's
        // appearance: 黑色 worn in light mode still has light buttons.
        .preferredColorScheme(colors.isDark ? .dark : .light)
    }

    private var colors: MacReaderSpread.Colors {
        reader.spread?.colors ?? MacReaderSpread.Colors(appearance.style.theme)
    }

    /// 返回, in the corner of the page's bottom margin after a jump, until the reader has read on.
    @ViewBuilder
    private var returnButton: some View {
        if reader.turnsShowingReturn > 0 {
            Button(action: reader.goBack) {
                Label(localized("返回"), systemImage: "arrow.uturn.backward")
            }
            .macPageChip()
        }
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            panelButton(.contents, title: localized("目錄"), symbol: "list.bullet") {
                MacReaderContentsPanel(reader: reader)
            }
        }
        ToolbarItem(placement: .navigation) {
            panelButton(.bookmarks, title: localized("書籤"), symbol: "bookmark.square") {
                MacReaderMarksPanel(reader: reader, kind: .bookmarks)
            }
            .disabled(reader.marks == nil)
        }
        ToolbarItem(placement: .navigation) {
            panelButton(.notes, title: localized("筆記"), symbol: "note.text") {
                MacReaderMarksPanel(reader: reader, kind: .notes)
            }
            .disabled(reader.marks == nil)
        }
        if #available(macOS 26, *) {
            ToolbarItem(placement: .principal) { title }.sharedBackgroundVisibility(.hidden)
        } else if #available(macOS 15, *) {
            ToolbarItem(placement: .principal) { title }
        }
        ToolbarItem(placement: .primaryAction) {
            panelButton(.appearance, title: localized("外觀"), symbol: "textformat.size") {
                MacReaderAppearancePanel(appearance: appearance,
                                         holdsTwoPages: MacPageArrangement.holdsTwoPages(reader.viewport))
            }
        }
        ToolbarItem(placement: .primaryAction) {
            panelButton(.search, title: localized("搜尋書籍"), symbol: "magnifyingglass") {
                MacReaderSearchPanel(reader: reader)
            }
        }
        if #available(macOS 26, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        ToolbarItem(placement: .primaryAction) {
            Button(action: reader.toggleBookmark) {
                Label(bookmarkTitle, systemImage: reader.isBookmarked ? "bookmark.fill" : "bookmark")
            }
            .help(bookmarkTitle)
            .disabled(!reader.canBookmark)
        }
    }

    private var bookmarkTitle: String { localized(reader.isBookmarked ? "移除書籤" : "加入書籤") }

    /// A toolbar button with its popover hanging from it. The popover closes itself for a click
    /// outside; one another button has replaced by then stays open.
    private func panelButton(_ panel: MacReaderPanel, title: String, symbol: String,
                             @ViewBuilder content: @escaping () -> some View) -> some View {
        Button { reader.toggle(panel) } label: {
            Label(title, systemImage: symbol)
        }
        .help(title)
        .popover(
            isPresented: Binding(get: { reader.openPanel == panel },
                                 set: { if !$0, reader.openPanel == panel { reader.openPanel = nil } }),
            arrowEdge: .bottom, content: content
        )
    }

    /// The book's title, small and grey in the middle of the bar, in place of the window's own
    /// (`readingToolbar`).
    private var title: some View {
        Text(reader.title)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}

/// The pages with what is marked on them, and the open note beside its text. A view of its own, so
/// a selection being dragged updates the pages and not the toolbar.
private struct MacReaderPages: View {
    @Bindable var reader: MacReaderSession
    @Environment(MacReaderAppearance.self) private var appearance

    var body: some View {
        MacReaderSurface(
            reader: reader,
            spread: reader.spread,
            marks: reader.pageMarks,
            emptyBackground: appearance.style.theme.builtInBackgroundColor,
            toolbar: reader.toolbar,
            onSizeSettled: { size in Task { await reader.layOut(at: size) } },
            onTurn: turn,
            onEnlargeText: { appearance.stepFontSize(by: 1) }
        )
        .popover(item: $reader.openNote, attachmentAnchor: .rect(.rect(reader.openNote?.anchor ?? .zero)),
                 arrowEdge: .bottom) { note in
            MacReaderNoteEditor(note: note, onDelete: reader.deleteOpenNote)
        }
    }

    /// The page to the right is the next one, unless the book reads right to left.
    private func turn(_ turn: MacPageTurn) {
        switch turn {
        case .forward: reader.turn(by: 1)
        case .backward: reader.turn(by: -1)
        case .left, .right: reader.turn(by: (turn == .right) != reader.readsRightToLeft ? 1 : -1)
        }
    }
}

private extension View {
    /// The window's own title gives way to the one in the toolbar's middle, and in full screen the
    /// toolbar hides too, coming back with the pointer at the top edge. macOS 14 has neither
    /// option: there the window's title stays beside the buttons, and the toolbar stays in full
    /// screen.
    @ViewBuilder
    func readingToolbar() -> some View {
        if #available(macOS 15, *) {
            toolbar(removing: .title).windowToolbarFullScreenVisibility(.onHover)
        } else {
            self
        }
    }
}

extension FocusedValues {
    /// The book open in the window in front, for the menu bar.
    @Entry var macReader: MacReaderSession?
    /// What the menu bar offers for it. Nil too for a book that did not open.
    @Entry var macReaderMenu: MacReaderMenuState?
}

/// Which of the menu bar's reader items can be used now. A value the window publishes each time it
/// changes: the menu bar follows a focused value, and not what changes inside the session, whose
/// 加入書籤 and 尋找下一個 stayed disabled for as long as the window was open.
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

#Preview {
    MacReaderView(reader: MacReaderSession(fileURL: URL(fileURLWithPath: "/preview.epub"), bookID: "preview",
                                           style: MacReaderAppearance().style))
        .environment(MacReaderAppearance())
        .frame(width: 1100, height: 760)
}
