import Foundation
import Testing
import UIKit
@testable import yuedu_app

/// The chapter-supply contract, guarded at the engine.
///
/// Two rules, both violated in ways that looked identical to the user — a 載入中 placeholder
/// that never went away and could only be cleared by leaving the book or re-entering the
/// chapter from another one:
///
/// 1. Installing a layout and announcing it are one act. Consumers of the engine's chapters
///    learn a chapter became renderable only through `onChapterReady`.
/// 2. Joining an in-flight layout must not report success when that layout was abandoned.
///    Returning "done, no layout" made callers stop asking forever; the engine names it
///    `.supersededByGeneration`, so the caller asks again.
@MainActor
@Suite("Reader chapter supply")
struct ReaderChapterSupplyTests {

    @Test("a completed layout announces the chapter it laid out")
    func completedPaginationAnnouncesChapter() async throws {
        let (engine, _, _) = await makeEngine(chapterCount: 2)
        defer { engine.cancelPendingWork() }

        let announced = AnnouncementLog()
        engine.onChapterReady = { announced.record($0) }

        await engine.preloadChapter(at: 1)

        #expect(engine.testLayout(for: 1) != nil)
        #expect(announced.spines.contains(1))
    }

    @Test("joining an abandoned layout names it superseded, and asking again lays the chapter out")
    func joiningAbandonedLayoutIsNamedSuperseded() async throws {
        let (engine, _, gate) = await makeEngine(chapterCount: 2)
        defer { engine.cancelPendingWork() }

        gate.holdNextRead(of: 1)

        // Owner: installs the preload task, then parks inside the chapter's read.
        let owner = Task { await engine.preloadChapter(at: 1) }
        await gate.waitUntilHeld(1)

        // Joiner: shares the owner's task rather than starting its own.
        let joiner = Task { await engine.preloadChapter(at: 1) }
        await Task.yield()

        // The owner's task is abandoned — this is what a refresh transaction did to a
        // neighbouring chapter's supply on every online book open.
        engine.cancelPendingWork()
        gate.release(1)

        // Neither caller was cancelled, so neither may be told the chapter is done.
        #expect(await owner.value == .supersededByGeneration)
        #expect(await joiner.value == .supersededByGeneration)
        #expect(engine.testLayout(for: 1) == nil)

        // They are still owed a layout: asking again gets it.
        #expect(await engine.preloadChapter(at: 1) == .laidOut)
        #expect(engine.testLayout(for: 1) != nil)
    }

    // MARK: - Why a chapter did not arrive
    //
    // `preloadChapter` used to return `Void` through six exits, five of them silent, so
    // "the chapter is not here" reached the placeholder page, the TTS session and
    // `notifyChapterDataChanged` as one indistinguishable fact. These pin each exit to
    // the name it now reports.

    @Test("a chapter that lays out reports that it did")
    func laidOutChapterReportsLaidOut() async throws {
        let (engine, resource, _) = await makeEngine(chapterCount: 2)
        defer { engine.cancelPendingWork() }

        #expect(await engine.preloadChapter(at: 1) == .laidOut)
        let reads = resource.chapterHTMLReads[1, default: 0]
        let ensured = engine.testSessionEnsureTotals[1, default: 0]
        // A second ask is answered from the installed layout, not by laying out again.
        #expect(await engine.preloadChapter(at: 1) == .alreadyLaidOut)
        #expect(resource.chapterHTMLReads[1, default: 0] == reads)
        #expect(engine.testSessionEnsureTotals[1, default: 0] == ensured)
    }

    @Test("a chapter whose layout is thrown away mid-flight says so")
    func supersededChapterReportsSuperseded() async throws {
        let (engine, resource, gate) = await makeEngine(chapterCount: 2)
        defer { engine.cancelPendingWork() }

        // Content never arrives, so no attempt can succeed; meanwhile the generation
        // keeps moving. That combination is what a refresh transaction does to a
        // neighbour's supply, and it used to come back as a bare `return`.
        resource.pendingChapterHTML = [1]
        gate.holdNextRead(of: 1)
        let waiter = Task { await engine.preloadChapter(at: 1) }
        await gate.waitUntilHeld(1)
        engine.cancelPendingWork(cause: .refreshTransaction)
        gate.release(1)

        let outcome = await waiter.value

        #expect(outcome.isReady == false)
        // Either reason is legitimate depending on where the bump landed relative to
        // the read; what must never happen again is an answer that names neither.
        #expect([.supersededByGeneration, .contentUnavailable, .cancelled].contains(outcome))
    }

    /// Crashlytics 7d6c4b95: a reader closed while its chapter was being laid out kept
    /// laying it out. Cancelling at teardown bumps the generation, and a waiter on that
    /// chapter retried a superseded attempt — so the teardown cancel alone restarted it.
    @Test("a torn-down reader's waiter does not start the chapter again")
    func teardownStopsSupersededRetry() async throws {
        let (engine, resource, gate) = await makeEngine(chapterCount: 2)
        defer { engine.cancelPendingWork() }

        gate.holdNextRead(of: 1)
        let waiter = Task { await engine.preloadChapter(at: 1) }
        await gate.waitUntilHeld(1)
        engine.cancelPendingWork(cause: .readerTeardown)
        gate.release(1)

        let outcome = await waiter.value

        #expect(outcome.isReady == false)
        #expect(resource.chapterHTMLReads[1, default: 0] == 1)
        #expect(engine.testLayout(for: 1) == nil)
    }

    /// The app left the foreground while the chapter before the reader's was being laid out, and no
    /// refresh follows its return: the next settled page asks for it (FB-374).
    @Test("a settled page lays out the neighbour a phase change retired")
    func settledPageLaysOutRetiredNeighbour() async throws {
        let (engine, _, gate) = await makeEngine(chapterCount: 4)
        defer { engine.cancelPendingWork(cause: .readerTeardown) }
        engine.updateReadingPosition(.chapterStart(2))
        #expect(await engine.preloadChapter(at: 2) == .laidOut)

        gate.holdNextRead(of: 1)
        let arrival = Task { await engine.preloadChapter(at: 1) }
        await gate.waitUntilHeld(1)
        engine.cancelPendingWork(cause: .appPhaseChange)
        gate.release(1)
        #expect(await arrival.value == .supersededByGeneration)

        engine.warmUpNext(currentGlobalPage: engine.pageIndex(forSpine: 2, charOffset: 0))
        // Chapter 3 is the one `warmUpNext` has always asked for.
        let deadline = Date().addingTimeInterval(10)
        while !engine.chapterIsLaidOut(1), Date() < deadline { await Task.yield() }
        #expect(engine.testLayout(for: 1) != nil)
    }

    @Test("an unresolved chapter tells the paged view, not just the log")
    func unresolvedChapterNotifiesTheView() async throws {
        let (engine, resource, _) = await makeEngine(chapterCount: 2)
        defer { engine.cancelPendingWork() }
        resource.pendingChapterHTML = [1]

        let unresolved = UnresolvedLog()
        engine.onChapterLayoutUnresolved = { unresolved.record($0, $1) }

        // Asking for the page is what hands out a placeholder and starts the attempt.
        _ = engine.pageViewController(for: CoreTextReadingPosition.chapterStart(1))
        // The notify Task runs after the awaited preload; yield until it has reported
        // rather than sleeping for a guessed interval.
        for _ in 0..<200 where unresolved.entries.isEmpty {
            await Task.yield()
        }

        #expect(unresolved.entries.first?.spine == 1)
        #expect(unresolved.entries.first?.outcome == .contentUnavailable)
    }

    // MARK: - Support

    @Test("a rapid reverse jump keeps its destination when the earlier distant layout finishes")
    func reverseJumpKeepsLatestDestination() async throws {
        let (engine, resource, gate) = await makeEngine(chapterCount: 20)
        defer { engine.cancelPendingWork() }
        for chapter in 0..<5 { await engine.preloadChapter(at: chapter) }

        engine.updateReadingPosition(.chapterStart(12))
        gate.holdNextRead(of: 12)
        let outward = Task { await engine.preloadChapter(at: 12) }
        await gate.waitUntilHeld(12)

        let reverseTarget = CoreTextReadingPosition(spineIndex: 1, charOffset: 80)
        engine.updateReadingPosition(reverseTarget)
        await engine.preloadChapter(at: 1)
        let reads = resource.chapterHTMLReads[1, default: 0]
        gate.release(12)
        _ = await outward.value

        #expect(engine.testLayout(for: 1) != nil)
        #expect(engine.currentPage == engine.pageIndex(for: reverseTarget))
        #expect(await engine.preloadChapter(at: 1) == .alreadyLaidOut)
        #expect(resource.chapterHTMLReads[1, default: 0] == reads)

        let ensured = engine.testSessionEnsureTotals[1, default: 0]
        resource.chapters[1] = Self.chapter(1, body: "Refetched reverse destination" + Self.chapterText)
        _ = await ReaderChapterContentUpdate.replaced.supply(to: engine, chapterIndex: 1)
        #expect(engine.chapterText(forSpine: 1)?.contains("Refetched reverse destination") == true)
        #expect(engine.testSessionEnsureTotals[1, default: 0] == ensured + 1)
        #expect(engine.currentPage == engine.pageIndex(for: reverseTarget))
    }

    @Test("a late ready publication preserves the installed chapter")
    func availabilityPreservesInstalledDocument() async throws {
        let (engine, resource, _) = await makeEngine(chapterCount: 2)
        defer { engine.cancelPendingWork() }
        await engine.preloadChapter(at: 1)
        let original = try #require(engine.chapterText(forSpine: 1))
        let reads = resource.chapterHTMLReads[1, default: 0]
        let ensured = engine.testSessionEnsureTotals[1, default: 0]
        let announcements = AnnouncementLog()
        engine.onChapterReady = { announcements.record($0) }

        let needsPlacement = await ReaderChapterContentUpdate.available.supply(
            to: engine, chapterIndex: 1
        )

        #expect(needsPlacement == false)
        #expect(resource.chapterHTMLReads[1, default: 0] == reads)
        #expect(engine.testSessionEnsureTotals[1, default: 0] == ensured)
        #expect(engine.chapterText(forSpine: 1) == original)
        #expect(announcements.spines.isEmpty)
    }

    @Test("ready during an existing layout joins it")
    func availabilityJoinsExistingDocumentBuild() async throws {
        let (engine, _, gate) = await makeEngine(chapterCount: 2)
        defer { engine.cancelPendingWork() }
        gate.holdNextRead(of: 1)
        let owner = Task { await engine.preloadChapter(at: 1) }
        await gate.waitUntilHeld(1)

        // The available call enters its MainActor preload before it suspends; only
        // then can this queued task release the read it has joined.
        let release = Task { gate.release(1) }
        _ = await ReaderChapterContentUpdate.available.supply(to: engine, chapterIndex: 1)
        await release.value
        _ = await owner.value

        #expect(engine.testSessionEnsureTotals[1, default: 0] == 1)
        #expect(engine.testLayout(for: 1) != nil)
    }

    @Test("a real content replacement lays an existing chapter out again with its new text")
    func replacementStillInvalidatesOldDocument() async throws {
        let (engine, resource, _) = await makeEngine(chapterCount: 2)
        defer { engine.cancelPendingWork() }
        await engine.preloadChapter(at: 1)
        let ensured = engine.testSessionEnsureTotals[1, default: 0]
        resource.chapters[1] = Self.chapter(1, body: "Replacement chapter body")

        let needsPlacement = await ReaderChapterContentUpdate.replaced.supply(
            to: engine, chapterIndex: 1
        )

        #expect(needsPlacement)
        #expect(engine.testSessionEnsureTotals[1, default: 0] == ensured + 1)
        #expect(engine.chapterText(forSpine: 1)?.contains("Replacement chapter body") == true)
        #expect(engine.chapterText(forSpine: 1)?.contains("斯是陋室") == false)
    }

    private static let renderSize = CGSize(width: 360, height: 560)

    private func makeEngine(
        chapterCount: Int
    ) async -> (engine: BrowserLayoutPageEngine, resource: MockBrowserLayoutResource, gate: ChapterReadGate) {
        let resource = MockBrowserLayoutResource(
            chapters: (0..<chapterCount).map { Self.chapter($0, body: Self.chapterText) }
        )
        let gate = ChapterReadGate()
        resource.holdChapterHTMLRead = { chapter in await gate.readStarted(chapter) }
        let engine = BrowserLayoutPageEngine(resource: resource, settings: Self.renderSettings, mode: .browserAuto)
        await engine.start(renderSize: Self.renderSize, bookId: UUID().uuidString)
        return (engine, resource, gate)
    }

    private static func chapter(_ index: Int, body: String) -> MockBrowserLayoutResource.Chapter {
        MockBrowserLayoutResource.Chapter(
            title: "Chapter \(index)",
            href: "Text/chapter\(index).xhtml",
            html: "<html><body><p>\(body)</p></body></html>",
            css: []
        )
    }

    private static let chapterText = String(repeating: "斯是陋室，惟吾德馨。苔痕上階綠，草色入簾青。", count: 40)

    private static let renderSettings = ReaderRenderSettings(
        theme: "light",
        textColor: .black,
        backgroundColor: .white,
        fontSize: 18,
        lineHeightMultiple: 1.4,
        lineSpacing: 4,
        paragraphSpacing: 6,
        letterSpacing: 0,
        marginH: 24,
        marginV: 16,
        footerHeight: 16,
        contentInsets: UIEdgeInsets(top: 24, left: 24, bottom: 48, right: 24)
    )
}

/// Records what the engine announced. A plain captured local would be shared mutable state
/// across the escaping callback; this keeps the reads on the main actor with the test.
@MainActor
private final class AnnouncementLog {
    private(set) var spines: [Int] = []
    private(set) var globalAnnouncements = 0

    func record(_ spineIndex: Int?) {
        if let spineIndex {
            spines.append(spineIndex)
        } else {
            globalAnnouncements += 1
        }
    }
}

/// What the engine reported as *not* having arrived. Same reason as `AnnouncementLog`:
/// the callback escapes, so the reads stay on the main actor with the test.
@MainActor
private final class UnresolvedLog {
    private(set) var entries: [(spine: Int, outcome: ChapterLayoutOutcome)] = []

    func record(_ spine: Int, _ outcome: ChapterLayoutOutcome) {
        entries.append((spine, outcome))
    }
}

/// Parks a chapter's next content read until `release`, by a real continuation, so a test can
/// reproduce the orderings that used to strand a placeholder. One-shot per chapter: the engine
/// reads a chapter more than once per layout (admission, then the layout itself), and only the
/// first read after `holdNextRead` waits.
@MainActor
private final class ChapterReadGate {
    private var gated: Set<Int> = []
    private var held: [Int: CheckedContinuation<Void, Never>] = [:]
    private var heldWaiters: [Int: [CheckedContinuation<Void, Never>]] = [:]

    func holdNextRead(of chapter: Int) {
        gated.insert(chapter)
    }

    /// What `MockBrowserLayoutResource.holdChapterHTMLRead` awaits for every read.
    func readStarted(_ chapter: Int) async {
        guard gated.remove(chapter) != nil else { return }
        await withCheckedContinuation { continuation in
            held[chapter] = continuation
            heldWaiters.removeValue(forKey: chapter)?.forEach { $0.resume() }
        }
    }

    func waitUntilHeld(_ chapter: Int) async {
        guard held[chapter] == nil else { return }
        await withCheckedContinuation { continuation in
            heldWaiters[chapter, default: []].append(continuation)
        }
    }

    func release(_ chapter: Int) {
        held.removeValue(forKey: chapter)?.resume()
    }
}
