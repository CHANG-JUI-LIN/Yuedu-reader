import Foundation
import Testing
import UIKit
import YueduCoreText
@testable import yuedu_app

/// Scroll-mode and renderer fixtures on the browser engine, the one engine every chapter is laid
/// out with.
@MainActor
enum ScrollTestSupport {
    /// The browser engine over `resource` and a scroll engine on it, paired as the reader's
    /// renderer pairs them: horizontal scrolling lays chapters out by viewport.
    static func engines(_ resource: any BrowserLayoutResourceProviding, settings: ReaderRenderSettings,
                        renderSize: CGSize = CGSize(width: 320, height: 480))
        async -> (scroll: CoreTextScrollEngine, browser: BrowserLayoutPageEngine) {
        let browser = BrowserLayoutPageEngine(resource: resource, settings: settings, mode: .browserAuto)
        browser.usesViewportScrolling = !settings.writingMode.isVertical
        await browser.start(renderSize: renderSize, bookId: UUID().uuidString)
        let titles = (0..<resource.chapterCount).map { resource.chapterTitle(at: $0) }
        let scroll = CoreTextScrollEngine(builder: UnbuiltLegacyBuilder(titles: titles), renderSettings: settings)
        scroll.browserAutoEngine = browser
        return (scroll, browser)
    }

    /// A chapter of paragraphs, each a `<p>`.
    static func chapter(_ title: String, _ paragraphs: [String], css: [String] = [],
                        href: String? = nil) -> MockBrowserLayoutResource.Chapter {
        let body = paragraphs.map { "<p>\($0)</p>" }.joined()
        return .init(title: title, href: href ?? "\(UUID().uuidString).xhtml",
                     html: "<html><body>\(body)</body></html>", css: css)
    }

    /// The text of every chapter laid out in `engine`, in chapter order; placeholders have none.
    static func renderedText(in engine: CoreTextScrollEngine) -> String {
        engine.chapterRanges.keys.sorted().compactMap { engine.chapterText(forSpine: $0) }.joined(separator: "\n")
    }

    /// What a chapter's placeholder rows say: its title and its message.
    static func placeholderText(in engine: CoreTextScrollEngine, chapter: Int) -> String? {
        guard engine.placeholder(ofChapter: chapter) != nil, let range = engine.chapterRanges[chapter] else { return nil }
        return engine.chunks[range].map(\.attributedString.string).joined()
    }

    /// Where each line laid out in the top `extent` points of a horizontal chapter starts, top to
    /// bottom.
    static func lineStarts(of chapter: BrowserScrollChapter, width: CGFloat, extent: CGFloat = 2000) -> [Int] {
        var starts: [CGFloat: Int] = [:]
        for item in chapter.document.items(in: CGRect(x: 0, y: 0, width: width, height: extent)).items {
            guard case .text(let text) = item, text.sourceRange.length > 0 else { continue }
            let top = (text.rect.rawValue.minY * 2).rounded() / 2
            starts[top] = min(starts[top] ?? .max, text.sourceRange.location)
        }
        return starts.keys.sorted().compactMap { starts[$0] }
    }

    static func collectionView(in view: UIView) -> UICollectionView? {
        if let collectionView = view as? UICollectionView { return collectionView }
        return view.subviews.lazy.compactMap { collectionView(in: $0) }.first
    }
}

extension EPUBPageRenderer {
    /// A TXT book made of `text`, opened as the reader opens one (`loadTXT(chapters:)`).
    /// `chapterIndexes` nil splits `text` the way an imported file is split.
    func loadTXTBook(text: String, title: String = "書名", chapterIndexes: [TXTChapterIndex]? = nil,
                     bookIdentifier: String = UUID().uuidString,
                     renderSize: CGSize, settings: ReaderRenderSettings, continuousScrolling: Bool = false) {
        let chapters = TXTBookChapters(text: text, chapterIndexes: chapterIndexes
            ?? TXTChapterParser.parseChapterIndexes(text, bookTitle: title))
        loadTXT(chapters: chapters, bookIdentifier: bookIdentifier, renderSize: renderSize, settings: settings,
                continuousScrolling: continuousScrolling, movesLegacyText: { _, _ in })
    }
}

/// Stands where the scroll engine still asks for a legacy builder: it holds no chapter, so a
/// chapter the browser engine did not lay out fails instead of being laid out by the legacy engine.
final class UnbuiltLegacyBuilder: AttributedStringBuilding {
    let titles: [String]
    init(titles: [String]) { self.titles = titles }
    var chapterCount: Int { titles.count }
    func chapterTitle(at index: Int) -> String { titles.indices.contains(index) ? titles[index] : "" }
    func chapterDataSize(at index: Int) async -> Int { 0 }
    func buildChapter(at index: Int, settings: ReaderRenderSettings, themeTextColor: UIColor,
                      themeBackgroundColor: UIColor) async throws -> AttributedChapterBuildResult {
        Issue.record("the legacy engine was asked to build chapter \(index)")
        throw AttributedStringBuildingError.chapterOutOfRange(index)
    }
}

/// An online book whose chapters arrive, change and fail as a test says: `bodies` holds the
/// chapters downloaded so far.
final class MutableOnlineBook: BookContentProvider, @unchecked Sendable {
    private let lock = NSLock()
    private let count: Int
    private let html: Bool
    private var storedBodies: [Int: String] = [:]
    private var storedFailing: Set<Int> = []
    private var storedReads: [Int: Int] = [:]
    private var holdsNextRead = false
    private var heldStarted = false
    private var heldReadStarted: CheckedContinuation<Void, Never>?
    private var heldRelease: CheckedContinuation<Void, Never>?

    /// `html`: the bodies are chapter HTML, as a 來源配置 that serves HTML gives them.
    init(chapterCount: Int, bodies: [Int: String] = [:], html: Bool = false) {
        count = chapterCount
        storedBodies = bodies
        self.html = html
    }

    var bodies: [Int: String] {
        get { lock.withLock { storedBodies } }
        set { lock.withLock { storedBodies = newValue } }
    }
    /// Chapters whose read throws something other than "not downloaded".
    var failing: Set<Int> {
        get { lock.withLock { storedFailing } }
        set { lock.withLock { storedFailing = newValue } }
    }
    func reads(_ index: Int) -> Int { lock.withLock { storedReads[index, default: 0] } }

    var totalChapters: Int { count }
    func chapterTitle(at index: Int) -> String { "Chapter \(index)" }

    /// Holds the next read until `releaseHeldRead`. What the held read answers with is taken
    /// when it starts.
    func holdNextRead() { lock.withLock { holdsNextRead = true; heldStarted = false } }

    /// Returns once the held read has started.
    func waitUntilHeldReadStarts() async {
        await withCheckedContinuation { started in
            let now = lock.withLock { () -> Bool in
                if heldStarted { return true }
                heldReadStarted = started
                return false
            }
            if now { started.resume() }
        }
    }

    func releaseHeldRead() {
        let release = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { heldRelease = nil }
            return heldRelease
        }
        release?.resume()
    }

    var hasHeldRead: Bool { lock.withLock { heldRelease != nil } }

    func contentForChapter(index: Int) async throws -> ChapterContentPayload {
        let (body, fails, holds) = lock.withLock { () -> (String?, Bool, Bool) in
            storedReads[index, default: 0] += 1
            defer { holdsNextRead = false }
            return (storedBodies[index], storedFailing.contains(index), holdsNextRead)
        }
        if holds {
            await withCheckedContinuation { release in
                let started = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                    heldRelease = release
                    heldStarted = true
                    defer { heldReadStarted = nil }
                    return heldReadStarted
                }
                started?.resume()
            }
        }
        if fails { throw CocoaError(.fileReadCorruptFile) }
        guard let body else { throw BookContentProviderError.contentNotCached(index) }
        return ChapterContentPayload(index: index, title: chapterTitle(at: index), plainText: body,
                                     body: html ? .html(body) : .plainText(body), sourceHref: nil)
    }
}
