import SwiftUI

/// A book open in its window (`MacBookWindow`): one page, or two side by side when 雙頁 is on and the
/// window is wide enough, turned with the arrow keys, Page Up and Down, the space bar or a click on
/// either half of the window (`MacReaderSurfaceView`), and with the menu bar's 控制項目 and 顯示方式
/// menus (`MacReaderCommands`).
///
/// The pages fill the window to its top edge, and the toolbar lies over their top margin in the
/// page's own colour: 目錄, the book's title and 外觀, hidden while the reader reads
/// (`MacReaderToolbar`; Technotes/MacLayout-2026-12-16.md §4.4).
struct MacReaderView: View {
    @Bindable var reader: MacReaderSession
    @Environment(MacReaderAppearance.self) private var appearance

    var body: some View {
        Group {
            if let failure = reader.failure {
                ContentUnavailableView(localized("無法開啟書籍"), systemImage: "book.closed",
                                       description: Text(failure))
            } else {
                MacReaderSurface(
                    spread: reader.spread,
                    emptyBackground: appearance.style.theme.builtInBackgroundColor,
                    toolbar: reader.toolbar,
                    onSizeSettled: { size in Task { await reader.layOut(at: size) } },
                    onTurn: turn,
                    onEnlargeText: { appearance.stepFontSize(by: 1) }
                )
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
        .toolbar { toolbarItems }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .readingToolbar()
        // The toolbar and its popovers are drawn for the page under them, not for the Mac's
        // appearance: 黑色 worn in light mode still has light buttons.
        .preferredColorScheme(colors.isDark ? .dark : .light)
    }

    private var colors: MacReaderSpread.Colors {
        reader.spread?.colors ?? MacReaderSpread.Colors(appearance.style.theme)
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button { reader.showsContents.toggle() } label: {
                Label(localized("目錄"), systemImage: "list.bullet")
            }
            .help(localized("目錄"))
            .popover(isPresented: $reader.showsContents, arrowEdge: .bottom) {
                contents
            }
        }
        if #available(macOS 26, *) {
            ToolbarItem(placement: .principal) { title }.sharedBackgroundVisibility(.hidden)
        } else if #available(macOS 15, *) {
            ToolbarItem(placement: .principal) { title }
        }
        ToolbarItem(placement: .primaryAction) {
            Button { reader.showsAppearance.toggle() } label: {
                Label(localized("外觀"), systemImage: "textformat.size")
            }
            .help(localized("外觀"))
            .popover(isPresented: $reader.showsAppearance, arrowEdge: .bottom) {
                MacReaderAppearancePanel(appearance: appearance,
                                         holdsTwoPages: MacPageArrangement.holdsTwoPages(reader.viewport))
            }
        }
    }

    /// The book's title, small and grey in the middle of the bar, in place of the window's own
    /// (`readingToolbar`).
    private var title: some View {
        Text(reader.title)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    /// The spine's chapters; picking one opens it at its first page.
    private var contents: some View {
        List(Array(reader.chapterTitles.enumerated()), id: \.offset) { index, title in
            Button {
                reader.showsContents = false
                Task { await reader.openChapter(index) }
            } label: {
                Text(title)
                    .fontWeight(index == reader.position.spineIndex ? .semibold : .regular)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(index == reader.position.spineIndex ? .isSelected : [])
        }
        // The popover's own material shows its edge: the list's white has none over a white page.
        .scrollContentBackground(.hidden)
        .frame(width: 320, height: 420)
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
}

/// The menu bar's reader items, under Apple Books' menu names (Technotes/MacLayout-2026-12-16.md
/// §4.5): 控制項目 turns to the next and the previous page in reading order (the shortcuts Preview
/// gives them); 顯示方式 opens the book's contents and sets the text's size.
struct MacReaderCommands: Commands {
    let appearance: MacReaderAppearance
    @FocusedValue(\.macReader) private var reader

    var body: some Commands {
        CommandMenu(localized("Mac.ControlsMenu")) {
            Button(localized("下一頁")) { reader?.turn(by: 1) }
                .keyboardShortcut(.downArrow, modifiers: [.option, .command])
                .disabled(noBook)
            Button(localized("上一頁")) { reader?.turn(by: -1) }
                .keyboardShortcut(.upArrow, modifiers: [.option, .command])
                .disabled(noBook)
        }
        CommandGroup(before: .sidebar) {
            Button(localized("目錄")) { reader?.showsContents.toggle() }
                .keyboardShortcut("t")
                .disabled(noBook)
            Divider()
            Button(localized("放大")) { appearance.stepFontSize(by: 1) }
                .keyboardShortcut("+")
                .disabled(noBook || !appearance.canEnlargeFont)
            Button(localized("縮小")) { appearance.stepFontSize(by: -1) }
                .keyboardShortcut("-")
                .disabled(noBook || !appearance.canShrinkFont)
            Button(localized("實際大小")) { appearance.resetFontSize() }
                .keyboardShortcut("0")
                .disabled(noBook)
            Divider()
        }
    }

    /// No window in front reads a book, or its book did not open.
    private var noBook: Bool { reader == nil || reader?.failure != nil }
}

#Preview {
    MacReaderView(reader: MacReaderSession(fileURL: URL(fileURLWithPath: "/preview.epub"), bookID: "preview",
                                           style: MacReaderAppearance().style))
        .environment(MacReaderAppearance())
        .frame(width: 1100, height: 760)
}
