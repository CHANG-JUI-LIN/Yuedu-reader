//
//  MacReaderNarrator.swift
//  Yuedu Mac
//

import AppKit
import Combine
import Observation
import YueduCoreText

/// 語音朗讀 of an open book: which chapter is read, the next one readied while it plays, the pages
/// kept on the sentence being spoken, and 多角色朗讀's voices. What is read and when follows the iOS
/// reader (`ReaderView+SourceChange`, `ReaderView+TTSDialogue`); the speaking itself is
/// `TTSCoordinator`'s.
///
/// Narration has no text of its own: each chapter comes from the reader's engine. A window closed
/// while its book is read aloud leaves its reader working behind it (`goOnWithoutWindow`), until the
/// narration stops or the book is opened again and its new reader takes the narration over.
@MainActor
@Observable
final class MacReaderNarrator {
    @ObservationIgnored let tts: TTSCoordinator
    private(set) var state = TTSPlaybackState.stopped
    /// The sentence being spoken, in its chapter's text.
    private(set) var spoken: MacReaderTextRange?
    /// The pages go where the narration goes. The reader who turns elsewhere is left there.
    private(set) var isFollowed = true
    /// The chapter being read aloud; the one before it until a chapter still being readied starts.
    private(set) var chapter: Int?
    /// What 多角色朗讀's page is made from.
    private(set) var cast = TTSRoleCastContext.empty

    @ObservationIgnored private unowned let reader: MacReaderSession
    @ObservationIgnored private let bookID: UUID
    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []
    /// The chapter being readied to be read, from the start or at the end of the one before.
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private var startsAsked = 0
    /// Turns to the whole chapter's analysis once it is there.
    @ObservationIgnored private var switching: Task<Void, Never>?
    @ObservationIgnored private var tookOver = false

    init?(reader: MacReaderSession) {
        guard let bookID = reader.record?.bookID else { return nil }
        self.reader = reader
        self.bookID = bookID
        let held = NowPlayingHub.shared.narrationToTakeOver(forBook: bookID)
        tookOver = held != nil
        tts = held ?? TTSCoordinator()
    }

    var isActive: Bool { state != .stopped }

    /// The reader opened its book: the narration is this reader's from here, and one that went on
    /// without a window is found again on the page.
    func begin() {
        guard subscriptions.isEmpty else { return }
        tts.narrationBookID = bookID
        tts.showsGlobalFloatingPlayer = true
        tts.nextChapterLoadingStatusTitle = localized("正在載入下一章…")
        if tookOver {
            NowPlayingHub.shared.takeOverHeldNarration(tts)
            Self.letGoOfHolder(of: bookID)
        }
        tts.onNextNarrationUnit = { [weak self] in self?.advance() ?? .finished }
        tts.onWillResume = { [weak self] in self?.goToSpoken() }
        tts.onNextTrackRequested = { [weak self] in self?.readChapter(by: 1) ?? false }
        tts.onPreviousTrackRequested = { [weak self] in self?.readChapter(by: -1) ?? false }
        tts.onStop = { [weak self] in self?.stopped() }
        // `@Published` sends a value before it is in place: each is read a turn later.
        tts.$playbackState.receive(on: DispatchQueue.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.stateChanged() }
        }.store(in: &subscriptions)
        tts.$currentSegmentNarrationRange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.sentenceChanged() }
        }.store(in: &subscriptions)
        tts.$errorMessage.compactMap { $0 }.receive(on: DispatchQueue.main).sink { [weak self] _ in
            // The panel says what went wrong.
            MainActor.assumeIsolated { self?.reader.openPanel = .narration }
        }.store(in: &subscriptions)
        guard tookOver, tts.playbackState != .stopped, let chapter = tts.narrationChapterIndex else { return }
        tookOver = false
        self.chapter = chapter
        stateChanged()
        // The reader it is taken from readied what comes next in an engine of its own.
        if tts.isWaitingForNextChapter, let pending = tts.pendingNarrationChapterIndex {
            supply(pending)
        } else {
            readyNext(after: chapter)
        }
        Task {
            await reader.showSpoken(place(ofSpoken: tts.currentSegmentNarrationRange) ?? .chapterStart(chapter))
            sentenceChanged()
        }
    }

    // MARK: - Leaving

    /// The window closed while the book is read aloud.
    /// - Returns: false with nothing being read: there is nothing to go on with.
    func goOnWithoutWindow() -> Bool {
        guard tts.playbackState != .stopped else {
            tts.clearReaderCallbacks()
            subscriptions.removeAll()
            return false
        }
        // The callbacks now keep the reader; the hub lets go of them when the narration stops.
        let reader = reader
        tts.onNextNarrationUnit = { reader.narrator?.advance() ?? .finished }
        tts.onWillResume = nil
        tts.onNextTrackRequested = { reader.narrator?.readChapter(by: 1) ?? false }
        tts.onPreviousTrackRequested = { reader.narrator?.readChapter(by: -1) ?? false }
        tts.$playbackState.filter { $0 == .stopped }.receive(on: DispatchQueue.main).first().sink { _ in
            MainActor.assumeIsolated { reader.letGo() }
        }.store(in: &subscriptions)
        NowPlayingHub.shared.holdNarrationPastReader(tts)
        Self.withoutWindow = reader
        return true
    }

    /// The reader whose narration goes on without a window. One at most: another narration stops it.
    private static var withoutWindow: MacReaderSession?

    /// The book's new reader has its narration: the one that went on with it is done.
    private static func letGoOfHolder(of bookID: UUID) {
        guard let last = withoutWindow, last.record?.bookID == bookID else { return }
        last.letGo()
    }

    /// The book a narration reads now, for what stands outside its window.
    static var bookBeingRead: UUID? { reading?.isActive == true ? reading?.bookID : nil }
    private static weak var reading: MacReaderNarrator?

    /// The book is being deleted.
    static func stopNarration(of bookID: String) {
        if let last = withoutWindow, last.bookID == bookID { last.narrator?.stop() }
    }

    func end() {
        starting?.cancel()
        switching?.cancel()
        subscriptions.removeAll()
        if Self.withoutWindow === reader { Self.withoutWindow = nil }
    }

    // MARK: - Controls

    /// 朗讀: starts at the page shown, or pauses and goes on.
    func playOrPause() {
        switch tts.playbackState {
        case .playing:
            starting?.cancel()
            tts.pause()
        case .paused:
            starting?.cancel()
            tts.setPreparationNotice(nil)
            tts.resume()
        case .stopped:
            if starting != nil {
                // Pressed again while the chapter is readied.
                starting?.cancel()
                starting = nil
                tts.setPreparationNotice(nil)
            } else {
                read(reader.position)
            }
        }
    }

    func stop() {
        starting?.cancel()
        starting = nil
        tts.setPreparationNotice(nil)
        tts.stop(reason: "stop")
    }

    var hasNextChapter: Bool { chapter(from: chapter ?? reader.position.spineIndex, by: 1) != nil }

    /// The next chapter (1) or the one before (-1).
    @discardableResult
    func readChapter(by step: Int) -> Bool {
        guard let target = chapter(from: chapter ?? reader.position.spineIndex, by: step) else { return false }
        read(.chapterStart(target))
        return true
    }

    /// 原進度: back to what is being read aloud.
    func goToSpoken() {
        guard let start = spoken?.start ?? chapter.map(CoreTextReadingPosition.chapterStart) else { return }
        isFollowed = true
        Task { await reader.showSpoken(start) }
    }

    /// The pages show something else now.
    func pagesChanged() {
        guard isActive, let spoken else { return }
        isFollowed = reader.shows(spoken.start)
    }

    /// The reader went to a place of their own.
    func readerLeft() {
        if isActive { isFollowed = false }
    }

    // MARK: - Reading a chapter

    /// Reads from `place` on, in place of what is being read. A 卷 heading has nothing to read: the
    /// chapter after it is.
    func read(_ place: CoreTextReadingPosition) {
        switching?.cancel()
        var place = place
        if isHeading(place.spineIndex) {
            guard let next = chapter(from: place.spineIndex, by: 1) else { return }
            place = .chapterStart(next)
        }
        let isPlaying = tts.playbackState == .playing
        ready { [self] in
            guard let narration = await narration(of: place.spineIndex, while: { !Task.isCancelled }) else { return }
            await start(narration, at: place, pausing: isPlaying)
        }
    }

    /// Readies a chapter in place of the one being readied.
    private func ready(_ work: @escaping @MainActor () async -> Void) {
        starting?.cancel()
        startsAsked += 1
        let request = startsAsked
        starting = Task {
            await work()
            if request == startsAsked { starting = nil }
        }
    }

    private func start(_ narration: TTSNarrationUnit, at place: CoreTextReadingPosition, pausing: Bool) async {
        let chapter = place.spineIndex
        let from = narration.sourceOffsets?.narrationOffset(forSourceOffset: place.charOffset) ?? 0
        // 多角色朗讀 with AI: what is read first is analysed before it is read, so its first line has
        // the right voice; the rest of the chapter meanwhile.
        var speakers: Speakers = .fromProse
        var whole: AIDialogueCastService.Request?
        if let request = dialogueRequest(chapter: chapter, text: narration.text) {
            switch AIDialogueCastService.shared.readiness(request) {
            case .ready(let dialogue): speakers = .analysed(dialogue)
            case .needsAnalysis:
                if pausing { tts.pause() }
                announcePreparing()
                speakers = await openingSpeakers(request, from: from)
                if case .opening = speakers { whole = request }
            case .unavailable: break
            }
        }
        guard !Task.isCancelled else { return }
        tts.setPreparationNotice(nil)
        let length = (narration.text as NSString).length
        let cut = from > 0 && from < length ? from : 0
        let text = (narration.text as NSString).substring(from: cut)
        let hints = narration.pronunciationHints.compactMap { hint -> TTSPronunciationHint? in
            guard hint.range.location >= cut else { return nil }
            return hint.rebased(to: NSRange(location: hint.range.location - cut, length: hint.range.length))
        }
        let title = chapterTitle(chapter)
        let book = reader.book
        let started = tts.speak(
            text: text, title: title, bookTitle: reader.title.isEmpty ? title : reader.title,
            author: book?.author ?? "", artwork: BookCoverLoader.localImage(filename: book?.coverImagePath),
            pronunciationHints: hints, speakerAttributions: attributions(speakers, from: cut, text: text),
            commit: {
                tts.narrationOffsets = narration.sourceOffsets?.droppingNarrationPrefix(cut)
                tts.pendingNarrationChapterIndex = nil
                entered(chapter)
                isFollowed = true
                refreshCast(text)
            }
        )
        guard started else { return }
        await reader.showSpoken(place)
        if let whole { switchToWholeChapter(whole, chapter: chapter) }
        tts.refreshNowPlayingForSystemSurfaces()
    }

    private func entered(_ chapter: Int) {
        self.chapter = chapter
        tts.narrationChapterIndex = chapter
        readyNext(after: chapter)
    }

    /// The chapter read aloud ended: what comes next, at once when it is there.
    private func advance() -> TTSNextUnitOutcome {
        guard let current = chapter ?? tts.narrationChapterIndex, let next = chapter(from: current, by: 1) else { return .finished }
        if var narration = laidOutNarration(of: next), let speakers = readySpeakers(chapter: next, text: narration.text) {
            narration.speakerAttributions = attributions(speakers, from: 0, text: narration.text)
            enterNext(next, narration)
            return .ready(narration)
        }
        supply(next)
        return .waiting
    }

    /// Readies `next` while the narration waits for it.
    private func supply(_ next: Int) {
        tts.pendingNarrationChapterIndex = next
        ready { [self] in
            guard var narration = await narration(of: next, while: { [tts] in !Task.isCancelled && tts.isWaitingForNextChapter }) else {
                if !Task.isCancelled { tts.abortWaitingForNextChapter(reason: "no text in chapter \(next)") }
                return
            }
            if readySpeakers(chapter: next, text: narration.text) == nil,
               let request = dialogueRequest(chapter: next, text: narration.text) {
                announcePreparing()
                await analyse(request)
                tts.setPreparationNotice(nil)
            }
            guard !Task.isCancelled, tts.isWaitingForNextChapter, tts.pendingNarrationChapterIndex == next else { return }
            narration.speakerAttributions = attributions(readySpeakers(chapter: next, text: narration.text) ?? .fromProse,
                                                         from: 0, text: narration.text)
            enterNext(next, narration)
            tts.supplyPendingNarration(narration, chapterTitle: chapterTitle(next))
        }
    }

    private func enterNext(_ next: Int, _ narration: TTSNarrationUnit) {
        switching?.cancel()
        tts.narrationOffsets = narration.sourceOffsets
        tts.pendingNarrationChapterIndex = nil
        entered(next)
        tts.updateNowPlayingChapter(title: chapterTitle(next), text: narration.text)
        refreshCast(narration.text)
        if isFollowed { Task { await reader.showSpoken(.chapterStart(next)) } }
    }

    /// Fetches and lays out the chapter after `chapter` while it is read: with the screen locked
    /// nothing else would.
    private func readyNext(after chapter: Int) {
        guard let next = self.chapter(from: chapter, by: 1) else { return }
        Task {
            guard await lay(out: next), let narration = laidOutNarration(of: next),
                  let request = dialogueRequest(chapter: next, text: narration.text) else { return }
            AIDialogueCastService.shared.prefetch(request, knownAliases: aliases)
        }
    }

    // MARK: - A chapter's text

    /// What chapter `spine` says, once it is fetched and laid out. Nil when it does not come, which is
    /// said, or when it is no longer `wanted`.
    private func narration(of spine: Int, while wanted: () -> Bool) async -> TTSNarrationUnit? {
        if let narration = laidOutNarration(of: spine) { return narration }
        let isThere = await lay(out: spine)
        guard wanted() else { return nil }
        if isThere, let narration = laidOutNarration(of: spine) { return narration }
        AppLogger.anomaly(localized("聽書取不到章節文字而停止"), category: .tts,
                          detail: "chapter=\(spine)\nlaidOut=\(isThere)\nfailure=\(reader.online?.failure(of: spine) ?? "-")")
        return nil
    }

    private func lay(out spine: Int) async -> Bool {
        guard let engine = reader.engine else { return false }
        if let online = reader.online, await !online.bring(spine) { return false }
        return await engine.preloadChapter(at: spine).isReady
    }

    private func laidOutNarration(of spine: Int) -> TTSNarrationUnit? {
        guard let engine = reader.engine, let text = engine.chapterText(forSpine: spine) else { return nil }
        let (narration, offsets) = TTSNarrationOffsetMap.breakingParagraphs(
            text, paragraphRanges: engine.chapterParagraphRanges(forSpine: spine))
        guard !narration.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let publication = reader.content?.publication
        return TTSNarrationUnit(
            text: narration,
            pronunciationHints: TTSPronunciationAnnotator.hints(
                in: narration,
                authoredHints: engine.chapterPronunciationHints(forSpine: spine)
                    .map { $0.rebased(to: offsets.narrationRange(forSourceRange: $0.range)) },
                lexicons: publication?.pronunciationLexicons ?? [], bookLanguage: publication?.language),
            sourceOffsets: offsets
        )
    }

    /// A 卷 heading: it has a page and nothing to read.
    private func isHeading(_ spine: Int) -> Bool {
        guard let chapters = reader.book?.onlineChapters, chapters.indices.contains(spine) else { return false }
        return chapters[spine].shouldRenderAsVolumeSeparator
    }

    private func chapter(from spine: Int, by step: Int) -> Int? {
        var next = spine + step
        while reader.chapterTitles.indices.contains(next) {
            if !isHeading(next) { return next }
            next += step
        }
        return nil
    }

    private func chapterTitle(_ spine: Int) -> String { reader.chapterTitle(at: .chapterStart(spine)) }

    var chapterTitle: String { chapterTitle(chapter ?? reader.position.spineIndex) }

    // MARK: - Following

    private func stateChanged() {
        state = tts.playbackState
        if state == .stopped { stopped() } else { Self.reading = self }
    }

    private func stopped() {
        switching?.cancel()
        tts.narrationChapterIndex = nil
        tts.narrationOffsets = nil
        tts.pendingNarrationChapterIndex = nil
        chapter = nil
        spoken = nil
        isFollowed = true
        state = tts.playbackState
    }

    private func place(ofSpoken range: NSRange?) -> CoreTextReadingPosition? {
        guard let range, let offsets = tts.narrationOffsets, let chapter = tts.narrationChapterIndex else { return nil }
        return CoreTextReadingPosition(spineIndex: chapter, charOffset: offsets.sourceOffset(forNarrationOffset: range.location))
    }

    private func sentenceChanged() {
        guard let range = tts.currentSegmentNarrationRange, range.length > 0, let offsets = tts.narrationOffsets,
              let start = place(ofSpoken: range) else {
            spoken = nil
            return
        }
        let end = offsets.sourceOffset(forNarrationOffset: NSMaxRange(range) - 1) + 1
        spoken = MacReaderTextRange(spineIndex: start.spineIndex,
                                    range: NSRange(location: start.charOffset, length: max(1, end - start.charOffset)))
        if isFollowed, tts.playbackState == .playing { Task { await reader.showSpoken(start) } }
    }
}

// MARK: - 多角色朗讀

extension MacReaderNarrator {
    /// Who speaks what, as far as is known.
    private enum Speakers {
        /// As the prose says: the engines find them.
        case fromProse
        case analysed(TTSChapterDialogue)
        /// The first lines by the AI (nil when it failed) up to `through`, then as the prose says.
        case opening(TTSChapterDialogue?, through: Int)
    }

    /// alias → name, from the AI's roster and the reader's own character cards, which win.
    private var aliases: [String: String] { GlobalSettings.shared.ttsMultiRoleEnabled ? knownAliases : [:] }

    private var knownAliases: [String: String] {
        AIDialogueCastService.shared.roster(forBook: bookID).aliasMap
            .merging(AICharacterCardStore.shared.aliasMap(forBook: bookID, boundary: reader.assistant.adapter().boundary())) { _, card in card }
    }

    /// What to ask the AI about a chapter; nil when its answer is not wanted. The cast's page asks
    /// before the reader turns the feature on (`always`).
    private func dialogueRequest(chapter: Int, text: String, always: Bool = false) -> AIDialogueCastService.Request? {
        let settings = GlobalSettings.shared
        let family = TTSVoiceFamily.active()
        guard always || (settings.ttsMultiRoleEnabled && settings.ttsAIDialogueEnabled && family.supportsMultiRole()),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        // A direction for each line makes the answer longer: only for voices that act on one.
        let takesInstructions = family.takesInstructions
            || (family == .bookSource && CustomHTTPProvider.templateTakesDelivery(settings.httpTtsUrlTemplate))
        return AIDialogueCastService.Request(bookID: bookID, chapterIndex: chapter, text: text,
                                             includeInstruct: takesInstructions && settings.ttsEmotionEnabled)
    }

    /// Nil while the AI still has to be asked.
    private func readySpeakers(chapter: Int, text: String) -> Speakers? {
        guard let request = dialogueRequest(chapter: chapter, text: text) else { return .fromProse }
        return switch AIDialogueCastService.shared.readiness(request) {
        case .ready(let dialogue): .analysed(dialogue)
        case .needsAnalysis: nil
        case .unavailable: .fromProse
        }
    }

    private func openingSpeakers(_ request: AIDialogueCastService.Request, from offset: Int) async -> Speakers {
        do {
            return switch try await AIDialogueCastService.shared.analyzeOpening(request, from: offset, knownAliases: aliases) {
            case .chapter(let dialogue): .analysed(dialogue)
            case .opening(let dialogue, let through): .opening(dialogue, through: through)
            case .nothingToAsk: .fromProse
            }
        } catch {
            // The chapter is read all the same, with the speakers the prose gives.
            if !(error is CancellationError) {
                AppLogger.error("[TTS] AI 多角色開頭分析失敗，先用敘述判斷說話人", error: error,
                                context: ["chapter": request.chapterIndex], level: .warning)
            }
            return .opening(nil, through: offset)
        }
    }

    private func analyse(_ request: AIDialogueCastService.Request) async {
        do {
            _ = try await AIDialogueCastService.shared.analyze(request, knownAliases: aliases)
        } catch is CancellationError {
        } catch {
            AppLogger.error("[TTS] AI 多角色分析失敗，本章改用敘述判斷說話人", error: error,
                            context: ["chapter": request.chapterIndex], level: .warning)
        }
    }

    /// The speakers of `text`, which starts `offset` into the chapter's narration.
    private func attributions(_ speakers: Speakers, from offset: Int, text: String) -> [TTSSpeakerAnnotator.Attribution]? {
        let length = (text as NSString).length
        func analysed(_ dialogue: TTSChapterDialogue) -> [TTSSpeakerAnnotator.Attribution] {
            let roster = AIDialogueCastService.shared.roster(forBook: bookID)
            let found = dialogue.attributions(droppingPrefix: offset, textLength: length) { roster.character(named: $0)?.persona }
            return GlobalSettings.shared.ttsEmotionEnabled ? found
                : found.map { TTSSpeakerAnnotator.Attribution(range: $0.range, speaker: $0.speaker) }
        }
        switch speakers {
        case .fromProse: return nil
        case .analysed(let dialogue): return analysed(dialogue)
        case .opening(let dialogue, let through):
            let boundary = max(0, through - offset)
            return (dialogue.map(analysed) ?? [])
                + TTSSpeakerAnnotator.attributions(in: text, aliases: aliases).filter { $0.range.location >= boundary }
        }
    }

    /// Once the whole chapter is analysed, goes on with it from the sentence that starts next.
    private func switchToWholeChapter(_ request: AIDialogueCastService.Request, chapter: Int) {
        switching = Task {
            do {
                _ = try await AIDialogueCastService.shared.analyze(request, knownAliases: aliases)
            } catch {
                // The service logged it; the opening's speakers and the prose's stay.
                return
            }
            for await _ in tts.$currentSegmentIndex.dropFirst().values {
                guard !Task.isCancelled, self.chapter == chapter else { return }
                if tts.playbackState == .playing { break }
            }
            guard !Task.isCancelled, self.chapter == chapter, tts.playbackState == .playing,
                  dialogueRequest(chapter: chapter, text: laidOutNarration(of: chapter)?.text ?? "")?.key == request.key else { return }
            castChanged()
        }
    }

    private func announcePreparing() {
        let notice = localized("AI 正在分析本章角色與語氣…")
        tts.setPreparationNotice(notice)
        AccessibilityNotification.Announcement(notice).post()
    }

    /// Voices for the characters without one, and the cast handed to the narrator.
    private func refreshCast(_ text: String) {
        let settings = GlobalSettings.shared
        guard settings.ttsMultiRoleEnabled else {
            tts.roleVoices = [:]
            tts.roleAliases = [:]
            return
        }
        let family = TTSVoiceFamily.active()
        let chosen = TTSRoleVoiceCast.cast(forBook: bookID, in: settings.ttsRoleVoices)
        if settings.ttsAutoCastEnabled {
            if family == .azure { AzureTTSVoiceCatalog.shared.loadIfNeeded() }
            AIDialogueCastService.shared.assignAutoVoices(forBook: bookID, family: family, explicit: chosen,
                                                          pool: TTSVoiceCandidates.make(family: family, sampleText: text))
            tts.roleVoices = AIDialogueCastService.shared.autoVoices(forBook: bookID, family: family).merging(chosen) { _, own in own }
        } else {
            tts.roleVoices = chosen
        }
        tts.roleAliases = aliases
    }

    /// The cast changed: heard from the sentence being spoken. Paused narration takes it for what
    /// comes next.
    func castChanged() {
        guard let chapter else { return refreshCast("") }
        if tts.playbackState == .playing {
            read(spoken?.start ?? .chapterStart(chapter))
        } else {
            refreshCast(laidOutNarration(of: chapter)?.text ?? "")
        }
    }

    /// 預先分析: the chapter being read and the next `count`.
    func analyseAhead(count: Int) {
        var spines: [Int] = []
        var next: Int? = chapter ?? reader.position.spineIndex
        if let first = next, isHeading(first) { next = chapter(from: first, by: 1) }
        while let spine = next, spines.count <= count {
            spines.append(spine)
            next = chapter(from: spine, by: 1)
        }
        AIDialogueCastService.shared.startBatch(bookID: bookID, chapters: spines, knownAliases: aliases) { [weak self] spine in
            guard let self, let engine = self.reader.engine else { return nil }
            // An online chapter not downloaded has no text: it is analysed once it is read.
            _ = await engine.preloadChapter(at: spine)
            return self.dialogueRequest(chapter: spine, text: self.laidOutNarration(of: spine)?.text ?? "")
        }
    }

    /// What changes `cast`.
    var castKey: String { "\(chapter ?? reader.position.spineIndex):\(reader.assistant.isPrepared)" }

    func loadCast() async {
        await AIDialogueCastService.shared.loadRoster(forBook: bookID)
        let spine = chapter ?? reader.position.spineIndex
        let text = laidOutNarration(of: spine)?.text ?? ""
        let known = knownAliases
        var speakers: [String] = []
        for name in TTSSpeakerAnnotator.attributions(in: text, aliases: known).compactMap(\.speaker) where !speakers.contains(name) {
            speakers.append(name)
        }
        cast = TTSRoleCastContext(chapterIndex: spine, request: dialogueRequest(chapter: spine, text: text, always: true),
                                  heuristicSpeakers: speakers, knownAliases: aliases)
    }
}
