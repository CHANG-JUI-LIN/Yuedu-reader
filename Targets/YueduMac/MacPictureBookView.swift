//
//  MacPictureBookView.swift
//  Yuedu Mac
//

import SwiftUI

/// A comic, a PDF or a fixed-layout EPUB in its window.
struct MacPictureBookView: View {
    let bookID: UUID
    /// A fixed-layout EPUB opened as a text book, which turned out to be one of pages.
    var epub: (publication: PublicationSession, reader: MacReaderSession)?
    @EnvironmentObject private var library: BookStore
    @State private var book: MacPictureBook?

    var body: some View {
        if let book {
            MacPictureBookReader(book: book, state: book.state)
        } else {
            Color.black.ignoresSafeArea()
                .onAppear { book = MacPictureBook(bookID: bookID, library: library, epub: epub) }
        }
    }
}

/// The pages on black to every edge, under the same toolbar a text book has, which hides while the
/// reader reads. The page control along the bottom shows with it, and when the pointer goes there.
private struct MacPictureBookReader: View {
    @ObservedObject var book: MacPictureBook
    @ObservedObject var state: FixedPageReaderState
    /// Its bookmarks: 加入書籤 changes the library.
    @EnvironmentObject private var library: BookStore
    @Environment(\.appDependencies) private var dependencies
    @Bindable private var settings = GlobalSettings.shared
    @State private var toolbarIsUp = true

    private var title: String { book.book?.title ?? "" }

    var body: some View {
        ZStack {
            Color.black
            MacPictureBookPages(book: book, dependencies: dependencies)
                .onContinuousHover(coordinateSpace: .local) { phase in hovered(phase) }
            if let message = state.errorMessage {
                failure(message)
            } else if state.isLoading {
                ProgressView().controlSize(.large)
            }
            if state.fixedPageReaderConfiguration.layout == .continuousVerticalScroll, settings.fixedPageAutoScrollButton {
                FixedPageAutoScrollButton(isAutoScrolling: state.isAutoScrolling, isContentScrolling: state.isContentScrolling,
                                          position: settings.fixedPageAutoScrollButtonPosition) { state.onToggleAutoScroll?() }
            }
        }
        .overlay(alignment: .bottom) {
            if showsPageControl {
                MacPageControl(book: book, state: state)
                    .transition(.opacity)
            }
        }
        .animation(DSAnimation.fast, value: showsPageControl)
        .ignoresSafeArea()
        .navigationTitle(title)
        .focusedSceneValue(\.macReader, book)
        .focusedSceneValue(\.macReaderMenu, book.menuState)
        .toolbar { toolbarItems }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .readingToolbar()
        .onAppear {
            book.toolbar.onCoversPages = { toolbarIsUp = $0 }
            book.beginStatistics()
        }
        .onDisappear { book.finishStatistics() }
        // The pages are on black in either appearance.
        .preferredColorScheme(.dark)
    }

    private var showsPageControl: Bool {
        state.totalPages > 0 && state.errorMessage == nil && (toolbarIsUp || book.pointerIsAtBottom || book.openPanel != nil)
    }

    private func hovered(_ phase: HoverPhase) {
        switch phase {
        case .active(let point):
            guard let window = book.controller?.view.window, let height = window.contentView?.frame.height else { return }
            book.toolbar.pointerMoved(to: CGPoint(x: point.x, y: height - point.y))
            let isAtBottom = point.y > height - MacPageControl.pointerBand
            if isAtBottom != book.pointerIsAtBottom { book.pointerIsAtBottom = isAtBottom }
        case .ended:
            book.toolbar.pointerLeft()
        }
    }

    private func failure(_ message: String) -> some View {
        ContentUnavailableView {
            Label(localized("章節載入失敗"), systemImage: "wifi.exclamationmark")
        } description: {
            Text(message)
        } actions: {
            Button(localized("重試")) { state.onReload?() }
        }
    }

    // MARK: - The toolbar

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            panelButton(.contents, title: localized("目錄"), symbol: "list.bullet") {
                MacContentsPanel(entries: entries, currentID: currentEntry, bookID: book.bookID) { entry in
                    book.openPanel = nil
                    state.onSelectChapter?(entry.index)
                }
            }
            .disabled(state.chapterListItems.isEmpty)
        }
        ToolbarItem(placement: .navigation) {
            panelButton(.bookmarks, title: localized("書籤"), symbol: "bookmark.square") {
                MacPictureBookmarksPanel(book: book)
            }
        }
        if #available(macOS 26, *) {
            ToolbarItem(placement: .principal) { titleText }.sharedBackgroundVisibility(.hidden)
        } else if #available(macOS 15, *) {
            ToolbarItem(placement: .principal) { titleText }
        }
        ToolbarItem(placement: .primaryAction) {
            panelButton(.appearance, title: localized("閱讀設定"), symbol: "slider.horizontal.3") {
                FixedPageReaderSettingsView(state: state) { book.openPanel = nil }
                    .frame(width: 360, height: 480)
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button(action: book.toggleBookmark) {
                Label(bookmarkTitle, systemImage: book.isBookmarked ? "bookmark.fill" : "bookmark")
            }
            .help(bookmarkTitle)
            .disabled(state.totalPages == 0)
        }
    }

    private var bookmarkTitle: String { localized(book.isBookmarked ? "移除書籤" : "加入書籤") }

    private var entries: [BookChapter] {
        state.chapterListItems.map { BookChapter(id: $0.id, index: $0.index, title: $0.title, content: "") }
    }

    private var currentEntry: UUID? {
        state.chapterListItems.first { $0.index == state.currentChapterIndex }?.id
    }

    /// The chapter's title beside the book's, which a comic's window is known by.
    private var titleText: some View {
        Text(state.chapterTitle.isEmpty || state.chapterTitle == title ? title : "\(title) — \(state.chapterTitle)")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private func panelButton(_ panel: MacReaderPanel, title: String, symbol: String,
                             @ViewBuilder content: @escaping () -> some View) -> some View {
        Button { book.toggle(panel) } label: {
            Label(title, systemImage: symbol)
        }
        .help(title)
        .popover(
            isPresented: Binding(get: { book.openPanel == panel },
                                 set: { if !$0, book.openPanel == panel { book.openPanel = nil } }),
            arrowEdge: .bottom, content: content
        )
    }
}

/// The controller that loads and shows the pages (`FixedPageReaderViewController`).
private struct MacPictureBookPages: NSViewControllerRepresentable {
    let book: MacPictureBook
    let dependencies: AppDependencies

    func makeNSViewController(context: Context) -> NSViewController {
        guard let controller = book.makeController(dependencies) else {
            AppLogger.error("Picture book has no shelf record", context: ["book": book.bookID.uuidString])
            return NSHostingController(rootView: Color.black)
        }
        return controller
    }

    func updateNSViewController(_ controller: NSViewController, context: Context) {
        // Its window is known a turn after the view is made.
        DispatchQueue.main.async { [weak controller, toolbar = book.toolbar] in
            if let window = controller?.view.window { toolbar.attach(to: window) }
        }
    }
}

// MARK: - The page control

/// Where in the chapter the reader is: drag it, or go on to the chapter beside it. It runs the way
/// the book does.
private struct MacPageControl: View {
    let book: MacPictureBook
    @ObservedObject var state: FixedPageReaderState

    /// How near the bottom of the window the pointer brings it up.
    static let pointerBand: CGFloat = 96
    private static let widest: CGFloat = 560

    private var isRTL: Bool { state.fixedPageReaderConfiguration.progression == .rightToLeft }

    private var pageText: String {
        String(format: localized("第 %d / %d 頁"), state.currentPage + 1, max(state.totalPages, state.currentPage + 1))
    }

    var body: some View {
        HStack(spacing: DSSpacing.md) {
            chapterButton(toTheRight: false)
            Slider(
                value: Binding(get: { Double(state.currentPage) }, set: { state.onJumpToPage?(Int($0.rounded())) }),
                in: 0...Double(max(1, state.totalPages - 1))
            )
            .controlSize(.small)
            .disabled(state.totalPages <= 1)
            .environment(\.layoutDirection, isRTL ? .rightToLeft : .leftToRight)
            .accessibilityLabel(localized("閱讀進度"))
            .accessibilityValue(pageText)
            Text(pageText)
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            chapterButton(toTheRight: true)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, DSSpacing.lg)
        .padding(.vertical, DSSpacing.md)
        .background(.regularMaterial, in: .capsule)
        .frame(maxWidth: Self.widest)
        .padding(DSSpacing.lg)
        // The bar itself never turns with the app's language; only the slider follows the book.
        .environment(\.layoutDirection, .leftToRight)
    }

    private func chapterButton(toTheRight: Bool) -> some View {
        let step = toTheRight != isRTL ? 1 : -1
        let title = localized(step > 0 ? "下一章" : "上一章")
        return Button { book.openChapter(by: step) } label: {
            Image(systemName: toTheRight ? "forward.end" : "backward.end")
        }
        .help(title)
        .accessibilityLabel(title)
        .disabled(book.controller?.hasChapter(by: step) != true)
    }
}

// MARK: - 書籤

/// The pages bookmarked, in the book's order.
private struct MacPictureBookmarksPanel: View {
    @ObservedObject var book: MacPictureBook
    @EnvironmentObject private var library: BookStore

    private var marks: [Bookmark] {
        (library.shelfRecord(id: book.bookID)?.bookmarks ?? []).filter { $0.kind == .bookmark }.sortedByStablePosition()
    }

    var body: some View {
        MacReaderPanelFrame(title: localized("書籤")) {
            if marks.isEmpty {
                ContentUnavailableView(localized("沒有書籤"), systemImage: "bookmark",
                                       description: Text(localized("Mac.NoBookmarksHint")))
            } else {
                List {
                    ForEach(marks) { mark in
                        Button { book.open(mark) } label: {
                            VStack(alignment: .leading, spacing: DSSpacing.xs) {
                                Text(mark.chapterTitle).lineLimit(2)
                                Text([mark.excerpt, mark.date.formatted(date: .abbreviated, time: .omitted)].joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, DSSpacing.xs)
                        .contextMenu {
                            Button(localized("刪除"), role: .destructive) {
                                library.removeBookmark(bookId: book.bookID, bookmarkId: mark.id)
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
    }
}

#Preview {
    MacPictureBookView(bookID: UUID())
        .environmentObject(BookStore())
        .frame(width: 900, height: 700)
}
