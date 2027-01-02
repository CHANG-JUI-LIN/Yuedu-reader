import Combine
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
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        Group {
            if let failure = reader.failure {
                ContentUnavailableView {
                    Label(localized("無法開啟書籍"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button(localized("重試")) { Task { await reader.openAgain() } }
                }
                .overlay(alignment: .top) { sourceNotice }
            } else {
                MacReaderPages(reader: reader)
                    .overlay {
                        if reader.strip == nil, let failure = reader.chapterFailure {
                            MacReaderChapterFailureView(reader: reader, chapter: reader.position.spineIndex, message: failure, colors: colors)
                        }
                    }
                    .overlay(alignment: .bottomLeading) { returnButton }
                    .overlay(alignment: .top) { sourceNotice }
                    .overlay(alignment: .bottom) {
                        if let narrator = reader.narrator { MacReaderNarrationReturn(reader: reader, narrator: narrator) }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if reader.search.isNavigating { MacReaderSearchStepper(reader: reader) }
                    }
                    .overlay { if let picture = reader.picture { MacReaderPictureView(picture: picture) { reader.picture = nil } } }
                    .ignoresSafeArea()
            }
        }
        .onChange(of: appearance.style(for: reader.record?.bookID), initial: true) { _, style in
            Task { await reader.wear(style) }
        }
        .onChange(of: activeState) { _, state in if state == .key { reader.wearBookSetup() } }
        #if DEBUG
        .onAppear { MacReaderChecks.run(reader, appearance) }
        #endif
        .navigationTitle(reader.title)
        .focusedSceneValue(\.macReader, reader)
        .focusedSceneValue(\.macReaderMenu, reader.failure == nil ? MacReaderMenuState(reader, appearance) : nil)
        .toolbar { toolbarItems }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .readingToolbar()
        .modifier(MacReaderPresentations(reader: reader))
        .modifier(MacReaderAssistantUpdates(reader: reader))
        // The toolbar and its popovers are drawn for the page under them, not for the Mac's
        // appearance: 黑色 worn in light mode still has light buttons.
        .preferredColorScheme(colors.isDark ? .dark : .light)
    }

    private var colors: MacReaderSpread.Colors {
        reader.strip == nil && reader.spread == nil ? MacReaderSpread.Colors(appearance.style) : reader.shownColors
    }

    /// How 自動換源 is going, for a book that did not open too.
    @ViewBuilder
    private var sourceNotice: some View {
        if let source = reader.source { MacReaderSourceNotice(switching: source.switching, isDark: colors.isDark) }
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
        if let narrator = reader.narrator, narrator.isActive || reader.openPanel == .narration {
            ToolbarItem(placement: .primaryAction) { MacReaderNarrationButton(narrator: narrator) }
            ToolbarItem(placement: .primaryAction) {
                panelButton(.narration, title: localized("語音朗讀"), symbol: "headphones") {
                    MacReaderNarrationPanel(reader: reader, narrator: narrator)
                }
            }
        }
        ToolbarItem(placement: .primaryAction) {
            panelButton(.appearance, title: localized("外觀"), symbol: "textformat.size") {
                MacReaderAppearancePanel(appearance: appearance, options: appearanceOptions) { sheet in
                    reader.openPanel = nil
                    reader.sheet = sheet
                }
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

    private var appearanceOptions: MacReaderAppearancePanel.Options {
        let book = reader.book
        return .init(holdsTwoPages: MacPageArrangement.holdsTwoPages(reader.viewport),
                     allowsFont: book?.allowsUserSelectedReaderFont ?? true,
                     hasBookFont: book?.resolvedPipelineKind ?? .epub == .epub)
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

/// What the open book asks and shows over its pages: the question before a note goes, the reader's
/// sheets, and a failure to show 段評.
private struct MacReaderPresentations: ViewModifier {
    @Bindable var reader: MacReaderSession

    func body(content: Content) -> some View {
        content
            .alert(localized("刪除筆記"),
                   isPresented: Binding(get: { reader.annotationToDelete != nil }, set: { if !$0 { reader.annotationToDelete = nil } }),
                   presenting: reader.annotationToDelete) { mark in
                Button(localized("刪除筆記和標註"), role: .destructive) { reader.marks?.remove(mark) }
                Button(localized("只刪除筆記"), role: .destructive) { reader.marks?.setNote("", on: mark) }
                Button(localized("取消"), role: .cancel) {}
            } message: { _ in
                Text(localized("標註可以保留下來，或是連同筆記一起刪除。"))
            }
            .readerSelectionTranslation(
                isPresented: Binding(get: { reader.translationText != nil }, set: { if !$0 { reader.translationText = nil } }),
                text: reader.translationText ?? "")
            .sheet(item: $reader.sheet) { MacReaderSheetView(sheet: $0, reader: reader) }
            .sheet(item: $reader.bookSheet) { MacReaderBookSheetView(sheet: $0, reader: reader) }
            .alert(localized("段評"), isPresented: Binding(get: { reader.commentsError != nil }, set: { if !$0 { reader.commentsError = nil } })) {
                Button(localized("好")) { reader.commentsError = nil }
            } message: {
                Text(reader.commentsError ?? "")
            }
    }
}

/// The assistant's answers are about the text as it reads now.
private struct MacReaderAssistantUpdates: ViewModifier {
    let reader: MacReaderSession

    func body(content: Content) -> some View {
        content
            .onChange(of: reader.allowsAI) { reader.aiAccessChanged() }
            .onChange(of: reader.style.input.textConversion) { reader.assistant.textChanged() }
            .onReceive(ReplaceRuleStore.shared.$rules.dropFirst()) { _ in reader.assistant.textChanged() }
    }
}

/// A chapter of an online book that did not load, in its page's place: why, and what the reader can
/// do about it. Nothing is tried again by itself (`MacReaderOnlineChapters`).
struct MacReaderChapterFailureView: View {
    let reader: MacReaderSession
    let chapter: Int
    let message: String
    let colors: MacReaderSpread.Colors
    @State private var sourceToSignIn: BookSource?

    var body: some View {
        ContentUnavailableView {
            Label(localized("章節載入失敗"), systemImage: "wifi.exclamationmark")
        } description: {
            Text(localized(message)).lineLimit(4)
            if source != nil { Text(localized("此來源配置要求裝置識別碼，目前沒有提供給它")) }
        } actions: {
            if let source {
                Button(localized("提供裝置識別碼並重試")) { reader.online?.giveDeviceID(to: source, andRetry: chapter) }
                    .buttonStyle(.borderedProminent)
            } else if let signIn = reader.online?.sourceToSignIn {
                Button(localized("來源配置登入")) { sourceToSignIn = signIn }
            }
            Button(localized("重試")) { reader.online?.retry(chapter) }
        }
        .foregroundStyle(Color(nsColor: colors.text))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: colors.background))
        .sheet(item: $sourceToSignIn) { source in
            BookSourceLoginSheet(source: source) { sourceToSignIn = nil }
        }
    }

    private var source: BookSource? { reader.online?.sourceMissingDeviceID(for: chapter) }
}

/// The pages with what is marked on them, and the open note beside its text. A view of its own, so
/// a selection being dragged updates the pages and not the toolbar.
private struct MacReaderPages: View {
    @Bindable var reader: MacReaderSession
    @Environment(MacReaderAppearance.self) private var appearance

    var body: some View {
        surface
        .popover(item: $reader.openNote, attachmentAnchor: .rect(.rect(reader.openNote?.anchor ?? .zero)),
                 arrowEdge: .bottom) { note in
            MacReaderNoteEditor(note: note, onDelete: reader.deleteOpenNote, onUpgrade: reader.askForProToEditNote)
        }
        .popover(item: $reader.footnote, attachmentAnchor: .rect(.rect(reader.footnote?.anchor ?? .zero)),
                 arrowEdge: .bottom) { MacReaderFootnoteView(note: $0) }
    }

    @ViewBuilder
    private var surface: some View {
        if let strip = reader.strip {
            MacReaderStripSurface(
                reader: reader, strip: strip, marks: reader.stripMarks, bars: reader.pageBars.first ?? nil, colors: reader.shownColors,
                onSizeSettled: { size in Task { await reader.layOut(at: size) } },
                onTurn: turn,
                onEnlargeText: { appearance.stepFontSize(by: 1) }
            )
        } else {
            pages
        }
    }

    private var pages: some View {
        MacReaderSurface(
            reader: reader,
            spread: reader.spread,
            marks: reader.pageMarks,
            bars: reader.pageBars,
            emptyBackground: MacReaderSpread.Colors(appearance.style),
            toolbar: reader.toolbar,
            onSizeSettled: { size in Task { await reader.layOut(at: size) } },
            onTurn: turn,
            onEnlargeText: { appearance.stepFontSize(by: 1) }
        )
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

/// A note of the book, beside the link to it.
private struct MacReaderFootnoteView: View {
    let note: MacReaderFootnote

    private static let size = CGSize(width: 360, height: 320)

    var body: some View {
        ViewThatFits(in: .vertical) {
            text
            ScrollView { text }
        }
        .frame(width: Self.size.width)
        .frame(maxHeight: Self.size.height)
    }

    private var text: some View {
        Text(note.text)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DSSpacing.lg)
    }
}

extension View {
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

#Preview {
    let appearance = MacReaderAppearance()
    MacReaderView(reader: MacReaderSession(fileURL: URL(fileURLWithPath: "/preview.epub"), appearance: appearance, pro: MacProStatus()))
        .environment(appearance)
        .frame(width: 1100, height: 760)
}
