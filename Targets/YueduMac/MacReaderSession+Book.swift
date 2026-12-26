//
//  MacReaderSession+Book.swift
//  Yuedu Mac
//

import SwiftUI
import YueduCoreText

/// A sheet about the book itself, or its source.
enum MacReaderBookSheet: Identifiable {
    case workDetail(WorkDetailRoute)
    case changeSource(MacReaderSource)
    case download
    case signIn(BookSource)
    /// A paragraph's comments (段評), or the page a source's own button made.
    case comments(ReaderHTMLUtilities.ReviewTarget)
    /// A sound in the text, in its player.
    case sound(EPUBMediaAttachment)
    /// 調試正文.
    case debug(ReaderContentDebugTarget)
    /// A 淨化 rule from the selection.
    case replaceRule(ReplaceRule)

    var id: String {
        switch self {
        case .workDetail: "workDetail"
        case .changeSource: "changeSource"
        case .download: "download"
        case .signIn: "signIn"
        case .comments(let target): "comments \(target.id)"
        case .sound(let media): "sound \(media.sourceHref)"
        case .debug: "debug"
        case .replaceRule: "replaceRule"
        }
    }
}

// MARK: - What the 書籍 menu offers

/// One item of the 書籍 menu, for the book in the window in front.
struct MacBookAction: Equatable {
    let id: ReaderSecondaryAction.ID
    let title: String
}

extension MacReaderSession {
    /// The iPhone's book card, for this book: its source's items come and go with the source.
    var bookActions: [MacBookAction] {
        guard let source, let book = source.book else { return [] }
        var actions = [MacBookAction(id: .changeSource, title: localized("Mac.ChangeSource"))]
        guard book.isOnline else { return actions }
        actions.append(.init(id: .download, title: localized("Mac.DownloadChapters")))
        actions.append(.init(id: .refresh, title: localized("刷新")))
        let bookSource = source.bookSource
        if let bookSource, !bookSource.loginUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            actions.append(.init(id: .sourceLogin, title: localized("Mac.SourceSignIn")))
        }
        if SourceCallBackService.showsCustomButton(bookSource) {
            actions.append(.init(id: .sourceCustomButton, title: localized("自訂按鈕")))
        }
        if let chapter = source.chapter {
            actions.append(.init(id: .openWebPage, title: localized("開啟網頁")))
            for id in ReaderSourceDebugActions.ids(chapterURL: chapter.url, hasSource: bookSource != nil) {
                actions.append(.init(id: id, title: localized(id == .copyChapterURL ? "複製正文網址" : "調試正文")))
            }
        }
        return actions
    }

    func perform(_ action: ReaderSecondaryAction.ID) {
        guard let source else { return }
        switch action {
        case .changeSource: bookSheet = .changeSource(source)
        case .download: bookSheet = .download
        case .refresh: online?.retry(position.spineIndex)
        case .sourceLogin: bookSheet = source.bookSource.map(MacReaderBookSheet.signIn)
        case .openWebPage:
            guard let chapter = source.chapter else { return }
            SourceWebPage.open(chapter.url, title: chapter.title, source: source.bookSource)
        case .copyChapterURL:
            if let chapter = source.chapter { SourceWebPage.copy(chapter.url) }
        case .debugContent:
            guard let chapter = source.chapter, let bookSource = source.bookSource else { return }
            bookSheet = .debug(ReaderContentDebugTarget(source: bookSource, chapterURL: chapter.url))
        case .sourceCustomButton: tapSourceButton()
        case .aiAssistant: openAssistant()
        case .translation: openTranslation()
        }
    }

    /// 作品詳情 of the open book.
    func openWorkDetail() {
        guard let record, let book = record.book,
              let route = ShelfProvider(store: record.library).items([book]).first.flatMap(WorkDetailRoute.init) else {
            AppLogger.info("Work detail has no route", context: ["book": bookID])
            return
        }
        bookSheet = .workDetail(route)
    }

    /// 換源 is done, or given up.
    func closeSourceSheet() {
        if case .changeSource = bookSheet { bookSheet = nil }
    }

    /// A 淨化 rule that takes the selected text out, for this book's source.
    func replaceSelection() {
        guard let selectedText else { return }
        bookSheet = ReplaceSelectionDraft.makeRule(selectedText: selectedText, scope: source?.bookSource?.bookSourceUrl ?? "global")
            .map(MacReaderBookSheet.replaceRule)
    }

    /// The chapter on the page is built again: a 淨化 rule was added.
    func rebuildChapter() {
        if let online { online.textReplaced(in: position.spineIndex) } else { Task { await reopen() } }
    }

    /// The source's own button (自訂按鈕). A page its script builds shows where 段評 does.
    private func tapSourceButton() {
        guard let source, let book = source.book, let bookSource = source.bookSource else { return }
        let chapter = source.chapter.map(SourceCallBackService.chapterSnapshot)
        Task {
            let outcome = await SourceCallBackService.tap(
                .clickCustomButton, source: bookSource, book: SourceCallBackService.snapshot(of: book, chapter: chapter),
                runtimeVariables: book.runtimeVariables ?? [:], chapter: chapter)
            if let page = outcome.page { bookSheet = .comments(page) }
        }
    }
}

// MARK: - 段評

extension MacReaderSession {
    /// Opens the comments `href` stands for.
    /// - Returns: false for any other link.
    func openComments(_ href: String) -> Bool {
        guard let target = ReaderHTMLUtilities.reviewTarget(fromHref: href) else { return false }
        guard target.requiresSourceJS else {
            bookSheet = .comments(target)
            return true
        }
        // The source's script makes the address.
        Task {
            do {
                bookSheet = .comments(try await LegadoReviewActionRunner.shared.resolve(target))
            } catch {
                AppLogger.render("review target could not be resolved", context: ["error": String(describing: error)])
                commentsError = error.localizedDescription
            }
        }
        return true
    }
}

// MARK: - What the source hears

extension MacReaderSession {
    /// `startRead` as the book opens and `endRead` as it closes (legado's callBackBook).
    func tellSource(_ event: SourceCallBackEvent) {
        guard let source, let book = source.book else { return }
        SourceCallBackService.notify(event, book: book, chapter: source.chapter.map(SourceCallBackService.chapterSnapshot))
    }

    func tellSourcePlaceWasSaved(isPageTurn: Bool) {
        guard let source, let book = source.book, book.isOnline else { return }
        SourceCallBackService.noteSaveRead(book: book, chapter: source.chapter, isPageTurn: isPageTurn)
    }
}

// MARK: - The sheets

struct MacReaderBookSheetView: View {
    let sheet: MacReaderBookSheet
    let reader: MacReaderSession
    @EnvironmentObject private var library: BookStore

    var body: some View {
        content.frame(minWidth: DSLayout.macSheetSize.width, minHeight: DSLayout.macSheetSize.height)
    }

    @ViewBuilder
    private var content: some View {
        switch sheet {
        case .workDetail(let route): MacReaderWorkDetailSheet(reader: reader, route: route)
        case .changeSource(let source): MacReaderSourceSheet(reader: reader, source: source)
        case .download: MacReaderDownloadSheet(reader: reader)
        case .signIn(let source): BookSourceLoginSheet(source: source, onDone: close)
        case .comments(let target): ReaderReviewSheetContent(target: target) { _ in close() }
        case .sound(let media): EPUBMediaPlayerView(media: media)
        case .debug(let target): BookSourceRuleDebugView(source: target.source, initialTab: .content, initialURL: target.chapterURL)
        case .replaceRule(let rule):
            ReplaceRuleEditView(rule: rule) { saved in
                ReplaceRuleStore.shared.add(saved)
                reader.rebuildChapter()
            }
        }
    }

    private func close() { reader.bookSheet = nil }
}

/// 作品詳情 of the open book.
private struct MacReaderWorkDetailSheet: View {
    let reader: MacReaderSession
    let route: WorkDetailRoute
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        // The page can switch the book's source: its chapters are others then.
        let opened = reader.book.map(ReadChapters.init)
        NavigationStack {
            if let id = reader.record?.bookID {
                WorkDetailView(route: route, readerContext: WorkDetailReaderContext(
                    bookId: id,
                    continueReading: { target in
                        dismiss()
                        if let target { reader.open(target.entry) }
                    },
                    removedFromShelf: { dismiss() }))
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(localized("關閉")) { dismiss() } }
                }
            }
        }
        .onDisappear {
            if let opened, let now = reader.book.map(ReadChapters.init), now != opened { Task { await reader.contentsChanged() } }
        }
    }

    private struct ReadChapters: Equatable {
        let source: UUID?
        let addresses: [String]?

        init(_ book: ReadingBook) {
            source = book.bookSourceId
            addresses = book.onlineChapters?.map(\.url)
        }
    }
}

/// 下載 of an online book's chapters.
private struct MacReaderDownloadSheet: View {
    let reader: MacReaderSession
    @EnvironmentObject private var library: BookStore

    var body: some View {
        if let book = reader.book, let chapters = reader.source?.switching {
            ReaderDownloadOptionsView(
                bookId: book.id, bookTitle: book.title, currentChapterIndex: reader.position.spineIndex,
                totalChapters: book.onlineChapters?.count ?? reader.chapterTitles.count,
                onStart: { start, count in
                    guard let book = reader.book else { return }
                    chapters.handleDownloadAction(book: book, store: library, startChapterIndex: start, chapterCount: count)
                },
                onPause: {
                    guard let book = reader.book else { return }
                    chapters.handleDownloadAction(book: book, store: library, startChapterIndex: 0, chapterCount: nil)
                },
                onResume: {
                    guard let book = reader.book else { return }
                    if book.offlineDownloadState == .partial || book.offlineDownloadState == .failed {
                        chapters.retryFailedOfflineDownload(book: book, store: library)
                    } else {
                        chapters.resumeOfflineDownload(book: book, store: library)
                    }
                },
                onSkipFailed: { chapters.skipFailedOfflineDownload(bookId: book.id, store: library) },
                onRemove: {
                    Task {
                        do {
                            try await AppDependencies.live.offlineDownloadManager.remove(bookId: book.id, store: library)
                            reader.bookSheet = nil
                        } catch {
                            AppLogger.error("Offline book removal failed", error: error)
                        }
                    }
                },
                onClose: { reader.bookSheet = nil }
            )
        }
    }
}
