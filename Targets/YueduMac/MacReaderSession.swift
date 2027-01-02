import AppKit
import Combine
import CryptoKit
import Observation
import YueduCoreText

/// Where a library book's place is kept: its position file (`JSONFileReadingPositionStore`, as
/// iOS keeps it, written through this reading's `ReadingPlaceWriter`) and the shelf's percentage
/// on its record.
struct MacReadingRecord {
    let library: BookStore
    let bookID: UUID
    let positions: JSONFileReadingPositionStore
    let places: ReadingPlaceWriter
    /// The book as the library has it now, its chapters included.
    @MainActor var book: ReadingBook? { library.readingBook(id: bookID) }
}

/// One book open in a Mac reader window: the browser engine laying it out, whatever its format
/// (`MacReaderContent`), and the place the reader is at.
///
/// The place is a reading position (`spineIndex`, `charOffset`), never a page number: pages
/// move when a chapter is laid out, the window changes size or the text does, and the page shown
/// is found from the place each time. With two pages side by side the reader moves a spread at a
/// time, and a page stands for the spread that holds it (`spreadStart(holding:)`).
@MainActor
@Observable
final class MacReaderSession {
    /// The book's title once it is open.
    private(set) var title = ""
    /// 目錄, as the book lists it: an entry can point inside a chapter.
    private(set) var contents: [BookChapter] = []
    /// The chapters laid out, by title.
    private(set) var chapterTitles: [String] = []
    /// The same, as the book's text is asked for by chapter.
    private(set) var chapters: [BookChapter] = []
    /// The page or pages shown.
    private(set) var spread: MacReaderSpread?
    /// The chapters as they scroll (捲動), in place of pages.
    private(set) var strip: MacReaderStrip?
    /// 自動捲動 is on.
    var isAutoScrolling = false
    /// Text the system translates, in a popover of its own.
    var translationText: String?
    /// A note of the book the reader opened from its link.
    var footnote: MacReaderFootnote?
    /// 頁首 and 頁尾 of each page shown, in the spread's order.
    var pageBars: [ReaderPageBars?] = []
    /// Whether the book reads right to left (vertical writing): its next page is to the left.
    private(set) var readsRightToLeft = false
    private(set) var position = CoreTextReadingPosition.chapterStart(0)
    /// Why the book did not open.
    private(set) var failure: String?
    /// The book is drawn as fixed pages: its window shows it in the reader for those.
    private(set) var fixedPages: PublicationSession?
    /// 整章翻譯 of this book, as the reader has it on.
    var translation = ReaderTranslationPresentation.off
    /// The toolbar's popover that is open: its button and the menu bar both open it.
    var openPanel: MacReaderPanel? {
        didSet { toolbar.panelIsOpen = openPanel != nil }
    }
    /// The note being written, in a popover beside its text. Written to the book as it closes.
    var openNote: MacReaderNote? {
        didSet {
            toolbar.noteIsOpen = openNote != nil
            if let oldValue, oldValue !== openNote { write(oldValue) }
        }
    }
    /// The highlight whose note the reader asked to delete, until they say what goes with it.
    var annotationToDelete: Bookmark?
    /// What is over the window: 閱讀設定, or what something the reader asked for takes.
    var sheet: MacReaderSheet?
    /// The same, for what is about the book itself or its source.
    var bookSheet: MacReaderBookSheet?
    /// A picture of the book, shown over the window by itself.
    var picture: MacReaderPicture?
    /// Why a paragraph's comments did not open.
    var commentsError: String?
    /// The text the reader selected on the pages shown.
    var selection: MacReaderTextRange?
    /// The search result the pages show, washed in the search colour.
    var searchHit: MacReaderTextRange?
    /// Places the reader left for a chapter, a mark or a search result, the last one last.
    var returnPlaces: [CoreTextReadingPosition] = []
    /// Page turns until 返回 leaves the page: the reader stays. ⌘[ still goes back.
    var turnsShowingReturn = 0
    /// The book's bookmarks, highlights and notes; nil for a file outside the library.
    let marks: MacReaderMarks?
    /// Whether the reader has Pro, which writing notes needs.
    let pro: MacProStatus
    /// 書內搜尋: the last search and its results, kept while the book is open.
    let search = ReaderBookSearchSession()
    /// The size the window last settled at.
    private(set) var viewport: CGSize = .zero

    /// The videos and web pages started in the text.
    @ObservationIgnored var playing: [String: InlineLiveContent] = [:]
    /// The view that shows the text.
    @ObservationIgnored weak var textView: MacReaderTextView?
    /// Counts the strips asked for: one older than the last gives way to it.
    @ObservationIgnored private var stripsAsked = 0
    /// The place scrolled to is not saved yet.
    @ObservationIgnored private var scrolledPlaceIsUnsaved = false
    /// Where the book is read from, and 換源; nil for a file outside the library.
    @ObservationIgnored private(set) lazy var source = MacReaderSource(reader: self)
    /// The book's text for AI.
    @ObservationIgnored private(set) lazy var assistant = MacReaderAssistant(reader: self)
    /// 語音朗讀; nil for a file outside the library.
    @ObservationIgnored private(set) lazy var narrator = MacReaderNarrator(reader: self)
    /// The window's toolbar, which hides while the reader reads.
    @ObservationIgnored let toolbar = MacReaderToolbar()
    @ObservationIgnored private(set) var engine: BrowserLayoutPageEngine?
    /// The book as it was opened: its text for the search and its anchors.
    @ObservationIgnored private(set) var content: MacReaderContent?
    /// An online book's chapters, fetched as they are read. Nil for a book on this Mac.
    @ObservationIgnored private(set) var online: MacReaderOnlineChapters?
    /// The contents list was read again because several chapters failed: once per reading.
    @ObservationIgnored var hasCheckedContents = false
    /// Builds 頁首 and 頁尾 (`refreshBars`).
    @ObservationIgnored let barsController = ReaderPageBarsController()
    @ObservationIgnored let clock = ClockBatteryModel()
    /// A module's comments (段評) in the book's chapters.
    @ObservationIgnored private let commentDecorator = ReaderChapterCommentDecorator()
    /// This reading's time and pages for 閱讀統計.
    @ObservationIgnored var statistics: ReadingStatsSessionTracker?
    /// The jump to a search result, which waits for its chapter.
    @ObservationIgnored var searchJump: Task<Void, Never>?
    @ObservationIgnored private var opening: Task<Void, Never>?
    /// The page shown, or the first of the two.
    @ObservationIgnored private var pageIndex = 0
    /// How the reader wants the pages drawn and laid out.
    @ObservationIgnored private(set) var style: MacReaderStyle
    /// What the book is laid out for, or being laid out for: a layout for anything older gives way
    /// to it. Nil until the book starts opening.
    @ObservationIgnored private var laidOutFor: PageLayout?
    /// Counts the layouts started: one older than the last gives way to it.
    @ObservationIgnored private var layoutsStarted = 0
    @ObservationIgnored private var spreadsShown = 0
    /// The chapter a backward turn entered before all of it was laid out: once it is, the reader
    /// is on its last page, not its first.
    @ObservationIgnored private var landsOnChapterEnd: Int?
    /// The place is not laid out yet (a relayout, a chapter picked), so `pageIndex` is only an
    /// estimate (`show(_:)`).
    @ObservationIgnored private var placeIsPending = false
    /// Pages asked for and not turned yet: they are turned one at a time, each from a page known
    /// exactly (`makePendingTurns`).
    @ObservationIgnored private var pendingTurns = 0
    /// How many of the pages the window is to show the reader had seen when a turn forward had to
    /// wait (none, at a place just chosen or a book just opened), until all of them are laid out.
    /// When more came, that turn is spent on them.
    @ObservationIgnored private var pagesSeenByWaitingTurn: Int?
    @ObservationIgnored let bookID: String
    @ObservationIgnored private let opened: Opened
    @ObservationIgnored let record: MacReadingRecord?
    /// False when the book's saved place is there and cannot be read: this reading saves no place
    /// over it. A place kept from an earlier reading is still tried when it closes, and is
    /// written only if the file reads by then (`ReadingPlaceWriter`).
    @ObservationIgnored private var savesPlaces = true
    @ObservationIgnored let appearance: MacReaderAppearance
    @ObservationIgnored var subscriptions: Set<AnyCancellable> = []
    /// The window closed the book: nothing still running for it shows or saves a place.
    @ObservationIgnored private(set) var isClosed = false
    /// The engine from the moment the book starts opening, so a close while it opens stops it too
    /// (`engine` is set once the reader's own place can show).
    @ObservationIgnored private var laidOutBy: BrowserLayoutPageEngine?
    /// This reading wrote a place, so the shelf record has a new percentage to write.
    @ObservationIgnored private var savedAPlace = false
    /// Every reader open in a window, for the app to close as it quits.
    @ObservationIgnored private static let openSessions = NSHashTable<MacReaderSession>.weakObjects()

    /// What the window was opened on.
    private enum Opened {
        case shelf(ReadingBook)
        /// A file outside the library.
        case file(URL)
    }

    /// What a layout is made for.
    private struct PageLayout: Equatable {
        let arrangement: MacPageArrangement
        let settings: ReaderRenderSettings
        let documentStyle: ReaderDocumentStyleFingerprint
        let scrolls: Bool

        /// Whether the pages of `old` break elsewhere here: the book is laid out again.
        func movesPages(of old: PageLayout) -> Bool {
            arrangement.pageSize != old.arrangement.pageSize || arrangement.showsTwoPages != old.arrangement.showsTwoPages
                || documentStyle != old.documentStyle || settings.refreshIntent(comparedTo: old.settings) == .layout
        }
    }

    /// A book of the library.
    convenience init(book: ReadingBook, library: BookStore, appearance: MacReaderAppearance, pro: MacProStatus) {
        let key = book.id.uuidString
        let positions = JSONFileReadingPositionStore()
        let places = ReadingPlaceWriter(store: positions, bookID: key, offsetSpace: book.currentOffsetSpace)
        self.init(.shelf(book), bookID: key, appearance: appearance, pro: pro,
                  record: MacReadingRecord(library: library, bookID: book.id, positions: positions, places: places))
        title = book.title
    }

    /// An EPUB outside the library: no saved place, no marks.
    convenience init(fileURL: URL, appearance: MacReaderAppearance, pro: MacProStatus) {
        self.init(.file(fileURL), bookID: fileURL.lastPathComponent, appearance: appearance, pro: pro, record: nil)
    }

    private init(_ opened: Opened, bookID: String, appearance: MacReaderAppearance, pro: MacProStatus, record: MacReadingRecord?) {
        self.opened = opened
        self.bookID = bookID
        self.appearance = appearance
        self.pro = pro
        self.record = record
        style = appearance.style(for: record?.bookID)
        marks = record.map { MacReaderMarks(library: $0.library, bookID: $0.bookID) }
        Self.openSessions.add(self)
    }

    /// The library's record of the book: nil for a file outside it.
    var book: ReadingBook? { record?.book }

    /// Closes every open book, as the app quits. Their percentages are left for the app's one
    /// shelf write.
    static func closeOpenBooks() {
        for session in openSessions.allObjects { session.close(writesShelf: false) }
    }

    /// The book is about to be deleted: its reader closes, if a window reads it (one at most:
    /// `MacBookWindow`), and a place its position file refused is dropped, not written. Written,
    /// it would leave a position file for a book that is gone.
    static func closeBook(_ bookID: String) {
        ReadingPlaceWriter.Ledger.shared.forget(bookID)
        MacReaderNarrator.stopNarration(of: bookID)
        for session in openSessions.allObjects where session.bookID == bookID {
            session.narrator?.stop()
            session.close(writesShelf: false)
        }
    }

    /// The window is closing the book, or the app is quitting. Work still running for the book
    /// stops, so it cannot save over a place saved later (the same book opened again). A place
    /// the position file refused is tried once more, and the shelf record's percentage is written
    /// now (`writesShelf`): a page turn inside a chapter moves it too little for the shelf to
    /// write it on its own.
    func close(writesShelf: Bool = true) {
        guard !isClosed else { return }
        // A note still open is written before the book lets go of its record.
        openNote = nil
        saveScrolledPlace()
        tellSourcePlaceWasSaved(isPageTurn: false)
        tellSource(.endRead)
        source?.readerClosed()
        stopPlaying()
        isClosed = true
        strip?.retire()
        search.stop()
        searchJump?.cancel()
        pendingTurns = 0
        landsOnChapterEnd = nil
        opening?.cancel()
        subscriptions.removeAll()
        barsController.releaseContent()
        laidOutBy?.onChapterReady = nil
        // Read aloud, the book goes on being fetched and laid out.
        if narrator?.goOnWithoutWindow() != true { letGo() }
        Self.openSessions.remove(self)
        finishStatistics()
        guard let record else { return }
        appearance.close(record.bookID)
        if let written = record.places.finish() { noteSaved(written.progress, in: record) }
        // The percentage the shelf record already took: another window on the same book may have
        // given it a newer one than this reader shows.
        guard writesShelf, savedAPlace,
              let percentage = record.library.shelfRecord(id: record.bookID)?.currentPosition else { return }
        record.library.updatePosition(bookId: record.bookID, position: percentage, forceSave: true)
    }

    /// Stops all that still works for the book, once nothing reads it.
    func letGo() {
        narrator?.end()
        online?.close()
        laidOutBy?.cancelPendingWork(cause: .readerTeardown)
    }

    /// The window's page area settled at `size`: the book opens at it the first time, and is laid
    /// out again whenever it changes.
    func layOut(at size: CGSize) async {
        guard size.width > 0, size.height > 0 else { return }
        viewport = size
        await layOutIfNeeded()
    }

    /// 閱讀設定 or 整章翻譯 changed.
    func wear(_ newStyle: MacReaderStyle) async {
        guard newStyle != style else { return }
        style = newStyle
        await layOutIfNeeded()
    }

    /// Lays the book out for the window's size and the reader's style, when it is not already: the
    /// one way in for every change that moves the pages, which keeps the place. A change that
    /// comes while the last one is being laid out takes over from it.
    func layOutIfNeeded() async {
        guard viewport != .zero, failure == nil, fixedPages == nil else { return }
        if engine == nil {
            if opening == nil { opening = Task { await self.open() } }
            await opening?.value
        }
        guard !isClosed, let engine, let laidOutFor else { return }
        let wanted = wantedLayout
        // What scrolls is laid out again for every change, its colours too.
        if wanted.scrolls != laidOutFor.scrolls || (wanted.scrolls ? wanted != laidOutFor : wanted.movesPages(of: laidOutFor)) {
            await layOutAgain(engine, for: wanted)
            return
        }
        self.laidOutFor = wanted
        if wanted.settings != laidOutFor.settings {
            engine.updateRenderSettings(wanted.settings)
            // The pages keep their places: the engine redraws them and reports it
            // (`chapterBecameReady`).
            engine.applyThemeChange(textColor: wanted.settings.textColor, backgroundColor: wanted.settings.backgroundColor)
            // A formula drawn as a picture in the old text colour is laid out again to change.
            if engine.appearanceNeedsRelayout { await layOutAgain(engine, for: wanted) }
        }
        if !isClosed, spread != nil, !placeIsPending { show(position) }
    }

    /// The book as it is now is not the one laid out (替換規則, a chapter's comments): the pages are
    /// made again in place.
    func layOutAgain() async {
        guard !isClosed, let engine else { return }
        await layOutAgain(engine, for: wantedLayout)
    }

    /// A book without a writing mode of its own is set in 排版方向.
    var wantsVerticalText: Bool { book?.allowsVerticalWritingMode == true && style.input.writingMode.isVertical }

    /// The text is set in columns.
    var isVertical: Bool { laidOutFor?.settings.writingMode.isVertical ?? wantsVerticalText }

    private var wantedLayout: PageLayout {
        let (arrangement, settings) = pages(under: style)
        return PageLayout(arrangement: arrangement, settings: settings, documentStyle: style.documentStyle, scrolls: style.scrolls)
    }

    /// The settings a page of the book has under `style`, for 閱讀設定's preview.
    func pageSettings(under style: MacReaderStyle) -> ReaderRenderSettings { pages(under: style).settings }

    private func pages(under style: MacReaderStyle) -> (arrangement: MacPageArrangement, settings: ReaderRenderSettings) {
        let wantsColumns = book?.allowsVerticalWritingMode == true && style.input.writingMode.isVertical
        let writingMode = content?.modes?.direction.principalMode ?? (wantsColumns ? .verticalRTL : .horizontal)
        let arrangement = MacPageArrangement(viewport: viewport, style: style, isVertical: writingMode.isVertical)
        return (arrangement, style.renderSettings(in: arrangement, writingMode: writingMode, translation: shownTranslation,
                                                  bookID: record?.bookID, displayScale: NSScreen.main?.backingScaleFactor ?? 2))
    }

    /// Starts on a strip: the last one asked for is the one that is shown.
    func beginStrip() -> Int? {
        guard !isClosed else { return nil }
        stripsAsked += 1
        return stripsAsked
    }

    func isLatestStrip(_ request: Int) -> Bool { !isClosed && request == stripsAsked && style.scrolls }

    /// Shows `next` in place of the pages, or of the strip before it.
    func show(_ next: MacReaderStrip, at place: CoreTextReadingPosition) {
        strip?.retire()
        spread = nil
        placeIsPending = false
        landsOnChapterEnd = nil
        pendingTurns = 0
        strip = next
        position = place
        readsRightToLeft = next.arrangement.isVertical
        refreshBars()
    }

    /// The reader is at `place` now. While they are still scrolling it is not written to the book's
    /// file, only shown.
    func reached(_ place: CoreTextReadingPosition, by arrival: ReadingPositionArrival, isSaved: Bool) {
        guard !isClosed, let engine else { return }
        let entersChapter = place.spineIndex != position.spineIndex
        position = place
        engine.updateReadingPosition(place)
        recordStatistics(arrival)
        refreshBars()
        scrolledPlaceIsUnsaved = true
        translateShownChapter()
        if isSaved { saveScrolledPlace() }
        if entersChapter { online?.enter(place.spineIndex) }
    }

    func saveScrolledPlace() {
        guard scrolledPlaceIsUnsaved else { return }
        scrolledPlaceIsUnsaved = false
        save(.read)
    }

    private func layOutAgain(_ engine: BrowserLayoutPageEngine, for wanted: PageLayout) async {
        laidOutFor = wanted
        if wanted.scrolls {
            await scroll(engine, to: position)
            return
        }
        strip?.retire()
        strip = nil
        isAutoScrolling = false
        engine.usesViewportScrolling = false
        layoutsStarted += 1
        let layout = layoutsStarted
        engine.updateRenderSettings(wanted.settings)
        engine.applyThemeChange(textColor: wanted.settings.textColor, backgroundColor: wanted.settings.backgroundColor)
        readsRightToLeft = content?.modes?.direction.isRTL ?? wanted.settings.writingMode.isVertical
        // The pages move: until the place is found again, a turn waits.
        placeIsPending = true
        let waitsFor = landsOnChapterEnd
        await engine.invalidateLayout(newSize: wanted.arrangement.pageSize,
                                      ensuringSpine: waitsFor ?? position.spineIndex)
        guard !isClosed, layout == layoutsStarted else { return }
        if let waitsFor {
            // A relayout that gave way to this one may have dropped the chapter the reader waits
            // for the end of.
            placeIsPending = false
            if !engine.chapterIsLaidOut(waitsFor) { await engine.preloadChapter(at: waitsFor) }
            guard !isClosed else { return }
            chapterBecameReady(waitsFor)
        } else {
            show(position)
            makePendingTurns()
        }
    }

    /// The book is about to be laid out, or its window came to the front: the reading settings, and
    /// the 外觀 panel that changes them, are this book's.
    func wearBookSetup() {
        guard let content, let record, let book = record.book else { return }
        appearance.bringToFront(book, in: record.library, chapterTitles: chapterTitles,
                                isVertical: content.modes?.direction.principalMode.isVertical == true)
    }

    private func open() async {
        do {
            let content = try await loadContent()
            guard !isClosed else { return }
            self.content = content
            title = content.title
            contents = content.contents
            // Other chapters than were being read aloud (換源).
            if !chapterTitles.isEmpty, chapterTitles != content.chapterTitles { narrator?.stop() }
            chapterTitles = content.chapterTitles
            chapters = content.chapters
            // Read once the book's text is settled: opening it may have moved the place
            // (`MacReaderContentLoader`).
            var start = savedPlace()
            if !chapterTitles.indices.contains(start.spineIndex) { start = .chapterStart(max(0, chapterTitles.count - 1)) }
            #if DEBUG
            start = Self.checkStart ?? start
            #endif
            wearBookSetup()
            if let record, let book = record.book {
                style = appearance.style(for: record.bookID)
                commentDecorator.reset(work: WorkReviewQuery(title: book.title, authors: [book.author], contentKind: .text),
                                       chapterTitles: { [chapterTitles] in chapterTitles })
            }
            followTranslation()
            let layout = wantedLayout
            laidOutFor = layout
            readsRightToLeft = content.modes?.direction.isRTL ?? layout.settings.writingMode.isVertical
            let engine = makeEngine(for: content, settings: layout.settings)
            laidOutBy = engine
            engine.usesViewportScrolling = layout.scrolls
            await engine.start(renderSize: layout.arrangement.pageSize, bookId: bookID)
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "mac-close-while-opening") {
                // The window closes the book here: laid out, not yet shown.
                AppLogger.info("[MacCheck] closing while the book opens")
                close()
            }
            #endif
            guard !isClosed else { return }
            if let record, record.book?.isOnline == true { online = MacReaderOnlineChapters(record: record, engine: engine, session: self) }
            // An online chapter still to be fetched is not waited for: the reader sees it loading.
            if !layout.scrolls { await engine.preloadChapter(at: start.spineIndex) }
            guard !isClosed else { return }
            // Only now does the session answer the engine: a chapter reported ready while the
            // book was opening would otherwise show its first page before the reader's own place.
            self.engine = engine
            position = start
            followClock()
            followLibrary()
            if statistics == nil {
                tellSource(.startRead)
                source?.replaceMissingSource()
            }
            beginStatistics(at: start)
            if layout.scrolls { await scroll(engine, to: start) } else { show(start) }
            guard !isClosed else { return }
            online?.enter(start.spineIndex)
            narrator?.begin()
            translateShownChapter()
            if let record { openAsked(record.bookID) }
            #if DEBUG
            for _ in 0..<UserDefaults.standard.integer(forKey: "mac-turn-pages") { turn(by: 1) }
            for _ in 0..<UserDefaults.standard.integer(forKey: "mac-turn-back") { turn(by: -1) }
            #endif
        } catch let book as MacFixedLayoutBook {
            guard !isClosed else { return }
            title = book.publication.bookTitle
            fixedPages = book.publication
        } catch {
            // Closed while it opened: what stopped it is the close.
            guard !isClosed else { return }
            AppLogger.error("Mac reader could not open the book", error: error, context: ["book": bookID])
            failure = Self.message(for: error, book: book)
            // A book from another device whose source is not on this one: 自動換源 finds another.
            if let source, !source.switching.isSwitchingSource { source.replaceMissingSource() }
        }
    }

    /// Opens the book's file, or its chapters' list.
    private func loadContent() async throws -> MacReaderContent {
        switch opened {
        case .shelf(let book):
            guard let record else { throw MacReaderContentError.noChapters }
            let layout = wantedLayout
            return try await MacReaderContentLoader(
                book: record.book ?? book, library: record.library, dependencies: .live, positions: record.positions,
                pageSize: layout.arrangement.pageSize, settings: layout.settings
            ).load()
        case .file(let url):
            return try await MacReaderContentLoader.content(
                of: PublicationSession.open(sourceURL: url, cacheDirectory: Self.cacheDirectory(for: url)))
        }
    }

    /// What the reader is told of a book that did not open, as on iOS.
    private static func message(for error: any Error, book: ReadingBook?) -> String {
        if error is MacReaderContentError { return error.localizedDescription }
        let isText = book?.isOnline == false && book?.resolvedPipelineKind == .txt
        return (isText ? BookOpenFailure(textFileError: error, indexesChapters: book?.isMarkdown == false)
            : BookOpenFailure(error: error)).message
    }

    /// 重試 on a book that did not open.
    func openAgain() async {
        failure = nil
        opening = nil
        await layOutIfNeeded()
    }

    /// Opens the book again where the reader is: its chapters changed.
    func reopen() async {
        // A book that did not open has chapters to open with now (自動換源).
        if failure != nil, !isClosed { return await openAgain() }
        guard !isClosed, engine != nil else { return }
        laidOutBy?.onChapterReady = nil
        laidOutBy?.cancelPendingWork(cause: .readerTeardown)
        online?.close()
        online = nil
        subscriptions.removeAll()
        engine = nil
        opening = nil
        laidOutFor = nil
        landsOnChapterEnd = nil
        pendingTurns = 0
        spread = nil
        strip?.retire()
        strip = nil
        await layOutIfNeeded()
    }

    /// The place the book was left at: one its position file refused earlier in this run, else the
    /// file's. A saved place that cannot be read opens the book at its start and is not replaced by
    /// this reading (the file may be readable again, or by a newer build).
    private func savedPlace() -> CoreTextReadingPosition {
        guard let record else { return .chapterStart(0) }
        if let kept = record.places.keptPlace { return kept }
        do {
            return try record.positions.loadChecked(for: bookID) ?? shelfProgressPlace ?? .chapterStart(0)
        } catch {
            AppLogger.error("Saved reading place could not be read; this reading does not replace it",
                            error: error, context: ["book": bookID])
            savesPlaces = false
            return .chapterStart(0)
        }
    }

    /// The chapter the shelf's progress names, for an online book read on another device whose place
    /// has not come from it yet: opened at its start, the book would save that over the place on its
    /// way (`OnlineInitialChapterResolver.shelfProgressChapter`).
    private var shelfProgressPlace: CoreTextReadingPosition? {
        guard let book = record?.book, book.isOnline else { return nil }
        return OnlineInitialChapterResolver.shelfProgressChapter(
            currentPosition: book.currentPosition, totalChapterCount: book.onlineChapters?.count ?? 0
        ).map(CoreTextReadingPosition.chapterStart)
    }

    /// The engine that lays `content` out, with what the book has beside its text: a module's
    /// comments, its translation, and the marks an earlier engine saved in it.
    private func makeEngine(for content: MacReaderContent, settings: ReaderRenderSettings) -> BrowserLayoutPageEngine {
        let resource = BrowserChapterAdditions(base: content.resource, source: commentDecorator)
        let engine = BrowserLayoutPageEngine(resource: resource, settings: settings, mode: .browserAuto)
        resource.settings = { [weak engine] in engine?.renderSettings }
        content.bindSettings(engine)
        engine.writingModes = content.modes
        engine.onChapterReady = { [weak self] spine in self?.chapterBecameReady(spine) }
        engine.onLinkPlace = { [weak self] place in self?.jump(to: place) }
        guard let record else { return engine }
        let (library, id) = (record.library, record.bookID)
        engine.translationSource = AIChapterTranslationService.shared.source(for: id)
        // As each chapter is laid out, before any of its marks is drawn or gone to.
        if let legacy = content.legacy {
            engine.onBrowserChapterText = { [weak library, marks] spine, text in
                guard let library, library.holdsLegacyBookmarks(bookId: id, spine: spine) else { return }
                do {
                    guard let old = try legacy.legacyText(forChapter: spine, engineText: text),
                          library.moveLegacyBookmarks(bookId: id, spine: spine, legacy: old, engineText: text) else { return }
                    marks?.reload()
                } catch {
                    AppLogger.render("[LegacyText] legacy string not rebuilt", context: ["spine": spine, "error": "\(error)"])
                }
            }
        } else {
            engine.onBrowserChapterPictures = { [weak library, marks] spine, text, pictures in
                guard library?.movePictureOffsets(bookId: id, spine: spine, sourceText: text, pictures: pictures) == true else { return }
                marks?.reload()
            }
        }
        // A chapter's comments arrived from a module: the chapter is built again with them.
        commentDecorator.updates.sink { [weak self, weak engine] spine in
            Task { @MainActor in
                guard let self, let engine, !self.isClosed else { return }
                await engine.notifyChapterDataChanged(at: spine)
                await self.strip?.refresh()
            }
        }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: MacWindows.openingChanged)
            .filter { $0.userInfo?["book"] as? UUID == id }
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.openAsked(id) } }
            .store(in: &subscriptions)
        return engine
    }

    /// Opens the entry of 目錄 a page of the app asked for this book at, once the book is open.
    private func openAsked(_ book: UUID) {
        guard engine != nil, let target = MacWindows.shared.takeOpening(of: book) else { return }
        open(target.entry)
    }

    #if DEBUG
    /// `-mac-start-spine <n>`: the chapter a book opened with `-mac-open-book` starts at.
    private static var checkStart: CoreTextReadingPosition? {
        UserDefaults.standard.object(forKey: "mac-start-spine") == nil ? nil
            : .chapterStart(UserDefaults.standard.integer(forKey: "mac-start-spine"))
    }

    /// Whether the pages shown are the ones asked for, at this size and in this style, with their
    /// chapter laid out (`MacReaderChecks`).
    func isSettled(in size: CGSize) -> Bool {
        guard let engine, let laidOutFor else { return false }
        if let strip { return viewport == size && strip.entries.contains { $0.spine == position.spineIndex } }
        guard spread != nil else { return false }
        let style = appearance.style(for: record?.bookID)
        return viewport == size && self.style == style && wantedLayout.settings == laidOutFor.settings && !placeIsPending
            && landsOnChapterEnd == nil && pendingTurns == 0 && engine.chapterIsLaidOut(position.spineIndex)
    }

    /// `-mac-snapshot-page <path>`: every page or spread shown is also drawn into
    /// `<path>-<spine>-<offset>.png`, named after its first page.
    private func snapshotForCheck(_ shown: MacReaderSpread) {
        guard let path = UserDefaults.standard.string(forKey: "mac-snapshot-page"),
              case .page(_, let start) = shown.pages[0].content else { return }
        let view = MacReaderSurfaceView(frame: CGRect(origin: .zero, size: shown.arrangement.viewport))
        view.show(shown, marks: pageMarks)
        view.writeSnapshot(to: URL(fileURLWithPath: "\(path)-\(start.spineIndex)-\(start.charOffset).png"))
    }
    #endif

    /// Turns `delta` pages (spreads, with two side by side) toward the end of the book (negative:
    /// toward its start), one at a time and each from a page known exactly (`makePendingTurns`).
    func turn(by delta: Int) {
        guard engine != nil else { return }
        toolbar.pageTurned()
        if turnsShowingReturn > 0 { turnsShowingReturn -= 1 }
        if strip != nil { return turnScreen(by: delta) }
        pendingTurns += delta
        makePendingTurns()
    }

    /// Opens the page that holds `place`: a chapter's start, a mark, a search result, or a place
    /// the reader came from.
    func open(_ place: CoreTextReadingPosition) async {
        guard let engine, chapterTitles.indices.contains(place.spineIndex) else { return }
        landsOnChapterEnd = nil
        pendingTurns = 0
        pagesSeenByWaitingTurn = nil
        if let strip {
            reached(place, by: .chosen, isSaved: false)
            save(.chosen)
            online?.enter(place.spineIndex)
            await strip.open(place)
            // The chapter is written the other way: the window scrolls that way from here.
            if !isClosed, self.strip === strip, !strip.entries.contains(where: { $0.spine == place.spineIndex }) {
                await scroll(engine, to: place)
            }
            narrator?.pagesChanged()
            refreshBars()
            return
        }
        show(place, arrival: .chosen)
        online?.enter(place.spineIndex)
        await engine.preloadChapter(at: place.spineIndex)
        if !isClosed, placeIsPending { show(position) }
    }

    /// Whether `place` is on screen.
    func shows(_ place: CoreTextReadingPosition) -> Bool {
        if let strip { return strip.shows(place) }
        return spread?.pages.contains { $0.range?.contains(place) == true } == true
    }

    /// Goes to the sentence being read aloud, unless it is on screen.
    func showSpoken(_ place: CoreTextReadingPosition) async {
        guard !isClosed, let engine, !shows(place) else { return }
        if let strip {
            if let view = textView as? MacReaderStripView, view.scroll(to: place) { return }
            reached(place, by: .read, isSaved: true)
            await strip.open(place)
            if !isClosed, self.strip === strip, !strip.entries.contains(where: { $0.spine == place.spineIndex }) {
                await scroll(engine, to: place)
            }
            return
        }
        landsOnChapterEnd = nil
        pendingTurns = 0
        pagesSeenByWaitingTurn = nil
        if engine.pageIndex(for: place) == nil { await engine.preloadChapter(at: place.spineIndex) }
        guard !isClosed, strip == nil else { return }
        show(place, arrival: .read)
    }

    /// A chapter laid out (its first page, or all of it) moves the pages after it: the page
    /// shown is found again from the place.
    private func chapterBecameReady(_ spine: Int?) {
        guard !isClosed, strip == nil, let engine else { return }
        if let end = landsOnChapterEnd {
            guard let last = engine.lastPageIndex(ofChapter: end) else { return }
            guard engine.chapterIsLaidOut(end) else {
                // Its first pages alone are not its end: the loading page stays, at the index
                // the chapter's end has now.
                pageIndex = spreadStart(holding: last)
                return
            }
            landsOnChapterEnd = nil
            showPage(last, arrival: .read)
        } else {
            show(position)
        }
        makePendingTurns()
    }

    /// What came of a chapter that was being fetched is known (`MacReaderOnlineChapters`).
    func chapterOutcomeIsKnown() {
        if let strip {
            Task { await strip.refresh() }
            return
        }
        if let end = landsOnChapterEnd, let failure = online?.failure(of: end) {
            AppLogger.render("Turned back into a chapter that did not load", context: ["spine": end, "reason": failure])
            landsOnChapterEnd = nil
            position = .chapterStart(end)
        }
        if !placeIsPending { show(position) }
        makePendingTurns()
    }

    /// What one page's turn found.
    private enum Step {
        /// The page was turned (or, back into a chapter not laid out to its end, is being).
        case turned
        /// The page it starts from, or where it lands, is not known yet; it is made when it is.
        case waits
        /// The book ends (or begins) here.
        case bookEnds
    }

    /// Turns the pages asked for, one at a time, as far as the pages are known.
    private func makePendingTurns() {
        if let seen = pagesSeenByWaitingTurn, showsAllItsPages {
            pagesSeenByWaitingTurn = nil
            if laidOutPagesShown > seen, pendingTurns > 0 { pendingTurns -= 1 }
        }
        while !isClosed, pendingTurns != 0, !placeIsPending, landsOnChapterEnd == nil {
            let direction = pendingTurns > 0 ? 1 : -1
            switch step(direction) {
            case .turned:
                pendingTurns -= direction
                pagesSeenByWaitingTurn = nil
            case .waits:
                if direction > 0, pagesSeenByWaitingTurn == nil { pagesSeenByWaitingTurn = laidOutPagesShown }
                return
            case .bookEnds:
                pendingTurns = 0
                pagesSeenByWaitingTurn = nil
            }
        }
    }

    private var laidOutPagesShown: Int {
        spread?.pages.filter { if case .loading = $0.content { false } else { true } }.count ?? 0
    }

    /// Whether what the window shows is all there: neither a page still loading, nor a spread whose
    /// second page may still come.
    private var showsAllItsPages: Bool {
        guard let engine, let spread, laidOutPagesShown == spread.pages.count else { return false }
        return !showsTwoPages || spread.pages.count == 2
            || chapterIsKnown(engine.localPosition(for: pageIndex).spineIndex, in: engine)
    }

    private var showsTwoPages: Bool { laidOutFor?.arrangement.showsTwoPages == true }

    /// Whether chapter `spine` is laid out to its end, or is one that did not load: a page that says
    /// so stands for it, and a turn goes past it.
    private func chapterIsKnown(_ spine: Int, in engine: BrowserLayoutPageEngine) -> Bool {
        engine.chapterIsLaidOut(spine) || online?.failure(of: spine) != nil
    }

    /// The page the window shows when it shows `page`: itself, or the first page of its spread.
    private func spreadStart(holding page: Int) -> Int {
        guard showsTwoPages, let engine else { return page }
        return engine.spreadStart(containing: page)
    }

    /// The first page of what one turn shows, nil past the pages counted so far.
    private func turnTarget(_ direction: Int, in engine: BrowserLayoutPageEngine) -> Int? {
        if showsTwoPages {
            return direction > 0 ? engine.nextSpreadStart(after: pageIndex, pageCount: engine.totalPages)
                : engine.previousSpreadStart(before: pageIndex)
        }
        let target = pageIndex + direction
        return (0..<engine.totalPages).contains(target) ? target : nil
    }

    /// Turns once, forward (`direction` 1) or back (-1). A chapter not laid out stands as one
    /// page until it is, so a turn never crosses into or out of one on the strength of that page:
    /// a turn out of a chapter waits for the chapter's last page, and a turn back into one lands
    /// once its end is known.
    private func step(_ direction: Int) -> Step {
        guard let engine, engine.totalPages > 0 else { return .bookEnds }
        let current = engine.localPosition(for: pageIndex).spineIndex
        guard let target = turnTarget(direction, in: engine) else {
            // The last page counted is the book's end only once its chapter is laid out.
            return direction > 0 && !chapterIsKnown(current, in: engine) ? .waits : .bookEnds
        }
        let targetSpine = engine.localPosition(for: target).spineIndex
        if targetSpine != current {
            if direction > 0, !chapterIsKnown(current, in: engine) { return .waits }
            if direction < 0, !chapterIsKnown(targetSpine, in: engine) {
                // Its first pages may be published already; its last page is where this lands.
                landsOnChapterEnd = targetSpine
                pageIndex = target
                _ = engine.pageContent(at: target)  // starts the chapter's layout if nothing has
                display([.loading(chapterTitle: chapterTitle(at: .chapterStart(targetSpine)), position: nil)], from: target)
                online?.enter(targetSpine)
                return .turned
            }
        }
        showPage(target, arrival: .read)
        return .turned
    }

    /// Shows the page holding `place`, or waits for it to be laid out. `arrival` says the reader
    /// came here (a chapter picked); nil is the page found again for the same place.
    private func show(_ place: CoreTextReadingPosition, arrival: ReadingPositionArrival? = nil) {
        guard let engine, engine.totalPages > 0 else { return }
        guard let page = engine.pageIndex(for: place) else {
            // The chapter is not laid out as far as the place yet (its first page is published
            // first): the page shown stays until the one holding the place is reported ready,
            // rather than standing in with the chapter's start.
            pageIndex = min(max(engine.estimatedGlobalPage(for: place) ?? pageIndex, 0), engine.totalPages - 1)
            placeIsPending = true
            position = place
            if arrival != nil || spread == nil { pagesSeenByWaitingTurn = 0 }
            // A chapter of an online book may be a while coming: it shows as loading.
            if spread == nil || (arrival != nil && online != nil) {
                display([.loading(chapterTitle: chapterTitle(at: place), position: place)], from: pageIndex)
            }
            if let arrival { save(arrival) }
            if arrival == .chosen { narrator?.readerLeft() }
            return
        }
        showPage(page, keeping: place, arrival: arrival)
    }

    /// Shows global page `index`, with the page facing it when there are two side by side. `place`
    /// is kept as the reading position while the page shown is the one that holds it; a turn takes
    /// the start of the first page shown. `arrival` saves the place.
    private func showPage(_ index: Int, keeping place: CoreTextReadingPosition? = nil,
                          arrival: ReadingPositionArrival? = nil) {
        guard let engine else { return }
        let first = spreadStart(holding: index)
        pageIndex = first
        placeIsPending = false
        // The facing page first: the engine takes the last page asked for as the one being read.
        let facing = showsTwoPages
            ? engine.spreadPartner(of: first, pageCount: engine.totalPages).map(engine.pageContent(at:)) : nil
        let shown = engine.pageContent(at: first)
        let start: CoreTextReadingPosition? = switch shown {
        case .page(_, let position), .message(_, _, let position): position
        case .loading(_, let position): position
        }
        position = place ?? start ?? engine.readingPosition(forPage: first) ?? position
        engine.updateReadingPosition(position)
        display([shown] + (facing.map { [$0] } ?? []), from: first)
        if let arrival {
            save(arrival)
            recordStatistics(arrival)
            narrator?.pagesChanged()
        }
        translateShownChapter()
        online?.enter(position.spineIndex)
        layOutNeighbours(of: first)
    }

    /// Puts `contents`, the pages from global page `first` on, in the window, in the colours and
    /// the places they were laid out for.
    private func display(_ contents: [BrowserPageContent], from first: Int) {
        guard let engine, let laidOutFor else { return }
        spreadsShown += 1
        let shown = MacReaderSpread(
            revision: spreadsShown, arrangement: laidOutFor.arrangement, readsRightToLeft: readsRightToLeft,
            pages: contents.enumerated().map { offset, content in
                guard case .page(_, let start) = content else {
                    return MacReaderSpread.Page(content: content, text: "", index: first + offset, range: nil)
                }
                return MacReaderSpread.Page(content: content, text: engine.spokenText(forPage: first + offset),
                                            index: first + offset, range: .page(startingAt: start, in: engine),
                                            links: engine.interactionRegions(forGlobalPage: first + offset),
                                            media: engine.mediaAttachments(inChapter: start.spineIndex))
            },
            colors: MacReaderSpread.Colors(of: contents, in: style), chapter: chapterText(of: contents, in: engine)
        )
        spread = shown
        refreshBars()
        // What was selected on the pages before is not on these.
        if let selection, shown.textAreas.rects(of: selection).isEmpty { self.selection = nil }
        #if DEBUG
        snapshotForCheck(shown)
        #endif
    }

    /// The text the pages' offsets count in; nil while none of it is laid out.
    private func chapterText(of contents: [BrowserPageContent], in engine: BrowserLayoutPageEngine) -> MacReaderChapterText? {
        guard case .page(_, let start) = contents.first, let text = engine.chapterText(forSpine: start.spineIndex) else { return nil }
        return MacReaderChapterText(spineIndex: start.spineIndex, text: text as NSString,
                                    paragraphs: engine.chapterParagraphRanges(forSpine: start.spineIndex))
    }

    /// Writes the place to the book's position file, now (a small file, once a page), and its
    /// percentage to the shelf record, which saves on its own schedule and when the app quits. The
    /// library window, open beside the book's, shows the new percentage. A place the file refuses is
    /// kept, with its percentage, to be written later (`ReadingPlaceWriter`): when the book closes,
    /// opens again or the app quits. The shelf keeps the percentage of the last place written.
    private func save(_ arrival: ReadingPositionArrival) {
        guard !isClosed, let record, savesPlaces, let engine else { return }
        let progress = engine.totalProgress(forSpine: position.spineIndex, charOffset: position.charOffset)
        guard record.places.write(position, arrival: arrival, progress: progress) else { return }
        noteSaved(progress, in: record)
        tellSourcePlaceWasSaved(isPageTurn: arrival == .read)
    }

    /// The page a book drawn as fixed pages was left at: each page is a chapter of its own.
    var fixedPageStart: Int { savedPlace().spineIndex }

    /// The picture reader shows page `page` of the book. Its place is kept where a text book's is,
    /// for the iPhone's reader looks for it there.
    func saveFixedPage(_ page: Int, progress: Double) {
        guard !isClosed, fixedPages != nil, let record, savesPlaces,
              record.places.write(.chapterStart(page), arrival: .read, progress: progress) else { return }
        noteSaved(progress, in: record)
    }

    /// The shelf record takes the percentage of a place the position file took.
    private func noteSaved(_ progress: Double, in record: MacReadingRecord) {
        savedAPlace = true
        record.library.updatePosition(bookId: record.bookID, position: progress)
    }

    /// The chapters either side of the page, laid out before a turn reaches them: the next one
    /// as iOS does, and the previous one from a chapter's first page, so turning back lands on
    /// its last page at once.
    private func layOutNeighbours(of index: Int) {
        guard let engine else { return }
        engine.warmUpNext(currentGlobalPage: index)
        let (spine, local) = engine.localPosition(for: index)
        guard local == 0, spine > 0, engine.choice(for: spine - 1) == nil else { return }
        Task { await engine.preloadChapter(at: spine - 1) }
    }

    /// A cache folder for each version of a picked file. The default one is named after the file
    /// alone: two books called book.epub, or a file replaced where it was, would share a chapter
    /// list.
    private static func cacheDirectory(for url: URL) throws -> URL {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let identity = [url.standardizedFileURL.path, String(values.fileSize ?? 0),
                        String(values.contentModificationDate?.timeIntervalSince1970 ?? 0)].joined(separator: "|")
        let name = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Mac reader", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
    }
}
