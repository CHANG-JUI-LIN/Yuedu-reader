import AppKit
import Combine
import YueduCoreText

// MARK: - 目錄

extension MacReaderSession {
    /// The entry of 目錄 `place` is in, which can start inside a chapter.
    func contentsEntry(at place: CoreTextReadingPosition) -> BookChapter? {
        ReaderTOCSelection.currentChapter(in: contents, currentSpineIndex: place.spineIndex, currentCharOffset: place.charOffset,
                                          anchorOffset: { self.place(of: $0)?.charOffset })
    }

    /// The title 頁首頁尾, a new mark and a page still loading give `place`, in the reader's 繁簡轉換.
    func chapterTitle(at place: CoreTextReadingPosition) -> String {
        let title = contentsEntry(at: place)?.title
            ?? (chapterTitles.indices.contains(place.spineIndex) ? chapterTitles[place.spineIndex] : self.title)
        return title.converted(to: style.input.textConversion)
    }

    /// Where `entry` starts. One inside a chapter is known once the chapter is laid out; nil until
    /// then.
    private func place(of entry: BookChapter) -> CoreTextReadingPosition? {
        guard let fragment = entry.fragment, !fragment.isEmpty else { return .chapterStart(entry.index) }
        guard let engine else { return nil }
        if let cfi = EPUBCFIResolver.parse(fragment), let publication = content?.publication {
            let resolver = EPUBCFIResolver(spineReferences: publication.opfSpineReferences,
                                           manifestItemsByID: publication.opfManifestItemsByID)
            let spine = resolver.resolveSpineIndex(cfi, chapters: publication.chapters) ?? entry.index
            guard let anchors = engine.chapterAnchorOffsets(forSpine: spine), let text = engine.chapterText(forSpine: spine) else { return nil }
            let offset = resolver.resolveCharOffset(cfi, anchorOffsets: anchors, contentLength: (text as NSString).length)
            return CoreTextReadingPosition(spineIndex: spine, charOffset: offset)
        }
        return engine.charOffset(forSpine: entry.index, fragment: fragment)
            .map { CoreTextReadingPosition(spineIndex: entry.index, charOffset: $0) }
    }

    /// Goes to an entry of 目錄. One inside a chapter waits for the chapter to be laid out, and goes
    /// to its start when the book has no such place.
    func open(_ entry: BookChapter) {
        if let place = place(of: entry) {
            jump(to: place)
            return
        }
        Task {
            guard let engine else { return }
            await engine.preloadChapter(at: entry.index)
            guard !isClosed else { return }
            jump(to: place(of: entry) ?? .chapterStart(entry.index))
        }
    }

    /// Reads aloud from an entry of 目錄.
    func readAloud(from entry: BookChapter) {
        guard let narrator else { return }
        if let place = place(of: entry) { return narrator.read(place) }
        Task {
            guard let engine else { return }
            await engine.preloadChapter(at: entry.index)
            if !isClosed { narrator.read(place(of: entry) ?? .chapterStart(entry.index)) }
        }
    }

    /// 下一章 (`offset` 1) or 上一章 (-1): the chapters as they are laid out, as on iOS.
    func openChapter(by offset: Int) {
        let target = position.spineIndex + offset
        guard chapterTitles.indices.contains(target) else { return }
        Task { await open(.chapterStart(target)) }
    }

    func hasChapter(by offset: Int) -> Bool { chapterTitles.indices.contains(position.spineIndex + offset) }

    /// The book's chapters are not the ones laid out (更新目錄, 換源): it is opened again where the
    /// reader is.
    func contentsChanged() async {
        await reopen()
    }

    /// Follows what the library does to the open book's chapters.
    func followLibrary() {
        guard let record, online != nil else { return }
        // A refresh elsewhere moved chapters to other places in the list. The library has moved the
        // saved place with them; the reader's own refresh opens the book again itself.
        record.library.chapterRenumberings.sink { [weak self] renumbering in
            Task { @MainActor in
                guard let self, renumbering.bookId == self.record?.bookID, self.online?.isRefreshingContents == false else { return }
                await self.contentsChanged()
            }
        }.store(in: &subscriptions)
        // 移除下載, 清除快取.
        NotificationCenter.default.publisher(for: .onlineChapterCacheDidClear).sink { [weak self] notification in
            let book = notification.userInfo?["bookId"] as? UUID
            Task { @MainActor in
                if let self, book == self.record?.bookID { self.online?.cacheWasCleared() }
            }
        }.store(in: &subscriptions)
    }

    /// A chapter of an online book arrived, or did not. A turn waiting for it goes on, and the page
    /// that stood for it is made again.
    func chapterOutcomeChanged() {
        guard !isClosed else { return }
        chapterOutcomeIsKnown()
    }

    /// Why the chapter on the page did not load; nil while it is loading, or shown.
    var chapterFailure: String? { online?.failure(of: position.spineIndex) }
}

// MARK: - 頁首頁尾

extension MacReaderSession {
    /// Follows the clock and the battery, which 頁首頁尾 may show.
    func followClock() {
        clock.didUpdate.sink { [weak self] snapshot in
            Task { @MainActor in
                self?.barsController.clock = snapshot
                self?.refreshBars()
            }
        }.store(in: &subscriptions)
        barsController.clock = clock.snapshot
        // A battery picture of the reader's own arrived.
        barsController.onNeedsRedraw = { [weak self] in self?.refreshBars() }
    }

    /// Makes 頁首 and 頁尾 of the pages shown again.
    func refreshBars() {
        guard let engine, let bars = strip?.arrangement.bars ?? spread?.arrangement.bars else {
            pageBars = []
            return
        }
        let colors = shownColors
        barsController.update(
            environment: ReaderPageBarsEnvironment(
                layout: bars.layout, headerEnabled: bars.showsHeader, footerEnabled: bars.showsFooter,
                readerTextColor: colors.text,
                headerHorizontalPadding: bars.headerHorizontalPadding, footerHorizontalPadding: bars.footerHorizontalPadding,
                headerTopOffset: bars.headerOffset, footerBottomOffset: bars.footerOffset,
                bookTitle: title, now: barsController.clock.now, batteryLevel: barsController.clock.batteryLevel,
                isCharging: barsController.clock.isCharging,
                readingDuration: statistics?.currentMetrics(at: barsController.clock.now).elapsed ?? 0,
                userInterfaceStyle: colors.isDark ? .dark : .light,
                displayScale: engine.renderSettings.displayScale,
                bodyFontPostScriptName: style.input.fontPostScriptName
            ),
            svgAssetStore: Self.barPictures,
            pageContent: { [weak self] page in
                guard let self else { return nil }
                return self.strip == nil ? self.barContent(ofPage: page) : self.stripBarContent
            }
        )
        if strip != nil {
            pageBars = [barsController.bars(forGlobalPage: 0)]
            return
        }
        pageBars = (spread?.pages ?? []).map { page in
            // A page of its own while its chapter is laid out has no number yet.
            guard case .page = page.content else { return nil }
            return barsController.bars(forGlobalPage: page.index)
        }
    }

    private func barContent(ofPage page: Int) -> ReaderPageBarsPageContent? {
        guard let engine, (0..<engine.totalPages).contains(page), let place = engine.readingPosition(forPage: page),
              engine.chapterIsLaidOut(place.spineIndex),
              let pagination = engine.chapterPagination(forSpine: place.spineIndex, charOffset: place.charOffset) else { return nil }
        let pace = statistics?.currentPaceMetrics(at: barsController.clock.now) ?? (elapsed: 0, contentUnitsRead: 0)
        let metrics = engine.contentMetrics(forSpine: place.spineIndex, charOffset: place.charOffset, currentChapterCharacterCount: nil)
        return ReaderPageBarsPageContent(
            chapterTitle: chapterTitle(at: place),
            chapterPage: pagination.localPageIndex + 1, chapterPageCount: pagination.displayPageCount,
            totalProgress: engine.totalProgress(forSpine: place.spineIndex, charOffset: place.charOffset),
            estimatedRemainingTime: ReaderRemainingTimeEstimator.estimate(
                elapsed: pace.elapsed, contentUnitsRead: pace.contentUnitsRead, remainingContentUnits: metrics?.remainingUnitCount)
        )
    }

    /// The battery pictures the reader imported, for every open book.
    private static let barPictures: ReaderOverlaySVGAssetStore? = {
        do {
            return try .live()
        } catch {
            // 頁首頁尾 still draws, with the system's battery.
            AppLogger.error("頁首頁尾 pictures could not be opened", error: error)
            return nil
        }
    }()
}

// MARK: - 閱讀統計

extension MacReaderSession {
    /// This reading starts at `place`.
    func beginStatistics(at place: CoreTextReadingPosition) {
        guard record != nil, statistics == nil else { return }
        statistics = ReadingStatsSessionTracker(bookId: bookID, bookTitle: title, startPosition: trackingPosition(at: place))
    }

    /// The reader came to the page shown: what was turned past was read, and what was jumped over
    /// was not.
    func recordStatistics(_ arrival: ReadingPositionArrival) {
        switch arrival {
        case .read: statistics?.updateVisiblePosition(trackingPosition(at: position))
        case .chosen, .resting: statistics?.relocate(to: trackingPosition(at: position))
        }
    }

    func finishStatistics() {
        guard let finished = statistics?.finish() else { return }
        statistics = nil
        ReadingStatsStore.shared.recordSession(finished)
    }

    private func trackingPosition(at place: CoreTextReadingPosition) -> ReadingStatsTrackingPosition {
        .spine(place.spineIndex, characterOffset: max(0, place.charOffset),
               globalContentUnitOffset: engine?.contentMetrics(forSpine: place.spineIndex, charOffset: place.charOffset,
                                                               currentChapterCharacterCount: nil)?.currentUnitOffset)
    }
}
