import AppKit
import CryptoKit
import Observation
import YueduCoreText

/// Where a library book's place is kept: its position file (`JSONFileReadingPositionStore`, as
/// iOS keeps it, written through this reading's `ReadingPlaceWriter`) and the shelf's percentage
/// on its record.
struct MacReadingRecord {
    let library: BookStore
    let bookID: UUID
    let places: ReadingPlaceWriter
    /// False when the book's saved place is there and cannot be read: this reading saves no place
    /// over it. A place kept from an earlier reading is still tried when it closes, and is
    /// written only if the file reads by then (`ReadingPlaceWriter`).
    var savesPlaces = true
}

/// One EPUB open in a Mac reader window: the browser engine laying it out, and the place the
/// reader is at.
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
    /// The book's spine chapters by title, for the table of contents.
    private(set) var chapterTitles: [String] = []
    /// The page or pages shown.
    private(set) var spread: MacReaderSpread?
    /// Whether the book reads right to left (vertical writing): its next page is to the left.
    private(set) var readsRightToLeft = false
    private(set) var position = CoreTextReadingPosition.chapterStart(0)
    private(set) var failure: String?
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
    /// The reader asked to write a note, which needs Pro: what that takes is over the window.
    var asksForPro = false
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

    /// The window's toolbar, which hides while the reader reads.
    @ObservationIgnored let toolbar = MacReaderToolbar()
    @ObservationIgnored private(set) var engine: BrowserLayoutPageEngine?
    /// The chapters' text for the search, read from the book and not from its layout.
    @ObservationIgnored private(set) var chapterTexts: EPUBChapterTextSource?
    /// The jump to a search result, which waits for its chapter.
    @ObservationIgnored var searchJump: Task<Void, Never>?
    @ObservationIgnored private var opening: Task<Void, Never>?
    /// The page shown, or the first of the two.
    @ObservationIgnored private var pageIndex = 0
    /// How the reader wants the pages drawn and laid out.
    @ObservationIgnored private var style: MacReaderStyle
    /// What the book is laid out for, or being laid out for: a layout for anything older gives way
    /// to it. Nil until the book starts opening.
    @ObservationIgnored private var laidOutFor: PageLayout?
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
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let record: MacReadingRecord?
    /// The window closed the book: nothing still running for it shows or saves a place.
    @ObservationIgnored private(set) var isClosed = false
    /// The engine from the moment the book starts opening, so a close while it opens stops it too
    /// (`engine` is set once the reader's own place can show).
    @ObservationIgnored private var laidOutBy: BrowserLayoutPageEngine?
    /// This reading wrote a place, so the shelf record has a new percentage to write.
    @ObservationIgnored private var savedAPlace = false
    /// Every reader open in a window, for the app to close as it quits.
    @ObservationIgnored private static let openSessions = NSHashTable<MacReaderSession>.weakObjects()

    /// What decides where the pages break: a change to any of it lays the book out again.
    private struct PageLayout: Equatable {
        var arrangement: MacPageArrangement
        var fontSize: CGFloat
    }

    init(fileURL: URL, bookID: String, style: MacReaderStyle, pro: MacProStatus, from start: CoreTextReadingPosition = .chapterStart(0),
         record: MacReadingRecord? = nil) {
        self.fileURL = fileURL
        self.bookID = bookID
        self.style = style
        self.pro = pro
        self.record = record
        marks = record.map { MacReaderMarks(library: $0.library, bookID: $0.bookID) }
        position = start
        Self.openSessions.add(self)
    }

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
        for session in openSessions.allObjects where session.bookID == bookID { session.close(writesShelf: false) }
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
        isClosed = true
        search.stop()
        searchJump?.cancel()
        pendingTurns = 0
        landsOnChapterEnd = nil
        opening?.cancel()
        laidOutBy?.onChapterReady = nil
        laidOutBy?.cancelPendingWork(cause: .readerTeardown)
        Self.openSessions.remove(self)
        guard let record else { return }
        if let written = record.places.finish() { noteSaved(written.progress, in: record) }
        // The percentage the shelf record already took: another window on the same book may have
        // given it a newer one than this reader shows.
        guard writesShelf, savedAPlace,
              let percentage = record.library.shelfRecord(id: record.bookID)?.currentPosition else { return }
        record.library.updatePosition(bookId: record.bookID, position: percentage, forceSave: true)
    }

    /// The window's page area settled at `size`: the book opens at it the first time, and is laid
    /// out again whenever it changes.
    func layOut(at size: CGSize) async {
        guard size.width > 0, size.height > 0 else { return }
        viewport = size
        await layOutIfNeeded()
    }

    /// 閱讀背景, 字體大小 or 雙頁 changed.
    func wear(_ newStyle: MacReaderStyle) async {
        guard newStyle != style else { return }
        let recolours = newStyle.theme != style.theme
        style = newStyle
        if recolours, let engine { recolour(engine) }
        await layOutIfNeeded()
        // A formula drawn as a picture in the old text colour is laid out again to change.
        if recolours, !isClosed, let engine, engine.appearanceNeedsRelayout { await layOutAgain(engine) }
    }

    /// Gives the pages the 閱讀背景's colours. They keep their places: the engine redraws them and
    /// reports it (`chapterBecameReady`).
    private func recolour(_ engine: BrowserLayoutPageEngine) {
        engine.updateRenderSettings(renderSettings(writingMode: engine.renderSettings.writingMode))
        engine.applyThemeChange(textColor: style.theme.builtInTextColor, backgroundColor: style.theme.builtInBackgroundColor)
    }

    /// Lays the book out for the window's size and the reader's style, when it is not already: the
    /// one way in for every change that moves the pages, which keeps the place. A change that
    /// comes while the last one is being laid out takes over from it.
    private func layOutIfNeeded() async {
        guard viewport != .zero else { return }
        if engine == nil {
            if opening == nil {
                let start = position
                opening = Task { await self.open(from: start) }
            }
            await opening?.value
        }
        guard !isClosed, let engine, wantedLayout != laidOutFor else { return }
        await layOutAgain(engine)
    }

    private var wantedLayout: PageLayout {
        PageLayout(arrangement: MacPageArrangement(viewport: viewport, allowsTwoPages: style.allowsTwoPages),
                   fontSize: style.fontSize)
    }

    private func layOutAgain(_ engine: BrowserLayoutPageEngine) async {
        let wanted = wantedLayout
        laidOutFor = wanted
        engine.updateRenderSettings(renderSettings(writingMode: engine.renderSettings.writingMode))
        // The pages move: until the place is found again, a turn waits.
        placeIsPending = true
        let waitsFor = landsOnChapterEnd
        await engine.invalidateLayout(newSize: wanted.arrangement.pageSize,
                                      ensuringSpine: waitsFor ?? position.spineIndex)
        guard !isClosed, wanted == laidOutFor else { return }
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

    private func open(from start: CoreTextReadingPosition) async {
        do {
            let session = try await PublicationSession.open(sourceURL: fileURL,
                                                             cacheDirectory: Self.cacheDirectory(for: fileURL))
            let resource = EPUBBrowserLayoutResourceAdapter(session: session)
            let modes = await BookWritingModes.resolve(session: session, resource: resource)
            guard !isClosed else { return }
            let layout = wantedLayout
            laidOutFor = layout
            let theme = style.theme
            let engine = BrowserLayoutPageEngine(resource: resource,
                                                 settings: renderSettings(writingMode: modes.direction.principalMode),
                                                 mode: .browserAuto)
            laidOutBy = engine
            engine.writingModes = modes
            engine.onChapterReady = { [weak self] spine in self?.chapterBecameReady(spine) }
            chapterTexts = EPUBChapterTextSource(session: session)
            title = session.bookTitle
            readsRightToLeft = modes.direction.isRTL
            chapterTitles = (0..<resource.chapterCount).map { resource.chapterTitle(at: $0) }
            await engine.start(renderSize: layout.arrangement.pageSize, bookId: bookID)
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "mac-close-while-opening") {
                // The window closes the book here: laid out, not yet shown.
                AppLogger.info("[MacCheck] closing while the book opens")
                close()
            }
            #endif
            guard !isClosed else { return }
            #if DEBUG
            let start = Self.checkStart ?? start
            #endif
            await engine.preloadChapter(at: start.spineIndex)
            guard !isClosed else { return }
            // Only now does the session answer the engine: a chapter reported ready while the
            // book was opening would otherwise show its first page before the reader's own place.
            self.engine = engine
            // The background changed while the book opened. A new size or text is laid out by the
            // change itself, which waits for the book to open (`layOutIfNeeded`).
            if style.theme != theme { recolour(engine) }
            show(start)
            #if DEBUG
            for _ in 0..<UserDefaults.standard.integer(forKey: "mac-turn-pages") { turn(by: 1) }
            for _ in 0..<UserDefaults.standard.integer(forKey: "mac-turn-back") { turn(by: -1) }
            #endif
        } catch {
            // Closed while it opened: what stopped it is the close.
            guard !isClosed else { return }
            AppLogger.error("Mac reader could not open the book", error: error, context: ["file": fileURL.lastPathComponent])
            failure = error.localizedDescription
        }
    }

    #if DEBUG
    /// `-mac-start-spine <n>`: the chapter a book opened with `-mac-open-book` starts at.
    private static var checkStart: CoreTextReadingPosition? {
        UserDefaults.standard.object(forKey: "mac-start-spine") == nil ? nil
            : .chapterStart(UserDefaults.standard.integer(forKey: "mac-start-spine"))
    }

    /// Whether the pages shown are the ones asked for, at this size and in this style, with their
    /// chapter laid out (`MacReaderChecks`).
    func isSettled(in size: CGSize, style: MacReaderStyle) -> Bool {
        guard let engine, spread != nil else { return false }
        return viewport == size && self.style == style && wantedLayout == laidOutFor && !placeIsPending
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
        show(place, arrival: .chosen)
        await engine.preloadChapter(at: place.spineIndex)
        if !isClosed, placeIsPending { show(position) }
    }

    /// A chapter laid out (its first page, or all of it) moves the pages after it: the page
    /// shown is found again from the place.
    private func chapterBecameReady(_ spine: Int?) {
        guard !isClosed, let engine else { return }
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
            || engine.chapterIsLaidOut(engine.localPosition(for: pageIndex).spineIndex)
    }

    private var showsTwoPages: Bool { laidOutFor?.arrangement.showsTwoPages == true }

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
            return direction > 0 && !engine.chapterIsLaidOut(current) ? .waits : .bookEnds
        }
        let targetSpine = engine.localPosition(for: target).spineIndex
        if targetSpine != current {
            if direction > 0, !engine.chapterIsLaidOut(current) { return .waits }
            if direction < 0, !engine.chapterIsLaidOut(targetSpine) {
                // Its first pages may be published already; its last page is where this lands.
                landsOnChapterEnd = targetSpine
                pageIndex = target
                _ = engine.pageContent(at: target)  // starts the chapter's layout if nothing has
                display([.loading(chapterTitle: chapterTitles[targetSpine], position: nil)], from: target)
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
            if spread == nil {
                display([.loading(chapterTitle: chapterTitles[place.spineIndex], position: place)], from: pageIndex)
            }
            if let arrival { save(arrival) }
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
        if let arrival { save(arrival) }
        layOutNeighbours(of: first)
    }

    /// Puts `contents`, the pages from global page `first` on, in the window, in the colours and
    /// the places they were laid out for.
    private func display(_ contents: [BrowserPageContent], from first: Int) {
        guard let engine, let laidOutFor else { return }
        spreadsShown += 1
        let colors = MacReaderSpread.Colors(of: contents, in: style.theme)
        let shown = MacReaderSpread(
            revision: spreadsShown, arrangement: laidOutFor.arrangement, readsRightToLeft: readsRightToLeft,
            pages: contents.enumerated().map { offset, content in
                guard case .page(_, let start) = content else {
                    return MacReaderSpread.Page(content: content, text: "", footer: nil, range: nil)
                }
                return MacReaderSpread.Page(content: content, text: engine.spokenText(forPage: first + offset),
                                            footer: footer(forPageAt: start, in: engine, colors: colors),
                                            range: .page(startingAt: start, in: engine))
            },
            colors: colors, chapter: chapterText(of: contents, in: engine)
        )
        spread = shown
        // What was selected on the pages before is not on these.
        if let selection, !shown.shows(selection) { self.selection = nil }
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

    /// What is under the page that starts at `start`: its number in the chapter and the place in
    /// the book. Nothing until the chapter is laid out to its end and its pages are counted.
    private func footer(forPageAt start: CoreTextReadingPosition, in engine: BrowserLayoutPageEngine,
                        colors: MacReaderSpread.Colors) -> ReaderBarRenderModel? {
        guard engine.chapterIsLaidOut(start.spineIndex),
              let pagination = engine.chapterPagination(forSpine: start.spineIndex, charOffset: start.charOffset)
        else { return nil }
        return ReaderBarModelResolver.model(
            for: .footer, layout: .macReader,
            content: ReaderOverlayContentSnapshot(
                bookTitle: title, chapterTitle: chapterTitles[start.spineIndex],
                chapterPage: pagination.localPageIndex + 1, chapterPageCount: pagination.displayPageCount,
                pageScope: .chapterBody,
                totalProgress: engine.totalProgress(forSpine: start.spineIndex, charOffset: start.charOffset),
                now: Date(), batteryLevel: nil, isCharging: false, readingDuration: 0, estimatedRemainingTime: nil
            ),
            readerTextColor: colors.text,
            horizontalPadding: MacPageArrangement.pageMargins.left,
            userInterfaceStyle: colors.isDark ? .dark : .light,
            bodyFontPostScriptName: nil
        )
    }

    /// Writes the place to the book's position file, now (a small file, once a page), and its
    /// percentage to the shelf record, which saves on its own schedule and when the app quits. The
    /// library window, open beside the book's, shows the new percentage. A place the file refuses is
    /// kept, with its percentage, to be written later (`ReadingPlaceWriter`): when the book closes,
    /// opens again or the app quits. The shelf keeps the percentage of the last place written.
    private func save(_ arrival: ReadingPositionArrival) {
        guard !isClosed, let record, record.savesPlaces, let engine else { return }
        let progress = engine.totalProgress(forSpine: position.spineIndex, charOffset: position.charOffset)
        guard record.places.write(position, arrival: arrival, progress: progress) else { return }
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

    private func renderSettings(writingMode: ReaderWritingMode) -> ReaderRenderSettings {
        let margins = MacPageArrangement.pageMargins
        var settings = ReaderRenderSettings(
            theme: style.theme.epubJSName, textColor: style.theme.builtInTextColor,
            backgroundColor: style.theme.builtInBackgroundColor,
            fontSize: style.fontSize, lineHeightMultiple: 1.5, lineSpacing: 0, paragraphSpacing: 8,
            letterSpacing: 0, marginH: margins.left, marginV: margins.top, footerHeight: 0,
            contentInsets: margins, writingMode: writingMode
        )
        settings.readerStyleAppearance = style.theme == .night ? .dark : .light
        settings.displayScale = NSScreen.main?.backingScaleFactor ?? 2
        return settings
    }
}
