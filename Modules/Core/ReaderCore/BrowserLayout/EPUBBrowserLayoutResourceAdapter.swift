import YueduCoreText
import Foundation
import SwiftSoup
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// EPUB implementation of `BrowserLayoutResourceProviding`. Wraps the same
/// `PublicationSession` + `EPUBStyleResolver` machinery the legacy engine uses
/// (one data path for CSS/fonts/images — no parallel loaders).
@MainActor
final class EPUBBrowserLayoutResourceAdapter: BrowserLayoutResourceProviding {
    var declaredLanguage: String? { session.language }
    var honorsPageBreaks: Bool { true }

    private let session: PublicationSession
    private let resourceAdapter: ReadiumBookResourceAdapter
    private let styleResolver: EPUBStyleResolver
    private var cssInputCache: [Int: CSSFrontendInput] = [:]

    init(
        session: PublicationSession,
        fontRegistrationService: any FontRegistrationServicing = CoreTextFontRegistrationService()
    ) {
        self.session = session
        self.resourceAdapter = ReadiumBookResourceAdapter(session: session)
        self.styleResolver = EPUBStyleResolver(
            resourceProvider: resourceAdapter,
            fontRegistrationService: fontRegistrationService
        )
    }

    var chapterCount: Int { session.chapters.count }
    var progressBasis: BookReadingProgress.Basis { .chapterSizes }
    /// The chapter's entry in the archive, uncompressed; the sizes the book's spine cache kept
    /// where it has them.
    func chapterDataSize(at index: Int) async -> Int {
        if let cached = session.cachedChapterByteSizes, cached.indices.contains(index) { return cached[index] }
        do {
            return try await session.chapterDataSize(at: index)
        } catch {
            // Progress counts the chapter as empty; its pages still lay out.
            AppLogger.error("Chapter size could not be read for progress", error: error, context: ["spine": index])
            return 0
        }
    }

    /// Debug aid: how many CSS entries the manifest reading order declares.
    func manifestCSSCount() -> Int {
        resourceAdapter.cssResourceHrefs().count
    }

    func chapterTitle(at index: Int) -> String {
        guard session.chapters.indices.contains(index) else { return "" }
        return session.chapters[index].title
    }

    func chapterSourceHref(at index: Int) -> String? {
        guard session.chapters.indices.contains(index) else { return nil }
        return session.chapters[index].href
    }

    func chapterHTML(at index: Int) async throws -> String {
        try await session.chapterHTML(at: index)
    }

    func resolveMediaAttachment(forChapter index: Int, media: EPUBMediaAttachment) -> EPUBMediaAttachment {
        guard let chapterHref = chapterSourceHref(at: index) else { return media }
        func resolve(_ source: String) -> String {
            if let url = URL(string: source), url.scheme != nil { return source }
            let href = EPUBStyleResolver.resolveImageHref(source, chapterHref: chapterHref)
            return resourceAdapter.resourceURL(for: href).absoluteString
        }
        return EPUBMediaAttachment(
            kind: media.kind, sourceHref: resolve(media.sourceHref), mediaType: media.mediaType,
            title: media.title, posterHref: media.posterHref.map(resolve)
        )
    }

    // MARK: - CSS

    func processedCSS(forChapter index: Int) async -> [String] {
        // Compatibility projection for pre-migration corpus diagnostics.
        // Those direct layout callers historically expect fonts to be ready.
        // Production admission uses cssFrontendInput, which never fetches fonts.
        if let cached = cssInputCache[index] {
            await styleResolver.registerAllPendingFontFaces()
            return cached.productionStylesheetTexts
        }
        do {
            let html = try await chapterHTML(at: index)
            let input = await cssFrontendInput(forChapter: index, html: html)
            await styleResolver.registerAllPendingFontFaces()
            return input.productionStylesheetTexts
        } catch {
            AppLogger.parse("[EPUBStylesheetIngestion] chapter load failed: \(error)")
            return []
        }
    }

    /// The chapter's input as ingestion last produced it, without reading the chapter again: `nil` until
    /// something has ingested it.
    func ingestedCSSFrontendInput(forChapter index: Int) -> CSSFrontendInput? {
        cssInputCache[index]
    }

    func cssFrontendInput(forChapter index: Int, html: String) async -> CSSFrontendInput {
        if let cached = cssInputCache[index], cached.html == html { return cached }
        guard session.chapters.indices.contains(index) else {
            return CSSFrontendInput(html: html, stylesheets: [])
        }
        let input = await EPUBStylesheetIngestion.collect(
            html: html, chapterHref: session.chapters[index].href,
            resourceProvider: resourceAdapter, styleResolver: styleResolver
        )
        cssInputCache[index] = input
        return input
    }

    // MARK: - Images

    func prefetchImages(forChapter index: Int, html: String, renderWidth: CGFloat) async -> [String: PlatformImage] {
        guard session.chapters.indices.contains(index) else { return [:] }
        let sources: Set<String>
        do {
            sources = try HTMLResourceReferences.imageSources(in: html)
        } catch {
            // The chapter's own layout parses the same HTML and reports its failure; this
            // only means no picture is fetched ahead of it.
            AppLogger.parse("Browser image prefetch could not read the chapter's pictures",
                            context: ["spine": "\(index)", "error": "\(error)"])
            return [:]
        }
        var images: [String: PlatformImage?] = [:]
        // NOTE: the root background-image is deliberately NOT collected here.
        // It is paint-only (never affects layout), and scanning the stylesheets
        // for it meant a SECOND parser deciding what the source string is —
        // which is exactly how the fetched key and the painted key drifted
        // apart. The engine now asks the COMPUTED style tree for that source
        // and fetches it through `loadImage`, so the two cannot disagree.
        for src in sources {
            images[src] = await loadImage(forChapter: index, source: src, renderWidth: renderWidth)
        }
        return images.compactMapValues { $0 }
    }

    func loadImage(forChapter index: Int, source src: String, renderWidth: CGFloat) async -> PlatformImage? {
        guard session.chapters.indices.contains(index) else { return nil }
        let chapterHref = session.chapters[index].href
        // `data:` and `http(s)` are NOT publication resources, and a browser
        // renders both: the first carries its bytes in the document, the second
        // is fetched. `OnlineImageLoader` already owns exactly that — bounded by
        // a hard timeout, and it rasterizes SVG data URIs through the shared
        // WebView rasterizer. Reused rather than re-implemented so the reader
        // keeps ONE remote/inline image path.
        #if os(iOS)
        if OnlineImageLoader.canLoad(src) {
            let image = await OnlineImageLoader.load(src: src, renderWidth: renderWidth)
            if image == nil {
                AppLogger.render("[BrowserLayout] loadImage: online loader returned nil spine=\(index) prefix=\(src.prefix(60))")
            }
            return image
        }
        #else
        // macOS gap, not a second image path: `OnlineImageLoader` (SVG through the WebView
        // rasterizer, 段評 bubbles) is not in the Mac target yet, so a `data:` or `http(s)`
        // image in an EPUB draws as missing on the Mac. Delete this branch when the loader
        // joins the Mac target (Technotes/MacAppPlan-2026-12-14.md).
        let trimmed = src.trimmingCharacters(in: .whitespacesAndNewlines)
        if let scheme = ["data:", "http://", "https://"].first(where: { trimmed.hasPrefix($0) }) {
            AppLogger.render("[BrowserLayout] loadImage: inline or remote image not on macOS yet spine=\(index) scheme=\(scheme)")
            return nil
        }
        #endif
        guard let url = requestURL(forSource: src, chapterHref: chapterHref) else {
            AppLogger.render("[BrowserLayout] loadImage: unresolvable source spine=\(index) prefix=\(src.prefix(60))")
            return nil
        }
        do {
            let response = try await resourceAdapter.response(for: url)
            guard let image = PlatformImage(pixelSizedData: response.data) else {
                AppLogger.render("[BrowserLayout] loadImage: undecodable image spine=\(index) bytes=\(response.data.count) url=\(url.lastPathComponent)")
                return nil
            }
            return image
        } catch {
            AppLogger.render("[BrowserLayout] loadImage: fetch failed spine=\(index) url=\(url.lastPathComponent) error=\(error)")
            return nil
        }
    }

    /// Publication request URL for one PUBLICATION-LOCAL image source
    /// (`data:` / `http(s)` never reach here — `OnlineImageLoader` owns those).
    ///
    /// The two local source kinds do NOT live in the same space and must not be
    /// resolved the same way:
    /// - a DOM source (`<img src>`, `<image xlink:href>`) is an href RELATIVE to
    ///   the chapter, and needs `resolveImageHref` + `resourceURL(for:)`;
    /// - a CSS source has already been rewritten to an ABSOLUTE
    ///   `reader-book://<id>/…` URL by `EPUBStyleResolver.rewriteResourceURLs`
    ///   before the stylesheet ever reaches us. Feeding that back through
    ///   `resourceURL(for:)` percent-encoded the whole URL into the path
    ///   (`reader-book://id/reader-book:/id/…`), so every stylesheet-declared
    ///   background 404'd inside the publication.
    ///   `EPUBAttributedStringBuilder.loadImage` already carried this same
    ///   split; the browser adapter was the copy that never got it.
    ///
    /// The map key stays the source string verbatim either way — that is what
    /// the box tree hands to `imageLoader`.
    private func requestURL(forSource src: String, chapterHref: String) -> URL? {
        if let url = URL(string: src), let scheme = url.scheme {
            guard scheme == resourceAdapter.customScheme else { return nil }
            return url
        }
        let resolved = EPUBStyleResolver.resolveImageHref(src, chapterHref: chapterHref)
        guard !resolved.isEmpty else { return nil }
        return resourceAdapter.resourceURL(for: resolved)
    }

    // MARK: - Fonts

    func prepareFonts(requests: Set<BrowserFontRequest>) async {
        await styleResolver.registerFontFaces(requests: Set(requests.map {
            ResolvedFontRequest(family: $0.family, weight: $0.weight, italic: $0.italic)
        }))
    }

    func fontResolver() -> BrowserFontResolver? {
        // Continuous chapter preparation (including its current paged prerequisite)
        // resolves the same CSS font tuple for many runs/lines. The Sep 19 scroll
        // trace spends most of each 260–280 ms main-thread hang rebuilding those
        // same authored cascades. Own bounded reuse at this existing resolver;
        // do not change font choice, registration, or either mode's layout rules.
        // Continuous layout runs off the main thread. It resolves from the faces
        // registered after this chapter's capability scan and before layout;
        // later registrations for other chapters happen on
        // the main actor and never touch this value.
        let registered = styleResolver.registeredFonts
        let documentResolver = BrowserDocumentFontResolver { @Sendable families, weight, italic, size in
            registered.resolve(families: families, weight: weight, italic: italic, size: size)
        }
        return { @Sendable families, weight, italic, size in
            documentResolver.resolve(families: families, weight: weight, italic: italic, size: size)
        }
    }
}
