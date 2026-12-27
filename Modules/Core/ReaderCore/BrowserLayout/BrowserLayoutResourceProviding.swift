import YueduCoreText
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A layout configuration's font resolver. Sendable: continuous layout calls it off the
/// main actor, and the configuration it goes into moves there with the chapter.
typealias BrowserFontResolver = @Sendable ([String], Int, Bool, CGFloat) -> PlatformFont?

/// What `chapterHTML(at:)` throws for a chapter whose content has not arrived: an online
/// chapter not downloaded yet. Not a failure: the chapter stands on its 載入中 page, nothing
/// about it is kept, and it is laid out once the reader supplies the content
/// (`notifyChapterDataAvailable`, the scroll engine's `retryChapterIfNeeded`). Any other
/// error from `chapterHTML(at:)` is the chapter's failure page.
struct BrowserChapterContentPending: Error, Equatable {
    let spineIndex: Int
}

/// A chapter the scroll host cannot lay out: its content could not be read, or its layout failed.
/// Reported once where it was caught (`preloadChapterInternal`); the scroll host stands the
/// chapter on its 章節載入失敗 row.
struct BrowserScrollChapterUnavailable: Error, Equatable {
    let spineIndex: Int
}

/// What the browser-layout engine needs from a book. Implemented by an EPUB
/// adapter (Core layer); the engine never touches Readium or UI types.
///
/// MainActor-isolated because every implementation already is — the EPUB adapter
/// drives a `PublicationSession`, and `BrowserLayoutPageEngine`, its only caller,
/// is MainActor too. Declaring it here keeps the conformances from crossing an
/// isolation boundary (a Swift 6 error) without moving any work off the main
/// actor that wasn't already there.
@MainActor
protocol BrowserLayoutResourceProviding: AnyObject {
    var chapterCount: Int { get }
    func chapterTitle(at index: Int) -> String
    func chapterSourceHref(at index: Int) -> String?
    /// Throws `BrowserChapterContentPending` while the chapter's content has not arrived.
    func chapterHTML(at index: Int) async throws -> String
    func resolveMediaAttachment(forChapter index: Int, media: EPUBMediaAttachment) -> EPUBMediaAttachment
    /// CSS ready for the browser engine: @imports inlined, @font-face stripped,
    /// url() rewritten to absolute publication URLs.
    func cssFrontendInput(forChapter index: Int, html: String) async -> CSSFrontendInput
    /// Registers cascade-matched faces only after Browser admission and before
    /// taking the immutable resolver snapshot used by layout.
    func prepareFonts(requests: Set<BrowserFontRequest>) async
    /// Pre-fetches every image the chapter's DOM references — `<img src>` and
    /// the SVG-wrapped cover idiom — so the box tree can measure them through a
    /// synchronous loader. These are the only images layout NEEDS: a CSS
    /// background is paint-only and is fetched afterwards via `loadImage`, keyed
    /// by the source the computed style tree actually resolved.
    ///
    /// `renderWidth` is the content width the chapter lays out at; `data:` and
    /// remote sources go through `OnlineImageLoader`, which needs it to
    /// rasterize and downsample.
    func prefetchImages(forChapter index: Int, html: String, renderWidth: CGFloat) async -> [String: PlatformImage]

    /// Resolves ONE image source to bytes. Same routing as `prefetchImages`
    /// (publication resource / `data:` / remote), so a source fetched here and a
    /// source fetched there can never disagree.
    func loadImage(forChapter index: Int, source: String, renderWidth: CGFloat) async -> PlatformImage?
    /// Resolves CSS font families (including registered @font-face families)
    /// to a concrete PlatformFont; nil falls back to PlatformFont(name:).
    func fontResolver() -> BrowserFontResolver?
    /// The language the publication declares. CJK typography follows the text's own
    /// script and falls back to this only when the text shows none.
    var declaredLanguage: String? { get }
    /// The chapters' text and titles are the reader's own: the resource has converted 繁簡,
    /// applied the replace rules and written the chapter's title (`OnlineChapterHTML`), so the
    /// engine converts nothing again and sets the reader's title and defaults over the source's
    /// styling (`ReaderStyleSheet`, `readerChapters`). False for a publication's own chapters.
    var preparesChapterText: Bool { get }
    /// A page breaks where the chapter's styles ask for one (`break-before: page`,
    /// `page-break-after: always`): a publication's own breaks, and TXT's 改ページ, which
    /// `TXTChapterHTML` writes as one. Not an online source's: its page was written for a
    /// browser window, which has none.
    var honorsPageBreaks: Bool { get }
    /// True when a picture the chapter was last laid out with is drawn in the theme's colours
    /// (a 段評 bubble, a review card): a theme change lays the chapter out again, where other
    /// pictures keep the colours they were drawn in.
    func drawsInThemeColors(forChapter index: Int) -> Bool
    /// The pictures that share a paragraph with text in the chapter's HTML, each one's source by
    /// the class that names it (`OnlineChapterHTML.Prepared.picturesInText`). Empty for a
    /// publication's own chapters, whose pictures stand where the book sets them.
    func picturesInText(forChapter index: Int) -> [String: String]
    /// How the book's reading progress is counted (`BookReadingProgress`). No default: a
    /// resource that wraps another passes its answer on, or the progress of a book counted by
    /// chapter would be counted by sizes it never reads.
    var progressBasis: BookReadingProgress.Basis { get }
    /// A chapter's source size in bytes: the unit progress counts in for a book counted by size
    /// (`BookReadingProgress.Basis.chapterSizes`), read for every chapter once counting starts.
    func chapterDataSize(at index: Int) async -> Int
}

extension BrowserLayoutResourceProviding {
    var declaredLanguage: String? { nil }
    var preparesChapterText: Bool { false }
    var honorsPageBreaks: Bool { false }
    func drawsInThemeColors(forChapter index: Int) -> Bool { false }
    func picturesInText(forChapter index: Int) -> [String: String] { [:] }
    func resolveMediaAttachment(forChapter index: Int, media: EPUBMediaAttachment) -> EPUBMediaAttachment { media }
    /// Providers without embedded fonts have no asynchronous resources to prepare.
    func prepareFonts(requests: Set<BrowserFontRequest>) async {}
}
