import YueduCoreText
import AVFoundation
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - HTTP TTS Engine (chunked download + preload + rate-shifted chunk playback)

/// URL template supports placeholders: {{text}}, {{title}}, {{speakSpeed}}
@MainActor
final class HTTPTTSEngine: NSObject, TTSPlayable {

    /// Whether a failed download is one the listener is actually waiting to hear, as opposed
    /// to a preload for a segment further ahead (which the normal preload path retries on its
    /// own when playback reaches it).
    nonisolated static func shouldStopAfterCurrentChunkFailure(
        isCurrentRequest: Bool,
        isPendingPlayback: Bool
    ) -> Bool {
        isCurrentRequest || isPendingPlayback
    }

    var isPlaying: Bool = false
    var onPageFinished: (() -> TTSNextUnitOutcome)?
    var onStop: (() -> Void)?
    var onError: ((Error) -> Void)?
    var onPlaybackStarted: ((TimeInterval) -> Void)?
    var onSegmentChanged: ((TTSActiveSegment) -> Void)?
    /// Speaker → voice, scoped to the open book by the reader. Empty = single voice.
    var roleVoices: [String: String] = [:]
    var roleAliases: [String: String] = [:]

    /// Set while the host prepares the next chapter; the same keep-alive silence that covers
    /// chunk-download gaps carries the session through this longer wait.
    private(set) var isWaitingForNextUnit = false
    /// Next chapter that arrived while the listener had playback paused. Held rather than
    /// played, so content becoming ready never overrides an explicit pause; `resume` plays it.
    private var pendingUnit: TTSNarrationUnit?

    /// One reusable graph is kept across chunk boundaries. The index prevents a paused
    /// session after a seek/new chapter from accidentally resuming the previous chunk.
    private var audioPlayer: TTSChunkAudioPlayer?
    private var loadedPlayerIndex: Int? {
        // Every path that unloads the player (stop, clear, a new chunk) also empties its queue.
        didSet { if loadedPlayerIndex == nil { queuedPlayerIndex = nil } }
    }
    /// The segment queued on the player behind the one playing, so it starts with no gap.
    private var queuedPlayerIndex: Int?
    private var audioProvider: TTSAudioProvider
    private let injectedAudioProvider: TTSAudioProvider?
    private struct DownloadTask {
        let id: UUID
        let task: Task<Void, Never>
        let startedAt: ContinuousClock.Instant
        let providerName: String
    }
    private var activeTasks: [Int: DownloadTask] = [:]
    /// A second request for the segment playback is waiting on, sent when the first went
    /// unanswered past `awaitedRequestHedgeDelay` (`hedgeAwaitedRequest`). Only ever the
    /// current segment. Not counted against the pre-synthesis concurrency: it stands in for an
    /// answer that is not coming, and lives only until one of the two answers.
    private var hedgeTasks: [Int: DownloadTask] = [:]
    /// The bound on playback's current wait for a segment; restarted for each one it waits on.
    private var awaitedRequestWatch: Task<Void, Never>?
    /// A failed speculative request is retried only when playback actually needs it.
    private var failedPreloads: Set<Int> = []
    private var audioCache: [Int: Data] = [:]
    private var segments: [TTSSpeakableSegment] = []
    /// Ruby-substituted text actually sent to the provider, derived from `segments`
    /// in one `map` so the two can never fall out of step.
    private var speechChunks: [String] = []
    /// Which ends of each segment's clip meet another paragraph, derived from `segments`
    /// with `speechChunks`. Every decode of a segment passes its entry (FB-280).
    private var paragraphEdges: [TTSParagraphEdges] = []
    private var currentIndex = 0
    private var playbackToken = UUID()
    private var lastTitle = ""
    private var lastRate: Float = 0.5
    private var isPaused = false
    /// Whether the active template embeds `speakSpeed`, i.e. the server bakes the speed into
    /// the synthesized audio. When it doesn't (plain templates, direct chapter audio), the
    /// speed is applied client-side via `AVAudioPlayer.rate` instead.
    private var serverControlsSpeed = false
    /// Synthesized speech has its padding trimmed at both ends (FB-23); direct chapter audio
    /// is a recording and plays exactly as served.
    private var trimsSilence = true
    private var pendingPlaybackIndex: Int?
    private var backgroundTask: PlatformBackgroundTask.ID = .invalid
    /// Playback offset (seconds into the current chunk) captured at `pause`, so a resume that
    /// has to reload cached bytes can seek back instead of replaying the whole sentence.
    private var resumePlaybackTime: TimeInterval = 0

    /// Keeps the audio session emitting samples during the gap between one chunk finishing
    /// and the next being downloaded/ready, and across a chapter-boundary wait. Without it
    /// there is no active audio output and iOS may suspend the app while backgrounded /
    /// locked — playback stalling mid-book with the mini-player still showing "playing"
    /// until the device is unlocked.
    private let silence = TTSSilenceKeepAlive()

    /// Paragraph-boundary timing (`⏱ tts.gap`), and how the next segment got to the player.
    private(set) var gapTrace = TTSParagraphGapTrace(engine: "http")
    private var boundaryNext = "cached"

    // Keep at least three segments ready, and enough lookahead to use the selected
    // concurrency after the current audio starts playing.
    private var preloadWindow: Int { max(3, maxConcurrentDownloads) }
    private var maxConcurrentDownloads = 2
    private let maxDownloadRetries = 2
    /// Transport failures that sending the same text again can get past. A TLS failure is
    /// one of them: it also happens mid-session on a host whose handshake normally works.
    private static let transientTransportFailures: Set<URLError.Code> = [
        .timedOut, .networkConnectionLost, .cannotConnectToHost, .secureConnectionFailed
    ]
    // Read by paragraph. Larger than before so a normal paragraph is one continuous
    // request instead of being chopped at every sentence; still bounded to keep each
    // cloud-TTS request (and its first-audio latency) reasonable.
    private let targetChunkLength = 300

    /// How long playback waits on a cloud voice's answer for the segment being listened for
    /// before it asks a second time (`hedgeAwaitedRequest`).
    ///
    /// A guard against an external service holding one request without answering — FB-315:
    /// 小米 MiMo left the chapter's first segment (and two preloads) unanswered until the
    /// session's 30 s timeout, while the requests sent beside them came back and the retry
    /// sent after the timeout came back at once. MiMo documents a per-account concurrency
    /// limit and "delays or 429 under load" without numbers. Well above a normal answer:
    /// the `⟐ ttsRequest slow` line records the real latencies. Delete when the cloud voices
    /// stream (a stalled stream then shows as an idle timeout of seconds, not a whole segment).
    nonisolated static let cloudAwaitedRequestHedgeDelay: Duration = .seconds(12)

    /// `nil`: hedge only the voices `hedgesAwaitedRequests(for:)` names, after
    /// `cloudAwaitedRequestHedgeDelay`. Tests pass a delay to hedge their probe provider.
    private let awaitedRequestHedgeDelayOverride: Duration?
    /// The bound for the narration unit being spoken; `nil` when this voice is not hedged.
    private var awaitedRequestHedgeDelay: Duration?

    init(audioProvider: TTSAudioProvider? = nil, awaitedRequestHedgeDelay: Duration? = nil) {
        self.injectedAudioProvider = audioProvider
        self.audioProvider = audioProvider ?? CustomHTTPProvider()
        self.awaitedRequestHedgeDelayOverride = awaitedRequestHedgeDelay
        super.init()
    }

    // MARK: - TTSPlayable

    func configureAudioSessionOwnership(_ enabled: Bool) {
        ttsLog("[TTS][HTTPEngine] configureAudioSessionOwnership ignored enabled=\(enabled)")
    }

    func speak(
        text: String,
        title: String,
        rate: Float,
        pronunciationHints: [TTSPronunciationHint],
        speakerAttributions: [TTSSpeakerAnnotator.Attribution]?
    ) {
        ttsLog("[TTS][HTTPEngine] speak requested textCount=\(text.count) title=\(title) rate=\(rate)")
        let isDirectChapterAudio = DirectChapterAudioResolver.request(from: text) != nil
        guard isDirectChapterAudio
            || !GlobalSettings.shared.httpTtsUrlTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            ttsLog("[TTS][HTTPEngine] speak aborted empty template")
            return
        }

        resetPlaybackState()
        // Snapshot per narration unit; changing settings never cancels audible work.
        maxConcurrentDownloads = GlobalSettings.shared.ttsPreSynthesisConcurrency
        do {
            // Capture the voice for this narration unit so queued preloads cannot change
            // voice when the settings screen edits the selection mid-request.
            audioProvider = try injectedAudioProvider ?? TTSAudioProviderSelection.make(
                template: GlobalSettings.shared.httpTtsUrlTemplate,
                isDirectChapterAudio: isDirectChapterAudio
            )
        } catch {
            onError?(error)
            return
        }
        let family = Self.family(of: audioProvider)
        gapTrace = TTSParagraphGapTrace(engine: "http-\(family.rawValue)")
        awaitedRequestHedgeDelay = isDirectChapterAudio ? nil
            : awaitedRequestHedgeDelayOverride
            ?? (Self.hedgesAwaitedRequests(for: family) ? Self.cloudAwaitedRequestHedgeDelay : nil)
        // An imported source can only voice an emotion through its own template.
        let deliveryAudible = family != .bookSource
            || CustomHTTPProvider.templateTakesDelivery(GlobalSettings.shared.httpTtsUrlTemplate)
        let rendersDelivery = deliveryAudible
            && speakerAttributions?.contains { $0.delivery?.isNeutral == false } == true
        let voicedSpeakers = TTSRoleVoiceCast.speakersWithSpeakableVoices(in: roleVoices, family: family)
        segments = isDirectChapterAudio
            ? [TTSSpeakableSegment(
                text: text,
                sourceRange: NSRange(location: 0, length: (text as NSString).length)
              )]
            : TTSPronunciationProjector.segments(
                text,
                targetLength: targetChunkLength,
                hints: pronunciationHints,
                // Every network path can change voice between segments: 微軟線上語音 and Azure
                // by rebuilding the SSML, OpenAI and MiMo by naming another voice, an imported
                // source by using a different imported source. Direct chapter audio cannot —
                // there is no text to re-speak.
                multiRole: rendersDelivery || !voicedSpeakers.isEmpty,
                aliases: roleAliases,
                precomputed: speakerAttributions,
                needsOwnSegment: { attribution in
                    TTSRoleVoiceCast.needsOwnSegment(
                        attribution,
                        voicedSpeakers: voicedSpeakers,
                        rendersDelivery: rendersDelivery
                    )
                }
            )
        speechChunks = segments.map {
            TTSPronunciationSpeechText(text: $0.text, hints: $0.pronunciationHints).text
        }
        paragraphEdges = TTSParagraphEdges.edges(of: segments, in: text)
        guard !segments.isEmpty else {
            ttsLog("[TTS][HTTPEngine] speak aborted no chunks")
            return
        }

        playbackToken = UUID()
        lastTitle = title
        lastRate = rate
        trimsSilence = !isDirectChapterAudio
        serverControlsSpeed = !isDirectChapterAudio
            && (audioProvider is EdgeTTSAudioProvider
                || audioProvider is AzureTTSAudioProvider
                || GlobalSettings.shared.httpTtsUrlTemplate.contains("speakSpeed"))
        currentIndex = 0
        isPaused = false
        isPlaying = true
        beginBackgroundTask()

        ttsLog("[TTS][HTTPEngine] chunked count=\(segments.count) firstCount=\(segments.first?.text.count ?? 0)")
        playChunk(at: 0, token: playbackToken)
    }

    func pause() {
        ttsLog("[TTS][HTTPEngine] pause requested isPlaying=\(isPlaying) index=\(currentIndex) playerPlaying=\(audioPlayer?.isPlaying ?? false)")
        guard isPlaying else { return }
        audioPlayer?.pause()
        stopSilence()
        gapTrace.cancel()
        resumePlaybackTime = audioPlayer?.currentTime ?? 0
        isPaused = true
        isPlaying = false
        endBackgroundTask()
        ttsLog("[TTS][HTTPEngine] pause done currentTime=\(resumePlaybackTime)")
    }

    func resume() {
        ttsLog("[TTS][HTTPEngine] resume requested isPlaying=\(isPlaying) isPaused=\(isPaused) index=\(currentIndex) waiting=\(isWaitingForNextUnit)")
        guard !isPlaying, isPaused else { return }
        beginBackgroundTask()
        isPaused = false
        isPlaying = true

        // Paused while waiting on the next chapter. If it arrived during the pause, play it
        // now; otherwise go back to waiting rather than replaying the finished chapter.
        if isWaitingForNextUnit {
            if let unit = pendingUnit {
                pendingUnit = nil
                isWaitingForNextUnit = false
                ttsLog("[TTS][HTTPEngine] resume plays chapter held during pause")
                speak(
                    text: unit.text,
                    title: "",
                    rate: lastRate,
                    pronunciationHints: unit.pronunciationHints,
                    speakerAttributions: unit.speakerAttributions
                )
                return
            }
            startSilence()
            ttsLog("[TTS][HTTPEngine] resume back into waiting state")
            return
        }

        // Consume the saved offset once; a later resume must re-capture it at its own pause.
        let resumeTime = resumePlaybackTime
        resumePlaybackTime = 0

        if loadedPlayerIndex == currentIndex, let audioPlayer, audioPlayer.hasLoadedAudio {
            let success = audioPlayer.play()
            isPlaying = success
            ttsLog("[TTS][HTTPEngine] resume player success=\(success) currentTime=\(audioPlayer.currentTime)")
            if !success {
                // Stay paused where we were so the next play retries, instead of a state that
                // is neither playing nor paused and ignores every later resume.
                isPaused = true
                resumePlaybackTime = resumeTime
                endBackgroundTask()
                onError?(TTSPlaybackError.playbackFailed(index: currentIndex))
                return
            }
        } else if let data = audioCache[currentIndex], resumeTime > 0.1 {
            // The player was gone but the chunk audio is still cached: rebuild and seek back to
            // where we paused instead of re-reading the sentence from the top.
            resumeCachedChunk(data, at: currentIndex, from: resumeTime, token: playbackToken)
        } else {
            playChunk(at: currentIndex, token: playbackToken)
        }
        if isPlaying {
            startPreloading(token: playbackToken)
        }
    }

    /// Rebuilds the reusable audio graph after iOS reports that its media services were
    /// reset. The HTTP bytes remain cached, so recovery does not create another network
    /// request or restart the current chunk from its beginning.
    func recoverAfterAudioSessionReset() {
        guard isPlaying, !isPaused else { return }
        if isWaitingForNextUnit {
            silence.restart()
            return
        }
        guard let data = audioCache[currentIndex] else {
            playChunk(at: currentIndex, token: playbackToken)
            return
        }
        let resumeAt = audioPlayer?.currentTime ?? resumePlaybackTime
        ttsLog("[TTS][HTTPEngine] recovering after media-services reset index=\(currentIndex) offset=\(resumeAt)")
        resumeCachedChunk(data, at: currentIndex, from: resumeAt, token: playbackToken)
    }

    func stop() {
        ttsLog("[TTS][HTTPEngine] stop requested")
        playbackToken = UUID()
        resetPlaybackState()
        onStop?()
    }

    func updateRate(_ rate: Float) {
        guard lastRate != rate else { return }
        lastRate = rate
        guard !segments.isEmpty else { return }
        ttsLog("[TTS][HTTPEngine] updateRate live rate=\(rate) serverControlsSpeed=\(serverControlsSpeed) index=\(currentIndex)")

        if !serverControlsSpeed {
            // The audio bytes are rate-independent; retune the live player and keep the cache.
            audioPlayer?.rate = clientPlaybackRate
            return
        }

        // Server-synthesized audio embeds the old speed, so everything downloaded so far is
        // stale: drop it and re-synthesize from the current chunk at the new speed.
        invalidateDownloads()
        failedPreloads.removeAll()
        audioCache.removeAll()
        pendingPlaybackIndex = nil
        resumePlaybackTime = 0
        loadedPlayerIndex = nil
        audioPlayer?.clear()
        if isPlaying {
            playChunk(at: currentIndex, token: playbackToken)
        }
        // A paused session re-fetches naturally on resume, because the cache is now empty.
    }

    func skipForward() {
        ttsLog("[TTS][HTTPEngine] skipForward requested index=\(currentIndex) count=\(segments.count)")
        guard !segments.isEmpty else { return }
        let nextIndex = currentIndex + 1
        guard nextIndex < segments.count else {
            handlePageChunksFinished(token: playbackToken)
            return
        }
        jumpToChunk(at: nextIndex)
    }

    func skipBackward() {
        ttsLog("[TTS][HTTPEngine] skipBackward requested index=\(currentIndex) count=\(segments.count)")
        guard !segments.isEmpty else { return }
        jumpToChunk(at: max(currentIndex - 1, 0))
    }

    func seekToSegment(_ index: Int) {
        guard !segments.isEmpty else { return }
        let targetIndex = max(0, min(index, segments.count - 1))
        ttsLog("[TTS][HTTPEngine] seekToSegment requested index=\(targetIndex) current=\(currentIndex) isPlaying=\(isPlaying) isPaused=\(isPaused)")

        if isPlaying {
            jumpToChunk(at: targetIndex)
            return
        }

        invalidateDownloads()
        audioPlayer?.stop()
        loadedPlayerIndex = nil
        pendingPlaybackIndex = nil
        resumePlaybackTime = 0
        currentIndex = targetIndex
        isPaused = true
        publishSegmentChanged(index: targetIndex)

        if audioCache[targetIndex] == nil {
            downloadChunk(at: targetIndex, token: playbackToken, priority: .preload)
        }
        startPreloading(token: playbackToken)
    }

    // MARK: - Queue

    private func playChunk(at index: Int, token: UUID) {
        guard token == playbackToken else {
            ttsLog("[TTS][HTTPEngine] playChunk ignored stale token index=\(index)")
            return
        }
        guard !isPaused else {
            ttsLog("[TTS][HTTPEngine] playChunk paused index=\(index)")
            return
        }
        guard index < segments.count else {
            handlePageChunksFinished(token: token)
            return
        }

        currentIndex = index
        publishSegmentChanged(index: index)
        boundaryNext = audioCache[index] != nil ? "cached"
            : activeTasks[index] != nil ? "inflight"
            : failedPreloads.contains(index) ? "failed" : "miss"

        if let data = audioCache[index] {
            ttsLog("[TTS][HTTPEngine] playChunk cached index=\(index) bytes=\(data.count)")
            startPreloading(token: token)
            playAudioData(data, index: index, token: token)
            return
        }

        // Cache miss: real audio won't emit until the download lands. Start the silence
        // keep-alive so the audio session keeps producing samples and iOS doesn't suspend
        // the app while locked (the "locks after a while, resumes on unlock" bug).
        startSilence()
        watchAwaitedRequest(at: index, token: token)

        if activeTasks[index] != nil {
            pendingPlaybackIndex = index
            ttsLog("[TTS][HTTPEngine] playChunk pending active preload index=\(index)")
            return
        }

        ttsLog("[TTS][HTTPEngine] playChunk waiting download index=\(index)")
        downloadChunk(at: index, token: token, priority: .current)
        startPreloading(token: token)
    }

    private func startPreloading(token: UUID) {
        guard token == playbackToken, !segments.isEmpty, !isPaused else { return }
        // Download completion does not move the playback cursor. Basing this window on
        // the completed download recursively synthesized the rest of the chapter.
        let index = currentIndex + 1
        let end = min(segments.count, index + preloadWindow)
        guard index < end else { return }

        for preloadIndex in index..<end {
            guard activeTasks.count < maxConcurrentDownloads else { return }
            guard audioCache[preloadIndex] == nil, activeTasks[preloadIndex] == nil,
                  !failedPreloads.contains(preloadIndex) else { continue }
            downloadChunk(at: preloadIndex, token: token, priority: .preload)
        }
    }

    private enum DownloadPriority {
        case current
        case preload
    }

    /// Which provider synthesizes one segment.
    ///
    /// 多角色朗讀 swaps the voice per segment, which on this engine means a different
    /// provider instance per request — an Edge request carries its voice in the SSML it
    /// sends, so the voice is fixed the moment the request is built and cannot be changed
    /// for a request already in flight. Building a fresh provider per segment is therefore
    /// the only way to switch, and it is cheap: `EdgeTTSAudioProvider` is a value holding a
    /// voice and a stateless transport.
    ///
    /// An imported source switches the same way, by building a provider bound to a different
    /// imported source — one source is one voice, and a voice pack is a list of them.
    ///
    /// Direct chapter audio keeps the captured provider: it is a recording, not speech, and
    /// there is no text to re-speak in another voice.
    private func provider(forSegmentAt index: Int) -> any TTSAudioProvider {
        guard injectedAudioProvider == nil, segments.indices.contains(index) else {
            return audioProvider
        }
        let segment = segments[index]
        let voice = segment.speaker
            .flatMap { roleVoices[$0] }
            .flatMap(TTSRoleVoice.init(storageValue:))
        // Narration, and a quote nobody voiced or directed, keeps the narrator's provider.
        let delivery = segment.delivery?.isNeutral == false || segment.delivery?.persona != nil
            ? segment.delivery : nil
        guard voice != nil || delivery != nil else { return audioProvider }
        // Cast with a voice this engine cannot speak — an on-device voice while the network
        // engine is running, or a source that was deleted — reads in the narrator's voice
        // rather than failing the segment; its emotion still applies.
        switch audioProvider {
        case let edge as EdgeTTSAudioProvider:
            return EdgeTTSAudioProvider(voice: voice?.edgeVoice ?? edge.voice, delivery: delivery)
        case let azure as AzureTTSAudioProvider:
            let ref = voice?.cloudVoice(for: .azure).map(AzureTTSVoiceRef.init(storage:)) ?? azure.voice
            return AzureTTSAudioProvider(
                configuration: azure.configuration,
                voice: ref,
                delivery: delivery,
                supportedStyles: AzureTTSVoiceCatalog.shared.voice(named: ref.shortName).map { Set($0.styles) }
            )
        case let cloud as OpenAICompatibleTTSAudioProvider:
            return OpenAICompatibleTTSAudioProvider(
                configuration: cloud.configuration,
                voice: voice?.cloudVoice(for: cloud.configuration.service) ?? cloud.voice,
                delivery: delivery
            )
        case is CustomHTTPProvider:
            return CustomHTTPProvider(source: voice?.importedSource(), delivery: delivery)
        default:
            return audioProvider
        }
    }

    /// Which catalogue a narrator provider draws its cast from.
    static func family(of provider: any TTSAudioProvider) -> TTSVoiceFamily {
        switch provider {
        case is EdgeTTSAudioProvider: return .edge
        case is AzureTTSAudioProvider: return .azure
        case let cloud as OpenAICompatibleTTSAudioProvider:
            return cloud.configuration.service == .mimo ? .mimo : .openAI
        default: return .bookSource
        }
    }

    private func downloadChunk(at index: Int, token: UUID, priority: DownloadPriority) {
        guard token == playbackToken, index < segments.count else { return }
        if audioCache[index] != nil { return }
        if activeTasks[index] != nil {
            if priority == .current {
                pendingPlaybackIndex = index
                ttsLog("[TTS][HTTPEngine] download already active; marked pending index=\(index)")
            }
            return
        }

        // Give the audible segment a slot before speculative work, including after a
        // failed preload. Its replacement gets a new ID, so a late completion cannot
        // remove or populate the replacement request.
        if priority == .current, activeTasks.count >= maxConcurrentDownloads,
           let farthest = activeTasks.keys.filter({ $0 != currentIndex }).max() {
            activeTasks.removeValue(forKey: farthest)?.task.cancel()
        }
        guard activeTasks.count < maxConcurrentDownloads else { return }

        activeTasks[index] = startRequest(at: index, token: token, priority: priority)
    }

    /// Sends one request for segment `index`. Its answer or failure comes back through
    /// `handleDownloadedData` / `handleDownloadFailure`, which match it by its id.
    private func startRequest(at index: Int, token: UUID, priority: DownloadPriority) -> DownloadTask {
        let requestID = UUID()
        let chunkText = speechChunks[index]
        let title = lastTitle
        let rate = lastRate
        let audioProvider = provider(forSegmentAt: index)
        ttsLog("[TTS][HTTPEngine] provider request start index=\(index) provider=\(audioProvider.displayName) priority=\(priority) textCount=\(chunkText.count)")
        let task = Task { [weak self, audioProvider] in
            guard let self else { return }
            do {
                let data = try await self.fetchAudioDataWithRetry(
                    provider: audioProvider,
                    text: chunkText,
                    title: title,
                    rate: rate,
                    index: index
                )
                guard !Task.isCancelled else { return }
                // Back on the main actor: the task inherits it, and only the provider's request
                // runs elsewhere.
                self.handleDownloadedData(data, index: index, token: token, requestID: requestID, priority: priority)
            } catch {
                // Only our own cancellation retires a request silently. A provider can
                // independently cancel its transport; leaving that entry active forever
                // would leave playback waiting for a completion that will never arrive.
                guard !Task.isCancelled else {
                    ttsLog("[TTS][HTTPEngine] provider request cancelled index=\(index)")
                    return
                }
                self.handleDownloadFailure(error, index: index, token: token, requestID: requestID, priority: priority)
            }
        }

        return DownloadTask(
            id: requestID,
            task: task,
            startedAt: ContinuousClock.now,
            providerName: audioProvider.displayName
        )
    }

    // MARK: - Awaited request bound (FB-315)

    /// Whether playback asks a voice a second time for the segment it is waiting on.
    ///
    /// The paid cloud voices only — Azure, OpenAI and MiMo, the services on `CloudTTSSession`:
    /// each answers a whole segment in one non-streaming response, so a request the service
    /// holds shows as nothing at all until the session's 30 s timeout. Not 微軟線上語音, whose
    /// websocket streams the audio under its own transport bounds; not an imported source,
    /// which may be the reader's own server, where a second request only doubles its work;
    /// never direct chapter audio, which is a recording download, not synthesis.
    nonisolated static func hedgesAwaitedRequests(for family: TTSVoiceFamily) -> Bool {
        family.cloudService != nil
    }

    /// Starts the bound on playback's wait for segment `index`, replacing the previous one.
    private func watchAwaitedRequest(at index: Int, token: UUID) {
        awaitedRequestWatch?.cancel()
        awaitedRequestWatch = nil
        guard let delay = awaitedRequestHedgeDelay else { return }
        awaitedRequestWatch = Task { [weak self] in
            do {
                // convention-allow: timing-wait bounds an external voice service's answer (FB-315), not a wait for state to settle
                try await Task.sleep(for: delay)
            } catch {
                return // Cancelled: playback moved to another segment or stopped.
            }
            self?.hedgeAwaitedRequest(at: index, token: token)
        }
    }

    /// Asks again for the segment playback is still waiting on. The first request stays out
    /// — a slow answer is still an answer — and whichever of the two answers first plays;
    /// `claimAnswer` cancels the other.
    private func hedgeAwaitedRequest(at index: Int, token: UUID) {
        guard token == playbackToken, isPlaying, !isPaused, !isWaitingForNextUnit,
              currentIndex == index, audioCache[index] == nil,
              let waitingOn = activeTasks[index], hedgeTasks[index] == nil else { return }
        AppLogger.error(
            "[TTS] 段落等候過久，再送一次同一段",
            context: [
                "index": index,
                "provider": waitingOn.providerName,
                "waitedMs": Self.milliseconds(ContinuousClock.now - waitingOn.startedAt),
                "inFlight": activeTasks.count
            ],
            level: .warning
        )
        hedgeTasks[index] = startRequest(at: index, token: token, priority: .current)
    }

    /// Retires the request that answered for `index` — the segment's own or its hedge — and
    /// cancels the other one. `nil` for an answer playback no longer wants.
    private func claimAnswer(index: Int, requestID: UUID) -> DownloadTask? {
        if activeTasks[index]?.id == requestID {
            hedgeTasks.removeValue(forKey: index)?.task.cancel()
            return activeTasks.removeValue(forKey: index)
        }
        if hedgeTasks[index]?.id == requestID {
            activeTasks.removeValue(forKey: index)?.task.cancel()
            return hedgeTasks.removeValue(forKey: index)
        }
        return nil
    }

    private enum FailureClaim {
        /// The segment has no request left; the failure is playback's to handle.
        case last
        /// The segment's other request is still out, and its answer decides.
        case otherStillOut
        /// A request playback no longer wants.
        case stale
    }

    /// Retires a request for `index` that failed.
    private func claimFailure(index: Int, requestID: UUID) -> FailureClaim {
        if activeTasks[index]?.id == requestID {
            if let hedge = hedgeTasks.removeValue(forKey: index) {
                // The hedge carries on as the segment's request.
                activeTasks[index] = hedge
                return .otherStillOut
            }
            activeTasks[index] = nil
            return .last
        }
        if hedgeTasks[index]?.id == requestID {
            hedgeTasks[index] = nil
            return activeTasks[index] == nil ? .last : .otherStillOut
        }
        return .stale
    }

    /// A request slower than this is written to the diagnostics as `⟐ ttsRequest slow`, so a
    /// report shows what a voice service's answers actually take.
    private static let slowRequestThreshold: Duration = .seconds(6)

    private func recordDuration(of request: DownloadTask, index: Int) -> Int {
        let elapsed = ContinuousClock.now - request.startedAt
        let ms = Self.milliseconds(elapsed)
        if elapsed >= Self.slowRequestThreshold {
            AppLogger.error(
                "[TTS] ⟐ ttsRequest slow",
                context: [
                    "index": index,
                    "ms": ms,
                    "provider": request.providerName,
                    "inFlight": activeTasks.count + hedgeTasks.count
                ],
                level: .notice
            )
        }
        return ms
    }

    nonisolated private static func milliseconds(_ duration: Duration) -> Int {
        let parts = duration.components
        return Int(parts.seconds) * 1000 + Int(parts.attoseconds / 1_000_000_000_000_000)
    }

    private func fetchAudioDataWithRetry(
        provider: TTSAudioProvider,
        text: String,
        title: String,
        rate: Float,
        index: Int
    ) async throws -> Data {
        // Bounded retry for a genuinely external failure, the same for every provider.
        // Guards FB-297: Edge opens one websocket per segment, and a single TLS failure on
        // it (NSURLErrorDomain -1200, minutes into a chapter) paused the whole reading.
        // What a provider reports explicitly is not a `URLError` and is never retried:
        // Edge's `EdgeTTSError` (a refused handshake arrives as `.serviceStatus`), invalid
        // credentials, source scripts, undecodable payloads.
        // Delete when the providers own their transport retries.
        var lastError: Error?
        for attempt in 0...maxDownloadRetries {
            do {
                return try await provider.audioData(for: text, title: title, rate: rate)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw error
            } catch {
                lastError = error
                // Only transient transport failures can recover by sending the same text
                // again. Invalid credentials, source scripts and undecodable payloads need
                // correction, not repeated requests followed by an omitted paragraph.
                guard let networkError = error as? URLError,
                      Self.transientTransportFailures.contains(networkError.code),
                      attempt < maxDownloadRetries else { break }
                // At warning level so a diagnostic report shows how often the transport
                // drops, also when the retry recovers and nothing pauses.
                AppLogger.error(
                    "[TTS] 段落取得失敗，重試同一段",
                    context: [
                        "index": index,
                        "provider": provider.displayName,
                        "attempt": "\(attempt + 1)/\(maxDownloadRetries)",
                        "reason": String(describing: error)
                    ],
                    level: .warning
                )
                // Bounded backoff for the transport failures above, not a state-settling
                // delay. Remove if the provider takes ownership of transport retries.
                try await Task.sleep(nanoseconds: 700_000_000)
            }
        }
        throw lastError ?? TTSAudioProviderError.emptyData
    }

    private func handleDownloadedData(
        _ data: Data,
        index: Int,
        token: UUID,
        requestID: UUID,
        priority: DownloadPriority
    ) {
        guard token == playbackToken, let answered = claimAnswer(index: index, requestID: requestID) else {
            ttsLog("[TTS][HTTPEngine] provider result ignored stale token index=\(index)")
            return
        }
        let ms = recordDuration(of: answered, index: index)

        let isPendingPlayback = pendingPlaybackIndex == index && currentIndex == index
        audioCache[index] = data
        failedPreloads.remove(index)
        ttsLog("[TTS][HTTPEngine] provider result success index=\(index) bytes=\(data.count) ms=\(ms)")

        if (priority == .current || isPendingPlayback),
           currentIndex == index,
           audioPlayer?.isPlaying != true,
           !isPaused {
            pendingPlaybackIndex = nil
            playChunk(at: index, token: token)
        } else {
            if index == currentIndex + 1 { enqueueNextIfReady() }
            startPreloading(token: token)
        }
    }

    private func paragraphEdges(at index: Int) -> TTSParagraphEdges {
        paragraphEdges.indices.contains(index) ? paragraphEdges[index] : []
    }

    /// Queues the segment after the one playing on the player, so it follows with no gap.
    ///
    /// Not queued — and loaded at the boundary as before — when it has not downloaded yet,
    /// when its audio format differs from the playing one's, or when it will not decode (the
    /// boundary path then reports that failure against the right segment).
    private func enqueueNextIfReady() {
        let next = currentIndex + 1
        guard isPlaying, !isPaused, !isWaitingForNextUnit,
              loadedPlayerIndex == currentIndex, queuedPlayerIndex == nil,
              segments.indices.contains(next),
              let player = audioPlayer, player.isPlaying,
              let data = audioCache[next] else { return }
        do {
            if try player.enqueue(data: data, trimsSilence: trimsSilence, paragraphEdges: paragraphEdges(at: next)) {
                queuedPlayerIndex = next
                ttsLog("[TTS][HTTPEngine] queued gapless index=\(next)")
            }
        } catch {
            ttsLog("[TTS][HTTPEngine] queue decode failed index=\(next) error=\(error.localizedDescription)")
        }
    }

    /// The player moved on to the queued segment by itself.
    private func handleAdvancedToQueuedChunk() {
        guard let next = queuedPlayerIndex, segments.indices.contains(next), isPlaying, !isPaused else { return }
        queuedPlayerIndex = nil
        currentIndex = next
        loadedPlayerIndex = next
        resumePlaybackTime = 0
        gapTrace.segmentEnded(next - 1)
        gapTrace.segmentStarted(next, next: "queued")
        publishSegmentChanged(index: next)
        if let audioPlayer { onPlaybackStarted?(audioPlayer.effectiveDuration) }
        ttsLog("[TTS][HTTPEngine] advanced gapless index=\(next)")
        startPreloading(token: playbackToken)
        enqueueNextIfReady()
    }

    private func handleDownloadFailure(
        _ error: Error,
        index: Int,
        token: UUID,
        requestID: UUID,
        priority: DownloadPriority
    ) {
        guard token == playbackToken else {
            ttsLog("[TTS][HTTPEngine] provider failure ignored stale token index=\(index)")
            return
        }
        switch claimFailure(index: index, requestID: requestID) {
        case .stale:
            ttsLog("[TTS][HTTPEngine] provider failure ignored stale token index=\(index)")
            return
        case .otherStillOut:
            ttsLog("[TTS][HTTPEngine] provider request failed; the segment's other request decides index=\(index) error=\(error.localizedDescription)")
            return
        case .last:
            break
        }
        failedPreloads.insert(index)

        let isPendingPlayback = pendingPlaybackIndex == index && currentIndex == index
        ttsLog("[TTS][HTTPEngine] provider request failed index=\(index) error=\(error.localizedDescription)")
        guard currentIndex == index, Self.shouldStopAfterCurrentChunkFailure(
            isCurrentRequest: priority == .current,
            isPendingPlayback: isPendingPlayback
        ) else {
            // A preload that failed for a segment further ahead: playback will request it
            // again through `playChunk` when it gets there, so nothing is lost yet.
            startPreloading(token: token)
            return
        }

        pendingPlaybackIndex = nil
        pauseForChunkFailure(index: index, token: token, error: error)
    }

    /// Keep the failed segment as the next audible one. Resume retries this exact text;
    /// neither a failed download nor invalid audio counts as having read a paragraph.
    private func pauseForChunkFailure(index: Int, token: UUID, error: Error) {
        guard token == playbackToken, currentIndex == index else { return }
        pause()
        invalidateDownloads()
        audioCache[index] = nil
        loadedPlayerIndex = nil
        resumePlaybackTime = 0
        audioPlayer?.clear()
        AppLogger.error(
            "[TTS] 段落取得失敗，保留位置並暫停",
            context: [
                "index": index,
                "reason": String(describing: error)
            ],
            level: .warning
        )
        onError?(TTSPlaybackError.chunkUnavailable(index: index, underlying: error))
    }

    /// End the session with a visible error when the audio graph itself cannot continue.
    private func failPlayback(_ error: Error, token: UUID) {
        guard token == playbackToken else { return }
        ttsLog("[TTS][HTTPEngine] playback failed error=\(error.localizedDescription)")
        resetPlaybackState()
        onError?(error)
        onStop?()
    }

    // MARK: - Playback

    /// Client-side playback rate: 1.0 when the source synthesizes at the requested speed
    /// itself; otherwise the UI rate (0.5 == 100%) as a plain multiplier. No 2.0 ceiling
    /// any more — `TTSChunkAudioPlayer` replaced `AVAudioPlayer`, whose documented
    /// 0.5–2.0 `rate` range silently swallowed everything above 200%.
    private var clientPlaybackRate: Float {
        serverControlsSpeed ? 1.0 : lastRate / 0.5
    }

    private func playAudioData(_ data: Data, index: Int, token: UUID) {
        guard token == playbackToken else {
            ttsLog("[TTS][HTTPEngine] play ignored stale token index=\(index)")
            return
        }

        do {
            stopSilence()   // real audio is about to play; stop the keep-alive silence

            let player = audioPlayer ?? TTSChunkAudioPlayer()
            player.delegate = self
            try player.load(data: data, trimsSilence: trimsSilence, paragraphEdges: paragraphEdges(at: index))
            player.rate = clientPlaybackRate
            audioPlayer = player
            loadedPlayerIndex = index
            queuedPlayerIndex = nil

            let success = player.play()
            isPlaying = success
            ttsLog("[TTS][HTTPEngine] play submitted index=\(index) success=\(success) duration=\(player.duration) rate=\(player.rate)")

            if !success {
                failPlayback(TTSPlaybackError.playbackFailed(index: index), token: token)
            } else {
                gapTrace.segmentStarted(index, next: boundaryNext)
                // Wall-clock length, so the Now Playing clock matches what is heard.
                onPlaybackStarted?(player.effectiveDuration)
                enqueueNextIfReady()
            }
        } catch {
            // The bytes, not just the error: a rate-limit page, a JSON quota notice and a
            // truncated body all surface as the same opaque `kAudioFileError_InvalidFile`
            // ('dta?', 1685348671). `TTSAudioProvider` now rejects non-audio payloads before
            // they are cached, so reaching here means something got past that — and this is
            // the only line that can say what, on a device, from a locked screen.
            ttsLog("[TTS][HTTPEngine] player init failed index=\(index) error=\(error.localizedDescription) payload=\(TTSAudioPayload.diagnosticHead(of: data))")
            audioCache[index] = nil
            pauseForChunkFailure(index: index, token: token, error: error)
        }
    }

    /// Rebuilds the chunk player for the already-cached current chunk and seeks to `time`,
    /// so a resume after the OS discarded the paused player continues mid-sentence.
    private func resumeCachedChunk(_ data: Data, at index: Int, from time: TimeInterval, token: UUID) {
        guard token == playbackToken else { return }
        do {
            stopSilence()   // real audio is about to play; stop the keep-alive silence

            let player = audioPlayer ?? TTSChunkAudioPlayer()
            player.delegate = self
            try player.load(data: data, trimsSilence: trimsSilence, paragraphEdges: paragraphEdges(at: index))
            player.rate = clientPlaybackRate
            player.currentTime = min(max(0, time), max(0, player.duration - 0.05))
            audioPlayer = player
            loadedPlayerIndex = index
            queuedPlayerIndex = nil
            currentIndex = index

            let success = player.play()
            isPlaying = success
            ttsLog("[TTS][HTTPEngine] resume cached chunk index=\(index) seekTo=\(time) duration=\(player.duration) success=\(success)")
            if success {
                onPlaybackStarted?(player.effectiveDuration)
                enqueueNextIfReady()
            } else {
                failPlayback(TTSPlaybackError.playbackFailed(index: index), token: token)
            }
        } catch {
            ttsLog("[TTS][HTTPEngine] resume cached chunk failed index=\(index) error=\(error.localizedDescription)")
            pauseForChunkFailure(index: index, token: token, error: error)
        }
    }

    private func jumpToChunk(at index: Int) {
        guard index >= 0, index < segments.count else { return }
        gapTrace.cancel()
        invalidateDownloads()
        audioPlayer?.stop()
        loadedPlayerIndex = nil
        pendingPlaybackIndex = nil
        resumePlaybackTime = 0
        currentIndex = index
        publishSegmentChanged(index: index)

        isPaused = false
        isPlaying = true
        beginBackgroundTask()
        playChunk(at: index, token: playbackToken)
    }

    private func publishSegmentChanged(index: Int) {
        guard segments.indices.contains(index) else { return }
        onSegmentChanged?(TTSActiveSegment(
            index: index,
            total: segments.count,
            text: segments[index].text,
            narrationRange: segments[index].sourceRange
        ))
    }

    private func handlePlaybackEnded(successfully flag: Bool) {
        let finishedIndex = currentIndex
        ttsLog("[TTS][HTTPEngine] playback ended index=\(finishedIndex) successfully=\(flag)")
        guard flag else {
            failPlayback(TTSPlaybackError.playbackFailed(index: finishedIndex), token: playbackToken)
            return
        }

        guard isPlaying, !isPaused else { return }
        gapTrace.segmentEnded(finishedIndex)
        playChunk(at: finishedIndex + 1, token: playbackToken)
    }

    private func handlePageChunksFinished(token: UUID) {
        guard token == playbackToken else { return }
        ttsLog("[TTS][HTTPEngine] page chunks finished count=\(segments.count)")

        switch onPageFinished?() ?? .finished {
        case let .ready(next) where !next.text.isEmpty:
            speak(
                text: next.text,
                title: "",
                rate: lastRate,
                pronunciationHints: next.pronunciationHints,
                speakerAttributions: next.speakerAttributions
            )
        case .waiting:
            enterWaitingForNextUnit()
        case .ready, .finished:
            resetPlaybackState()
            onStop?()
        }
    }

    /// Hold the session open while the host fetches + lays out the next chapter, exactly as
    /// the chunk-gap path does: background task claimed, looped silence emitting, no stop.
    private func enterWaitingForNextUnit() {
        guard !isWaitingForNextUnit else { return }
        isWaitingForNextUnit = true
        audioPlayer?.stop()
        loadedPlayerIndex = nil
        isPlaying = true
        beginBackgroundTask()
        startSilence()
        ttsLog("[TTS][HTTPEngine] waiting for next unit")
    }

    func supplyPendingUnit(_ unit: TTSNarrationUnit) {
        guard isWaitingForNextUnit else {
            ttsLog("[TTS][HTTPEngine] supplyPendingUnit ignored not waiting")
            return
        }
        guard !unit.text.isEmpty else {
            ttsLog("[TTS][HTTPEngine] supplyPendingUnit empty text; stopping")
            isWaitingForNextUnit = false
            resetPlaybackState()
            onStop?()
            return
        }
        guard !isPaused else {
            ttsLog("[TTS][HTTPEngine] supplyPendingUnit held; playback is paused")
            pendingUnit = unit
            return
        }
        ttsLog("[TTS][HTTPEngine] supplyPendingUnit resuming textCount=\(unit.text.count)")
        isWaitingForNextUnit = false
        // `speak` resets state and mints a fresh token — the wait IS the chapter boundary.
        speak(
            text: unit.text,
            title: "",
            rate: lastRate,
            pronunciationHints: unit.pronunciationHints,
            speakerAttributions: unit.speakerAttributions
        )
    }

    private func invalidateDownloads() {
        playbackToken = UUID()
        activeTasks.values.forEach { $0.task.cancel() }
        activeTasks.removeAll()
        hedgeTasks.values.forEach { $0.task.cancel() }
        hedgeTasks.removeAll()
        awaitedRequestWatch?.cancel()
        awaitedRequestWatch = nil
        pendingPlaybackIndex = nil
    }

    private func resetPlaybackState() {
        invalidateDownloads()
        isWaitingForNextUnit = false
        pendingUnit = nil
        failedPreloads.removeAll()
        audioCache.removeAll()
        segments.removeAll()
        speechChunks.removeAll()
        paragraphEdges.removeAll()
        currentIndex = 0
        isPaused = false
        pendingPlaybackIndex = nil
        resumePlaybackTime = 0
        isPlaying = false
        loadedPlayerIndex = nil
        audioPlayer?.clear()
        stopSilence()
        gapTrace.reset()
        endBackgroundTask()
    }

    // MARK: - Silence keep-alive

    /// Start emitting looped silence so the audio session has active output while waiting
    /// for the next chunk to download. Idempotent and only while not paused.
    private func startSilence() {
        guard !isPaused else { return }
        silence.start()
    }

    /// Stop the keep-alive silence. Called when real chunk playback begins, on pause, stop, and reset.
    private func stopSilence() {
        silence.stop()
    }

    // MARK: - Background task

    private func beginBackgroundTask() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = PlatformBackgroundTask.begin(withName: "HTTP TTS Playback") { [weak self] in
            ttsLog("[TTS][HTTPEngine] background task expired")
            self?.endBackgroundTask()
        }
        ttsLog("[TTS][HTTPEngine] background task started id=\(backgroundTask.rawValue)")
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        PlatformBackgroundTask.end(backgroundTask)
        ttsLog("[TTS][HTTPEngine] background task ended id=\(backgroundTask.rawValue)")
        backgroundTask = .invalid
    }

    /// Ending the background task and tearing down the audio graph are main-actor work. The
    /// coordinator owns the engine and is released on main, so this runs inline; Swift 6.4
    /// back-deploys isolated deinit for the main actor, so iOS 17 has it.
    isolated deinit {
        playbackToken = UUID()
        resetPlaybackState()
    }
}

extension HTTPTTSEngine: TTSChunkAudioPlayerDelegate {
    // Decode failures surface from `TTSChunkAudioPlayer.load(data:)` before playback starts;
    // current-chunk failures are reported to the coordinator instead of being skipped.
    func chunkAudioPlayerDidFinishPlaying(_ player: TTSChunkAudioPlayer, successfully flag: Bool) {
        // The player validates its schedule token and calls us on the main queue. Another
        // async hop here allowed a seek/new chunk to land between that validation and this
        // cursor advance, turning the previous chunk's completion into a skipped new chunk.
        guard player === audioPlayer else { return }
        handlePlaybackEnded(successfully: flag)
    }

    func chunkAudioPlayerDidAdvanceToQueuedChunk(_ player: TTSChunkAudioPlayer) {
        guard player === audioPlayer else { return }
        handleAdvancedToQueuedChunk()
    }
}

extension TTSParagraphEdges {
    /// For each segment of one narration unit, the ends where a paragraph break in `text`
    /// separates it from its neighbour. The unit's own first and last ends are not paragraph
    /// boundaries: what follows a chapter is the host's wait. A segment cut inside a paragraph
    /// (the length cap, a change of voice) touches its neighbour or is separated by spaces
    /// only, and gets no edge there.
    static func edges(of segments: [TTSSpeakableSegment], in text: String) -> [TTSParagraphEdges] {
        var edges = [TTSParagraphEdges](repeating: [], count: segments.count)
        let length = (text as NSString).length
        for index in segments.indices.dropFirst() {
            let gapStart = NSMaxRange(segments[index - 1].sourceRange)
            let gapEnd = segments[index].sourceRange.location
            // Ranges widened to keep a ruby base whole can touch or overlap: no gap, no break.
            guard gapStart >= 0, gapStart < gapEnd, gapEnd <= length,
                  let gap = Range(NSRange(location: gapStart, length: gapEnd - gapStart), in: text),
                  text[gap].contains(where: \.isNewline) else { continue }
            edges[index - 1].insert(.end)
            edges[index].insert(.start)
        }
        return edges
    }
}
