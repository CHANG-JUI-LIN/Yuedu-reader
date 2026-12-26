import AppKit
import Observation
import SwiftUI

/// The toolbar's popovers, one open at a time.
enum MacReaderPanel: Hashable {
    case contents, bookmarks, notes, appearance, search, narration
}

/// A highlight's note while it is being written, and where its popover points.
@MainActor
@Observable
final class MacReaderNote: Identifiable {
    /// The highlight as it was when the note opened.
    let mark: Bookmark
    /// The last line of the highlight on the pages, in the area they were laid out for.
    let anchor: CGRect
    /// False without Pro: the note is there to read.
    let isEditable: Bool
    var text: String

    init(mark: Bookmark, anchor: CGRect, isEditable: Bool = true) {
        self.mark = mark
        self.anchor = anchor
        self.isEditable = isEditable
        text = mark.note
    }
}

// MARK: - Bookmarks

extension MacReaderSession {
    /// What the window shows, as the one page a bookmark is for: with two side by side the reader
    /// moves by both, so a bookmark on either is a bookmark here. Nil while either is still being
    /// laid out, or is not the book's text.
    private var shownRange: ReaderPageBookmarkRange? {
        if let strip { return strip.shownRange }
        guard let first = spread?.pages.first?.range, let last = spread?.pages.last?.range else { return nil }
        return ReaderPageBookmarkRange(spineIndex: first.spineIndex, startOffset: first.startOffset, endOffset: last.endOffset)
    }

    /// The laid-out text of chapter `spine`; nil while there is none.
    private func chapter(_ spine: Int) -> MacReaderChapterText? {
        guard let engine, let text = engine.chapterText(forSpine: spine) else { return nil }
        return MacReaderChapterText(spineIndex: spine, text: text as NSString, paragraphs: engine.chapterParagraphRanges(forSpine: spine))
    }

    /// The text from the first paragraph the window shows, for 閱讀設定's preview.
    var shownPassage: ReaderSettingsPassage? {
        guard let page = shownRange, let engine, let text = engine.chapterText(forSpine: page.spineIndex) else { return nil }
        return .starting(on: page, of: text, paragraphs: engine.chapterParagraphRanges(forSpine: page.spineIndex),
                         title: chapterTitle(at: .chapterStart(page.spineIndex)))
    }

    var canBookmark: Bool { marks != nil && shownRange != nil }

    var isBookmarked: Bool {
        guard let marks, let shownRange else { return false }
        return marks.hasBookmark(in: shownRange)
    }

    /// 加入書籤 or 移除書籤 for what the window shows.
    func toggleBookmark() {
        guard let marks, let shownRange, let chapter = chapter(shownRange.spineIndex) else { return }
        let isAdded = marks.toggleBookmark(
            in: shownRange, chapterTitle: chapterTitle(at: position),
            excerpt: String(chapter.text(in: shownRange).prefix(Bookmark.pageExcerptLength))
        )
        AccessibilityNotification.Announcement(localized(isAdded ? "已加入書籤" : "已移除書籤")).post()
    }

    /// What the pages show over their text.
    var pageMarks: MacReaderPageMarks {
        guard let spread, let chapter = spread.chapter else { return MacReaderPageMarks() }
        let ranges = spread.pages.map(\.range)
        func inChapter(_ text: MacReaderTextRange?) -> NSRange? { text?.spineIndex == chapter.spineIndex ? text?.range : nil }
        return MacReaderPageMarks(
            selection: inChapter(selection), searchHit: inChapter(searchHit),
            spoken: inChapter(narrator?.spoken), spokenStyle: spokenStyle,
            annotations: marks?.annotations.filter { $0.spineIndex == chapter.spineIndex } ?? [],
            bookmarkedPages: Set(ranges.indices.filter { index in
                ranges[index].map { marks?.hasBookmark(in: $0) == true } ?? false
            })
        )
    }
}

// MARK: - Selected text, highlights and notes

extension MacReaderSession {
    /// Longer than a word or a short phrase is no dictionary entry: the iOS reader's limit
    /// (`AIWordLookup.maximumCharacters`).
    private static let dictionaryTermLength = 20

    /// The selection as text to copy, look up or search for.
    var selectedText: String? {
        guard let selection, let chapter = chapter(selection.spineIndex) else { return nil }
        return chapter.copied(selection.range)
    }

    /// The selection when it is short enough for the dictionary.
    var dictionaryTerm: String? {
        guard let term = selectedText?.trimmingCharacters(in: .whitespacesAndNewlines), !term.isEmpty,
              term.count <= Self.dictionaryTermLength, !term.contains(where: \.isNewline) else { return nil }
        return term
    }

    /// The highlight or underline that covers the selection.
    var selectedAnnotation: Bookmark? {
        selection.flatMap { marks?.annotation(covering: $0) }
    }

    func copySelection() {
        guard let selectedText else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(selectedText, forType: .string)
    }

    /// Highlights or underlines the selection, or changes how the highlight it stands for looks.
    func annotateSelection(style: AnnotationStyle, color: AnnotationColor) {
        guard let marks, let selection, let chapter = chapter(selection.spineIndex) else { return }
        marks.annotate(selection, style: style, color: color, chapterTitle: chapterTitle(at: selection.start),
                       excerpt: chapter.text.substring(with: selection.range))
        self.selection = nil
    }

    /// Writing notes needs Pro, by the iOS reader's rule.
    var allowsNoteEditing: Bool { ReaderPremiumVisibilityPolicy(isProActive: pro.isProActive).allowsParagraphNoteEditing }

    /// Whether the note on `mark` opens. Without Pro one already written still does, to be read, and
    /// a new one asks for Pro instead (iOS: `ReaderView.openNoteEditor`).
    private func opensNote(on mark: Bookmark?) -> Bool {
        if allowsNoteEditing || mark?.hasNote == true { return true }
        sheet = .pro(.paragraphNote)
        return false
    }

    /// Opens the note on the selection. Text not highlighted yet is highlighted in yellow first,
    /// as on iOS: a note belongs to a highlight.
    func writeNoteOnSelection() {
        guard let marks, let selection else { return }
        let highlight = marks.annotation(covering: selection)
        guard opensNote(on: highlight) else { return }
        if highlight == nil { annotateSelection(style: .highlight, color: .yellow) }
        guard let mark = marks.annotation(covering: selection) else { return }
        self.selection = nil
        showNote(on: mark)
    }

    /// Opens the note on `mark`, beside its text on the pages shown.
    func showNote(on mark: Bookmark) {
        guard let anchor = textView?.rects(of: mark.textRange).last else { return }
        openNote = MacReaderNote(mark: mark, anchor: anchor, isEditable: allowsNoteEditing)
    }

    /// Goes to `mark` and opens its note there.
    func editNote(on mark: Bookmark) {
        guard opensNote(on: mark) else { return }
        rememberPlace(leavingFor: mark.position)
        Task {
            await open(mark.position)
            showNote(on: mark)
        }
    }

    /// Writes a note that closed. One left empty leaves its highlight without a note.
    func write(_ note: MacReaderNote) {
        let text = note.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard note.isEditable, text != note.mark.note else { return }
        marks?.setNote(text, on: note.mark)
    }

    /// Deletes a bookmark or a highlight. One with a note asks what goes with it first.
    func delete(_ mark: Bookmark) {
        if mark.hasNote {
            annotationToDelete = mark
        } else {
            marks?.remove(mark)
        }
    }

    /// 訂閱 Pro 繼續編輯筆記, under a note open to read.
    func askForProToEditNote() {
        openNote = nil
        sheet = .pro(.paragraphNote)
    }

    /// Deletes the open note, once the reader says whether its highlight goes too.
    func deleteOpenNote() {
        guard let mark = openNote?.mark else { return }
        openNote = nil
        annotationToDelete = mark
    }
}

// MARK: - Going to a place and back

extension MacReaderSession {
    /// How many page turns 返回 stays on the page for.
    private static let returnLasts = 3

    /// How far into the book `place` is, as the page's footer says it. Nil until the book is open.
    func progressText(at place: CoreTextReadingPosition) -> String? {
        engine?.totalProgress(forSpine: place.spineIndex, charOffset: place.charOffset)
            .formatted(.percent.precision(.fractionLength(0)))
    }

    /// Opens `panel` under its button, or closes it.
    func toggle(_ panel: MacReaderPanel) {
        openPanel = openPanel == panel ? nil : panel
    }

    /// Goes to `place`, picked from a list. 返回 leads back to where the reader was.
    func jump(to place: CoreTextReadingPosition) {
        rememberPlace(leavingFor: place)
        Task { await open(place) }
    }

    /// Keeps the reader's place for 返回, unless the pages shown already hold `place`.
    private func rememberPlace(leavingFor place: CoreTextReadingPosition) {
        guard engine != nil, shownRange?.contains(place) != true else { return }
        returnPlaces.append(position)
        turnsShowingReturn = Self.returnLasts
    }

    /// 返回: the place the last jump left. One the reader has already turned back to is passed over.
    func goBack() {
        var left = returnPlaces.popLast()
        while let place = left, shownRange?.contains(place) == true { left = returnPlaces.popLast() }
        guard let place = left else {
            turnsShowingReturn = 0
            return
        }
        turnsShowingReturn = returnPlaces.isEmpty ? 0 : Self.returnLasts
        Task { await open(place) }
    }
}

// MARK: - 書內搜尋

extension MacReaderSession {
    /// Per book, under the iOS reader's key: each book offers its own recent searches.
    var searchHistoryKey: String { "yd_reader_search_history_\(bookID)" }

    /// Searches the whole book for `text`, reading each chapter from the book's file.
    func runSearch(_ text: String) {
        guard let content else { return }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        let defaults = UserDefaults.standard
        let recent = defaults.string(forKey: searchHistoryKey).flatMap(RecentSearchQueries.init(rawValue:)) ?? RecentSearchQueries()
        defaults.set(recent.recording(words).rawValue, forKey: searchHistoryKey)
        // The result on the page belongs to the search before.
        endSearchStepping()
        search.search(words, chapterTitles: chapterTitles.map { $0.converted(to: style.input.textConversion) },
                      signature: searchSignature) { index, appliesRules in
            await content.text.localChapterText(at: index, applyingReplaceRules: appliesRules)
        }
    }

    /// What the results were found in: they are searched again when any of it changes (換源, 繁簡轉換,
    /// 替換規則).
    private var searchSignature: ReaderBookSearchSession.ContentSignature {
        .init(source: sourceIdentity, conversion: style.input.textConversion, rulesRevision: ReplaceRuleStore.shared.revision)
    }

    /// The book, its source and its chapters.
    var sourceIdentity: ReaderAISourceIdentity {
        let book = book
        return ReaderAISourceIdentity(bookID: record?.bookID ?? Self.fileID, sourceID: book?.bookSourceId,
                                      source: book?.source ?? bookID, chapters: chapters)
    }

    /// Stands for a file outside the library, which has no record.
    private static let fileID = UUID()

    /// Goes to result `index` and washes it on the page. The first result gone to leaves a 返回.
    func openSearchHit(at index: Int) {
        guard let engine, let content, search.hits.indices.contains(index) else { return }
        let hit = search.hits[index]
        let isFirst = !search.isNavigating
        search.select(index, from: position)
        if openPanel == .search { openPanel = nil }
        searchJump?.cancel()
        searchJump = Task {
            let located = await search.locate(
                hit,
                loadSource: { await content.text.localChapterText(at: $0, applyingReplaceRules: $1) },
                loadLaidOut: { spine in
                    guard await engine.preloadChapter(at: spine).isReady else { return nil }
                    return engine.chapterText(forSpine: spine)
                }
            )
            guard !Task.isCancelled, !isClosed, search.currentHit == hit else { return }
            // Not found where the page has it: the chapter still opens, with nothing washed, as on
            // iOS (`ReaderView.openBookSearchHit`).
            if located == nil {
                AppLogger.render("書內搜尋 hit not located spine=\(hit.chapterIndex) range=\(hit.range)")
            }
            searchHit = located.map { MacReaderTextRange(spineIndex: hit.chapterIndex, range: $0.range) }
            let place = searchHit?.start ?? .chapterStart(hit.chapterIndex)
            if isFirst { rememberPlace(leavingFor: place) }
            await open(place)
        }
    }

    /// The next result, or the one before.
    func stepSearch(by offset: Int) {
        guard !search.hits.isEmpty else { return }
        // A search nothing was picked from yet starts at its first result, or its last.
        let index = search.isNavigating ? search.hitIndex(offsetBy: offset) : offset > 0 ? 0 : search.hits.count - 1
        if let index { openSearchHit(at: index) }
    }

    /// Leaves the results: the page stays, without the search colour.
    func endSearchStepping() {
        searchJump?.cancel()
        searchHit = nil
        search.endNavigation()
    }
}
