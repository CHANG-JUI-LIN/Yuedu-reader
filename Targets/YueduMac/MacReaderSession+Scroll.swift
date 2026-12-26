import AppKit
import YueduCoreText

/// 自動捲動's speed: the iPhone's 自動閱讀 setting, how long a screen of text lasts.
enum MacReaderAutoScroll {
    static let key = "yd_auto_read_seconds_per_page"
    static let range: ClosedRange<Double> = 1...120
    static let usual: Double = 10

    static var secondsPerScreen: Double {
        let stored = UserDefaults.standard.double(forKey: key)
        return stored > 0 ? min(max(stored, range.lowerBound), range.upperBound) : usual
    }
}

// MARK: - 捲動

extension MacReaderSession {
    /// Lays the book out to scroll, with `place` at the reading line. What was shown stays until the
    /// reader's own chapter is there.
    func scroll(_ engine: BrowserLayoutPageEngine, to place: CoreTextReadingPosition) async {
        guard let request = beginStrip() else { return }
        // Chapters of one book can be written either way: the window scrolls the way this one is.
        let own = content?.modes
        let writingMode: ReaderWritingMode = if let own {
            await own.scrollWritingMode(forSpine: place.spineIndex)
        } else {
            wantsVerticalText ? .verticalRTL : .horizontal
        }
        guard isLatestStrip(request) else { return }
        let arrangement = MacStripArrangement(viewport: viewport, style: style, isVertical: writingMode.isVertical)
        let settings = style.scrollSettings(in: arrangement, writingMode: writingMode, translation: shownTranslation,
                                            bookID: record?.bookID, displayScale: NSScreen.main?.backingScaleFactor ?? 2)
        engine.usesViewportScrolling = !writingMode.isVertical
        engine.updateRenderSettings(settings)
        engine.applyThemeChange(textColor: settings.textColor, backgroundColor: settings.backgroundColor)
        // Its own preparations are then of the size the strip asks for.
        await engine.start(renderSize: viewport, bookId: bookID)
        let next = MacReaderStrip(engine: engine, modes: own, arrangement: arrangement, settings: settings)
        // A page of its own is asked for as soon as the reader's chapter says it needs one.
        next.onWaiting = { [weak self] spine in
            guard let self, spine == self.position.spineIndex else { return }
            self.online?.enter(spine)
        }
        await next.open(place)
        guard isLatestStrip(request), !next.entries.isEmpty else { return next.retire() }
        show(next, at: place)
    }

    /// The reader scrolled: far enough for a new place, or to a stop, which is when it is saved.
    func scrolled(stopped: Bool) {
        guard let strip, let place = strip.place else { return }
        if place != position { reached(place, by: .read, isSaved: stopped) }
        else if stopped { saveScrolledPlace() }
        // On its way to the sentence being spoken, the text is not there yet.
        if !strip.isAnimating { narrator?.pagesChanged() }
    }

    /// A screen on (1) or back (-1). At the end of what scrolls together, the next chapter: one
    /// written the other way.
    func turnScreen(by step: Int) {
        guard let strip, let view = textView as? MacReaderStripView, !view.turn(by: step) else { return }
        let target = (step > 0 ? strip.entries.last?.spine : strip.entries.first?.spine).map { $0 + step }
        guard let target, strip.endsAt(target) else { return }
        Task { await open(.chapterStart(target)) }
    }

    func toggleAutoScroll() { (textView as? MacReaderStripView)?.toggleAutoScroll() }

    /// What is marked in the chapters that scroll.
    var stripMarks: MacReaderStripMarks {
        MacReaderStripMarks(selection: selection, searchHit: searchHit, annotations: marks?.annotations ?? [],
                            spoken: narrator?.spoken, spokenStyle: spokenStyle)
    }

    /// How the sentence being spoken is washed (朗讀高亮); nil with nothing to wash.
    var spokenStyle: ReaderPlaybackHighlightStyle? {
        narrator?.spoken == nil ? nil : .resolve(isSearchHit: false, settings: .current)
    }

    /// The colours around the text: the book's own when its chapter has one.
    var shownColors: MacReaderSpread.Colors {
        if let strip { return MacReaderSpread.Colors(bookColor: strip.bookColor, in: style) }
        return spread?.colors ?? MacReaderSpread.Colors(style)
    }

    /// What 頁首 and 頁尾 say of the place scrolled to: the chapter's page is counted in windows.
    var stripBarContent: ReaderPageBarsPageContent? {
        guard let engine, let strip, let page = strip.chapterPage else { return nil }
        let pace = statistics?.currentPaceMetrics(at: barsController.clock.now) ?? (elapsed: 0, contentUnitsRead: 0)
        let metrics = engine.contentMetrics(forSpine: position.spineIndex, charOffset: position.charOffset, currentChapterCharacterCount: nil)
        return ReaderPageBarsPageContent(
            chapterTitle: chapterTitle(at: position), chapterPage: page.number, chapterPageCount: page.count,
            totalProgress: engine.totalProgress(forSpine: position.spineIndex, charOffset: position.charOffset),
            estimatedRemainingTime: ReaderRemainingTimeEstimator.estimate(
                elapsed: pace.elapsed, contentUnitsRead: pace.contentUnitsRead, remainingContentUnits: metrics?.remainingUnitCount)
        )
    }
}

// MARK: - Links

extension MacReaderSession {
    /// Follows a link of the book: to its place, to the web, or, for a note, beside the link.
    func follow(_ link: LinkInteractionRegion, from anchor: CGRect) {
        if openComments(link.href) { return }
        engine?.activateLink(link) { [weak self] note in
            self?.footnote = MacReaderFootnote(text: note, anchor: anchor)
        }
    }
}

/// A note of the book, shown beside the link to it.
struct MacReaderFootnote: Identifiable {
    let id = UUID()
    let text: String
    let anchor: CGRect
}
