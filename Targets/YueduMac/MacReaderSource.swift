//
//  MacReaderSource.swift
//  Yuedu Mac
//

import Observation
import SwiftUI

/// Where the open book is read from: 換源 and 自動換源, whether the book's own source gives way to
/// another or another copy of the work takes its place. The search and the switches' state are the
/// iOS reader's (`ReaderViewModel`), and what a switch writes is the services both apps use
/// (`OnlineBookSourceSwitch`, `ShelfVersionSwitch`); the steps follow `ReaderView+SourceChange`.
@MainActor
@Observable
final class MacReaderSource {
    /// The copy that took the book's place on the shelf. Its window opens and this one closes.
    private(set) var successor: UUID?

    @ObservationIgnored let switching = ReaderViewModel()
    @ObservationIgnored let versions = ReaderVersionFinder()
    @ObservationIgnored private let record: MacReadingRecord
    @ObservationIgnored private unowned let reader: MacReaderSession
    @ObservationIgnored private let dependencies = AppDependencies.live

    init?(reader: MacReaderSession) {
        guard let record = reader.record else { return nil }
        self.reader = reader
        self.record = record
    }

    var book: ReadingBook? { record.book }

    /// Where the book is read from now.
    var name: String { book.map(BookOriginName.of) ?? localized("未知來源配置") }

    /// The source the book is read from, while it is installed.
    var bookSource: BookSource? { book?.bookSourceId.flatMap { BookSourceStore.shared.source(id: $0) } }

    /// The chapter being read, by its place in the source's list.
    var chapter: OnlineChapterRef? {
        guard let book, book.isOnline, let chapters = book.onlineChapters,
              chapters.indices.contains(reader.position.spineIndex) else { return nil }
        return chapters[reader.position.spineIndex]
    }

    private var readingChapter: ChangeSourceTarget.ReadingChapter? {
        guard let chapters = book?.onlineChapters, !chapters.isEmpty else { return nil }
        let index = min(max(0, reader.position.spineIndex), chapters.count - 1)
        return .init(index: index, title: chapters[index].title, count: chapters.count)
    }

    /// 只換本章 needs a text book of a source's chapters.
    var canReplaceChapterOnly: Bool {
        guard let book, book.isOnline, readingChapter != nil else { return false }
        return ReaderViewModel.contentKind(of: book) == .text
    }

    // MARK: - The sheet

    func sheetOpened() {
        guard let book else { return }
        switching.loadOtherOrigins(book: book, currentSourceId: ShelfWork.isSourceCopy(book) ? book.bookSourceId : nil,
                                   store: record.library, readingChapter: readingChapter)
        versions.start(for: book.id, store: record.library)
    }

    /// A switch still waiting is given up with the sheet.
    func sheetClosed() {
        switching.cancelPendingSourceSwitch()
        switching.stopChangeSourceSearch()
        switching.resetChangeSourceSheetMode()
        versions.stop()
    }

    func readerClosed() {
        switching.readerClosed()
        versions.stop()
    }

    // MARK: - Switching

    /// A source that was picked: the book switches to it, or 只換本章 opens its 目錄.
    func pick(_ origin: BookOrigin, chapterOnly: Bool) {
        if chapterOnly {
            switching.changeChapterSourcePick = ChangeChapterSourcePick(origin: origin)
        } else {
            switchTo(origin)
        }
    }

    /// Reads the book from `origin`. A book that came from elsewhere (a file, a library, a module)
    /// is not rebound: the work's 來源配置 copy takes its place.
    private func switchTo(_ origin: BookOrigin) {
        guard let book else { return }
        switching.stopChangeSourceSearch()
        let isSourceCopy = ShelfWork.isSourceCopy(book)
        let spine = reader.position.spineIndex
        switching.beginSourceSwitch(to: origin) { [self, reader] in
            do {
                let toc = try await SourcePerfTrace.spanAsync("changeSource.toc", origin.sourceName) {
                    try await switching.changeSource.prepareTOCPackage(for: origin)
                }
                try Task.checkCancellation()
                if isSourceCopy {
                    try await rebind(to: origin, toc: toc)
                } else {
                    let shelf = ShelfVersionSwitch(store: record.library, dependencies: dependencies)
                    let copy = try await shelf.sourceCopy(
                        of: book.id, origin: origin, toc: toc,
                        sourceSwitch: OnlineBookSourceSwitch(store: record.library, dependencies: dependencies))
                    let opening = try await shelf.commit(from: book.id, to: copy, readingFrom: spine)
                    switching.changeSource.clearFailure(origin)
                    handOver(to: copy, opening: opening)
                }
            } catch where Task.isCancelled || error is CancellationError {
                // Nothing was written, and the source is not known to be bad.
            } catch {
                switching.changeSource.markFailed(origin)
                switching.reportChangeSourceError(error.localizedDescription)
            }
        }
    }

    /// The book takes `origin` and its chapters, and opens again at the chapter being read.
    private func rebind(to origin: BookOrigin, toc: TOCPackage) async throws {
        try Task.checkCancellation()
        reader.saveScrolledPlace()
        _ = try await SourcePerfTrace.spanAsync("changeSource.commit", "\(toc.chapters.count)ch") {
            try await OnlineBookSourceSwitch(store: record.library, dependencies: dependencies).commit(
                bookId: record.bookID, origin: origin, toc: toc,
                readingFrom: .init(chapterIndex: reader.position.spineIndex, position: reader.position,
                                   offsetSpace: record.positions.offsetSpace(for: record.bookID.uuidString)))
        }
        switching.changeSource.clearFailure(origin)
        switching.finishSourceSwitch()
        reader.closeSourceSheet()
        await reader.contentsChanged()
    }

    /// Goes back to a copy kept beside the book.
    func switchTo(version id: UUID) {
        switchVersion(to: .copy(id)) { id }
    }

    /// Reads the work from a library or a module: its copy is taken as 開始閱讀 takes it.
    func switchTo(_ version: WorkDetailRoute) {
        switchVersion(to: version.nodeKey) { [self] in
            try await SourcePerfTrace.spanAsync("changeSource.copy", version.record.key.instance.type.rawValue) {
                try await VersionReadingCopy(store: record.library, dependencies: dependencies).readingCopy(of: version).id
            }
        }
    }

    private func switchVersion(to key: SourceItemKey, copy: @escaping @MainActor () async throws -> UUID) {
        let spine = reader.position.spineIndex
        switching.stopChangeSourceSearch()
        versions.stop()
        switching.beginVersionSwitch(to: key) { [self, reader] in
            do {
                let id = try await copy()
                try Task.checkCancellation()
                let opening = try await ShelfVersionSwitch(store: record.library, dependencies: dependencies)
                    .commit(from: record.bookID, to: id, readingFrom: spine)
                handOver(to: id, opening: opening)
            } catch where Task.isCancelled || error is CancellationError {
                // Nothing was switched: the book is still read from here.
            } catch {
                AppLogger.error("換源: switching to another version failed", error: error,
                                context: ["book": record.bookID.uuidString, "version": "\(key)"])
                switching.reportChangeSourceError(error.localizedDescription)
            }
        }
    }

    private func handOver(to copy: UUID, opening: ReaderTOCTarget?) {
        switching.finishSourceSwitch()
        reader.closeSourceSheet()
        MacWindows.shared.openBook(copy, at: opening)
        successor = copy
    }

    /// 只換本章: the chapter being read takes the text of another source's chapter.
    func replaceChapter(with ref: OnlineChapterRef, from toc: TOCPackage) async throws {
        guard let book, let chapters = book.onlineChapters, let index = readingChapter?.index else { return }
        guard let source = BookSourceStore.shared.source(id: toc.sourceId) else { throw MacReaderSourceError.missing }
        try await OtherSourceChapter.replace(chapterIndex: index, ofBook: book.id, own: chapters[index], with: ref, toc: toc,
                                             source: source, storeNormalizedHTML: book.chaptersBuiltByRules)
        reader.online?.textReplaced(in: index)
        reader.closeSourceSheet()
        PlatformAccessibility.announce(String(format: localized("本章已換成「%@」的內容"), toc.sourceName))
    }

    // MARK: - 自動換源

    /// The book opened and its source is gone: with 自動換源 on, the first source that has the book
    /// takes its place. A source still being read from its file is not gone, nor is one whose file
    /// could not be read.
    func replaceMissingSource() {
        guard GlobalSettings.shared.autoChangeSource, let book, book.isOnline, ShelfWork.isSourceCopy(book),
              let id = book.bookSourceId else { return }
        switching.whenSourcesRead { [weak self] in
            guard let self, GlobalSettings.shared.autoChangeSource, self.book?.bookSourceId == id,
                  BookSourceStore.shared.source(id: id) == nil, !BookSourceStore.shared.contentsWereLost,
                  let book = self.book else { return }
            self.switching.changeSource.start(
                ChangeSourceTarget(title: book.title, author: book.author, bookId: book.id, currentSourceId: nil,
                                   currentBookURL: nil, readingChapter: self.readingChapter,
                                   kind: ReaderViewModel.contentKind(of: book)),
                matchesAuthor: true)
            self.switchToFirstLoadable()
        }
    }

    /// Switches to the first source found whose 目錄 loads: the book's own is gone.
    func switchToFirstLoadable() {
        guard let book, book.isOnline, ShelfWork.isSourceCopy(book), !switching.isSwitchingSource else { return }
        let gone = book.bookSourceId
        let kind = ReaderViewModel.contentKind(of: book)
        switching.beginAutoSourceSwitch { [self, reader] in
            guard let (origin, toc) = await switching.changeSource.firstLoadable(kind: kind, excluding: gone) else {
                guard !Task.isCancelled else { return }
                AppLogger.error("換源: automatic change source found no source", context: ["book": book.id.uuidString])
                switching.reportAutoChangeSourceFailure(localized("自動換源失敗：沒有可用的來源配置"))
                return
            }
            switching.changeSource.stop()
            do {
                try await rebind(to: origin, toc: toc)
            } catch where Task.isCancelled || error is CancellationError {
                // The book keeps the source it had.
            } catch {
                AppLogger.error("換源: automatic change source commit failed", error: error,
                                context: ["book": book.id.uuidString, "source": origin.sourceName])
                switching.changeSource.markFailed(origin)
                switching.reportAutoChangeSourceFailure(String(format: localized("自動換源失敗：%@"), error.localizedDescription))
            }
        }
    }
}

private enum MacReaderSourceError: LocalizedError {
    /// The source picked was deleted since.
    case missing

    var errorDescription: String? { localized("找不到來源配置") }
}

// MARK: - 換源

/// 換源 for the open book, with the iPhone's lists.
struct MacReaderSourceSheet: View {
    let reader: MacReaderSession
    let source: MacReaderSource
    @ObservedObject private var switching: ReaderViewModel
    @EnvironmentObject private var library: BookStore
    @State private var editsSourceVariable = false
    @State private var editsBookVariable = false

    init(reader: MacReaderSession, source: MacReaderSource) {
        self.reader = reader
        self.source = source
        switching = source.switching
    }

    var body: some View {
        let search = switching.changeSource
        let chapterOnly = source.canReplaceChapterOnly && switching.changeSourceReplacesChapterOnly
        NavigationStack {
            List {
                if source.canReplaceChapterOnly { scope(chapterOnly: chapterOnly) }
                ChangeSourceCurrentSection(search: search, name: source.name, lastChapter: source.book?.onlineChapters?.last?.title,
                                           source: source.bookSource, onDeletedCurrent: source.switchToFirstLoadable)
                if !chapterOnly { otherVersions }
                ChangeSourceResultsSection(search: search, pendingOriginID: switching.changeSourcePendingOrigin?.id,
                                           isSwitching: switching.isSwitchingSource) { origin in
                    search.select(origin) { source.pick($0, chapterOnly: chapterOnly) }
                }
            }
            .changeSourceFilter(search)
            .changeSourceEditor(search)
            .changeSourceKindConfirmation(search) { source.pick($0, chapterOnly: chapterOnly) }
            .navigationDestination(item: $switching.changeChapterSourcePick) { pick in
                ChangeChapterSourcePage(search: search, origin: pick.origin) { try await source.replaceChapter(with: $0, from: $1) }
            }
            .navigationTitle(localized("換源"))
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    ChangeSourceSearchButton(search: search) {
                        if let book = source.book { source.versions.start(for: book.id, store: library) }
                    }
                    ChangeSourceOptionsMenu(search: search) {
                        if source.bookSource != nil {
                            Divider()
                            Button(localized("設置源變量")) { editsSourceVariable = true }
                            Button(localized("設置書籍變量")) { editsBookVariable = true }
                        }
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    let isSwitching = switching.isSwitchingSource
                    Button(localized(isSwitching ? "取消" : "關閉")) {
                        if isSwitching { switching.cancelPendingSourceSwitch() } else { reader.closeSourceSheet() }
                    }
                }
            }
            .bookVariableEditors(
                source: source.bookSource, showsSourceVariable: $editsSourceVariable, showsBookVariable: $editsBookVariable,
                bookVariable: { BookCustomVariable.value(in: source.book?.runtimeVariables) },
                onSaveBookVariable: { value in
                    guard let book = source.book else { return }
                    library.updateBookRuntimeVariables(
                        bookId: book.id, variables: BookCustomVariable.merged(value, into: book.runtimeVariables))
                }
            )
        }
        .frame(minWidth: DSLayout.macSheetSize.width, minHeight: DSLayout.macSheetSize.height)
        .onAppear(perform: source.sheetOpened)
        .onDisappear(perform: source.sheetClosed)
    }

    /// 整本書, or only the chapter being read.
    private func scope(chapterOnly: Bool) -> some View {
        Section {
            Picker(localized("換源範圍"), selection: $switching.changeSourceReplacesChapterOnly) {
                Text(localized("整本書")).tag(false)
                Text(localized("只換本章")).tag(true)
            }
            .pickerStyle(.segmented)
            .disabled(switching.isSwitchingSource)
        } footer: {
            if chapterOnly {
                Text(localized("只換掉正在讀的這一章；按「刷新」會換回原來的內容。")).dsSectionFooter()
            }
        }
    }

    /// The copies kept beside the book, and what the libraries and the modules have of the work.
    @ViewBuilder
    private var otherVersions: some View {
        let kept = source.book.map { library.keptVersions(of: $0.id) } ?? []
        if !kept.isEmpty {
            Section(localized("已知的閱讀來源")) {
                ForEach(kept, id: \.id) { version in
                    row { source.switchTo(version: version.id) } label: {
                        ChangeSourceVersionRow(version: version, isOpening: switching.changeSourcePendingVersion == .copy(version.id))
                    }
                }
            }
        }
        if !source.versions.found.isEmpty || source.versions.isSearching {
            Section(localized("書庫與模組")) {
                ForEach(source.versions.found) { version in
                    row { source.switchTo(version.route) } label: {
                        ChangeSourceVersionRow(found: version, isOpening: switching.changeSourcePendingVersion == version.id)
                    }
                }
                if source.versions.isSearching {
                    HStack(spacing: DSSpacing.sm) {
                        ProgressView().controlSize(.small)
                        Text(localized("正在搜尋…")).font(DSFont.footnote).foregroundStyle(DSColor.textSecondary)
                    }
                }
            }
        }
    }

    private func row(_ action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button(action: action, label: label)
            .buttonStyle(.plain)
            .disabled(switching.isSwitchingSource)
    }
}

/// How 自動換源 is going, at the top of the page.
struct MacReaderSourceNotice: View {
    @ObservedObject var switching: ReaderViewModel
    let isDark: Bool

    var body: some View {
        if let notice = switching.autoChangeSourceNotice {
            ReaderAutoChangeSourceBanner(notice: notice, colorScheme: isDark ? .dark : .light) {
                switching.dismissAutoChangeSourceNotice(notice)
            }
            .padding(.top, MacPageArrangement.toolbarHeight)
        }
    }
}
