import AVFoundation
import Foundation
import Testing
@testable import yuedu_app

@Suite(.serialized, .timeLimit(.minutes(1)))
struct EdgeTTSTests {
    @Test func handshakeUsesFiveMinuteWindowsAndExpectedDigest() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        // Vectors from rany2/edge-tts `generate_sec_ms_gec_v2` (October 2026).
        #expect(EdgeTTSProtocol.securityToken(date: date) == "2CD23A2CA0B2595A-F3C846C370E05F9CC83ACC5F995C5F5D87A4D0F14CE8936A0F902E64099E38A2")
        #expect(EdgeTTSProtocol.securityToken(date: Date(timeIntervalSince1970: 0)) == "52BC7A17B50DFEC9-28C4394775C8751CD2F6859C030C06DB1489ACAB3B3A7651831FC26895177ED6")
        #expect(EdgeTTSProtocol.securityToken(date: Date(timeIntervalSince1970: 1_792_229_037.9)) == "E9728C49355B0143-B5D8DB4CEFD5633DD7C05EEEEF16B6D2D4E6DC96B340F2C8ECB2CE7F055B143E")
        #expect(EdgeTTSProtocol.securityToken(date: date) == EdgeTTSProtocol.securityToken(date: date.addingTimeInterval(1)))
        #expect(EdgeTTSProtocol.securityToken(date: date) != EdgeTTSProtocol.securityToken(date: date.addingTimeInterval(300)))
        let request = EdgeTTSProtocol.request(date: date)
        let url = try #require(request.url)
        #expect(url.scheme == "wss")
        #expect(url.host == "speech.platform.bing.com")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.first { $0.name == "Sec-MS-GEC" }?.value == EdgeTTSProtocol.securityToken(date: date))
        #expect(items.first { $0.name == "Sec-MS-GEC-Version" }?.value == "2-" + EdgeTTSProtocol.clientVersion)
        #expect(request.value(forHTTPHeaderField: "Cookie")?.hasPrefix("muid=") == true)
    }

    @Test func ssmlEscapesMarkupAndRemovesUnsupportedControlCharacters() {
        let parts = EdgeTTSProtocol.escapedTextChunks("你好<&>\"'\u{0}\u{B}\n😀")
        #expect(parts == ["你好&lt;&amp;&gt;&quot;&apos;  \n😀"])
        let messages = EdgeTTSProtocol.messages(escapedText: parts[0], voice: .defaultVoice, rate: 0.65)
        #expect(messages.count == 2)
        #expect(messages[0].contains("Path:speech.config\r\n\r\n"))
        #expect(messages[1].contains("name='zh-TW-HsiaoChenNeural'"))
        #expect(messages[1].contains("rate='+30%'"))
        #expect(messages[1].contains(parts[0]))
    }

    @Test func escapedByteLimitPreservesUnicodeAndWholeEntities() {
        let text = String(repeating: "書&😀", count: 1000)
        let chunks = EdgeTTSProtocol.escapedTextChunks(text)
        #expect(chunks.count > 1)
        #expect(chunks.allSatisfy { $0.utf8.count <= 4096 })
        #expect(chunks.joined() == String(repeating: "書&amp;😀", count: 1000))
        #expect(chunks.allSatisfy { !$0.hasSuffix("&") && !$0.hasSuffix("&am") })
    }

    @Test func ratesCoverReaderRangeAndNonfiniteInput() {
        #expect(EdgeTTSProtocol.rateString(0.1) == "-80%")
        #expect(EdgeTTSProtocol.rateString(0.5) == "+0%")
        #expect(EdgeTTSProtocol.rateString(1) == "+100%")
        #expect(EdgeTTSProtocol.rateString(2.5) == "+400%")
        #expect(EdgeTTSProtocol.rateString(.nan) == "+0%")
    }

    @Test func audioFrameParsesTwoByteLengthAndAcceptsTerminalMarker() throws {
        let audio = Data([0xFF, 0xF3, 0x44, 0xC0])
        let frame = Self.frame(headers: "X-RequestId:abc\r\nContent-Type:audio/mpeg\r\nPath:audio\r\n", payload: audio)
        #expect(try EdgeTTSProtocol.event(.data(frame)) == .audio(audio))
        #expect(try EdgeTTSProtocol.event(.data(Self.frame(headers: "Path:audio\r\n", payload: Data()))) == .metadata)
        #expect(try EdgeTTSProtocol.event(.string("Path:turn.end\r\n\r\n{}")) == .finished)
        #expect(try EdgeTTSProtocol.event(.string("Path:audio.metadata\r\n\r\n{}")) == .metadata)
    }

    @Test func malformedFramesAndUnexpectedPathsAreErrors() {
        let frames = [
            Data(), Data([0]), Data([0, 20, 65]),
            Self.frame(headers: "Path:audio\r\nContent-Type:text/html\r\n", payload: Data("error".utf8)),
            Self.frame(headers: "Path:audio\r\n", payload: Data([1])),
        ]
        for frame in frames {
            #expect(throws: EdgeTTSError.invalidResponse) { try EdgeTTSProtocol.event(.data(frame)) }
        }
        #expect(throws: EdgeTTSError.invalidResponse) { try EdgeTTSProtocol.event(.string("Path:unknown\r\n\r\n{}")) }
        #expect(throws: EdgeTTSError.invalidResponse) { try EdgeTTSProtocol.event(.string("broken")) }
    }

    @MainActor
    @Test func providerSelectionPreservesDirectAudioAndCustomSources() throws {
        let template = EdgeTTSVoice.defaultVoice.sourceIdentifier
        let edge = try #require(TTSAudioProviderSelection.make(template: template, isDirectChapterAudio: false) as? EdgeTTSAudioProvider)
        #expect(edge.voice == .defaultVoice)
        #expect(try TTSAudioProviderSelection.make(template: template, isDirectChapterAudio: true) is CustomHTTPProvider)
        #expect(try TTSAudioProviderSelection.make(template: "https://tts.example.com/{{text}}", isDirectChapterAudio: false) is CustomHTTPProvider)
        #expect(throws: EdgeTTSError.invalidVoice) {
            try TTSAudioProviderSelection.make(template: "yuedu-edge-tts:missing", isDirectChapterAudio: false)
        }
        #expect(TTSPlaybackRouting.shouldUseHTTP(text: "你好", httpTemplate: template, useSystemVoice: false))
        #expect(!TTSPlaybackRouting.shouldUseHTTP(text: "你好", httpTemplate: template, useSystemVoice: true))
    }

    @Test @MainActor func voiceSelectionPersistsWithoutChangingImportedSources() throws {
        let gs = GlobalSettings.shared
        let previous = (gs.httpTtsUrlTemplate, gs.httpTtsHeaders, gs.ttsUseSystemVoice, gs.edgeTtsVoiceID)
        let sources = gs.importedTTSSources
        defer {
            gs.httpTtsUrlTemplate = previous.0
            gs.httpTtsHeaders = previous.1
            gs.ttsUseSystemVoice = previous.2
            gs.edgeTtsVoiceID = previous.3
        }
        let voice = try #require(EdgeTTSVoice.voice(id: "zh-CN-YunxiNeural"))
        gs.ttsUseSystemVoice = true
        gs.httpTtsHeaders = ["Authorization": "test"]
        gs.selectEdgeTTSVoice(voice)
        #expect(gs.usesEdgeTTS)
        #expect(gs.httpTtsHeaders.isEmpty)
        #expect(gs.selectedEdgeTTSVoice == voice)
        #expect(gs.importedTTSSources == sources)
        #expect(UserDefaults.standard.string(forKey: "yd_edge_tts_voice_id") == voice.id)
        #expect(UserDefaults.standard.string(forKey: "yd_http_tts_url_template") == voice.sourceIdentifier)
        gs.ttsUseSystemVoice = true
        #expect(!gs.usesEdgeTTS)
    }

    @Test func providerSendsCapturedVoiceAndRejectsEmptyAudio() async throws {
        let audio = Data([0xFF, 0xF3, 0x44, 0xC0] + Array(repeating: UInt8(0), count: 12))
        let transport = RecordingEdgeTransport(data: audio)
        let voice = try #require(EdgeTTSVoice.voice(id: "zh-CN-YunxiNeural"))
        let provider = EdgeTTSAudioProvider(voice: voice, transport: transport)
        #expect(try await provider.audioData(for: "你好<&", title: "private book", rate: 1) == audio)
        let sent = await transport.sent
        #expect(sent.count == 1)
        #expect(sent[0][1].contains("name='zh-CN-YunxiNeural'"))
        #expect(sent[0][1].contains("rate='+100%'"))
        #expect(!sent[0][1].contains("private book"))
        let emptyProvider = EdgeTTSAudioProvider(voice: voice, transport: RecordingEdgeTransport(data: Data()))
        await #expect(throws: EdgeTTSError.emptyAudio) {
            try await emptyProvider.audioData(for: "你好", title: "", rate: 0.5)
        }
        let invalidProvider = EdgeTTSAudioProvider(voice: voice, transport: RecordingEdgeTransport(data: Data("<html>service unavailable</html>".utf8)))
        await #expect(throws: EdgeTTSError.invalidResponse) {
            try await invalidProvider.audioData(for: "你好", title: "", rate: 0.5)
        }
    }

    @Test func cancellationStopsFurtherRequests() async throws {
        let transport = CancellingEdgeTransport()
        let provider = EdgeTTSAudioProvider(voice: .defaultVoice, transport: transport)
        await #expect(throws: CancellationError.self) {
            try await provider.audioData(for: String(repeating: "小說", count: 3000), title: "", rate: 0.5)
        }
        #expect(await transport.calls == 1)
    }

    @Test @MainActor func emptyEdgeResponseStopsPlaybackWithoutRetryOrSkipping() async {
        let gs = GlobalSettings.shared
        let previousTemplate = gs.httpTtsUrlTemplate
        defer { gs.httpTtsUrlTemplate = previousTemplate }
        gs.httpTtsUrlTemplate = EdgeTTSVoice.defaultVoice.sourceIdentifier
        let transport = RecordingEdgeTransport(data: Data())
        let engine = HTTPTTSEngine(audioProvider: EdgeTTSAudioProvider(voice: .defaultVoice, transport: transport))
        var advancedPastUnit = false
        var stopped = false
        engine.onPageFinished = {
            advancedPastUnit = true
            return .finished
        }
        engine.onStop = { stopped = true }
        let retainedIndex: Int? = await withCheckedContinuation { continuation in
            engine.onError = { error in
                guard case let .chunkUnavailable(index, _) = error as? TTSPlaybackError else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: index)
            }
            engine.speak(text: "第一段測試。", title: "", rate: 0.5)
        }
        // Not skipped: the failed segment is retained for resume, the engine never moved on
        // to the next unit, and the session was paused rather than ended.
        #expect(retainedIndex == 0)
        #expect(!engine.isPlaying)
        #expect(!advancedPastUnit)
        #expect(!stopped)
        #expect(await transport.sent.count == 1)
        engine.stop()
    }

    /// FB-297: one TLS failure on the websocket used to pause the chapter. The same segment
    /// is requested again and playback stays on.
    @Test @MainActor func transientTransportFailureRequestsTheSameSegmentAgain() async {
        let gs = GlobalSettings.shared
        let previousTemplate = gs.httpTtsUrlTemplate
        defer { gs.httpTtsUrlTemplate = previousTemplate }
        gs.httpTtsUrlTemplate = EdgeTTSVoice.defaultVoice.sourceIdentifier
        // The second request is held open: the engine is observed mid-retry, with no audio
        // graph started.
        let transport = FailingEdgeTransport(failures: [URLError(.secureConnectionFailed)], thenHold: true)
        let engine = HTTPTTSEngine(audioProvider: EdgeTTSAudioProvider(voice: .defaultVoice, transport: transport))
        defer { engine.stop() }
        var errors: [Error] = []
        engine.onError = { errors.append($0) }
        engine.speak(text: "第一段測試。", title: "", rate: 0.5)
        await transport.waitForCall(2)
        let sent = await transport.sent
        #expect(sent.count == 2)
        #expect(sent[0] == sent[1])
        #expect(errors.isEmpty)
        #expect(engine.isPlaying)
    }

    @Test @MainActor func explicitServiceFailureIsNotRetried() async {
        let outcome = await Self.failedSegment(transportFailure: EdgeTTSError.serviceStatus(403))
        #expect(outcome.retainedIndex == 0)
        #expect(outcome.underlying as? EdgeTTSError == .serviceStatus(403))
        #expect(outcome.calls == 1)
        #expect(!outcome.isPlaying)
        #expect(!outcome.stopped)
    }

    @Test @MainActor func persistentTransportFailurePausesAfterTheBoundedRetries() async {
        let outcome = await Self.failedSegment(transportFailure: URLError(.secureConnectionFailed))
        #expect(outcome.retainedIndex == 0)
        #expect((outcome.underlying as? URLError)?.code == .secureConnectionFailed)
        #expect(outcome.calls == 3)
        #expect(!outcome.isPlaying)
        #expect(!outcome.stopped)
    }

    private struct FailedSegment {
        var retainedIndex: Int?
        var underlying: Error?
        var calls: Int
        var isPlaying: Bool
        var stopped: Bool
    }

    /// Speaks one segment through a transport that fails every request the same way and
    /// reports how the engine ended up.
    @MainActor
    private static func failedSegment(transportFailure: Error) async -> FailedSegment {
        let gs = GlobalSettings.shared
        let previousTemplate = gs.httpTtsUrlTemplate
        defer { gs.httpTtsUrlTemplate = previousTemplate }
        gs.httpTtsUrlTemplate = EdgeTTSVoice.defaultVoice.sourceIdentifier
        let transport = FailingEdgeTransport(failures: Array(repeating: transportFailure, count: 10), thenHold: true)
        let engine = HTTPTTSEngine(audioProvider: EdgeTTSAudioProvider(voice: .defaultVoice, transport: transport))
        defer { engine.stop() }
        var stopped = false
        engine.onPageFinished = {
            stopped = true
            return .finished
        }
        engine.onStop = { stopped = true }
        let failure: (Int, Error)? = await withCheckedContinuation { continuation in
            engine.onError = { error in
                guard case let .chunkUnavailable(index, underlying) = error as? TTSPlaybackError else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: (index, underlying))
            }
            engine.speak(text: "第一段測試。", title: "", rate: 0.5)
        }
        return FailedSegment(
            retainedIndex: failure?.0,
            underlying: failure?.1,
            calls: await transport.sent.count,
            isPlaying: engine.isPlaying,
            stopped: stopped
        )
    }

    @Test func cancellationAfterReceivingAudioDoesNotRequestAnotherChunk() async throws {
        let transport = SuspendedEdgeTransport()
        let provider = EdgeTTSAudioProvider(voice: .defaultVoice, transport: transport)
        let task = Task {
            try await provider.audioData(for: String(repeating: "小說", count: 3000), title: "", rate: 0.5)
        }
        await transport.waitUntilStarted()
        task.cancel()
        await transport.finish()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await transport.calls == 1)
    }

    private static func frame(headers: String, payload: Data) -> Data {
        let bytes = Data(headers.utf8)
        return Data([UInt8(bytes.count >> 8), UInt8(bytes.count & 255)]) + bytes + payload
    }
}

private actor RecordingEdgeTransport: EdgeTTSTransport {
    let data: Data
    var sent: [[String]] = []
    init(data: Data) { self.data = data }
    func synthesize(request: URLRequest, messages: [String]) async throws -> Data {
        sent.append(messages)
        return data
    }
}

private actor CancellingEdgeTransport: EdgeTTSTransport {
    var calls = 0
    func synthesize(request: URLRequest, messages: [String]) async throws -> Data {
        calls += 1
        throw CancellationError()
    }
}

private actor SuspendedEdgeTransport: EdgeTTSTransport {
    var calls = 0
    private var waiter: CheckedContinuation<Void, Never>?
    private var response: CheckedContinuation<Data, Never>?

    func waitUntilStarted() async {
        if calls > 0 { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func synthesize(request: URLRequest, messages: [String]) async throws -> Data {
        calls += 1
        return await withCheckedContinuation {
            response = $0
            waiter?.resume()
            waiter = nil
        }
    }

    func finish() {
        response?.resume(returning: Data([0xFF, 0xF3, 0x44, 0xC0]))
        response = nil
    }
}

/// Fails the first requests with the given errors, then holds every later one open.
private actor FailingEdgeTransport: EdgeTTSTransport {
    private var failures: [Error]
    private let thenHold: Bool
    private(set) var sent: [[String]] = []
    private var callWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var held: [UUID: CheckedContinuation<Data, Error>] = [:]

    init(failures: [Error], thenHold: Bool) {
        self.failures = failures
        self.thenHold = thenHold
    }

    func waitForCall(_ count: Int) async {
        if sent.count >= count { return }
        await withCheckedContinuation { callWaiters.append((count, $0)) }
    }

    func synthesize(request: URLRequest, messages: [String]) async throws -> Data {
        // The request ID differs per request; the SSML is what must repeat.
        sent.append([messages.last ?? ""].map(Self.withoutRequestID))
        let ready = callWaiters.filter { $0.count <= sent.count }
        callWaiters.removeAll { $0.count <= sent.count }
        ready.forEach { $0.continuation.resume() }
        if !failures.isEmpty { throw failures.removeFirst() }
        guard thenHold else { return Data() }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { held[id] = $0 }
        } onCancel: {
            Task { await self.release(id) }
        }
    }

    private func release(_ id: UUID) {
        held.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }

    private static func withoutRequestID(_ message: String) -> String {
        message.split(separator: "\r\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("X-RequestId:") && !$0.hasPrefix("X-Timestamp:") }
            .joined(separator: "\r\n")
    }
}
