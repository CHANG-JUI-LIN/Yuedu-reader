//
//  MacPictureBook.swift
//  Yuedu Mac
//

import Combine
import SwiftUI

/// A comic, a PDF or a fixed-layout EPUB open in its window. `FixedPageReaderViewController`, the
/// iPhone's own, loads its chapters and keeps its place; this is what the window and the menu bar
/// ask of it.
@MainActor
final class MacPictureBook: ObservableObject, MacOpenBook {
    let bookID: UUID
    let library: BookStore
    let state = FixedPageReaderState()
    let toolbar = MacReaderToolbar()
    /// The toolbar's popover that is open: its button and the menu bar both open it.
    @Published var openPanel: MacReaderPanel? {
        didSet {
            toolbar.panelIsOpen = openPanel != nil
            if openPanel != nil { state.onStopAutoScroll?() }
        }
    }
    /// Where the reader's pointer rests: the page control along the bottom shows for it.
    @Published var pointerIsAtBottom = false

    private(set) var controller: FixedPageReaderViewController?
    /// A fixed-layout EPUB the shelf has as a text book, and the session that opened it and keeps
    /// its place: an EPUB imported here is on the shelf as pages from the start.
    private let epub: (publication: PublicationSession, reader: MacReaderSession)?
    private var statistics: ReadingStatsSessionTracker?
    private var subscriptions: Set<AnyCancellable> = []

    init(bookID: UUID, library: BookStore, epub: (publication: PublicationSession, reader: MacReaderSession)? = nil) {
        self.bookID = bookID
        self.library = library
        self.epub = epub
        // Turning a page puts the toolbar away, as in a text book.
        state.$currentPage.dropFirst().removeDuplicates().sink { [weak self] page in
            guard let self else { return }
            if openPanel == nil { toolbar.pageTurned() }
            if let epub {
                let last = epub.publication.chapters.count - 1
                epub.reader.saveFixedPage(page, progress: last > 0 ? Double(page) / Double(last) : 0)
            }
        }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: MacWindows.openingChanged)
            .filter { $0.userInfo?["book"] as? UUID == bookID }
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.openAsked() } }
            .store(in: &subscriptions)
    }

    var book: ReadingBook? { library.readingBook(id: bookID) }

    /// The controller that shows the pages, made once for the window.
    func makeController(_ dependencies: AppDependencies) -> FixedPageReaderViewController? {
        if let controller { return controller }
        guard var book else { return nil }
        if let epub {
            book.contentPipelineKind = .fixedPage
            book.onlineChapters = FixedLayoutEPUBPageProvider.chapterRefs(from: epub.publication)
            book.mangaChapterIndex = 0
            book.mangaPage = epub.reader.fixedPageStart
        }
        let library = library
        let controller = FixedPageReaderViewController(
            book: book, store: library, state: state, chapterFetcher: dependencies.chapterFetcher,
            refreshTableOfContents: { bookID in
                _ = try await library.refreshOnlineBookMetadata(
                    bookId: bookID, forceInfoRefresh: true, bookSourceFetcher: dependencies.bookSourceFetcher,
                    offlineChapterStore: dependencies.offlineChapterStore, positionStore: dependencies.readingPositionStore)
            }
        )
        self.controller = controller
        // After the controller's own first chapter, which it asks for a turn from now.
        DispatchQueue.main.async { [weak self] in
            DispatchQueue.main.async { self?.openAsked() }
        }
        return controller
    }

    /// Opens the chapter the window was asked for at.
    private func openAsked() {
        guard let target = MacWindows.shared.takeOpening(of: bookID) else { return }
        state.onSelectChapter?(target.spineIndex)
    }

    // MARK: - Statistics

    func beginStatistics() {
        guard statistics == nil, let book else { return }
        statistics = ReadingStatsSessionTracker(bookId: bookID.uuidString, bookTitle: book.title)
    }

    func finishStatistics() {
        if let session = statistics?.finish() { ReadingStatsStore.shared.recordSession(session) }
        statistics = nil
    }

    // MARK: - MacOpenBook

    private var pages: (any MacFixedPageModeReader)? { controller?.reader as? any MacFixedPageModeReader }

    func turn(by step: Int) { pages?.turn(by: step) }
    func openChapter(by offset: Int) { offset > 0 ? state.onNextChapter?() : state.onPrevChapter?() }
    func toggle(_ panel: MacReaderPanel) { openPanel = openPanel == panel ? nil : panel }
    func enlarge(by step: Int) { pages?.zoom(by: step) }
    func resetSize() { pages?.resetZoom() }
    func toggleAutoScroll() { state.onToggleAutoScroll?() }

    var isBookmarked: Bool {
        controller?.bookmarkRange.map { library.isPageBookmarked(bookId: bookID, range: $0) } ?? false
    }

    func toggleBookmark() {
        guard controller?.bookmarkRange != nil else { return }
        controller?.readerToggleBookmark()
        PlatformAccessibility.announce(localized(isBookmarked ? "已加入書籤" : "已移除書籤"))
    }

    func open(_ mark: Bookmark) {
        openPanel = nil
        controller?.openPage(mark.position.charOffset, inChapter: mark.position.spineIndex)
    }

    var menuState: MacReaderMenuState? {
        guard state.errorMessage == nil, state.totalPages > 0 else { return nil }
        let scrolls = state.fixedPageReaderConfiguration.layout == .continuousVerticalScroll
        return MacReaderMenuState(
            hasContents: !state.chapterListItems.isEmpty,
            hasPreviousChapter: controller?.hasChapter(by: -1) == true,
            hasNextChapter: controller?.hasChapter(by: 1) == true,
            hasMarks: true,
            canBookmark: controller?.bookmarkRange != nil,
            isBookmarked: isBookmarked,
            canEnlarge: true,
            canShrink: true,
            isAutoScrolling: scrolls ? state.isAutoScrolling : nil
        )
    }
}
