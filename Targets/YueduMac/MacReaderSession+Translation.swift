//
//  MacReaderSession+Translation.swift
//  Yuedu Mac
//

import Combine
import SwiftUI

// MARK: - 整章翻譯

/// What is translated and when follows the iOS reader (`ReaderView+Translation`): the chapter being
/// read, then the one after it, each laid out again as its translations arrive.
extension MacReaderSession {
    /// What the pages are laid out with: the book's own choice, or nothing without Pro. The choice is
    /// kept for when Pro is back.
    var shownTranslation: ReaderTranslationPresentation { allowsAI ? translation : .off }

    /// Takes the book's choice, and hears of translations as they arrive.
    func followTranslation() {
        guard let bookID = record?.bookID else { return }
        translation = ReaderTranslationSettingsStore.presentation(for: bookID)
        AIChapterTranslationService.shared.updates.filter { $0.book == bookID }.sink { [weak self] chapter in
            Task { @MainActor in await self?.translationArrived(for: chapter) }
        }.store(in: &subscriptions)
    }

    /// The reader chose another way to show translations, or another language.
    func setTranslation(_ new: ReaderTranslationPresentation) {
        guard let bookID = record?.bookID, new != translation else { return }
        let old = translation
        translation = new
        ReaderTranslationSettingsStore.setPresentation(new, for: bookID)
        // Nothing more is asked, or paid, for a language the reader has left.
        if !new.isActive || old.language != new.language { AIChapterTranslationService.shared.cancel(book: bookID) }
        Task {
            await layOutIfNeeded()
            translateShownChapter()
        }
    }

    /// Pro started or lapsed.
    func aiAccessChanged() {
        if !allowsAI, let bookID = record?.bookID { AIChapterTranslationService.shared.cancel(book: bookID) }
        guard translation.isActive else { return }
        Task {
            await layOutIfNeeded()
            translateShownChapter()
        }
    }

    /// Asks for what the chapter being read still lacks. A run that failed waits for the reader to try
    /// again from the sheet.
    func translateShownChapter(tryingAgain: Bool = false) {
        guard shownTranslation.isActive else { return }
        translate(position.spineIndex, from: position.charOffset, tryingAgain: tryingAgain)
    }

    private func translate(_ spine: Int, from offset: Int, tryingAgain: Bool = false) {
        guard let bookID = record?.bookID else { return }
        let service = AIChapterTranslationService.shared
        let chapter = AIChapterTranslationService.Chapter(book: bookID, spine: spine, language: translation.language)
        guard tryingAgain || service.runs[chapter] == nil, let source = translationSource(of: spine, from: offset) else { return }
        service.translate(chapter, text: source.text, readingOffset: source.readingOffset, bookTitle: title)
    }

    /// The text chapter `spine` is translated from, once it is laid out.
    private func translationSource(of spine: Int, from offset: Int) -> (text: String, readingOffset: Int)? {
        guard let source = engine?.chapterTranslationText(forSpine: spine, readingOffset: offset), !source.text.isEmpty else { return nil }
        return source
    }

    var shownChapterTranslationText: String? { translationSource(of: position.spineIndex, from: 0)?.text }

    private func translationArrived(for chapter: AIChapterTranslationService.Chapter) async {
        guard !isClosed, let engine, shownTranslation.isActive, chapter.language == translation.language else { return }
        await engine.notifyChapterDataChanged(at: chapter.spine)
        await strip?.refresh()
        guard !isClosed, AIChapterTranslationService.shared.runs[chapter] == .finished, chapter.spine == position.spineIndex,
              chapterTitles.indices.contains(chapter.spine + 1) else { return }
        translate(chapter.spine + 1, from: 0)
    }
}

/// 整章翻譯 for the open book, on the iPhone's own page.
struct MacReaderTranslationSheet: View {
    let reader: MacReaderSession

    var body: some View {
        if let bookID = reader.record?.bookID {
            ReaderTranslationSheet(
                presentation: Binding(get: { reader.translation }, set: { reader.setTranslation($0) }),
                bookID: bookID, chapter: reader.position.spineIndex, chapterText: reader.shownChapterTranslationText,
                onTranslateChapter: { reader.translateShownChapter(tryingAgain: true) }
            )
            .frame(minWidth: DSLayout.macSheetSize.width, minHeight: DSLayout.macSheetSize.height)
        }
    }
}
