import Combine
import Nuke
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - Fixed page reader container
//
// Owns the active mode reader (paged or webtoon), drives chapter fetching through
// the normal `ChapterFetchManager` pipeline, persists position, and bridges
// state/actions to the SwiftUI overlay via `FixedPageReaderState`. The Mac runs this same
// controller around mode readers of its own (`Targets/YueduMac/MacFixedPage…`).

final class FixedPageReaderViewController: PlatformViewController, FixedPageReaderContainer {

    /// Replaced once by the shelf's record when an online book opens without its table of
    /// contents and the reader fetches it (`loadTableOfContents`).
    private var book: ReadingBook
    private let source: BookSource?
    private weak var store: BookStore?
    private let state: FixedPageReaderState
    private let headers: [String: String]
    /// The source's `ruleContent.imageDecode`, handed to every page it serves; nil for the
    /// sources without one.
    private let imageDecoder: FixedPageImageDecoder?
    private var chapters: [OnlineChapterRef]
    private let chapterFetcher: any ChapterFetching
    /// Fetches an online book's table of contents into the shelf — the same
    /// `BookStore.refreshOnlineBookMetadata` the text reader repairs a missing list with.
    private let refreshTableOfContents: @MainActor (UUID) async throws -> Void
    /// A chapter's pages have been on screen. Until then the reader has no place of its own
    /// to save: a fresh install opens an online manga with no table of contents (each device
    /// keeps its own), and closing that blank reader saved chapter 0 page 0 over the synced
    /// position, which the next sync then uploaded (FB-179).
    private var hasShownChapter = false

    /// Chapter of the page on screen. Found through `heldChapters` as the reader moves.
    private var chapterIndex: Int
    /// The chapters the mode reader holds, each once: the webtoon strip grows at both ends
    /// and counts its pages straight through them (`FixedPageHeldChapters`).
    private var heldChapters = FixedPageHeldChapters()
    private var fixedPageReaderConfiguration: FixedPageReaderConfiguration
    private(set) var reader: (any FixedPageModeReader)?
    private var loadToken = UUID()
    private var saveTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    /// The next chapter whose first images were asked for. Every page turned in a chapter's
    /// last quarter asks for them, and each ask used to fetch and parse that chapter on the
    /// main thread again (FB-114, simulator: 1.24 ms for 70 images) and cancel the one before.
    private var prefetchedNextChapter: Int?
    private var imagePrefetcher = ImagePrefetcher()
    private var currentPages: [FixedPage] = []
    /// Shared with the mode readers, which read it when they load a page or configure a cell.
    private let targetWidthSource = FixedPageTargetWidth()
    /// The width page images are decoded for — the view's own width as of its last layout.
    var targetWidth: CGFloat { targetWidthSource.value }
    /// Single-chapter documents only: the file's own table of contents, used as
    /// in-document jump targets.
    private var documentSections: [FixedPageDocumentSection] = []
    /// The controls are shown and hidden from both sides — this controller and the
    /// SwiftUI overlay (VoiceOver, the touch-zone editor) — so the reader follows the
    /// state itself rather than each place that changes it.
    private var controlsObservation: AnyCancellable?

    init(
        book: ReadingBook,
        store: BookStore,
        state: FixedPageReaderState,
        chapterFetcher: any ChapterFetching,
        refreshTableOfContents: (@MainActor (UUID) async throws -> Void)? = nil
    ) {
        self.book = book
        self.store = store
        self.state = state
        self.chapterFetcher = chapterFetcher
        self.refreshTableOfContents = refreshTableOfContents ?? { [weak store] bookId in
            _ = try await store?.refreshOnlineBookMetadata(bookId: bookId, forceInfoRefresh: true)
        }
        let resolvedSource = book.bookSourceId.flatMap { id in
            BookSourceStore.shared.source(id: id)
        }
        self.source = resolvedSource
        self.imageDecoder = resolvedSource.flatMap { FixedPageImageDecoder(source: $0) }
        self.headers = BookCoverLoader.headers(
            sourceBaseURL: resolvedSource?.bookSourceUrl,
            sourceHeaders: resolvedSource?.parsedHeaders ?? [:]
        )
        if !book.isOnline,
           (book.resolvedPipelineKind == .manga || book.resolvedPipelineKind == .fixedPage),
           (book.onlineChapters ?? []).isEmpty {
            self.chapters = [OnlineChapterRef(index: 0, title: book.title, url: book.contentFilename)]
        } else {
            self.chapters = book.onlineChapters ?? []
        }
        // With no list yet the saved chapter waits as it is; `loadTableOfContents` clamps it
        // against the list it fetches.
        self.chapterIndex = self.chapters.isEmpty
            ? max(0, book.mangaChapterIndex)
            : min(max(0, book.mangaChapterIndex), self.chapters.count - 1)
        self.fixedPageReaderConfiguration = store.fixedPageConfiguration(for: book)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        // Rendered pages are the largest thing this reader holds; closing the book
        // releases them along with the open document. A no-op for a manga book,
        // whose caches are empty.
        Task {
            await PDFPageRasterizer.shared.purge()
            await FixedLayoutEPUBRenderer.shared.purge()
        }
    }

    #if os(macOS)
    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = .black
    }
    #endif

    /// Pixels per point where the pages are drawn.
    private var displayScale: CGFloat {
        #if os(iOS)
        traitCollection.displayScale
        #else
        view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        #endif
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        #if os(iOS)
        view.backgroundColor = .black
        #endif
        NotificationCenter.default.addObserver(
            self, selector: #selector(saveBeforeResigningActive),
            name: .platformAppWillResignActive, object: nil)

        state.onJumpToPage = { [weak self] page in self?.showPage(page) }
        state.onSelectChapter = { [weak self] index in self?.selectTableOfContentsEntry(at: index) }
        state.onSetConfiguration = { [weak self] configuration in self?.changeConfiguration(configuration) }
        state.onNextChapter = { [weak self] in self?.loadNextChapter() }
        state.onPrevChapter = { [weak self] in self?.loadPreviousChapter() }
        state.onStopAutoScroll = { [weak self] in self?.reader?.stopAutoScroll() }
        state.onToggleAutoScroll = { [weak self] in self?.reader?.toggleAutoScroll() }
        state.onReload = { [weak self] in
            guard let self else { return }
            if self.needsTableOfContents {
                self.loadTableOfContents()
            } else {
                self.loadChapter(at: self.chapterIndex, startPage: self.currentChapterPage)
            }
        }

        installReader()
        controlsObservation = state.$showControls
            .removeDuplicates()
            .sink { [weak self] shown in
                self?.reader?.setControlsShown(shown)
            }
        if isSingleChapterDocumentBook { chapterIndex = 0 }
        // SwiftUI loads this view while it builds FixedPageReaderView, which observes
        // `state`: writing it here is publishing from within that view update. The
        // book's first state goes in on the next main-queue turn, once the update is
        // over — the same deferral ReaderScrollHostView gives its refresh ack.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.state.fixedPageReaderConfiguration = self.fixedPageReaderConfiguration
            self.state.isManga = self.book.resolvedPipelineKind == .manga
            self.state.followsMangaDefault = self.state.isManga
                && self.store?.readerSettings.hasFixedPageConfiguration(for: self.book.id) == false
            self.state.chapterListItems = FixedPageChapterListItem.items(from: self.chapters)
            self.state.currentChapterIndex = self.chapterIndex
            if self.needsTableOfContents {
                self.loadTableOfContents()
            } else {
                self.loadChapter(at: self.chapterIndex, startPage: self.restoredStartPage)
            }
        }
    }

    /// An online book with no chapters on this device: a fresh install restores the shelf
    /// from iCloud without any book's table of contents.
    private var needsTableOfContents: Bool {
        book.isOnline && chapters.isEmpty
    }

    /// Fetches the table of contents, then opens the saved chapter and page.
    private func loadTableOfContents() {
        let token = UUID()
        loadToken = token
        state.isLoading = true
        state.errorMessage = nil
        let bookId = book.id
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.refreshTableOfContents(bookId)
            } catch {
                guard self.loadToken == token else { return }
                AppLogger.network("⟐ fixed-page reader: table of contents fetch failed", context: [
                    "bookId": bookId.uuidString,
                    "error": error.localizedDescription,
                ])
                self.state.isLoading = false
                self.state.errorMessage = error.localizedDescription
                return
            }
            guard self.loadToken == token else { return }
            guard let refreshed = self.store?.readingBook(id: bookId),
                  let refs = refreshed.onlineChapters, !refs.isEmpty else {
                AppLogger.network("⟐ fixed-page reader: table of contents came back empty", context: [
                    "bookId": bookId.uuidString,
                ])
                self.state.isLoading = false
                self.state.errorMessage = localized("目錄為空")
                return
            }
            self.book = refreshed
            self.chapters = refs
            self.chapterIndex = min(max(0, refreshed.mangaChapterIndex), refs.count - 1)
            self.state.chapterListItems = FixedPageChapterListItem.items(from: refs)
            self.state.currentChapterIndex = self.chapterIndex
            self.loadChapter(at: self.chapterIndex, startPage: self.restoredStartPage)
        }
    }

    /// Fixed-layout EPUB used to load one page per chapter, so its saved positions
    /// carry the page number in `mangaChapterIndex` with `mangaPage` at 0. Reading
    /// those as a page keeps a mid-book position across the move to a single
    /// chapter; positions saved from now on are (chapter 0, page N). Removable once
    /// no shelf still holds a pre-2026-08 fixed-layout position.
    private var restoredStartPage: Int {
        if isSingleChapterDocumentBook, book.mangaPage == 0, book.mangaChapterIndex > 0 {
            return book.mangaChapterIndex
        }
        return book.mangaPage
    }

    /// Chapter count for progress bookkeeping. A single-chapter document reports 1,
    /// even though a fixed-layout EPUB still persists one chapter ref per page.
    private var progressChapterCount: Int {
        isSingleChapterDocumentBook ? 1 : chapters.count
    }

    private var readableChapters: FixedPageReadableChapters {
        FixedPageReadableChapters(chapters: chapters, isOnline: book.isOnline)
    }

    #if os(iOS)
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layOutReader()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        layOutReader()
    }

    /// 顯示狀態列: the pages stand clear of the status bar, which stays up while reading. Off,
    /// they fill the screen.
    var keepsClearOfStatusBar = false {
        didSet {
            if keepsClearOfStatusBar != oldValue { viewIfLoaded?.setNeedsLayout() }
        }
    }

    /// What the status bar takes of a window with these safe areas. The window's own, not the
    /// view's: a navigation bar adds to that one, and the pages would move with the controls.
    ///
    /// It stands across the top or, on an iPhone Duo, down one side, whose inset is then the
    /// larger. A phone on its side has no status bar, no inset at the top and two alike at the
    /// sides, for its rounded corners.
    static func statusBarInsets(windowSafeArea: UIEdgeInsets) -> UIEdgeInsets {
        UIEdgeInsets(
            top: windowSafeArea.top,
            left: max(0, windowSafeArea.left - windowSafeArea.right),
            bottom: 0,
            right: max(0, windowSafeArea.right - windowSafeArea.left)
        )
    }
    #else
    override func viewDidLayout() {
        super.viewDidLayout()
        layOutReader()
    }
    #endif

    private func layOutReader() {
        var frame = view.bounds
        #if os(iOS)
        if keepsClearOfStatusBar, let window = view.window {
            frame = frame.inset(by: Self.statusBarInsets(windowSafeArea: window.safeAreaInsets))
        }
        #endif
        if let readerView = reader?.view, readerView.frame != frame { readerView.frame = frame }
        // The width follows the view: it is not the width at install time (often zero then), and
        // not the screen's. Unchanged widths skip the write.
        if frame.width > 0, frame.width != targetWidthSource.value {
            targetWidthSource.value = frame.width
        }
    }

    #if os(iOS)
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        backLegacyReaderBars()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        restoreLegacyReaderToolbar()
        saveOnLeaving()
    }
    #else
    override func viewWillDisappear() {
        super.viewWillDisappear()
        saveOnLeaving()
    }
    #endif

    private func saveOnLeaving() {
        saveTask?.cancel()
        // Written now: a page turned inside a chapter waits for the 60-second ceiling
        // (`BookStore.shouldPersistPositionUpdate`), and a backup made right after closing
        // reads the shelf file.
        savePosition(page: currentChapterPage, forceSave: true, notifyLibraryViews: true)
    }

    /// The one place this reader writes its position. Nothing is saved before a chapter has
    /// been on screen (`hasShownChapter`).
    private func savePosition(page: Int, chapter: Int? = nil, forceSave: Bool = false, notifyLibraryViews: Bool) {
        guard hasShownChapter else { return }
        store?.updateMangaPosition(
            bookId: book.id,
            chapter: chapter ?? chapterIndex,
            page: page,
            totalChapters: progressChapterCount,
            pageProgress: documentProgress(forPage: page),
            forceSave: forceSave,
            notifyLibraryViews: notifyLibraryViews
        )
    }

    #if os(iOS)
    // MARK: Native reader bars (iOS 17)

    private weak var backedToolbar: UIToolbar?
    private var savedToolbarAppearances: (
        standard: UIToolbarAppearance,
        compact: UIToolbarAppearance?,
        scrollEdge: UIToolbarAppearance?,
        compactScrollEdge: UIToolbarAppearance?
    )?

    /// iOS 17 leaves the native toolbar transparent over image pages despite SwiftUI's
    /// toolbar background modifier. Resolve the actual navigation host for both a shelf
    /// card push and a search/detail destination; limiting this to ReaderHostingController
    /// left the search reader's progress controls without their backdrop. Restore the
    /// shared toolbar on exit. Remove this compatibility path when iOS 17 is dropped.
    private func backLegacyReaderBars() {
        guard #unavailable(iOS 18.0),
              let navigationController,
              let toolbar = navigationController.toolbar,
              let host = sequence(first: self as UIViewController, next: { $0.parent })
                .first(where: { $0.parent === navigationController })
        else { return }

        // SwiftUI owns the search/detail navigation bar and its status-bar scheme.
        // Only the shelf's UIKit card host needs its navigation-item backdrop set here.
        if host is ReaderHostingController {
            let bar = UINavigationBarAppearance()
            bar.configureWithDefaultBackground()
            host.navigationItem.standardAppearance = bar
            host.navigationItem.compactAppearance = bar
            host.navigationItem.scrollEdgeAppearance = bar
            host.navigationItem.compactScrollEdgeAppearance = bar
        }

        if savedToolbarAppearances == nil {
            backedToolbar = toolbar
            savedToolbarAppearances = (
                toolbar.standardAppearance, toolbar.compactAppearance,
                toolbar.scrollEdgeAppearance, toolbar.compactScrollEdgeAppearance
            )
        }
        let bottom = UIToolbarAppearance()
        bottom.configureWithDefaultBackground()
        toolbar.standardAppearance = bottom
        toolbar.compactAppearance = bottom
        toolbar.scrollEdgeAppearance = bottom
        toolbar.compactScrollEdgeAppearance = bottom
    }

    private func restoreLegacyReaderToolbar() {
        guard let saved = savedToolbarAppearances,
              let toolbar = backedToolbar
        else { return }
        toolbar.standardAppearance = saved.standard
        toolbar.compactAppearance = saved.compact
        toolbar.scrollEdgeAppearance = saved.scrollEdge
        toolbar.compactScrollEdgeAppearance = saved.compactScrollEdge
        savedToolbarAppearances = nil
        backedToolbar = nil
    }
    #endif

    // MARK: Reader installation

    private func installReader() {
        reader?.stopAutoScroll()
        #if os(iOS)
        reader?.willMove(toParent: nil)
        #endif
        reader?.view.removeFromSuperview()
        reader?.removeFromParent()

        #if os(iOS)
        let newReader: any FixedPageModeReader = fixedPageReaderConfiguration.layout == .paged
            ? FixedPagePagedViewController(
                fixedPageReaderConfiguration: fixedPageReaderConfiguration,
                targetWidth: targetWidthSource
            )
            : FixedPageWebtoonViewController(
                fixedPageReaderConfiguration: fixedPageReaderConfiguration,
                targetWidth: targetWidthSource
            )
        #else
        let newReader: any FixedPageModeReader = fixedPageReaderConfiguration.layout == .paged
            ? MacFixedPagePagedViewController(
                fixedPageReaderConfiguration: fixedPageReaderConfiguration,
                targetWidth: targetWidthSource
            )
            : MacFixedPageStripViewController(
                fixedPageReaderConfiguration: fixedPageReaderConfiguration,
                targetWidth: targetWidthSource
            )
        #endif
        newReader.container = self
        newReader.setControlsShown(state.showControls)
        addChild(newReader)
        #if os(iOS)
        view.insertSubview(newReader.view, at: 0)
        newReader.didMove(toParent: self)
        #else
        view.addSubview(newReader.view)
        #endif
        reader = newReader
        layOutReader()
    }

    // MARK: Chapter loading

    /// Opens the chapter at `requested`. When that is a volume heading (a saved place, a row of
    /// the table of contents), the chapter it leads to opens at its first page instead.
    private func loadChapter(at requested: Int, startPage requestedPage: Int) {
        guard chapters.indices.contains(requested) else { return }
        guard let index = readableChapters.opening(requested) else {
            AppLogger.network("⟐ fixed-page reader: the table of contents holds only volume headings", context: [
                "bookId": book.id.uuidString,
                "chapters": chapters.count,
            ])
            state.isLoading = false
            state.errorMessage = localized("目錄只有分卷標題")
            return
        }
        let startPage = index == requested ? requestedPage : 0
        chapterIndex = index
        currentPages = []
        heldChapters.clear()
        prefetchTask?.cancel()
        prefetchedNextChapter = nil
        state.currentChapterIndex = index
        state.isLoading = true
        state.errorMessage = nil
        state.chapterTitle = chapters[index].title

        let token = UUID()
        loadToken = token
        if isSingleChapterDocumentBook {
            loadLocalDocument(startPage: startPage, token: token)
            return
        }
        if isLocalFixedPageBook {
            loadLocalChapter(at: index, startPage: startPage, token: token)
            return
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                let package = try await self.chapterFetcher.fetchChapter(
                    book: self.book, chapterIndex: index, priority: .immediate, store: self.store)
                guard self.loadToken == token else { return }
                let localDir = MangaChapterParser.chapterDirectory(bookId: self.book.id, chapterIndex: index)
                let pages = MangaChapterParser.pages(
                    from: package.content, headers: self.headers, localDir: localDir, imageDecoder: self.imageDecoder
                )
                self.state.isLoading = false
                guard !pages.isEmpty else {
                    self.state.errorMessage = localized("未找到圖片")
                    return
                }
                self.currentPages = pages
                self.heldChapters.reset(to: index, pageCount: pages.count)
                self.reader?.setPages(pages, startPage: max(0, min(startPage, pages.count - 1)))
                self.hasShownChapter = true
                self.prefetchAroundChapters()
                self.prefetchCurrentChapterPages(pages: pages, currentPage: max(0, min(startPage, pages.count - 1)))
            } catch {
                guard self.loadToken == token else { return }
                self.state.isLoading = false
                self.state.errorMessage = error.localizedDescription
            }
        }
    }

    private var isLocalFixedPageBook: Bool {
        !book.isOnline
            && (book.resolvedPipelineKind == .manga || book.resolvedPipelineKind == .fixedPage)
    }

    private var isLocalFixedLayoutEPUBBook: Bool {
        isLocalFixedPageBook
            && book.source == "local_epub"
            && book.contentFilename.lowercased().hasSuffix(".epub")
    }

    private var isLocalPDFBook: Bool {
        isLocalFixedPageBook && book.source == "local_pdf"
    }

    /// A local document whose pages are rasterized on demand — a PDF or a
    /// fixed-layout EPUB. Both load as a single chapter holding every page, so page
    /// numbers stay absolute and turning a page never reopens the document; their
    /// table of contents moves within that chapter instead of loading another one.
    private var isSingleChapterDocumentBook: Bool {
        isLocalPDFBook || isLocalFixedLayoutEPUBBook
    }

    // MARK: Single-chapter documents (PDF / fixed-layout EPUB)

    private func loadLocalDocument(startPage: Int, token: UUID) {
        let filename = book.contentFilename
        let isPDF = isLocalPDFBook
        let fileURL = isPDF
            ? LocalPDFArchive.archiveURL(for: filename)
            : LocalMangaArchive.archiveURL(for: filename)

        Task { [weak self] in
            guard let self else { return }

            var pageCount = 0
            var sections: [FixedPageDocumentSection] = []
            if isPDF {
                pageCount = await PDFPageRasterizer.shared.pageCount(fileURL: fileURL)
                sections = await PDFPageRasterizer.shared.sections(fileURL: fileURL)
            } else {
                do {
                    let info = try await FixedLayoutEPUBRenderer.shared.documentInfo(sourceURL: fileURL)
                    pageCount = info.pageCount
                    sections = info.sections
                } catch {
                    AppLogger.render("Fixed-layout EPUB could not be opened: \(filename)", error: error)
                }
            }
            guard self.loadToken == token else { return }

            self.state.isLoading = false
            guard pageCount > 0 else {
                AppLogger.error("Fixed-page document has no readable pages: \(filename)")
                self.state.errorMessage = isPDF
                    ? LocalPDFArchiveError.cannotReadDocument.errorDescription
                    : localized("無法讀取這本書的頁面")
                return
            }

            let pages = (0..<pageCount).map { pageIndex in
                FixedPage(
                    id: pageIndex,
                    imageURL: fileURL.absoluteString,
                    headers: [:],
                    localURL: nil,
                    renderSource: isPDF
                        ? .pdf(sourceFilename: filename, pageIndex: pageIndex)
                        : .fixedLayoutEPUB(sourceFilename: filename, chapterIndex: pageIndex)
                )
            }
            let resolvedStart = max(0, min(startPage, pageCount - 1))
            self.currentPages = pages
            self.documentSections = sections
            // No bookmarks means no table of contents to show, which the overlay
            // reads as "hide the 目錄 button".
            self.state.chapterListItems = sections.enumerated().map { offset, section in
                FixedPageChapterListItem(id: UUID(), index: offset, title: section.title)
            }
            self.heldChapters.reset(to: self.chapterIndex, pageCount: pages.count)
            self.reader?.setPages(pages, startPage: resolvedStart)
            self.hasShownChapter = true
            self.syncDocumentSection(forPage: resolvedStart)
            self.prefetchCurrentChapterPages(pages: pages, currentPage: resolvedStart)
        }
    }

    /// Keep the top bar's title and the table of contents' checkmark on the section
    /// containing the current page.
    private func syncDocumentSection(forPage page: Int) {
        guard !documentSections.isEmpty else { return }
        let index = documentSections.lastIndex { $0.startPage <= page } ?? 0
        guard state.currentChapterIndex != index || state.chapterTitle != documentSections[index].title else { return }
        state.currentChapterIndex = index
        state.chapterTitle = documentSections[index].title
    }

    private func jumpToDocumentSection(at index: Int) {
        guard documentSections.indices.contains(index) else { return }
        showPage(documentSections[index].startPage)
        syncDocumentSection(forPage: documentSections[index].startPage)
    }

    /// The current page's section, or nil when the document has no table of contents.
    private var currentDocumentSectionIndex: Int? {
        guard !documentSections.isEmpty else { return nil }
        let page = currentChapterPage
        return documentSections.lastIndex { $0.startPage <= page } ?? 0
    }

    private func loadLocalChapter(at index: Int, startPage: Int, token: UUID) {
        Task { [weak self] in
            guard let self else { return }
            do {
                let chapterURL = self.chapters[index].url
                let archiveFilename = chapterURL.isEmpty ? self.book.contentFilename : chapterURL
                // Every page is an entry read straight from the archive; nothing is extracted.
                let pages = try await LocalMangaArchive.pages(archiveFilename: archiveFilename)
                // The archive opened and listed its pages, so a copy an older build
                // extracted at import is dead weight: dropped once, off the main thread.
                let bookId = self.book.id
                let archiveURL = LocalMangaArchive.archiveURL(for: archiveFilename)
                Task.detached(priority: .utility) {
                    await LocalMangaArchive.discardLegacyExtractedPages(bookId: bookId, archiveURL: archiveURL)
                }
                guard self.loadToken == token else { return }
                self.state.isLoading = false
                guard !pages.isEmpty else {
                    self.state.errorMessage = localized("未找到圖片")
                    return
                }
                let resolvedStart = max(0, min(startPage, pages.count - 1))
                // Held like an online chapter's, so page moves keep prefetching the
                // next entries out of the archive ahead of the reader.
                self.currentPages = pages
                self.heldChapters.reset(to: index, pageCount: pages.count)
                self.reader?.setPages(pages, startPage: resolvedStart)
                self.hasShownChapter = true
                self.prefetchCurrentChapterPages(pages: pages, currentPage: resolvedStart)
            } catch {
                guard self.loadToken == token else { return }
                self.state.isLoading = false
                self.state.errorMessage = error.localizedDescription
            }
        }
    }

    /// A table-of-contents row: a chapter load for every book except a PDF, whose
    /// rows are bookmarks inside the single loaded chapter.
    private func selectTableOfContentsEntry(at index: Int) {
        if isSingleChapterDocumentBook {
            jumpToDocumentSection(at: index)
        } else {
            selectChapter(at: index)
        }
    }

    private func selectChapter(at index: Int) {
        guard let opened = readableChapters.opening(index), opened != chapterIndex else { return }
        loadChapter(at: opened, startPage: 0)
    }

    private func loadNextChapter() {
        if isSingleChapterDocumentBook {
            guard let current = currentDocumentSectionIndex else { return }
            jumpToDocumentSection(at: current + 1)
            return
        }
        guard let next = readableChapters.next(after: chapterIndex) else { return }
        loadChapter(at: next, startPage: 0)
    }

    private func loadPreviousChapter() {
        if isSingleChapterDocumentBook {
            guard let current = currentDocumentSectionIndex else { return }
            // Already past a section's first page: go back to that page first.
            let page = currentChapterPage
            jumpToDocumentSection(at: documentSections[current].startPage < page ? current : current - 1)
            return
        }
        guard let previous = readableChapters.previous(before: chapterIndex) else { return }
        loadChapter(at: previous, startPage: 0)
    }

    static func differsOnlyInAutoScrollSpeed(
        _ old: FixedPageReaderConfiguration, _ new: FixedPageReaderConfiguration
    ) -> Bool {
        var probe = old
        probe.autoScrollSpeed = new.autoScrollSpeed
        return probe == new && old != new
    }

    private func changeConfiguration(_ newConfiguration: FixedPageReaderConfiguration) {
        let old = fixedPageReaderConfiguration
        guard newConfiguration != fixedPageReaderConfiguration else { return }
        fixedPageReaderConfiguration = newConfiguration
        store?.readerSettings.setFixedPageConfiguration(newConfiguration, for: book.id)
        state.fixedPageReaderConfiguration = newConfiguration
        state.followsMangaDefault = false
        if Self.differsOnlyInAutoScrollSpeed(old, newConfiguration) {
            // Dragging the speed slider sends a change per step; reinstalling the reader
            // for each would stop a running auto-scroll and reload the chapter (FB-150).
            reader?.setAutoScrollSpeed(newConfiguration.autoScrollSpeed)
            return
        }
        let page = currentChapterPage
        installReader()
        loadChapter(at: chapterIndex, startPage: page)
    }

    // MARK: FixedPageReaderContainer

    /// `page` counts through every held chapter; the title, the slider and the saved
    /// position all take the chapter it falls in and the page within it.
    func reader(didMoveToPage page: Int, total: Int) {
        guard let position = heldChapters.position(ofHeldPage: page) else { return }
        if position.chapter != chapterIndex {
            chapterIndex = position.chapter
            state.currentChapterIndex = position.chapter
            state.chapterTitle = chapters[position.chapter].title
        }
        state.currentPage = position.page
        state.totalPages = position.chapterPageCount
        scheduleSave(page: position.page)
        if isSingleChapterDocumentBook { syncDocumentSection(forPage: position.page) }
        guard !currentPages.isEmpty else { return }
        prefetchCurrentChapterPages(pages: currentPages, currentPage: page)
        if position.chapterPageCount > 3, position.page >= position.chapterPageCount * 3 / 4 {
            prefetchNextChapterImages()
        }
    }

    /// The page on screen, within its own chapter.
    private var currentChapterPage: Int {
        heldChapters.position(ofHeldPage: reader?.currentPageIndex() ?? 0)?.page ?? 0
    }

    /// Shows `page` of the current chapter, wherever the reader holds it.
    private func showPage(_ page: Int) {
        guard let held = heldChapters.heldPage(forPage: page, inChapter: chapterIndex) else { return }
        reader?.goToPage(held, animated: false)
    }

    /// Goes to page `page` of chapter `index`, which loads when it is not the one being read.
    func openPage(_ page: Int, inChapter index: Int) {
        if index == chapterIndex, heldChapters.heldPage(forPage: page, inChapter: index) != nil {
            showPage(page)
        } else {
            loadChapter(at: index, startPage: page)
        }
    }

    /// Whether there is a chapter after this one (`offset` 1) or before it (-1).
    func hasChapter(by offset: Int) -> Bool {
        if isSingleChapterDocumentBook {
            guard let current = currentDocumentSectionIndex else { return false }
            return documentSections.indices.contains(current + offset)
        }
        return (offset > 0 ? readableChapters.next(after: chapterIndex)
            : readableChapters.previous(before: chapterIndex)) != nil
    }

    /// The page on screen as a bookmark keeps it: these books have no characters to count, so the
    /// page's number is its place, and a page takes one of them. Nil before a page shows.
    var bookmarkRange: ReaderPageBookmarkRange? {
        guard hasShownChapter, chapters.indices.contains(chapterIndex) else { return nil }
        let page = currentChapterPage
        return ReaderPageBookmarkRange(spineIndex: chapterIndex, startOffset: page, endOffset: page + 1)
    }

    func readerRequestsNextChapter() { loadNextChapter() }
    func readerRequestsPreviousChapter() { loadPreviousChapter() }
    func readerToggleControls() { state.showControls.toggle() }
    @discardableResult
    func readerHideControlsForPageTurn() -> Bool {
        // Turning the page puts the controls away, as in every reader. Under
        // VoiceOver they stay: nothing else here can be focused (FixedPageReaderState).
        guard state.showControls, !PlatformAccessibility.isVoiceOverRunning else { return false }
        state.showControls = false
        return true
    }
    func readerToggleBookmark() {
        // 一頁一個書籤：這些書沒有字元位移，頁序號就是位置，一頁佔一格。
        guard let range = bookmarkRange else { return }
        let title = isSingleChapterDocumentBook
            ? (currentDocumentSectionIndex.map { documentSections[$0].title } ?? chapters[chapterIndex].title)
            : chapters[chapterIndex].title
        store?.togglePageBookmark(
            bookId: book.id,
            chapterIndex: chapterIndex,
            chapterTitle: title,
            range: range,
            excerpt: String(format: localized("第 %d 頁"), range.startOffset + 1)
        )
    }
    func readerAutoScrollStateChanged(_ isActive: Bool) { state.isAutoScrolling = isActive }
    func readerContentScrollingChanged(_ isScrolling: Bool) { state.isContentScrolling = isScrolling }

    func readerShowTableOfContents() {
        reader?.stopAutoScroll()
        state.showChapterList = true
    }

    func readerAppendNextChapter() async -> [FixedPage]? {
        guard !isSingleChapterDocumentBook,
              let last = heldChapters.chapters.last,
              let nextIndex = readableChapters.next(after: last.index)
        else { return nil }
        let token = loadToken

        do {
            let package = try await chapterFetcher.fetchChapter(
                book: book, chapterIndex: nextIndex, priority: .immediate, store: store)
            let localDir = MangaChapterParser.chapterDirectory(bookId: book.id, chapterIndex: nextIndex)
            let pages = MangaChapterParser.pages(
                from: package.content, headers: headers, localDir: localDir, imageDecoder: imageDecoder
            )
            // Another chapter opened meanwhile: this one belongs to a strip that is gone.
            guard loadToken == token else { return nil }
            if !pages.isEmpty {
                heldChapters.append(nextIndex, pageCount: pages.count)
                currentPages.append(contentsOf: pages)
                return pages
            }
        } catch {
            AppLogger.error("Failed to append next manga chapter", error: error)
        }
        return nil
    }

    func readerPrependPreviousChapter() async -> [FixedPage]? {
        guard !isSingleChapterDocumentBook,
              let first = heldChapters.chapters.first,
              let prevIndex = readableChapters.previous(before: first.index)
        else { return nil }
        let token = loadToken

        do {
            let package = try await chapterFetcher.fetchChapter(
                book: book, chapterIndex: prevIndex, priority: .immediate, store: store)
            let localDir = MangaChapterParser.chapterDirectory(bookId: book.id, chapterIndex: prevIndex)
            let pages = MangaChapterParser.pages(
                from: package.content, headers: headers, localDir: localDir, imageDecoder: imageDecoder
            )
            // Another chapter opened meanwhile: this one belongs to a strip that is gone.
            guard loadToken == token else { return nil }
            if !pages.isEmpty {
                heldChapters.prepend(prevIndex, pageCount: pages.count)
                currentPages.insert(contentsOf: pages, at: 0)
                return pages
            }
        } catch {
            AppLogger.error("Failed to prepend previous manga chapter", error: error)
        }
        return nil
    }

    func readerSurplusChapterPageCount(atStart: Bool) -> Int? {
        heldChapters.surplusChapter(atStart: atStart)?.pageCount
    }

    func readerDidDropChapter(atStart: Bool) {
        guard let dropped = heldChapters.surplusChapter(atStart: atStart) else { return }
        heldChapters.drop(atStart: atStart)
        if atStart {
            currentPages.removeFirst(dropped.pageCount)
        } else {
            currentPages.removeLast(dropped.pageCount)
        }
    }

    // MARK: Prefetching

    private func prefetchAroundChapters() {
        guard book.isOnline else { return }
        let readable = readableChapters
        let next = readable.next(after: chapterIndex)
        let forwardIndices = [next, next.flatMap(readable.next(after:))].compactMap { $0 }
        let previous = readable.previous(before: chapterIndex)
        let backwardIndices = [previous, previous.flatMap(readable.previous(before:))].compactMap { $0 }

        if !forwardIndices.isEmpty {
            Task(priority: .utility) {
                for index in forwardIndices {
                    do {
                        _ = try await chapterFetcher.fetchChapter(
                            book: book,
                            chapterIndex: index,
                            priority: .prefetch,
                            store: store
                        )
                    } catch {
                        AppLogger.error("Manga chapter prefetch failed", error: error)
                    }
                }
            }
        }
        if !backwardIndices.isEmpty {
            Task(priority: .background) {
                for index in backwardIndices {
                    do {
                        _ = try await chapterFetcher.fetchChapter(
                            book: book,
                            chapterIndex: index,
                            priority: .background,
                            store: store
                        )
                    } catch {
                        AppLogger.error("Manga chapter prefetch failed", error: error)
                    }
                }
            }
        }
    }

    private func prefetchCurrentChapterPages(pages: [FixedPage], currentPage: Int) {
        // Rasterized pages are megabytes each and are produced by our own CPU work,
        // unlike the network-bound image pages Nuke streams in.
        let reach = isSingleChapterDocumentBook ? 2 : 5
        let indices = Self.prefetchPageIndices(around: currentPage, pageCount: pages.count, reach: reach)
        guard !indices.isEmpty else { return }
        FixedPageFrameGapProbe.span("fixedPage.prefetch", "pages=\(indices.count)", thresholdMs: 4) {
            FixedPageImageLoader.prefetch(
                indices.map { pages[$0] },
                targetWidth: targetWidth,
                renderScale: displayScale,
                cropBorders: fixedPageReaderConfiguration.cropBorders,
                using: imagePrefetcher)
        }
    }

    /// The pages to warm around `page`: up to `reach` after it, then as many before it,
    /// nearest first. Both ways: with only the pages after it warmed, a page before it that was
    /// never decoded (the book reopened mid-chapter) started loading only once it was back on
    /// screen, and scrolling up showed each one coming in (FB-313).
    static func prefetchPageIndices(around page: Int, pageCount: Int, reach: Int) -> [Int] {
        guard reach > 0, (0..<pageCount).contains(page) else { return [] }
        let after = (page + 1)..<min(page + 1 + reach, pageCount)
        let before = stride(from: page - 1, through: max(0, page - reach), by: -1)
        return Array(after) + Array(before)
    }

    private func prefetchNextChapterImages() {
        guard book.isOnline,
              let nextIndex = readableChapters.next(after: chapterIndex),
              nextIndex != prefetchedNextChapter else { return }
        prefetchedNextChapter = nextIndex

        prefetchTask?.cancel()
        prefetchTask = Task { [weak self] in
            guard let self else { return }
            let package: ChapterPackage
            do {
                package = try await chapterFetcher.fetchChapter(
                    book: book,
                    chapterIndex: nextIndex,
                    priority: .prefetch,
                    store: store
                )
            } catch {
                AppLogger.error("Next manga chapter prefetch failed", error: error)
                // The next page turned asks again, as each one did before it was asked once.
                if self.prefetchedNextChapter == nextIndex { self.prefetchedNextChapter = nil }
                return
            }
            let localDir = MangaChapterParser.chapterDirectory(bookId: book.id, chapterIndex: nextIndex)
            let pages = MangaChapterParser.pages(
                from: package.content, headers: headers, localDir: localDir, imageDecoder: imageDecoder
            )
            let prefetchCount = min(3, pages.count)
            guard prefetchCount > 0 else { return }
            await MainActor.run {
                FixedPageImageLoader.prefetch(
                    Array(pages.prefix(prefetchCount)),
                    targetWidth: self.targetWidth,
                    renderScale: self.displayScale,
                    cropBorders: self.fixedPageReaderConfiguration.cropBorders,
                    using: self.imagePrefetcher)
            }
        }
    }

    private func scheduleSave(page: Int) {
        saveTask?.cancel()
        let index = chapterIndex
        saveTask = Task { [weak self] in
            // convention-allow: timing-wait debounce: coalesces position saves while pages turn
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard let self, !Task.isCancelled else { return }
            FixedPageFrameGapProbe.span("fixedPage.savePosition", thresholdMs: 4) {
                // Written without telling the library views: a publish rebuilt the whole
                // shelf behind the reader — and this reader's own SwiftUI host — once for
                // every page read, the webtoon's missed frames about once a second (FB-133).
                // The text reader saves its scrolling the same way; leaving the reader
                // (`viewWillDisappear`) publishes the position for the shelf.
                self.savePosition(page: page, chapter: index, notifyLibraryViews: false)
            }
        }
    }

    /// These books are one chapter, so chapter-count progress would sit at 0
    /// forever; report the page's share of the document instead. Nil for every other
    /// book, which keeps their existing chapter-based progress untouched.
    private func documentProgress(forPage page: Int) -> Double? {
        guard isSingleChapterDocumentBook, currentPages.count > 1 else { return nil }
        return Double(page) / Double(currentPages.count - 1)
    }
}

extension FixedPageReaderViewController {
    /// The app is leaving the foreground — from the app switcher it may be killed without
    /// running again. The page on screen is written there and then, as the text reader
    /// saves on resign-active (`ReaderView`), instead of in the 0.8 s save that may never
    /// come (FB-183). Nothing is written while a chapter is still loading — a later chapter
    /// too, after `hasShownChapter` — the reader holds no page then, and page 0 would
    /// overwrite the place being opened.
    @objc private func saveBeforeResigningActive() {
        guard let reader, let position = heldChapters.position(ofHeldPage: reader.currentPageIndex()) else {
            return
        }
        saveTask?.cancel()
        savePosition(page: position.page, forceSave: true, notifyLibraryViews: false)
    }
}
