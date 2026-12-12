import Foundation
import XCTest
@testable import yuedu_app

@MainActor
final class HTTPTTSQueueTests: XCTestCase {
    func testFailedSegmentPausesAndResumeRequestsTheSameText() async {
        await assertFailurePreservesSegment(TTSAudioProviderError.emptyData)
    }

    func testProviderCancellationDoesNotLeavePlaybackWaitingForever() async {
        await assertFailurePreservesSegment(URLError(.cancelled))
    }

    private func assertFailurePreservesSegment(_ error: Error) async {
        let settings = GlobalSettings.shared
        let oldTemplate = settings.httpTtsUrlTemplate
        settings.httpTtsUrlTemplate = "https://example.invalid/{{text}}"
        defer { settings.httpTtsUrlTemplate = oldTemplate }

        let provider = QueueProbeProvider(failure: error)
        let engine = HTTPTTSEngine(audioProvider: provider)
        defer { engine.stop() }
        var segments: [Int] = []
        var advancedPastUnit = false
        var stopped = false
        engine.onSegmentChanged = { segments.append($0.index) }
        engine.onPageFinished = {
            advancedPastUnit = true
            return .finished
        }
        engine.onStop = { stopped = true }
        let failed = expectation(description: "Current segment failed")
        engine.onError = { error in
            guard case .chunkUnavailable(index: 0, underlying: _) = error as? TTSPlaybackError else {
                XCTFail("Failure must retain the first paragraph")
                failed.fulfill()
                return
            }
            failed.fulfill()
        }
        engine.speak(text: "第一段。\n第二段。\n第三段。", title: "", rate: 0.5)
        await fulfillment(of: [failed], timeout: 5)
        // Not skipped: playback never reached paragraph 1, never asked for the next unit,
        // and the session was paused rather than ended.
        XCTAssertFalse(engine.isPlaying)
        XCTAssertFalse(advancedPastUnit)
        XCTAssertFalse(stopped)
        XCTAssertEqual(Set(segments), [0])

        let failedAgain = expectation(description: "Resume retries the same paragraph")
        engine.onError = { _ in failedAgain.fulfill() }
        engine.resume()
        await fulfillment(of: [failedAgain], timeout: 5)
        let requests = await provider.requests
        XCTAssertEqual(requests.filter { $0 == "第一段。" }.count, 2)
        XCTAssertEqual(Set(segments), [0])
        XCTAssertFalse(advancedPastUnit)
        XCTAssertFalse(stopped)
    }

    func testPrefetchStaysWithinThreeSegmentsOfPlayback() async {
        let settings = GlobalSettings.shared
        let oldTemplate = settings.httpTtsUrlTemplate
        let oldConcurrency = settings.ttsPreSynthesisConcurrency
        settings.ttsPreSynthesisConcurrency = 2
        settings.httpTtsUrlTemplate = "https://example.invalid/{{text}}"
        defer {
            settings.httpTtsUrlTemplate = oldTemplate
            settings.ttsPreSynthesisConcurrency = oldConcurrency
        }

        let windowFilled = expectation(description: "Third lookahead segment requested")
        let escapedWindow = expectation(description: "Must not recursively synthesize the chapter")
        escapedWindow.isInverted = true
        let provider = QueueProbeProvider { text in
            if text == "段落3。" { windowFilled.fulfill() }
            if ["段落4。", "段落5。", "段落6。"].contains(text) { escapedWindow.fulfill() }
        }
        let engine = HTTPTTSEngine(audioProvider: provider)
        defer { engine.stop() }
        engine.speak(text: (0...6).map { "段落\($0)。" }.joined(separator: "\n"), title: "", rate: 0.5)
        await fulfillment(of: [windowFilled], timeout: 5)
        // Observe absence of additional requests after all lookahead completions. This is
        // an inverted assertion, not a delay used to make production state settle.
        await fulfillment(of: [escapedWindow], timeout: 0.3)
        let requests = await provider.requests
        XCTAssertEqual(Set(requests), Set((0...3).map { "段落\($0)。" }))
        XCTAssertEqual(requests.count, 4)
    }

    func testConfiguredConcurrencyControlsRequestsAndPersists() async {
        let settings = GlobalSettings.shared
        let oldTemplate = settings.httpTtsUrlTemplate
        let oldConcurrency = settings.ttsPreSynthesisConcurrency
        settings.httpTtsUrlTemplate = "https://example.invalid/{{text}}"
        defer {
            settings.httpTtsUrlTemplate = oldTemplate
            settings.ttsPreSynthesisConcurrency = oldConcurrency
        }

        for limit in [1, 2, 8] {
            let filled = expectation(description: "Use all \(limit) slots")
            filled.expectedFulfillmentCount = limit
            let exceeded = expectation(description: "Stay within \(limit) slots")
            exceeded.isInverted = true
            let expectedTexts = Set((0..<limit).map { "段落\($0)。" })
            let provider = QueueProbeProvider(holdAll: true) { text in
                if expectedTexts.contains(text) { filled.fulfill() }
                else { exceeded.fulfill() }
            }
            let engine = HTTPTTSEngine(audioProvider: provider)
            settings.ttsPreSynthesisConcurrency = limit
            XCTAssertEqual(UserDefaults.standard.integer(forKey: "yd_tts_pre_synthesis_concurrency"), limit)
            engine.speak(text: (0...10).map { "段落\($0)。" }.joined(separator: "\n"), title: "", rate: 0.5)
            await fulfillment(of: [filled], timeout: 5)
            await fulfillment(of: [exceeded], timeout: 0.2)
            let requests = await provider.requests
            XCTAssertEqual(Set(requests), expectedTexts)
            XCTAssertEqual(requests.count, limit)
            engine.stop()
        }

        settings.ttsPreSynthesisConcurrency = 0
        XCTAssertEqual(settings.ttsPreSynthesisConcurrency, 1)
        settings.ttsPreSynthesisConcurrency = 100
        XCTAssertEqual(settings.ttsPreSynthesisConcurrency, 8)
    }

    /// FB-315: 小米 MiMo left the chapter's first segment unanswered until the 30 s timeout,
    /// and narration sat silent that long. The segment being listened for is asked again after
    /// the bound; the first answer plays, and the request still out is cancelled by it — not
    /// by a reset, since playback carries on.
    func testStalledAudibleSegmentIsAskedAgainAndTheFirstAnswerPlays() async {
        let settings = GlobalSettings.shared
        let oldTemplate = settings.httpTtsUrlTemplate
        let oldConcurrency = settings.ttsPreSynthesisConcurrency
        settings.ttsPreSynthesisConcurrency = 2
        settings.httpTtsUrlTemplate = "https://example.invalid/{{text}}"
        defer {
            settings.httpTtsUrlTemplate = oldTemplate
            settings.ttsPreSynthesisConcurrency = oldConcurrency
        }

        let stalledCancelled = expectation(description: "The unanswered request is cancelled")
        let provider = StallingFirstAskProvider(
            stalledText: "段落0。",
            answer: Self.toneWAV(seconds: 1),
            onStalledCancelled: { stalledCancelled.fulfill() }
        )
        let engine = HTTPTTSEngine(audioProvider: provider, awaitedRequestHedgeDelay: .milliseconds(200))
        defer { engine.stop() }
        let started = expectation(description: "The second answer plays")
        started.assertForOverFulfill = false
        engine.onPlaybackStarted = { _ in started.fulfill() }
        engine.onError = { XCTFail("Narration must not fail: \($0)") }
        engine.speak(text: "段落0。\n段落1。\n段落2。", title: "", rate: 0.5)

        await fulfillment(of: [started, stalledCancelled], timeout: 5)
        let asks = await provider.requests.filter { $0 == "段落0。" }.count
        XCTAssertEqual(asks, 2)
        XCTAssertTrue(engine.isPlaying)
    }

    /// Only the paid cloud voices are asked twice: 微軟線上語音 streams under its own bounds,
    /// and an imported source may be the reader's own server.
    func testOnlyCloudVoicesAreAskedAgainForAStalledSegment() {
        XCTAssertTrue(HTTPTTSEngine.hedgesAwaitedRequests(for: .mimo))
        XCTAssertTrue(HTTPTTSEngine.hedgesAwaitedRequests(for: .azure))
        XCTAssertTrue(HTTPTTSEngine.hedgesAwaitedRequests(for: .openAI))
        XCTAssertFalse(HTTPTTSEngine.hedgesAwaitedRequests(for: .edge))
        XCTAssertFalse(HTTPTTSEngine.hedgesAwaitedRequests(for: .bookSource))
        XCTAssertFalse(HTTPTTSEngine.hedgesAwaitedRequests(for: .system))
    }

    /// A mono 16-bit 24 kHz 440 Hz tone in a RIFF/WAVE container, as a TTS server could send.
    private static func toneWAV(seconds: Double) -> Data {
        let sampleRate = 24_000
        let samples = (0..<Int(Double(sampleRate) * seconds)).map {
            Int16(8_000 * sin(2 * Double.pi * 440 * Double($0) / Double(sampleRate)))
        }
        var data = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let size = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); u32(36 + size); data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1)
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        data.append(contentsOf: Array("data".utf8)); u32(size)
        samples.forEach { u16(UInt16(bitPattern: $0)) }
        return data
    }
}

/// Answers every request at once, except the first ask for `stalledText`, which never
/// answers — the request MiMo held in FB-315 — until it is cancelled.
private actor StallingFirstAskProvider: TTSAudioProvider {
    nonisolated let displayName = "Stalling probe"
    private let stalledText: String
    private let answer: Data
    private let onStalledCancelled: @Sendable () -> Void
    private var stalled: CheckedContinuation<Data, Error>?
    private(set) var requests: [String] = []

    init(stalledText: String, answer: Data, onStalledCancelled: @escaping @Sendable () -> Void) {
        self.stalledText = stalledText
        self.answer = answer
        self.onStalledCancelled = onStalledCancelled
    }

    func audioData(for text: String, title: String, rate: Float) async throws -> Data {
        requests.append(text)
        guard text == stalledText, requests.filter({ $0 == stalledText }).count == 1 else { return answer }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { stalled = $0 }
        } onCancel: {
            Task { await self.cancelStalled() }
        }
    }

    private func cancelStalled() {
        guard let stalled else { return }
        self.stalled = nil
        stalled.resume(throwing: CancellationError())
        onStalledCancelled()
    }
}

private actor QueueProbeProvider: TTSAudioProvider {
    nonisolated let displayName = "Queue probe"
    private let failure: Error?
    private let holdAll: Bool
    private let onRequest: @Sendable (String) -> Void
    private var pending: [UUID: CheckedContinuation<Data, Error>] = [:]
    private(set) var requests: [String] = []

    init(failure: Error? = nil, holdAll: Bool = false, onRequest: @escaping @Sendable (String) -> Void = { _ in }) {
        self.failure = failure
        self.holdAll = holdAll
        self.onRequest = onRequest
    }

    func audioData(for text: String, title: String, rate: Float) async throws -> Data {
        requests.append(text)
        onRequest(text)
        if let failure { throw failure }
        // Hold the audible request so preloads complete without starting an audio graph.
        guard holdAll || text == "段落0。" else { return Data([0]) }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { pending[id] = $0 }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: UUID) {
        pending.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }
}
