import YueduCoreText
import YueduCoreTextTypography
import SwiftUI
import UIKit

extension ReaderView {

    // MARK: - Loading & Page Building
    var activeReaderStyleAppearance: ReaderStyleAppearance {
        readerTheme == .night ? .dark : .light
    }

    var activeReaderDisplayMode: ReaderDisplayMode {
        effectiveScrollMode ? .scroll : .paged
    }

    var activeReaderRenderSettings: ReaderRenderSettings {
        readerRenderSettings(for: activeReaderDisplayMode)
    }

    var readerDocumentStyleFingerprint: ReaderDocumentStyleFingerprint {
        let anyCommentCardTemplateWorn = ReaderCommentCardKind.allCases.contains {
            settings.wornCommentCardTemplate(for: $0) != nil
        }
        return ReaderDocumentStyleFingerprint(
            commentBubbleFollowsSourceSVG: settings.commentBubbleFollowsSourceSVG,
            commentBubblePresetMode: settings.commentBubblePresetMode,
            commentBubbleCustomStyles: settings.commentBubbleCustomStyles,
            commentBubbleSelectedCustomStyleID: settings.commentBubbleSelectedCustomStyleID,
            commentBubbleScale: settings.commentBubbleScale,
            commentBubbleMaxCount: settings.commentBubbleMaxCount,
            commentCardChoices: settings.commentCardChoices,
            commentCardCustomStyles: settings.commentCardCustomStyles,
            commentCardTextColorHex: anyCommentCardTemplateWorn ? readerTheme.uiTextColor.rgbHex : nil,
            commentCardAccentHex: anyCommentCardTemplateWorn ? readerTheme.commentCardAccent.rgbHex : nil,
            readerTextUnderlineDecorationEnabled: settings.readerTextUnderlineDecorationEnabled,
            readerTextUnderlineDecorationColorHex: settings.readerTextUnderlineDecorationColorHex,
            readerTextUnderlineStyle: settings.readerTextUnderlineStyle,
            readerTextUnderlineThickness: settings.readerTextUnderlineThickness,
            readerTextUnderlineOffset: settings.readerTextUnderlineOffset
        )
    }

    /// 整章翻譯's translations for this book, handed to the renderer before any chapter of
    /// it is built, so both engines lay out the same translated documents.
    func attachTranslationSource() {
        attachCommentDecorator()
        guard epubRenderer.translationSource == nil else { return }
        epubRenderer.translationSource = AIChapterTranslationService.shared.source(for: bookId)
    }

    /// A module's comments for this book, handed to the renderer with the translations, before
    /// any chapter is built. The book is named as 讀者評論 names a work: its title and author.
    func attachCommentDecorator() {
        guard epubRenderer.decorationSource == nil, let book = book ?? snapshotBook, !book.title.isEmpty else { return }
        let online = book.onlineChapters.flatMap { $0.isEmpty ? nil : $0.map(\.title) }
        commentDecorator.reset(
            work: WorkReviewQuery(title: book.title, authors: [book.author], contentKind: .text),
            chapterTitles: { online ?? spineChapters.map(\.title) })
        epubRenderer.decorationSource = commentDecorator
    }

    /// Before the first layout: the book's 排版基準 for the rows left on 自動, and the
    /// book's own reading setup (只套用到這本書) when it has one.
    func installReadingSetupForBook() {
        guard let baseline = bookReadingBaseline else { return }
        let bookStore = store
        let id = bookId
        // The baseline first, unwritten: the override's sync below wears both at once.
        settings.readingBaseline = baseline
        settings.setBookReadingOverride(
            bookStore.readerSettings.readingOverride(for: id), bookID: id
        ) { bookStore.readerSettings.setReadingOverride($0, for: id) }
    }

    /// The book's 排版基準: the one its first open worked out, kept with the book so every
    /// later open sets it the same way, turned to the way it is being read now.
    var bookReadingBaseline: ReadingBaseline? {
        guard let book else { return nil }
        let isVertical = bookDirection.principalMode.isVertical
        if let kept = store.readerSettings.readingBaseline(for: bookId) {
            return kept.oriented(vertical: isVertical)
        }
        let resolved = resolvedReadingBaseline(of: book, isVertical: isVertical)
        store.readerSettings.setReadingBaseline(resolved, for: bookId)
        return resolved
    }

    private func resolvedReadingBaseline(of book: ReadingBook, isVertical: Bool) -> ReadingBaseline {
        // Text that shows the book's language without reading a chapter: its title and
        // its chapters' titles. What its chapters already decided this session wins.
        let titles = book.onlineChapters?.prefix(40).map(\.title) ?? spineChapters.prefix(40).map(\.title)
        let sample = ([book.title, book.author] + titles).joined(separator: "\n")
        let decided = book.aozora != nil
            ? CJKTypographyStyle.japanese
            : CJKTypographyStyleResolver.shared.decidedStyle(book: bookId, conversion: settings.textConversion)
        return ReadingBaseline.resolve(sample: sample, decided: decided, isVertical: isVertical)
    }

    func readerRenderSettings(for mode: ReaderDisplayMode) -> ReaderRenderSettings {
        let input = ReaderRenderSettingsSnapshotInput(
            theme: readerTheme.epubJSName,
            textColor: readerTheme.uiTextColor,
            backgroundColor: readerTheme.uiBackgroundColor,
            fontSize: readerConfig.fontSize,
            lineHeightMultiple: max(1.0, readerConfig.lineHeightMultiple),
            lineSpacing: readerConfig.lineSpacing,
            paragraphSpacing: readerConfig.paragraphSpacing,
            letterSpacing: readerConfig.letterSpacing,
            marginH: pageMarginH(for: mode),
            // The mode the engines lay a chapter out in when nothing more specific decides it: a publisher
            // EPUB's paged chapters each have their own (`BookWritingModes`); scroll mode lays out its
            // segment's.
            writingMode: mode == .scroll ? scrollWritingMode : bookDirection.principalMode,
            // The observed property, not the resolver's snapshot read: `body` compares these
            // settings in `onChanged`, and only an observed read redraws on a font change.
            fontPostScriptName: UserReaderFontResolver.postScriptName(settings.selectedReaderFontPostScript),
            isBold: readerConfig.readerFontBold,
            bodyFontWeight: readerConfig.readerFontWeight,
            chapterTitleStyle: readerConfig.chapterTitleStyle,
            readerBackgroundImageURL: activeReaderBackgroundImageURL,
            regexHighlightConfiguration: settings.regexHighlightConfiguration,
            readerStyleAppearance: activeReaderStyleAppearance,
            readerStyleAssetRevision: settings.readerStyleAssetRevision,
            dialogueBubbleStyle: settings.dialogueBubbleStyle,
            displayScale: readerDisplayScale,
            textConversion: settings.textConversion,
            translation: effectiveReaderTranslation,
            bookID: bookId,
            bottomJustify: settings.readerBottomJustify,
            usesBookSpacing: settings.readerUsesBookSpacing,
            firstLineIndentEm: settings.readerFirstLineIndent,
            bodyTextAlignment: settings.readerTextAlignment
        )

        let sideMargins = pageSideMargins(for: mode)
        let surface: ReaderRenderSurface
        switch mode {
        case .paged:
            // The bars are structural: whatever height they occupy is taken out of
            // the text area, in both modes, from one calculation. This replaced the
            // hand-tuned 內容保留 sliders — a bar's height is known, so reserving the
            // right amount is arithmetic rather than a number the reader had to guess.
            let pagedInsets = readerBarContentInsets
            surface = .paged(
                contentInsets: UIEdgeInsets(
                    top: pagedInsets.top,
                    left: sideMargins.left,
                    bottom: pagedInsets.bottom,
                    right: sideMargins.right
                ),
                marginV: systemVerticalPadding,
                footerHeight: footerOverlayHeight
            )
        case .scroll:
            let scrollInsets = readerBarContentInsets
            surface = .scroll(
                contentInsets: UIEdgeInsets(
                    top: scrollInsets.top,
                    left: sideMargins.left,
                    bottom: scrollInsets.bottom,
                    right: sideMargins.right
                ),
                marginV: readerConfig.pageMarginV,
                footerHeight: ReaderLayoutMetrics.footerHeight
            )
        }

        return ReaderRenderSettingsSnapshotBuilder.make(input: input, surface: surface)
    }

    func applyPublicationSession(
        _ session: PublicationSession,
        book: ReadingBook,
        settings: ReaderRenderSettings
    ) {
        let document = BookDocumentFactory.makeEPUBDocument(book: book, session: session)
        applyDocument(document)

        // The shelf decided the opening animation by the same rules (`inspectDirectionIsRTL`), so this
        // only confirms it for the closing one.
        if let direction = epubRenderer.bookDirection {
            readerNavigator?.updateOpeningDirection(ReaderBookOpeningDirection.resolve(isRTL: direction.isRTL))
        }

        // Start any authored background soundtrack for the chapter we're opening on.
        activePublicationSession = session
        Task { await backgroundAudioCoordinator.update(session: session, chapterIndex: currentChapterIndex) }

        // Prefer EPUB toc.ncx / nav.xhtml entries. Only fall back to spine when TOC is missing.
        if !session.tocEntries.isEmpty {
            chapters = ReaderTOCChapterMapper.chapters(from: session.tocEntries, session: session)
        } else {
            // Fallback: spine-only
            chapters = session.chapters.map { chapter in
                BookChapter(
                    index: chapter.index,
                    title: chapter.title,
                    content: "",
                    href: chapter.href,
                    level: 0
                )
            }
        }
        if chapters.isEmpty {
            chapters = [BookChapter(index: 0, title: session.bookTitle, content: "")]
        }
        allPages = [
            PageContent(
                chapterIndex: 0,
                chapterTitle: session.bookTitle,
                content: "",
                pageInChapter: 0
            )
        ]

        attachTranslationSource()
        bindBrowserChapterPictures()
        epubRenderer.load(
            publicationSession: session,
            bookIdentifier: book.remoteEPUBRenderIdentifier ?? session.sourceURL.standardizedFileURL.path,
            renderSize: session.layoutMode == .prePaginated ? readerViewportSize : currentReaderRenderSize,
            settings: settings,
            continuousScrolling: effectiveScrollMode
        )
        updateFixedLayoutOrientationPreference()

        currentPage = 0
        isLoadingPipeline = false
        isRestoringPosition = false
    }

    func loadLocalEPUB(_ book: ReadingBook) {
        Task {
            do {
                let session = try await EPUBBookService.shared.openSession(for: book, using: store, remoteLibrary: dependencies.remoteLibrary)
                // Which way the book reads, before anything is laid out for it: the settings below,
                // the picture migration and the page view are all made in its direction.
                if book.opensWithDeclaredEPUBFlow {
                    await self.epubRenderer.resolveWritingModes(for: session)
                }
                await self.moveSavedPositionForPictures(book: book, session: session)
                await MainActor.run {
                    guard self.book?.id == book.id else { return }
                    let settings = self.readerRenderSettings(for: self.activeReaderDisplayMode)
                    self.applyPublicationSession(session, book: book, settings: settings)
                }
            } catch is CancellationError {
                // A remote book's preparation ends this way when its reader closes
                // (`RemoteLibraryService.release`). Nothing failed, so there is nothing to show.
                await MainActor.run {
                    AppLogger.render("EPUB open cancelled")
                    self.applyDocument(nil)
                    self.isLoadingPipeline = false
                    self.isRestoringPosition = false
                }
            } catch {
                await MainActor.run {
                    AppLogger.render("Readium parsing failed: \(error)")
                    self.applyDocument(nil)
                    self.isLoadingPipeline = false
                    self.isRestoringPosition = false
                    guard self.book?.id == book.id else { return }
                    self.bookOpenFailure = BookOpenFailure(error: error)
                    // 「無法開啟書籍」 has its own buttons; a toolbar raised while the book was
                    // still opening would cover them with placeholder progress.
                    self.setReaderChromeVisible(false)
                }
            }
        }
    }

    /// A position saved before YueduCoreText 0.11 counted no picture characters. Moves it to
    /// its chapter's offsets before anything restores it, then reads it again, as the TXT index
    /// migration does. Once per book: every save stamps the file as 0.11's.
    func moveSavedPositionForPictures(book: ReadingBook, session: PublicationSession) async {
        let settings = readerRenderSettings(for: activeReaderDisplayMode)
        let size = sourceCountingSize
        let renderer = epubRenderer
        let identifier = book.remoteEPUBRenderIdentifier ?? session.sourceURL.standardizedFileURL.path
        let moved = await PictureOffsetMigration.migrateSavedPosition(
            bookId: book.id.uuidString, positions: dependencies.readingPositionStore
        ) { spine in
            await renderer.savedPositionPictures(publicationSession: session, bookIdentifier: identifier,
                                                 renderSize: size, settings: settings, spine: spine)
        }
        guard moved, self.book?.id == book.id else { return }
        refreshInitialRestoreState()
    }

    /// Moves a chapter's bookmarks saved before pictures took up source text the moment its
    /// browser layout exists, before any of them is drawn or jumped to.
    ///
    /// Captures the store, not `self`: the renderer keeps this closure for the life of the
    /// reader, and `@EnvironmentObject` is resolved per body.
    func bindBrowserChapterPictures() {
        let store = store
        let bookId = bookId
        let renderer = epubRenderer
        renderer.onBrowserChapterText = nil
        renderer.onBrowserChapterPictures = { [weak store, weak renderer] spine, sourceText, pictures in
            guard let store, let renderer,
                  store.movePictureOffsets(bookId: bookId, spine: spine, sourceText: sourceText, pictures: pictures)
            else { return }
            // What `syncCoreTextTextAnnotations` hands both engines.
            let annotations = (store.readingBook(id: bookId)?.bookmarks ?? []).indexingReadText(of: bookId)
                .compactMap(\.coreTextTextAnnotation)
            renderer.engine?.setTextAnnotations(annotations)
            renderer.scrollEngine?.textAnnotations = annotations
        }
    }

    /// Moves a chapter's bookmarks the legacy engine saved the moment the browser engine lays it
    /// out, before any of them is drawn or jumped to: `jumpToBookmark` reads the moved one after
    /// its preload. The chapter's legacy string is rebuilt only for a chapter holding such a
    /// bookmark. The legacy engine's offsets of an online book always counted every picture: its
    /// bookmarks take no picture move (`bindBrowserChapterPictures`), which is the EPUB's.
    ///
    /// What the renderer runs as each chapter is laid out (`EPUBPageRenderer`'s `movesLegacyText`).
    /// Captures the store, not `self`, as `bindBrowserChapterPictures` does.
    func legacyChapterTextMover() -> (_ spine: Int, _ sourceText: String) -> Void {
        let store = store
        let bookId = bookId
        let renderer = epubRenderer
        return { [weak store, weak renderer] spine, sourceText in
            guard let store, let renderer, store.holdsLegacyBookmarks(bookId: bookId, spine: spine),
                  let legacy = renderer.legacyText(forSpine: spine, engineText: sourceText),
                  store.moveLegacyBookmarks(bookId: bookId, spine: spine, legacy: legacy, engineText: sourceText)
            else { return }
            // What `syncCoreTextTextAnnotations` hands both engines.
            let annotations = (store.readingBook(id: bookId)?.bookmarks ?? []).indexingReadText(of: bookId)
                .compactMap(\.coreTextTextAnnotation)
            renderer.engine?.setTextAnnotations(annotations)
            renderer.scrollEngine?.textAnnotations = annotations
        }
    }

    /// Opens an online book. A reading place the legacy engine saved moves to the browser
    /// engine's offsets first (`LegacyPosition`), once its chapter's fetch has an outcome,
    /// before the engine that restores it exists; every other open goes straight on.
    func openOnline(_ book: ReadingBook) {
        guard let saved = legacySavedPosition(of: book) else {
            loadOnlineCoreText(book)
            return
        }
        // `isLoadingPipeline` stays set meanwhile: a chapter turning ready with no engine asks
        // for `rebuildPages`, and only the flag keeps that from opening the book a second time.
        Task { @MainActor in
            await self.moveSavedOnlinePosition(book: book, needsText: saved.needsText, spine: saved.spine)
            guard self.book?.id == book.id else {
                self.isLoadingPipeline = false
                self.isRestoringPosition = false
                return
            }
            self.loadOnlineCoreText(book)
        }
    }

    /// The reading place the legacy engine saved for `book`, while it has still to move to the
    /// browser engine's offsets (`LegacyPosition`): whether its chapter's text is needed for
    /// that, and its chapter. Nil when there is none to move.
    func legacySavedPosition(of book: ReadingBook) -> (needsText: Bool, spine: Int)? {
        let positions = dependencies.readingPositionStore
        let key = book.id.uuidString
        guard book.currentOffsetSpace != nil, positions.offsetSpace(for: key) == nil,
              let saved = positions.loadSync(for: key),
              LegacyPosition.needsText(saved) != nil || saved.translationOffset != nil else { return nil }
        return (LegacyPosition.needsText(saved) != nil, saved.spineIndex)
    }

    /// A Markdown book's saved place the legacy engine saved, moved before the reader restores it,
    /// as `moveSavedOnlinePosition` moves an online book's; the sections are in hand.
    func moveSavedMarkdownPosition(book: ReadingBook, builder: MarkdownAttributedStringBuilder) async {
        guard legacySavedPosition(of: book) != nil else { return }
        let settings = readerRenderSettings(for: activeReaderDisplayMode)
        let size = sourceCountingSize
        let renderer = epubRenderer
        let moved = await LegacyPosition.convertSavedPosition(
            bookId: book.id.uuidString, positions: dependencies.readingPositionStore
        ) { spine in
            await renderer.legacyMarkdownChapter(builder: builder, bookIdentifier: book.id.uuidString,
                                                 renderSize: size, settings: settings, spine: spine)?.legacy
        }
        guard moved, self.book?.id == book.id else { return }
        refreshInitialRestoreState()
    }

    /// A TXT book's place the legacy engine saved, moved before the final engine restores it, once
    /// the chapter index it counts in is settled (`TXTReaderIndexMigrationService.complete`),
    /// which reads it afterwards (`refreshInitialRestoreState`). A place kept apart, another
    /// device's index's, is read as none (`ReadingPositionStore.loadChecked`) and stays.
    func moveSavedTXTPosition(book: ReadingBook, chapters: TXTBookChapters) async {
        guard legacySavedPosition(of: book) != nil else { return }
        let settings = readerRenderSettings(for: activeReaderDisplayMode)
        let size = sourceCountingSize
        let renderer = epubRenderer
        _ = await LegacyPosition.convertSavedPosition(
            bookId: book.id.uuidString, positions: dependencies.readingPositionStore
        ) { spine in
            await renderer.legacyTXTChapter(chapters: chapters, bookIdentifier: book.id.uuidString,
                                            renderSize: size, settings: settings, spine: spine)?.legacy
        }
    }

    /// The legacy engine's saved place, moved (`openOnline`), then read again.
    func moveSavedOnlinePosition(book: ReadingBook, needsText: Bool, spine: Int) async {
        if needsText {
            let outcome = await readerViewModel.chapterOutcome(book: book, chapterIndex: spine, store: store)
            guard self.book?.id == book.id else { return }
            if outcome != .ready {
                // Opened as it is: it lands a little past its place once, and the places read
                // from there are the engine's. Moved at the next open the chapter is in hand.
                AppLogger.render("LegacyPosition chapter not in hand; the place opens as saved",
                                 context: ["bookId": book.id.uuidString, "spine": spine,
                                           "state": outcome.map { "\($0)" } ?? "none"])
            }
        }
        guard let bundle = BookContentProviderFactory.makeOnlineReaderBundle(book: book, store: store) else { return }
        let settings = readerRenderSettings(for: activeReaderDisplayMode)
        let size = sourceCountingSize
        let renderer = epubRenderer
        let moved = await LegacyPosition.convertSavedPosition(
            bookId: book.id.uuidString, positions: dependencies.readingPositionStore
        ) { spine in
            await renderer.legacyOnlineChapter(
                contentProvider: bundle.provider, chapterSourceHrefs: bundle.chapterSourceHrefs,
                bookIdentifier: bundle.bookIdentifier, renderSize: size, settings: settings, spine: spine)?.legacy
        }
        guard moved, self.book?.id == book.id else { return }
        refreshInitialRestoreState()
    }

    /// The legacy engine's bookmarks of chapter `spine` moved by an engine of its own: for a
    /// jump in scroll mode, which lays out no pages for `legacyChapterTextMover` to move them
    /// before the jump reads its target.
    func moveLegacyBookmarksApart(spine: Int) async {
        guard let book, let chapter = await legacyChapterApart(of: book, spine: spine),
              store.moveLegacyBookmarks(bookId: book.id, spine: spine, legacy: chapter.legacy,
                                        engineText: chapter.engineText)
        else { return }
        syncCoreTextTextAnnotations()
    }

    /// Chapter `spine` of `book` laid out by an engine of its own, with the legacy string over
    /// it (`EPUBPageRenderer.legacyOnlineChapter`, `legacyMarkdownChapter`, `legacyTXTChapter`).
    private func legacyChapterApart(of book: ReadingBook, spine: Int) async -> (legacy: LegacyText, engineText: String)? {
        let settings = readerRenderSettings(for: activeReaderDisplayMode)
        if book.isMarkdown {
            guard let builder = epubRenderer.loadedMarkdownBuilder else { return nil }
            return await epubRenderer.legacyMarkdownChapter(builder: builder, bookIdentifier: book.id.uuidString,
                                                            renderSize: sourceCountingSize, settings: settings,
                                                            spine: spine)
        }
        if !book.isOnline {
            guard let chapters = epubRenderer.loadedTXTChapters else { return nil }
            return await epubRenderer.legacyTXTChapter(chapters: chapters, bookIdentifier: book.id.uuidString,
                                                       renderSize: sourceCountingSize, settings: settings, spine: spine)
        }
        guard let bundle = BookContentProviderFactory.makeOnlineReaderBundle(book: book, store: store) else { return nil }
        return await epubRenderer.legacyOnlineChapter(
            contentProvider: bundle.provider, chapterSourceHrefs: bundle.chapterSourceHrefs,
            bookIdentifier: bundle.bookIdentifier, renderSize: sourceCountingSize, settings: settings, spine: spine)
    }

    /// The size an engine of its own lays a chapter out in to count its source text. The box
    /// tree a position counts in does not depend on the page's size, but the chapter's admission
    /// needs some size. Guards a book opened before the reader's viewport is measured
    /// (`readerViewportSize` still zero); delete once opening waits for it.
    var sourceCountingSize: CGSize {
        let measured = currentReaderRenderSize
        return measured.width > 0 && measured.height > 0 ? measured : CGSize(width: 390, height: 844)
    }

    func loadOnlineCoreText(_ book: ReadingBook) {
        #if DEBUG
        AppLogger.render("onlinePipeline route", context: [
            "engine": "BrowserLayoutPageEngine",
            "bookId": book.id.uuidString,
            "chapters": book.onlineChapters?.count ?? -1
        ])
        #endif
        guard let bundle = BookContentProviderFactory.makeOnlineReaderBundle(
            book: book,
            store: store
        ) else {
            #if DEBUG
            AppLogger.render("onlinePipeline route: makeOnlineReaderBundle returned nil")
            #endif
            applyDocument(nil)
            isLoadingPipeline = false
            isRestoringPosition = false
            return
        }

        let settings = readerRenderSettings(for: activeReaderDisplayMode)
        let refs = book.onlineChapters ?? []
        chapters = ReaderTOCChapterMapper.chapters(from: refs)
        if chapters.isEmpty {
            chapters = [BookChapter(index: 0, title: book.title, content: "")]
        }
        allPages = []

        // Per-source content-image decryptor (Legado `ruleContent.imageDecode`):
        // only sources declaring the rule pay anything; the closure runs the
        // source's JS over downloaded image bytes.
        let bookSource = book.bookSourceId.flatMap { sourceId in
            BookSourceStore.shared.source(id: sourceId)
        }
        var imageDecode: (@Sendable (Data, String) async -> Data?)? = nil
        if let source = bookSource,
           !source.ruleContent.imageDecode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let ruleJs = source.ruleContent.imageDecode
            imageDecode = { data, src in
                await SourceImageDecoder.decode(data, src: src, ruleJs: ruleJs, source: source)
            }
        }
        // In-chapter illustrations belong to the source's own CDN, which gates on the source's
        // headers exactly like its cover art does — same header map the cover and comic-page
        // loaders build, so an online book has one answer for "how do I fetch this source's
        // images". Without it 幻梦轻小说's 插图 chapters came back 403 and rendered blank.
        let imageHeaders = bookSource.map { source in
            BookCoverLoader.headers(
                sourceBaseURL: source.bookSourceUrl,
                sourceHeaders: source.parsedHeaders
            )
        } ?? [:]

        attachTranslationSource()
        epubRenderer.loadWithProvider(
            contentProvider: bundle.provider,
            chapterSourceHrefs: bundle.chapterSourceHrefs,
            bookIdentifier: bundle.bookIdentifier,
            renderSize: currentReaderRenderSize,
            settings: settings,
            continuousScrolling: effectiveScrollMode,
            imageDecode: imageDecode,
            imageHeaders: imageHeaders,
            // Illustrations offline download already fetched. Keyed by book id, not by the
            // provider's bookIdentifier, because that is what the downloader writes under.
            imageCacheDirectory: OfflineStorageRoots.live.textImagesDirectory(bookId: book.id),
            movesLegacyText: legacyChapterTextMover()
        )

        currentPage = 0
        isLoadingPipeline = false
        isRestoringPosition = false

        // Lazy loading: auto-fetch the initial chapter (saved position or chapter 0).
        let initialChapter = OnlineInitialChapterResolver.preferredInitialChapter(
            chapterCount: refs.count,
            savedPositionSnapshot: 0,
            restoreTargetChapter: savedCoreTextRestoreTarget?.chapterIndex
        )
        currentChapterIndex = initialChapter
        ensureChapterReady(chapterIndex: initialChapter)
        if initialChapter != 0 {
            // Nobody is looking at chapter 0 yet: at `.immediate` it raced the saved chapter
            // for the source's bridge and, winning the toss, made a 段評 book's open wait one
            // extra chapter fetch (~2.7s measured 2026-10-06).
            ensureChapterReady(chapterIndex: 0, priority: .prefetch)
        }
    }

    func loadContent() {
        // ⟐ infinite-loading probe: if reloads are being swallowed here, the
        // pipeline flag was left dangling by an earlier aborted load.
        guard !isLoadingPipeline else {
            AppLogger.render("⟐ loadContent blocked: isLoadingPipeline still true")
            return
        }
        isLoadingPipeline = true
        txtIndexReady = false
        showTXTIndexFailure = false
        // 重試 on 「無法開啟書籍」 comes through here, back to the opening state.
        bookOpenFailure = nil
        isRestoringPosition = true
        refreshInitialRestoreState()
        readerSessionCoordinator?.navigator.offsetSpace = book?.currentOffsetSpace

        guard let b = book else {
            applyDocument(nil)
            isRestoringPosition = false
            isLoadingPipeline = false
            return
        }

        if b.isOnline {
            openOnline(b)
            return
        }
        
        if b.resolvedPipelineKind == .txt {
            let bookTitle = b.title
            let targetBook = b
            let targetBookID = targetBook.id
            let txtURL = StorageLocations.bookFile(targetBook.contentFilename)
            if targetBook.isMarkdown {
                DispatchQueue.global(qos: .userInitiated).async {
                    let markdownText: String
                    do {
                        markdownText = try TXTFileReader.readTextFile(url: txtURL)
                    } catch {
                        AppLogger.error("Markdown file unreadable", error: error)
                        Task { @MainActor in
                            guard self.book?.id == targetBook.id else { return }
                            self.applyDocument(nil)
                            self.isLoadingPipeline = false
                            self.isRestoringPosition = false
                            self.bookOpenFailure = BookOpenFailure(textFileError: error, indexesChapters: false)
                            self.setReaderChromeVisible(false)
                        }
                        return
                    }

                    let markdownBuilder = MarkdownAttributedStringBuilder(
                        markdown: markdownText,
                        fallbackTitle: bookTitle
                    )
                    let markdownChapters = markdownBuilder.unifiedChapters

                    Task { @MainActor in
                        guard self.book?.id == targetBook.id else {
                            self.isLoadingPipeline = false
                            self.isRestoringPosition = false
                            return
                        }

                        let document = BookDocumentFactory.makeTXTDocument(
                            book: targetBook,
                            chapters: markdownChapters
                        )
                        // Markdown has its own canonical parser but shares the
                        // TXT rendering kind; it does not use TXT reindexing.
                        self.txtIndexReady = true
                        self.applyDocument(document)

                        self.attachTranslationSource()
                        // A place the legacy engine saved moves first, before the engine that
                        // restores it exists (`isLoadingPipeline` stays set meanwhile).
                        await self.moveSavedMarkdownPosition(book: targetBook, builder: markdownBuilder)
                        guard self.book?.id == targetBook.id else {
                            self.isLoadingPipeline = false
                            self.isRestoringPosition = false
                            return
                        }
                        // The settings as they stand now, not as the open began: the safe area
                        // and the bars measured meanwhile reached no engine (a refresh needs
                        // one), and a page laid out to the earlier insets ran under the footer.
                        self.epubRenderer.loadMarkdown(
                            builder: markdownBuilder,
                            bookIdentifier: targetBook.id.uuidString,
                            renderSize: self.currentReaderRenderSize,
                            settings: self.readerRenderSettings(for: self.activeReaderDisplayMode),
                            continuousScrolling: self.effectiveScrollMode,
                            movesLegacyText: self.legacyChapterTextMover()
                        )

                        if document.tableOfContents.count > 0 {
                            self.chapters = document.tableOfContents.enumerated().map { i, chapter in
                                BookChapter(index: i, title: chapter.title, content: "")
                            }
                        } else {
                            self.chapters = [BookChapter(index: 0, title: bookTitle, content: "")]
                        }

                        self.allPages = []
                        if self.savedCoreTextRestoreTarget == nil {
                            self.currentPage = 0
                        }
                        self.isLoadingPipeline = false
                        self.isRestoringPosition = false
                    }
                }
                return
            }

            Task { @MainActor in
                do {
                    let preparation = try await Task.detached(priority: .userInitiated) {
                        try TXTReaderPreparationService.prepare(
                            url: txtURL,
                            bookId: targetBookID,
                            bookTitle: bookTitle
                        )
                    }.value

                    guard self.book?.id == targetBook.id else {
                        self.isLoadingPipeline = false
                        self.isRestoringPosition = false
                        return
                    }

                    if preparation.cachedChapterIndexes == nil,
                       preparation.previousChapterIndexes == nil,
                       savedCoreTextRestoreTarget == nil,
                       targetBook.bookmarks.isEmpty {
                        let previewIndexes = TXTChapterParser.parseChapterIndexes(
                            preparation.previewText,
                            bookTitle: bookTitle
                        )
                        let previewDocument = BookDocumentFactory.makeTXTDocument(
                            book: targetBook,
                            chapterIndexes: previewIndexes,
                            text: preparation.previewText
                        )
                        self.applyTXTReaderPhase(
                            book: targetBook,
                            title: bookTitle,
                            document: previewDocument,
                            textChapters: TXTBookChapters(text: preparation.previewText, chapterIndexes: previewIndexes),
                            completesPipeline: false
                        )
                    }

                    let completion = try await TXTReaderIndexMigrationService.complete(
                        preparation, store: store, positions: dependencies.readingPositionStore,
                        settings: self.readerRenderSettings(for: self.activeReaderDisplayMode)
                    )
                    let mappedChapterIndexes = completion.indexes

                    guard self.book?.id == targetBook.id else { return }
                    txtIndexReady = true
                    let finalChapters = TXTBookChapters(mappedTextFile: preparation.mappedTextFile,
                                                        chapterIndexes: mappedChapterIndexes)
                    // A place the legacy engine saved moves into the engine's text, once it counts
                    // in this index: a re-split reads a place in the text it was saved in.
                    await self.moveSavedTXTPosition(book: targetBook, chapters: finalChapters)
                    guard self.book?.id == targetBook.id else { return }
                    // Re-read the canonical migrated location before the final
                    // engine can restore/settle against the corrected index.
                    if completion.restoredPosition != nil {
                        refreshInitialRestoreState()
                    } else if completion.positionIsApart {
                        // Read before the index said so, the saved place was taken as the
                        // restore target: it is another device's chapter index's (FB-296).
                        openAtBookStartKeepingSavedPosition()
                    }
                    let finalDocument = BookDocumentFactory.makeTXTDocument(
                        book: targetBook,
                        mappedChapterIndexes: mappedChapterIndexes,
                        mappedTextFile: preparation.mappedTextFile
                    )
                    self.applyTXTReaderPhase(
                        book: targetBook,
                        title: bookTitle,
                        document: finalDocument,
                        textChapters: finalChapters
                    )
                } catch {
                    guard self.book?.id == targetBook.id else { return }
                    // The case by name: a bare enum reaches the log as "error 1".
                    AppLogger.error("TXT reader preparation failed", error: error,
                                    context: ["reason": String(describing: error)])
                    self.applyDocument(nil)
                    self.isLoadingPipeline = false
                    self.isRestoringPosition = false
                    if usesCoreTextEPUB {
                        // The preview is on screen and stays readable: say why its index is not final.
                        showTXTIndexFailure = true
                        setReaderChromeVisible(true)
                    } else {
                        // Nothing to read (FB-296 sat on 「載入中…」 here): 「無法開啟書籍」, with
                        // its own 重試 and 關閉.
                        bookOpenFailure = BookOpenFailure(textFileError: error, indexesChapters: true)
                        setReaderChromeVisible(false)
                    }
                }
            }
            return
        }

        guard b.resolvedPipelineKind == .epub else {
            applyDocument(nil)
            isLoadingPipeline = false
            isRestoringPosition = false
            return
        }
        let bookTitle = b.title
        self.chapters = [BookChapter(index: 0, title: bookTitle, content: "")]
        self.allPages = [PageContent(chapterIndex: 0, chapterTitle: bookTitle, content: "", pageInChapter: 0)]
        self.currentPage = 0
        loadLocalEPUB(b)
    }

    /// Lays the TXT book's `textChapters` out with the settings as they stand now, not as the
    /// open began: the safe area and the bars measured meanwhile reached no engine, and a page
    /// laid out to the earlier insets ran under the footer.
    func applyTXTReaderPhase(
        book: ReadingBook,
        title: String,
        document: any BookDocument,
        textChapters: TXTBookChapters,
        completesPipeline: Bool = true
    ) {
        applyDocument(document)
        attachTranslationSource()
        epubRenderer.loadTXT(
            chapters: textChapters,
            bookIdentifier: book.id.uuidString,
            renderSize: currentReaderRenderSize,
            settings: readerRenderSettings(for: activeReaderDisplayMode),
            continuousScrolling: effectiveScrollMode,
            movesLegacyText: legacyChapterTextMover()
        )

        if document.tableOfContents.isEmpty {
            chapters = [BookChapter(index: 0, title: title, content: "")]
        } else {
            chapters = document.tableOfContents.enumerated().map { index, chapter in
                BookChapter(index: index, title: chapter.title, content: "")
            }
        }
        allPages = []
        if savedCoreTextRestoreTarget == nil {
            currentPage = 0
        }
        if completesPipeline {
            isLoadingPipeline = false
            isRestoringPosition = false
        }
    }

    /// Builds the reader pipeline for a chapter that arrived before one existed.
    ///
    /// This used to begin with `isLoadingPipeline = false`, force-clearing the single guard that
    /// stops `loadContent` running twice. Opening a book fetches chapters N, N-1 and N+1 together
    /// and each arrival reaches here, so each got its own pipeline — a device capture showed four
    /// `CoreTextScrollEngine` instances for one book open, each with its own reader view restoring
    /// the reading position independently. That is a large part of what the user sees as jumping.
    ///
    /// Not clearing it is the correct reading of the caller's intent. "No engine yet" means either
    /// a build is in flight — in which case that build will produce the engine and starting a
    /// second one is pure damage — or the flag is stranded from an aborted load, which is a
    /// *different* bug that force-clearing was hiding. `loadContent`'s `⟐ loadContent blocked`
    /// line is what surfaces the stranded case, so it can be fixed rather than papered over.
    ///
    /// Note this is a no-op change for online books: `loadOnlineCoreText` clears the flag
    /// synchronously before it returns, so it is already false by the time any chapter callback
    /// runs. It matters for the TXT/EPUB paths, which hold the flag across async work — exactly
    /// where "a load really is in flight" is true.
    func rebuildPages() {
        AppLogger.render(
            "⟐ rebuildPages loading=\(isLoadingPipeline) engine=\(epubRenderer.engine != nil) "
                + "scrollEngine=\(epubRenderer.scrollEngine != nil)"
        )
        loadContent()
    }

    func applyDocument(_ document: (any BookDocument)?) {
        bookDocument = document
        if let document {
            contentProvider = BookDocumentContentProviderAdapter(document: document)
            readerCapabilities = document.capabilities
        } else {
            contentProvider = nil
            readerCapabilities = .reflowableText
        }
    }

    func submitReaderRefresh(
        intent: ReaderRenderRefreshIntent,
        settings: ReaderRenderSettings? = nil,
        viewportSize: CGSize? = nil,
        mode: ReaderDisplayMode? = nil,
        position: CoreTextReadingPosition? = nil
    ) {
        guard epubRenderer.engine != nil || epubRenderer.scrollEngine != nil else { return }
        let resolvedSettings = settings ?? activeReaderRenderSettings
        let resolvedMode = mode ?? activeReaderDisplayMode
        let request = ReaderRenderRefreshRequest(
            intent: intent,
            mode: resolvedMode,
            settings: resolvedSettings,
            position: position ?? currentReaderRefreshPosition,
            viewportSize: viewportSize ?? currentReaderRenderSize
        )
        submittedLayoutSize.record(request)
        Task { @MainActor in
            await ReaderStyleAssetStore.shared.prewarmRegexHighlightAssets(
                configuration: resolvedSettings.regexHighlightConfiguration,
                appearance: resolvedSettings.readerStyleAppearance
            )
            let result = await epubRenderer.refresh(request)
            if case let .failed(transactionID, failure) = result {
                AppLogger.render(
                    "reader refresh failed transaction=\(transactionID) failure=\(failure)"
                )
                return
            }
            // A chapter on the browser engine has text to translate only once it is laid out
            // with translation on, which turning it on asks for through this refresh.
            translateVisibleChapterIfNeeded()
        }
    }

    var currentReaderRefreshPosition: CoreTextReadingPosition {
        if let position = readerSessionCoordinator?.state.location.coreTextPosition {
            return position
        }
        if let pendingScrollJumpTarget {
            return pendingScrollJumpTarget
        }
        if let engine = epubRenderer.engine,
           let position = engine.readingPosition(forPage: currentPage) {
            return position
        }
        return CoreTextReadingPosition(
            spineIndex: max(0, currentChapterIndex),
            charOffset: 0
        )
    }

}
