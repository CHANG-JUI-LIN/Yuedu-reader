//
//  MacReaderAssistant.swift
//  Yuedu Mac
//

import Foundation
import Observation
import SwiftUI

/// AI over the open book: the book's text as the assistant, 多角色朗讀 and a citation read it, taken
/// once and kept until the book, its source or 替換規則 change. What it takes and what counts as read
/// follow the iOS reader (`ReaderView.gatherAIBookText`, `aiBookAdapter`).
@MainActor
@Observable
final class MacReaderAssistant {
    /// What the assistant was opened on: a selection, or nothing.
    var launch: AIReadingLaunch?
    /// Why a citation could not be gone to.
    var citationError: String?

    private var prepared: AIBookContentAdapter?
    @ObservationIgnored private var preparedIdentity: ReaderAISourceIdentity?
    @ObservationIgnored private var gathering: Task<Void, Never>?
    @ObservationIgnored private var citation: Task<Void, Never>?
    @ObservationIgnored private unowned let reader: MacReaderSession

    init(reader: MacReaderSession) { self.reader = reader }

    /// The book's text is taken, and is still this book's.
    var isPrepared: Bool { prepared != nil && preparedIdentity == reader.sourceIdentity }

    /// The book's text up to where the reader is.
    func adapter() -> AIBookContentAdapter {
        let place = reader.position
        let snapshot = reader.sourceIdentity.presentationAdapter(prepared: prepared, identity: preparedIdentity)
        let reading = snapshot.atReadingPosition(spine: place.spineIndex, renderedOffset: place.charOffset,
                                                 renderedText: reader.engine?.chapterText(forSpine: place.spineIndex))
        // The text the reader selected may end past the page's first line; what follows it is still
        // unread.
        guard let selected = launch?.selection, snapshot.chunkSections.indices.contains(selected.spineIndex),
              selected.validated(in: reading, boundary: reading.boundary(wholeBook: true)) else { return reading }
        let boundary = reading.boundary(), end = NSMaxRange(selected.range)
        guard selected.spineIndex > boundary.spineIndex
                || (selected.spineIndex == boundary.spineIndex && end > boundary.utf16Offset) else { return reading }
        return reading.atReadingPosition(spine: selected.spineIndex, renderedOffset: end,
                                         renderedText: snapshot.chunkSections[selected.spineIndex].text)
    }

    /// How far the reader is, on the scale of the text's parts: the ceiling for spoilers.
    var progress: Double { adapter().progress(forSpine: reader.position.spineIndex, charOffset: reader.position.charOffset) }

    /// Takes the book's text, once: whoever asks meanwhile waits for the same.
    func prepare() async {
        if isPrepared { return }
        if gathering == nil {
            gathering = Task {
                await gather()
                gathering = nil
            }
        }
        await gathering?.value
    }

    /// The book's text changed: 替換規則, 繁簡轉換, a chapter that arrived. It is taken again when next
    /// asked for, or now while something shows it.
    func textChanged() {
        guard prepared != nil || gathering != nil else { return }
        gathering?.cancel()
        gathering = nil
        prepared = nil
        if reader.sheet?.readsWholeText == true || reader.openPanel == .narration { Task { await prepare() } }
    }

    /// The assistant fetched chapters it needed.
    func take(_ source: AIBookContentAdapter) {
        guard source.chunkBookID == reader.sourceIdentity.bookID else { return }
        prepared = source
        preparedIdentity = reader.sourceIdentity
    }

    private func gather() async {
        guard let content = reader.content else { return }
        let started = Date()
        let identity = reader.sourceIdentity
        let conversion = reader.style.input.textConversion
        var texts: [Int: String] = [:]
        var statuses: [Int: AISourceManifest.Availability] = [:]
        for index in identity.chapters.indices {
            guard !Task.isCancelled else { return }
            let chapter = await content.text.localChapterText(at: index, applyingReplaceRules: true)
            // A quote is found again in the text on the page, so it has the page's characters.
            texts[index] = chapter.text?.converted(to: conversion)
            statuses[index] = chapter.status
        }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let rules = AISourceManifest.digest(try encoder.encode(ReplaceRuleStore.shared.rules))
            let source = try await AIBookContentAdapter.prepare(
                bookID: identity.bookID, chapters: identity.chapters,
                transformationVersion: "chapterPlainText.v1@rules:" + rules + "@conversion:" + conversion.rawValue,
                missingStatus: statuses, acquisitionMilliseconds: Date().timeIntervalSince(started) * 1000, texts: texts)
            guard !Task.isCancelled, identity == reader.sourceIdentity else { return }
            prepared = source
            preparedIdentity = identity
            launch = launch?.resolvingSelection(in: source)
            AIAssistantService.shared.activate(adapter())
        } catch is CancellationError {
        } catch {
            AppLogger.error("AI source snapshot preparation failed", error: error)
        }
    }

    /// Goes to the passage the assistant quotes, once it is found on the page as quoted.
    func open(_ quoted: LLMCitation, boundary: AIReadingBoundary) {
        citation?.cancel()
        let source = prepared ?? adapter()
        let identity = reader.sourceIdentity
        citation = Task {
            do {
                let offset = try await AIReadingContentService.citationOffset(quoted, source: source, boundary: boundary, renderer: reader)
                guard !Task.isCancelled, identity == reader.sourceIdentity else { return }
                reader.sheet = nil
                reader.jump(to: CoreTextReadingPosition(spineIndex: quoted.spineIndex, charOffset: offset))
            } catch is CancellationError {
            } catch {
                guard identity == reader.sourceIdentity else { return }
                citationError = error.localizedDescription
            }
        }
    }
}

extension MacReaderSession: ReaderChapterTextProviding {
    func localChapterText(at index: Int, applyingReplaceRules: Bool) async -> AILocalChapterText {
        guard let content else { return AILocalChapterText(text: nil, status: .extractionFailed) }
        return await content.text.localChapterText(at: index, applyingReplaceRules: applyingReplaceRules)
    }

    func laidOutChapterText(at index: Int) async -> String? {
        guard let engine, await engine.preloadChapter(at: index).isReady else { return nil }
        return engine.chapterText(forSpine: index)
    }
}

// MARK: - What the reader asks of a selection

extension MacReaderSession {
    /// AI needs Pro, by the iOS reader's rule: without it its items are left out of the menus.
    var allowsAI: Bool { ReaderPremiumVisibilityPolicy(isProActive: pro.isProActive).allowsAI }

    /// The AI items the selection's menu has.
    var selectionActions: [AIReadingAction] {
        guard allowsAI, record != nil, let selectedText else { return [] }
        return AIReadingAction.selectionMenu(for: selectedText)
    }

    /// AI on the selection: 查詞 on a card of its own, the others in the assistant.
    func ask(_ action: AIReadingAction) {
        guard let selection, let bookID = record?.bookID, let chapter = engine?.chapterText(forSpine: selection.spineIndex),
              NSMaxRange(selection.range) <= (chapter as NSString).length else { return }
        let text = (chapter as NSString).substring(with: selection.range)
        // 查詞's 繼續問 AI goes on as 解釋 of the same selection.
        let launch = AIReadingLaunch(action: action == .lookup ? .explain : action,
                                     selection: .init(bookID: bookID, spineIndex: selection.spineIndex, range: selection.range, text: text),
                                     renderedChapterText: chapter)
        if action == .lookup {
            assistant.launch = launch
            sheet = .wordLookup(term: text, context: AIWordLookup.context(in: chapter, range: selection.range))
        } else {
            openAssistant(launch)
        }
    }

    /// AI 助手, on nothing in particular or on `launch`.
    func openAssistant(_ launch: AIReadingLaunch?) {
        guard allowsAI else {
            sheet = .pro(.aiReading)
            return
        }
        assistant.launch = launch
        sheet = .assistant
    }

    /// The reader's own dictionaries (字典規則) on the selection.
    func lookUpInDictionaries() {
        guard let dictionaryTerm else { return }
        sheet = .dictionary(term: dictionaryTerm)
    }
}

/// AI 助手 for the open book, on the iPhone's own page.
struct MacReaderAssistantSheet: View {
    let reader: MacReaderSession
    @EnvironmentObject private var library: BookStore

    var body: some View {
        @Bindable var assistant = reader.assistant
        let identity = reader.sourceIdentity
        let book = reader.book
        let conversion = reader.style.input.textConversion
        AIAssistantPanelView(
            bookID: identity.bookID, bookTitle: reader.title, adapter: assistant.adapter(), progress: assistant.progress,
            onOpenCitation: { assistant.open($0, boundary: $1) },
            launch: assistant.launch, sourceIdentity: identity.context, isSourceReady: assistant.isPrepared,
            prepareContent: { context in
                guard identity == reader.sourceIdentity else { throw CancellationError() }
                let content = try await AIReadingContentService.prepare(context, book: book, chapters: identity.chapters,
                                                                        renderer: reader, store: library, conversion: conversion)
                guard identity == reader.sourceIdentity else { throw CancellationError() }
                return content
            },
            onSourcePrepared: { source in
                if identity == reader.sourceIdentity { assistant.take(source) }
            },
            bookAnnotations: { (reader.book?.bookmarks ?? []).compactMap { AIReaderAnnotation($0, bookTitle: nil) } },
            libraryAnnotations: { [library] in
                library.books.filter { $0.id != identity.bookID }.flatMap { other in
                    other.bookmarks.compactMap { AIReaderAnnotation($0, bookTitle: other.title) }
                }
            }
        )
        .task { await assistant.prepare() }
        .alert(localized("引用定位未驗證"),
               isPresented: Binding(get: { assistant.citationError != nil }, set: { if !$0 { assistant.citationError = nil } })) {
            Button(localized("確定"), role: .cancel) { assistant.citationError = nil }
        } message: {
            Text(assistant.citationError ?? "")
        }
        .frame(minWidth: DSLayout.macSheetSize.width, minHeight: DSLayout.macSheetSize.height)
    }
}
